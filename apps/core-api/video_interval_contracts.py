"""Exact bounded source-PTS windows for registered video understanding."""
import json
import re
from hashlib import sha256


VIDEO_OPERATION = "video-intervals"
VIDEO_SCHEMA = "thinkframe.neural-video-intervals.v1"
INTERVAL_SCHEMA = "thinkframe.neural-video-interval.v1"
MANIFEST_SCHEMA = "thinkframe.video-interval-manifest.v1"
EVIDENCE_SCHEMA = "thinkframe.video-interval-evidence.v1"
WINDOW_SCHEMA = "thinkframe.video-window-evidence.v1"
VIDEO_MIMES = {"video/mp4", "video/quicktime", "video/webm", "video/x-matroska"}
QUESTION = "Describe the visible content in this sampled frame."
INTERVALS = 6
INTERVAL_MS = 20000
WINDOW_MS = INTERVALS*INTERVAL_MS
ARTIFACT_BYTES = 8192


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def video_manifest(source, digest):
    if (not isinstance(source, dict) or source.get("mime") not in VIDEO_MIMES
            or type(source.get("size")) is not int or not 44 <= source["size"] <= 4194304
            or not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest)):
        raise ValueError("A bounded exact private video version is required")
    return {
        "schema": MANIFEST_SCHEMA, "source_sha256": digest, "source_bytes": source["size"],
        "source_mime": source["mime"], "window_start_ms": 0, "window_end_ms": WINDOW_MS,
        "interval_ms": INTERVAL_MS, "interval_count": INTERVALS,
        "coverage": "bounded_source_pts_window", "full_source_duration_known": False,
        "chunks": [{"ordinal": ordinal, "start_ms": (ordinal-1)*INTERVAL_MS,
                    "end_ms": ordinal*INTERVAL_MS, "input_sha256": digest, "input_bytes": source["size"]}
                   for ordinal in range(1, INTERVALS+1)],
    }


def video_execution_contract(route, manifest, seconds, delay):
    if (route.family != "video-understanding" or route.speech_device != "cpu"
            or type(seconds) is not int or not 30 <= seconds <= 300
            or type(delay) is not int or not 0 <= delay <= 180 or seconds-delay < 30
            or not isinstance(manifest, dict)):
        raise ValueError("Invalid bounded video execution window")
    expected = video_manifest({"size": manifest.get("source_bytes"), "mime": manifest.get("source_mime")},
                              manifest.get("source_sha256"))
    if canonical(expected) != canonical(manifest):
        raise ValueError("Exact source interval identities changed")
    return {
        "schema": VIDEO_SCHEMA, "family": route.family, "operation": VIDEO_OPERATION,
        "memory_mib": route.memory_mib, "source_bytes": manifest["source_bytes"], "caption_bytes": 0,
        "output_bytes": ARTIFACT_BYTES, "output_mime": "text/plain", "checkpoint_bytes": INTERVALS*ARTIFACT_BYTES,
        "wall_seconds": INTERVALS*330, "cpu_seconds": INTERVALS*660,
        "request_seconds": seconds, "delay_seconds": delay, "job_attempt_limit": 2,
        "interval_attempt_limit": 1, "manifest": manifest,
        "required_operation_capability": "video_intervals_ctc_v1",
        "parameters": {"question": QUESTION, "input_tokens": 128, "new_tokens": 40, "sample": False,
            "frames": 6, "frame_width": 384, "frame_height": 384, "sample_interval_ms": 4000,
            "source_pixels": 4194304, "audio_sample_rate": 16000, "audio_channels": 1,
            "audio_pcm_bits": 16, "audio_words": 512, "audio_cues": 128,
            "timing": "source_pts_and_ctc_pcm_offsets", "continuous_comprehension": False},
    }


def interval_execution_contract(contract, ordinal):
    if (not isinstance(contract, dict) or contract.get("schema") != VIDEO_SCHEMA
            or type(ordinal) is not int or not 1 <= ordinal <= INTERVALS):
        raise ValueError("Exact video interval contract required")
    return {"schema": INTERVAL_SCHEMA, "family": "video-understanding", "operation": VIDEO_OPERATION,
        "memory_mib": contract["memory_mib"], "source_bytes": contract["source_bytes"], "caption_bytes": 0,
        "source_mime": contract["manifest"]["source_mime"],
        "source_sha256": contract["manifest"]["source_sha256"],
        "interval": contract["manifest"]["chunks"][ordinal-1],
        "output_bytes": ARTIFACT_BYTES, "output_mime": "text/plain", "wall_seconds": 330, "cpu_seconds": 660,
        "parameters": contract["parameters"]}


def evidence_bytes(document):
    token = document["source_token"]
    digest = document["source_sha256"]
    if any(not isinstance(value, str) or not re.fullmatch(r"[a-f0-9]{64}", value) for value in (token, digest)):
        raise ValueError("Private interval source receipt is unavailable")
    content = (f"Source {token}\nSHA-256 {digest}\n" + canonical(document)).encode("utf-8")
    if not 44 <= len(content) <= ARTIFACT_BYTES:
        raise ValueError("Bounded video evidence exceeds private artifact capacity")
    return content


def evidence_digest(document):
    return sha256(evidence_bytes(document)).hexdigest()
