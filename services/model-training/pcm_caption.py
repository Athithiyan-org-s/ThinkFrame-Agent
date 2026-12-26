"""Bounded PCM-only caption process contract; authorization stays in the broker."""
import base64
from hashlib import sha256
import json
import re
import struct

SCHEMA = "thinkframe.neural-pcm-caption.v2"
LIMIT = 4194304
OUTPUT = 16384


def execution_contract(route, source):
    if (route.get("family") not in {"speech-caption-srt", "speech-caption-vtt"}
            or route.get("device") != "cpu" or type(route.get("memory_mib")) is not int
            or not 512 <= route["memory_mib"] <= 32768
            or not isinstance(source, dict) or set(source) != {"token", "mime", "sha256", "data"}
            or source["mime"] != "audio/wav"
            or any(not isinstance(source[key], str) or not re.fullmatch(r"[a-f0-9]{64}", source[key])
                   for key in ("token", "sha256"))
            or not isinstance(source["data"], str) or len(source["data"]) > 5592408):
        raise ValueError("Exact bounded PCM caption input required")
    raw = base64.b64decode(source["data"], validate=True)
    if (not 44 <= len(raw) <= LIMIT or sha256(raw).hexdigest() != source["sha256"]
            or raw[:4] != b"RIFF" or raw[8:16] != b"WAVEfmt " or raw[36:40] != b"data"):
        raise ValueError("Canonical reviewed PCM source changed")
    total = int.from_bytes(raw[4:8], "little")
    fmt, kind, channels, rate, byte_rate, stride, bits = struct.unpack("<IHHIIHH", raw[16:36])
    size = int.from_bytes(raw[40:44], "little")
    if (fmt != 16 or kind != 1 or channels not in (1, 2) or not 8000 <= rate <= 48000
            or bits not in (8, 16, 24, 32) or stride != channels * (bits // 8)
            or byte_rate != rate * stride or total + 8 != len(raw)
            or size % stride or size < stride or size // stride > rate * 20
            or size + 44 + (size & 1) != len(raw) or size & 1 and raw[-1:] != b"\0"):
        raise ValueError("PCM range exceeds its measured sample or byte ceiling")
    return {"schema": SCHEMA, "family": route["family"], "operation": "captions-pcm",
        "memory_mib": route["memory_mib"], "source_bytes": LIMIT, "caption_bytes": 0,
        "output_bytes": OUTPUT,
        "output_mime": "application/x-subrip" if route["family"] == "speech-caption-srt" else "text/vtt",
        "wall_seconds": 100, "cpu_seconds": 180,
        "parameters": {"audio_ms": 20000, "words": 512, "cues": 128, "timing": "ctc-word-offsets",
            "container": "pcm-wav", "generator_cpu_seconds": 20, "speech_cpu_seconds": 160,
            "speech_wall_seconds": 80, "codec_delegation": False}}
