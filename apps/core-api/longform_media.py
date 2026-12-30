"""Private long-form caption progress and receipt-checked partial exports."""
import base64
from datetime import datetime, timezone
from hashlib import sha256
import re
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator

from caption_revisions import CaptionCue, FORMAT_MIME, LANGUAGE, serialize_caption


DIGEST = r"^[a-f0-9]{64}$"
GENERATED_NOTE = "NOTE CTC-derived offsets relative to decoded audio; not verified subtitles."
LANGUAGE_NOTE = "NOTE Model tokenizer language: "


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class LongformCommand(Record):
    operation: Literal["longform_media"]
    workspace_id: UUID
    job_id: UUID
    action: Literal["read", "export"]
    chunk: int | None = Field(default=None, strict=True, ge=1, le=6)
    format: Literal["srt", "vtt"] | None = None
    consent: Literal[False] = False

    @model_validator(mode="after")
    def selection(self):
        if (self.action == "export") != (self.chunk is not None):
            raise ValueError("Partial export requires one published chunk")
        if self.action == "read" and self.format is not None:
            raise ValueError("Only exports select an output format")
        return self


class ChunkAttempt(Record):
    id: UUID
    attempt: int = Field(strict=True, ge=1, le=2)
    fence: int = Field(strict=True, ge=1, le=9007199254740991)
    state: Literal["started", "published", "interrupted"]
    started_at: datetime
    finished_at: datetime | None
    elapsed_ms: int | None = Field(default=None, strict=True, ge=0, le=300000)
    process_release: Literal["confirmed", "unconfirmed"] = "unconfirmed"
    sha256: str | None = Field(default=None, pattern=DIGEST)
    bytes: int | None = Field(default=None, strict=True, ge=44, le=16384)

    @model_validator(mode="after")
    def receipt(self):
        if ((self.state == "published") != (self.sha256 is not None and self.bytes is not None)
                or (self.sha256 is None) != (self.bytes is None)
                or self.started_at.utcoffset() is None
                or self.finished_at is not None and self.finished_at.utcoffset() is None):
            raise ValueError("Invalid chunk attempt receipt")
        if self.state == "published" and (self.finished_at is None or self.elapsed_ms is None):
            raise ValueError("Published chunk has no fenced completion")
        if (self.state == "published") != (self.process_release == "confirmed"):
            raise ValueError("Only a completed generator response confirms process release")
        return self


class ChunkProgress(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    start_sample: int = Field(strict=True, ge=0, le=5760000)
    end_sample: int = Field(strict=True, gt=0, le=5760000)
    input_sha256: str = Field(pattern=DIGEST)
    state: Literal["pending", "running", "completed", "interrupted", "exhausted"]
    attempts: list[ChunkAttempt] = Field(max_length=2)

    @model_validator(mode="after")
    def attempts_bound(self):
        if self.start_sample >= self.end_sample or [row.attempt for row in self.attempts] != list(range(1, len(self.attempts)+1)):
            raise ValueError("Invalid ordered chunk attempts")
        completed = [row for row in self.attempts if row.state == "published"]
        if len(completed) > 1 or (self.state == "completed") != bool(completed):
            raise ValueError("Invalid chunk completion state")
        return self


class PartialExport(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    checkpoint_sha256: str = Field(pattern=DIGEST)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    format: Literal["srt", "vtt"]
    mime: Literal["application/x-subrip", "text/vtt"]
    bytes: int = Field(strict=True, ge=44, le=16384)
    sha256: str = Field(pattern=DIGEST)
    data: str = Field(max_length=21848, repr=False)
    filename: str = Field(pattern=r"^thinkframe-caption-part-[0-9a-f-]{36}-[1-6]\.(srt|vtt)$")

    @model_validator(mode="after")
    def receipt(self):
        raw = base64.b64decode(self.data, validate=True)
        if self.mime != FORMAT_MIME[self.format] or len(raw) != self.bytes or sha256(raw).hexdigest() != self.sha256:
            raise ValueError("Invalid private partial export receipt")
        return self


class LongformView(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    root_id: UUID
    graph_node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,15}$")
    graph_digest: str = Field(pattern=DIGEST)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    source_current: bool = Field(strict=True)
    state: Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
    origin: Literal["generated"]
    timing: Literal["ctc_source_sample_offsets"]
    sample_rate: int = Field(strict=True, ge=8000, le=48000)
    frame_count: int = Field(strict=True, gt=160000, le=5760000)
    duration_ms: int = Field(strict=True, ge=20000, le=120000)
    chunk_count: int = Field(strict=True, ge=2, le=6)
    completed_count: int = Field(strict=True, ge=0, le=6)
    expires_at: datetime
    chunks: list[ChunkProgress] = Field(min_length=2, max_length=6)
    export: PartialExport | None = None

    @model_validator(mode="after")
    def continuity(self):
        if (self.expires_at.utcoffset() is None or len(self.chunks) != self.chunk_count
                or self.duration_ms != self.frame_count*1000//self.sample_rate
                or not 20*self.sample_rate < self.frame_count <= 120*self.sample_rate
                or self.completed_count != sum(chunk.state == "completed" for chunk in self.chunks)):
            raise ValueError("Invalid long-form source timeline")
        for ordinal, chunk in enumerate(self.chunks, 1):
            if (chunk.ordinal != ordinal or chunk.start_sample != (ordinal-1)*self.frame_count//self.chunk_count
                    or chunk.end_sample != ordinal*self.frame_count//self.chunk_count
                    or chunk.end_sample-chunk.start_sample > 20*self.sample_rate):
                raise ValueError("Long-form chunk continuity changed")
        if self.state == "succeeded" and self.completed_count != self.chunk_count:
            raise ValueError("Incomplete long-form output cannot be successful")
        if self.export is not None:
            export = self.export
            if (not self.source_current or export.ordinal > self.chunk_count
                    or (export.source_token, export.source_sha256) != (self.source_token, self.source_sha256)
                    or export.filename != f"thinkframe-caption-part-{self.job_id}-{export.ordinal}.{export.format}"):
                raise ValueError("Private partial export scope changed")
            if not any(row.state == "published" and row.sha256 == export.checkpoint_sha256
                       for row in self.chunks[export.ordinal-1].attempts):
                raise ValueError("Partial export has no independent checkpoint receipt")
        return self


class StoredPartial(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    format: Literal["srt", "vtt"]
    sha256: str = Field(pattern=DIGEST)
    bytes: int = Field(strict=True, ge=44, le=16384)
    data: str = Field(max_length=21848, repr=False)


class LongformSnapshot(LongformView):
    selected: StoredPartial | None = None


def generated_caption(raw, format, *, maximum_ms=20000):
    """Read only the canonical generated format and its measured CTC times."""
    if format not in FORMAT_MIME or not isinstance(raw, bytes) or not 44 <= len(raw) <= 16384:
        raise ValueError("Invalid generated caption artifact")
    blocks = re.split(r"\n\n+", raw.decode("utf-8").rstrip("\n"))
    language = None
    if format == "vtt":
        if blocks[:2] != ["WEBVTT", GENERATED_NOTE]:
            raise ValueError("Invalid generated WebVTT provenance")
        blocks = blocks[2:]
        if blocks and blocks[0].startswith(LANGUAGE_NOTE):
            language = blocks.pop(0)[len(LANGUAGE_NOTE):]
            if not re.fullmatch(LANGUAGE, language):
                raise ValueError("Invalid model-reported language")
    if not 1 <= len(blocks) <= 128:
        raise ValueError("Caption cue count exceeded")
    separator = "," if format == "srt" else r"\."
    pattern = rf"(\d{{2}}):(\d{{2}}):(\d{{2}}){separator}(\d{{3}}) --> (\d{{2}}):(\d{{2}}):(\d{{2}}){separator}(\d{{3}})"
    cues = []
    previous = 0
    for ordinal, block in enumerate(blocks, 1):
        lines = block.split("\n")
        if format == "srt":
            if len(lines) != 3 or lines[0] != str(ordinal):
                raise ValueError("Invalid generated SRT cue")
            lines = lines[1:]
        elif len(lines) != 2:
            raise ValueError("Invalid generated WebVTT cue")
        stamps = re.fullmatch(pattern, lines[0])
        if stamps is None:
            raise ValueError("Generated caption timestamp is missing")
        values = [int(value) for value in stamps.groups()]
        if any(values[index] >= 60 for index in (1, 2, 5, 6)):
            raise ValueError("Invalid caption clock")
        first = ((values[0]*60+values[1])*60+values[2])*1000+values[3]
        last = ((values[4]*60+values[5])*60+values[6])*1000+values[7]
        if not previous <= first < last <= maximum_ms:
            raise ValueError("Generated caption timing is outside the measured range")
        cues.append(CaptionCue(ordinal=ordinal, start_ms=first, end_ms=last, text=lines[1]))
        previous = last
    if serialize_caption(cues, format, language, "generated") != raw:
        raise ValueError("Generated caption artifact is not canonical")
    return cues, language


def source_cues(raw, format, chunk, sample_rate):
    cues, language = generated_caption(raw, format,
        maximum_ms=(chunk["end_sample"]-chunk["start_sample"])*1000//sample_rate)
    offset = chunk["start_sample"]*1000//sample_rate
    return [CaptionCue(ordinal=cue.ordinal, start_ms=cue.start_ms+offset,
                       end_ms=cue.end_ms+offset, text=cue.text) for cue in cues], language


async def execute_longform(body, upstream, headers, actor):
    from offline_api import rpc

    snapshot = await rpc(upstream, headers, "read_neural_longform_progress", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.job_id), "p_chunk": body.chunk,
    }, LongformSnapshot)
    if ((snapshot.workspace_id, snapshot.actor_id, snapshot.job_id) != (body.workspace_id, actor, body.job_id)
            or snapshot.expires_at <= datetime.now(timezone.utc)):
        raise HTTPException(409, "Private long-form progress is unavailable")
    export = None
    if body.action == "export":
        selected = snapshot.selected
        if selected is None or selected.ordinal != body.chunk or not snapshot.source_current:
            raise HTTPException(409, "This partial result is not currently available")
        raw = base64.b64decode(selected.data, validate=True)
        if len(raw) != selected.bytes or sha256(raw).hexdigest() != selected.sha256:
            raise HTTPException(502, "Invalid partial checkpoint receipt")
        try:
            cues, language = source_cues(raw, selected.format,
                snapshot.chunks[selected.ordinal-1].model_dump(), snapshot.sample_rate)
            format = body.format or selected.format
            content = serialize_caption(cues, format, language, "generated")
        except ValueError:
            raise HTTPException(502, "Invalid partial caption timeline") from None
        export = PartialExport(ordinal=selected.ordinal, checkpoint_sha256=selected.sha256,
            source_token=snapshot.source_token, source_sha256=snapshot.source_sha256,
            format=format, mime=FORMAT_MIME[format], bytes=len(content), sha256=sha256(content).hexdigest(),
            data=base64.b64encode(content).decode("ascii"),
            filename=f"thinkframe-caption-part-{body.job_id}-{selected.ordinal}.{format}")
    elif snapshot.selected is not None:
        raise HTTPException(502, "Unexpected private partial bytes")
    return LongformView(**snapshot.model_dump(exclude={"selected", "export"}), export=export)
