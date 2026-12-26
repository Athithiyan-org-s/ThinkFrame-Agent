"""Offline route planning over trusted, caller-scoped evidence; no execution grant."""

import math
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from execution_policy import AccountEvidence, ModelEvidence, evaluate_eligibility
from provider_contracts import CredentialReference, ExecutionRequest, ModelCapabilities, ModelReference, SafeTokenCount
from provider_retry import FailureAdvice

MAX_CANDIDATES = 128
MAX_OBSERVATION_AGE = timedelta(seconds=30)


class RouteTarget(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    model: ModelReference
    credential: CredentialReference = Field(repr=False)

    def identity(self) -> tuple[str, str, UUID]:
        return self.model.provider_id, self.model.model_id, self.credential.account_id


class RouteCandidate(BaseModel):
    """Server-owned snapshot, never a public request body or an entitlement."""

    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    target: RouteTarget
    request_id: UUID
    workspace_id: UUID
    user_id: UUID
    account: AccountEvidence | None = Field(repr=False)
    evidence: ModelEvidence | None = Field(repr=False)
    capabilities: ModelCapabilities
    # Model-specific conservative token bound, including message framing.
    input_tokens_upper_bound: SafeTokenCount | None
    context_window: SafeTokenCount | None
    remaining_requests: SafeTokenCount | None
    health: Literal["healthy", "unavailable", "unknown"]
    observed_at: datetime
    priority: int = Field(ge=0, le=1000)


@dataclass(frozen=True, slots=True)
class FallbackContext:
    advice: FailureAdvice
    attempted: tuple[RouteTarget, ...]
    remaining_seconds: float


RouteCode = Literal[
    "ROUTE_PLANNED", "FREE_PROVIDER_NOT_VERIFIED", "NO_COMPATIBLE_MODEL",
    "FREE_CAPACITY_EXHAUSTED", "FALLBACK_NOT_ALLOWED", "RETRY_NOT_ALLOWED",
    "RECONCILIATION_REQUIRED",
]


@dataclass(frozen=True, slots=True)
class RouteAdvice:
    code: RouteCode
    target: RouteTarget | None = field(default=None, repr=False)
    not_before: datetime | None = None
    requires_fresh_reservation: bool = False
    new_attempt_id_required: bool = False
    executable: Literal[False] = False


def _aware(value: datetime) -> bool:
    return isinstance(value, datetime) and value.utcoffset() is not None


def _compatible(candidate: RouteCandidate, request: ExecutionRequest) -> bool:
    caps = candidate.capabilities
    return (
        caps.text_input is True and caps.text_output is True and caps.streaming is True
        and caps.output_token_limit is not None
        and caps.output_token_limit >= request.max_output_tokens
        and candidate.context_window is not None
        and candidate.input_tokens_upper_bound is not None
        and candidate.input_tokens_upper_bound > 0
        and candidate.input_tokens_upper_bound + request.max_output_tokens <= candidate.context_window
    )


def plan_text_route(
    request: ExecutionRequest,
    candidates: tuple[RouteCandidate, ...],
    *,
    now: datetime,
    automatic: bool = False,
    fallback: FallbackContext | None = None,
) -> RouteAdvice:
    """Select an advisory target; the caller must reauthorize and reserve anew.

    The request and snapshots are trusted server-side inputs. In particular,
    a token bound is not guessed from characters and quota is only a hint.
    The current eligibility policy permits no live execution at all.
    """
    if not _aware(now) or type(automatic) is not bool or len(candidates) > MAX_CANDIDATES:
        raise ValueError("Invalid route planning context")
    request = ExecutionRequest.model_validate(request.model_dump())
    not_before = now
    attempted: set[tuple[str, str, UUID]] = set()
    excluded_account: tuple[str, UUID] | None = None
    if fallback is not None:
        advice = fallback.advice
        if advice.requires_reconciliation:
            return RouteAdvice("RECONCILIATION_REQUIRED")
        if not automatic:
            return RouteAdvice("FALLBACK_NOT_ALLOWED")
        delay = advice.replan_after_seconds
        remaining = fallback.remaining_seconds
        if (
            advice.executable is not False or advice.credential_review
            or advice.code not in ("PROVIDER_RATE_LIMITED", "PROVIDER_UNAVAILABLE", "PROVIDER_STREAM_TIMEOUT")
            or type(delay) not in (float, int) or not math.isfinite(delay)
            or type(remaining) not in (float, int) or not math.isfinite(remaining)
            or not 0 < delay < remaining <= request.timeout_seconds
            or not 1 <= len(fallback.attempted) <= 2 or request.credential is None
        ):
            return RouteAdvice("RETRY_NOT_ALLOWED")
        attempted = {target.identity() for target in fallback.attempted}
        last = fallback.attempted[-1]
        if len(attempted) != len(fallback.attempted) or last.model != request.model or last.credential != request.credential:
            return RouteAdvice("RETRY_NOT_ALLOWED")
        if advice.code == "PROVIDER_RATE_LIMITED":
            excluded_account = last.model.provider_id, last.credential.account_id
        not_before = now + timedelta(seconds=delay)

    seen: set[tuple[str, str, UUID]] = set()
    eligible = compatible = False
    ready: list[RouteCandidate] = []
    for supplied in candidates:
        # Revalidate even frozen models: model_copy(update=...) is unchecked.
        candidate = RouteCandidate.model_validate(supplied.model_dump())
        target = candidate.target
        identity = target.identity()
        if identity in seen:
            raise ValueError("Duplicate route candidate")
        seen.add(identity)
        if (candidate.request_id != request.request_id or candidate.workspace_id != request.workspace_id
                or candidate.user_id != request.user_id):
            raise ValueError("Route candidate scope mismatch")
        if target.credential.provider_id != target.model.provider_id:
            raise ValueError("Route credential provider mismatch")
        if not automatic and target.model != request.model:
            continue
        if fallback is None and request.credential is not None and target.credential != request.credential:
            continue
        if identity in attempted or (target.model.provider_id, target.credential.account_id) == excluded_account:
            continue
        probe = ExecutionRequest.model_validate({**request.model_dump(), "model": target.model, "credential": target.credential})
        if any(evaluate_eligibility(probe, candidate.account, candidate.evidence, now=at).state != "verified_free_eligible" for at in (now, not_before)):
            continue
        eligible = True
        if not _compatible(candidate, request):
            continue
        compatible = True
        if (
            not _aware(candidate.observed_at)
            or not now - MAX_OBSERVATION_AGE <= candidate.observed_at <= now
            or not_before - candidate.observed_at > MAX_OBSERVATION_AGE
            or candidate.health != "healthy"
            or candidate.remaining_requests is None or candidate.remaining_requests <= 0
        ):
            continue
        ready.append(candidate)

    if not ready:
        if compatible:
            return RouteAdvice("FREE_CAPACITY_EXHAUSTED")
        return RouteAdvice("NO_COMPATIBLE_MODEL" if eligible else "FREE_PROVIDER_NOT_VERIFIED")
    chosen = min(ready, key=lambda c: (c.priority, -(c.remaining_requests or 0), c.target.identity()))
    return RouteAdvice("ROUTE_PLANNED", chosen.target, not_before, True, fallback is not None)
