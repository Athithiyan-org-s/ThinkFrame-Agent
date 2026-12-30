"""Authenticated resource attribution. Reporting grants no execution rights."""
from datetime import datetime
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator

from offline_api import rpc


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class RootLimits(Record):
    local_input_tokens: int = Field(strict=True, ge=1, le=65536)
    local_output_tokens: int = Field(strict=True, ge=1, le=5120)
    gemini_total_tokens: int = Field(strict=True, ge=2, le=4001280)
    media_requests: int = Field(strict=True, ge=1, le=14)
    media_wall_seconds: int = Field(strict=True, ge=1, le=3220)
    media_cpu_seconds: int = Field(strict=True, ge=1, le=6160)
    media_storage_bytes: int = Field(strict=True, ge=44, le=7340032)


class RootResourceCommand(Record):
    operation: Literal["root_resources"]
    workspace_id: UUID
    root_id: UUID
    action: Literal["read", "configure"] = "read"
    expected_revision: int | None = Field(default=None, strict=True, ge=0, le=63)
    expected_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    limits: RootLimits | None = None
    consent: bool = Field(default=False, strict=True)

    @model_validator(mode="after")
    def reviewed_change(self):
        if self.action == "configure":
            if not self.consent or self.expected_revision is None or self.expected_digest is None or self.limits is None:
                raise ValueError("Exact current budget confirmation required")
        elif (self.consent or self.expected_revision is not None
                or self.expected_digest is not None or self.limits is not None):
            raise ValueError("Unexpected resource mutation")
        return self


Unit = Literal["tokens", "milliseconds", "bytes", "operations", "slots", "effects"]
Basis = Literal["durable_job", "database_clock", "tokenizer_reservation", "provider_usage",
                "provider_lifecycle", "compute_lease", "worker_monotonic_clock",
                "workflow_receipt", "private_artifact", "execution_ceiling"]


class ResourceRecord(Record):
    key: str = Field(min_length=1, max_length=200)
    job_id: UUID
    node: str = Field(min_length=1, max_length=64)
    resource: str = Field(pattern=r"^[a-z_]{1,64}$")
    unit: Unit
    basis: Basis
    reserved: int | None = Field(strict=True, ge=0)
    observed: int | None = Field(strict=True, ge=0)
    state: str = Field(pattern=r"^[a-z_]{1,64}$")
    attempt: int | None = Field(strict=True, ge=0, le=5)
    fence: int | None = Field(strict=True, ge=0, le=2**53 - 1)
    device: str | None = Field(max_length=128)
    receipt_digest: str | None = Field(pattern=r"^[a-f0-9]{64}$")


class ResourceTotal(Record):
    resource: str = Field(pattern=r"^[a-z_]{1,64}$")
    unit: Unit
    basis: Basis
    reserved: int | None = Field(strict=True, ge=0)
    observed: int | None = Field(strict=True, ge=0)
    records: int = Field(strict=True, ge=1)
    unobserved_records: int = Field(strict=True, ge=0)

    @model_validator(mode="after")
    def evidence(self):
        if (self.unobserved_records > self.records
                or (self.observed is None) != (self.unobserved_records == self.records)):
            raise ValueError("Resource observations do not match their coverage")
        return self


class ResourceLimit(Record):
    resource: str = Field(pattern=r"^[a-z_]{1,64}$")
    unit: Unit
    ceiling: int = Field(strict=True, ge=0)
    reserved: int = Field(strict=True, ge=0)
    remaining: int = Field(strict=True, ge=0)
    overcommitted: int = Field(strict=True, ge=0)

    @model_validator(mode="after")
    def capacity(self):
        if (self.remaining != max(0, self.ceiling - self.reserved)
                or self.overcommitted != max(0, self.reserved - self.ceiling)):
            raise ValueError("Invalid retained resource ceiling")
        return self


class RootResourceView(Record):
    workspace_id: UUID
    actor_id: UUID
    root_id: UUID
    graph_digest: str | None = Field(pattern=r"^[a-f0-9]{64}$")
    observed_at: datetime
    budget_revision: int = Field(strict=True, ge=0, le=64)
    budget_digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    limits: list[ResourceLimit] = Field(max_length=24)
    totals: list[ResourceTotal] = Field(max_length=64)
    records_total: int = Field(strict=True, ge=0)
    records: list[ResourceRecord] = Field(max_length=512)
    records_truncated: bool = Field(strict=True)
    history_scope: Literal["retained_records"]
    media_history_uncertain: bool = Field(strict=True)
    hardware_utilization: None
    hardware_utilization_status: Literal["not_reported"]

    @model_validator(mode="after")
    def identity(self):
        if (self.observed_at.utcoffset() is None
                or len({row.key for row in self.records}) != len(self.records)
                or len({(row.resource, row.unit) for row in self.limits}) != len(self.limits)
                or len({(row.resource, row.unit, row.basis) for row in self.totals}) != len(self.totals)
                or self.records_total != sum(row.records for row in self.totals)
                or len(self.records) != min(512, self.records_total)
                or self.records_truncated != (self.records_total > len(self.records))):
            raise ValueError("Resource ledger projection is inconsistent")
        totals = {(row.resource, row.unit, row.basis): row for row in self.totals}
        for row in self.records:
            if (row.resource, row.unit, row.basis) not in totals:
                raise ValueError("Unattributed resource record")
        # Complete totals are separate from a bounded detail page. A missing
        # duration or hardware sample is unknown, never interpreted as zero.
        if not self.records_truncated:
            for key, total in totals.items():
                rows = [row for row in self.records if (row.resource, row.unit, row.basis) == key]
                reserved = [row.reserved for row in rows if row.reserved is not None]
                observed = [row.observed for row in rows if row.observed is not None]
                if (total.records != len(rows) or total.reserved != (sum(reserved) if reserved else None)
                        or total.observed != (sum(observed) if observed else None)
                        or total.unobserved_records != len(rows) - len(observed)):
                    raise ValueError("Resource totals differ from their receipts")
        return self


async def read_root_resources(body, upstream, headers, actor):
    params = {"p_workspace": str(body.workspace_id), "p_root": str(body.root_id)}
    name = "read_graph_resource_usage"
    if body.action == "configure":
        name = "configure_graph_resource_limits"
        params.update(p_expected=body.expected_revision, p_digest=body.expected_digest,
                      p_limits=body.limits.model_dump(), p_consent=True)
    try:
        result = await rpc(upstream, headers, name, params, RootResourceView)
        _require_report(body, actor, result)
    except HTTPException as error:
        if body.action != "configure" or error.status_code not in (502, 503, 504):
            raise
        try:
            result = await rpc(upstream, headers, "read_graph_budget_acknowledgement",
                               {key: value for key, value in params.items() if key != "p_consent"}, RootResourceView)
            _require_report(body, actor, result)
        except HTTPException as recovery:
            if recovery.status_code in (401, 403):
                raise
            raise HTTPException(502, "Budget change unconfirmed. Read the current limits before another change.") from None
    if body.action == "configure":
        from redis_coordination import signal_job
        await signal_job()
    return result



def _require_report(body, actor, result):
    if (result.workspace_id, result.actor_id, result.root_id) != (body.workspace_id, actor, body.root_id):
        raise HTTPException(502, "Resource report scope mismatch")
    if body.action == "configure":
        if result.budget_revision != body.expected_revision + 1:
            raise HTTPException(502, "Resource budget acknowledgement unavailable; read the current budget")
        expected = {
            ("local_input", "tokens"): body.limits.local_input_tokens,
            ("local_output", "tokens"): body.limits.local_output_tokens,
            ("gemini_total", "tokens"): body.limits.gemini_total_tokens,
            ("media_requests", "operations"): body.limits.media_requests,
            ("media_generation_wall", "milliseconds"): body.limits.media_wall_seconds * 1000,
            ("media_cpu_budget", "milliseconds"): body.limits.media_cpu_seconds * 1000,
            ("media_storage", "bytes"): body.limits.media_storage_bytes,
        }
        if {(row.resource, row.unit): row.ceiling for row in result.limits} != expected:
            raise HTTPException(502, "Confirmed resource limits differ from the reviewed request")
