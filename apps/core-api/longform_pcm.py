"""Bounded PCM chunk identities for separately reviewed long-form captions.

Only uncompressed WAV and AIFF are supported here. Source sample ranges are
measured from the actual file; compressed media, inferred container clocks and
synthetic subtitle alignment are deliberately outside this contract.
"""
from dataclasses import dataclass
from hashlib import sha256
import struct


MAX_SOURCE_BYTES = 4194304
MAX_DURATION_SECONDS = 120
CHUNK_SECONDS = 20
MAX_CHUNKS = 6
MAX_CHUNK_ATTEMPTS = 2
CAPTION_BYTES = 16384
PCM_SCHEMA = "thinkframe.pcm-chunks.v1"
LONGFORM_SCHEMA = "thinkframe.neural-longform-execution.v1"
LONGFORM_OPERATION = "captions-long"
CAPTION_FAMILIES = {"speech-caption-srt", "speech-caption-vtt"}


@dataclass(frozen=True)
class PCMSource:
    container: str
    rate: int
    channels: int
    width: int
    frames: int
    data_offset: int
    data_bytes: int

    def chunk_bytes(self, raw, start, end):
        if (type(start) is not int or type(end) is not int
                or not 0 <= start < end <= self.frames or end-start > CHUNK_SECONDS*self.rate):
            raise ValueError("Invalid immutable PCM range")
        stride = self.channels*self.width
        samples = raw[self.data_offset+start*stride:self.data_offset+end*stride]
        if len(samples) != (end-start)*stride:
            raise ValueError("PCM source range is truncated")
        if self.container == "aiff":
            if self.width == 1:
                samples = bytes(value ^ 128 for value in samples)
            else:
                samples = b"".join(samples[index:index+self.width][::-1]
                                   for index in range(0, len(samples), self.width))
        # RIFF PCM uses unsigned eight-bit samples and little-endian wider
        # samples. This reversible conversion does not resample the source.
        padding = b"\0" if len(samples) & 1 else b""
        header = b"RIFF" + struct.pack("<I", 36+len(samples)+len(padding)) + b"WAVEfmt "
        header += struct.pack("<IHHIIHH", 16, 1, self.channels, self.rate,
                              self.rate*stride, stride, self.width*8)
        header += b"data" + struct.pack("<I", len(samples))
        return header + samples + padding


def _chunks(raw, little):
    offset = 12
    count = 0
    while offset < len(raw):
        count += 1
        if count > 256 or offset+8 > len(raw):
            raise ValueError("Invalid PCM container chunks")
        size = int.from_bytes(raw[offset+4:offset+8], "little" if little else "big")
        start = offset+8
        end = start+size
        if end+(size & 1) > len(raw):
            raise ValueError("Truncated PCM container chunk")
        yield raw[offset:offset+4], start, end
        offset = end+(size & 1)


def pcm_source(raw, mime):
    """Measure a complete, finite PCM source without decoding arbitrary media."""
    if not isinstance(raw, bytes) or not 44 <= len(raw) <= MAX_SOURCE_BYTES:
        raise ValueError("Long-form source exceeds the private file bound")
    common = None
    data = None
    if mime == "audio/wav" and raw[:4] == b"RIFF" and raw[8:12] == b"WAVE":
        if int.from_bytes(raw[4:8], "little")+8 != len(raw):
            raise ValueError("WAV container length changed")
        container = "wav"
        for tag, start, end in _chunks(raw, True):
            if tag == b"fmt ":
                if common is not None or end-start not in (16, 18):
                    raise ValueError("Unsupported WAV format chunk")
                kind, channels, rate, byte_rate, alignment, bits = struct.unpack("<HHIIHH", raw[start:start+16])
                if (kind != 1 or bits not in (8, 16, 24, 32)
                        or end-start == 18 and raw[start+16:end] != b"\0\0"
                        or alignment != channels*(bits//8) or byte_rate != rate*alignment):
                    raise ValueError("Only uncompressed integer WAV PCM is supported")
                common = (rate, channels, bits//8, None)
            elif tag == b"data":
                if data is not None:
                    raise ValueError("Multiple WAV timelines are unsupported")
                data = (start, end-start)
    elif mime == "audio/aiff" and raw[:4] == b"FORM" and raw[8:12] == b"AIFF":
        if int.from_bytes(raw[4:8], "big")+8 != len(raw):
            raise ValueError("AIFF container length changed")
        container = "aiff"
        for tag, start, end in _chunks(raw, False):
            if tag == b"COMM":
                if common is not None or end-start != 18:
                    raise ValueError("Unsupported AIFF common chunk")
                channels = int.from_bytes(raw[start:start+2], "big")
                frames = int.from_bytes(raw[start+2:start+6], "big")
                bits = int.from_bytes(raw[start+6:start+8], "big")
                exponent = int.from_bytes(raw[start+8:start+10], "big")
                mantissa = int.from_bytes(raw[start+10:end], "big")
                if bits not in (8, 16, 24, 32) or not 0x400B <= exponent <= 0x400E or mantissa < 1 << 63:
                    raise ValueError("Unsupported AIFF integer sample profile")
                rate, fraction = divmod(mantissa, 1 << (63-(exponent-16383)))
                if fraction:
                    raise ValueError("Fractional AIFF sample rates are unsupported")
                common = (rate, channels, bits//8, frames)
            elif tag == b"SSND":
                if data is not None or end-start < 8 or raw[start:start+8] != bytes(8):
                    raise ValueError("Unsupported AIFF sound offset or block layout")
                data = (start+8, end-start-8)
    else:
        raise ValueError("Long-form captions require uncompressed WAV or AIFF")
    if common is None or data is None:
        raise ValueError("PCM format or sample data is missing")
    rate, channels, width, advertised_frames = common
    if not 8000 <= rate <= 48000 or channels not in (1, 2) or width not in (1, 2, 3, 4):
        raise ValueError("Unsupported PCM sample profile")
    frames, remainder = divmod(data[1], channels*width)
    if (remainder or advertised_frames is not None and frames != advertised_frames
            or not CHUNK_SECONDS*rate < frames <= MAX_DURATION_SECONDS*rate):
        raise ValueError("Long-form captions require a complete 20–120 second PCM source")
    return PCMSource(container, rate, channels, width, frames, data[0], data[1])


def pcm_manifest(raw, mime):
    source = pcm_source(raw, mime)
    count = (source.frames+CHUNK_SECONDS*source.rate-1)//(CHUNK_SECONDS*source.rate)
    if not 2 <= count <= MAX_CHUNKS:
        raise ValueError("PCM chunk count exceeds the reviewed bound")
    chunks = []
    for ordinal in range(1, count+1):
        # Balanced contiguous ranges prevent an unusably tiny trailing chunk.
        start = (ordinal-1)*source.frames//count
        end = ordinal*source.frames//count
        data = source.chunk_bytes(raw, start, end)
        chunks.append({"ordinal": ordinal, "start_sample": start, "end_sample": end,
                       "input_bytes": len(data), "input_sha256": sha256(data).hexdigest()})
    return {
        "schema": PCM_SCHEMA, "source_sha256": sha256(raw).hexdigest(), "source_bytes": len(raw),
        "container": source.container, "sample_rate": source.rate, "channels": source.channels,
        "sample_width": source.width, "frame_count": source.frames,
        "data_offset": source.data_offset, "data_bytes": source.data_bytes,
        "duration_ms": source.frames*1000//source.rate,
        "timeline_origin_sample": 0, "timeline_basis": "source_pcm_sample_offsets",
        "chunk_limit_ms": 20000, "chunk_count": count, "chunks": chunks,
    }


def longform_execution_contract(route, manifest, seconds, delay):
    """Separate aggregate consent; never widen the existing short contract."""
    from neural_media import media_execution_contract

    if (route.family not in CAPTION_FAMILIES or route.device != "cpu"
            or type(seconds) is not int or not 30 <= seconds <= 300
            or type(delay) is not int or not 0 <= delay <= 180 or seconds-delay < 30):
        raise ValueError("Invalid long-form media execution window")
    validate_manifest(manifest)
    chunk_contract = media_execution_contract(route, "captions")
    count = manifest["chunk_count"]
    return {
        "schema": LONGFORM_SCHEMA, "family": route.family, "operation": LONGFORM_OPERATION,
        "memory_mib": route.memory_mib, "source_bytes": manifest["source_bytes"], "caption_bytes": 0,
        "output_bytes": CAPTION_BYTES, "output_mime": chunk_contract["output_mime"],
        "wall_seconds": count*MAX_CHUNK_ATTEMPTS*chunk_contract["wall_seconds"],
        "cpu_seconds": count*MAX_CHUNK_ATTEMPTS*chunk_contract["cpu_seconds"],
        "request_seconds": seconds, "delay_seconds": delay,
        "checkpoint_bytes": count*CAPTION_BYTES, "chunk_attempt_limit": MAX_CHUNK_ATTEMPTS,
        "job_attempt_limit": 2, "aggregate_cues": 128, "manifest": manifest,
        "chunk_execution_contract": chunk_contract,
    }


def validate_manifest(value):
    keys = {"schema", "source_sha256", "source_bytes", "container", "sample_rate", "channels", "sample_width",
            "frame_count", "data_offset", "data_bytes", "duration_ms", "timeline_origin_sample", "timeline_basis",
            "chunk_limit_ms", "chunk_count", "chunks"}
    import re
    if (not isinstance(value, dict) or set(value) != keys or value["schema"] != PCM_SCHEMA
            or value["container"] not in {"wav", "aiff"}
            or value["timeline_origin_sample"] != 0 or type(value["timeline_origin_sample"]) is not int
            or value["timeline_basis"] != "source_pcm_sample_offsets" or value["chunk_limit_ms"] != 20000
            or not isinstance(value["source_sha256"], str)
            or not re.fullmatch(r"[a-f0-9]{64}", value["source_sha256"])):
        raise ValueError("Invalid long-form PCM manifest")
    for key in ("source_bytes", "sample_rate", "channels", "sample_width", "frame_count", "data_offset",
                "data_bytes", "duration_ms", "chunk_limit_ms", "chunk_count"):
        if type(value[key]) is not int:
            raise ValueError("PCM measurements must be exact integers")
    rate, frames, count = value["sample_rate"], value["frame_count"], value["chunk_count"]
    if (not 8000 <= rate <= 48000 or value["channels"] not in {1, 2} or value["sample_width"] not in {1, 2, 3, 4}
            or not 44 <= value["source_bytes"] <= MAX_SOURCE_BYTES
            or not 20*rate < frames <= 120*rate or value["duration_ms"] != frames*1000//rate
            or not 2 <= count <= MAX_CHUNKS or count != (frames+20*rate-1)//(20*rate)
            or value["data_bytes"] != frames*value["channels"]*value["sample_width"]
            or value["data_offset"] < 20 or value["data_offset"]+value["data_bytes"] > value["source_bytes"]
            or not isinstance(value["chunks"], list) or len(value["chunks"]) != count):
        raise ValueError("PCM source measurements exceed the execution envelope")
    for ordinal, chunk in enumerate(value["chunks"], 1):
        if (not isinstance(chunk, dict) or set(chunk) != {"ordinal", "start_sample", "end_sample", "input_bytes", "input_sha256"}
                or any(type(chunk[key]) is not int for key in ("ordinal", "start_sample", "end_sample", "input_bytes"))
                or chunk["ordinal"] != ordinal or chunk["start_sample"] != (ordinal-1)*frames//count
                or chunk["end_sample"] != ordinal*frames//count
                or chunk["input_bytes"] != 44+(chunk["end_sample"]-chunk["start_sample"])*value["channels"]*value["sample_width"]
                    + ((chunk["end_sample"]-chunk["start_sample"])*value["channels"]*value["sample_width"] & 1)
                or chunk["input_bytes"] > MAX_SOURCE_BYTES
                or not isinstance(chunk["input_sha256"], str) or not re.fullmatch(r"[a-f0-9]{64}", chunk["input_sha256"])):
            raise ValueError("PCM chunk identity or continuity changed")
    return value
