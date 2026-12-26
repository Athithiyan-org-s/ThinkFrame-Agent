"""Bounded sampled video intervals inside the registered neural child.

Container declarations establish selected stream presence. Decoded frame PTS
and contiguous PCM sample clocks come from the same FFmpeg passes as the bytes.
No file duration, subtitle alignment or continuous comprehension is inferred.
"""
import base64
import contextlib
import ctypes
from fractions import Fraction
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import re
import resource
import selectors
import signal
import subprocess
import sys
from time import monotonic
import wave


MIMES = {"video/mp4": "mov", "video/quicktime": "mov", "video/webm": "matroska", "video/x-matroska": "matroska"}
QUESTION = "Describe the visible content in this sampled frame."
OUTPUT_LIMIT = 8192


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def execution_contract(route, source, interval):
    if (route.get("family") != "video-understanding" or route.get("speech_device") != "cpu"
            or not isinstance(source, dict) or source.get("mime") not in MIMES
            or not re.fullmatch(r"[a-f0-9]{64}", source.get("sha256", ""))
            or not isinstance(interval, dict)
            or set(interval) != {"ordinal", "start_ms", "end_ms", "input_sha256", "input_bytes"}
            or any(type(interval[key]) is not int for key in ("ordinal", "start_ms", "end_ms", "input_bytes"))
            or not 1 <= interval["ordinal"] <= 6 or not 44 <= interval["input_bytes"] <= 4194304
            or interval["start_ms"] != (interval["ordinal"]-1)*20000
            or interval["end_ms"] != interval["ordinal"]*20000
            or interval["input_sha256"] != source["sha256"]):
        raise ValueError("Invalid exact source interval")
    return {"schema": "thinkframe.neural-video-interval.v1", "family": "video-understanding",
        "operation": "video-intervals", "memory_mib": route["memory_mib"],
        "source_bytes": interval["input_bytes"], "caption_bytes": 0, "source_mime": source["mime"],
        "source_sha256": source["sha256"], "interval": interval, "output_bytes": OUTPUT_LIMIT,
        "output_mime": "text/plain", "wall_seconds": 330, "cpu_seconds": 660,
        "parameters": {"question": QUESTION, "input_tokens": 128, "new_tokens": 40, "sample": False,
            "frames": 6, "frame_width": 384, "frame_height": 384, "sample_interval_ms": 4000,
            "source_pixels": 4194304, "audio_sample_rate": 16000, "audio_channels": 1,
            "audio_pcm_bits": 16, "audio_words": 512, "audio_cues": 128,
            "timing": "source_pts_and_ctc_pcm_offsets", "continuous_comprehension": False}}


def _atoms(raw, first, last):
    count = 0
    while first < last:
        count += 1
        if count > 4096 or first+8 > last:
            raise ValueError("Unsupported movie atom inventory")
        size = int.from_bytes(raw[first:first+4], "big")
        name = raw[first+4:first+8]
        header = 8
        if size == 1:
            if first+16 > last:
                raise ValueError("Truncated movie atom")
            size = int.from_bytes(raw[first+8:first+16], "big")
            header = 16
        elif size == 0:
            size = last-first
        if size < header or first+size > last:
            raise ValueError("Invalid movie atom extent")
        yield name, first+header, first+size
        first += size


def _vint(raw, offset, *, identity=False):
    if offset >= len(raw) or raw[offset] == 0:
        raise ValueError("Invalid Matroska integer")
    width = 1
    mask = 128
    while not raw[offset] & mask:
        width += 1
        mask >>= 1
    if width > (4 if identity else 8) or offset+width > len(raw):
        raise ValueError("Unsupported Matroska integer")
    value = int.from_bytes(raw[offset:offset+width], "big")
    if not identity:
        value &= (1 << (7*width))-1
        if value == (1 << (7*width))-1:
            value = None
    return value, offset+width


def _elements(raw, first, last, *, segment=False):
    count = 0
    while first < last:
        count += 1
        if count > 4096:
            raise ValueError("Matroska element inventory exceeded")
        identity, at = _vint(raw, first, identity=True)
        size, start = _vint(raw, at)
        if size is None:
            if not segment or identity != 0x18538067:
                raise ValueError("Unsupported unknown-size Matroska element")
            size = last-start
        if start+size > last:
            raise ValueError("Truncated Matroska element")
        yield identity, start, start+size
        first = start+size


def source_streams(raw, mime):
    """Bounded structural parsing; untrusted decoder log text is no authority."""
    kinds = []
    if mime in {"video/mp4", "video/quicktime"}:
        if len(raw) < 16 or raw[4:8] != b"ftyp":
            raise ValueError("Unsupported movie container")
        movies = [(first, last) for name, first, last in _atoms(raw, 0, len(raw)) if name == b"moov"]
        if len(movies) != 1:
            raise ValueError("One uncompressed movie index is required")
        tracks = [(first, last) for name, first, last in _atoms(raw, *movies[0]) if name == b"trak"]
        if not 1 <= len(tracks) <= 16:
            raise ValueError("Unsupported movie track count")
        for track in tracks:
            media = [(first, last) for name, first, last in _atoms(raw, *track) if name == b"mdia"]
            if len(media) != 1:
                raise ValueError("Ambiguous movie track")
            handlers = [(first, last) for name, first, last in _atoms(raw, *media[0]) if name == b"hdlr"]
            if len(handlers) != 1 or handlers[0][1]-handlers[0][0] < 24:
                raise ValueError("Movie stream handler is missing")
            first, _ = handlers[0]
            kinds.append(raw[first+8:first+12])
        return {"video": b"vide" in kinds, "audio": b"soun" in kinds}
    if mime not in {"video/webm", "video/x-matroska"} or raw[:4] != bytes.fromhex("1a45dfa3"):
        raise ValueError("Unsupported video source format")
    segments = [(first, last) for identity, first, last in _elements(raw, 0, len(raw), segment=True)
                if identity == 0x18538067]
    if len(segments) != 1:
        raise ValueError("One Matroska segment is required")
    tracks = None
    # Tracks must precede any unsupported unknown-size cluster. This restricted
    # layout is disclosed as a decoder limit; no stream/duration is invented.
    for identity, first, last in _elements(raw, *segments[0]):
        if identity == 0x1654AE6B:
            tracks = (first, last)
            break
    if tracks is None:
        raise ValueError("Matroska track declarations unavailable")
    entries = [(first, last) for identity, first, last in _elements(raw, *tracks) if identity == 0xAE]
    if not 1 <= len(entries) <= 16:
        raise ValueError("Unsupported Matroska track count")
    for entry in entries:
        values = [(first, last) for identity, first, last in _elements(raw, *entry) if identity == 0x83]
        if len(values) != 1 or not 1 <= values[0][1]-values[0][0] <= 8:
            raise ValueError("Matroska track type is missing")
        kinds.append(int.from_bytes(raw[values[0][0]:values[0][1]], "big"))
    return {"video": 1 in kinds, "audio": 2 in kinds}


def _run_codec(arguments, raw, maximum):
    """Bound every pipe while the existing neural process group owns the child."""
    command = [sys.executable, __file__, "codec", str(os.getpid()), *arguments]
    proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    output = bytearray()
    error = bytearray()
    sent = 0
    deadline = monotonic()+25
    try:
        with selectors.DefaultSelector() as selected:
            for stream, operation, tag in ((proc.stdin, selectors.EVENT_WRITE, "input"),
                    (proc.stdout, selectors.EVENT_READ, "output"), (proc.stderr, selectors.EVENT_READ, "error")):
                os.set_blocking(stream.fileno(), False)
                selected.register(stream, operation, tag)
            while selected.get_map():
                remaining = deadline-monotonic()
                if remaining <= 0:
                    raise TimeoutError("Video decoder deadline exceeded")
                for key, _ in selected.select(remaining):
                    stream = key.fileobj
                    if key.data == "input":
                        sent += os.write(stream.fileno(), raw[sent:sent+65536])
                        if sent == len(raw):
                            selected.unregister(stream)
                            stream.close()
                    else:
                        part = os.read(stream.fileno(), 65536)
                        if not part:
                            selected.unregister(stream)
                            stream.close()
                            continue
                        target = output if key.data == "output" else error
                        bound = maximum if key.data == "output" else 262144
                        if len(target)+len(part) > bound:
                            raise ValueError("Video decoder output exceeded the approved bound")
                        target.extend(part)
            if proc.wait(timeout=max(0.01, deadline-monotonic())) != 0:
                raise ValueError("The declared video stream could not be decoded")
        return bytes(output), error.decode("utf-8", errors="replace")
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            with contextlib.suppress(OSError):
                stream.close()


def _input_arguments(mime):
    args = ["-hide_banner", "-loglevel", "info", "-nostats", "-nostdin", "-copyts",
            "-protocol_whitelist", "pipe", "-threads", "1", "-filter_threads", "1", "-max_pixels", "4194304",
            "-f", MIMES[mime]]
    if MIMES[mime] == "mov":
        args += ["-enable_drefs", "0"]
    return args+["-i", "pipe:0", "-sn", "-dn", "-map_metadata", "-1"]


def measured_frames(raw, mime, interval):
    first, last = interval["start_ms"]//1000, interval["end_ms"]//1000
    filters = (f"select='gte(t,{first})*lt(t,{last})*(isnan(prev_selected_t)+gte(t-prev_selected_t,4))',"
        "scale=384:384:force_original_aspect_ratio=decrease,pad=384:384:(ow-iw)/2:(oh-ih)/2,showinfo")
    stride = 384*384*3
    pixels, log = _run_codec(_input_arguments(mime)+["-map", "0:v:0", "-an", "-vf", filters,
        "-frames:v", "6", "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"], raw, 6*stride)
    rows = re.findall(r"\[Parsed_showinfo_[^\]]+\]\s+n:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:", log)
    bases = re.findall(r"\[Parsed_showinfo_[^\]]+\] config in time_base:\s*(\d+)/(\d+)", log)
    if len(pixels)%stride or len(rows) != len(pixels)//stride or pixels and len(bases) != 1:
        raise ValueError("Video frame timestamps are unavailable")
    if not pixels:
        return []
    numerator, denominator = map(int, bases[0])
    if not 1 <= numerator <= 1000000000 or not 1 <= denominator <= 1000000000:
        raise ValueError("Invalid decoded video time base")
    frames = []
    prior = None
    for index, (ordinal, pts) in enumerate(rows):
        pts = int(pts)
        clock = Fraction(pts*numerator*1000, denominator)
        if (int(ordinal) != index or not 0 <= pts <= 9007199254740991
                or not interval["start_ms"] <= clock < interval["end_ms"]
                or prior is not None and clock-prior < 4000):
            raise ValueError("Decoded frame lies outside its exact source interval")
        frames.append(({"ordinal": index+1, "pts": pts, "time_base_num": numerator,
            "time_base_den": denominator, "pts_ms": clock.numerator//clock.denominator},
            pixels[index*stride:(index+1)*stride]))
        prior = clock
    return frames


def measured_audio(raw, mime, interval):
    first, last = interval["start_ms"]//1000, interval["end_ms"]//1000
    filters = ("aformat=sample_fmts=s16:sample_rates=16000:channel_layouts=mono,"
               f"atrim=start={first}:end={last},asettb=1/16000,ashowinfo")
    pcm, log = _run_codec(_input_arguments(mime)+["-map", "0:a:0", "-vn", "-af", filters,
        "-ac", "1", "-ar", "16000", "-f", "s16le", "pipe:1"], raw, 640000)
    rows = re.findall(r"\[Parsed_ashowinfo_[^\]]+\]\s+n:\s*(\d+)\s+pts:\s*(-?\d+)\s+pts_time:[^\r\n]*?rate:16000\s+nb_samples:(\d+)", log)
    if len(pcm)%2:
        raise ValueError("Incomplete decoded PCM sample")
    samples = len(pcm)//2
    if samples == 0:
        if rows:
            raise ValueError("Unexpected decoded audio clock")
        return None, None
    if not rows:
        raise ValueError("Decoded audio clock is unavailable")
    offset = None
    measured = 0
    for index, (ordinal, pts, count) in enumerate(rows):
        pts, count = int(pts), int(count)
        if offset is None:
            offset = pts
        if int(ordinal) != index or pts != offset+measured or not 1 <= count <= samples:
            raise ValueError("Discontinuous source audio cannot be realigned implicitly")
        measured += count
    if (measured != samples or offset*1000 < interval["start_ms"]*16000
            or (offset+samples)*1000 > interval["end_ms"]*16000):
        raise ValueError("Audio sample clock exceeds the approved source range")
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(16000)
        wav.writeframes(pcm)
    return buffer.getvalue(), {"sample_count": samples, "start_sample": offset, "end_sample": offset+samples}


def understand_interval(root, device, route, source, contract, transcribe, make_cues):
    from PIL import Image
    from transformers import BlipForQuestionAnswering, BlipProcessor

    raw = base64.b64decode(source["data"], validate=True)
    interval = contract["interval"]
    if (len(raw) != interval["input_bytes"] or sha256(raw).hexdigest() != interval["input_sha256"]
            or not re.fullmatch(r"[a-f0-9]{64}", source["token"])):
        raise ValueError("The exact private source bytes changed")
    streams = source_streams(raw, source["mime"])
    if not streams["video"]:
        raise ValueError("The selected source has no declared video stream")
    selected = measured_frames(raw, source["mime"], interval)
    frames = []
    if selected:
        processor = BlipProcessor.from_pretrained(root, local_files_only=True)
        model = BlipForQuestionAnswering.from_pretrained(root, local_files_only=True, use_safetensors=True).eval().to(device)
        for identity, pixels in selected:
            frame = Image.frombytes("RGB", (384, 384), pixels)
            batch = processor(images=frame, text=QUESTION, return_tensors="pt")
            if batch.input_ids.shape[-1] > 128:
                raise ValueError("Video frame prompt exceeds the registered limit")
            ids = model.generate(pixel_values=batch.pixel_values.to(device), input_ids=batch.input_ids.to(device),
                attention_mask=batch.attention_mask.to(device), max_new_tokens=40, do_sample=False)
            answer = " ".join(processor.decode(ids[0], skip_special_tokens=True).split())
            if not answer or not answer.isprintable() or len(answer.encode("utf-8")) > 384:
                raise ValueError("Invalid sampled frame answer")
            frames.append({**identity, "answer": answer})
    audio = {"state": "empty", "sample_rate": 16000, "sample_count": 0, "start_sample": None,
        "end_sample": None, "pcm_sha256": None, "timing": "ctc_relative_to_extracted_pcm", "language": None, "cues": []}
    if streams["audio"]:
        wav, clock = measured_audio(raw, source["mime"], interval)
        if wav is not None:
            audio.update(**clock, pcm_sha256=sha256(wav).hexdigest())
            if clock["sample_count"] < 4000:
                audio["state"] = "short"
            else:
                derived = {"token": source["token"], "mime": "audio/wav", "sha256": audio["pcm_sha256"],
                           "data": base64.b64encode(wav).decode("ascii")}
                # Only a complete speech response proves that its supervised
                # process released. A closed socket or invalid response marker
                # must abort this attempt rather than publish a false release.
                timing = transcribe(route, derived, timed=True)
                try:
                    cues = make_cues(timing)
                    audio.update(state="timed", language=timing.get("language"), cues=[
                        {"ordinal": index, "start_ms": first, "end_ms": last, "text": text}
                        for index, (first, last, text) in enumerate(cues, 1)])
                except ValueError:
                    # Private frame/clock evidence survives, but this range
                    # cannot authorize a complete parent result without speech.
                    audio["state"] = "untranscribed"
    document = {"schema": "thinkframe.video-interval-evidence.v1", "source_token": source["token"],
        "source_sha256": source["sha256"], "interval": interval, "model_digest": route["digest"],
        "speech_digest": route["speech_digest"], "device": route["device"],
        "coverage": "bounded_source_pts_window", "continuous_comprehension": False,
        "full_source_duration_known": False, "complete": audio["state"] in {"timed", "empty"},
        "frames": frames, "audio": audio}
    content = (f"Source {source['token']}\nSHA-256 {source['sha256']}\n"+canonical(document)).encode("utf-8")
    if not 44 <= len(content) <= OUTPUT_LIMIT:
        raise ValueError("Video interval evidence exceeds private checkpoint storage")
    return content


def codec(parent, arguments):
    if not 1 <= parent == os.getppid() or not arguments or len(arguments) > 64:
        raise ValueError("Invalid video codec parent")
    library = ctypes.CDLL(None, use_errno=True)
    if library.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
        raise RuntimeError("Video codec parent-death protection unavailable")
    resource.setrlimit(resource.RLIMIT_CPU, (50, 60))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    import imageio_ffmpeg
    executable = imageio_ffmpeg.get_ffmpeg_exe()
    os.execv(executable, [executable, *arguments])


if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "codec":
        codec(int(sys.argv[2]), sys.argv[3:])
    else:
        raise SystemExit("Only bounded internal decoder execution is supported")
