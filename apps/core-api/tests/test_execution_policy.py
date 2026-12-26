import asyncio
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from execution_policy import AccountEvidence, FreeExecutionPolicy, GeminiProjectEvidence, ModelEvidence, QuotaCoordinator, ScopedQuotaCoordinator, evaluate_eligibility
from provider_contracts import CredentialReference, ExecutionRequest, Message, ModelReference, TokenUsage


@pytest.fixture
def evidence():
    now = datetime.now(UTC)
    account_id, credential_id = uuid4(), uuid4()
    request = ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(), model=ModelReference(provider_id="openrouter", model_id="fixture/model:free"), messages=(Message(role="user", content="synthetic fixture"),), max_output_tokens=32, credential=CredentialReference(account_id=account_id, credential_id=credential_id, provider_id="openrouter"))
    account = AccountEvidence(account_id=account_id, provider_id="openrouter", enabled=True, free_only_confirmed=True, no_payment_required=True, paid_overage_disabled=True, auto_topup_disabled=True, verified_at=now, expires_at=now + timedelta(hours=1), credential_id=credential_id, credential_verified_at=now, credential_expires_at=now + timedelta(hours=1))
    model = ModelEvidence(account_id=account_id, provider_id="openrouter", model_id=request.model.model_id, catalog_discovered_at=now, zero_price_candidate=True, access_class="limited_free", enabled=True, callable_verified=True, pricing_zero=True, terms_approved=True, data_policy_approved=True, verified_at=now, expires_at=now + timedelta(hours=1))
    return request, account, model, now


def test_eligibility_does_not_authorize_execution(evidence):
    request, account, model, now = evidence
    result = evaluate_eligibility(request, account, model, now=now)
    assert result.state == "verified_free_eligible" and not result.executable
    assert not asyncio.run(FreeExecutionPolicy().authorize(request)).allowed


@pytest.mark.parametrize("field", ["enabled", "free_only_confirmed", "no_payment_required", "paid_overage_disabled", "auto_topup_disabled"])
def test_account_evidence_denies_unknown_or_false(evidence, field):
    request, account, model, now = evidence
    assert evaluate_eligibility(request, account.model_copy(update={field: False}), model, now=now).state == "zero_price_candidate"


@pytest.mark.parametrize("field", ["enabled", "callable_verified", "pricing_zero", "terms_approved", "data_policy_approved"])
def test_model_evidence_is_required(evidence, field):
    request, account, model, now = evidence
    assert not evaluate_eligibility(request, account, model.model_copy(update={field: False}), now=now).executable
    assert evaluate_eligibility(request, account, model.model_copy(update={field: False}), now=now).state == "zero_price_candidate"


@pytest.mark.parametrize("kind", ["trial", "local", "paid", "unknown"])
def test_excluded_access_classes(evidence, kind):
    request, account, model, now = evidence
    assert evaluate_eligibility(request, account, model.model_copy(update={"access_class": kind}), now=now).state == "zero_price_candidate"


def test_stale_future_and_mismatched_evidence(evidence):
    request, account, model, now = evidence
    for changes in ({"credential_id": uuid4()}, {"account_id": uuid4()}, {"expires_at": now}, {"verified_at": now - timedelta(days=2)}, {"credential_verified_at": now + timedelta(seconds=1)}, {"credential_expires_at": now}):
        assert evaluate_eligibility(request, account.model_copy(update=changes), model, now=now).state == "zero_price_candidate"
    for timestamp in (now - timedelta(minutes=16), now + timedelta(seconds=1)):
        assert evaluate_eligibility(request, account, model.model_copy(update={"catalog_discovered_at": timestamp}), now=now).state == "discovered"
    assert evaluate_eligibility(request, None, model, now=now).state == "zero_price_candidate"
    assert evaluate_eligibility(request, account, None, now=now).state == "discovered"


class FakeRPC:
    def __init__(self, result):
        self.result = result
        self.calls = []

    async def call(self, name, parameters):
        self.calls.append((name, parameters))
        if isinstance(self.result, Exception):
            raise self.result
        return self.result


@pytest.mark.parametrize("code", ["RESERVED", "ALREADY_RESERVED", "IDEMPOTENCY_CONFLICT", "FREE_CAPACITY_EXHAUSTED", "FORBIDDEN"])
def test_atomic_rpc_mapping_without_execution_permission(evidence, code):
    request, account, model, _ = evidence
    rpc = FakeRPC(code)
    result = asyncio.run(QuotaCoordinator(rpc).reserve(request, account, model))
    assert result.code == code and not result.executable
    assert len(rpc.calls) == 1 and rpc.calls[0][0] == "reserve_ai_free_execution"
    assert rpc.calls[0][1]["p_credential_id"] == str(account.credential_id)
    assert "synthetic fixture" not in str(rpc.calls)


def test_unverified_never_reserves(evidence):
    request, account, model, _ = evidence
    rpc = FakeRPC("RESERVED")
    assert asyncio.run(QuotaCoordinator(rpc).reserve(request, account, model.model_copy(update={"terms_approved": False}))).code == "FREE_PROVIDER_NOT_VERIFIED"
    assert not rpc.calls


@pytest.mark.parametrize("outcome", [TimeoutError(), RuntimeError("private database error"), "unexpected"])
def test_ambiguous_result_is_not_retried(evidence, outcome):
    request, account, model, _ = evidence
    rpc = FakeRPC(outcome)
    result = asyncio.run(QuotaCoordinator(rpc).reserve(request, account, model))
    assert result.code == "RESERVATION_OUTCOME_UNKNOWN" and not result.executable and len(rpc.calls) == 1


@pytest.mark.parametrize("action,code", [("claim", "CLAIMED"), ("claim", "ALREADY_CLAIMED"), ("cancel", "AMBIGUOUS"), ("expire", "EXPIRED"), ("settle", "SETTLED"), ("reconcile", "SETTLED")])
def test_lifecycle_calls_are_bound_and_never_grants(evidence, action, code):
    request, account, _, _ = evidence
    rpc = FakeRPC(code)
    usage = TokenUsage(2, 1, 3, "zero_reported") if action in ("settle", "reconcile") else None
    result = asyncio.run(QuotaCoordinator(rpc).transition(request, action, usage=usage, reconciliation_id=uuid4() if action == "reconcile" else None))
    assert result.code == code and not result.executable
    name, params = rpc.calls[0]
    assert name == "transition_ai_free_execution" and params["p_action"] == action
    assert params["p_account_id"] == str(account.account_id)
    assert params["p_request_id"] == str(request.request_id)


def test_invalid_usage_does_not_call_rpc(evidence):
    request, _, _, _ = evidence
    rpc = FakeRPC("SETTLED")
    result = asyncio.run(QuotaCoordinator(rpc).transition(request, "settle", usage=TokenUsage(2, -1, 3)))
    assert result.code == "INVALID_REQUEST" and not rpc.calls


@pytest.mark.parametrize("ceiling", [0, -1, True, 1_000_001, "100"])
def test_scoped_quota_rejects_invalid_bounds(ceiling):
    with pytest.raises(ValueError, match="Invalid token ceiling"):
        ScopedQuotaCoordinator(FakeRPC("RESERVED"), token_ceiling=ceiling)


def test_scoped_quota_binds_same_token_ceiling_to_reserve_and_claim(evidence):
    request, account, model, _ = evidence
    rpc = FakeRPC("RESERVED")
    quota = ScopedQuotaCoordinator(rpc, token_ceiling=256)
    reserved = asyncio.run(quota.reserve(request, account, model))
    assert reserved.code == "RESERVED" and not reserved.executable
    rpc.result = "CLAIMED"
    claimed = asyncio.run(quota.transition(request, "claim"))
    assert claimed.code == "CLAIMED" and not claimed.executable
    assert [name for name, _ in rpc.calls] == ["reserve_ai_scoped_execution", "claim_ai_scoped_execution"]
    assert rpc.calls[0][1] == rpc.calls[1][1]
    assert rpc.calls[0][1]["p_token_ceiling"] == 256


@pytest.mark.parametrize("code", ["SCOPED_QUOTA_NOT_CONFIGURED", "FREE_CAPACITY_EXHAUSTED", "IDEMPOTENCY_CONFLICT"])
def test_scoped_quota_denial_does_not_fallback(evidence, code):
    request, account, model, _ = evidence
    rpc = FakeRPC(code)
    result = asyncio.run(ScopedQuotaCoordinator(rpc, token_ceiling=256).reserve(request, account, model))
    assert result.code == code and not result.executable
    assert len(rpc.calls) == 1 and rpc.calls[0][0] == "reserve_ai_scoped_execution"


def test_scoped_quota_never_reserves_below_output_bound(evidence):
    request, account, model, _ = evidence
    rpc = FakeRPC("RESERVED")
    quota = ScopedQuotaCoordinator(rpc, token_ceiling=1)
    assert asyncio.run(quota.reserve(request, account, model)).code == "INVALID_REQUEST"
    assert asyncio.run(quota.transition(request, "claim")).code == "INVALID_REQUEST"
    assert not rpc.calls


def test_scoped_quota_claim_timeout_is_not_replayed(evidence):
    request, _, _, _ = evidence
    rpc = FakeRPC(TimeoutError())
    quota = ScopedQuotaCoordinator(rpc, token_ceiling=256)
    assert asyncio.run(quota.transition(request, "claim")).code == "RESERVATION_OUTCOME_UNKNOWN"
    assert len(rpc.calls) == 1


def test_scoped_quota_does_not_authorize_direct_provider(evidence):
    request, account, model, _ = evidence
    request = request.model_copy(update={
        "model": request.model.model_copy(update={"provider_id": "gemini"}),
        "credential": request.credential.model_copy(update={"provider_id": "gemini"}),
    })
    rpc = FakeRPC("RESERVED")
    quota = ScopedQuotaCoordinator(rpc, token_ceiling=256)
    assert asyncio.run(quota.reserve(request, account, model)).code == "FREE_PROVIDER_NOT_VERIFIED"
    assert asyncio.run(quota.transition(request, "claim")).code == "INVALID_REQUEST"
    assert not rpc.calls


@pytest.fixture
def gemini_evidence(evidence):
    request, account, model, now = evidence
    ref = request.credential.model_copy(update={"provider_id": "gemini"})
    request = request.model_copy(update={
        "model": ModelReference(provider_id="gemini", model_id="models/gemini-fixture"),
        "credential": ref,
    })
    proof = GeminiProjectEvidence(account_id=account.account_id, credential_id=ref.credential_id,
                                  billing_disabled=True, verified_at=now, expires_at=now + timedelta(minutes=30))
    account = account.model_copy(update={"provider_id": "gemini", "gemini_project": proof})
    model = model.model_copy(update={"provider_id": "gemini", "model_id": request.model.model_id, "zero_price_candidate": False})
    return request, account, model, now


def test_gemini_requires_independent_billing_proof(gemini_evidence):
    request, account, model, now = gemini_evidence
    assert evaluate_eligibility(request, account.model_copy(update={"gemini_project": None}), model, now=now).state != "verified_free_eligible"
    assert evaluate_eligibility(request, account, model, now=now).state == "verified_free_eligible"
    assert not asyncio.run(FreeExecutionPolicy().authorize(request)).allowed


@pytest.mark.parametrize("change", ["billing_enabled", "wrong_account", "wrong_credential", "expired", "future", "too_long", "old_binding"])
def test_gemini_invalid_project_evidence_denied(gemini_evidence, change):
    request, account, model, now = gemini_evidence
    proof = account.gemini_project
    changes = {
        "billing_enabled": {"billing_disabled": False},
        "wrong_account": {"account_id": uuid4()},
        "wrong_credential": {"credential_id": uuid4()},
        "expired": {"expires_at": now},
        "future": {"verified_at": now + timedelta(seconds=1)},
        "too_long": {"expires_at": now + timedelta(hours=2)},
        "old_binding": {"verified_at": now - timedelta(seconds=1)},
    }
    account = account.model_copy(update={"gemini_project": proof.model_copy(update=changes[change])})
    rpc = FakeRPC("RESERVED")
    assert evaluate_eligibility(request, account, model, now=now).state != "verified_free_eligible"
    assert asyncio.run(ScopedQuotaCoordinator(rpc, token_ceiling=256).reserve(request, account, model)).code == "FREE_PROVIDER_NOT_VERIFIED"
    assert not rpc.calls


def test_gemini_scoped_only_reserve_claim_and_unknown_cost(gemini_evidence):
    request, account, model, _ = gemini_evidence
    rpc = FakeRPC("RESERVED")
    assert asyncio.run(QuotaCoordinator(rpc).reserve(request, account, model)).code == "FREE_PROVIDER_NOT_VERIFIED"
    assert not rpc.calls
    quota = ScopedQuotaCoordinator(rpc, token_ceiling=256)
    result = asyncio.run(quota.reserve(request, account, model))
    assert result.code == "RESERVED" and not result.executable
    rpc.result = "CLAIMED"
    assert asyncio.run(quota.transition(request, "claim")).code == "CLAIMED"
    assert [name for name, _ in rpc.calls] == ["reserve_ai_scoped_execution", "claim_ai_scoped_execution"]
    assert asyncio.run(quota.transition(request, "settle", usage=TokenUsage(3, 1, 4, "zero_reported"))).code == "INVALID_REQUEST"
    assert len(rpc.calls) == 2
    rpc.result = "AMBIGUOUS"
    assert asyncio.run(quota.transition(request, "settle", usage=TokenUsage(3, 1, 4))).code == "AMBIGUOUS"
    assert rpc.calls[-1][1]["p_cost_status"] == "unknown"


@pytest.mark.parametrize("field", ["pricing_zero", "callable_verified", "terms_approved", "data_policy_approved"])
def test_gemini_project_proof_alone_is_not_model_entitlement(gemini_evidence, field):
    request, account, model, now = gemini_evidence
    assert evaluate_eligibility(request, account, model.model_copy(update={field: False}), now=now).state != "verified_free_eligible"
