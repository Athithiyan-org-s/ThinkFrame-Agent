"""Private caption edits preserve the generated timing and source identity."""
import base64
from datetime import datetime, timezone
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

FORMAT_MIME = {"srt": "application/x-subrip", "vtt": "text/vtt"}
LANGUAGE = r"^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$"
DIGEST = r"^[0-9a-f]{64}$"
MAX_BYTES = 16384
MAX_STREAM_BYTES = 262144
MAX_TEXT_BYTES = 384


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class CaptionLimits(Record):
    version: Literal[1, 2] = 1
    max_cues: int = Field(default=128, strict=True)
    max_bytes: int = Field(default=MAX_BYTES, strict=True)
    duration_ms: int = Field(default=120000, strict=True, gt=0, le=600000)

    @model_validator(mode="after")
    def exact_profile(self):
        if ((self.max_cues, self.max_bytes) != ((128, MAX_BYTES) if self.version == 1 else (2048, MAX_STREAM_BYTES))
                or self.version == 1 and self.duration_ms > 120000
                or self.version == 2 and self.duration_ms < 20000):
            raise ValueError("Caption limits do not match the retained execution profile")
        return self


class CaptionEdit(Record):
    ordinal: int = Field(strict=True, ge=1, le=2048)
    text: str = Field(min_length=1, max_length=384, repr=False)

    @field_validator("text")
    @classmethod
    def text_only(cls, value):
        if (not value.strip() or not value.isprintable()
                or len(value.encode("utf-8")) > MAX_TEXT_BYTES
                or any(char in value for char in "<>&") or "-->" in value):
            raise ValueError("Caption text must be a bounded printable line")
        return value


class CaptionCommand(Record):
    operation: Literal["caption_revisions"]
    workspace_id: UUID
    job_id: UUID
    action: Literal["history", "read", "append", "erase"]
    revision: int | None = Field(default=None, strict=True, ge=0, le=64)
    expected_version: int | None = Field(default=None, strict=True, ge=0, le=64)
    expected_sha256: str | None = Field(default=None, pattern=DIGEST)
    expected_timing_revision: int | None = Field(default=None, strict=True, ge=0, le=63)
    format: Literal["srt", "vtt"] | None = None
    language: str | None = Field(default=None, pattern=LANGUAGE, max_length=35)
    edits: list[CaptionEdit] | None = Field(default=None, min_length=1, max_length=2048)
    consent: bool = Field(default=False, strict=True)

    @model_validator(mode="after")
    def operation_fields(self):
        modifying = self.action in {"append", "erase"}
        if self.consent is not modifying:
            raise ValueError("Explicit consent is required only for caption changes")
        if modifying != (self.expected_version is not None and self.expected_sha256 is not None):
            raise ValueError("Caption changes require the current version and digest")
        if not modifying and (self.expected_version is not None or self.expected_sha256 is not None):
            raise ValueError("Unexpected caption change binding")
        if self.action != "read" and self.revision is not None:
            raise ValueError("Only reads select a historical revision")
        if self.action == "append":
            if self.format is None or self.edits is None:
                raise ValueError("Caption edits require a format and the complete cue list")
            if [item.ordinal for item in self.edits] != list(range(1, len(self.edits) + 1)):
                raise ValueError("Caption edits must retain cue order")
        elif self.edits is not None or self.language is not None:
            raise ValueError("Unexpected caption content")
        if self.action != "append" and self.expected_timing_revision is not None:
            raise ValueError("Only text edits bind a generated timing revision")
        if self.action in {"history", "erase"} and self.format is not None:
            raise ValueError("Unexpected export format")
        return self


class CaptionCue(CaptionEdit):
    start_ms: int = Field(strict=True, ge=0, lt=600000)
    end_ms: int = Field(strict=True, gt=0, le=600000)

    @model_validator(mode="after")
    def interval(self):
        if self.start_ms >= self.end_ms:
            raise ValueError("Invalid caption interval")
        return self


class CaptionGeneration(Record):
    job_id: UUID
    source_object: UUID
    source_version: str = Field(min_length=1, max_length=256)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    sha256: str = Field(pattern=DIGEST)
    receipt_digest: str = Field(pattern=DIGEST)
    model: str = Field(pattern=r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$")
    model_revision: str = Field(pattern=r"^[A-Za-z0-9._-]{1,80}$")
    model_digest: str = Field(pattern=DIGEST)
    device: str = Field(pattern=r"^(cpu|GPU-[a-f0-9-]{36})$")
    format: Literal["srt", "vtt"]
    bytes: int = Field(strict=True, ge=44, le=MAX_STREAM_BYTES)
    language: str | None = Field(pattern=LANGUAGE, max_length=35)
    created_at: datetime
    expires_at: datetime

    @model_validator(mode="after")
    def scoped_receipt(self):
        if (not self.source_version.isascii() or not self.source_version.isprintable()
                or self.created_at.utcoffset() is None or self.expires_at.utcoffset() is None
                or self.expires_at <= self.created_at):
            raise ValueError("Invalid generated caption provenance")
        return self


class CaptionSummary(Record):
    revision: int = Field(strict=True, ge=0, le=64)
    sha256: str = Field(pattern=DIGEST)
    mime: Literal["application/x-subrip", "text/vtt"]
    bytes: int = Field(strict=True, ge=0, le=MAX_STREAM_BYTES)
    origin: Literal["generated", "user_edited"]
    language: str | None = Field(pattern=LANGUAGE, max_length=35)
    language_origin: Literal["model_reported", "user_supplied", "unspecified"]
    created_at: datetime
    timing_revision: int = Field(default=0, strict=True, ge=0, le=63)
    generation: CaptionGeneration | None = None
    available: bool = Field(default=True, strict=True)
    erased_at: datetime | None = None

    @model_validator(mode="after")
    def provenance(self):
        expected = ("model_reported" if self.origin == "generated" else "user_supplied")
        if (self.language_origin != (expected if self.language else "unspecified")
                or self.created_at.utcoffset() is None
                or self.available != (self.erased_at is None)
                or self.available and self.bytes < 44 or not self.available and self.bytes != 0
                or self.erased_at is not None and self.erased_at.utcoffset() is None):
            raise ValueError("Invalid caption provenance")
        if self.revision == 0:
            valid = self.origin == "generated" and self.timing_revision == 0 and self.generation is None and self.available
        elif self.origin == "generated":
            valid = (self.timing_revision == self.revision and self.generation is not None
                     and self.sha256 == self.generation.sha256 and self.mime == FORMAT_MIME[self.generation.format]
                     and self.language == self.generation.language
                     and (not self.available or self.bytes == self.generation.bytes))
        else:
            valid = ((self.timing_revision == 0 and self.generation is None)
                     or (0 < self.timing_revision < self.revision and self.generation is not None))
        if not valid:
            raise ValueError("Caption timing provenance changed")
        return self


class CaptionSelected(CaptionSummary):
    cues: list[CaptionCue] = Field(min_length=1, max_length=2048, repr=False)

    @model_validator(mode="after")
    def timeline(self):
        if not self.available:
            raise ValueError("Erased caption bytes cannot be selected")
        previous = 0
        for ordinal, cue in enumerate(self.cues, 1):
            if cue.ordinal != ordinal or cue.start_ms < previous:
                raise ValueError("Invalid caption ordering")
            previous = cue.end_ms
        return self


class CaptionExport(Record):
    format: Literal["srt", "vtt"]
    mime: Literal["application/x-subrip", "text/vtt"]
    bytes: int = Field(strict=True, ge=44, le=MAX_STREAM_BYTES)
    sha256: str = Field(pattern=DIGEST)
    data: str = Field(max_length=349528, repr=False)
    filename: str = Field(pattern=r"^thinkframe-captions-[0-9a-f-]{36}-r[0-9]{1,2}\.(srt|vtt)$")

    @model_validator(mode="after")
    def integrity(self):
        raw = base64.b64decode(self.data, validate=True)
        if (self.mime != FORMAT_MIME[self.format] or len(raw) != self.bytes
                or sha256(raw).hexdigest() != self.sha256):
            raise ValueError("Invalid caption export receipt")
        return self


class CaptionView(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    generated_sha256: str = Field(pattern=DIGEST)
    expires_at: datetime
    version: int = Field(strict=True, ge=0, le=64)
    head_revision: int = Field(strict=True, ge=0, le=64)
    head_sha256: str = Field(pattern=DIGEST)
    limits: CaptionLimits = Field(default_factory=CaptionLimits)
    history: list[CaptionSummary] = Field(min_length=1, max_length=65)
    selected: CaptionSelected | None
    export: CaptionExport | None

    @model_validator(mode="after")
    def history_binding(self):
        revisions = [entry.revision for entry in self.history]
        if (self.expires_at.utcoffset() is None or revisions != sorted(set(revisions))
                or revisions[0] != 0 or revisions[-1] != self.head_revision
                or self.history[0].sha256 != self.generated_sha256
                or self.history[-1].sha256 != self.head_sha256
                or self.head_revision > self.version):
            raise ValueError("Invalid caption history")
        if (self.selected is None) != (self.export is None):
            raise ValueError("Incomplete caption export")
        if any(row.bytes > self.limits.max_bytes or row.generation is not None and row.generation.bytes > self.limits.max_bytes
               for row in self.history):
            raise ValueError("Caption history exceeds its original parent profile")
        if any(row.generation is not None and (
                row.generation.job_id == self.job_id or row.generation.source_token != self.source_token
                or row.generation.source_sha256 != self.source_sha256) for row in self.history):
            raise ValueError("Generated revision belongs to another private source")
        if self.selected is not None:
            if (len(self.selected.cues) > self.limits.max_cues or self.export.bytes > self.limits.max_bytes
                    or any(cue.end_ms > self.limits.duration_ms for cue in self.selected.cues)):
                raise ValueError("Caption export exceeds its measured source profile")
            summary = CaptionSummary.model_validate(
                self.selected.model_dump(exclude={"cues"}))
            if summary not in self.history:
                raise ValueError("Selected caption revision is outside this history")
            if summary.generation is not None and self.expires_at > summary.generation.expires_at:
                raise ValueError("Caption export exceeds its generated source retention")
            expected = f"thinkframe-captions-{self.job_id}-r{summary.revision}.{self.export.format}"
            if self.export.filename != expected:
                raise ValueError("Invalid caption export identity")
        return self


class _StoredCaption(CaptionSelected):
    data: str = Field(max_length=349528, repr=False)


class _Snapshot(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    generated_sha256: str = Field(pattern=DIGEST)
    expires_at: datetime
    version: int = Field(strict=True, ge=0, le=64)
    head_revision: int = Field(strict=True, ge=0, le=64)
    head_sha256: str = Field(pattern=DIGEST)
    limits: CaptionLimits = Field(default_factory=CaptionLimits)
    history: list[CaptionSummary] = Field(min_length=1, max_length=65)
    selected: _StoredCaption | None


def serialize_caption(cues, format, language, origin, *, max_bytes=MAX_BYTES, max_cues=128, maximum_ms=120000):
    """Render only validated text and the immutable, generated cue times."""
    def stamp(value):
        seconds, millis = divmod(value, 1000)
        minutes, seconds = divmod(seconds, 60)
        hours, minutes = divmod(minutes, 60)
        separator = "." if format == "vtt" else ","
        return f"{hours:02d}:{minutes:02d}:{seconds:02d}{separator}{millis:03d}"

    if format not in FORMAT_MIME or origin not in {"generated", "user_edited"}:
        raise ValueError("Invalid caption format or provenance")
    if (max_bytes not in (MAX_BYTES, MAX_STREAM_BYTES) or max_cues not in (128, 2048)
            or not 0 < maximum_ms <= 600000 or not 1 <= len(cues) <= max_cues):
        raise ValueError("Caption document exceeds its original execution profile")
    lines = []
    if format == "vtt":
        note = ("NOTE CTC-derived offsets relative to decoded audio; not verified subtitles."
                if origin == "generated" else
                "NOTE User-edited captions; original generated timing is preserved.")
        lines.extend(["WEBVTT", "", note, ""])
        if language:
            label = "Model tokenizer language: " if origin == "generated" else "User-supplied language: "
            lines.extend(["NOTE " + label + language, ""])
    previous = 0
    for ordinal, cue in enumerate(cues, 1):
        if cue.ordinal != ordinal or not previous <= cue.start_ms < cue.end_ms <= maximum_ms:
            raise ValueError("Caption times exceed the retained source timeline")
        previous = cue.end_ms
        if format == "srt":
            lines.append(str(cue.ordinal))
        lines.extend([stamp(cue.start_ms) + " --> " + stamp(cue.end_ms), cue.text, ""])
    result = "\n".join(lines).encode("utf-8")
    if len(result) < 44:
        result += b"\n" * (44 - len(result))
    if len(result) > max_bytes:
        raise ValueError("Caption artifact exceeds its retained byte ceiling")
    return result


def _present(snapshot, body, actor, export_format=None):
    if ((snapshot.workspace_id, snapshot.actor_id, snapshot.job_id)
            != (body.workspace_id, actor, body.job_id)
            or snapshot.expires_at.utcoffset() is None
            or snapshot.expires_at <= datetime.now(timezone.utc)):
        raise HTTPException(409, "Caption source is no longer available")
    selected = snapshot.selected
    artifact = None
    if selected is not None:
        limits = snapshot.limits
        options = {"max_bytes": limits.max_bytes, "max_cues": limits.max_cues, "maximum_ms": limits.duration_ms}
        raw = base64.b64decode(selected.data, validate=True)
        format = "srt" if selected.mime == FORMAT_MIME["srt"] else "vtt"
        if (len(raw) != selected.bytes or sha256(raw).hexdigest() != selected.sha256
                or raw != serialize_caption(selected.cues, format, selected.language, selected.origin, **options)):
            raise HTTPException(502, "Invalid caption revision receipt")
        format = export_format or format
        data = serialize_caption(selected.cues, format, selected.language, selected.origin, **options)
        artifact = CaptionExport(
            format=format, mime=FORMAT_MIME[format], bytes=len(data),
            sha256=sha256(data).hexdigest(), data=base64.b64encode(data).decode("ascii"),
            filename=f"thinkframe-captions-{body.job_id}-r{selected.revision}.{format}",
        )
    return CaptionView(
        **snapshot.model_dump(exclude={"selected"}),
        selected=CaptionSelected.model_validate(selected.model_dump(exclude={"data"})) if selected else None,
        export=artifact,
    )


async def execute_caption(body, upstream, headers, actor):
    # The compatibility frontend imports only receipt models/serializers. Its
    # image intentionally has no privileged core RPC transport.
    from offline_api import rpc

    async def call(action, *, revision=None, payload=None, consent=False):
        return await rpc(upstream, headers, "caption_revisions", {
            "p_workspace": str(body.workspace_id), "p_job": str(body.job_id),
            "p_action": action, "p_revision": revision, "p_payload": payload,
            "p_consent": consent,
        }, _Snapshot)

    payload = None
    if body.action in {"append", "erase"}:
        payload = {"expected_version": body.expected_version, "expected_sha256": body.expected_sha256}
    if body.action == "append":
        # The caller supplies text only. The current immutable timing track may
        # be revision zero or a separately reviewed generated revision.
        original = _present(await call("read"), body, actor)
        if ((original.version, original.head_sha256)
                != (body.expected_version, body.expected_sha256)):
            raise HTTPException(409, "Caption history changed; refresh before saving")
        timing_revision = body.expected_timing_revision if body.expected_timing_revision is not None else 0
        if (not original.selected or original.selected.revision != original.head_revision
                or original.selected.timing_revision != timing_revision):
            raise HTTPException(409, "Generated timing changed; review the current caption track")
        if len(body.edits) != len(original.selected.cues):
            raise HTTPException(400, "Caption edits must preserve every generated cue")
        cues = [CaptionCue(ordinal=source.ordinal, start_ms=source.start_ms,
                           end_ms=source.end_ms, text=edit.text)
                for source, edit in zip(original.selected.cues, body.edits, strict=True)]
        try:
            content = serialize_caption(cues, body.format, body.language, "user_edited",
                max_bytes=original.limits.max_bytes, max_cues=original.limits.max_cues, maximum_ms=original.limits.duration_ms)
        except ValueError:
            raise HTTPException(400, "Caption edits exceed the artifact limit") from None
        payload.update({
            "format": body.format, "language": body.language,
            "expected_timing_revision": timing_revision,
            "edits": [edit.model_dump() for edit in body.edits],
            "data": base64.b64encode(content).decode("ascii"), "sha256": sha256(content).hexdigest(),
        })
    snapshot = await call(body.action, revision=body.revision, payload=payload, consent=body.consent)
    view = _present(snapshot, body, actor, body.format if body.action == "read" else None)
    if body.action == "history" and view.selected is not None:
        raise HTTPException(502, "Unexpected caption content in history")
    if body.action == "read" and (
            view.selected is None or view.selected.revision != (
                body.revision if body.revision is not None else view.head_revision)):
        raise HTTPException(502, "Requested caption revision unavailable")
    if body.action == "append" and (
            view.version != body.expected_version + 1 or view.head_revision != view.version
            or view.selected is None or view.selected.sha256 != payload["sha256"]
            or view.selected.origin != "user_edited"):
        raise HTTPException(502, "Caption save could not be confirmed")
    if body.action == "erase" and (view.head_revision != 0 or len(view.history) != 1):
        raise HTTPException(502, "Caption history erasure could not be confirmed")
    return view
