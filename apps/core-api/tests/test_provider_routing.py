from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from execution_policy import AccountEvidence, ModelEvidence
from provider_contracts import CredentialReference, ExecutionRequest, Message, ModelCapabilities, ModelReference
from provider_retry import FailureAdvice, advise_failure
from provider_routing import FallbackContext, RouteCandidate, RouteTarget, plan_text_route

NOW = datetime(2026, 12, 6, 7, 0, tzinfo=UTC)


@pytest.fixture
def request_data():
    return ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(), model=ModelReference(provider_id="openrouter", model_id="fixture/a:free"), messages=(Message(role="user", content="synthetic input"),), max_output_tokens=100)


def candidate(request, name="fixture/a:free", provider="openrouter", **changes):
    account_id, credential_id = uuid4(), uuid4()
    target = RouteTarget(model=ModelReference(provider_id=provider, model_id=name), credential=CredentialReference(account_id=account_id, credential_id=credential_id, provider_id=provider))
    account = AccountEvidence(account_id=account_id, provider_id=provider, enabled=True, free_only_confirmed=True, no_payment_required=True, paid_overage_disabled=True, auto_topup_disabled=True, verified_at=NOW, expires_at=NOW + timedelta(hours=1), credential_id=credential_id, credential_verified_at=NOW, credential_expires_at=NOW + timedelta(hours=1))
    model = ModelEvidence(provider_id=provider, account_id=account_id, model_id=name, catalog_discovered_at=NOW, zero_price_candidate=True, access_class="limited_free", enabled=True, callable_verified=True, pricing_zero=True, terms_approved=True, data_policy_approved=True, verified_at=NOW, expires_at=NOW + timedelta(hours=1))
    return RouteCandidate(**({"target": target, "request_id": request.request_id, "workspace_id": request.workspace_id, "user_id": request.user_id, "account": account, "evidence": model, "capabilities": ModelCapabilities(text_input=True, text_output=True, streaming=True, output_token_limit=200), "input_tokens_upper_bound": 50, "context_window": 200, "remaining_requests": 4, "health": "healthy", "observed_at": NOW, "priority": 10} | changes))


def plan(request, *candidates, **kwargs):
    return plan_text_route(request, candidates, now=NOW, **kwargs)


def failed_request(request, old):
    return request.model_copy(update={"model": old.target.model, "credential": old.target.credential})


def failure_context(old, status=503, **changes):
    advice = advise_failure(**({"failure": "http", "dispatch": "confirmed_rejected", "status": status, "now": NOW} | changes))
    return FallbackContext(advice, (old.target,), 30)


def test_explicit_model_and_credential_are_preserved(request_data):
    a = candidate(request_data)
    b = candidate(request_data, "fixture/b:free", priority=0)
    assert plan(request_data, b, a).target == a.target
    assert plan(request_data, b).code == "FREE_PROVIDER_NOT_VERIFIED"
    pinned = failed_request(request_data, a)
    assert plan(pinned, candidate(request_data), a).target == a.target
    assert plan(pinned, candidate(request_data), automatic=True).target is None


def test_deterministic_priority_capacity_and_tie_break(request_data):
    a = candidate(request_data, "fixture/a:free", priority=2, remaining_requests=10)
    b = candidate(request_data, "fixture/b:free", priority=1, remaining_requests=2)
    c = candidate(request_data, "fixture/c:free", priority=1, remaining_requests=3)
    d = candidate(request_data, "fixture/d:free", priority=1, remaining_requests=3)
    for order in ((a, b, c, d), (d, c, b, a)):
        result = plan(request_data, *order, automatic=True)
        assert result.target == c.target
        assert result.code == "ROUTE_PLANNED" and result.not_before == NOW
        assert result.requires_fresh_reservation and not result.new_attempt_id_required and result.executable is False
        assert "synthetic input" not in repr(result) and str(c.target.credential.credential_id) not in repr(result)


@pytest.mark.parametrize("kind", ["paid", "trial", "unknown", "local"])
def test_nonfree_evidence_excluded(request_data, kind):
    item = candidate(request_data)
    changed = item.model_copy(update={"evidence": item.evidence.model_copy(update={"access_class": kind})})
    assert plan(request_data, changed).code == "FREE_PROVIDER_NOT_VERIFIED"


@pytest.mark.parametrize("change", ["account_missing", "model_missing", "model_stale", "account_expired", "wrong_credential", "paid_overage", "future_verification"])
def test_missing_stale_or_mismatched_evidence_excluded(request_data, change):
    item = candidate(request_data)
    if change == "account_missing":
        item = item.model_copy(update={"account": None})
    elif change == "model_missing":
        item = item.model_copy(update={"evidence": None})
    elif change == "model_stale":
        item = item.model_copy(update={"evidence": item.evidence.model_copy(update={"catalog_discovered_at": NOW - timedelta(minutes=16)})})
    else:
        values = {"account_expired": {"expires_at": NOW}, "wrong_credential": {"credential_id": uuid4()}, "paid_overage": {"paid_overage_disabled": False}, "future_verification": {"verified_at": NOW + timedelta(seconds=1)}}[change]
        item = item.model_copy(update={"account": item.account.model_copy(update=values)})
    assert plan(request_data, item).code == "FREE_PROVIDER_NOT_VERIFIED"


@pytest.mark.parametrize("provider", ["gemini", "groq"])
def test_direct_provider_evidence_not_yet_supported(request_data, provider):
    assert plan(request_data, candidate(request_data, provider=provider), automatic=True).code == "FREE_PROVIDER_NOT_VERIFIED"


@pytest.mark.parametrize("changes", [
    {"input_tokens_upper_bound": None}, {"input_tokens_upper_bound": 0}, {"context_window": None}, {"context_window": 149},
    {"capabilities": ModelCapabilities(text_input=False, text_output=True, streaming=True, output_token_limit=200)},
    {"capabilities": ModelCapabilities(text_input=True, text_output=False, streaming=True, output_token_limit=200)},
    {"capabilities": ModelCapabilities(text_input=True, text_output=True, streaming=False, output_token_limit=200)},
    {"capabilities": ModelCapabilities(text_input=True, text_output=True, streaming=True, output_token_limit=None)},
    {"capabilities": ModelCapabilities(text_input=True, text_output=True, streaming=True, output_token_limit=99)},
])
def test_requires_known_compatible_limits(request_data, changes):
    assert plan(request_data, candidate(request_data, **changes)).code == "NO_COMPATIBLE_MODEL"


@pytest.mark.parametrize("changes", [
    {"remaining_requests": 0}, {"remaining_requests": None}, {"health": "unknown"}, {"health": "unavailable"},
    {"observed_at": NOW - timedelta(seconds=31)}, {"observed_at": NOW + timedelta(seconds=1)}, {"observed_at": NOW.replace(tzinfo=None)},
])
def test_requires_fresh_available_capacity(request_data, changes):
    result = plan(request_data, candidate(request_data, **changes))
    assert result.code == "FREE_CAPACITY_EXHAUSTED" and result.target is None


@pytest.mark.parametrize("field", ["request_id", "workspace_id", "user_id"])
def test_cross_request_or_tenant_scope_fails_closed(request_data, field):
    with pytest.raises(ValueError, match="scope mismatch"):
        plan(request_data, candidate(request_data, **{field: uuid4()}))


def test_duplicate_identity_and_provider_mismatch_rejected(request_data):
    a = candidate(request_data)
    with pytest.raises(ValueError, match="Duplicate route"):
        plan(request_data, a, a)
    target = a.target.model_copy(update={"credential": a.target.credential.model_copy(update={"provider_id": "groq"})})
    with pytest.raises(ValueError, match="provider mismatch"):
        plan(request_data, a.model_copy(update={"target": target}))


def test_bounded_candidate_count(request_data):
    a = candidate(request_data)
    with pytest.raises(ValueError, match="Invalid route planning"):
        plan_text_route(request_data, (a,) * 129, now=NOW)


def test_safe_fallback_requires_new_reservation_and_attempt_id(request_data):
    old = candidate(request_data, priority=0)
    alternate = candidate(request_data, "fixture/b:free")
    request = failed_request(request_data, old)
    context = failure_context(old, retry_after="5")
    assert plan(request, old, alternate, fallback=context).code == "FALLBACK_NOT_ALLOWED"
    result = plan(request, old, alternate, automatic=True, fallback=context)
    assert result.target == alternate.target and result.not_before == NOW + timedelta(seconds=5)
    assert result.requires_fresh_reservation and result.new_attempt_id_required and not result.executable


@pytest.mark.parametrize("changes", [{"dispatch": "unknown"}, {"emitted_output": True}])
def test_ambiguous_and_partial_output_never_fallback(request_data, changes):
    old = candidate(request_data)
    result = plan(failed_request(request_data, old), candidate(request_data, "fixture/b:free"), automatic=True, fallback=failure_context(old, **changes))
    assert result.code == "RECONCILIATION_REQUIRED" and result.target is None


@pytest.mark.parametrize("status", [401, 402, 403, 400, 501])
def test_terminal_errors_do_not_fallback(request_data, status):
    old = candidate(request_data)
    result = plan(failed_request(request_data, old), candidate(request_data, "fixture/b:free"), automatic=True, fallback=failure_context(old, status))
    assert result.code == "RETRY_NOT_ALLOWED" and result.target is None


def test_rate_limit_excludes_entire_failed_account(request_data):
    old = candidate(request_data, priority=0)
    same = candidate(request_data, "fixture/b:free", priority=0)
    same = same.model_copy(update={"target": same.target.model_copy(update={"credential": old.target.credential}), "account": old.account, "evidence": same.evidence.model_copy(update={"account_id": old.target.credential.account_id})})
    alternate = candidate(request_data, "fixture/c:free", priority=10)
    assert plan(failed_request(request_data, old), same, alternate, automatic=True, fallback=failure_context(old, 429)).target == alternate.target


def test_fallback_rechecks_evidence_and_capacity_at_planned_time(request_data):
    old = candidate(request_data)
    expiring = candidate(request_data, "fixture/b:free", priority=0)
    expiring = expiring.model_copy(update={"evidence": expiring.evidence.model_copy(update={"expires_at": NOW + timedelta(seconds=3)})})
    stale = candidate(request_data, "fixture/c:free", priority=1, observed_at=NOW - timedelta(seconds=28))
    fresh = candidate(request_data, "fixture/d:free", priority=10)
    result = plan(failed_request(request_data, old), expiring, stale, fresh, automatic=True, fallback=failure_context(old, retry_after="5"))
    assert result.target == fresh.target


def test_no_repeat_and_attempt_budget(request_data):
    first = candidate(request_data, "fixture/a:free")
    last = candidate(request_data, "fixture/b:free")
    alternate = candidate(request_data, "fixture/c:free")
    request = failed_request(request_data, last)
    context = FallbackContext(failure_context(last).advice, (first.target, last.target), 10)
    assert plan(request, first, last, alternate, automatic=True, fallback=context).target == alternate.target
    for attempted in ((first.target,), (last.target, last.target), (first.target, alternate.target, last.target)):
        assert plan(request, alternate, automatic=True, fallback=FallbackContext(context.advice, attempted, 10)).code == "RETRY_NOT_ALLOWED"


@pytest.mark.parametrize("advice,remaining", [
    (FailureAdvice("PROVIDER_UNAVAILABLE", 1), 1),
    (FailureAdvice("PROVIDER_UNAVAILABLE", float("nan")), 10),
    (FailureAdvice("PROVIDER_UNAVAILABLE", 1, executable=True), 10),
    (FailureAdvice("PROVIDER_COST_UNSAFE", 1), 10),
    (FailureAdvice("PROVIDER_UNAVAILABLE", 1, credential_review=True), 10),
    (FailureAdvice("PROVIDER_UNAVAILABLE", 1), 31),
])
def test_forged_or_out_of_budget_retry_advice_denied(request_data, advice, remaining):
    old = candidate(request_data)
    result = plan(failed_request(request_data, old), candidate(request_data, "fixture/b:free"), automatic=True, fallback=FallbackContext(advice, (old.target,), remaining))
    assert result.code == "RETRY_NOT_ALLOWED" and result.target is None
