"""Control a reviewed queue without access to worker containers or model files."""
import json
import os
from pathlib import Path
import tempfile
import time
from typing import Literal

from fastapi import HTTPException
from pydantic import BaseModel, Field, TypeAdapter
from typing_extensions import Annotated

Digest = Annotated[str, Field(pattern="^[a-f0-9]{64}$")]


class MergeAction(BaseModel, extra="forbid"):
    review: Digest
    action: Literal["start","cancel"]
    job: Digest | None = None


class Entry(BaseModel, extra="forbid"):
    job: Digest
    method: Literal["linear","slerp"]
    weight_percent: int = Field(strict=True, ge=1, le=99)
    sources: list[Digest] = Field(min_length=2, max_length=2)


def read(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError()
    with path.open("rb") as stream:
        raw = stream.read(4097)
    if len(raw)>4096:
        raise ValueError()
    return json.loads(raw)


def queue():
    directory = os.getenv("THINKFRAME_MERGE_CONTROL")
    if not directory:
        raise HTTPException(503, "Admin dispatch is not configured for this offline worker")
    root = Path(directory)
    try:
        review = TypeAdapter(Digest).validate_python(os.getenv("THINKFRAME_MERGE_SHA256"))
        if not root.is_absolute() or root.is_symlink() or root.parent == root:
            raise ValueError()
        entries = read(root / f"{review}.queue")["jobs"]
        if not 1 <= len(entries) <= 8:
            raise ValueError()
        jobs = []
        for value in entries:
            entry = Entry.model_validate(value)
            status = read(root / f"{entry.job}.status")
            if status["job"] != entry.job or status["state"] not in (
                    "queued","validating_sources","compatible","admitted","executing",
                    "validating","awaiting_review","cancelled","failed"):
                raise ValueError()
            jobs.append({**entry.model_dump(), "state":status["state"],
                         "cancel_requested":(root / f"{entry.job}.cancel").exists()})
        heartbeat = root / f"{review}.ready"
        ready = heartbeat.exists() and 0 <= time.time()-read(heartbeat)["at"] < 8
        return root, {"review":review,"jobs":jobs,"ready":ready and any(j["state"] not in ("cancelled","awaiting_review","failed") for j in jobs) and not (root / f"{review}.start").exists()}
    except (TypeError, ValueError, OSError, KeyError):
        raise HTTPException(503, "Reviewed MergeKit queue unavailable") from None


def send(root, report, body):
    if body.review != report["review"]:
        raise HTTPException(409, "Review changed")
    if body.action == "start":
        if body.job or not report["ready"]:
            raise HTTPException(409, "Worker is not waiting for this queue")
        target = root / f"{body.review}.start"
    else:
        job = next((j for j in report["jobs"] if j["job"] == body.job), None)
        if not job or job["state"] in ("awaiting_review","cancelled","failed"):
            raise HTTPException(409, "Job unavailable for cancellation")
        target = root / f"{body.job}.cancel"
    try:
        with tempfile.NamedTemporaryFile(dir=root,delete=False) as stream:
            path = Path(stream.name)
            try:
                stream.write(json.dumps({"review":body.review,"at":time.time()}).encode())
                stream.close()
                os.link(path,target)
            finally:
                path.unlink(missing_ok=True)
    except OSError:
        raise HTTPException(409, "Command unavailable. Refresh the queue.") from None
