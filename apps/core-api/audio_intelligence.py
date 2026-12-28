"""Offline audio processing for bounded PCM WAV clips.

Install requirements-audio.txt for Silero VAD and CPU Whisper inference.
Only an operator-provisioned local CTranslate2 directory is accepted.
Speech synthesis uses the optional FFmpeg Flite filter.
"""
import asyncio
import math
import subprocess
import tempfile
from pathlib import Path
from importlib.util import find_spec
import hashlib
import io
import os
import wave
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Literal, Optional

from fastapi import HTTPException


class AudioFormat(StrEnum):
    wav = "wav"
    mp3 = "mp3"
    flac = "flac"
    ogg = "ogg"
    m4a = "m4a"
    opus = "opus"
    pcm = "pcm"


class AudioTask(StrEnum):
    speech_to_text = "speech_to_text"
    text_to_speech = "text_to_speech"
    voice_activity_detection = "voice_activity_detection"
    speaker_diarization = "speaker_diarization"
    language_identification = "language_identification"
    audio_enhancement = "audio_enhancement"
    noise_reduction = "noise_reduction"
    audio_summarization = "audio_summarization"
    timestamp_generation = "timestamp_generation"
    speaker_separation = "speaker_separation"


class VoiceTask(StrEnum):
    conversation = "conversation"
    dictation = "dictation"
    transcription = "transcription"
    voice_command = "voice_command"
    streaming_transcription = "streaming_transcription"


class AudioBackend(StrEnum):
    flite = "flite"
    numpy = "numpy"
    transformers = "transformers"
    whisper = "whisper"
    faster_whisper = "faster_whisper"
    speechbrain = "speechbrain"
    espnet = "espnet"
    coqui_tts = "coqui_tts"
    bark = "bark"
    tortoise_tts = "tortoise_tts"
    silero_vad = "silero_vad"
    webrtc_vad = "webrtc_vad"
    pyannote = "pyannote"
    nemo = "nemo"


class AudioModelCapability(StrEnum):
    speech_to_text = "speech_to_text"
    text_to_speech = "text_to_speech"
    voice_activity_detection = "voice_activity_detection"
    speaker_diarization = "speaker_diarization"
    language_identification = "language_identification"
    audio_enhancement = "audio_enhancement"
    noise_reduction = "noise_reduction"
    audio_summarization = "audio_summarization"
    timestamp_generation = "timestamp_generation"
    speaker_separation = "speaker_separation"


class AudioModelInfo:
    def __init__(
        self,
        model_id: str,
        alias: str,
        backend: str,
        capabilities: list[str],
        input_format: str = "audio",
        output_format: str = "text",
        languages: list[str] = None,
        sample_rate: int = 16000,
        requires_gpu: bool = False,
        vram_required_mb: int = 0,
        max_duration_seconds: int = 3600,
    ):
        self.model_id = model_id
        self.alias = alias
        self.backend = backend
        self.capabilities = capabilities
        self.input_format = input_format
        self.output_format = output_format
        self.languages = languages or ["en"]
        self.sample_rate = sample_rate
        self.requires_gpu = requires_gpu
        self.vram_required_mb = vram_required_mb
        self.max_duration_seconds = max_duration_seconds


@dataclass(frozen=True)
class TranscriptionResult:
    text: str
    confidence: float
    language: str
    segments: list[dict] = field(default_factory=list)
    duration_seconds: float = 0.0
    word_timestamps: list[dict] = field(default_factory=list)


@dataclass(frozen=True)
class TTSResult:
    audio_data: bytes
    format: str
    sample_rate: int
    duration_seconds: float
    content_hash: str


@dataclass(frozen=True)
class VADResult:
    speech_segments: list[dict]
    total_speech_duration: float
    total_silence_duration: float


@dataclass(frozen=True)
class DiarizationResult:
    speakers: list[dict]  # {"speaker_id": str, "start": float, "end": float}
    num_speakers: int
    segments: list[dict]  # {"speaker_id": str, "start": float, "end": float, "text": str}


@dataclass(frozen=True)
class LanguageIdResult:
    language: str
    confidence: float
    alternatives: list[dict] = field(default_factory=list)


@dataclass(frozen=True)
class EnhancedAudioResult:
    enhanced_audio: bytes
    format: str
    sample_rate: int
    improvements: list[str] = field(default_factory=list)


RATE = 16000
MAX_SECONDS = 300


def _samples(data):
    """Bound decoded input before allocating a model tensor."""
    if not data or len(data) > RATE * MAX_SECONDS * 2 + 65536:
        raise HTTPException(413, "Expected up to five minutes of PCM WAV")
    try:
        with wave.open(io.BytesIO(data)) as wav:
            count = wav.getnframes()
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, RATE) or not 0 < count <= RATE * MAX_SECONDS:
                raise HTTPException(422, "Expected mono 16-bit 16 kHz PCM WAV")
            raw = wav.readframes(count)
            if len(raw) != count * 2:
                raise HTTPException(422, "Incomplete PCM WAV")
    except (EOFError, wave.Error, ValueError) as exc:
        raise HTTPException(422, "Invalid PCM WAV") from exc
    import numpy as np
    return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768


def _wav(raw):
    output = io.BytesIO()
    with wave.open(output, "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", "NONE"))
        wav.writeframes(raw)
    return output.getvalue()


def _flite_available():
    try:
        result = subprocess.run(["ffmpeg", "-hide_banner", "-filters"], capture_output=True, timeout=4)
        return result.returncode == 0 and b" flite " in result.stdout
    except (OSError, subprocess.TimeoutExpired):
        return False


def _whisper_path():
    value = os.getenv("THINKFRAME_FASTER_WHISPER_DIR")
    if value and Path(value).is_absolute() and all((Path(value) / f).is_file()
                                                for f in ("model.bin", "config.json", "tokenizer.json")):
        return value
    return None


class AudioModelRegistry:
    """Expose only local backends. Never resolve remote model identifiers."""

    def __init__(self):
        self._models = {}

    async def discover_models(self):
        models = {}

        def add(name, label, backend, capabilities):
            models[name] = AudioModelInfo(name, label, backend, capabilities, max_duration_seconds=MAX_SECONDS)

        if find_spec("numpy"):
            add("pcm-normalize", "PCM peak normalization", "numpy", ["audio_enhancement"])
        package = find_spec("faster_whisper")
        if (package and package.origin and find_spec("onnxruntime")
                and (Path(package.origin).parent / "assets/silero_vad_v6.onnx").is_file()):
            add("silero-vad", "Silero VAD", "silero_vad", ["voice_activity_detection"])
            if _whisper_path():
                add("local-whisper", "Local Whisper", "faster_whisper",
                    ["speech_to_text", "language_identification", "timestamp_generation"])
        if await asyncio.to_thread(_flite_available):
            add("flite", "Flite English", "flite", ["text_to_speech"])
        self._models = models
        return self.list_models()

    def get_model(self, model_id: str) -> Optional[AudioModelInfo]:
        return self._models.get(model_id)

    def list_models(self) -> list[AudioModelInfo]:
        return list(self._models.values())

    def get_compatible_models(
        self,
        capability: str,
        cpu_only: bool = False,
    ) -> list[AudioModelInfo]:
        """Get models compatible with a given capability."""
        results = []
        for model in self._models.values():
            if capability not in model.capabilities:
                continue
            if cpu_only and model.requires_gpu:
                continue
            results.append(model)
        return results


class SpeechToTextProcessor:
    """Processes audio for speech recognition."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry
        self._lock = asyncio.Lock()

    async def transcribe(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        language: Optional[str] = None,
        task: Literal["transcribe", "translate"] = "transcribe",
        word_timestamps: bool = True,
        vad_filter: bool = True,
        temperature: float = 0.0,
        initial_prompt: Optional[str] = None,
    ) -> TranscriptionResult:
        """Transcribe audio to text."""
        if model_id is None:
            models = self._registry.get_compatible_models("speech_to_text", cpu_only=False)
            if not models:
                raise HTTPException(404, "No speech-to-text model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "speech_to_text" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support speech-to-text")

        if task not in ("transcribe", "translate") or not 0 <= temperature <= 1:
            raise HTTPException(422, "Invalid transcription parameters")
        async with self._lock:
            return await asyncio.to_thread(_recognize, audio_data, language=language, task=task,
                                           word_timestamps=word_timestamps, vad_filter=vad_filter,
                                           temperature=temperature, initial_prompt=initial_prompt)


def _recognize(data, *, identify=False, **options):
    path = _whisper_path()
    if not path:
        raise HTTPException(503, "Local Whisper weights unavailable")
    from faster_whisper import WhisperModel
    samples = _samples(data)
    engine = WhisperModel(path, device="cpu", compute_type="int8", cpu_threads=2, local_files_only=True)
    if identify:
        from faster_whisper.vad import get_speech_timestamps
        spans = get_speech_timestamps(samples)
        if not spans or not engine.model.is_multilingual:
            raise HTTPException(422, "Language detection requires speech and a multilingual model")
        language, probability, scores = engine.detect_language(audio=samples[spans[0]["start"]:])
        return LanguageIdResult(language, probability, [{"language": code, "confidence": score}
                                                      for code, score in scores if code != language][:5])
    stream, info = engine.transcribe(samples, **options)
    segments, words = [], []
    for segment in stream:
        segments.append(dict(start=segment.start, end=segment.end, text=segment.text,
                             confidence=math.exp(min(0, segment.avg_logprob))))
        words.extend(dict(word=w.word, start=w.start, end=w.end, confidence=w.probability)
                     for w in segment.words or [])
    confidence = sum(s["confidence"] for s in segments) / max(1, len(segments))
    return TranscriptionResult("".join(s["text"] for s in segments).strip(), confidence,
                               info.language, segments, len(samples) / RATE, words)


class TextToSpeechProcessor:
    """Processes text-to-speech synthesis."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry
        self._lock = asyncio.Lock()

    async def synthesize(
        self,
        text: str,
        model_id: Optional[str] = None,
        speaker: Optional[str] = None,
        language: str = "en",
        speed: float = 1.0,
        pitch: float = 1.0,
    ) -> TTSResult:
        """Synthesize speech from text."""
        if model_id is None:
            models = self._registry.get_compatible_models("text_to_speech")
            if not models:
                raise HTTPException(404, "No TTS model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "text_to_speech" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support TTS")

        if not text or len(text) > 5000:
            raise HTTPException(400, "Text too long (max 5000 characters)")

        if (language != "en" or speaker not in (None, "slt", "kal", "rms", "awb")
                or not 0.5 <= speed <= 2 or pitch != 1 or not text.strip() or "\x00" in text):
            raise HTTPException(422, "Unsupported Flite speech settings")
        return await asyncio.to_thread(_synthesize, text, speaker or "slt", float(speed))


def _synthesize(text, speaker, speed):
    # Text stays outside the filter expression and process arguments.
    with tempfile.TemporaryDirectory() as folder:
        Path(folder, "speech.txt").write_text(text, encoding="utf-8")
        try:
            result = subprocess.run([
                "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
                f"flite=textfile=speech.txt:voice={speaker}", "-af", f"atempo={speed}",
                "-t", str(MAX_SECONDS + 1), "-ar", str(RATE), "-ac", "1", "-f", "s16le", "pipe:1",
            ], cwd=folder, capture_output=True, timeout=30, check=True)
        except (OSError, subprocess.SubprocessError) as exc:
            raise HTTPException(503, "Local speech synthesis unavailable") from exc
    if not result.stdout or len(result.stdout) > RATE * 2 * MAX_SECONDS:
        raise HTTPException(422, "Empty or overlong speech output")
    data = _wav(result.stdout)
    return TTSResult(data, "wav", RATE, len(result.stdout) / (2 * RATE), hashlib.sha256(data).hexdigest())


class VoiceActivityDetector:
    """Detects voice activity in audio streams."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry

    async def detect(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        threshold: float = 0.5,
        min_speech_duration: float = 0.1,
        min_silence_duration: float = 0.5,
    ) -> VADResult:
        """Detect voice activity in audio."""
        if model_id is None:
            models = self._registry.get_compatible_models("voice_activity_detection")
            if not models:
                raise HTTPException(404, "No VAD model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "voice_activity_detection" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support VAD")

        if not (0 < threshold < 1 and 0 <= min_speech_duration <= MAX_SECONDS
                and 0 <= min_silence_duration <= MAX_SECONDS):
            raise HTTPException(422, "Invalid voice detection thresholds")

        def detect_segments():
            from faster_whisper.vad import VadOptions, get_speech_timestamps
            samples = _samples(audio_data)
            options = VadOptions(threshold=threshold, min_speech_duration_ms=round(min_speech_duration * 1000),
                                 min_silence_duration_ms=round(min_silence_duration * 1000))
            spans = get_speech_timestamps(samples, options, sampling_rate=RATE)
            total = sum(span["end"] - span["start"] for span in spans)
            return VADResult([dict(start=s["start"] / RATE, end=s["end"] / RATE) for s in spans],
                             total / RATE, (len(samples) - total) / RATE)

        return await asyncio.to_thread(detect_segments)


class SpeakerDiarizer:
    """Performs speaker diarization on audio."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry

    async def diarize(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        num_speakers: Optional[int] = None,
        min_speakers: int = 1,
        max_speakers: int = 10,
    ) -> DiarizationResult:
        """Perform speaker diarization on audio."""
        if model_id is None:
            models = self._registry.get_compatible_models("speaker_diarization")
            if not models:
                raise HTTPException(404, "No diarization model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "speaker_diarization" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support diarization")

        raise HTTPException(503, "No local diarization backend configured")


class LanguageIdentifier:
    """Identifies language from audio."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry

    async def identify(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        top_k: int = 3,
    ) -> LanguageIdResult:
        """Identify language from audio."""
        if model_id is None:
            models = self._registry.get_compatible_models("language_identification")
            if not models:
                raise HTTPException(404, "No language identification model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "language_identification" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support language identification")

        return await asyncio.to_thread(_recognize, audio_data, identify=True)


class AudioEnhancer:
    """Enhances audio quality."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry

    async def enhance(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        operations: list[str] = None,
    ) -> EnhancedAudioResult:
        """Enhance audio quality."""
        if model_id is None:
            models = self._registry.get_compatible_models("audio_enhancement")
            if not models:
                raise HTTPException(404, "No enhancement model available")
            model_id = models[0].model_id

        model = self._registry.get_model(model_id)
        if not model or "audio_enhancement" not in model.capabilities:
            raise HTTPException(400, f"Model {model_id} does not support enhancement")

        if operations is not None and operations != ["normalization"]:
            raise HTTPException(422, "Only PCM peak normalization is available")

        def normalize():
            import numpy as np
            samples = _samples(audio_data)
            peak = float(np.abs(samples).max())
            if not peak:
                return EnhancedAudioResult(audio_data, "wav", RATE, [])
            raw = np.rint(samples / peak * 32767).astype("<i2").tobytes()
            return EnhancedAudioResult(_wav(raw), "wav", RATE, ["normalization"])

        return await asyncio.to_thread(normalize)


class AudioProcessor:
    """Main audio processing orchestrator."""

    def __init__(self, model_registry: AudioModelRegistry):
        self._registry = model_registry
        self._stt = SpeechToTextProcessor(model_registry)
        self._tts = TextToSpeechProcessor(model_registry)
        self._vad = VoiceActivityDetector(model_registry)
        self._diarizer = SpeakerDiarizer(model_registry)
        self._lang_id = LanguageIdentifier(model_registry)
        self._enhancer = AudioEnhancer(model_registry)

    async def transcribe(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        language: Optional[str] = None,
        **kwargs,
    ) -> TranscriptionResult:
        return await self._stt.transcribe(audio_data, model_id, language=language, **kwargs)

    async def synthesize(
        self,
        text: str,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> TTSResult:
        return await self._tts.synthesize(text, model_id, **kwargs)

    async def detect_voice_activity(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> VADResult:
        return await self._vad.detect(audio_data, model_id, **kwargs)

    async def diarize(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> DiarizationResult:
        return await self._diarizer.diarize(audio_data, model_id, **kwargs)

    async def identify_language(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> LanguageIdResult:
        return await self._lang_id.identify(audio_data, model_id, **kwargs)

    async def enhance_audio(
        self,
        audio_data: bytes,
        model_id: Optional[str] = None,
        **kwargs,
    ) -> EnhancedAudioResult:
        return await self._enhancer.enhance(audio_data, model_id, **kwargs)


_audio_model_registry: AudioModelRegistry | None = None
_audio_processor: AudioProcessor | None = None


async def get_audio_model_registry() -> AudioModelRegistry:
    global _audio_model_registry
    if _audio_model_registry is None:
        registry = AudioModelRegistry()
        await registry.discover_models()
        _audio_model_registry = registry
    return _audio_model_registry


async def get_audio_processor() -> AudioProcessor:
    global _audio_processor
    if _audio_processor is None:
        registry = await get_audio_model_registry()
        _audio_processor = AudioProcessor(registry)
    return _audio_processor


# FastAPI helper functions
async def transcribe_audio(
    audio_data: bytes,
    model_id: Optional[str] = None,
    language: Optional[str] = None,
    task: Literal["transcribe", "translate"] = "transcribe",
    word_timestamps: bool = True,
    vad_filter: bool = True,
    temperature: float = 0.0,
    initial_prompt: Optional[str] = None,
) -> TranscriptionResult:
    processor = await get_audio_processor()
    return await processor.transcribe(
        audio_data=audio_data,
        model_id=model_id,
        language=language,
        task=task,
        word_timestamps=word_timestamps,
        vad_filter=vad_filter,
        temperature=temperature,
        initial_prompt=initial_prompt,
    )


async def synthesize_speech(
    text: str,
    model_id: Optional[str] = None,
    speaker: Optional[str] = None,
    language: str = "en",
    speed: float = 1.0,
    pitch: float = 1.0,
) -> TTSResult:
    processor = await get_audio_processor()
    return await processor.synthesize(text, model_id, speaker=speaker, language=language, speed=speed, pitch=pitch)


async def detect_voice_activity(
    audio_data: bytes,
    model_id: Optional[str] = None,
    threshold: float = 0.5,
    min_speech_duration: float = 0.1,
    min_silence_duration: float = 0.5,
) -> VADResult:
    processor = await get_audio_processor()
    return await processor.detect_voice_activity(audio_data, model_id, threshold=threshold,
                                                 min_speech_duration=min_speech_duration, min_silence_duration=min_silence_duration)


async def diarize_audio(
    audio_data: bytes,
    model_id: Optional[str] = None,
    num_speakers: Optional[int] = None,
    min_speakers: int = 1,
    max_speakers: int = 10,
) -> DiarizationResult:
    processor = await get_audio_processor()
    return await processor.diarize(audio_data, model_id, num_speakers=num_speakers, min_speakers=min_speakers, max_speakers=max_speakers)


async def identify_audio_language(
    audio_data: bytes,
    model_id: Optional[str] = None,
) -> LanguageIdResult:
    processor = await get_audio_processor()
    return await processor.identify_language(audio_data, model_id)


async def enhance_audio(
    audio_data: bytes,
    model_id: Optional[str] = None,
    operations: Optional[list[str]] = None,
) -> EnhancedAudioResult:
    processor = await get_audio_processor()
    return await processor.enhance_audio(audio_data, model_id, operations=operations)


async def discover_audio_models() -> list[AudioModelInfo]:
    registry = await get_audio_model_registry()
    return registry.list_models()


async def get_compatible_audio_models(
    capability: str,
    cpu_only: bool = False,
) -> list[AudioModelInfo]:
    registry = await get_audio_model_registry()
    return registry.get_compatible_models(capability, cpu_only)