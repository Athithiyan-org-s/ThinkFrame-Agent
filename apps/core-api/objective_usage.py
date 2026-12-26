"""Read-only observations for the admitted objective, outside its reviewed plan."""
from typing import Annotated
from uuid import UUID

from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictInt, field_validator, model_validator

from offline_api import rpc

Count = Annotated[StrictInt, Field(ge=0, le=2**53 - 1)]


class RetainedUsage(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: UUID
    workspace_id: UUID
    actor_id: UUID
    proposal_id: UUID
    observed_at: AwareDatetime
    known_attempts: Count
    timed_attempts: Count
    recorded_worker_ms: Count | None
    lease_ms: Count | None
    open_holds: Count
    open_speech_holds: Count
    closed_hold_ms: Count | None
    measured_cpu_ms: None
    gpu_utilization: None
    result_json_bytes: Count
    specialist_json_bytes: Count
    checkpoint_bytes: Count
    media_bytes: Count
    caption_revision_bytes: Count
    media_reserved_bytes: Count | None
    media_limit_bytes: Count | None

    @field_validator("observed_at", mode="before")
    @classmethod
    def timestamp(cls, value):
        if not isinstance(value, str) or "T" not in value:
            raise ValueError("Expected observation timestamp")
        return value

    @model_validator(mode="after")
    def coherent(self):
        if (self.timed_attempts > self.known_attempts or self.open_speech_holds > self.open_holds
                or (self.recorded_worker_ms is None) != (self.timed_attempts == 0)
                or (self.media_reserved_bytes is None) != (self.media_limit_bytes is None)
                or self.media_reserved_bytes is not None and self.media_reserved_bytes > self.media_limit_bytes):
            raise ValueError("Inconsistent retained usage")
        return self

    def notes(self):
        notes = [
            f"Retained result JSON {self.result_json_bytes} bytes · specialist results "
            f"{self.specialist_json_bytes} bytes · media {self.media_bytes} bytes · "
            f"checkpoints {self.checkpoint_bytes} bytes · caption revisions {self.caption_revision_bytes} bytes"
        ]
        if self.media_reserved_bytes is not None:
            notes.append(f"Media ledger reserves {self.media_reserved_bytes} of {self.media_limit_bytes} bytes. "
                         "Reservations overlap retained bytes.")
        notes.append(f"Open compute holds {self.open_holds} including speech {self.open_speech_holds} · "
                     f"timed attempts {self.timed_attempts} of {self.known_attempts} retained · "
                     + (f"{self.recorded_worker_ms} ms recorded worker time"
                        if self.recorded_worker_ms is not None else "worker time unknown"))
        notes.append(f"Lease time {duration(self.lease_ms)} · closed holds {duration(self.closed_hold_ms)} · "
                     "physical CPU time and GPU utilization unavailable")
        return notes


def duration(ms):
    return "unknown" if ms is None else f"{ms} ms"


async def attach_usage(proposals, upstream, headers, scope, actor):
    for entry in proposals:
        entry.pop("resource_observation", None)
    if not proposals:
        return
    proposal = proposals[-1]  # objective_plan_review orders by increasing revision
    if proposal.get("state") != "accepted" or not proposal.get("plan"):
        return
    try:
        raw = await rpc(upstream, headers, "objective_retained_usage", scope, dict)
        if not raw:  # Acceptance alone does not admit work.
            return
        usage = RetainedUsage.model_validate(raw)
        if (str(usage.id), str(usage.workspace_id), str(usage.actor_id), str(usage.proposal_id)) != (
                scope["p_id"], scope["p_workspace"], str(actor), proposal["id"]):
            raise ValueError("Usage scope changed")
    except (ValueError, HTTPException):
        proposal["review_notes"].append("Resource observations unavailable.")
        return
    proposal["resource_observation"] = usage.model_dump(mode="json", exclude={"actor_id", "id", "workspace_id"})
    proposal["review_notes"].extend(usage.notes())
