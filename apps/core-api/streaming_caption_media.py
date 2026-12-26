"""Private progress and source-clock exports for exact captions-stream jobs."""
import base64
from datetime import datetime, timezone
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import Field, model_validator

from caption_revisions import CaptionCue, FORMAT_MIME, Record, serialize_caption
from longform_media import ChunkAttempt, generated_caption
from streaming_pcm import MAX_CHUNKS, MAX_CHUNK_BYTES, MAX_SOURCE_BYTES

DIGEST = r"^[a-f0-9]{64}$"


class StreamingCaptionCommand(Record):
    operation: Literal["streaming_captions"]
    workspace_id: UUID
    job_id: UUID
    action: Literal["read", "export"]
    chunk: int | None = Field(default=None, strict=True, ge=1, le=MAX_CHUNKS)
    format: Literal["srt", "vtt"] | None = None
    consent: Literal[False] = False

    @model_validator(mode="after")
    def exact_selection(self):
        if (self.action == "export") != (self.chunk is not None) or self.action == "read" and self.format is not None:
            raise ValueError("Select one published streaming range for private export")
        return self


class StreamingAttempt(ChunkAttempt):
    attempt: Literal[1]
    elapsed_ms: int | None = Field(default=None, strict=True, ge=0, le=100000)


class StreamingChunk(Record):
    ordinal: int = Field(strict=True, ge=1, le=MAX_CHUNKS)
    start_sample: int = Field(strict=True, ge=0, le=28800000)
    end_sample: int = Field(strict=True, gt=0, le=28800000)
    input_bytes: int = Field(strict=True, ge=44, le=MAX_CHUNK_BYTES)
    input_sha256: str = Field(pattern=DIGEST)
    state: Literal["pending", "running", "completed", "interrupted", "exhausted"]
    attempts: list[StreamingAttempt] = Field(max_length=1)

    @model_validator(mode="after")
    def immutable_attempt(self):
        if (self.start_sample >= self.end_sample
                or (self.state == "completed") != bool(self.attempts and self.attempts[0].state == "published")):
            raise ValueError("Streaming checkpoint identity changed")
        return self


class StreamingPartialExport(Record):
    ordinal: int = Field(strict=True, ge=1, le=MAX_CHUNKS)
    checkpoint_sha256: str = Field(pattern=DIGEST)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    format: Literal["srt", "vtt"]
    mime: Literal["application/x-subrip", "text/vtt"]
    bytes: int = Field(strict=True, ge=44, le=16384)
    sha256: str = Field(pattern=DIGEST)
    data: str = Field(max_length=21848, repr=False)
    filename: str = Field(pattern=r"^thinkframe-caption-part-[0-9a-f-]{36}-[0-9]{1,2}\.(srt|vtt)$")

    @model_validator(mode="after")
    def exact_receipt(self):
        raw = base64.b64decode(self.data, validate=True)
        if self.mime != FORMAT_MIME[self.format] or len(raw) != self.bytes or sha256(raw).hexdigest() != self.sha256:
            raise ValueError("Private streaming export integrity failed")
        return self


class StreamingCaptionView(Record):
    schema: Literal["thinkframe.streaming-captions.v2"]
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    root_id: UUID
    graph_node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,15}$")
    graph_digest: str = Field(pattern=DIGEST)
    grant_digest: str = Field(pattern=DIGEST)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    source_current: bool = Field(strict=True)
    state: Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
    origin: Literal["generated"]
    timing: Literal["ctc_source_sample_offsets"]
    source_bytes: int = Field(strict=True, ge=44, le=MAX_SOURCE_BYTES)
    sample_rate: int = Field(strict=True, ge=8000, le=48000)
    channels: Literal[1, 2]
    sample_width: Literal[1, 2, 3, 4]
    frame_count: int = Field(strict=True, gt=160000, le=28800000)
    duration_ms: int = Field(strict=True, ge=20000, le=600000)
    chunk_count: int = Field(strict=True, ge=2, le=MAX_CHUNKS)
    completed_count: int = Field(strict=True, ge=0, le=MAX_CHUNKS)
    completion_seconds: int = Field(strict=True, ge=60, le=3060)
    deadline: datetime
    expires_at: datetime
    chunks: list[StreamingChunk] = Field(min_length=2, max_length=MAX_CHUNKS)
    export: StreamingPartialExport | None = None

    @model_validator(mode="after")
    def source_continuity(self):
        maximum_frames = min(20 * self.sample_rate, (MAX_CHUNK_BYTES - 44) // (self.channels * self.sample_width))
        if (self.expires_at.utcoffset() is None or self.deadline.utcoffset() is None
                or self.deadline > self.expires_at or len(self.chunks) != self.chunk_count
                or self.duration_ms != self.frame_count * 1000 // self.sample_rate
                or self.source_bytes < self.frame_count * self.channels * self.sample_width + 44
                or not 20 * self.sample_rate < self.frame_count <= 600 * self.sample_rate
                or self.chunk_count != (self.frame_count + maximum_frames - 1) // maximum_frames
                or self.completion_seconds < self.chunk_count * 100 + 60
                or self.completed_count != sum(chunk.state == "completed" for chunk in self.chunks)):
            raise ValueError("Streaming source timeline or completion window changed")
        for ordinal, chunk in enumerate(self.chunks, 1):
            size = (chunk.end_sample - chunk.start_sample) * self.channels * self.sample_width
            if (chunk.ordinal != ordinal or chunk.start_sample != (ordinal - 1) * self.frame_count // self.chunk_count
                    or chunk.end_sample != ordinal * self.frame_count // self.chunk_count
                    or chunk.end_sample - chunk.start_sample > maximum_frames or chunk.input_bytes != 44 + size + (size & 1)):
                raise ValueError("Streaming chunk continuity changed")
        if self.state == "succeeded" and self.completed_count != self.chunk_count:
            raise ValueError("Partial streaming output cannot be complete")
        if self.export is not None:
            exported = self.export
            if (not self.source_current or exported.ordinal > self.chunk_count
                    or (exported.source_token, exported.source_sha256) != (self.source_token, self.source_sha256)
                    or exported.filename != f"thinkframe-caption-part-{self.job_id}-{exported.ordinal}.{exported.format}"
                    or not any(attempt.state == "published" and attempt.sha256 == exported.checkpoint_sha256
                               for attempt in self.chunks[exported.ordinal - 1].attempts)):
                raise ValueError("Streaming export is outside its released checkpoint")
        return self


class StoredStreamingPartial(Record):
    ordinal: int = Field(strict=True, ge=1, le=MAX_CHUNKS)
    format: Literal["srt", "vtt"]
    sha256: str = Field(pattern=DIGEST)
    bytes: int = Field(strict=True, ge=44, le=16384)
    data: str = Field(max_length=21848, repr=False)


class StreamingSnapshot(StreamingCaptionView):
    selected: StoredStreamingPartial | None = None


def source_cues(raw, format, specification, rate):
    duration = (specification["end_sample"] - specification["start_sample"]) * 1000 // rate
    offset = specification["start_sample"] * 1000 // rate
    cues, language = generated_caption(raw, format, maximum_ms=duration)
    return [CaptionCue(ordinal=index, start_ms=cue.start_ms + offset, end_ms=cue.end_ms + offset, text=cue.text)
            for index, cue in enumerate(cues, 1)], language


async def execute_streaming_captions(body, upstream, headers, actor):
    from offline_api import rpc

    snapshot = await rpc(upstream, headers, "read_neural_streaming_progress", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.job_id), "p_chunk": body.chunk,
    }, StreamingSnapshot)
    if ((snapshot.workspace_id, snapshot.actor_id, snapshot.job_id) != (body.workspace_id, actor, body.job_id)
            or snapshot.expires_at <= datetime.now(timezone.utc)):
        raise HTTPException(409, "Streaming captions are no longer available")
    exported = None
    if body.action == "export":
        selected = snapshot.selected
        if selected is None or selected.ordinal != body.chunk or not snapshot.source_current:
            raise HTTPException(409, "This streaming range is not currently available")
        raw = base64.b64decode(selected.data, validate=True)
        if len(raw) != selected.bytes or sha256(raw).hexdigest() != selected.sha256:
            raise HTTPException(502, "Invalid streaming checkpoint receipt")
        try:
            cues, language = source_cues(raw, selected.format,
                snapshot.chunks[selected.ordinal - 1].model_dump(), snapshot.sample_rate)
            format = body.format or selected.format
            content = serialize_caption(cues, format, language, "generated", max_bytes=16384, max_cues=128,
                                        maximum_ms=snapshot.duration_ms)
        except ValueError:
            raise HTTPException(502, "Invalid streaming source timeline") from None
        exported = StreamingPartialExport(ordinal=selected.ordinal, checkpoint_sha256=selected.sha256,
            source_token=snapshot.source_token, source_sha256=snapshot.source_sha256,
            format=format, mime=FORMAT_MIME[format], bytes=len(content), sha256=sha256(content).hexdigest(),
            data=base64.b64encode(content).decode("ascii"),
            filename=f"thinkframe-caption-part-{body.job_id}-{selected.ordinal}.{format}")
    elif snapshot.selected is not None:
        raise HTTPException(502, "Unexpected streaming caption content")
    return StreamingCaptionView(**snapshot.model_dump(exclude={"selected", "export"}), export=exported)
