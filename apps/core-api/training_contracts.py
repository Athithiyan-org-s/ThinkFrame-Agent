"""Exact offline training contracts; no model loading or execution authority."""
import hashlib
import json
from datetime import datetime, timezone
from typing import Literal
from uuid import UUID

from explicit_consent import ExplicitConsent
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, field_validator, model_validator


SHA = r"^[0-9a-f]{64}$"
GPU = r"^(cpu|GPU-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$"


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    @field_validator("process_reaped", "activated", "execution_authorized", mode="before", check_fields=False)
    @classmethod
    def strict_evidence(cls, value):
        if type(value) is not bool:
            raise ValueError("Training evidence requires a boolean")
        return value


class Runtime(Record):
    torch: str = Field(min_length=1, max_length=40, pattern=r"^[0-9A-Za-z.+_-]+$")
    transformers: Literal["4.57.1"]
    safetensors: Literal["0.6.2"]


class TrainingProfile(Record):
    schema: Literal["thinkframe.training-profile.v1"]
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    model_id: str = Field(min_length=1, max_length=96, pattern=r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")
    model_revision: str = Field(min_length=1, max_length=80, pattern=r"^[A-Za-z0-9._-]+$")
    model_manifest_sha256: str = Field(pattern=SHA)
    dataset_sha256: str = Field(pattern=SHA)
    dataset_manifest_sha256: str = Field(pattern=SHA)
    resume_manifest_sha256: str | None = Field(pattern=SHA)
    mode: Literal["classification", "causal-lm"]
    labels: int = Field(strict=True, ge=2, le=32)
    epochs: int = Field(strict=True, ge=1, le=3)
    batch_size: int = Field(strict=True, ge=1, le=8)
    max_steps: int = Field(strict=True, ge=1, le=15000)
    max_seconds: int = Field(strict=True, ge=30, le=7200)
    last_blocks: int | None = Field(strict=True, ge=1, le=8)
    save_resume_state: StrictBool
    device: str = Field(pattern=GPU)
    memory_mib: int = Field(strict=True, ge=512, le=32768)
    storage_bytes: int = Field(strict=True, ge=1048576, le=34359738368)
    retention_hours: int = Field(strict=True, ge=24, le=168)
    runtime: Runtime
    expires_at: str = Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
    review_reference: str = Field(min_length=1, max_length=200, pattern=r"^[^\x00-\x1f\x7f]+$")
    approved_for_training: ExplicitConsent

    @model_validator(mode="after")
    def exact_device(self):
        datetime.fromisoformat(self.expires_at)
        if self.device == "GPU-00000000-0000-0000-0000-000000000000":
            raise ValueError("An exact physical training device is required")
        if self.runtime.torch not in ("2.9.1", "2.9.1+cpu", "2.9.1+cu128"):
            raise ValueError("Unsupported reviewed training runtime")
        return self


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


class RegisteredTraining(Record):
    sha256: str = Field(pattern=SHA)
    profile: TrainingProfile

    @model_validator(mode="after")
    def approved_bytes(self):
        # The profile has one UTC timestamp spelling so service and broker
        # fingerprint the identical immutable transport representation.
        if hashlib.sha256(canonical(self.profile.model_dump(mode="json"))).hexdigest() != self.sha256:
            raise ValueError("Training profile fingerprint changed")
        return self


class TrainingCommand(Record):
    workspace_id: UUID
    action: Literal["list", "review", "submit", "read", "cancel", "erase"]
    id: UUID | None = None
    profile_sha256: str | None = Field(default=None, pattern=SHA)
    decision_digest: str | None = Field(default=None, pattern=SHA)
    consent: StrictBool = False

    @model_validator(mode="after")
    def exact_command(self):
        if ((self.action != "list") != (self.id is not None)
                or (self.action in ("review", "submit")) != (self.profile_sha256 is not None)
                or (self.action == "submit") != (self.decision_digest is not None)
                or self.consent != (self.action in ("submit", "erase"))):
            raise ValueError("Exact training review and independent confirmation required")
        return self


class CheckpointReceipt(Record):
    epoch: int = Field(strict=True, ge=1, le=3)
    steps: int = Field(strict=True, ge=1, le=15000)
    manifest_sha256: str = Field(pattern=SHA)
    resumable: StrictBool


class TrainingPreparation(Record):
    """Private supervisor receipt required before the durable effect barrier."""
    schema: Literal["thinkframe.training-preparation.v1"]
    job_id: UUID
    workspace_id: UUID
    actor_id: UUID
    fence: int = Field(strict=True, ge=1, le=9007199254740991)
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    decision_digest: str = Field(pattern=SHA)
    dispatch_sha256: str = Field(pattern=SHA)
    preparation_id: UUID
    supervisor_id: UUID
    prepared_at: AwareDatetime


class TrainingReceipt(Record):
    schema: Literal["thinkframe.training-receipt.v1"]
    job_id: UUID
    fence: int = Field(strict=True, ge=1, le=9007199254740991)
    workspace_id: UUID
    actor_id: UUID
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    device: str = Field(pattern=GPU)
    outcome: Literal["succeeded", "failed", "interrupted", "cancelled", "storage_limit", "deadline_exceeded", "not_started"]
    started_at: AwareDatetime
    finished_at: AwareDatetime
    elapsed_ms: int = Field(strict=True, ge=0, le=7260000)
    child_cpu_ms: int = Field(strict=True, ge=0, le=58080000)
    storage_bytes: int | None = Field(strict=True, ge=0, le=34376515584)
    process_reaped: Literal[True]
    training_manifest_sha256: str | None = Field(pattern=SHA)
    checkpoints: list[CheckpointReceipt] = Field(max_length=3)
    activated: Literal[False]

    @model_validator(mode="after")
    def completion(self):
        if (self.finished_at < self.started_at
                or self.finished_at > datetime.now(timezone.utc)
                or (self.outcome == "succeeded") != (self.training_manifest_sha256 is not None)
                or self.outcome == "succeeded" and self.storage_bytes is None
                or len({row.epoch for row in self.checkpoints}) != len(self.checkpoints)):
            raise ValueError("Invalid training completion evidence")
        return self


class TrainingRoute(Record):
    mode: Literal["training"]
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    artifact_digest: str = Field(pattern=SHA)
    device: str = Field(pattern=GPU)
    workspace_id: UUID
    actor_id: UUID


class TrainingReview(Record):
    schema: Literal["thinkframe.training-review.v1"]
    job_id: UUID
    workspace_id: UUID
    actor_id: UUID
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    profile: TrainingProfile
    route: TrainingRoute
    policy_revision: int | None = Field(strict=True, ge=1, le=2147483647)
    execution_authorized: Literal[False]
    decision_digest: str = Field(pattern=SHA)


class TrainingOffer(Record):
    profile: TrainingProfile
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    observed_at: AwareDatetime
    capacity_available: StrictBool
    execution_authorized: Literal[False]


class TrainingInterval(Record):
    fence: int = Field(strict=True, ge=1, le=9007199254740991)
    device_class: Literal["cpu", "cuda"]
    started: AwareDatetime
    reserved_until: AwareDatetime
    closed: AwareDatetime | None
    outcome: Literal["interrupted", "succeeded", "failed", "cancelled", "reconciliation_required"] | None
    reserved_time_ms: int | None = Field(strict=True, ge=0, le=9007199254740991)


class TrainingJob(Record):
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    state: Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
    attempt: int = Field(strict=True, ge=0, le=2)
    fence: int = Field(strict=True, ge=0, le=9007199254740991)
    dispatch_fence: int | None = Field(strict=True, ge=1, le=9007199254740991)
    created_at: AwareDatetime
    deadline: AwareDatetime
    cancel_requested: StrictBool
    error_code: str | None = Field(pattern=r"^[A-Z][A-Z0-9_]{0,63}$")
    profile_sha256: str = Field(pattern=SHA)
    registry_sha256: str = Field(pattern=SHA)
    profile: TrainingProfile | None
    receipt: TrainingReceipt | None
    receipt_digest: str | None = Field(pattern=SHA)
    retained_until: AwareDatetime
    erase_requested_at: AwareDatetime | None
    erased_at: AwareDatetime | None
    platform_review: Literal["awaiting_review","approved","paused","expired","dispatched","closed"] | None = None
    release_unconfirmed: StrictBool
    activated: Literal[False]
    compute_intervals: list[TrainingInterval] = Field(max_length=2)


class TrainingReport(Record):
    schema: Literal["thinkframe.training.v1"]
    workspace_id: UUID
    actor_id: UUID
    action: Literal["list", "review", "submit", "read", "cancel", "erase"]
    command_id: UUID | None
    profile_sha256: str | None = Field(pattern=SHA)
    decision_digest: str | None = Field(pattern=SHA)
    reused: StrictBool
    review: TrainingReview | None
    profiles: list[TrainingOffer] = Field(max_length=16)
    jobs: list[TrainingJob] = Field(max_length=30)
    activated: Literal[False]
    policy_mapping: list[str] = Field(min_length=3, max_length=3)
