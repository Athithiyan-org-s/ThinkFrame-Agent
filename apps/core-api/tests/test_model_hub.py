import asyncio
import copy
import json
from datetime import UTC, datetime
from pathlib import Path

import pytest
from pydantic import ValidationError

from model_hub import ModelHub, ModelHubError, ModelQuery, RegistrySnapshotReader

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/provider-catalog.json").read_text())
NOW = datetime.fromisoformat(FIXTURE["timestamp"])
SNAPSHOTS = {case["provider"]: case["expected"] for case in FIXTURE["cases"] if case["expected"]["models"]}


def body(provider="openrouter", mutate=None):
    snapshot = copy.deepcopy(SNAPSHOTS[provider])
    if mutate:
        mutate(snapshot)
    return json.dumps(snapshot).encode()


def reader(value):
    async def read():
        return value
    return read


def hub():
    return ModelHub({provider: reader(body(provider)) for provider in SNAPSHOTS}, clock=lambda: NOW)


def query(**kwargs):
    return asyncio.run(hub().query(ModelQuery(**kwargs)))


def test_all_sources_and_counts():
    result = query()
    assert result.total_discovered == 5
    assert result.matching == 5
    assert result.zero_price_candidates == 1
    assert result.verified_hosted_free == 0
    assert result.inference_enabled is False
    assert [source.provider for source in result.sources] == ["gemini", "groq", "openrouter"]
    assert all(source.discovered_at == FIXTURE["timestamp"] for source in result.sources)
    assert all(entry.metadata.freeEligible is False and entry.executable is False and entry.availability == "unknown" for entry in result.models)


def test_search_and_modality_do_not_invent_capabilities():
    assert query(search=" EXAMPLE ").matching == 1
    assert query(search="sample/").matching == 4
    assert query(input_modality="text", output_modality="text").matching == 3
    assert query(input_modality="image").matching == 0
    assert query(provider="gemini", output_modality="text").matching == 0


def test_candidates_are_not_verified_free():
    result = query(candidates_only=True)
    assert result.matching == 1
    assert result.models[0].metadata.providerModelId == "sample/free:free"
    assert result.models[0].metadata.freeEligible is False
    assert result.verified_hosted_free == 0
    assert not result.models[0].executable


def test_provider_filter_calls_only_selected_source():
    async def fail():
        raise AssertionError("Unselected source called")
    service = ModelHub({"groq": reader(body("groq")), "openrouter": fail}, clock=lambda: NOW)
    result = asyncio.run(service.query(ModelQuery(provider="groq")))
    assert result.total_discovered == 1
    assert len(result.sources) == 1
    assert result.sources[0].provider == "groq"


def test_pagination_and_stable_order():
    first, second = query(limit=2), query(offset=2, limit=2)
    all_rows = query().models
    assert first.models + second.models == all_rows[:4]
    assert query(offset=4, limit=2).models == all_rows[4:]
    assert query(offset=5).models == ()
    assert first.matching == second.matching == 5


def test_model_detail_is_provider_scoped():
    entry = asyncio.run(hub().detail("groq", "sample/model"))
    assert entry.metadata.providerId == "groq"
    assert entry.metadata.contextWindow == 8192
    with pytest.raises(ModelHubError, match="MODEL_HUB_NOT_FOUND"):
        asyncio.run(hub().detail("openrouter", "sample/model"))
    with pytest.raises(ModelHubError, match="MODEL_HUB_INVALID_QUERY"):
        asyncio.run(hub().detail("groq", "https://invalid.example"))


@pytest.mark.parametrize("kwargs", [
    {"limit": 0}, {"limit": 101}, {"offset": -1}, {"offset": 8001},
    {"search": "x" * 161}, {"provider": "synthetic"}, {"provider": "unapproved"},
    {"input_modality": "invalid"}, {"candidates_only": 1}, {"limit": "25"},
])
def test_invalid_queries(kwargs):
    with pytest.raises(ValidationError):
        ModelQuery(**kwargs)


@pytest.mark.parametrize("mutate", [
    lambda s: s.update(totalDiscovered=1),
    lambda s: s.update(totalDiscovered=True),
    lambda s: s.update(verifiedHostedFree=1),
    lambda s: s.update(verifiedHostedFree=False),
    lambda s: s.update(zeroPriceCandidates=2),
    lambda s: s.update(extra="unexpected"),
    lambda s: s["models"][0].update(freeEligible=True),
    lambda s: s["models"][0].update(freeEligible=0),
    lambda s: s["models"][0].pop("freeEligible"),
    lambda s: s["models"][0].update(providerId="groq"),
    lambda s: s["models"][0].update(providerModelId=s["models"][1]["providerModelId"]),
    lambda s: s["models"][0].update(discoveredAt="2026-12-04T00:00:00Z"),
    lambda s: s["models"][0].update(accessClass="paid"),
    lambda s: s["models"][0].update(inputModalities=[]),
    lambda s: s["models"][0].update(contextWindow=True),
    lambda s: s["models"][0].update(displayName=""),
    lambda s: s["models"][0].update(evidenceUrl="https://invalid.example"),
    lambda s: s["models"][0].update(verificationStatus="verified"),
    lambda s: s["models"][0].update(extra="unexpected"),
])
def test_rejects_untrusted_snapshot_claims(mutate):
    service = ModelHub({"openrouter": reader(body(mutate=mutate))}, clock=lambda: NOW)
    with pytest.raises(ModelHubError, match="MODEL_HUB_INVALID_SNAPSHOT"):
        asyncio.run(service.query(ModelQuery()))


@pytest.mark.parametrize("value", [
    b"", b"null", b"[]", b'{"models":[],"models":[]}',
    b'{"invalid":NaN}', b"\xff", b"x" * (8 * 1024 * 1024 + 1),
])
def test_rejects_malformed_or_unbounded_snapshot(value):
    service = ModelHub({"openrouter": reader(value)}, clock=lambda: NOW)
    with pytest.raises(ModelHubError, match="MODEL_HUB_INVALID_SNAPSHOT"):
        asyncio.run(service.query(ModelQuery()))


@pytest.mark.parametrize("stamp", ["2026-12-04T00:00:00Z", "2026-12-06T00:00:00Z"])
def test_stale_and_future_snapshots_fail_closed(stamp):
    def mutate(snapshot):
        snapshot["discoveredAt"] = stamp
        for model in snapshot["models"]:
            model["discoveredAt"] = stamp
    service = ModelHub({"openrouter": reader(body(mutate=mutate))}, clock=lambda: NOW)
    with pytest.raises(ModelHubError, match="MODEL_HUB_STALE"):
        asyncio.run(service.query(ModelQuery()))


@pytest.mark.parametrize("provider", ["gemini", "groq"])
def test_direct_provider_may_not_invent_modalities(provider):
    service = ModelHub({provider: reader(body(provider, lambda s: s["models"][0].update(inputModalities=["text"])))}, clock=lambda: NOW)
    with pytest.raises(ModelHubError, match="MODEL_HUB_INVALID_SNAPSHOT"):
        asyncio.run(service.query(ModelQuery()))


def test_fixed_registry_rpc_and_no_retry():
    class Rpc:
        def __init__(self):
            self.calls = []

        async def call(self, name, params):
            self.calls.append((name, params))
            return body()
    rpc = Rpc()
    service = ModelHub({"openrouter": RegistrySnapshotReader(rpc)}, clock=lambda: NOW)
    assert asyncio.run(service.query(ModelQuery())).total_discovered == 3
    assert rpc.calls == [("read_ai_catalog_snapshot", {})]


def test_missing_and_failed_sources_do_not_refresh():
    calls = []

    async def fail():
        calls.append("failed")
        raise RuntimeError("sensitive transport details")
    service = ModelHub({"openrouter": reader(body()), "gemini": fail}, clock=lambda: NOW)
    with pytest.raises(ModelHubError, match="^MODEL_HUB_UNAVAILABLE$"):
        asyncio.run(service.query(ModelQuery()))
    assert calls == ["failed"]
    with pytest.raises(ModelHubError, match="MODEL_HUB_PROVIDER_UNAVAILABLE"):
        asyncio.run(service.query(ModelQuery(provider="groq")))


def test_reader_cancellation_propagates():
    async def cancel():
        raise asyncio.CancelledError()
    service = ModelHub({"openrouter": cancel}, clock=lambda: NOW)
    with pytest.raises(asyncio.CancelledError):
        asyncio.run(service.query(ModelQuery()))


def test_naive_clock_fails_closed():
    service = ModelHub({"openrouter": reader(body())}, clock=lambda: datetime(2026, 12, 5))
    with pytest.raises(ModelHubError, match="MODEL_HUB_UNAVAILABLE"):
        asyncio.run(service.query(ModelQuery()))


def test_empty_snapshot_is_distinct_from_unavailable():
    empty = next(case["expected"] for case in FIXTURE["cases"] if case["name"] == "openrouter-empty")
    service = ModelHub({"openrouter": reader(json.dumps(empty).encode())}, clock=lambda: NOW.astimezone(UTC))
    assert asyncio.run(service.query(ModelQuery())).models == ()

@pytest.mark.parametrize("provider", ["groq", "gemini"])
def test_direct_registry_reader_is_provider_scoped(provider):
    class Rpc:
        async def call(self, name, params):
            assert name == "read_ai_direct_catalog_snapshot"
            assert params == {"p_provider_id": provider}
            return body(provider)
    service = ModelHub({provider: RegistrySnapshotReader(Rpc(), provider)}, clock=lambda: NOW)
    result = asyncio.run(service.query(ModelQuery(provider=provider)))
    assert result.total_discovered == len(SNAPSHOTS[provider]["models"])
    assert result.verified_hosted_free == 0 and not result.inference_enabled
