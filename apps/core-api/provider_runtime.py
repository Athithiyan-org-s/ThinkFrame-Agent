"""Private text transport and execution rehearsal. Live inference stays disabled."""

import asyncio
from hashlib import sha256
import json
import re
from collections.abc import AsyncIterator, Callable, Mapping
from contextlib import aclosing
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from time import monotonic_ns
from typing import Protocol
from uuid import UUID

import httpx
from pydantic import SecretStr

from execution_policy import QuotaCoordinator, ScopedQuotaCoordinator, TrustedQuotaRPC, evaluate_eligibility
from provider_contracts import CredentialReference, ExecutionRequest, Finish, Message, ProviderStreamError, StreamEvent, TextDelta, TokenUsage
from provider_health import AccountHealth, HealthScope, plan_with_account_health
from provider_routing import RouteCandidate
from provider_stream import StreamLimits, decode_text_stream


class RuntimeErrorCode(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


class PrivateVaultSQL(Protocol):
    """Trusted private SQL broker, NOT PostgREST or a client-supplied connection."""

    async def read_bound_secret(self, account_id: UUID, credential_id: UUID, provider_id: str) -> str | None: ...


class VaultCredentials:
    def __init__(self, broker: PrivateVaultSQL):
        self._broker = broker

    async def resolve(self, reference: CredentialReference) -> SecretStr:
        reference = CredentialReference.model_validate(reference.model_dump())
        try:
            async with asyncio.timeout(3):
                key = await self._broker.read_bound_secret(reference.account_id, reference.credential_id, reference.provider_id)
        except Exception:
            raise RuntimeErrorCode("CREDENTIAL_UNAVAILABLE") from None
        if type(key) is not str or not 1 <= len(key) <= 4096 or re.fullmatch(r"[!-~]+", key) is None:
            raise RuntimeErrorCode("CREDENTIAL_UNAVAILABLE")
        return SecretStr(key)


@dataclass(frozen=True, slots=True)
class PreparedText:
    url: str
    headers: dict[str, str] = field(repr=False)
    body: dict = field(repr=False)


@dataclass(frozen=True, slots=True)
class GeminiTextPayload:
    """The complete nonsecret wire request shared by review and dispatch."""
    url: str
    body: dict = field(repr=False)
    payload_digest: str


def prepare_gemini_payload(model: str, messages: tuple[Message, ...] | list[Message],
                          maximum: int) -> GeminiTextPayload:
    """Serialize supported text content without reading credentials or sending it."""
    if (not isinstance(model, str) or len(model) > 200 or re.fullmatch(r"models/[a-zA-Z0-9._-]+", model) is None
            or type(maximum) is not int or not 1 <= maximum <= 8192
            or not isinstance(messages, (list, tuple)) or not 1 <= len(messages) <= 32
            or any(not isinstance(item, Message) for item in messages)
            or sum(len(item.content.encode("utf-8")) for item in messages) > 64 * 1024):
        raise RuntimeErrorCode("INVALID_REQUEST")
    contents = []
    system = []
    for item in messages:
        if item.role == "system":
            if contents:
                raise RuntimeErrorCode("INVALID_REQUEST")
            system.append({"text": item.content})
        else:
            contents.append({"role": "model" if item.role == "assistant" else "user",
                             "parts": [{"text": item.content}]})
    if not contents or contents[0]["role"] != "user":
        raise RuntimeErrorCode("INVALID_REQUEST")
    body = {"contents": contents,
            "generationConfig": {"maxOutputTokens": maximum, "candidateCount": 1}}
    if system:
        body["systemInstruction"] = {"parts": system}
    digest = sha256(json.dumps(body, sort_keys=True, separators=(",", ":"),
                              ensure_ascii=False, allow_nan=False).encode("utf-8")).hexdigest()
    return GeminiTextPayload(
        "https://generativelanguage.googleapis.com/v1beta/" + model + ":streamGenerateContent?alt=sse",
        body, digest)


def prepare_text(request: ExecutionRequest, key: SecretStr) -> PreparedText:
    """Fixed provider destinations and text-only payloads; not execution authority."""
    request = ExecutionRequest.model_validate(request.model_dump())
    provider, model = request.model.provider_id, request.model.model_id
    if request.credential is None or request.credential.provider_id != provider:
        raise RuntimeErrorCode("CREDENTIAL_UNAVAILABLE")
    value = key.get_secret_value()
    if not 1 <= len(value) <= 4096 or re.fullmatch(r"[!-~]+", value) is None:
        raise RuntimeErrorCode("CREDENTIAL_UNAVAILABLE")
    if sum(len(item.content.encode("utf-8")) for item in request.messages) > 64 * 1024:
        raise RuntimeErrorCode("INVALID_REQUEST")
    headers = {"Accept": "text/event-stream", "Accept-Encoding": "identity", "Content-Type": "application/json"}
    messages = [item.model_dump() for item in request.messages]
    if provider == "openrouter":
        if re.fullmatch(r"[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+:free", model) is None:
            raise RuntimeErrorCode("FREE_PROVIDER_NOT_VERIFIED")
        headers["Authorization"] = "Bearer " + value
        return PreparedText("https://openrouter.ai/api/v1/chat/completions", headers, {
            "model": model, "messages": messages, "stream": True,
            "max_tokens": request.max_output_tokens,
            "provider": {"allow_fallbacks": False, "data_collection": "deny"},
        })
    if provider == "deepseek":
        if re.fullmatch(r"[a-zA-Z0-9._-]+", model) is None:
            raise RuntimeErrorCode("INVALID_REQUEST")
        headers["Authorization"] = "Bearer " + value
        return PreparedText("https://api.deepseek.com/chat/completions", headers, {
            "model": model, "messages": messages, "stream": True,
            "max_tokens": request.max_output_tokens, "reasoning_effort": "none",
            "stream_options": {"include_usage": True},
        })
    if provider == "groq":
        if re.fullmatch(r"[a-zA-Z0-9._-]+(?:/[a-zA-Z0-9._-]+)?", model) is None:
            raise RuntimeErrorCode("INVALID_REQUEST")
        headers["Authorization"] = "Bearer " + value
        return PreparedText("https://api.groq.com/openai/v1/chat/completions", headers, {
            "model": model, "messages": messages, "stream": True,
            "max_completion_tokens": request.max_output_tokens, "n": 1,
            "store": False,
        })
    if provider == "gemini":
        payload = prepare_gemini_payload(model, request.messages, request.max_output_tokens)
        headers["x-goog-api-key"] = value
        return PreparedText(payload.url, headers, payload.body)
    raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")


class SyntheticTextTransport:
    """Only an actual HTTPX mock transport is accepted. No real socket path."""

    def __init__(self, transport: httpx.MockTransport):
        if type(transport) is not httpx.MockTransport:
            raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
        self._transport = transport

    async def stream(self, request: ExecutionRequest, key: SecretStr, cancel: asyncio.Event | None = None,
                     *, prepared: PreparedText | None = None) -> AsyncIterator[StreamEvent]:
        prepared = prepared or prepare_text(request, key)
        if cancel is not None and cancel.is_set():
            raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
        try:
            async with asyncio.timeout(request.timeout_seconds), httpx.AsyncClient(
                transport=self._transport, trust_env=False, follow_redirects=False,
            ) as client:
                async with client.stream("POST", prepared.url, json=prepared.body, headers=prepared.headers) as response:
                    if response.status_code in (401, 403):
                        raise RuntimeErrorCode("PROVIDER_AUTH_FAILED")
                    if response.status_code == 402:
                        raise RuntimeErrorCode("PROVIDER_COST_UNSAFE")
                    if response.status_code == 429:
                        raise RuntimeErrorCode("PROVIDER_RATE_LIMITED")
                    if response.status_code != 200:
                        raise RuntimeErrorCode("PROVIDER_UNAVAILABLE")
                    if response.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "text/event-stream" or response.headers.get("content-encoding", "identity").lower() != "identity":
                        raise RuntimeErrorCode("PROVIDER_STREAM_INVALID")
                    async with aclosing(decode_text_stream(response.aiter_bytes(), request.model.provider_id,
                        limits=StreamLimits(timeout_seconds=request.timeout_seconds), cancel=cancel)) as events:
                        async for event in events:
                            yield event
        except TimeoutError:
            raise RuntimeErrorCode("PROVIDER_STREAM_TIMEOUT") from None
        except ProviderStreamError as error:
            raise RuntimeErrorCode(error.code) from None
        except RuntimeErrorCode:
            raise
        except Exception:
            raise RuntimeErrorCode("PROVIDER_UNAVAILABLE") from None


@dataclass(frozen=True, slots=True)
class ProviderTokenMeasurement:
    """Provider countTokens result bound to the exact final GenerateContent payload."""
    model_id: str
    payload_digest: str
    response_digest: str
    input_tokens: int
    method: str = "models.countTokens.generateContentRequest"
    modality: str = "text_only"
    coverage: tuple[str, ...] = ("contents", "systemInstruction")
    exact: bool = True


async def count_gemini_payload(
    client: httpx.AsyncClient, prepared: PreparedText, model_id: str,
    *, timeout_seconds: float,
) -> ProviderTokenMeasurement | None:
    """Count the exact text GenerateContent body; None means unsupported, not zero."""
    if (not isinstance(model_id,str) or not re.fullmatch(r"models/[a-zA-Z0-9._-]+",model_id)
            or not prepared.url.startswith("https://generativelanguage.googleapis.com/v1beta/")
            or not prepared.url.endswith(":streamGenerateContent?alt=sse")
            or not isinstance(prepared.body,dict)):
        raise RuntimeErrorCode("INVALID_REQUEST")
    canonical=json.dumps(prepared.body,ensure_ascii=False,separators=(",",":"),sort_keys=True)
    digest=sha256(canonical.encode("utf-8")).hexdigest()
    headers={**prepared.headers,"Accept":"application/json"}
    headers.pop("Accept-Encoding",None)
    url=f"https://generativelanguage.googleapis.com/v1beta/{model_id}:countTokens"
    try:
        response=await client.post(url,json={"generateContentRequest":{**prepared.body,"model":model_id}},
                                   headers=headers,timeout=timeout_seconds)
    except (httpx.TimeoutException,httpx.NetworkError):
        return None
    if response.status_code in (400,404,405,415,501):
        return None
    if response.status_code in (401,403):
        raise RuntimeErrorCode("PROVIDER_AUTH_FAILED")
    if response.status_code==429:
        raise RuntimeErrorCode("PROVIDER_RATE_LIMITED")
    if response.status_code!=200:
        return None
    try:
        value=response.json()
        count=value.get("totalTokens") if type(value) is dict else None
        if type(count) is not int or not 0<=count<=2**53-1:
            return None
        response_digest=sha256(json.dumps(value,ensure_ascii=False,separators=(",",":"),
            sort_keys=True).encode("utf-8")).hexdigest()
        return ProviderTokenMeasurement(model_id=model_id,payload_digest=digest,
            response_digest=response_digest,input_tokens=count)
    except (ValueError,TypeError,AttributeError):
        return None


@dataclass(frozen=True, slots=True)
class RehearsalMetrics:
    """Redacted synthetic measurements, never actual billed usage or health."""
    elapsed_ms: int
    first_text_ms: int | None
    phase: str
    token_ceiling: int | None
    observed_usage: TokenUsage | None
    dispatch_attempted: bool
    reconciliation_required: bool
    provider_input_tokens: int | None = None
    provider_input_digest: str | None = None
    provider_input_exact: bool = False


@dataclass(frozen=True, slots=True)
class RehearsalResult:
    request_id: UUID
    provider: str
    code: str
    usage: TokenUsage | None = None
    text: str | None = field(default=None, repr=False)
    simulated: bool = True
    metrics: RehearsalMetrics | None = None


def _complete_usage(usage: TokenUsage | None) -> bool:
    return (usage is not None and usage.cost_status == "zero_reported"
        and all(type(value) is int and 0 <= value <= 2**53 - 1 for value in (usage.input_tokens, usage.output_tokens, usage.total_tokens))
        and usage.total_tokens >= max(usage.input_tokens, usage.output_tokens))


async def rehearse_text_completion(
    request: ExecutionRequest, candidates: tuple[RouteCandidate, ...], health: Mapping[HealthScope, AccountHealth],
    *, quota: QuotaCoordinator | None = None, scoped_rpc: TrustedQuotaRPC | None = None,
    credentials: VaultCredentials, transport: SyntheticTextTransport,
    automatic: bool = False, cancel: asyncio.Event | None = None,
    clock: Callable[[], datetime] = lambda: datetime.now(UTC),
) -> RehearsalResult:
    """Exercise reserve/claim/stream/settle using synthetic fixtures only.

    Provide exactly one quota path. The scoped path creates a new coordinator
    from the selected candidate's trusted input bound plus the output cap.
    Never registered as a public route. No automatic retry after dispatch.
    Measurements describe the simulated attempt up to its decision, excluding
    best-effort cleanup; they must not populate real provider health or billing.
    """
    if type(transport) is not SyntheticTextTransport:
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    if (quota is None) == (scoped_rpc is None):
        raise ValueError("Exactly one rehearsal quota path is required")
    started = monotonic_ns()
    first_text = None
    observed_usage = None
    token_ceiling = None
    provider_input_tokens = None
    provider_input_digest = None
    provider_input_exact = False
    phase = "plan"
    dispatch_attempted = False
    reconciliation_required = False

    def elapsed():
        return max(0, (monotonic_ns() - started) // 1_000_000)

    def result(code, usage=None, text=None):
        metrics = RehearsalMetrics(elapsed(), first_text, phase, token_ceiling,
                                   observed_usage, dispatch_attempted, reconciliation_required,
                                   provider_input_tokens,provider_input_digest,provider_input_exact)
        return RehearsalResult(request.request_id, request.model.provider_id, code, usage, text, metrics=metrics)

    if cancel is not None and cancel.is_set():
        return result("PROVIDER_STREAM_CANCELLED")
    plan = plan_with_account_health(request, candidates, health, now=clock(), automatic=automatic)
    if plan.target is None:
        return result(plan.code)
    selected = next(item for item in candidates if item.target == plan.target)
    request = ExecutionRequest.model_validate({**request.model_dump(), "model": plan.target.model, "credential": plan.target.credential})
    if scoped_rpc is not None:
        bound = selected.input_tokens_upper_bound
        if type(bound) is not int or not 1 <= bound <= 1_000_000 - request.max_output_tokens:
            return result("INVALID_TOKEN_BOUND")
        token_ceiling = bound + request.max_output_tokens
        quota = ScopedQuotaCoordinator(scoped_rpc, token_ceiling=token_ceiling)
    elif request.model.provider_id != "openrouter":
        # The legacy rehearsal coordinator cannot reserve direct providers.
        return result("FREE_PROVIDER_NOT_VERIFIED")
    reserved = False
    settlement_attempted = False
    try:
        async with asyncio.timeout(request.timeout_seconds):
            if cancel is not None and cancel.is_set():
                return result("PROVIDER_STREAM_CANCELLED")
            phase = "reserve"
            reservation = await quota.reserve(request, selected.account, selected.evidence)
            if reservation.code != "RESERVED":
                reconciliation_required = reservation.code == "RESERVATION_OUTCOME_UNKNOWN"
                return result(reservation.code)
            reserved = True
            phase = "credential"
            if cancel is not None and cancel.is_set():
                raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
            secret = await credentials.resolve(request.credential)
            if cancel is not None and cancel.is_set():
                raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
            phase = "revalidate"
            now = clock()
            if evaluate_eligibility(request, selected.account, selected.evidence, now=now).state != "verified_free_eligible" or plan_with_account_health(request, (selected,), health, now=now).target != plan.target:
                raise RuntimeErrorCode("FREE_PROVIDER_NOT_VERIFIED")
            phase = "claim"
            claim = await quota.transition(request, "claim")
            if claim.code != "CLAIMED":
                # Another worker may own the claim; never cancel or replay it.
                if claim.code in ("ALREADY_CLAIMED", "RESERVATION_OUTCOME_UNKNOWN"):
                    settlement_attempted = True
                    reconciliation_required = True
                raise RuntimeErrorCode(claim.code)
            reconciliation_required = True
            if cancel is not None and cancel.is_set():
                raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
            prepared = prepare_text(request,secret)
            if request.model.provider_id=="gemini":
                phase="count_tokens"
                async with httpx.AsyncClient(trust_env=False,follow_redirects=False,verify=True,
                        timeout=httpx.Timeout(min(8,request.timeout_seconds))) as count_client:
                    measured=await count_gemini_payload(count_client,prepared,request.model.model_id,
                        timeout_seconds=min(8,request.timeout_seconds))
                if measured is not None:
                    provider_input_tokens=measured.input_tokens
                    provider_input_digest=measured.payload_digest
                    provider_input_exact=True
                    if measured.input_tokens>selected.input_tokens_upper_bound:
                        return result("TOKEN_CEILING_EXCEEDED")
                # Unsupported model/request shapes retain the conservative bound.
            phase = "stream"
            pieces = []
            finish = None
            dispatch_attempted = True
            async with aclosing(transport.stream(request, secret, cancel,prepared=prepared)) as events:
                async for event in events:
                    if isinstance(event, TextDelta) and finish is None:
                        if first_text is None and event.text:
                            first_text = elapsed()
                        pieces.append(event.text)
                    elif isinstance(event, Finish) and finish is None:
                        finish = event
                    else:
                        raise RuntimeErrorCode("PROVIDER_STREAM_INVALID")
            if finish is None:
                raise RuntimeErrorCode("PROVIDER_STREAM_TRUNCATED")
            observed_usage = finish.usage
            if cancel is not None and cancel.is_set():
                raise RuntimeErrorCode("PROVIDER_STREAM_CANCELLED")
            phase = "settle"
            settlement_attempted = True
            over_bound = (token_ceiling is not None and observed_usage is not None and (
                (observed_usage.total_tokens is not None and observed_usage.total_tokens > token_ceiling)
                or (observed_usage.input_tokens is not None and observed_usage.input_tokens > selected.input_tokens_upper_bound)
                or (observed_usage.output_tokens is not None and observed_usage.output_tokens > request.max_output_tokens)
            ))
            # Retain observed counts but never turn an unsafe or absent cost
            # report into a completed zero-cost reservation.
            accounting = observed_usage
            if accounting is not None and (over_bound or request.model.provider_id == "gemini"):
                accounting = replace(accounting, cost_status="unknown")
            settled = await quota.transition(request, "settle", usage=accounting)
            if over_bound:
                return result("TOKEN_CEILING_EXCEEDED")
            if settled.code != "SETTLED" or not _complete_usage(accounting):
                return result("ACCOUNTING_PENDING")
            reconciliation_required = False
            return result("SIMULATED_SETTLED", accounting, "".join(pieces))
    except TimeoutError:
        reconciliation_required = reconciliation_required or phase in ("reserve", "claim", "settle")
        return result("PROVIDER_STREAM_TIMEOUT")
    except RuntimeErrorCode as error:
        return result(error.code)
    except Exception:
        reconciliation_required = reconciliation_required or phase in ("reserve", "claim", "settle")
        return result("PROVIDER_UNAVAILABLE")
    finally:
        if reserved and not settlement_attempted:
            # Cleanup may itself be uncertain; expiry remains authoritative.
            # Never release output or retry a provider on a cleanup failure.
            await quota.transition(request, "cancel")
