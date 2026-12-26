"""Account health transitions and routing projection; no provider transport."""

import asyncio
from collections.abc import Mapping
from datetime import datetime, timedelta
from typing import Literal, Protocol
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, model_validator

from provider_contracts import ExecutionRequest, HostedProvider
from provider_routing import (
    MAX_CANDIDATES, MAX_OBSERVATION_AGE, FallbackContext, RouteAdvice, RouteCandidate, plan_text_route,
)


class HealthScope(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    provider_id: HostedProvider
    account_id: UUID


EventKind = Literal["healthy", "transient_failure", "rate_limited", "credential_failure", "cost_unsafe", "reviewed_recovery"]
HealthStatus = Literal["healthy", "unknown", "degraded", "circuit_open", "rate_limited", "review_required", "recovery_required"]


class HealthEvent(BaseModel):
    """Trusted observation; reviewed_recovery requires external operator evidence."""

    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    scope: HealthScope
    credential_id: UUID = Field(repr=False)
    observed_at: AwareDatetime
    kind: EventKind
    rate_limit_until: AwareDatetime | None = None

    @model_validator(mode="after")
    def valid_reset(self):
        if self.rate_limit_until is not None and (
            self.kind != "rate_limited" or self.rate_limit_until < self.observed_at
        ):
            raise ValueError("Invalid rate-limit reset")
        return self


class AccountHealth(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    scope: HealthScope
    credential_id: UUID = Field(repr=False)
    revision: int = Field(ge=1, le=2**53 - 1)
    observed_at: AwareDatetime
    last_successful: bool
    failures: int = Field(ge=0, le=7)
    circuit_until: AwareDatetime | None = None
    rate_limit_until: AwareDatetime | None = None
    rate_limit_unknown: bool = False
    review_reason: Literal["credential", "cost"] | None = None

    @model_validator(mode="after")
    def consistent_success(self):
        if self.last_successful and (
            self.failures or self.circuit_until or self.rate_limit_until
            or self.rate_limit_unknown or self.review_reason
        ):
            raise ValueError("Inconsistent healthy observation")
        if bool(self.failures) != (self.circuit_until is not None):
            raise ValueError("Inconsistent circuit state")
        return self


class HealthError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


_COOLDOWNS = (5, 10, 30, 60, 120, 240, 300)


def _check_clock(now: datetime):
    if not isinstance(now, datetime) or now.utcoffset() is None:
        raise ValueError("Timezone-aware clock required")


def health_status(snapshot: AccountHealth | None, *, now: datetime) -> HealthStatus:
    _check_clock(now)
    if snapshot is None:
        return "unknown"
    state = AccountHealth.model_validate(snapshot.model_dump())
    if state.review_reason is not None:
        return "review_required"
    if state.rate_limit_unknown or (state.rate_limit_until is not None and now < state.rate_limit_until):
        return "rate_limited"
    if state.circuit_until is not None and now < state.circuit_until:
        return "circuit_open" if state.failures >= 3 else "degraded"
    if not state.last_successful:
        return "recovery_required"
    if not now - MAX_OBSERVATION_AGE <= state.observed_at <= now:
        return "unknown"
    return "healthy"


def transition_health(previous: AccountHealth | None, event: HealthEvent, *, now: datetime) -> AccountHealth:
    """Compute one monotonic update; time passing alone never restores health."""
    _check_clock(now)
    event = HealthEvent.model_validate(event.model_dump())
    if not now - MAX_OBSERVATION_AGE <= event.observed_at <= now:
        raise HealthError("HEALTH_OBSERVATION_STALE")
    state = AccountHealth.model_validate(previous.model_dump()) if previous is not None else None
    if state is not None:
        if state.scope != event.scope:
            raise HealthError("HEALTH_SCOPE_MISMATCH")
        if event.observed_at <= state.observed_at:
            raise HealthError("HEALTH_OBSERVATION_STALE")
    values = state.model_dump() if state is not None else {
        "scope": event.scope, "credential_id": event.credential_id, "revision": 0,
        "observed_at": event.observed_at, "last_successful": False, "failures": 0,
    }
    values.update(revision=values["revision"] + 1, credential_id=event.credential_id,
                  observed_at=event.observed_at, last_successful=False)
    if event.kind in ("healthy", "reviewed_recovery"):
        if state is not None:
            if any(end is not None and end > event.observed_at for end in (state.rate_limit_until, state.circuit_until)):
                raise HealthError("HEALTH_RECOVERY_BLOCKED")
            if (state.review_reason or state.rate_limit_unknown) and event.kind != "reviewed_recovery":
                raise HealthError("HEALTH_REVIEW_REQUIRED")
        values.update(last_successful=True, failures=0, circuit_until=None, rate_limit_until=None,
                      rate_limit_unknown=False, review_reason=None)
    elif event.kind == "transient_failure":
        failures = min(values["failures"] + 1, len(_COOLDOWNS))
        end = event.observed_at + timedelta(seconds=_COOLDOWNS[failures - 1])
        old_end = values.get("circuit_until")
        values.update(failures=failures, circuit_until=max(old_end, end) if old_end is not None else end)
    elif event.kind == "rate_limited":
        old_end = values.get("rate_limit_until")
        end = event.rate_limit_until
        values["rate_limit_until"] = max(old_end, end) if old_end is not None and end is not None else old_end or end
        values["rate_limit_unknown"] = values.get("rate_limit_unknown", False) or end is None
    elif event.kind == "cost_unsafe":
        values["review_reason"] = "cost"
    elif event.kind == "credential_failure" and values.get("review_reason") != "cost":
        values["review_reason"] = "credential"
    return AccountHealth.model_validate(values)


class HealthStore(Protocol):
    """Trusted durable adapter contract; revisions must never be reset or deleted."""

    async def read(self, scope: HealthScope) -> AccountHealth | None: ...
    async def compare_and_swap(self, scope: HealthScope, expected_revision: int | None, updated: AccountHealth) -> bool: ...


async def record_health_event(store: HealthStore, event: HealthEvent, *, now: datetime) -> AccountHealth:
    """Exactly one CAS attempt. An uncertain write is never silently replayed."""
    event = HealthEvent.model_validate(event.model_dump())
    try:
        async with asyncio.timeout(5):
            previous = await store.read(event.scope)
    except Exception:
        raise HealthError("HEALTH_READ_UNAVAILABLE") from None
    updated = transition_health(previous, event, now=now)
    try:
        async with asyncio.timeout(5):
            saved = await store.compare_and_swap(event.scope, previous.revision if previous is not None else None, updated)
    except Exception:
        saved = None
    if saved is True:
        return updated
    if saved is False:
        raise HealthError("HEALTH_REVISION_CONFLICT")
    # An ambiguous response permits one read-back, never another write.
    try:
        async with asyncio.timeout(5):
            confirmed = await store.read(event.scope)
    except Exception:
        confirmed = None
    if confirmed == updated:
        return updated
    raise HealthError("HEALTH_WRITE_OUTCOME_UNKNOWN")


def apply_account_health(candidate: RouteCandidate, snapshot: AccountHealth | None, *, now: datetime) -> RouteCandidate:
    """Require both model health and a fresh account observation; never promote unknowns."""
    candidate = RouteCandidate.model_validate(candidate.model_dump())
    credential = candidate.target.credential
    scope = HealthScope(provider_id=credential.provider_id, account_id=credential.account_id)
    if snapshot is not None and snapshot.scope != scope:
        raise HealthError("HEALTH_SCOPE_MISMATCH")
    status = health_status(snapshot, now=now)
    health = "unknown"
    observed = candidate.observed_at
    if status not in ("healthy", "unknown") or candidate.health == "unavailable":
        health = "unavailable"
    elif (status == "healthy" and snapshot is not None and snapshot.credential_id == credential.credential_id
          and candidate.health == "healthy" and observed.utcoffset() is not None):
        health = "healthy"
        # The existing planner rechecks this timestamp at fallback time.
        observed = min(observed, snapshot.observed_at)
    return RouteCandidate.model_validate({**candidate.model_dump(), "health": health, "observed_at": observed})


def plan_with_account_health(request: ExecutionRequest, candidates: tuple[RouteCandidate, ...],
                             observations: Mapping[HealthScope, AccountHealth], *, now: datetime,
                             automatic: bool = False, fallback: FallbackContext | None = None) -> RouteAdvice:
    # Bound the work before projecting health. Missing observations fail closed.
    if len(candidates) > MAX_CANDIDATES:
        raise ValueError("Invalid route planning context")
    projected = tuple(apply_account_health(candidate, observations.get(HealthScope(
        provider_id=candidate.target.credential.provider_id, account_id=candidate.target.credential.account_id)),
        now=now) for candidate in candidates)
    return plan_text_route(request, projected, now=now, automatic=automatic, fallback=fallback)
