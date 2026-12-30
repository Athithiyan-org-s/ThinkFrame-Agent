"""Owner-configured workspace restrictions over the existing billing ledger.

These policies restrict existing authorization. They are not commercial plans,
execution grants, credentials, paid inference permissions, or payment receipts.
"""
import asyncio
import os
import re
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException, Response
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, model_validator

from offline_api import Bearer, rpc
from workspaces import require_workspace_admin


MAX_EXACT_INTEGER = 9007199254740991


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Features(Strict):
    chat: StrictBool
    comparisons: StrictBool
    agents: StrictBool
    knowledge: StrictBool
    workflows: StrictBool
    tools: StrictBool
    local_inference: StrictBool
    gemini_inference: StrictBool
    speech: StrictBool
    media: StrictBool
    cpu_compute: StrictBool
    gpu_compute: StrictBool


class Limits(Strict):
    daily_jobs: int = Field(strict=True, ge=0, le=100000)
    monthly_jobs: int = Field(strict=True, ge=0, le=3100000)
    member_daily_jobs: int = Field(strict=True, ge=0, le=100000)
    concurrent_jobs: int = Field(strict=True, ge=0, le=128)
    local_input_tokens_monthly: int = Field(strict=True, ge=0, le=MAX_EXACT_INTEGER)
    local_output_tokens_monthly: int = Field(strict=True, ge=0, le=MAX_EXACT_INTEGER)
    gemini_tokens_monthly: int = Field(strict=True, ge=0, le=MAX_EXACT_INTEGER)
    media_jobs_monthly: int = Field(strict=True, ge=0, le=3100000)
    cpu_time_reserved_ms_monthly: int = Field(strict=True, ge=0, le=MAX_EXACT_INTEGER)
    gpu_time_reserved_ms_monthly: int = Field(strict=True, ge=0, le=MAX_EXACT_INTEGER)


class Definition(Strict):
    plan_id: UUID
    name: str = Field(min_length=1, max_length=80, pattern=r"^[^\x00-\x1f\x7f]+$")
    seat_limit: int = Field(strict=True, ge=1, le=100000)
    member_limit: int = Field(strict=True, ge=1, le=100000)
    max_period_days: int = Field(strict=True, ge=1, le=366)
    features: Features
    limits: Limits

    @model_validator(mode="after")
    def coherent(self):
        if not self.name.strip() or self.member_limit < self.seat_limit:
            raise ValueError("A name and a member limit covering the seats are required")
        return self


class Change(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=0, le=2147483646)
    consent: StrictBool

    @model_validator(mode="after")
    def confirmed(self):
        if not self.consent:
            raise ValueError("Explicit owner confirmation is required")
        return self


class Define(Change):
    action: Literal["define_plan"]
    definition: Definition


class Withdraw(Change):
    action: Literal["withdraw_plan"]
    plan_id: UUID
    plan_revision: int = Field(strict=True, ge=1, le=2147483646)


class Period(Change):
    period_days: int = Field(strict=True, ge=1, le=366)
    renewal_mode: Literal["manual", "automatic"]
    renewal_until: AwareDatetime | None

    @model_validator(mode="after")
    def bounded_renewal(self):
        if (self.renewal_mode == "automatic") != (self.renewal_until is not None):
            raise ValueError("Automatic renewal requires its own exact expiration")
        return self


class Subscribe(Period):
    action: Literal["subscribe"]
    plan_id: UUID
    plan_revision: int = Field(strict=True, ge=1, le=2147483646)


class Transition(Period):
    action: Literal["restore", "renew", "configure_renewal"]


class Restrict(Change):
    action: Literal["suspend", "cancel", "expire"]


class Command(Strict):
    workspace_id: UUID
    change: Annotated[Define | Withdraw | Subscribe | Transition | Restrict, Field(discriminator="action")] | None = None


def _integer(value, maximum=MAX_EXACT_INTEGER):
    if type(value) is not int or not 0 <= value <= maximum:
        raise ValueError("Invalid entitlement quantity")
    return value


def _definition_record(record):
    if not isinstance(record, dict) or record.get("schema") != "thinkframe.workspace-plan.v1":
        raise ValueError("Invalid plan record")
    definition = Definition.model_validate(record["definition"])
    if (record.get("plan_id") != str(definition.plan_id)
            or record.get("state") not in ("active", "withdrawn")
            or not re.fullmatch(r"[0-9a-f]{64}", record.get("definition_digest", ""))):
        raise ValueError("Plan identity changed")
    return definition


def present(report, body, actor, writes):
    """Check tenant/command receipts without inventing successful activation."""
    if (not isinstance(report, dict)
            or report.get("workspace_id") != str(body.workspace_id)
            or report.get("actor_id") != str(actor)
            or report.get("payments_enabled") is not False
            or report.get("execution_granted") is not False
            or report.get("kind") != "internal_execution_policy"
            or report.get("scope") != "additional_workspace_restrictions"
            or type(report.get("can_edit")) is not bool):
        raise ValueError("Invalid entitlement scope")
    revision = _integer(report["revision"], 2147483647)
    if body.change is not None:
        if (report.get("command_id") != str(body.change.id) or type(report.get("reused")) is not bool
                or revision <= body.change.revision):
            raise ValueError("Entitlement mutation receipt changed")
    if (report.get("supported_features") != list(Features.model_fields)
            or report.get("supported_limits") != list(Limits.model_fields)
            or report.get("definition_limit") != 64 or report.get("history_limit") != 100
            or type(report.get("history_complete")) is not bool):
        raise ValueError("Entitlement contract changed")
    plans = report["plans"]
    history = report["history"]
    if not isinstance(plans, list) or len(plans) > 64 or not isinstance(history, list) or len(history) > 100:
        raise ValueError("Unbounded entitlement history")
    seen = set()
    for plan in plans:
        definition = _definition_record(plan["record"])
        if (plan["plan_id"] != str(definition.plan_id) or plan["plan_id"] in seen
                or not 1 <= _integer(plan["revision"]) <= revision):
            raise ValueError("Duplicate or stale plan identity")
        seen.add(plan["plan_id"])
    state = report["state"]
    subscription = report["subscription"]
    if state not in ("unmanaged", "active", "renewal_due", "suspended", "cancelled", "expired"):
        raise ValueError("Unknown subscription state")
    definition = None
    if subscription is None:
        if state != "unmanaged" or report["features"] is not None:
            raise ValueError("Missing subscription identity")
    else:
        definition = Definition.model_validate(subscription["definition"])
        if (state == "unmanaged" or subscription.get("schema") != "thinkframe.workspace-subscription.v1"
                or subscription.get("plan_id") != str(definition.plan_id)
                or report["features"] != definition.features.model_dump(mode="json")
                or not 1 <= _integer(subscription["revision"]) <= revision
                or not 1 <= _integer(subscription["definition_revision"]) <= subscription["revision"]
                or not re.fullmatch(r"[0-9a-f]{64}", subscription.get("definition_digest", ""))):
            raise ValueError("Subscription definition changed")
    members = report["members"]
    for key in ("members", "seats", "pending_members", "pending_seats"):
        _integer(members[key])
    usage = report["usage"]
    for key in ("daily_jobs", "monthly_jobs", "peak_member_daily_jobs", "queued_jobs", "running_jobs", "occupied_operation_slots"):
        _integer(usage[key])
    resource_names = ("local_input_tokens", "local_output_tokens", "gemini_tokens", "media_jobs",
                      "cpu_time_reserved_ms", "gpu_time_reserved_ms")
    resources = usage["resources"]
    if set(resources) != set(resource_names):
        raise ValueError("Unexpected resource unit")
    for value in resources.values():
        if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,20}", value):
            raise ValueError("Invalid exact resource quantity")
    if (usage.get("resource_basis") != "conservative_reserved_capacity"
            or usage.get("refunds_applied") is not False
            or usage.get("hardware_utilization_inferred") is not False
            or usage.get("provider_usage_inferred") is not False
            or usage.get("deleted_reservations_reconstructed") is not False):
        raise ValueError("Unverified usage basis")
    remaining = None
    if definition is not None:
        limits = definition.limits.model_dump(mode="json")
        remaining = {
            "members": max(0, definition.member_limit - members["members"] - members["pending_members"]),
            "seats": max(0, definition.seat_limit - members["seats"] - members["pending_seats"]),
            "daily_jobs": max(0, limits["daily_jobs"] - usage["daily_jobs"]),
            "monthly_jobs": max(0, limits["monthly_jobs"] - usage["monthly_jobs"]),
            "concurrent_jobs": max(0, limits["concurrent_jobs"] - usage["occupied_operation_slots"]),
            "resources": {key: str(max(0, limits[key + "_monthly"] - int(resources[key]))) for key in resource_names},
        }
    report["remaining"] = remaining
    report["can_edit"] = report["can_edit"] and writes
    report["restriction_only"] = True
    return report


def install_entitlements(app, credentials, authenticated_user, client):
    @app.post("/v1/entitlements")
    async def entitlements(body: Command, authorization: Bearer, response: Response):
        response.headers["Cache-Control"] = "private, no-store"
        if os.getenv("PYTHON_USAGE_READS_ENABLED") != "true":
            raise HTTPException(404, "Workspace entitlements unavailable")
        writes = os.getenv("THINKFRAME_ENTITLEMENT_WRITES") == "true"
        if body.change is not None and not writes:
            raise HTTPException(403, "Entitlement changes are disabled")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await require_workspace_admin(upstream, headers, body.workspace_id, actor)
                result = await rpc(upstream, headers, "workspace_entitlements", {
                    "p_workspace": str(body.workspace_id),
                    "p_change": body.change.model_dump(mode="json") if body.change is not None else None,
                }, dict)
                return present(result, body, actor, writes)
        except (TimeoutError, httpx.HTTPError, KeyError, TypeError, ValueError, RecursionError):
            raise HTTPException(503, "Entitlement status unavailable. Read current history before a new change.") from None


async def require_execution_entitlement(upstream, headers, workspace, actor, feature, *, durable_required=False):
    """Apply additional policy to a synchronous operation; never grant it."""
    if feature not in Features.model_fields or type(durable_required) is not bool:
        raise ValueError("Unknown execution policy capability")
    result = await rpc(upstream, headers, "check_workspace_execution_entitlement", {
        "p_workspace": str(workspace), "p_feature": feature, "p_durable_required": durable_required,
    }, dict)
    if (result.get("workspace_id") != str(workspace) or result.get("actor_id") != str(actor)
            or result.get("feature") != feature or result.get("durable_required") is not durable_required
            or result.get("execution_granted") is not False or type(result.get("allowed")) is not bool
            or result.get("state") not in ("unmanaged", "active", "suspended", "cancelled", "expired")):
        raise ValueError("Execution policy receipt changed")
    if not result["allowed"]:
        if result.get("reason") == "REGISTERED_DURABLE_COMPUTE_REQUIRED":
            raise HTTPException(403, "Workspace policy requires an approved registered model through durable execution")
        raise HTTPException(403, "Workspace execution policy currently restricts this capability")


async def require_local_chat(upstream,headers,workspace,actor,*,agents=False,comparison=False):
    """Direct chat, agent execution and comparison are separately pausable."""
    await require_execution_entitlement(upstream,headers,workspace,actor,"local_inference",durable_required=True)
    await require_execution_entitlement(upstream,headers,workspace,actor,"chat")
    if comparison:
        await require_execution_entitlement(upstream,headers,workspace,actor,"comparisons")
    if agents:
        await require_execution_entitlement(upstream,headers,workspace,actor,"agents")
