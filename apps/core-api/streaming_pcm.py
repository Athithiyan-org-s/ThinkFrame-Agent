"""Exact finite PCM manifests without retaining a complete source in memory.

This is the independently consented captions-stream operation. Existing short
and captions-long contracts retain their original byte, time and attempt bounds.
"""
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
from hashlib import sha256
import os
from pathlib import Path
import re
import stat
import struct
import tempfile

OPERATION = "captions-stream"
SCHEMA = "thinkframe.neural-pcm-streaming.v2"
MANIFEST_SCHEMA = "thinkframe.pcm-stream-manifest.v2"
CHILD_SCHEMA = "thinkframe.neural-pcm-caption.v2"
CAPABILITY = "pcm_stream_ctc_v2"
MAX_SOURCE_BYTES = 33554432
MAX_CHUNK_BYTES = 4194304
MAX_DURATION_MS = 600000
MAX_CHUNKS = 30
MAX_OUTPUT_BYTES = 262144
MAX_CUES = 2048
SPOOL_WORKING_BYTES = 33554432
CPU_SECONDS = 180
WALL_SECONDS = 100
FAMILIES = {"speech-caption-srt", "speech-caption-vtt"}
_spool_slot = asyncio.Lock()


class SpoolUnavailable(ValueError):
    def __init__(self, message, status=503):
        super().__init__(message)
        self.status = status if type(status) is int and status in {401, 403, 409, 503} else 503


@dataclass(frozen=True)
class StreamPCM:
    container: str
    rate: int
    channels: int
    width: int
    frames: int
    data_offset: int
    data_bytes: int

    @property
    def maximum_frames(self):
        return min(20 * self.rate, (MAX_CHUNK_BYTES - 44) // (self.channels * self.width))

    def chunk_bytes(self, stream, start, end):
        if (type(start) is not int or type(end) is not int or not 0 <= start < end <= self.frames
                or end - start > self.maximum_frames):
            raise ValueError("PCM chunk is outside its reviewed source range")
        stride = self.channels * self.width
        stream.seek(self.data_offset + start * stride)
        samples = bytearray(stream.read((end - start) * stride))
        if len(samples) != (end - start) * stride:
            raise ValueError("Private PCM range is truncated")
        if self.container == "aiff":
            if self.width == 1:
                for index in range(len(samples)):
                    samples[index] ^= 128
            else:
                # Strided bytearray slices stay bounded by this one chunk;
                # never create one Python object per sample of a full source.
                for index in range(self.width // 2):
                    opposite = self.width - 1 - index
                    samples[index::self.width], samples[opposite::self.width] = (
                        samples[opposite::self.width], samples[index::self.width])
        padding = b"\0" if len(samples) & 1 else b""
        header = b"RIFF" + struct.pack("<I", 36 + len(samples) + len(padding)) + b"WAVEfmt "
        header += struct.pack("<IHHIIHH", 16, 1, self.channels, self.rate,
                              self.rate * stride, stride, self.width * 8)
        header += b"data" + struct.pack("<I", len(samples))
        return header + bytes(samples) + padding


def pcm_source(stream, size, mime):
    if type(size) is not int or not 44 <= size <= MAX_SOURCE_BYTES:
        raise ValueError("Streaming PCM source exceeds its reviewed storage ceiling")
    def read(offset, count):
        if not 0 <= offset <= size or not 0 <= count <= 32 or offset + count > size:
            raise ValueError("PCM container header is outside the source")
        stream.seek(offset)
        data = stream.read(count)
        if len(data) != count:
            raise ValueError("PCM container header is incomplete")
        return data
    header = read(0, 12)
    if mime == "audio/wav" and header[:4] == b"RIFF" and header[8:] == b"WAVE":
        container, order = "wav", "little"
    elif mime == "audio/aiff" and header[:4] == b"FORM" and header[8:] == b"AIFF":
        container, order = "aiff", "big"
    else:
        raise ValueError("Streaming captions support finite uncompressed WAV or AIFF")
    if int.from_bytes(header[4:8], order) + 8 != size:
        raise ValueError("PCM container size does not match its private source")
    offset, count = 12, 0
    common = data_range = None
    while offset < size:
        count += 1
        if count > 256:
            raise ValueError("PCM container structure exceeds its bound")
        record = read(offset, 8)
        tag = record[:4]
        length = int.from_bytes(record[4:], order)
        start, end = offset + 8, offset + 8 + length
        if end + (length & 1) > size:
            raise ValueError("PCM container chunk is truncated")
        if container == "wav" and tag == b"fmt ":
            if common is not None or length not in (16, 18):
                raise ValueError("Unsupported WAV format chunk")
            value = read(start, length)
            kind, channels, rate, byte_rate, alignment, bits = struct.unpack("<HHIIHH", value[:16])
            if (kind != 1 or bits not in (8, 16, 24, 32) or length == 18 and value[16:] != b"\0\0"
                    or alignment != channels * (bits // 8) or byte_rate != rate * alignment):
                raise ValueError("Only uncompressed integer PCM is supported")
            common = (rate, channels, bits // 8, None)
        elif container == "wav" and tag == b"data":
            if data_range is not None:
                raise ValueError("Multiple PCM timelines are unavailable")
            data_range = (start, length)
        elif container == "aiff" and tag == b"COMM":
            if common is not None or length != 18:
                raise ValueError("Unsupported AIFF sample profile")
            value = read(start, 18)
            channels = int.from_bytes(value[:2], "big")
            advertised = int.from_bytes(value[2:6], "big")
            bits = int.from_bytes(value[6:8], "big")
            exponent = int.from_bytes(value[8:10], "big")
            mantissa = int.from_bytes(value[10:], "big")
            if bits not in (8, 16, 24, 32) or not 0x400B <= exponent <= 0x400E or mantissa < 1 << 63:
                raise ValueError("Unsupported AIFF sample rate")
            rate, fraction = divmod(mantissa, 1 << (63 - (exponent - 16383)))
            if fraction:
                raise ValueError("Fractional PCM sample rates are unavailable")
            common = (rate, channels, bits // 8, advertised)
        elif container == "aiff" and tag == b"SSND":
            if data_range is not None or length < 8 or read(start, 8) != bytes(8):
                raise ValueError("Unsupported AIFF sound offset or block layout")
            data_range = (start + 8, length - 8)
        offset = end + (length & 1)
    if common is None or data_range is None:
        raise ValueError("PCM sample definition is missing")
    rate, channels, width, advertised = common
    if not 8000 <= rate <= 48000 or channels not in (1, 2) or width not in (1, 2, 3, 4):
        raise ValueError("Unsupported PCM sample profile")
    frames, remainder = divmod(data_range[1], channels * width)
    if remainder or advertised is not None and advertised != frames or not 20 * rate < frames <= 600 * rate:
        raise ValueError("Streaming captions require one complete 20–600 second PCM source")
    return StreamPCM(container, rate, channels, width, frames, data_range[0], data_range[1])


def manifest(stream, size, mime, digest):
    pcm = pcm_source(stream, size, mime)
    count = (pcm.frames + pcm.maximum_frames - 1) // pcm.maximum_frames
    if not 2 <= count <= MAX_CHUNKS:
        raise ValueError("Source exceeds the independently reviewable chunk count")
    chunks = []
    for ordinal in range(1, count + 1):
        start, end = (ordinal - 1) * pcm.frames // count, ordinal * pcm.frames // count
        chunk = pcm.chunk_bytes(stream, start, end)
        chunks.append({"ordinal": ordinal, "start_sample": start, "end_sample": end,
                       "input_bytes": len(chunk), "input_sha256": sha256(chunk).hexdigest()})
    return validate_manifest({"schema": MANIFEST_SCHEMA, "source_sha256": digest, "source_bytes": size,
        "container": pcm.container, "sample_rate": pcm.rate, "channels": pcm.channels, "sample_width": pcm.width,
        "frame_count": pcm.frames, "data_offset": pcm.data_offset, "data_bytes": pcm.data_bytes,
        "duration_ms": pcm.frames * 1000 // pcm.rate, "timeline_origin_sample": 0,
        "timeline_basis": "source_pcm_sample_offsets", "chunk_limit_ms": 20000,
        "maximum_chunk_input_bytes": MAX_CHUNK_BYTES, "chunk_count": count, "chunks": chunks})


def validate_manifest(value):
    keys = {"schema", "source_sha256", "source_bytes", "container", "sample_rate", "channels", "sample_width",
            "frame_count", "data_offset", "data_bytes", "duration_ms", "timeline_origin_sample", "timeline_basis",
            "chunk_limit_ms", "maximum_chunk_input_bytes", "chunk_count", "chunks"}
    if (not isinstance(value, dict) or set(value) != keys or value["schema"] != MANIFEST_SCHEMA
            or value["container"] not in ("wav", "aiff") or value["timeline_basis"] != "source_pcm_sample_offsets"
            or value["timeline_origin_sample"] != 0 or type(value["timeline_origin_sample"]) is not int
            or value["chunk_limit_ms"] != 20000 or value["maximum_chunk_input_bytes"] != MAX_CHUNK_BYTES
            or not isinstance(value["source_sha256"], str) or not re.fullmatch(r"[a-f0-9]{64}", value["source_sha256"])):
        raise ValueError("Invalid exact streaming PCM manifest")
    integers = keys - {"schema", "source_sha256", "container", "timeline_basis", "chunks"}
    if any(type(value[key]) is not int for key in integers):
        raise ValueError("PCM measurements must remain exact integers")
    rate, frames, count = value["sample_rate"], value["frame_count"], value["chunk_count"]
    channels, width = value["channels"], value["sample_width"]
    if (not 8000 <= rate <= 48000 or channels not in (1, 2) or width not in (1, 2, 3, 4)
            or not 44 <= value["source_bytes"] <= MAX_SOURCE_BYTES or not 20 * rate < frames <= 600 * rate
            or value["duration_ms"] != frames * 1000 // rate or value["data_bytes"] != frames * channels * width
            or value["data_bytes"] + (44 if value["container"] == "wav" else 54) > value["source_bytes"]
            or value["data_offset"] < 20 or value["data_offset"] + value["data_bytes"] > value["source_bytes"]
            or not isinstance(value["chunks"], list) or not 2 <= count <= MAX_CHUNKS or len(value["chunks"]) != count):
        raise ValueError("PCM source exceeds the reviewed streaming envelope")
    maximum = min(20 * rate, (MAX_CHUNK_BYTES - 44) // (channels * width))
    if count != (frames + maximum - 1) // maximum:
        raise ValueError("PCM source range count changed")
    for ordinal, chunk in enumerate(value["chunks"], 1):
        if (not isinstance(chunk, dict) or set(chunk) != {"ordinal", "start_sample", "end_sample", "input_bytes", "input_sha256"}
                or any(type(chunk[key]) is not int for key in ("ordinal", "start_sample", "end_sample", "input_bytes"))):
            raise ValueError("Invalid PCM range identity")
        start, end = (ordinal - 1) * frames // count, ordinal * frames // count
        size = (end - start) * channels * width
        if (chunk["ordinal"] != ordinal or chunk["start_sample"] != start or chunk["end_sample"] != end
                or end - start > maximum or chunk["input_bytes"] != 44 + size + (size & 1)
                or chunk["input_bytes"] > MAX_CHUNK_BYTES or not isinstance(chunk["input_sha256"], str)
                or not re.fullmatch(r"[a-f0-9]{64}", chunk["input_sha256"])):
            raise ValueError("Immutable PCM range or normalized input digest changed")
    return value


def child_contract(route):
    if route.family not in FAMILIES or route.device != "cpu":
        raise ValueError("Registered CPU caption deployment required")
    return {"schema": CHILD_SCHEMA, "family": route.family, "operation": "captions-pcm",
        "memory_mib": route.memory_mib, "source_bytes": MAX_CHUNK_BYTES, "caption_bytes": 0,
        "output_bytes": 16384, "output_mime": "text/vtt" if route.family.endswith("vtt") else "application/x-subrip",
        "wall_seconds": WALL_SECONDS, "cpu_seconds": CPU_SECONDS,
        "parameters": {"audio_ms": 20000, "words": 512, "cues": 128, "timing": "ctc-word-offsets",
                       "container": "pcm-wav", "generator_cpu_seconds": 20, "speech_cpu_seconds": 160,
                       "speech_wall_seconds": 80, "codec_delegation": False}}


def execution_contract(route, measured, seconds, delay, completion_seconds):
    validate_manifest(measured)
    child = child_contract(route)
    count = measured["chunk_count"]
    if (type(seconds) is not int or not 30 <= seconds <= 300 or type(delay) is not int or not 0 <= delay <= 180
            or type(completion_seconds) is not int or not 60 <= completion_seconds <= 3060
            or completion_seconds < count * WALL_SECONDS + 60 or delay != 0):
        raise ValueError("Review a completion window covering every bounded chunk plus source preparation; delayed streaming is unavailable")
    return {"schema": SCHEMA, "family": route.family, "operation": OPERATION, "memory_mib": route.memory_mib,
        "source_bytes": measured["source_bytes"], "caption_bytes": 0, "output_bytes": MAX_OUTPUT_BYTES,
        "output_mime": child["output_mime"], "checkpoint_bytes": count * 16384,
        "wall_seconds": count * WALL_SECONDS, "cpu_seconds": count * CPU_SECONDS,
        "request_seconds": seconds, "delay_seconds": delay, "completion_seconds": completion_seconds,
        "spool_bytes": measured["source_bytes"], "working_bytes": SPOOL_WORKING_BYTES,
        "chunk_attempt_limit": 1, "job_attempt_limit": 2, "aggregate_cues": MAX_CUES,
        "required_operation_capability": CAPABILITY, "manifest": measured, "chunk_execution_contract": child}


async def with_source_authority(operation, authorize):
    """Race bounded work with current authority, without granting any new work."""
    if authorize is None:
        return await operation()
    await authorize()

    async def observe():
        while True:
            await asyncio.sleep(5)
            await authorize()

    work = asyncio.create_task(operation())
    guard = asyncio.create_task(observe())
    try:
        await asyncio.wait((work, guard), return_when=asyncio.FIRST_COMPLETED)
        # An observed loss of authority wins over a simultaneous result.
        if guard.done():
            await guard
            raise RuntimeError("Source authorization monitor ended unexpectedly")
        result = await work
    finally:
        for task in (work, guard):
            if not task.done():
                task.cancel()
        await asyncio.gather(work, guard, return_exceptions=True)
    # Even a successful transfer or collected child is not a publication grant.
    if not guard.cancelled():
        guard.result()
    await authorize()
    return result


@asynccontextmanager
async def source_spool(client, headers, source, *, seconds=30, authorize=None):
    """One anonymous bounded spool per process; no public URLs or full bytearray."""
    expected = source["size"]
    if (source["mime"] not in ("audio/wav", "audio/aiff") or type(expected) is not int
            or not isinstance(source.get("path"), str)
            or not re.fullmatch(r"[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.(wav|aiff)", source["path"])
            or not 44 <= expected <= MAX_SOURCE_BYTES or _spool_slot.locked()):
        raise SpoolUnavailable("Private PCM spool is unavailable")
    root = Path(os.getenv("THINKFRAME_MEDIA_SPOOL_DIR", "/tmp"))
    if not root.is_absolute() or root.resolve(strict=True) != root or not root.is_dir():
        raise SpoolUnavailable("Private PCM spool is unavailable")
    volume = os.statvfs(root)
    if volume.f_bavail * volume.f_frsize < expected + 1048576:
        raise SpoolUnavailable("Private PCM spool capacity is unavailable")
    async with _spool_slot:
        with tempfile.TemporaryFile(mode="w+b", dir=root, prefix="thinkframe-pcm-") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 0 or info.st_uid != os.getuid() or info.st_mode & 0o077:
                raise SpoolUnavailable("Private PCM spool is unavailable")
            measured = 0
            digest = sha256()
            async def download():
                nonlocal measured
                async with client.stream("GET",
                    "/storage/v1/object/authenticated/thinkframe-media/" + source["path"],
                    headers={**headers, "Accept-Encoding": "identity", "Cache-Control": "no-cache"},
                    follow_redirects=False) as response:
                    declared = response.headers.get("content-length")
                    if response.status_code in (401, 403):
                        raise SpoolUnavailable("Private PCM source authorization is no longer available", response.status_code)
                    if (response.status_code != 200 or response.headers.get("content-type", "").split(";", 1)[0].strip().lower() != source["mime"]
                            or response.headers.get("content-encoding", "identity").lower() != "identity"
                            or declared is not None and (len(declared) > 10 or not declared.isdecimal() or int(declared) != expected)):
                        raise SpoolUnavailable("Private PCM source is unavailable or changed", 409)
                    async for block in response.aiter_raw(chunk_size=65536):
                        measured += len(block)
                        if measured > expected:
                            raise SpoolUnavailable("Private PCM source length changed", 409)
                        stream.write(block)
                        digest.update(block)
            async with asyncio.timeout(seconds):
                await with_source_authority(download, authorize)
            if measured != expected:
                raise SpoolUnavailable("Private PCM source length changed", 409)
            stream.flush()
            stream.seek(0)
            yield stream, digest.hexdigest()
