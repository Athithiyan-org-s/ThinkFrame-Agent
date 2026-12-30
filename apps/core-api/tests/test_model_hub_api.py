import copy
import json
from datetime import UTC, datetime, timedelta
from pathlib import Path
from uuid import UUID

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/model-hub.json").read_text())
USER = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
WORKSPACE = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
HEADERS = {"Authorization": "Bearer synthetic-caller-token"}


@pytest.fixture
def setup(monkeypatch):
    monkeypatch.setenv("PYTHON_MODEL_HUB_ENABLED", "true")
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    stamp = datetime.now(UTC).isoformat()
    snapshots = {"openrouter": copy.deepcopy(FIXTURE["snapshot"]), "groq": copy.deepcopy(FIXTURE["direct"])}
    for snapshot in snapshots.values():
        snapshot["discoveredAt"] = stamp
        for row in snapshot["models"]:
            row["discoveredAt"] = stamp
    state = {"confirmed": True, "member": True, "denied": False}
    calls = []

    def upstream(request):
        assert request.headers["authorization"] == HEADERS["Authorization"]
        assert request.headers["apikey"] == "sb_publishable_fixture"
        calls.append(request.url.path)
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER, "email_confirmed_at": stamp if state["confirmed"] else None})
        if request.url.path == "/rest/v1/workspace_members":
            assert request.url.params["user_id"] == "eq." + USER
            assert request.url.params["status"] == "eq.active"
            return httpx.Response(200, json=[{"workspace_id": WORKSPACE}] if state["member"] else [])
        assert request.url.path == "/rest/v1/rpc/read_model_hub_snapshot"
        assert request.method == "POST"
        if state["denied"]:
            return httpx.Response(403, json={"message": "private"})
        params = json.loads(request.content)
        assert set(params) == {"p_provider_id"}
        return httpx.Response(200, json=snapshots.get(params["p_provider_id"]))

    with TestClient(create_app(httpx.MockTransport(upstream))) as client:
        yield client, snapshots, stamp, state, calls


def test_catalog_fixture_and_private_detail(setup):
    client, _, stamp, _, _ = setup
    page = client.get("/v1/models", headers=HEADERS)
    expected = copy.deepcopy(FIXTURE["page"])
    expected["discoveredAt"] = stamp
    expected["models"][0]["discoveredAt"] = stamp
    assert page.status_code == 200
    assert page.json() == expected
    assert page.headers["cache-control"] == "no-store"
    detail = client.get("/v1/models/detail", headers=HEADERS,
                        params={"provider": "openrouter", "model_id": "fixture/hub-alpha:free"})
    assert detail.status_code == 200
    expected_detail = copy.deepcopy(FIXTURE["detail"])
    expected_detail["metadata"]["discoveredAt"] = stamp
    assert detail.json() == expected_detail


def test_search_filters_and_page(setup):
    client, _, _, _, _ = setup
    base = {"candidates_only": "false", "limit": 1, "input_modality": "text"}
    first = client.get("/v1/models", headers=HEADERS, params=base).json()
    assert first["matching"] == 2 and first["nextOffset"] == 1
    second = client.get("/v1/models", headers=HEADERS, params={**base, "offset": 1}).json()
    assert second["models"][0]["providerModelId"] != first["models"][0]["providerModelId"]
    assert second["nextOffset"] is None
    result = client.get("/v1/models", headers=HEADERS, params={**base, "search": "BETA"}).json()
    assert result["matching"] == 1 and result["models"][0]["accessClass"] == "paid"
    direct = client.get("/v1/models", headers=HEADERS,
                        params={"provider": "groq", "candidates_only": "false"}).json()
    assert direct["models"][0]["reportedMethods"] == [] and direct["availability"] == "unknown"
    empty = client.get("/v1/models", headers=HEADERS,
                       params={"provider": "groq", "candidates_only": "false", "input_modality": "text"}).json()
    assert empty["matching"] == 0 and not empty["models"]


def test_disabled_auth_membership_and_race(setup, monkeypatch):
    client, _, _, state, calls = setup
    monkeypatch.setenv("PYTHON_MODEL_HUB_ENABLED", "false")
    assert client.get("/v1/models", headers=HEADERS).status_code == 404
    monkeypatch.setenv("PYTHON_MODEL_HUB_ENABLED", "true")
    assert client.get("/v1/models").status_code == 401
    state["confirmed"] = False
    assert client.get("/v1/models", headers=HEADERS).status_code == 401
    state["confirmed"] = True
    state["member"] = False
    assert client.get("/v1/models", headers=HEADERS).status_code == 403
    assert "/rest/v1/rpc/read_model_hub_snapshot" not in calls
    state["member"] = True
    state["denied"] = True
    denied = client.get("/v1/models", headers=HEADERS)
    assert denied.status_code == 403
    assert "private" not in denied.text


def test_stale_missing_invalid_and_unknown_parameters(setup):
    client, snapshots, _, _, _ = setup
    assert client.get("/v1/models?offset=0&offset=1", headers=HEADERS).status_code == 400
    assert client.get("/v1/models?user_id=" + str(UUID(USER)), headers=HEADERS).status_code == 400
    assert client.get("/v1/models?provider=gemini", headers=HEADERS).status_code == 503
    missing = client.get("/v1/models/detail", headers=HEADERS,
                         params={"provider": "openrouter", "model_id": "missing"})
    assert missing.status_code == 404
    stale = (datetime.now(UTC) - timedelta(minutes=16)).isoformat()
    snapshots["openrouter"]["discoveredAt"] = stale
    for row in snapshots["openrouter"]["models"]:
        row["discoveredAt"] = stale
    assert client.get("/v1/models", headers=HEADERS).status_code == 503
