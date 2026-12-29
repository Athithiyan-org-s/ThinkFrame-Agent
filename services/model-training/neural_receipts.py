"""Supervisor-only HMAC receipts for individually admitted neural processes.

The broker forwards the database binding but never receives the signing key.
The child receives only the original, byte-exact computation payload.
"""
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
from datetime import datetime, timezone
from time import time_ns
from uuid import UUID, uuid4

DOMAIN = b"thinkframe-neural-process-release-v1\n"
ADMISSION_DOMAIN = b"thinkframe-neural-admission-v1\n"
RECEIPT_DIRECTORY = Path("/run/thinkframe/neural/receipts")
MARKER = 0xffffffff
MAX_BINDING = 8192
MAX_RECEIPT = 16384
MAX_SPOOL_ENTRIES = 8192


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=True, allow_nan=False).encode("ascii")


class ReceiptAuthority:
    def __init__(self):
        path = os.environ.get("THINKFRAME_NEURAL_SUPERVISOR_RECEIPT_KEY_FILE")
        if not path:
            raise RuntimeError("Dedicated neural receipt key is required")
        with open(path, "rb") as stream:
            encoded = stream.read(67)
        if not re.fullmatch(rb"[0-9a-f]{64}(?:\r?\n)?", encoded):
            raise RuntimeError("Invalid neural receipt key")
        self.key = bytes.fromhex(encoded[:64].decode("ascii"))
        self.identity = hashlib.sha256(self.key).hexdigest()
        self.generation = str(uuid4())
        RECEIPT_DIRECTORY.mkdir(mode=0o700, exist_ok=True)
        if RECEIPT_DIRECTORY.is_symlink() or not RECEIPT_DIRECTORY.is_dir():
            raise RuntimeError("Invalid neural receipt directory")

    def admit(self, binding, raw, request):
        if not isinstance(binding, dict):
            raise ValueError("Invalid neural release binding")
        unsigned = {name: value for name, value in binding.items()
                    if name not in {"admission_tag", "speech_admission_tag"}}
        encoded = json.dumps(unsigned, sort_keys=True, separators=(",", ":"),
                             ensure_ascii=False, allow_nan=False).encode("utf-8")
        tag = binding.get("admission_tag")
        if not isinstance(tag, str) or not re.fullmatch("[0-9a-f]{64}", tag) or not hmac.compare_digest(
                tag, hmac.digest(self.key, ADMISSION_DOMAIN + encoded, "sha256").hex()):
            raise ValueError("Neural admission authentication failed")
        if set(unsigned) != {
            "schema", "dispatch_id", "job_id", "workspace_id", "attempt", "fence",
            "worker_id", "root_id", "node", "graph_revision", "graph_digest",
            "route", "allocation", "request_sha256", "deadline", "key_id", "opened_at"
        } or binding["schema"] != "thinkframe.neural-supervisor-binding.v1":
            raise ValueError("Invalid neural release binding")
        dispatch = str(UUID(binding["dispatch_id"]))
        if dispatch != binding["dispatch_id"]:
            raise ValueError("Invalid dispatch identity")
        for name in ("job_id", "workspace_id", "worker_id"):
            if str(UUID(binding[name])) != binding[name]:
                raise ValueError("Invalid neural binding identity")
        deadline = datetime.fromisoformat(binding["deadline"])
        opened = datetime.fromisoformat(binding["opened_at"])
        now = datetime.now(timezone.utc)
        if (deadline.tzinfo is None or opened.tzinfo is None or not opened <= now < deadline
                or type(binding["attempt"]) is not int or binding["attempt"] < 1
                or type(binding["fence"]) is not int or binding["fence"] < 1
                or binding["key_id"] != self.identity
                or binding["request_sha256"] != hashlib.sha256(raw).hexdigest()
                or request.get("route") != binding["route"]
                or binding["route"]["device"] != os.getenv("THINKFRAME_GPU_UUID", "cpu")
                or binding["allocation"]["device"] != binding["route"]["device"]):
            raise ValueError("Changed neural release binding")
        checkpoint = binding["allocation"].get("checkpoint")
        if checkpoint is not None:
            if ((request.get("vision") or {}).get("sha256") != checkpoint["input_sha256"]
                    or type(checkpoint["ordinal"]) is not int
                    or type(checkpoint["attempt"]) is not int
                    or checkpoint["contract_schema"] not in {
                        "thinkframe.neural-longform-execution.v1",
                        "thinkframe.neural-video-intervals.v1",
                        "thinkframe.neural-pcm-streaming.v2"}):
                raise ValueError("Changed checkpoint source binding")
        source_proof = binding["allocation"].get("source_proof")
        if source_proof is not None:
            source = request.get("vision") or {}
            captions = request.get("captions") or {}
            if (source.get("sha256") != source_proof["input_sha256"]
                    or (checkpoint is None and source.get("token") != source_proof["token"])
                    or captions.get("sha256") != source_proof["caption_sha256"]
                    or captions.get("token") != source_proof["caption_token"]):
                raise ValueError("Changed source proof binding")
        speech = binding["allocation"].get("speech")
        delegated = binding["route"]["family"] in {"speech-caption-srt", "speech-caption-vtt", "video-understanding"}
        if delegated != (speech is not None) or speech is not None and (
                (request.get("vision") or {}).get("sha256") != speech["source_sha256"]
                or speech["device"] != "cpu"):
            raise ValueError("Changed delegated speech binding")
        # Retain a durable, exclusive dispatch marker even if the supervisor
        # disappears before it can issue a receipt. Never replay that identity.
        with os.scandir(RECEIPT_DIRECTORY) as files:
            if any(index >= MAX_SPOOL_ENTRIES - 3 for index, _ in enumerate(files)):
                raise RuntimeError("Neural receipt spool is full")
        claim = RECEIPT_DIRECTORY / (dispatch + ".claim")
        fd = os.open(claim, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(canonical({"generation": self.generation,
                                    "request_sha256": binding["request_sha256"]}))
            stream.flush()
            os.fsync(stream.fileno())
        self._sync_directory()
        return deadline

    @staticmethod
    def _sync_directory():
        fd = os.open(RECEIPT_DIRECTORY, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def release(self, binding, result, output_limit, reason, reaped, observed_ms):
        valid = result is not None and result[0] == 0 and 44 <= len(result[1]) <= output_limit
        body = canonical({
            "schema": "thinkframe.neural-process-release.v1",
            "receipt_id": str(uuid4()),
            "binding": binding,
            "supervisor_generation": self.generation,
            "issued_at_ms": time_ns() // 1000000,
            "outcome": "completed" if valid else "stopped_without_output" if reaped else "not_started",
            "output_sha256": hashlib.sha256(result[1]).hexdigest() if valid else None,
            "process_group_reaped": reaped,
            "interruption_reason": None if valid else reason,
            "supervisor_elapsed_ms": observed_ms,
        })
        signature = hmac.digest(self.key, DOMAIN + body, "sha256").hex()
        envelope = canonical({"body": body.decode("ascii"), "signature": signature})
        if len(envelope) > MAX_RECEIPT or len(body) > 12000:
            raise ValueError("Neural receipt exceeds its bound")
        target = RECEIPT_DIRECTORY / (binding["dispatch_id"] + ".receipt")
        temporary = RECEIPT_DIRECTORY / (binding["dispatch_id"] + "." + str(uuid4()) + ".tmp")
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(envelope)
                stream.flush()
                os.fsync(stream.fileno())
            # link, not replace: conflicting receipt evidence is never overwritten.
            os.link(temporary, target, follow_symlinks=False)
            self._sync_directory()
        finally:
            temporary.unlink(missing_ok=True)
