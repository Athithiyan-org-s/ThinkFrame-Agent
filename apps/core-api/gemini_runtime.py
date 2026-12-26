"""Claim-bound Gemini streaming; live dispatch requires a separately enabled operator scope."""

import asyncio
from hashlib import sha256
import json
import os
from collections.abc import Awaitable, Callable, Mapping
from contextlib import aclosing
from dataclasses import replace
from datetime import UTC, datetime
from time import monotonic_ns
from typing import TypeVar
from uuid import UUID

import httpx
from execution_policy import ScopedQuotaCoordinator, TrustedQuotaRPC
from provider_contracts import ExecutionRequest, Finish, ProviderStreamError, TextDelta, TokenUsage
from provider_health import AccountHealth, HealthScope, plan_with_account_health
from provider_routing import RouteCandidate
from provider_runtime import RehearsalMetrics, RehearsalResult, RuntimeErrorCode, prepare_text, prepare_gemini_payload, count_gemini_payload
from provider_stream import StreamLimits, decode_text_stream
from runtime_vault import ClaimQuery, RuntimeVaultBroker, RuntimeVaultError

T = TypeVar("T")
BeforeDispatch = Callable[[], Awaitable[None]]
BeforeTokenCount = Callable[[str, str, int], Awaitable[None]]
AdoptReservation = Callable[[int], Awaitable[bool]]
RecordTokenCount = Callable[[dict[str, object]], Awaitable[None]]
HoldAnswer = Callable[[str, str, TokenUsage, int, int], Awaitable[None]]


async def _cancellable(operation: Callable[[], Awaitable[T]], cancel: asyncio.Event | None, timeout: float) -> T:
    """Bound the entire HTTP operation, including connection and response headers."""
    if cancel is not None and cancel.is_set():
        raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
    if timeout <= 0:
        raise RuntimeErrorCode("PROVIDER_STREAM_TIMEOUT")
    task = asyncio.ensure_future(operation())
    watcher = asyncio.create_task(cancel.wait()) if cancel is not None else None
    tasks = (task, watcher) if watcher is not None else (task,)
    try:
        done, _ = await asyncio.wait(tasks, timeout=timeout, return_when=asyncio.FIRST_COMPLETED)
        if watcher is not None and watcher in done:
            raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
        if task not in done:
            raise RuntimeErrorCode("PROVIDER_STREAM_TIMEOUT")
        return task.result()
    finally:
        for pending in tasks:
            if not pending.done():
                pending.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


async def rehearse_claimed_gemini(
    request: ExecutionRequest, candidate: RouteCandidate, health: Mapping[HealthScope, AccountHealth],
    *, rpc: TrustedQuotaRPC, claim_query: ClaimQuery, transport: httpx.MockTransport,
    record_token_count: RecordTokenCount | None = None,
    cancel: asyncio.Event | None = None, clock: Callable[[], datetime] = lambda: datetime.now(UTC),
) -> RehearsalResult:
    """Exercise the full Gemini claim/stream/accounting boundary on fixtures.

    The query, RPC and candidate are trusted test dependencies. Never wire this
    entry point to a browser, real SQL connector or a network-capable transport.
    The claim is not a live authorization; unknown cost withholds answer text.
    No automatic fallback, retry, quota refund or catalog-key fallback occurs.
    """
    if type(transport) is not httpx.MockTransport or not callable(claim_query):
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    return await _execute_claimed_gemini(request, candidate, health, rpc=rpc,
        claim_query=claim_query, transport=transport, cancel=cancel, clock=clock,
        record_token_count=record_token_count)


def _live_scope(request: ExecutionRequest, candidate: RouteCandidate) -> bool:
    """Require the operator's exact account, credential, workspace, user and model scope."""
    from gemini_chat_contracts import authorized_model
    if (os.getenv("PYTHON_GEMINI_LIVE_EXECUTION_ENABLED") != "true"
            or os.getenv("PYTHON_VAULT_RUNTIME_ENABLED") != "true"
            or os.getenv("PYTHON_GEMINI_BYOK_ENABLED") != "true"
            or os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED") == "true"):
        return False
    ref = request.credential
    if ref is None or request.model.provider_id != "gemini" or candidate.target.credential != ref:
        return False
    try:
        scope = tuple(UUID(os.environ[name]) for name in (
            "AI_GEMINI_LIVE_ACCOUNT_ID", "AI_GEMINI_LIVE_CREDENTIAL_ID",
            "AI_GEMINI_LIVE_WORKSPACE_ID", "AI_GEMINI_LIVE_USER_ID"))
    except (ValueError, KeyError):
        return False
    return (scope == (ref.account_id, ref.credential_id, request.workspace_id, request.user_id)
            and authorized_model(request.model.model_id)
            and candidate.target.model == request.model)


async def execute_claimed_gemini(
    request: ExecutionRequest, candidate: RouteCandidate,
    health: Mapping[HealthScope, AccountHealth], *, rpc: TrustedQuotaRPC,
    cancel: asyncio.Event | None = None, before_dispatch: BeforeDispatch | None = None,
    before_token_count: BeforeTokenCount | None = None,
    adopt_reservation: AdoptReservation | None = None,
    record_token_count: RecordTokenCount | None = None,
    hold_answer: HoldAnswer | None = None,
) -> RehearsalResult:
    """Private worker entry point. No mock dependencies or caller-supplied transport.

    Deployment must provision fresh independent free/billing evidence and a dedicated
    runtime broker. A single scope must be explicitly authorized by the operator.
    This is never called by the public API or offline agent worker.
    """
    return await _execute_claimed_gemini(request, candidate, health, rpc=rpc,
        claim_query=None, transport=None, cancel=cancel, clock=lambda: datetime.now(UTC),
        before_dispatch=before_dispatch, before_token_count=before_token_count,
        adopt_reservation=adopt_reservation,
        record_token_count=record_token_count,
        hold_answer=hold_answer)


async def _execute_claimed_gemini(
    request: ExecutionRequest, candidate: RouteCandidate, health: Mapping[HealthScope, AccountHealth],
    *, rpc: TrustedQuotaRPC, claim_query: ClaimQuery | None, transport: httpx.MockTransport | None,
    cancel: asyncio.Event | None, clock: Callable[[], datetime],
    before_dispatch: BeforeDispatch | None = None,
    before_token_count: BeforeTokenCount | None = None,
    adopt_reservation: AdoptReservation | None = None,
    record_token_count: RecordTokenCount | None = None,
    hold_answer: HoldAnswer | None = None,
) -> RehearsalResult:
    live = transport is None and claim_query is None
    if not live and (type(transport) is not httpx.MockTransport or not callable(claim_query)):
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    try:
        request = ExecutionRequest.model_validate(request.model_dump())
        candidate = RouteCandidate.model_validate(candidate.model_dump())
    except Exception:
        raise RuntimeErrorCode("INVALID_REQUEST") from None
    if live and not _live_scope(request, candidate):
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    if live and (before_dispatch is None or record_token_count is None):
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    if hold_answer is not None and (not live or before_dispatch is None):
        raise RuntimeErrorCode("INVALID_REQUEST")
    pieces: list[str] = []
    answer_bytes = 0
    finish_reason = None
    started = monotonic_ns()
    deadline = asyncio.get_running_loop().time() + request.timeout_seconds
    first_text = None
    stream_start = None
    usage = None
    ceiling = None
    phase = "plan"
    dispatched = False
    reconcile = False
    reserved = False
    claim_started = False
    claimed = False
    settling = False
    quota = None

    provider_input_tokens=None
    provider_input_digest=None
    provider_input_exact=False

    def elapsed():
        return max(0, (monotonic_ns() - started) // 1_000_000)

    def result(code):
        metrics = RehearsalMetrics(elapsed(), first_text, phase, ceiling, usage, dispatched, reconcile,
                                   provider_input_tokens,provider_input_digest,provider_input_exact)
        return RehearsalResult(request.request_id, request.model.provider_id, code,
                               simulated=not live, metrics=metrics)

    def check_cancel():
        if cancel is not None and cancel.is_set():
            raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")

    try:
        if request.model.provider_id != "gemini" or candidate.target.model != request.model:
            return result("FREE_PROVIDER_NOT_VERIFIED")
        check_cancel()
        plan = plan_with_account_health(request, (candidate,), health, now=clock())
        if plan.target is None:
            return result(plan.code)
        request = ExecutionRequest.model_validate({**request.model_dump(), "credential": plan.target.credential})
        bound = candidate.input_tokens_upper_bound
        if type(bound) is not int or not 1 <= bound <= 1_000_000 - request.max_output_tokens:
            return result("INVALID_TOKEN_BOUND")
        ceiling = bound + request.max_output_tokens
        # Validate the text-only wire shape before spending any reservation.
        reviewed_payload=prepare_gemini_payload(request.model.model_id,request.messages,request.max_output_tokens)
        quota = ScopedQuotaCoordinator(rpc, token_ceiling=ceiling)
        async with asyncio.timeout_at(deadline):
            if before_token_count is not None:
                phase="authorize_payload"
                await before_token_count(reviewed_payload.url,reviewed_payload.payload_digest,ceiling)
                check_cancel()
            phase = "reserve"
            if adopt_reservation is not None:
                # Only a separately fenced controller-admission receipt may
                # adopt an unclaimed reservation. ALREADY_RESERVED alone never
                # reaches this path and cannot replay a claimed/uncertain call.
                if await adopt_reservation(ceiling) is not True:
                    return result("GRAPH_QUOTA_ADMISSION_UNAVAILABLE")
            else:
                reservation = await quota.reserve(request, candidate.account, candidate.evidence)
                if reservation.code != "RESERVED":
                    reconcile = reservation.code == "RESERVATION_OUTCOME_UNKNOWN"
                    return result(reservation.code)
            reserved = True
            # Conservative until accounting or durable expiry is confirmed.
            reconcile = True
            check_cancel()
            phase = "revalidate"
            if plan_with_account_health(request, (candidate,), health, now=clock()).target != plan.target:
                return result("FREE_PROVIDER_NOT_VERIFIED")
            check_cancel()
            phase = "claim"
            claim_started = True
            reconcile = True
            grant = await RuntimeVaultBroker(claim_query, clock=clock).claim(request, ceiling)
            claimed = True
            check_cancel()
            prepared = prepare_text(request, grant.secret)
            phase = "stream"

            async def read_stream():
                nonlocal dispatched, first_text, usage, answer_bytes, finish_reason, stream_start
                nonlocal phase, provider_input_tokens, provider_input_digest, provider_input_exact
                check_cancel()
                if (grant.claimed_until - clock()).total_seconds() <= 0.5:
                    raise RuntimeErrorCode("CREDENTIAL_LEASE_EXPIRED")
                # Recheck the operator scope just before real dispatch. The real
                # SQL broker has already checked the reservation, health and ownership.
                if live and not _live_scope(request, candidate):
                    raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
                async with httpx.AsyncClient(transport=transport, trust_env=False,
                        follow_redirects=False, verify=True, timeout=httpx.Timeout(request.timeout_seconds)) as client:
                    if request.model.provider_id=="gemini":
                        payload_digest=sha256(json.dumps(prepared.body,sort_keys=True,
                            separators=(",",":"),ensure_ascii=False,allow_nan=False).encode("utf-8")).hexdigest()
                        if prepared.url!=reviewed_payload.url or payload_digest!=reviewed_payload.payload_digest:
                            raise RuntimeErrorCode("PROVIDER_REQUEST_CHANGED")
                        # countTokens itself transfers the full payload. This
                        # recheck is separate from the inference effect marker.
                        if before_token_count is not None:
                            phase="authorize_payload"
                            await before_token_count(prepared.url,payload_digest,ceiling)
                            check_cancel()
                        phase="count_tokens"
                        measured=await count_gemini_payload(client,prepared,request.model.model_id,
                            timeout_seconds=min(8,request.timeout_seconds))
                        if measured is not None:
                            provider_input_tokens=measured.input_tokens
                            provider_input_digest=measured.payload_digest
                            provider_input_exact=True
                        account=candidate.account
                        model_evidence=candidate.evidence
                        if account is None or model_evidence is None:
                            raise RuntimeErrorCode("FREE_PROVIDER_NOT_VERIFIED")
                        route_revision=sha256(json.dumps({
                            "model":request.model.model_dump(mode="json"),
                            "account":account.model_dump(mode="json"),
                            "evidence":model_evidence.model_dump(mode="json"),
                        },sort_keys=True,separators=(",",":"),ensure_ascii=False).encode("utf-8")).hexdigest()
                        payload_digest=sha256(json.dumps(prepared.body,sort_keys=True,
                            separators=(",",":"),ensure_ascii=False).encode("utf-8")).hexdigest()
                        if measured is not None and (measured.model_id!=request.model.model_id
                                or measured.payload_digest!=payload_digest):
                            raise RuntimeErrorCode("TOKEN_EVIDENCE_BINDING_MISMATCH")
                        evidence={
                            "status":"exact" if measured is not None else "unavailable",
                            "method":"models.countTokens.generateContentRequest",
                            "request_digest":payload_digest,
                            "response_digest":measured.response_digest if measured is not None else None,
                            "counted_tokens":measured.input_tokens if measured is not None else None,
                            "counted_at":datetime.now(UTC).isoformat(),
                            "modality":"text_only",
                            "coverage":list(measured.coverage) if measured is not None else [],
                            "model_revision":model_evidence.verified_at.isoformat(),
                            "credential_revision":account.credential_verified_at.isoformat(),
                            "route_revision":route_revision,
                            "unavailable_reason":None if measured is not None else "unsupported_or_unavailable",
                            "model_id":request.model.model_id,
                        }
                        if record_token_count is None:
                            raise RuntimeErrorCode("TOKEN_EVIDENCE_UNAVAILABLE")
                        await record_token_count(evidence)
                        if measured is not None and measured.input_tokens>bound:
                            raise RuntimeErrorCode("TOKEN_CEILING_EXCEEDED")
                        check_cancel()
                        # Counting and recording can outlive a short credential lease.
                        # Never mark the generation effect after that lease expires.
                        if (grant.claimed_until - clock()).total_seconds() <= 0.5:
                            raise RuntimeErrorCode("CREDENTIAL_LEASE_EXPIRED")
                        if live and before_dispatch is not None:
                            await before_dispatch()
                            check_cancel()
                            if not _live_scope(request,candidate) or (grant.claimed_until-clock()).total_seconds()<=0.5:
                                raise RuntimeErrorCode("CREDENTIAL_LEASE_EXPIRED")
                    phase="stream"
                    stream_start = elapsed()
                    dispatched = True
                    async with client.stream("POST", prepared.url, json=prepared.body, headers=prepared.headers) as response:
                        status = response.status_code
                        if status in (401, 403):
                            raise RuntimeErrorCode("PROVIDER_AUTH_FAILED")
                        if status == 402:
                            raise RuntimeErrorCode("PROVIDER_COST_UNSAFE")
                        if status == 429:
                            raise RuntimeErrorCode("PROVIDER_RATE_LIMITED")
                        if status != 200:
                            raise RuntimeErrorCode("PROVIDER_UNAVAILABLE")
                        if (response.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "text/event-stream"
                                or response.headers.get("content-encoding", "identity").lower() != "identity"):
                            raise RuntimeErrorCode("PROVIDER_STREAM_INVALID")
                        finish = None
                        async with aclosing(decode_text_stream(response.aiter_bytes(), "gemini",
                                limits=StreamLimits(timeout_seconds=request.timeout_seconds), cancel=cancel)) as events:
                            async for event in events:
                                if (grant.claimed_until - clock()).total_seconds() <= 0.5:
                                    raise RuntimeErrorCode("CREDENTIAL_LEASE_EXPIRED")
                                if isinstance(event, TextDelta) and finish is None:
                                    if event.text and first_text is None:
                                        first_text = elapsed()
                                    if live and hold_answer is not None:
                                        answer_bytes += len(event.text.encode("utf-8"))
                                        if answer_bytes > 12000:
                                            raise RuntimeErrorCode("PROVIDER_STREAM_LIMIT")
                                        pieces.append(event.text)
                                elif isinstance(event, Finish) and finish is None:
                                    finish = event
                                else:
                                    raise RuntimeErrorCode("PROVIDER_STREAM_INVALID")
                        if finish is None:
                            raise RuntimeErrorCode("PROVIDER_STREAM_TRUNCATED")
                        finish_reason = finish.reason
                        if finish.usage is not None:
                            usage = replace(finish.usage, cost_status="unknown")

            remaining = min(deadline - asyncio.get_running_loop().time(),
                            (grant.claimed_until - clock()).total_seconds() - 0.5)
            if remaining <= 0:
                raise RuntimeErrorCode("CREDENTIAL_LEASE_EXPIRED")
            await _cancellable(read_stream, cancel, remaining)
            stream_end = elapsed()
            check_cancel()
            phase = "settle"
            settling = True
            over_bound = usage is not None and any(value is not None and value > limit for value, limit in (
                (usage.input_tokens, bound), (usage.output_tokens, request.max_output_tokens), (usage.total_tokens, ceiling)))
            settlement = await quota.transition(request, "settle", usage=usage)
            acknowledgement_lost = settlement.code == "RESERVATION_OUTCOME_UNKNOWN"
            if live and acknowledgement_lost:
                reconcile = True
            if live and not acknowledgement_lost and settlement.code not in ("AMBIGUOUS", "SETTLED", "ALREADY_SETTLED"):
                return result("ACCOUNTING_PENDING")
            # The private durable callback stores only a held, unreleased answer.
            # It checks the exact committed quota row, including when the
            # settlement acknowledgement was lost. Verified billing evidence
            # is still required in a separate SQL reconciliation.
            if (live and hold_answer is not None and (acknowledgement_lost or settlement.code == "AMBIGUOUS")
                    and not over_bound and pieces and finish_reason in ("stop", "length")
                    and usage is not None and type(usage.input_tokens) is int
                    and type(usage.output_tokens) is int and type(usage.total_tokens) is int
                    and usage.input_tokens >= 0 and usage.output_tokens >= 1
                    and usage.total_tokens >= usage.input_tokens + usage.output_tokens
                    and "".join(pieces).strip()):
                check_cancel()
                if stream_start is None or first_text is None:
                    raise RuntimeErrorCode("ACCOUNTING_PENDING")
                await hold_answer("".join(pieces), finish_reason, usage,
                                  first_text - stream_start, stream_end - stream_start)
            # Gemini's token metadata does not prove a monetary zero charge.
            return result("TOKEN_CEILING_EXCEEDED" if over_bound else "ACCOUNTING_PENDING")
    except (RuntimeErrorCode, RuntimeVaultError, ProviderStreamError) as error:
        return result(error.code)
    except TimeoutError:
        reconcile = reconcile or phase in ("reserve", "claim", "settle")
        return result("PROVIDER_STREAM_TIMEOUT")
    except Exception:
        reconcile = reconcile or phase in ("reserve", "claim", "settle")
        return result("PROVIDER_UNAVAILABLE")
    finally:
        # A missing or malformed broker response may hide a successful claim
        # by another worker. Leave that row for the durable expiry operation.
        if reserved and not settling and (not claim_started or claimed):
            await quota.transition(request, "cancel")
