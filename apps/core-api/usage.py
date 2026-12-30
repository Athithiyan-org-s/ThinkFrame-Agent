"""Caller-scoped accounting; a reservation or claim never implies inference."""

from collections import Counter
from datetime import date, timedelta
from calendar import monthrange
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field

from workspaces import activity_time, require_workspace_admin, workspace_uuid

MAX_BODY = 256 * 1024
Count = Annotated[int, Field(ge=0, le=10000)]
TokenText = Annotated[str, Field(pattern=r"^(0|[1-9][0-9]{0,19})$")]
State = Literal["legacy_reserved", "reserved", "claimed", "cancelled", "expired", "ambiguous", "settled"]


class UsageCounts(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    total: Count
    legacy_reserved: Count
    reserved: Count
    claimed: Count
    cancelled: Count
    expired: Count
    ambiguous: Count
    settled: Count


class SettledUsage(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    input_tokens: TokenText
    output_tokens: TokenText
    total_tokens: TokenText
    cost_status: Literal["zero_reported", "zero_verified", "zero_mixed"]


class UsageHistoryRecord(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    request_id: UUID
    reserved_at: str
    lifecycle_updated_at: str | None
    execution_state: State
    input_tokens: TokenText | None
    output_tokens: TokenText | None
    total_tokens: TokenText | None
    cost_status: Literal["unknown", "zero_reported", "zero_verified"]


class UsageCursor(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    reserved_at: str
    id: UUID


class UsageSummary(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    workspace_id: UUID
    organization_id: UUID | None
    from_reserved_at: str
    to_reserved_at: str
    counts: UsageCounts
    settled_usage: SettledUsage | None
    quota_limit: None
    history: list[UsageHistoryRecord] = Field(max_length=100)
    next_cursor: UsageCursor | None


def validate_tokens(input_tokens: str, output_tokens: str, total_tokens: str):
    if int(total_tokens) < max(int(input_tokens), int(output_tokens)):
        raise ValueError("Inconsistent usage totals")


def validate_summary(summary: UsageSummary, workspace_id: UUID, organization_id: UUID | None,
                     start, end, limit: int, cursor):
    if (summary.workspace_id != workspace_id or summary.organization_id != organization_id
            or activity_time(summary.from_reserved_at) != start or activity_time(summary.to_reserved_at) != end):
        raise ValueError("Invalid usage scope")
    counts = summary.counts.model_dump()
    if sum(v for k, v in counts.items() if k != "total") != summary.counts.total:
        raise ValueError("Invalid usage counts")
    if (summary.counts.settled == 0) != (summary.settled_usage is None):
        raise ValueError("Invalid settled usage state")
    if summary.settled_usage is not None:
        settled = summary.settled_usage
        validate_tokens(settled.input_tokens, settled.output_tokens, settled.total_tokens)
    if len(summary.history) > min(limit, summary.counts.total):
        raise ValueError("Invalid usage page size")
    previous = cursor
    seen = set()
    states = Counter()
    page_totals = [0, 0, 0]
    for record in summary.history:
        timestamp = activity_time(record.reserved_at)
        key = (timestamp, record.request_id)
        if (not start <= timestamp < end or record.request_id in seen
                or (previous is not None and key >= previous)):
            raise ValueError("Invalid usage history ordering")
        if record.lifecycle_updated_at is not None:
            if activity_time(record.lifecycle_updated_at) < timestamp:
                raise ValueError("Invalid lifecycle timestamp")
        elif record.execution_state != "legacy_reserved":
            raise ValueError("Missing lifecycle timestamp")
        values = (record.input_tokens, record.output_tokens, record.total_tokens)
        if record.execution_state == "settled":
            if any(v is None for v in values) or record.cost_status not in {"zero_reported", "zero_verified"}:
                raise ValueError("Invalid settled record")
            validate_tokens(*values)
            if any(int(v) > 2**53 - 1 for v in values):
                raise ValueError("Invalid record token bound")
            for i, value in enumerate(values):
                page_totals[i] += int(value)
        elif any(v is not None for v in values) or record.cost_status != "unknown":
            raise ValueError("Unsettled record contains claimed usage")
        seen.add(record.request_id)
        states[record.execution_state] += 1
        previous = key
    if any(value > counts[state] for state, value in states.items()):
        raise ValueError("Usage history exceeds counts")
    if summary.settled_usage is not None:
        limits = (summary.settled_usage.input_tokens, summary.settled_usage.output_tokens,
                  summary.settled_usage.total_tokens)
        if any(value > int(bound) for value, bound in zip(page_totals, limits)):
            raise ValueError("History exceeds settled usage")
    if cursor is None and len(summary.history) != min(limit, summary.counts.total):
        raise ValueError("Incomplete initial usage page")
    if summary.next_cursor is not None:
        if (len(summary.history) != limit or previous is None
                or (activity_time(summary.next_cursor.reserved_at), summary.next_cursor.id) != previous
                or summary.counts.total <= len(summary.history)):
            raise ValueError("Invalid usage cursor")
    elif cursor is None and summary.counts.total > len(summary.history):
        raise ValueError("Missing usage cursor")


async def read_workspace_usage(upstream: httpx.AsyncClient, headers: dict[str, str],
                               user_id: UUID, workspace_id: UUID, organization_id: UUID | None,
                               from_reserved_at: str, to_reserved_at: str, limit: int,
                               before_reserved_at: str | None = None, before_id: str | None = None) -> UsageSummary:
    if not 1 <= limit <= 100 or (before_reserved_at is None) != (before_id is None):
        raise HTTPException(400, "Invalid usage filters")
    cursor = None
    try:
        start = activity_time(from_reserved_at)
        end = activity_time(to_reserved_at)
        if not timedelta(0) < end - start <= timedelta(days=31):
            raise ValueError("Invalid range")
        if before_reserved_at is not None and before_id is not None:
            stamp = activity_time(before_reserved_at)
            if not start <= stamp < end:
                raise ValueError("Invalid cursor range")
            cursor = (stamp, workspace_uuid(before_id, 400, "Invalid usage filters"))
    except ValueError:
        raise HTTPException(400, "Invalid usage filters") from None

    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    params = {
        "p_workspace_id": str(workspace_id),
        "p_organization_id": str(organization_id) if organization_id else None,
        "p_from": start.isoformat(),
        "p_to": end.isoformat(),
        "p_limit": limit,
        "p_before_reserved_at": cursor[0].isoformat() if cursor else None,
        "p_before_id": str(cursor[1]) if cursor else None,
    }
    async with upstream.stream("POST", "/rest/v1/rpc/read_ai_workspace_usage", headers=headers, json=params) as response:
        if response.status_code in (401, 403):
            raise HTTPException(response.status_code, "Forbidden" if response.status_code == 403 else "Unauthorized")
        if response.status_code == 400:
            raise HTTPException(400, "Invalid usage filters or range")
        response.raise_for_status()
        body = bytearray()
        async for chunk in response.aiter_bytes():
            if len(body) + len(chunk) > MAX_BODY:
                raise ValueError("Usage response too large")
            body.extend(chunk)
    summary = UsageSummary.model_validate_json(bytes(body))
    validate_summary(summary, workspace_id, organization_id, start, end, limit, cursor)
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    return summary


class CapacityRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    scope: Literal["capacity"]
    timeline: bool = Field(default=False, strict=True)
    revision: int | None = Field(strict=True, default=None, ge=0, le=2147483646)
    monthly: int | None = Field(strict=True, default=None, ge=0, le=3100000)
    member_daily: int | None = Field(strict=True, default=None, ge=0, le=100000)


class RoleUsage(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: str = Field(pattern="^[a-z_]{1,32}$")
    calls: int = Field(ge=1)
    inputs: int = Field(ge=0)
    outputs: int = Field(ge=1)


class CapacityChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    revision: int
    changed_at: str
    changed_by: UUID | None
    monthly: int | None
    member_daily: int | None


class Capacity(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    day: str
    revision: int
    monthly: int | None
    member_daily: int | None
    month_admitted: int = Field(ge=0)
    peak_member: int = Field(ge=0)
    can_edit: bool
    roles: list[RoleUsage] = Field(max_length=16)
    history: list[CapacityChange] = Field(max_length=10)


class ComputeOccupancy(BaseModel):
    model_config=ConfigDict(extra="forbid",strict=True)
    workload: Literal["local_chat","neural_media","model_training"]
    device_class: Literal["cpu","cuda"]
    attempts: int = Field(ge=1)
    active: int = Field(ge=0)
    succeeded: int = Field(ge=0)
    interrupted: int = Field(ge=0)
    lease_ms: int = Field(ge=0)


class LedgerWindow(Capacity):
    compute: list[ComputeOccupancy] = Field(max_length=6)
    daily_counts: list[Annotated[int,Field(strict=True,ge=0)]] = Field(min_length=1,max_length=31)
    daily_ceiling: int | None = Field(ge=0,le=100000)


class CapacityWindow(LedgerWindow):
    status: Literal["uncapped","available","near_limit","paused","exhausted"]
    remaining_today: int | None
    remaining_month: int | None
    even_daily_share: int | None


def capacity_window(report: LedgerWindow):
    today=date.fromisoformat(report.day)
    slots=report.compute
    if len({(r.device_class,r.workload) for r in slots})!=len(slots) or any(
            r.succeeded+r.active+r.interrupted>r.attempts for r in slots):
        raise HTTPException(502,"Invalid compute occupancy")
    counts=report.daily_counts
    if len(counts)!=today.day or sum(counts)!=report.month_admitted:
        raise HTTPException(502,"Inconsistent capacity ledger")
    days_left=monthrange(today.year,today.month)[1]-today.day+1
    monthly=None if report.monthly is None else max(0,report.monthly-report.month_admitted)
    daily=None if report.daily_ceiling is None else max(0,report.daily_ceiling-counts[-1])
    limits=[(cap,used) for cap,used in (
        (report.monthly,report.month_admitted),(report.daily_ceiling,counts[-1])) if cap is not None]
    status="available" if limits else "uncapped"
    if any(cap==0 for cap,_ in limits):
        status="paused"
    elif any(used>=cap for cap,used in limits):
        status="exhausted"
    elif any(used*10>=cap*9 for cap,used in limits):
        status="near_limit"
    return CapacityWindow(**report.model_dump(),status=status,remaining_month=monthly,
        remaining_today=min((cap for cap in (daily,monthly) if cap is not None),default=None),
        even_daily_share=monthly//days_left if monthly is not None else None)


class Restriction(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: Literal["admin","manager","member"]
    kind: Literal["chat_response","comparison","agent_run","knowledge_ingest","team_run",
                  "workflow_run","local_chat","gemini_chat","local_speech","neural_media","model_training"]


class RolePolicyRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    scope: Literal["roles"]
    revision: int | None = Field(strict=True,default=None,ge=0,le=2147483646)
    restrictions: list[Restriction] | None = Field(default=None,max_length=33)


class RoleChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    revision: int
    restrictions: list[Restriction] = Field(max_length=33)
    changed_at: str
    changed_by: UUID | None


class RolePolicy(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    revision: int
    can_edit: bool
    restrictions: list[Restriction] = Field(max_length=33)
    history: list[RoleChange] = Field(max_length=10)


class ExecutionPolicyRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    revision: int | None = Field(strict=True, default=None, ge=0, le=2147483646)
    daily_jobs: int | None = Field(strict=True, default=None, ge=0, le=100000)


class JobMetrics(BaseModel):
    model_config = ConfigDict(extra="forbid")
    kind: str = Field(pattern="^[a-z_]{1,64}$")
    retained: int = Field(ge=0)
    succeeded: int = Field(ge=0)
    failed: int = Field(ge=0)
    active: int = Field(ge=0)
    mean_completion_ms: int | None = Field(ge=0)


class PolicyChange(BaseModel):
    model_config = ConfigDict(extra="forbid")
    revision: int
    changed_at: str
    changed_by: UUID | None
    daily_jobs: int | None


class ExecutionPolicy(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    day: str
    can_edit: bool
    revision: int
    daily_jobs: int | None
    admissions: int
    activity: list[JobMetrics] = Field(max_length=32)
    changes: list[PolicyChange] = Field(max_length=10)


class QuoteTerms(BaseModel):
    model_config = ConfigDict(extra="forbid")
    statement_id: UUID
    plan_name: str = Field(min_length=1,max_length=80,pattern=r"^[^\x00-\x1f\x7f]+$")
    currency: Literal["USD","EUR","GBP","INR"]
    seats: int = Field(strict=True,ge=1,le=100000)
    monthly_unit_minor: int = Field(strict=True,ge=0,le=100000000)


class NewQuote(QuoteTerms):
    action: Literal["create"]
    id: UUID
    consent: ExplicitConsent


class VoidQuote(BaseModel):
    model_config = ConfigDict(extra="forbid")
    action: Literal["void"]
    id: UUID
    consent: ExplicitConsent


class InternalQuote(QuoteTerms):
    id: UUID
    workspace_id: UUID
    issued_at: str
    voided_at: str | None
    kind: Literal["internal_pro_forma"]
    estimate_minor: int = Field(strict=True,ge=0,le=10**13)
    amount_due_minor: Literal[0]


class StatementRequest(BaseModel):
    quote: NewQuote | VoidQuote | None = None
    issue_month: str | None = Field(default=None, pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    revision: int | None = Field(default=None, strict=True, ge=0, le=2147483646)
    enabled: bool | None = Field(default=None, strict=True)


class MonthlyRecord(BaseModel):
    model_config = ConfigDict(extra="forbid")
    month: str = Field(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")
    receipts: int = Field(ge=1)
    input_tokens: TokenText
    output_tokens: TokenText
    total_tokens: TokenText
    cost_status: Literal["zero_verified"]


class ReportingDocument(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    month: str
    issued_at: str
    subscription_revision: int
    summary: MonthlyRecord


class StatementResponse(BaseModel):
    quotes: list[InternalQuote] = Field(max_length=500)
    current_month: str
    documents: list[ReportingDocument] = Field(max_length=120)
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    revision: int
    enabled: bool
    can_edit: bool
    statements: list[MonthlyRecord] = Field(max_length=12)


def install_execution_policy(app, credentials, authenticated_user, client):
    from billing import install_billing
    install_billing(app,credentials,authenticated_user,client)
    import asyncio
    import os
    from offline_api import Bearer, rpc

    @app.post("/v1/execution-policy", response_model=ExecutionPolicy | CapacityWindow | Capacity | RolePolicy)
    async def policy(body: ExecutionPolicyRequest | CapacityRequest | RolePolicyRequest, authorization: Bearer):
        if os.getenv("PYTHON_USAGE_READS_ENABLED") != "true":
            raise HTTPException(404, "Unavailable")
        editing = body.revision is not None
        if editing and os.getenv("THINKFRAME_WORKSPACE_LIMIT_WRITES") != "true":
            raise HTTPException(403, "Policy changes disabled")
        if isinstance(body, RolePolicyRequest):
            if editing != (body.restrictions is not None):
                raise HTTPException(400, "Specify revision and restrictions together")
        elif isinstance(body, CapacityRequest):
            supplied = body.model_fields_set & {"monthly", "member_daily", "revision"}
            if supplied and (not editing or len(supplied)!=3):
                raise HTTPException(400, "Specify both limits and revision")
        elif editing != ("daily_jobs" in body.model_fields_set):
            raise HTTPException(400, "Specify both revision and limit when editing")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await require_workspace_admin(upstream, headers, body.workspace_id, actor)
                if isinstance(body, RolePolicyRequest):
                    result = await rpc(upstream, headers, "role_admission", {
                        "w":str(body.workspace_id),"expected":body.revision,
                        "denied":None if not editing else [rule.model_dump() for rule in body.restrictions],
                    }, RolePolicy)
                    if result.workspace_id!=body.workspace_id or editing and (
                            result.revision!=body.revision+1 or result.restrictions!=body.restrictions):
                        raise HTTPException(502, "Invalid role policy")
                    return result.model_copy(update={"can_edit":result.can_edit and
                        os.getenv("THINKFRAME_WORKSPACE_LIMIT_WRITES")=="true"})
                if isinstance(body, CapacityRequest):
                    report = await rpc(upstream, headers, "capacity_timeline" if body.timeline else "capacity_report", {
                        "w": str(body.workspace_id), "expected": body.revision,
                        "m": body.monthly, "d": body.member_daily,
                    }, LedgerWindow if body.timeline else Capacity)
                    if isinstance(report,LedgerWindow):
                        report=capacity_window(report)
                    if report.workspace_id != body.workspace_id or editing and (
                        report.revision != body.revision+1 or report.monthly != body.monthly
                        or report.member_daily != body.member_daily
                    ):
                        raise HTTPException(502, "Capacity scope changed")
                    return report.model_copy(update={
                        "can_edit": report.can_edit and os.getenv("THINKFRAME_WORKSPACE_LIMIT_WRITES") == "true",
                    })
                result = await rpc(upstream, headers, "workspace_execution_policy", {
                    "p_workspace": str(body.workspace_id), "p_revision": body.revision,
                    "p_limit": body.daily_jobs,
                }, ExecutionPolicy)
                if result.workspace_id != body.workspace_id or editing and (
                        result.revision != body.revision + 1 or result.daily_jobs != body.daily_jobs):
                    raise HTTPException(502, "Policy scope changed")
                return result.model_copy(update={
                    "can_edit": result.can_edit and os.getenv("THINKFRAME_WORKSPACE_LIMIT_WRITES") == "true",
                })
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Policy unavailable") from None

    @app.post("/v1/workspace-statement", response_model=StatementResponse)
    async def statement(body: StatementRequest, authorization: Bearer):
        if os.getenv("PYTHON_USAGE_READS_ENABLED") != "true":
            raise HTTPException(404, "Unavailable")
        writes = os.getenv("THINKFRAME_STATEMENT_WRITES") == "true"
        if sum(value is not None for value in (body.enabled,body.issue_month,body.quote)) != int(body.revision is not None):
            raise HTTPException(400, "Missing subscription revision")
        if body.revision is not None and not writes:
            raise HTTPException(403, "Statements read only")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await require_workspace_admin(upstream, headers, body.workspace_id, actor)
                report = await rpc(upstream, headers, "quoted_statements", {
                    "p_quote":body.quote.model_dump(mode="json") if body.quote else None,
                    "p_month":body.issue_month,
                    "p_workspace":str(body.workspace_id), "p_revision":body.revision, "p_enabled":body.enabled,
                }, StatementResponse)
                if (report.workspace_id != body.workspace_id or (report.statements and not report.enabled)
                        or body.issue_month is not None and (body.revision != report.revision or
                            body.issue_month not in {entry.month for entry in report.documents})
                        or body.enabled is not None and (
                            report.enabled != body.enabled or report.revision != body.revision + 1)):
                    raise HTTPException(502, "Invalid subscription")
                for quote in report.quotes:
                    if (quote.workspace_id!=body.workspace_id
                            or quote.estimate_minor!=quote.seats*quote.monthly_unit_minor):
                        raise HTTPException(502,"Invalid quote scope or estimate")
                if body.quote:
                    item=next((q for q in report.quotes if q.id==body.quote.id),None)
                    if not item or report.revision!=body.revision:
                        raise HTTPException(502,"Quote not confirmed")
                    if isinstance(body.quote,NewQuote):
                        if item.voided_at or any(getattr(item,k)!=v for k,v in body.quote.model_dump(
                                include=set(QuoteTerms.model_fields)).items()):
                            raise HTTPException(502,"Quote terms changed")
                    elif not item.voided_at:
                        raise HTTPException(502,"Void not confirmed")
                for entry in report.documents:
                    if entry.month != entry.summary.month or entry.month>=report.current_month:
                        raise HTTPException(502, "Invalid statement period")
                for record in [*report.statements, *(entry.summary for entry in report.documents)]:
                    validate_tokens(record.input_tokens, record.output_tokens, record.total_tokens)
                return report.model_copy(update={"can_edit": report.can_edit and writes})
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Statements unavailable") from None
