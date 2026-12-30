import asyncio
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from pydantic import ValidationError

from provider_contracts import ExecutionRequest, Message, ModelReference
from provider_health import (
    AccountHealth, HealthError, HealthEvent, HealthScope, apply_account_health,
    health_status, plan_with_account_health, record_health_event, transition_health,
)
from test_provider_routing import candidate, failed_request, failure_context

NOW = datetime(2026, 12, 6, 7, 0, tzinfo=UTC)


@pytest.fixture
def scope():
    return HealthScope(provider_id="openrouter", account_id=uuid4())


def event(scope, kind="healthy", seconds=0, **changes):
    return HealthEvent(**({"scope": scope, "credential_id": uuid4(), "observed_at": NOW + timedelta(seconds=seconds), "kind": kind} | changes))


def change(previous, observation):
    return transition_health(previous, observation, now=observation.observed_at)


def test_unknown_and_fresh_success(scope):
    assert health_status(None, now=NOW) == "unknown"
    state = change(None, event(scope))
    assert state.revision == 1
    assert health_status(state, now=NOW) == "healthy"
    assert health_status(state, now=NOW + timedelta(seconds=30)) == "healthy"
    assert health_status(state, now=NOW + timedelta(seconds=31)) == "unknown"
    assert health_status(state, now=NOW - timedelta(seconds=1)) == "unknown"
    assert str(state.credential_id) not in repr(state)


def test_transient_circuit_and_bounded_recovery(scope):
    state = change(None, event(scope))
    for count in range(1, 10):
        state = change(state, event(scope, "transient_failure", count))
        assert state.failures == min(count, 7)
        assert health_status(state, now=state.observed_at) == ("degraded" if count < 3 else "circuit_open")
    assert state.circuit_until == state.observed_at + timedelta(seconds=300)
    with pytest.raises(HealthError, match="HEALTH_RECOVERY_BLOCKED"):
        change(state, event(scope, seconds=10))
    assert health_status(state, now=state.circuit_until) == "recovery_required"
    recovered = change(state, event(scope, seconds=309))
    assert recovered.failures == 0 and recovered.circuit_until is None
    assert recovered.revision == 11
    assert health_status(recovered, now=recovered.observed_at) == "healthy"


def test_rate_limit_never_shortened_and_rotation_does_not_bypass(scope):
    state = change(None, event(scope, "rate_limited", rate_limit_until=NOW + timedelta(seconds=90)))
    later = change(state, event(scope, "rate_limited", 1, rate_limit_until=NOW + timedelta(seconds=10)))
    assert later.credential_id != state.credential_id and later.rate_limit_until == state.rate_limit_until
    for kind in ("healthy", "reviewed_recovery"):
        with pytest.raises(HealthError, match="HEALTH_RECOVERY_BLOCKED"):
            change(later, event(scope, kind, 89))
    assert health_status(later, now=NOW + timedelta(seconds=90)) == "recovery_required"
    assert change(later, event(scope, seconds=90)).last_successful


def test_unknown_rate_limit_requires_review(scope):
    state = change(None, event(scope, "rate_limited"))
    state = change(state, event(scope, "rate_limited", 1, rate_limit_until=NOW + timedelta(seconds=2)))
    assert state.rate_limit_unknown and health_status(state, now=NOW + timedelta(days=1)) == "rate_limited"
    with pytest.raises(HealthError, match="HEALTH_REVIEW_REQUIRED"):
        change(state, event(scope, seconds=100))
    assert not change(state, event(scope, "reviewed_recovery", 101)).rate_limit_unknown


@pytest.mark.parametrize("kind,reason", [("credential_failure", "credential"), ("cost_unsafe", "cost")])
def test_review_latch_survives_transient_and_rate_limit(scope, kind, reason):
    state = change(None, event(scope, kind))
    state = change(state, event(scope, "transient_failure", 1))
    state = change(state, event(scope, "rate_limited", 2, rate_limit_until=NOW + timedelta(seconds=10)))
    assert state.review_reason == reason
    assert health_status(state, now=NOW + timedelta(days=1)) == "review_required"
    with pytest.raises(HealthError, match="HEALTH_RECOVERY_BLOCKED"):
        change(state, event(scope, "reviewed_recovery", 9))
    with pytest.raises(HealthError, match="HEALTH_REVIEW_REQUIRED"):
        change(state, event(scope, seconds=10))
    recovered = change(state, event(scope, "reviewed_recovery", 11))
    assert recovered.review_reason is None and recovered.last_successful


def test_cost_review_cannot_be_downgraded(scope):
    state = change(None, event(scope, "cost_unsafe"))
    assert change(state, event(scope, "credential_failure", 1)).review_reason == "cost"


@pytest.mark.parametrize("seconds", [-31, 1])
def test_old_or_future_events_refused(scope, seconds):
    with pytest.raises(HealthError, match="HEALTH_OBSERVATION_STALE"):
        transition_health(None, event(scope, seconds=seconds), now=NOW)


@pytest.mark.parametrize("seconds", [-1, 0])
def test_out_of_order_or_duplicate_refused(scope, seconds):
    state = change(None, event(scope))
    with pytest.raises(HealthError, match="HEALTH_OBSERVATION_STALE"):
        transition_health(state, event(scope, seconds=seconds), now=NOW)


def test_wrong_scope_refused(scope):
    state = change(None, event(scope))
    with pytest.raises(HealthError, match="HEALTH_SCOPE_MISMATCH"):
        change(state, event(HealthScope(provider_id="groq", account_id=scope.account_id), seconds=1))


@pytest.mark.parametrize("kind,seconds", [("healthy", 1), ("rate_limited", -1)])
def test_invalid_rate_reset(scope, kind, seconds):
    with pytest.raises(ValidationError):
        event(scope, kind, rate_limit_until=NOW + timedelta(seconds=seconds))


def test_corrupt_snapshot_and_naive_clock_refused(scope):
    state = change(None, event(scope))
    with pytest.raises(ValidationError):
        health_status(state.model_copy(update={"failures": 1}), now=NOW)
    with pytest.raises(ValueError):
        health_status(state, now=NOW.replace(tzinfo=None))


class FakeStore:
    def __init__(self, prior=None, outcome=True):
        self.prior = prior
        self.outcome = outcome
        self.writes = []

    async def read(self, scope):
        if isinstance(self.prior, Exception):
            raise self.prior
        return self.prior

    async def compare_and_swap(self, scope, expected_revision, updated):
        self.writes.append((scope, expected_revision, updated))
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return self.outcome


def test_cas_bound_to_scope_revision(scope):
    store = FakeStore()
    state = asyncio.run(record_health_event(store, event(scope), now=NOW))
    assert store.writes == [(scope, None, state)]
    store = FakeStore(state)
    next_state = asyncio.run(record_health_event(store, event(scope, "transient_failure", 1), now=NOW + timedelta(seconds=1)))
    assert next_state.revision == 2 and store.writes == [(scope, 1, next_state)]


@pytest.mark.parametrize("outcome,code", [(False, "HEALTH_REVISION_CONFLICT"), (TimeoutError(), "HEALTH_WRITE_OUTCOME_UNKNOWN"), (RuntimeError("secret"), "HEALTH_WRITE_OUTCOME_UNKNOWN"), (None, "HEALTH_WRITE_OUTCOME_UNKNOWN"), (1, "HEALTH_WRITE_OUTCOME_UNKNOWN")])
def test_write_failures_never_retried(scope, outcome, code):
    store = FakeStore(outcome=outcome)
    with pytest.raises(HealthError, match=code):
        asyncio.run(record_health_event(store, event(scope), now=NOW))
    assert len(store.writes) == 1


def test_read_error_and_stale_event_never_write(scope):
    store = FakeStore(RuntimeError("secret"))
    with pytest.raises(HealthError, match="HEALTH_READ_UNAVAILABLE"):
        asyncio.run(record_health_event(store, event(scope), now=NOW))
    assert not store.writes
    store = FakeStore(change(None, event(scope)))
    with pytest.raises(HealthError, match="HEALTH_OBSERVATION_STALE"):
        asyncio.run(record_health_event(store, event(scope), now=NOW))
    assert not store.writes


@pytest.fixture
def request_data():
    return ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(), model=ModelReference(provider_id="openrouter", model_id="fixture/a:free"), messages=(Message(role="user", content="synthetic input"),), max_output_tokens=100)


def observation(item, kind="healthy", seconds=0, **changes):
    credential = item.target.credential
    scope = HealthScope(provider_id=credential.provider_id, account_id=credential.account_id)
    return change(None, event(scope, kind, seconds, **({"credential_id": credential.credential_id} | changes)))


def test_route_requires_fresh_health_and_cannot_execute(request_data):
    item = candidate(request_data)
    state = observation(item, seconds=-10)
    assert apply_account_health(item, state, now=NOW).observed_at == state.observed_at
    planned = plan_with_account_health(request_data, (item,), {state.scope: state}, now=NOW)
    assert planned.target == item.target and not planned.executable and planned.requires_fresh_reservation
    assert plan_with_account_health(request_data, (item,), {}, now=NOW).code == "FREE_CAPACITY_EXHAUSTED"


@pytest.mark.parametrize("kind", ["transient_failure", "rate_limited", "credential_failure", "cost_unsafe"])
def test_router_avoids_unavailable_account(request_data, kind):
    item = candidate(request_data, priority=0)
    alternate = candidate(request_data, "fixture/b:free", priority=10)
    blocked, healthy = observation(item, kind), observation(alternate)
    route = plan_with_account_health(request_data, (item, alternate), {blocked.scope: blocked, healthy.scope: healthy}, now=NOW, automatic=True)
    assert route.target == alternate.target and not route.executable


@pytest.mark.parametrize("change", ["stale", "credential", "model_unknown", "model_unavailable"])
def test_account_cannot_promote_stale_or_unknown_model(request_data, change):
    item = candidate(request_data)
    state = observation(item)
    if change == "stale":
        state = observation(item, seconds=-31)
    elif change == "credential":
        state = observation(item, credential_id=uuid4())
    else:
        item = item.model_copy(update={"health": change.removeprefix("model_")})
    assert plan_with_account_health(request_data, (item,), {state.scope: state}, now=NOW).code == "FREE_CAPACITY_EXHAUSTED"


def test_wrong_account_snapshot_refused(request_data):
    item, other = candidate(request_data), candidate(request_data)
    with pytest.raises(HealthError, match="HEALTH_SCOPE_MISMATCH"):
        apply_account_health(item, observation(other), now=NOW)


def test_persisted_state_round_trip(scope):
    state = change(None, event(scope, "rate_limited", rate_limit_until=NOW + timedelta(seconds=900)))
    restored = AccountHealth.model_validate_json(state.model_dump_json())
    assert restored == state and health_status(restored, now=NOW) == "rate_limited"


def test_competing_writers_cannot_overwrite_newer_revision(scope):
    class ConcurrentStore:
        def __init__(self):
            self.state = change(None, event(scope))
            self.readers = 0
            self.barrier = asyncio.Event()
            self.writes = 0

        async def read(self, _scope):
            snapshot = self.state
            self.readers += 1
            if self.readers == 2:
                self.barrier.set()
            await self.barrier.wait()
            return snapshot

        async def compare_and_swap(self, _scope, expected_revision, updated):
            self.writes += 1
            if self.state.revision != expected_revision:
                return False
            self.state = updated
            return True

    async def run():
        store = ConcurrentStore()
        results = await asyncio.gather(
            record_health_event(store, event(scope, "transient_failure", 1), now=NOW + timedelta(seconds=2)),
            record_health_event(store, event(scope, "cost_unsafe", 2), now=NOW + timedelta(seconds=2)),
            return_exceptions=True,
        )
        assert store.writes == 2 and store.state.revision == 2
        assert sum(isinstance(result, AccountHealth) for result in results) == 1
        assert sum(isinstance(result, HealthError) and result.code == "HEALTH_REVISION_CONFLICT" for result in results) == 1

    asyncio.run(run())


def test_fallback_rechecks_account_snapshot_at_not_before(request_data):
    old = candidate(request_data)
    stale = candidate(request_data, "fixture/b:free", priority=0)
    fresh = candidate(request_data, "fixture/c:free", priority=10)
    stale_health = observation(stale, seconds=-28)
    fresh_health = observation(fresh)
    plan = plan_with_account_health(
        failed_request(request_data, old), (stale, fresh),
        {stale_health.scope: stale_health, fresh_health.scope: fresh_health},
        now=NOW, automatic=True, fallback=failure_context(old, retry_after="5"),
    )
    assert plan.target == fresh.target and plan.not_before == NOW + timedelta(seconds=5)
    assert not plan.executable and plan.new_attempt_id_required


def test_account_block_applies_across_models_and_credentials(request_data):
    first = candidate(request_data)
    second = candidate(request_data, "fixture/b:free")
    second = second.model_copy(update={"target": second.target.model_copy(update={
        "credential": first.target.credential.model_copy(update={"credential_id": uuid4()}),
    })})
    blocked = observation(first, "rate_limited")
    assert apply_account_health(first, blocked, now=NOW).health == "unavailable"
    assert apply_account_health(second, blocked, now=NOW).health == "unavailable"
