"""Private progress and exact exports for bounded sampled video intervals."""
import base64
from datetime import datetime, timezone
from fractions import Fraction
from hashlib import sha256
import json
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from caption_revisions import CaptionCue, LANGUAGE
from longform_media import ChunkAttempt
from video_interval_contracts import ARTIFACT_BYTES, EVIDENCE_SCHEMA, evidence_bytes


DIGEST = r"^[a-f0-9]{64}$"


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)


class VideoIntervalCommand(Record):
    operation: Literal["video_intervals"]
    workspace_id: UUID
    job_id: UUID
    action: Literal["read", "export"]
    interval: int | None = Field(default=None, strict=True, ge=1, le=6)
    consent: Literal[False] = False

    @model_validator(mode="after")
    def selected_interval(self):
        if (self.action == "export") != (self.interval is not None):
            raise ValueError("An export requires one released interval")
        return self


class VideoRange(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    start_ms: int = Field(strict=True, ge=0, le=100000)
    end_ms: int = Field(strict=True, ge=20000, le=120000)
    input_sha256: str = Field(pattern=DIGEST)
    input_bytes: int = Field(strict=True, ge=44, le=4194304)

    @model_validator(mode="after")
    def exact_window(self):
        if self.start_ms != (self.ordinal-1)*20000 or self.end_ms != self.ordinal*20000:
            raise ValueError("Source interval identity changed")
        return self


class FrameEvidence(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    pts: int = Field(strict=True, ge=0, le=9007199254740991)
    time_base_num: int = Field(strict=True, ge=1, le=1000000000)
    time_base_den: int = Field(strict=True, ge=1, le=1000000000)
    pts_ms: int = Field(strict=True, ge=0, lt=120000)
    answer: str = Field(min_length=1, max_length=384, repr=False)

    @field_validator("answer")
    @classmethod
    def bounded_answer(cls, value):
        if not value.strip() or not value.isprintable() or len(value.encode("utf-8")) > 384:
            raise ValueError("Invalid sampled observation")
        return value


class AudioEvidence(Record):
    state: Literal["timed", "empty", "short", "untranscribed"]
    sample_rate: Literal[16000]
    sample_count: int = Field(strict=True, ge=0, le=320000)
    start_sample: int | None = Field(default=None, strict=True, ge=0, lt=1920000)
    end_sample: int | None = Field(default=None, strict=True, gt=0, le=1920000)
    pcm_sha256: str | None = Field(default=None, pattern=DIGEST)
    timing: Literal["ctc_relative_to_extracted_pcm"]
    language: str | None = Field(default=None, pattern=LANGUAGE, max_length=35)
    cues: list[CaptionCue] = Field(max_length=128)

    @model_validator(mode="after")
    def measured_clock(self):
        if self.state == "empty":
            if (self.sample_count or self.start_sample is not None or self.end_sample is not None
                    or self.pcm_sha256 is not None or self.language is not None or self.cues):
                raise ValueError("An empty interval has no invented audio clock")
            return self
        if (self.start_sample is None or self.end_sample is None or self.pcm_sha256 is None
                or self.end_sample-self.start_sample != self.sample_count or self.sample_count == 0):
            raise ValueError("Audio sample continuity is unavailable")
        if self.state == "short":
            if self.sample_count >= 4000 or self.cues or self.language is not None:
                raise ValueError("Untranscribed short audio is not a timed result")
            return self
        if self.state == "untranscribed":
            if self.sample_count < 4000 or self.cues or self.language is not None:
                raise ValueError("Unavailable transcription has no invented cue timing")
            return self
        if self.sample_count < 4000 or not self.cues:
            raise ValueError("Timed audio requires released CTC evidence")
        previous = 0
        for ordinal, cue in enumerate(self.cues, 1):
            if cue.ordinal != ordinal or not previous <= cue.start_ms < cue.end_ms <= self.sample_count*1000//16000:
                raise ValueError("CTC timing exceeds the measured PCM range")
            previous = cue.end_ms
        return self


class IntervalEvidence(Record):
    schema_version: Literal["thinkframe.video-interval-evidence.v1"] = Field(alias="schema")
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    interval: VideoRange
    model_digest: str = Field(pattern=DIGEST)
    speech_digest: str = Field(pattern=DIGEST)
    device: str = Field(min_length=3, max_length=128)
    coverage: Literal["bounded_source_pts_window"]
    continuous_comprehension: Literal[False]
    full_source_duration_known: Literal[False]
    complete: bool = Field(strict=True)
    frames: list[FrameEvidence] = Field(max_length=6)
    audio: AudioEvidence

    @model_validator(mode="after")
    def source_timeline(self):
        if self.source_sha256 != self.interval.input_sha256 or self.complete != (self.audio.state in {"timed", "empty"}):
            raise ValueError("Video interval completeness or source changed")
        prior = None
        for ordinal, frame in enumerate(self.frames, 1):
            clock = Fraction(frame.pts*frame.time_base_num*1000, frame.time_base_den)
            if (frame.ordinal != ordinal or frame.pts_ms != clock.numerator//clock.denominator
                    or not self.interval.start_ms <= clock < self.interval.end_ms
                    or prior is not None and clock-prior < 4000):
                raise ValueError("Sampled frame PTS is outside the reviewed source interval")
            prior = clock
        if self.audio.start_sample is not None:
            if (self.audio.start_sample*1000 < self.interval.start_ms*16000
                    or self.audio.end_sample*1000 > self.interval.end_ms*16000):
                raise ValueError("Measured audio clock exceeds the reviewed interval")
        return self


class IntervalSummary(Record):
    frame_count: int = Field(strict=True, ge=0, le=6)
    first_pts_ms: int | None = Field(default=None, strict=True, ge=0, lt=120000)
    last_pts_ms: int | None = Field(default=None, strict=True, ge=0, lt=120000)
    audio_state: Literal["timed", "empty", "short", "untranscribed"]
    audio_sample_count: int = Field(strict=True, ge=0, le=320000)
    audio_start_sample: int | None = Field(default=None, strict=True, ge=0, lt=1920000)
    audio_end_sample: int | None = Field(default=None, strict=True, gt=0, le=1920000)
    cue_count: int = Field(strict=True, ge=0, le=128)
    complete: bool = Field(strict=True)

    @model_validator(mode="after")
    def measured(self):
        if ((self.frame_count == 0) != (self.first_pts_ms is None and self.last_pts_ms is None)
                or self.frame_count > 0 and (self.first_pts_ms is None or self.last_pts_ms is None
                    or self.last_pts_ms-self.first_pts_ms < (self.frame_count-1)*4000)
                or self.complete != (self.audio_state in {"timed", "empty"})):
            raise ValueError("Incomplete interval measurement")
        if self.audio_state == "empty":
            if self.audio_sample_count or self.audio_start_sample is not None or self.audio_end_sample is not None or self.cue_count:
                raise ValueError("Empty audio has no measured sample span")
        elif (self.audio_start_sample is None or self.audio_end_sample is None
                or self.audio_end_sample-self.audio_start_sample != self.audio_sample_count
                or self.audio_state == "short" and not 0 < self.audio_sample_count < 4000
                or self.audio_state in {"timed", "untranscribed"} and self.audio_sample_count < 4000
                or (self.audio_state == "timed") != (self.cue_count > 0)):
            raise ValueError("Audio summary changed its measured clock")
        return self


class IntervalProgress(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    start_ms: int = Field(strict=True, ge=0, le=100000)
    end_ms: int = Field(strict=True, ge=20000, le=120000)
    state: Literal["pending", "running", "completed", "interrupted", "exhausted"]
    attempts: list[ChunkAttempt] = Field(max_length=1)
    evidence: IntervalSummary | None = None

    @model_validator(mode="after")
    def receipt(self):
        published = bool(self.attempts and self.attempts[0].state == "published")
        if (any(row.attempt != 1 for row in self.attempts)
                or (self.state == "completed") != published or (self.evidence is not None) != published
                or self.start_ms != (self.ordinal-1)*20000 or self.end_ms != self.ordinal*20000):
            raise ValueError("Invalid interval checkpoint identity")
        return self


class IntervalExport(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    checkpoint_sha256: str = Field(pattern=DIGEST)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    mime: Literal["text/plain"]
    bytes: int = Field(strict=True, ge=44, le=ARTIFACT_BYTES)
    sha256: str = Field(pattern=DIGEST)
    data: str = Field(max_length=10924, repr=False)
    filename: str = Field(pattern=r"^thinkframe-video-part-[0-9a-f-]{36}-[1-6]\.txt$")


class VideoIntervalView(Record):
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
    coverage: Literal["bounded_source_pts_window"]
    understanding: Literal["sampled_frames_with_ctc_audio"]
    full_source_duration_known: Literal[False]
    continuous_comprehension: Literal[False]
    window_start_ms: Literal[0]
    window_end_ms: Literal[120000]
    interval_ms: Literal[20000]
    interval_count: Literal[6]
    completed_count: int = Field(strict=True, ge=0, le=6)
    expires_at: datetime
    intervals: list[IntervalProgress] = Field(min_length=6, max_length=6)
    export: IntervalExport | None = None

    @model_validator(mode="after")
    def scope(self):
        if (self.expires_at.utcoffset() is None or [row.ordinal for row in self.intervals] != list(range(1, 7))
                or self.completed_count != sum(row.state == "completed" for row in self.intervals)
                or self.state == "succeeded" and (self.completed_count != 6
                    or any(row.evidence is None or not row.evidence.complete for row in self.intervals)
                    or not any(row.evidence and row.evidence.frame_count for row in self.intervals))):
            raise ValueError("Invalid bounded video progress")
        if self.export is not None:
            item = self.export
            raw = base64.b64decode(item.data, validate=True)
            if (not self.source_current or item.source_token != self.source_token or item.source_sha256 != self.source_sha256
                    or len(raw) != item.bytes or sha256(raw).hexdigest() != item.sha256 or item.sha256 != item.checkpoint_sha256
                    or item.filename != f"thinkframe-video-part-{self.job_id}-{item.ordinal}.txt"
                    or not any(row.state == "published" and row.sha256 == item.checkpoint_sha256
                               for row in self.intervals[item.ordinal-1].attempts)):
                raise ValueError("Private interval export scope changed")
        return self


class StoredInterval(Record):
    ordinal: int = Field(strict=True, ge=1, le=6)
    sha256: str = Field(pattern=DIGEST)
    bytes: int = Field(strict=True, ge=44, le=8192)
    data: str = Field(max_length=10924, repr=False)


class VideoIntervalSnapshot(VideoIntervalView):
    selected: StoredInterval | None = None


def parse_evidence(raw):
    if not isinstance(raw, bytes) or not 44 <= len(raw) <= ARTIFACT_BYTES:
        raise ValueError("Invalid interval artifact size")
    text = raw.decode("utf-8")
    lines = text.split("\n", 2)
    if len(lines) != 3:
        raise ValueError("Missing source-linked interval receipt")
    document = IntervalEvidence.model_validate(json.loads(lines[2]))
    if raw != evidence_bytes(document.model_dump(mode="json", by_alias=True)):
        raise ValueError("Noncanonical source-linked interval evidence")
    return document


def evidence_summary(document):
    return IntervalSummary(frame_count=len(document.frames),
        first_pts_ms=document.frames[0].pts_ms if document.frames else None,
        last_pts_ms=document.frames[-1].pts_ms if document.frames else None,
        audio_state=document.audio.state, audio_sample_count=document.audio.sample_count,
        audio_start_sample=document.audio.start_sample, audio_end_sample=document.audio.end_sample,
        cue_count=len(document.audio.cues), complete=document.complete)


async def execute_video_intervals(body, upstream, headers, actor):
    from offline_api import rpc

    snapshot = await rpc(upstream, headers, "read_neural_video_progress", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.job_id), "p_interval": body.interval,
    }, VideoIntervalSnapshot)
    if ((snapshot.workspace_id, snapshot.actor_id, snapshot.job_id) != (body.workspace_id, actor, body.job_id)
            or snapshot.expires_at <= datetime.now(timezone.utc)):
        raise HTTPException(409, "Private video interval progress is unavailable")
    export = None
    if body.action == "export":
        selected = snapshot.selected
        if selected is None or selected.ordinal != body.interval or not snapshot.source_current:
            raise HTTPException(409, "This private interval has no released checkpoint")
        raw = base64.b64decode(selected.data, validate=True)
        if len(raw) != selected.bytes or sha256(raw).hexdigest() != selected.sha256:
            raise HTTPException(502, "Invalid interval checkpoint receipt")
        try:
            document = parse_evidence(raw)
            if ((document.source_token, document.source_sha256, document.interval.ordinal)
                    != (snapshot.source_token, snapshot.source_sha256, selected.ordinal)
                    or evidence_summary(document) != snapshot.intervals[selected.ordinal-1].evidence):
                raise ValueError("Interval evidence scope changed")
        except ValueError:
            raise HTTPException(502, "Invalid retained source timeline") from None
        export = IntervalExport(ordinal=selected.ordinal, checkpoint_sha256=selected.sha256,
            source_token=snapshot.source_token, source_sha256=snapshot.source_sha256, mime="text/plain",
            bytes=selected.bytes, sha256=selected.sha256, data=selected.data,
            filename=f"thinkframe-video-part-{body.job_id}-{selected.ordinal}.txt")
    elif snapshot.selected is not None:
        raise HTTPException(502, "Unexpected private interval bytes in metadata")
    return VideoIntervalView(**snapshot.model_dump(exclude={"selected", "export"}), export=export)
