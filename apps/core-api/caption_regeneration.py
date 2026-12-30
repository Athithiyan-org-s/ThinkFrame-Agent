"""Explicit adoption of an independently executed, same-source caption receipt."""
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import Field, model_validator

from caption_revisions import (
    CaptionCue, CaptionExport, CaptionGeneration, CaptionLimits, CaptionView, DIGEST, FORMAT_MIME,
    Record, _Snapshot, _present, serialize_caption,
)


class CaptionRegenerationCommand(Record):
    operation: Literal["caption_regeneration"]
    workspace_id: UUID
    job_id: UUID
    action: Literal["candidates", "review", "adopt"]
    candidate_job_id: UUID | None = None
    request_id: UUID | None = None
    expected_version: int | None = Field(default=None, strict=True, ge=0, le=63)
    expected_sha256: str | None = Field(default=None, pattern=DIGEST)
    decision_digest: str | None = Field(default=None, pattern=DIGEST)
    consent: bool = Field(default=False, strict=True)

    @model_validator(mode="after")
    def exact_review(self):
        review = self.action in {"review", "adopt"}
        if (any((value is not None) != review for value in
                (self.candidate_job_id, self.request_id, self.expected_version, self.expected_sha256))
                or (self.decision_digest is not None) != (self.action == "adopt")
                or self.consent != (self.action == "adopt")
                or review and (self.candidate_job_id == self.job_id or self.request_id in {self.job_id, self.candidate_job_id})):
            raise ValueError("Independent caption receipt and exact current head review required")
        return self


class CaptionRegenerationCandidates(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    source_object: UUID
    source_version: str = Field(min_length=1, max_length=256)
    source_token: str = Field(pattern=DIGEST)
    source_sha256: str = Field(pattern=DIGEST)
    generated_sha256: str = Field(pattern=DIGEST)
    version: int = Field(strict=True, ge=0, le=64)
    head_revision: int = Field(strict=True, ge=0, le=63)
    head_sha256: str = Field(pattern=DIGEST)
    expires_at: datetime
    limits: CaptionLimits = Field(default_factory=CaptionLimits)
    candidates: list[CaptionGeneration] = Field(max_length=20)

    @model_validator(mode="after")
    def same_source(self):
        if (self.expires_at.utcoffset() is None or self.head_revision > self.version
                or not self.source_version.isascii() or not self.source_version.isprintable()
                or len({row.job_id for row in self.candidates}) != len(self.candidates)
                or any(row.job_id == self.job_id or row.bytes > self.limits.max_bytes or
                    (row.source_object, row.source_version, row.source_token, row.source_sha256)
                    != (self.source_object, self.source_version, self.source_token, self.source_sha256)
                    for row in self.candidates)):
            raise ValueError("Generated caption candidates changed source scope")
        return self


class CaptionRegenerationReview(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    request_id: UUID
    expected_version: int = Field(strict=True, ge=0, le=63)
    expected_head_revision: int = Field(strict=True, ge=0, le=63)
    expected_sha256: str = Field(pattern=DIGEST)
    generated_sha256: str = Field(pattern=DIGEST)
    expires_at: datetime
    candidate: CaptionGeneration
    limits: CaptionLimits = Field(default_factory=CaptionLimits)
    cues: list[CaptionCue] = Field(min_length=1, max_length=2048, repr=False)
    preview: CaptionExport
    decision_digest: str = Field(pattern=DIGEST)

    @model_validator(mode="after")
    def released_track(self):
        if (self.expires_at.utcoffset() is None or self.expires_at > self.candidate.expires_at
                or self.expected_head_revision > self.expected_version or self.candidate.job_id == self.job_id
                or self.preview.filename != f"thinkframe-captions-{self.candidate.job_id}-r0.{self.candidate.format}"
                or (self.preview.format, self.preview.sha256, self.preview.bytes)
                    != (self.candidate.format, self.candidate.sha256, self.candidate.bytes)
                or self.candidate.bytes > self.limits.max_bytes or len(self.cues) > self.limits.max_cues):
            raise ValueError("Generated caption review binding changed")
        previous = 0
        for ordinal, cue in enumerate(self.cues, 1):
            if cue.ordinal != ordinal or cue.start_ms < previous or cue.end_ms > self.limits.duration_ms:
                raise ValueError("Invalid regenerated source timing")
            previous = cue.end_ms
        if (base64.b64decode(self.preview.data, validate=True)
                != serialize_caption(self.cues, self.candidate.format, self.candidate.language, "generated",
                    max_bytes=self.limits.max_bytes, max_cues=self.limits.max_cues, maximum_ms=self.limits.duration_ms)):
            raise ValueError("Regeneration preview differs from its released artifact")
        return self


class _ReviewSnapshot(Record):
    contract: dict
    cues: list[CaptionCue] = Field(min_length=1, max_length=2048, repr=False)
    data: str = Field(max_length=349528, repr=False)
    decision_digest: str = Field(pattern=DIGEST)


class CaptionAdoptionReceipt(Record):
    request_id: UUID
    decision_digest: str = Field(pattern=DIGEST)
    candidate_job_id: UUID
    revision: int = Field(strict=True, ge=1, le=63)
    sha256: str = Field(pattern=DIGEST)
    created_at: datetime
    available: bool = Field(strict=True)


class CaptionRegenerationAdoption(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    adoption: CaptionAdoptionReceipt
    captions: CaptionView

    @model_validator(mode="after")
    def committed_revision(self):
        if ((self.captions.workspace_id, self.captions.actor_id, self.captions.job_id)
                != (self.workspace_id, self.actor_id, self.job_id) or self.adoption.created_at.utcoffset() is None):
            raise ValueError("Caption adoption scope changed")
        retained = next((row for row in self.captions.history if row.revision == self.adoption.revision), None)
        if (self.adoption.available != bool(retained and retained.available)
                or retained is not None and (retained.origin != "generated" or retained.sha256 != self.adoption.sha256
                    or retained.generation is None or retained.generation.job_id != self.adoption.candidate_job_id)):
            raise ValueError("Caption adoption receipt is not in this history")
        return self


class _AdoptionSnapshot(Record):
    workspace_id: UUID
    actor_id: UUID
    job_id: UUID
    adoption: CaptionAdoptionReceipt
    captions: _Snapshot


async def execute_caption_regeneration(body, upstream, headers, actor):
    from offline_api import rpc

    parameters = {"p_workspace": str(body.workspace_id), "p_job": str(body.job_id)}
    if body.action == "candidates":
        view = await rpc(upstream, headers, "caption_regeneration_candidates", parameters, CaptionRegenerationCandidates)
        if ((view.workspace_id, view.actor_id, view.job_id) != (body.workspace_id, actor, body.job_id)
                or view.expires_at <= datetime.now(timezone.utc)):
            raise HTTPException(409, "Caption source is unavailable")
        return view
    parameters.update(p_candidate=str(body.candidate_job_id), p_request_id=str(body.request_id),
                      p_expected_version=body.expected_version, p_expected_sha256=body.expected_sha256)
    if body.action == "review":
        saved = await rpc(upstream, headers, "review_caption_regeneration", parameters, _ReviewSnapshot)
        encoded = json.dumps(saved.contract, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
        if (sha256(encoded).hexdigest() != saved.decision_digest or saved.contract.get("schema") not in
                {"thinkframe.caption-regeneration-review.v1", "thinkframe.caption-regeneration-review.v2"}):
            raise HTTPException(502, "Exact regenerated caption review digest changed")
        fields = {key: value for key, value in saved.contract.items() if key != "schema"}
        if ((saved.contract["schema"] == "thinkframe.caption-regeneration-review.v2")
                != (isinstance(fields.get("limits"), dict) and fields["limits"].get("version") == 2)):
            raise HTTPException(502, "Caption regeneration profile changed")
        candidate = CaptionGeneration.model_validate(fields["candidate"])
        preview = CaptionExport(format=candidate.format, mime=FORMAT_MIME[candidate.format], bytes=candidate.bytes,
            sha256=candidate.sha256, data=saved.data,
            filename=f"thinkframe-captions-{candidate.job_id}-r0.{candidate.format}")
        view = CaptionRegenerationReview(**fields, cues=saved.cues, preview=preview, decision_digest=saved.decision_digest)
        if ((view.workspace_id, view.actor_id, view.job_id, view.request_id, view.candidate.job_id,
                view.expected_version, view.expected_sha256)
                != (body.workspace_id, actor, body.job_id, body.request_id, body.candidate_job_id,
                    body.expected_version, body.expected_sha256) or view.expires_at <= datetime.now(timezone.utc)):
            raise HTTPException(409, "Regenerated caption review changed; refresh it")
        return view
    parameters["p_decision_digest"] = body.decision_digest
    try:
        saved = await rpc(upstream, headers, "adopt_caption_regeneration", {
            **parameters, "p_consent": body.consent,
        }, _AdoptionSnapshot)
        return _confirmed_adoption(saved, body, actor)
    except (HTTPException, ValueError) as error:
        if isinstance(error, HTTPException) and error.status_code not in (502, 503, 504):
            raise
        saved = await rpc(upstream, headers, "read_caption_adoption_ack", parameters, _AdoptionSnapshot)
        return _confirmed_adoption(saved, body, actor)


def _confirmed_adoption(saved, body, actor):
    if saved.adoption.revision != body.expected_version + 1:
        raise HTTPException(502, "Unexpected caption adoption revision")
    if ((saved.workspace_id, saved.actor_id, saved.job_id, saved.adoption.request_id,
            saved.adoption.decision_digest, saved.adoption.candidate_job_id)
            != (body.workspace_id, actor, body.job_id, body.request_id, body.decision_digest, body.candidate_job_id)):
        raise HTTPException(502, "Caption adoption could not be confirmed")
    return CaptionRegenerationAdoption(workspace_id=saved.workspace_id, actor_id=saved.actor_id, job_id=saved.job_id,
        adoption=saved.adoption, captions=_present(saved.captions, body, actor))
