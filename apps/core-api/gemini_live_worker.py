"""Concrete, private quota RPC adapter for the Gemini dispatch worker."""
import base64
import json
import os
from worker_secret import worker_secret
import re
from dataclasses import replace
from datetime import UTC, datetime
from urllib.parse import urlsplit

import httpx
from gemini_runtime import _live_scope, execute_claimed_gemini
from provider_contracts import ExecutionRequest
from provider_health import HealthEvent, HealthScope, record_health_event
from provider_health_store import RPCHealthStore
from provider_routing import RouteCandidate
from provider_runtime import RuntimeErrorCode

_NAMES = frozenset({"reserve_ai_scoped_execution", "transition_ai_free_execution",
                    "record_gemini_token_count_evidence"})


def _configuration():
    origin = os.getenv("THINKFRAME_GEMINI_WORKER_SUPABASE_URL", "").rstrip("/")
    try:
        key = worker_secret("THINKFRAME_GEMINI_WORKER_SERVICE_ROLE_KEY")
        parsed = urlsplit(origin)
        _ = parsed.port
        if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
                or parsed.path or parsed.query or parsed.fragment
                or not re.fullmatch(r"[A-Za-z0-9_.-]{1,8192}", key)):
            raise ValueError
        _, payload, _ = key.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if not isinstance(claims, dict) or claims.get("role") != "service_role":
            raise ValueError
    except Exception:
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED") from None
    return origin, key


class GeminiQuotaRPC:
    def __init__(self, client: httpx.AsyncClient):
        self._client = client

    async def call(self, name: str, parameters: dict[str, object]) -> str:
        if name not in _NAMES:
            raise RuntimeErrorCode("INVALID_REQUEST")
        async with self._client.stream("POST", "/rest/v1/rpc/" + name, json=parameters) as response:
            if response.status_code != 200:
                raise RuntimeErrorCode("QUOTA_OUTCOME_UNKNOWN")
            raw = bytearray()
            async for chunk in response.aiter_bytes():
                if len(raw) + len(chunk) > 1024:
                    raise RuntimeErrorCode("QUOTA_OUTCOME_UNKNOWN")
                raw.extend(chunk)
        result = json.loads(raw)
        if type(result) is not str or not re.fullmatch(r"[A-Z_]{1,80}", result):
            raise RuntimeErrorCode("QUOTA_OUTCOME_UNKNOWN")
        return result


class GeminiHealthRPC:
    """The existing service-only health RPCs, with bounded responses."""
    _names = frozenset({"read_ai_account_health", "compare_and_swap_ai_account_health"})

    def __init__(self, client: httpx.AsyncClient):
        self._client = client

    async def call(self, name: str, parameters: dict[str, object]) -> object:
        if name not in self._names:
            raise RuntimeErrorCode("INVALID_REQUEST")
        async with self._client.stream("POST", "/rest/v1/rpc/" + name, json=parameters) as response:
            if response.status_code != 200:
                raise RuntimeErrorCode("HEALTH_UNAVAILABLE")
            raw = bytearray()
            async for chunk in response.aiter_bytes():
                if len(raw) + len(chunk) > 16 * 1024:
                    raise RuntimeErrorCode("HEALTH_UNAVAILABLE")
                raw.extend(chunk)
        try:
            return json.loads(raw)
        except (ValueError, UnicodeError, RecursionError):
            raise RuntimeErrorCode("HEALTH_UNAVAILABLE") from None


def _health_event(result):
    if result.metrics is None or not result.metrics.dispatch_attempted:
        return None
    code = result.code
    if code == "PROVIDER_AUTH_FAILED":
        return "credential_failure"
    if code == "PROVIDER_RATE_LIMITED":
        # No reset time is inferred from an absent/invalid provider header.
        return "rate_limited"
    if code in ("PROVIDER_COST_UNSAFE", "TOKEN_CEILING_EXCEEDED", "ACCOUNTING_PENDING"):
        return "cost_unsafe"
    if code in ("PROVIDER_UNAVAILABLE", "PROVIDER_STREAM_FAILED",
                "PROVIDER_STREAM_TIMEOUT", "PROVIDER_STREAM_INVALID",
                "PROVIDER_STREAM_TRUNCATED", "PROVIDER_STREAM_LIMIT",
                "PROVIDER_STREAM_UNSUPPORTED"):
        return "transient_failure"
    # Cancellation/lease loss is not proof of a provider fault or success.
    return None


async def dispatch(request, candidate, health=None, *, cancel=None, before_dispatch=None,
                  before_token_count=None, adopt_reservation=None, record_token_count=None, hold_answer=None):
    """Private operator-bound dispatch with database-authoritative health.

    Candidate/evidence remain trusted server-side inputs. A caller-provided
    health snapshot cannot authorize a request or replace the durable store.
    The original optional snapshot argument is retained for trusted callers.
    """
    request = ExecutionRequest.model_validate(request.model_dump())
    candidate = RouteCandidate.model_validate(candidate.model_dump())
    if not _live_scope(request, candidate):
        raise RuntimeErrorCode("LIVE_EXECUTION_DISABLED")
    credential = candidate.target.credential
    scope = HealthScope(provider_id="gemini", account_id=credential.account_id)
    origin, key = _configuration()
    async with httpx.AsyncClient(base_url=origin,
        headers={"apikey": key, "Authorization": "Bearer " + key},
        trust_env=False, follow_redirects=False, timeout=5, verify=True) as client:
        store = RPCHealthStore(GeminiHealthRPC(client))
        try:
            current = await store.read(scope)
        except Exception:
            raise RuntimeErrorCode("HEALTH_UNAVAILABLE") from None
        if health is not None and health.get(scope) != current:
            raise RuntimeErrorCode("HEALTH_SNAPSHOT_CHANGED")
        observations = {scope: current} if current is not None else {}
        result = await execute_claimed_gemini(request, candidate, observations,
            rpc=GeminiQuotaRPC(client), cancel=cancel,
            before_dispatch=before_dispatch, before_token_count=before_token_count,
            adopt_reservation=adopt_reservation,
            record_token_count=record_token_count,
            hold_answer=hold_answer)
        kind = _health_event(result)
        if kind is not None:
            observed = datetime.now(UTC)
            try:
                await record_health_event(store, HealthEvent(
                    scope=scope, credential_id=credential.credential_id,
                    observed_at=observed, kind=kind), now=observed)
            except Exception:
                # Never repeat provider execution to repair health metadata.
                # Preserve the quota outcome and redacted metrics.
                return replace(result, code="HEALTH_WRITE_OUTCOME_UNKNOWN", text=None)
        return result
