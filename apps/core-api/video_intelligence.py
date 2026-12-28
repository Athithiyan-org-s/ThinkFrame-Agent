"""Local clip inspection and transcription with bounded media inputs."""
from contextlib import contextmanager
from fractions import Fraction
from html import escape
from time import monotonic
import wave
import asyncio
import hashlib
import io
import json
import subprocess
import tempfile
from dataclasses import asdict, dataclass, field
from datetime import datetime
from enum import StrEnum
from typing import Literal, Optional
from uuid import uuid4

from fastapi import HTTPException



class VideoFormat(StrEnum):
    mp4 = "mp4"
    webm = "webm"
    mov = "mov"
    avi = "avi"
    mkv = "mkv"
    flv = "flv"
    m4v = "m4v"


class VideoTask(StrEnum):
    metadata_extraction = "metadata_extraction"
    frame_extraction = "frame_extraction"
    keyframe_selection = "keyframe_selection"
    scene_segmentation = "scene_segmentation"
    temporal_understanding = "temporal_understanding"
    video_summarization = "video_summarization"
    visual_question_answering = "visual_question_answering"
    audio_extraction = "audio_extraction"
    speech_transcription = "speech_transcription"
    caption_generation = "caption_generation"
    video_processing = "video_processing"
    authorized_editing = "authorized_editing"


class GenerationTask(StrEnum):
    text_to_video = "text_to_video"
    image_to_video = "image_to_video"
    video_editing = "video_editing"
    video_extension = "video_extension"
    video_inpainting = "video_inpainting"
    video_outpainting = "video_outpainting"


class CaptionFormat(StrEnum):
    srt = "srt"
    vtt = "vtt"
    ass = "ass"
    json = "json"


class VideoBackend(StrEnum):
    opencv = "opencv"
    ffmpeg = "ffmpeg"
    moviepy = "moviepy"
    pytorchvideo = "pytorchvideo"
    transformers = "transformers"
    diffusers = "diffusers"
    moviepy_video = "moviepy_video"
    whisper = "whisper"
    faster_whisper = "faster_whisper"
    scenedetect = "scenedetect"


class VideoCapability(StrEnum):
    video_metadata_extraction = "video_metadata_extraction"
    frame_extraction = "frame_extraction"
    keyframe_selection = "keyframe_selection"
    scene_detection = "scene_detection"
    temporal_understanding = "temporal_understanding"
    video_summarization = "video_summarization"
    visual_question_answering = "visual_question_answering"
    audio_extraction = "audio_extraction"
    speech_transcription = "speech_transcription"
    caption_generation = "caption_generation"
    video_editing = "video_editing"
    video_generation = "video_generation"
    video_inpainting = "video_inpainting"
    video_outpainting = "video_outpainting"
    video_extension = "video_extension"


@dataclass(frozen=True)
class VideoMetadata:
    duration_seconds: float
    width: int
    height: int
    fps: float
    codec: str
    bitrate: int
    format: str
    size_bytes: int
    audio_codec: str | None = None
    audio_sample_rate: int | None = None
    audio_channels: int | None = None
    creation_time: datetime | None = None


@dataclass(frozen=True)
class Frame:
    frame_number: int
    timestamp_seconds: float
    image_data: bytes
    is_keyframe: bool = False
    content_hash: str | None = None


@dataclass(frozen=True)
class Keyframe:
    frame_number: int
    timestamp_seconds: float
    image_data: bytes
    importance_score: float
    content_hash: str


@dataclass(frozen=True)
class Scene:
    start_time: float
    end_time: float
    start_frame: int
    end_frame: int
    description: str
    keyframes: list[int] = field(default_factory=list)


@dataclass(frozen=True)
class VideoSummary:
    summary_text: str
    key_scenes: list[Scene]
    keyframes: list[Keyframe]
    duration_seconds: float
    confidence: float | None


@dataclass(frozen=True)
class VQAResult:
    question: str
    answer: str
    confidence: float
    evidence_frames: list[int] = field(default_factory=list)
    evidence_timestamps: list[float] = field(default_factory=list)


@dataclass(frozen=True)
class CaptionResult:
    format: CaptionFormat
    captions: list[dict]  # {"start": float, "end": float, "text": str}
    language: str
    total_duration: float
    text: str = ""


@dataclass(frozen=True)
class ProcessedVideo:
    video_id: str
    format: str
    width: int
    height: int
    duration_seconds: float
    size_bytes: int
    content_hash: str
    processing_time_ms: int
    operations: list[str]
    results: dict = field(default_factory=dict)


DEMUXERS = "mov,matroska,webm,avi,flv"


@contextmanager
def _clip(data):
    if not data or len(data) > 128 * 1024 * 1024:
        raise HTTPException(413, "Expected video up to 128 MiB")
    with tempfile.NamedTemporaryFile() as source:
        source.write(data)
        source.flush()
        yield source.name


def _run(args):
    try:
        return subprocess.run(args, capture_output=True, timeout=60, check=True).stdout
    except FileNotFoundError as exc:
        raise HTTPException(503, "Local video tools unavailable") from exc
    except (subprocess.SubprocessError, OSError) as exc:
        raise HTTPException(422, "Unable to process local video") from exc


def _metadata(data):
    with _clip(data) as path:
        raw = _run(["ffprobe", "-v", "error", "-protocol_whitelist", "file", "-format_whitelist", DEMUXERS,
                    "-of", "json", "-show_entries",
                    "format=duration,format_name,bit_rate:stream=codec_type,codec_name,width,height,avg_frame_rate,sample_rate,channels,duration:format_tags=creation_time",
                    path])
    try:
        info = json.loads(raw)
        fmt = info["format"]
        streams = info["streams"]
        video = next(item for item in streams if item["codec_type"] == "video")
        audio = next((item for item in streams if item["codec_type"] == "audio"), {})
        duration = float(video.get("duration", fmt.get("duration", 0)))
        fps = float(Fraction(video["avg_frame_rate"]))
        width, height = video["width"], video["height"]
        if not (0 < duration <= 300 and 0 < fps <= 240 and 0 < width * height <= 8_388_608):
            raise ValueError
        created = fmt.get("tags", {}).get("creation_time")
        return VideoMetadata(duration, width, height, fps, video["codec_name"], int(fmt.get("bit_rate", 0)),
                             fmt["format_name"], len(data), audio.get("codec_name"),
                             int(audio["sample_rate"]) if "sample_rate" in audio else None, audio.get("channels"),
                             datetime.fromisoformat(created.replace("Z", "+00:00")) if created else None)
    except (ValueError, KeyError, StopIteration, ZeroDivisionError, TypeError) as exc:
        raise HTTPException(422, "Invalid video or unsupported clip duration, dimensions or frame rate") from exc


class VideoMetadataExtractor:
    async def extract(self, video_data: bytes) -> VideoMetadata:
        return await asyncio.to_thread(_metadata, video_data)

    async def extract_audio(self, video_data: bytes, output_format="wav", sample_rate=16000) -> bytes:
        if output_format != "wav" or type(sample_rate) is not int or sample_rate not in (8000, 16000, 22050, 44100, 48000):
            raise HTTPException(422, "Unsupported PCM WAV settings")
        meta = await self.extract(video_data)
        if not meta.audio_codec:
            raise HTTPException(422, "Video has no audio track")

        def extract():
            with _clip(video_data) as path:
                raw = _run(["ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                            "-format_whitelist", DEMUXERS, "-i", path, "-map", "0:a:0",
                            "-af", "aresample=async=1:first_pts=0", "-t", str(meta.duration_seconds),
                            "-ar", str(sample_rate), "-ac", "1", "-f", "s16le", "pipe:1"])
            if not raw:
                raise HTTPException(422, "Audio track is empty")
            result = io.BytesIO()
            with wave.open(result, "wb") as out:
                out.setparams((1, 2, sample_rate, 0, "NONE", "NONE"))
                out.writeframes(raw)
            return result.getvalue()

        return await asyncio.to_thread(extract)


def _scan(data, mode, limit, interval, threshold=0.3):
    if type(limit) is not int or not 1 <= limit <= 300 or not 0 < interval <= 300 or not 0 < threshold <= 1:
        raise HTTPException(422, "Invalid frame selection settings")
    try:
        import av
        from PIL import ImageChops, ImageStat
    except ImportError as exc:
        raise HTTPException(503, "Install the optional local media dependencies") from exc
    meta = _metadata(data)
    frames, cuts = [], []
    last, previous, size = None, None, 0
    started = monotonic()
    try:
        with av.open(io.BytesIO(data), options={"format_whitelist": DEMUXERS, "protocol_whitelist": "pipe"}) as clip:
            for index, frame in enumerate(clip.decode(video=0)):
                if index > 72000 or monotonic() - started > 60 or frame.width * frame.height > 8_388_608:
                    raise HTTPException(413, "Video decode limit exceeded")
                if frame.time is None:
                    raise HTTPException(422, "Missing frame timestamp")
                if index == 0:
                    origin = frame.time
                timestamp = frame.time - origin
                if timestamp >= meta.duration_seconds:
                    break
                score = 0.0
                if mode != "interval":
                    thumbnail = frame.reformat(width=64, height=36, format="rgb24").to_image()
                    if previous is not None:
                        diff = ImageChops.difference(previous, thumbnail)
                        score = sum(ImageStat.Stat(diff).mean) / (3 * 255)
                    previous = thumbnail
                    if index and score < threshold:
                        continue
                if last is not None and timestamp - last + 1e-6 < interval:
                    continue
                last = timestamp
                if mode == "scenes":
                    if index == 0 or meta.duration_seconds - timestamp >= interval:
                        cuts.append((index, timestamp))
                    continue
                image = io.BytesIO()
                frame.to_image().save(image, format="PNG")
                raw = image.getvalue()
                size += len(raw)
                if size > 64 * 1024 * 1024:
                    raise HTTPException(413, "Reduce the requested frame count")
                digest = hashlib.sha256(raw).hexdigest()
                if mode == "interval":
                    frames.append(Frame(index, timestamp, raw, bool(frame.key_frame), digest))
                else:
                    frames.append(Keyframe(index, timestamp, raw, score, digest))
                if len(frames) == limit:
                    break
    except (av.FFmpegError, ValueError) as exc:
        raise HTTPException(422, "Video decode failed") from exc
    if mode == "scenes" and cuts:
        end = index if timestamp >= meta.duration_seconds else index + 1
        stops = cuts[1:] + [(end, meta.duration_seconds)]
        return [Scene(start, stop, first, after - 1, f"Scene {i}", [first])
                for i, ((first, start), (after, stop)) in enumerate(zip(cuts, stops), 1)]
    if not frames:
        raise HTTPException(422, "No decodable frames")
    return frames


class FrameExtractor:
    async def extract_frames(self, video_data: bytes, interval_seconds=1.0, max_frames=100) -> list[Frame]:
        return await asyncio.to_thread(_scan, video_data, "interval", max_frames, interval_seconds)

    async def extract_keyframes(self, video_data: bytes, max_keyframes=20, min_scene_duration=2.0) -> list[Keyframe]:
        return await asyncio.to_thread(_scan, video_data, "key", max_keyframes, min_scene_duration)


class SceneSegmenter:
    async def segment(self, video_data: bytes, threshold=0.3, min_scene_duration=1.0) -> list[Scene]:
        return await asyncio.to_thread(_scan, video_data, "scenes", 300, min_scene_duration, threshold)


class VideoSummarizer:
    """Generate video summaries from keyframes and scenes."""

    def __init__(self, frame_extractor: FrameExtractor, scene_segmenter: SceneSegmenter):
        self._frame_extractor = frame_extractor
        self._scene_segmenter = scene_segmenter

    async def summarize(
        self,
        video_data: bytes,
        max_summary_length: int = 500,
        include_keyframes: bool = True,
    ) -> VideoSummary:
        """Generate a video summary."""
        if not 1 <= max_summary_length <= 10000:
            raise HTTPException(422, "Invalid summary length")
        keyframes = await self._frame_extractor.extract_keyframes(
            video_data, max_keyframes=10
        ) if include_keyframes else []

        # Segment scenes
        scenes = await self._scene_segmenter.segment(video_data)

        # Select key scenes for summary
        key_scenes = scenes[:5]  # Top 5 scenes

        # Generate summary text
        summary_text = self._generate_summary_text(keyframes, scenes, key_scenes)

        if len(summary_text) > max_summary_length:
            summary_text = summary_text[:max_summary_length - 1] + "…"

        return VideoSummary(
            summary_text=summary_text,
            key_scenes=key_scenes,
            keyframes=keyframes,
            duration_seconds=sum(s.end_time - s.start_time for s in scenes),
            confidence=None,
        )

    def _generate_summary_text(
        self,
        keyframes: list[Keyframe],
        scenes: list[Scene],
        key_scenes: list[Scene],
    ) -> str:
        """Generate textual summary from keyframes and scenes."""
        parts = [
            f"Video contains {len(scenes)} scenes and {len(keyframes)} keyframes."
        ]

        if key_scenes:
            parts.append("Key scenes:")
            for i, scene in enumerate(key_scenes):
                parts.append(
                    f"  Scene {i+1}: {scene.start_time:.1f}s - {scene.end_time:.1f}s ({scene.end_time - scene.start_time:.1f}s)"
                )

        if keyframes:
            parts.append(f"Keyframes at: {', '.join(f'{kf.timestamp_seconds:.1f}s' for kf in keyframes[:5])}")

        return " ".join(parts)


class VideoQAProcessor:
    """Process visual question answering for video."""

    def __init__(self):
        pass

    async def answer_question(
        self,
        video_data: bytes,
        question: str,
        model_id: Optional[str] = None,
    ) -> VQAResult:
        """Answer a question about video content."""
        raise HTTPException(503, "No approved local video question answering model configured")


async def _transcribe(video_data, model_id, language):
    from audio_intelligence import transcribe_audio
    audio = await VideoMetadataExtractor().extract_audio(video_data)
    return await transcribe_audio(audio, model_id=model_id, language=language)


class CaptionGenerator:
    """Generate captions/subtitles for video."""

    def __init__(self):
        pass

    async def generate_captions(
        self,
        video_data: bytes,
        language: str = "en",
        format: CaptionFormat = CaptionFormat.srt,
        model_id: Optional[str] = None,
    ) -> CaptionResult:
        """Generate captions for video."""
        if format not in (CaptionFormat.srt, CaptionFormat.vtt, CaptionFormat.json):
            raise HTTPException(422, "Unsupported caption format")
        transcript = await _transcribe(video_data, model_id, language)
        captions = []
        for item in transcript.segments:
            start, end = max(0, item["start"]), min(item["end"], transcript.duration_seconds)
            text = " ".join(item["text"].split())
            if text and round(end * 1000) > round(start * 1000):
                captions.append({"start": start, "end": end, "text": text})

        if format == CaptionFormat.srt:
            caption_text = self._to_srt(captions)
        elif format == CaptionFormat.vtt:
            caption_text = self._to_vtt(captions)
        else:
            caption_text = json.dumps(captions, ensure_ascii=False, indent=2)

        return CaptionResult(
            format=format,
            captions=captions,
            language=transcript.language,
            total_duration=transcript.duration_seconds,
            text=caption_text,
        )

    def _to_srt(self, captions: list[dict]) -> str:
        lines = []
        for i, cap in enumerate(captions, 1):
            lines.append(str(i))
            lines.append(f"{self._format_time_srt(cap['start'])} --> {self._format_time_srt(cap['end'])}")
            lines.append(escape(cap['text'], quote=False))
            lines.append("")
        return "\n".join(lines)

    def _to_vtt(self, captions: list[dict]) -> str:
        lines = ["WEBVTT", ""]
        for cap in captions:
            lines.append(f"{self._format_time_vtt(cap['start'])} --> {self._format_time_vtt(cap['end'])}")
            lines.append(escape(cap['text'], quote=False))
            lines.append("")
        return "\n".join(lines)

    def _format_time_srt(self, seconds: float) -> str:
        minutes, millis = divmod(round(seconds * 1000), 60000)
        hours, minutes = divmod(minutes, 60)
        secs, millis = divmod(millis, 1000)
        return f"{hours:02d}:{minutes:02d}:{secs:02d},{millis:03d}"

    def _format_time_vtt(self, seconds: float) -> str:
        return self._format_time_srt(seconds).replace(",", ".")


class VideoProcessor:
    """Main video processing orchestrator."""

    def __init__(self):
        self._metadata_extractor = VideoMetadataExtractor()
        self._frame_extractor = FrameExtractor()
        self._scene_segmenter = SceneSegmenter()
        self._summarizer = VideoSummarizer(self._frame_extractor, self._scene_segmenter)
        self._vqa = VideoQAProcessor()
        self._caption_gen = CaptionGenerator()

    async def extract_metadata(
        self,
        video_data: bytes,
    ) -> VideoMetadata:
        return await self._metadata_extractor.extract(video_data)

    async def extract_frames(
        self,
        video_data: bytes,
        interval_seconds: float = 1.0,
        max_frames: int = 100,
    ) -> list[Frame]:
        return await self._frame_extractor.extract_frames(video_data, interval_seconds, max_frames)

    async def extract_keyframes(
        self,
        video_data: bytes,
        max_keyframes: int = 20,
    ) -> list[Keyframe]:
        return await self._frame_extractor.extract_keyframes(video_data, max_keyframes)

    async def segment_scenes(
        self,
        video_data: bytes,
        threshold: float = 0.3,
        min_scene_duration: float = 1.0,
    ) -> list[Scene]:
        return await self._scene_segmenter.segment(video_data, threshold, min_scene_duration)

    async def summarize(
        self,
        video_data: bytes,
        max_summary_length: int = 500,
        include_keyframes: bool = True,
    ) -> VideoSummary:
        return await self._summarizer.summarize(video_data, max_summary_length, include_keyframes)

    async def answer_question(
        self,
        video_data: bytes,
        question: str,
        model_id: Optional[str] = None,
    ) -> VQAResult:
        return await self._vqa.answer_question(video_data, question, model_id)

    async def generate_captions(
        self,
        video_data: bytes,
        language: str = "en",
        format: CaptionFormat = CaptionFormat.srt,
        model_id: Optional[str] = None,
    ) -> CaptionResult:
        return await self._caption_gen.generate_captions(video_data, language, format, model_id)

    async def extract_audio(
        self,
        video_data: bytes,
        output_format: str = "wav",
        sample_rate: int = 16000,
    ) -> bytes:
        return await self._metadata_extractor.extract_audio(video_data, output_format, sample_rate)

    async def transcribe_speech(
        self,
        video_data: bytes,
        model_id: Optional[str] = None,
        language: Optional[str] = None,
    ) -> dict:
        result = asdict(await _transcribe(video_data, model_id, language))
        result["duration"] = result.pop("duration_seconds")
        return result

    async def process_video(
        self,
        video_data: bytes,
        operations: list[str],
        output_format: VideoFormat = VideoFormat.mp4,
    ) -> ProcessedVideo:
        """Process video with specified operations."""
        handlers = {"extract_audio": self.extract_audio, "extract_frames": self.extract_frames,
                    "extract_keyframes": self.extract_keyframes, "segment_scenes": self.segment_scenes,
                    "summarize": self.summarize, "transcribe": self.transcribe_speech,
                    "caption": self.generate_captions}
        if not operations or len(set(operations)) != len(operations) or not set(operations) <= handlers.keys():
            raise HTTPException(422, "Expected distinct supported video operations")
        started = monotonic()
        meta = await self.extract_metadata(video_data)
        if output_format not in meta.format.split(",") and not (output_format == "mkv" and "matroska" in meta.format):
            raise HTTPException(422, "Video transcoding is unavailable")
        results = {name: await handlers[name](video_data) for name in operations}
        return ProcessedVideo(str(uuid4()), meta.format, meta.width, meta.height, meta.duration_seconds,
                              len(video_data), hashlib.sha256(video_data).hexdigest(),
                              int((monotonic() - started) * 1000), list(results), results)


_video_processor: VideoProcessor | None = None


async def get_video_processor() -> VideoProcessor:
    global _video_processor
    if _video_processor is None:
        _video_processor = VideoProcessor()
    return _video_processor


# FastAPI helper functions
async def extract_video_metadata(video_data: bytes) -> VideoMetadata:
    processor = await get_video_processor()
    return await processor.extract_metadata(video_data)


async def extract_video_frames(
    video_data: bytes,
    interval_seconds: float = 1.0,
    max_frames: int = 100,
) -> list[Frame]:
    processor = await get_video_processor()
    return await processor.extract_frames(video_data, interval_seconds, max_frames)


async def extract_keyframes(
    video_data: bytes,
    max_keyframes: int = 20,
) -> list[Keyframe]:
    processor = await get_video_processor()
    return await processor.extract_keyframes(video_data)


async def segment_video_scenes(
    video_data: bytes,
    threshold: float = 0.3,
    min_scene_duration: float = 1.0,
) -> list[Scene]:
    processor = await get_video_processor()
    return await processor.segment_scenes(video_data, threshold, min_scene_duration)


async def summarize_video(
    video_data: bytes,
    max_summary_length: int = 500,
    include_keyframes: bool = True,
) -> VideoSummary:
    processor = await get_video_processor()
    return await processor.summarize(video_data, max_summary_length, include_keyframes)


async def answer_video_question(
    video_data: bytes,
    question: str,
    model_id: Optional[str] = None,
) -> VQAResult:
    processor = await get_video_processor()
    return await processor.answer_question(video_data, question, model_id)


async def generate_video_captions(
    video_data: bytes,
    language: str = "en",
    format: CaptionFormat = CaptionFormat.srt,
    model_id: Optional[str] = None,
) -> CaptionResult:
    processor = await get_video_processor()
    return await processor.generate_captions(video_data, language, format, model_id)


async def extract_video_audio(
    video_data: bytes,
    output_format: str = "wav",
    sample_rate: int = 16000,
) -> bytes:
    processor = await get_video_processor()
    return await processor.extract_audio(video_data, output_format, sample_rate)


async def transcribe_video_speech(
    video_data: bytes,
    model_id: Optional[str] = None,
    language: Optional[str] = None,
) -> dict:
    processor = await get_video_processor()
    return await processor.transcribe_speech(video_data, model_id, language)


async def process_video_file(
    video_data: bytes,
    operations: list[str],
    output_format: VideoFormat = VideoFormat.mp4,
) -> ProcessedVideo:
    processor = await get_video_processor()
    return await processor.process_video(video_data, operations, output_format)