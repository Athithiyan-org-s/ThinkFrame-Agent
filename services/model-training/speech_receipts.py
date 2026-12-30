"""Independent CPU supervisor authority for delegated neural invocations."""
import hashlib
import hmac
import json
import os
from datetime import datetime, timezone
from pathlib import Path
import re
from time import time_ns
from uuid import UUID, uuid4

DELEGATED = b"DELEGATED".ljust(64, b"\0")
SEAL = b"SEAL-DELEGATED".ljust(64, b"\0")
DIRECTORY = Path("/run/thinkframe/speech/receipts")
DOMAIN = b"thinkframe-delegated-speech-release-v1\n"
MAX_SPOOL_ENTRIES = 8192
ADMISSION_DOMAIN = b"thinkframe-speech-admission-v1\n"


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True,
                      allow_nan=False).encode("ascii")


class SpeechAuthority:
    def __init__(self, path):
        with open(path, "rb") as stream:
            encoded = stream.read(67)
        if not re.fullmatch(rb"[0-9a-f]{64}(?:\r?\n)?", encoded):
            raise ValueError("Invalid speech receipt key")
        self.key = bytes.fromhex(encoded[:64].decode("ascii"))
        self.identity = hashlib.sha256(self.key).hexdigest()
        self.generation = str(uuid4())
        DIRECTORY.mkdir(mode=0o700, exist_ok=True)
        if DIRECTORY.is_symlink() or not DIRECTORY.is_dir():
            raise ValueError("Invalid speech receipt directory")

    @staticmethod
    def sync():
        fd = os.open(DIRECTORY, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def admit(self, binding, status, raw=None):
        if not isinstance(binding, dict):
            raise ValueError("Invalid speech binding")
        unsigned = {name: value for name, value in binding.items()
                    if name not in {"admission_tag", "speech_admission_tag"}}
        encoded = json.dumps(unsigned, sort_keys=True, separators=(",", ":"),
                             ensure_ascii=False, allow_nan=False).encode("utf-8")
        tag = binding.get("speech_admission_tag")
        if not isinstance(tag, str) or not re.fullmatch("[0-9a-f]{64}", tag) or not hmac.compare_digest(
                tag, hmac.digest(self.key, ADMISSION_DOMAIN + encoded, "sha256").hex()):
            raise ValueError("Speech admission authentication failed")
        speech = binding["allocation"]["speech"]
        dispatch = str(UUID(binding["dispatch_id"]))
        if (dispatch != binding["dispatch_id"] or str(UUID(speech["invocation_id"])) != speech["invocation_id"]
                or speech["key_id"] != self.identity or speech["device"] != "cpu"
                or binding["workspace_id"] != status["workspace"]
                or any(speech[k] != status[k] for k in ("model", "revision", "digest", "device"))
                or type(speech["derived_pcm"]) is not bool):
            raise ValueError("Changed delegated speech identity")
        deadline = datetime.fromisoformat(binding["deadline"])
        input_sha = hashlib.sha256(raw).hexdigest() if raw is not None else None
        if raw is not None and (datetime.now(timezone.utc) >= deadline
                or not speech["derived_pcm"] and input_sha != speech["source_sha256"]):
            raise ValueError("Changed delegated speech input or deadline")
        # A seal and an invocation compete for the exact same durable marker.
        # An existing claim, even without a receipt, never proves release.
        with os.scandir(DIRECTORY) as files:
            if any(index >= MAX_SPOOL_ENTRIES - 3 for index, _ in enumerate(files)):
                raise RuntimeError("Speech receipt spool is full")
        fd = os.open(DIRECTORY / (dispatch + ".claim"),
                     os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(canonical({"invocation_id": speech["invocation_id"],
                                    "input_sha256": input_sha, "generation": self.generation}))
            stream.flush()
            os.fsync(stream.fileno())
        self.sync()
        return deadline, input_sha

    def release(self, binding, input_sha, result, reason, observed_ms=0):
        outcome = ("not_started" if input_sha is None else
                   "completed" if result else "stopped_without_output")
        body = canonical({
            "schema": "thinkframe.delegated-speech-release.v1",
            "receipt_id": str(uuid4()), "binding": binding,
            "supervisor_generation": self.generation, "issued_at_ms": time_ns() // 1000000,
            "outcome": outcome, "input_sha256": input_sha,
            "output_sha256": hashlib.sha256(result).hexdigest() if result else None,
            "process_group_reaped": input_sha is not None,
            "interruption_reason": None if outcome == "completed" else reason,
            "supervisor_elapsed_ms": observed_ms,
        })
        envelope = canonical({"body": body.decode("ascii"),
                              "signature": hmac.digest(self.key, DOMAIN + body, "sha256").hex()})
        if len(envelope) > 16384 or len(body) > 12000:
            raise ValueError("Speech receipt too large")
        dispatch = binding["dispatch_id"]
        temporary = DIRECTORY / (dispatch + "." + str(uuid4()) + ".tmp")
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(envelope)
                stream.flush()
                os.fsync(stream.fileno())
            os.link(temporary, DIRECTORY / (dispatch + ".receipt"), follow_symlinks=False)
            self.sync()
        finally:
            temporary.unlink(missing_ok=True)
