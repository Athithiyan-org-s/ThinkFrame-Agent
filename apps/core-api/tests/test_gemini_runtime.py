import asyncio
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import httpx
import pytest

from gemini_runtime import _cancellable, rehearse_claimed_gemini
from provider_contracts import ExecutionRequest, Message, ModelReference
from provider_runtime import RuntimeErrorCode
from test_provider_runtime import GEMINI, fresh_fixture


@pytest.fixture
def fixture():
    request = ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(),
        model=ModelReference(provider_id="gemini", model_id="models/fixture"),
        messages=(Message(role="user", content="synthetic private prompt"),), max_output_tokens=100)
    candidate, health = fresh_fixture(request, "gemini", "models/fixture")
    return request.model_copy(update={"credential": candidate.target.credential}), candidate, health


class Backend:
    def __init__(self, reserve="RESERVED", claim="valid", settle="AMBIGUOUS"):
        self.reserve, self.claim, self.settle = reserve, claim, settle
        self.calls = []
        self.evidence = []

    async def record_count(self, evidence):
        self.evidence.append(evidence)

    async def call(self, name, params):
        self.calls.append((name, params))
        if name == "reserve_ai_scoped_execution":
            return self.reserve
        assert name == "transition_ai_free_execution"
        return self.settle if params["p_action"] == "settle" else "AMBIGUOUS"

    async def query(self, request, account, credential, model, workspace, user, ceiling):
        self.calls.append(("broker_claim", (request, account, credential, model, workspace, user, ceiling)))
        if self.claim == "denied":
            return None
        if self.claim == "unknown":
            raise TimeoutError("synthetic secret")
        return {"request_id": str(request), "account_id": str(account), "credential_id": str(credential),
            "provider_id": "gemini", "model_id": model, "workspace_id": str(workspace), "user_id": str(user),
            "token_ceiling": ceiling, "claimed_until": (datetime.now(UTC) + timedelta(seconds=20)).isoformat(),
            "secret": "synthetic-key"}


def transport_fixture(body=GEMINI, status=200, headers=None):
    calls = []

    def handler(request):
        calls.append(request)
        if request.url.path.endswith(":countTokens"):
            return httpx.Response(200, json={"totalTokens": 2})
        return httpx.Response(status, content=body, headers=headers or {"Content-Type": "text/event-stream"})

    return httpx.MockTransport(handler), calls


def run(fixture, backend, transport, **kwargs):
    return asyncio.run(rehearse_claimed_gemini(*fixture, rpc=backend, claim_query=backend.query,
        transport=transport, record_token_count=backend.record_count, **kwargs))


def test_claim_stream_and_settle_once(fixture):
    backend = Backend()
    transport, calls = transport_fixture()
    result = run(fixture, backend, transport)
    assert result.code == "ACCOUNTING_PENDING" and result.simulated
    assert result.text is None and result.usage is None
    assert result.metrics.observed_usage.total_tokens == 3
    assert result.metrics.observed_usage.cost_status == "unknown"
    assert result.metrics.reconciliation_required and result.metrics.dispatch_attempted
    assert 0 <= result.metrics.first_text_ms <= result.metrics.elapsed_ms
    assert [name for name, _ in backend.calls] == ["reserve_ai_scoped_execution", "broker_claim", "transition_ai_free_execution"]
    assert backend.calls[0][1]["p_token_ceiling"] == backend.calls[1][1][-1] == 150
    assert backend.calls[-1][1]["p_action"] == "settle" and backend.calls[-1][1]["p_cost_status"] == "unknown"
    assert len(calls) == 2 and calls[0].method == "POST"
    assert calls[0].url.path.endswith(":countTokens")
    assert len(backend.evidence) == 1 and backend.evidence[0]["status"] == "exact"
    assert backend.evidence[0]["counted_tokens"] == 2
    assert backend.evidence[0]["request_digest"] == result.metrics.provider_input_digest
    assert str(calls[1].url) == "https://generativelanguage.googleapis.com/v1beta/models/fixture:streamGenerateContent?alt=sse"
    assert calls[1].headers["x-goog-api-key"] == "synthetic-key"
    assert "synthetic-key" not in repr(result) and "synthetic private prompt" not in repr(backend.calls)


@pytest.mark.parametrize("reserve", ["FREE_CAPACITY_EXHAUSTED", "SCOPED_QUOTA_NOT_CONFIGURED", "ALREADY_RESERVED", "unexpected"])
def test_no_claim_or_http_on_reservation_denial(fixture, reserve):
    backend = Backend(reserve=reserve)
    transport, calls = transport_fixture()
    result = run(fixture, backend, transport)
    assert result.code == (reserve if reserve != "unexpected" else "RESERVATION_OUTCOME_UNKNOWN")
    assert len(backend.calls) == 1 and not calls and not result.metrics.dispatch_attempted


@pytest.mark.parametrize("claim,code", [("denied", "CREDENTIAL_CLAIM_DENIED"), ("unknown", "CREDENTIAL_CLAIM_OUTCOME_UNKNOWN")])
def test_uncertain_claim_never_replayed_or_cancelled(fixture, claim, code):
    backend = Backend(claim=claim)
    transport, calls = transport_fixture()
    result = run(fixture, backend, transport)
    assert result.code == code and result.metrics.reconciliation_required
    assert not calls and len(backend.calls) == 2 and not result.metrics.dispatch_attempted


@pytest.mark.parametrize("status,code", [(301, "PROVIDER_UNAVAILABLE"), (401, "PROVIDER_AUTH_FAILED"),
    (402, "PROVIDER_COST_UNSAFE"), (403, "PROVIDER_AUTH_FAILED"), (429, "PROVIDER_RATE_LIMITED"), (503, "PROVIDER_UNAVAILABLE")])
def test_rejected_stream_never_redirects_or_replays(fixture, status, code):
    backend = Backend()
    transport, calls = transport_fixture(b"synthetic private response", status, {"Location": "https://elsewhere.test/"})
    result = run(fixture, backend, transport)
    assert result.code == code and result.metrics.reconciliation_required
    assert len(calls) == 2 and backend.calls[-1][1]["p_action"] == "cancel"
    assert result.text is None and "synthetic private response" not in repr(result)


def test_total_tokens_above_ceiling_withholds_text_and_keeps_usage_unknown(fixture):
    backend = Backend()
    transport, calls = transport_fixture(GEMINI.replace(b'"totalTokenCount":3', b'"totalTokenCount":151'))
    result = run(fixture, backend, transport)
    assert result.code == "TOKEN_CEILING_EXCEEDED" and result.text is None
    assert result.metrics.observed_usage.total_tokens == 151 and result.metrics.reconciliation_required
    assert backend.calls[-1][1]["p_cost_status"] == "unknown" and len(calls) == 2


def test_missing_health_denies_before_reservation(fixture):
    request, candidate, _ = fixture
    backend = Backend()
    transport, calls = transport_fixture()
    result = run((request, candidate, {}), backend, transport)
    assert result.code != "ACCOUNTING_PENDING" and not backend.calls and not calls


def test_pre_cancel_denies_before_reservation(fixture):
    cancel = asyncio.Event()
    cancel.set()
    backend = Backend()
    transport, calls = transport_fixture()
    result = run(fixture, backend, transport, cancel=cancel)
    assert result.code == "PROVIDER_STREAM_CANCELLED" and not backend.calls and not calls


def test_cancellation_while_awaiting_response_headers(fixture):
    async def verify():
        cancel = asyncio.Event()
        closed = asyncio.Event()
        backend = Backend()

        async def handler(request):
            if request.url.path.endswith(":countTokens"):
                return httpx.Response(200, json={"totalTokens": 2})
            try:
                cancel.set()
                await asyncio.sleep(60)
            finally:
                closed.set()

        result = await rehearse_claimed_gemini(*fixture, rpc=backend, claim_query=backend.query,
            transport=httpx.MockTransport(handler), cancel=cancel, record_token_count=backend.record_count)
        assert result.code == "PROVIDER_STREAM_CANCELLED" and result.metrics.dispatch_attempted
        assert closed.is_set() and result.metrics.reconciliation_required
        assert backend.calls[-1][1]["p_action"] == "cancel"

    asyncio.run(verify())


def test_real_network_disabled_before_reservation(fixture):
    async def verify():
        backend = Backend()
        async with httpx.AsyncHTTPTransport() as transport:
            with pytest.raises(RuntimeErrorCode, match="LIVE_EXECUTION_DISABLED"):
                await rehearse_claimed_gemini(*fixture, rpc=backend, claim_query=backend.query, transport=transport)
        assert not backend.calls

    asyncio.run(verify())


def test_even_incorrect_settlement_cannot_release_gemini_text(fixture):
    backend = Backend(settle="SETTLED")
    transport, _ = transport_fixture()
    result = run(fixture, backend, transport)
    assert result.code == "ACCOUNTING_PENDING" and result.text is None and result.metrics.reconciliation_required


def test_cancellable_timeout_closes_operation():
    async def verify():
        closed = asyncio.Event()

        async def operation():
            try:
                await asyncio.sleep(60)
            finally:
                closed.set()

        with pytest.raises(RuntimeErrorCode, match="PROVIDER_STREAM_TIMEOUT"):
            await _cancellable(operation, None, 0.01)
        assert closed.is_set()

    asyncio.run(verify())


def test_cancellable_returns_normal_result():
    async def operation():
        return "fixture"

    assert asyncio.run(_cancellable(operation, None, 1)) == "fixture"


def test_expired_lease_during_stream_does_not_return_text(fixture):
    backend = Backend()
    offset = timedelta(0)

    def clock():
        return datetime.now(UTC) + offset

    def handler(request):
        nonlocal offset
        if request.url.path.endswith(":countTokens"):
            return httpx.Response(200, json={"totalTokens": 2})
        offset = timedelta(seconds=25)
        return httpx.Response(200, content=GEMINI, headers={"Content-Type": "text/event-stream"})

    result = run(fixture, backend, httpx.MockTransport(handler), clock=clock)
    assert result.code == "CREDENTIAL_LEASE_EXPIRED" and result.metrics.reconciliation_required
    assert result.text is None and backend.calls[-1][1]["p_action"] == "cancel"

def test_count_without_evidence_recorder_cannot_dispatch(fixture):
    backend = Backend()
    transport, calls = transport_fixture()
    result = asyncio.run(rehearse_claimed_gemini(*fixture, rpc=backend, claim_query=backend.query,
                                                 transport=transport))
    assert result.code == "TOKEN_EVIDENCE_UNAVAILABLE"
    assert not result.metrics.dispatch_attempted and result.text is None
    assert len(calls) == 1 and calls[0].url.path.endswith(":countTokens")


def test_expired_lease_after_count_prevents_generation(fixture):
    backend = Backend()
    transport, calls = transport_fixture()
    def clock():
        return datetime.now(UTC) + timedelta(seconds=25 if backend.evidence else 0)
    result = run(fixture, backend, transport, clock=clock)
    assert result.code == "CREDENTIAL_LEASE_EXPIRED" and not result.metrics.dispatch_attempted
    assert len(calls) == 1 and calls[0].url.path.endswith(":countTokens")
