import asyncio
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from provider_health import HealthError, HealthEvent, HealthScope, record_health_event, transition_health
from provider_health_store import RPCHealthStore

NOW = datetime(2026, 12, 6, 7, 0, tzinfo=UTC)


class RPC:
    def __init__(self, result):
        self.result = result
        self.calls = []

    async def call(self, name, parameters):
        self.calls.append((name, parameters))
        if isinstance(self.result, Exception):
            raise self.result
        return self.result


@pytest.fixture
def fixture():
    scope = HealthScope(provider_id="openrouter", account_id=uuid4())
    event = HealthEvent(scope=scope, credential_id=uuid4(), observed_at=NOW, kind="healthy")
    state = transition_health(None, event, now=NOW)
    row = state.model_dump(mode="json")
    row.update(row.pop("scope"))
    return scope, event, state, row


def test_read_round_trip(fixture):
    scope, _, state, row = fixture
    rpc = RPC(row)
    assert asyncio.run(RPCHealthStore(rpc).read(scope)) == state
    assert rpc.calls == [("read_ai_account_health", {"p_account_id": str(scope.account_id), "p_provider_id": "openrouter"})]


def test_missing_read(fixture):
    assert asyncio.run(RPCHealthStore(RPC(None)).read(fixture[0])) is None


@pytest.mark.parametrize("change", [
    {"revision": "1"}, {"revision": True}, {"observed_at": "2026-12-06T07:00:00"},
    {"last_successful": "true"}, {"credential_id": "invalid"}, {"failures": 1},
    {"unexpected": "private"}, {"provider_id": "unknown"}, {"review_reason": "cost"},
])
def test_reject_invalid_snapshot(fixture, change):
    scope, _, _, row = fixture
    with pytest.raises(HealthError, match="HEALTH_SNAPSHOT_INVALID"):
        asyncio.run(RPCHealthStore(RPC(row | change)).read(scope))


@pytest.mark.parametrize("value", [[], False, "null", 42, {}])
def test_wrong_response_shape(fixture, value):
    with pytest.raises(HealthError, match="HEALTH_SNAPSHOT_INVALID"):
        asyncio.run(RPCHealthStore(RPC(value)).read(fixture[0]))


def test_wrong_scope(fixture):
    scope, _, _, row = fixture
    for change in ({"account_id": str(uuid4())}, {"provider_id": "gemini"}):
        with pytest.raises(HealthError, match="HEALTH_SCOPE_MISMATCH"):
            asyncio.run(RPCHealthStore(RPC(row | change)).read(scope))


@pytest.mark.parametrize("result,expected", [("SAVED", True), ("CONFLICT", False)])
def test_initial_compare_and_swap(fixture, result, expected):
    scope, _, state, row = fixture
    rpc = RPC(result)
    assert asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope, None, state)) is expected
    assert rpc.calls == [("compare_and_swap_ai_account_health", {"p_account_id": str(scope.account_id), "p_expected_revision": 0, "p_snapshot": row})]


def test_update_revision(fixture):
    scope, event, state, _ = fixture
    changed = transition_health(state, event.model_copy(update={"kind": "transient_failure", "observed_at": NOW + timedelta(seconds=1)}), now=NOW + timedelta(seconds=1))
    rpc = RPC("SAVED")
    assert asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope, 1, changed))
    assert rpc.calls[0][1]["p_expected_revision"] == 1
    assert rpc.calls[0][1]["p_snapshot"]["revision"] == 2


@pytest.mark.parametrize("expected", [0, True, -1, 1, 2**53 - 1, "1"])
def test_invalid_revision_never_calls_rpc(fixture, expected):
    scope, _, state, _ = fixture
    rpc = RPC("SAVED")
    with pytest.raises(HealthError, match="HEALTH_REVISION_INVALID"):
        asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope, expected, state))
    assert not rpc.calls


def test_wrong_write_scope(fixture):
    scope, _, state, _ = fixture
    rpc = RPC("SAVED")
    with pytest.raises(HealthError, match="HEALTH_SCOPE_MISMATCH"):
        asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope.model_copy(update={"account_id": uuid4()}), None, state))
    assert not rpc.calls


@pytest.mark.parametrize("result", [True, False, None, "UNKNOWN", "SAVED ", 1, {}])
def test_unknown_write_result_never_replayed(fixture, result):
    scope, _, state, _ = fixture
    rpc = RPC(result)
    with pytest.raises(HealthError, match="HEALTH_WRITE_OUTCOME_UNKNOWN"):
        asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope, None, state))
    assert len(rpc.calls) == 1


def test_event_coordinator_integration(fixture):
    scope, event, state, row = fixture

    class SequenceRPC(RPC):
        async def call(self, name, parameters):
            self.calls.append((name, parameters))
            return None if name == "read_ai_account_health" else "SAVED"

    rpc = SequenceRPC(None)
    assert asyncio.run(record_health_event(RPCHealthStore(rpc), event, now=NOW)) == state
    assert rpc.calls[1][1]["p_snapshot"] == row


def test_invalid_snapshot_write_is_revalidated(fixture):
    scope, _, state, _ = fixture
    rpc = RPC("SAVED")
    with pytest.raises(ValueError):
        asyncio.run(RPCHealthStore(rpc).compare_and_swap(scope, None, state.model_copy(update={"last_successful": True, "failures": 2})))
    assert not rpc.calls


@pytest.mark.parametrize("readback", ["same", "different", "missing", "unavailable"])
def test_lost_write_response_reconciles_once(fixture, readback):
    _, event, expected, row = fixture

    class LostResponseRPC(RPC):
        async def call(self, name, parameters):
            self.calls.append((name, parameters))
            if len(self.calls) == 1:
                return None
            if name == "compare_and_swap_ai_account_health":
                raise TimeoutError
            if readback == "unavailable":
                raise OSError
            if readback == "different":
                return row | {"credential_id": str(uuid4())}
            return row if readback == "same" else None

    rpc = LostResponseRPC(None)
    action = record_health_event(RPCHealthStore(rpc), event, now=NOW)
    if readback == "same":
        assert asyncio.run(action) == expected
    else:
        with pytest.raises(HealthError, match="HEALTH_WRITE_OUTCOME_UNKNOWN"):
            asyncio.run(action)
    assert [name for name, _ in rpc.calls] == [
        "read_ai_account_health", "compare_and_swap_ai_account_health", "read_ai_account_health",
    ]


def test_revision_conflict_never_reads_back_or_retries(fixture):
    _, event, _, _ = fixture

    class ConflictingRPC(RPC):
        async def call(self, name, parameters):
            self.calls.append((name, parameters))
            return None if name == "read_ai_account_health" else "CONFLICT"

    rpc = ConflictingRPC(None)
    with pytest.raises(HealthError, match="HEALTH_REVISION_CONFLICT"):
        asyncio.run(record_health_event(RPCHealthStore(rpc), event, now=NOW))
    assert [name for name, _ in rpc.calls] == [
        "read_ai_account_health", "compare_and_swap_ai_account_health",
    ]
