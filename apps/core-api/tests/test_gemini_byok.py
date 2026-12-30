import json
from datetime import UTC, datetime
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

import gemini_byok
from main import create_app

USER, WORKSPACE = uuid4(), uuid4()
STAMP = datetime.now(UTC).isoformat()
KEY = "synthetic-gemini-user-key"
URL = f"/v1/workspaces/{WORKSPACE}/gemini-connection"
HEADERS = {"Authorization": "Bearer synthetic-user-token"}
EMPTY = {"state": "disconnected", "revision": 0, "model_id": None, "updated_at": None,
         "verified_until": None, "inference_enabled": False}
PENDING = {**EMPTY, "state": "pending_verification", "revision": 1, "model_id": "models/fixture", "updated_at": STAMP}


@pytest.fixture
def api(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_GEMINI_BYOK_ENABLED", "true")
    monkeypatch.setenv("AI_GEMINI_MODEL_ID", "models/fixture")
    calls = []
    auth = []

    def handler(request):
        auth.append(request.url.path)
        assert request.url.path == "/auth/v1/user"
        assert request.headers["authorization"] == HEADERS["Authorization"]
        return httpx.Response(200, json={"id": str(USER)})

    async def query(user, workspace, action, revision, model, key):
        calls.append((user, workspace, action, revision, model, key))
        return json.dumps(PENDING if action == "save" else EMPTY)

    monkeypatch.setattr(gemini_byok, "_query", query)
    with TestClient(create_app(httpx.MockTransport(handler)), headers=HEADERS) as client:
        yield client, calls, auth


def test_connection_status_and_key_entry(api):
    client, calls, auth = api
    assert client.get(URL).json() == EMPTY
    response = client.put(URL, json={"revision": 0, "api_key": KEY})
    assert response.status_code == 200 and response.json() == PENDING
    assert response.headers["cache-control"] == "no-store"
    assert calls[1][:5] == (USER, WORKSPACE, "save", 0, "models/fixture")
    assert calls[1][5].get_secret_value() == KEY and KEY not in repr(calls)
    assert KEY not in response.text and len(auth) == 2


@pytest.mark.parametrize("body", [{"revision": 0, "api_key": "short"}, {"revision": True, "api_key": KEY},
    {"revision": 0, "api_key": KEY, "user_id": "forged"}, {"revision": 0, "api_key": KEY + "\n"},
    {"revision": -1, "api_key": KEY}, {"revision": 0, "api_key": "x" * 4097},
    {"revision": 0, "api_key": KEY, "model_id": "models/other"}])
def test_bad_input_never_reaches_writer(api, body):
    client, calls, _ = api
    response = client.put(URL, json=body)
    assert response.status_code == 400 and KEY not in response.text
    assert not calls


def test_duplicate_and_oversized_body(api):
    client, calls, _ = api
    assert client.put(URL, content='{"revision":0,"revision":1,"api_key":"'+KEY+'"}',
        headers={"Content-Type": "application/json"}).status_code == 400
    assert client.put(URL, content="x" * 8193, headers={"Content-Type": "application/json"}).status_code == 413
    assert not calls


def test_disabled_and_unauthenticated(api, monkeypatch):
    client, calls, auth = api
    monkeypatch.setenv("PYTHON_GEMINI_BYOK_ENABLED", "false")
    # Saving and verification are disabled. Status and revocation stay available.
    assert client.put(URL, json={"revision": 0, "api_key": KEY}).status_code == 404
    assert client.post(URL, json={"revision": 0}).status_code == 404
    assert not calls and not auth
    assert client.get(URL).json() == EMPTY
    assert len(calls) == 1 and calls[0][2] == "get"
    calls.clear()
    auth.clear()
    monkeypatch.setenv("PYTHON_GEMINI_BYOK_ENABLED", "true")
    assert client.get(URL, headers={"Authorization": ""}).status_code == 401
    assert not calls and not auth


def test_no_model_configuration_prevents_key_save(api, monkeypatch):
    client, calls, _ = api
    monkeypatch.delenv("AI_GEMINI_MODEL_ID")
    assert client.put(URL, json={"revision": 0, "api_key": KEY}).status_code == 503
    assert not calls


def test_writer_denial_and_errors_are_sanitized(api, monkeypatch):
    client, _, _ = api

    async def deny(*args):
        return None

    monkeypatch.setattr(gemini_byok, "_query", deny)
    assert client.get(URL).status_code == 403

    async def fail(*args):
        raise RuntimeError(KEY)

    monkeypatch.setattr(gemini_byok, "_query", fail)
    response = client.put(URL, json={"revision": 0, "api_key": KEY})
    assert response.status_code == 503 and KEY not in response.text


@pytest.mark.parametrize("status", [{**PENDING, "secret": KEY}, {**PENDING, "inference_enabled": True},
    {**PENDING, "model_id": "models/other"}, {**PENDING, "revision": 2}, {**PENDING, "updated_at": "invalid"}])
def test_unexpected_writer_response_fails_closed(api, monkeypatch, status):
    client, _, _ = api

    async def wrong(*args):
        return status

    monkeypatch.setattr(gemini_byok, "_query", wrong)
    response = client.put(URL, json={"revision": 0, "api_key": KEY})
    assert response.status_code == 503 and KEY not in response.text


def test_disconnect_passes_no_key(api, monkeypatch):
    client, calls, _ = api
    response = client.request("DELETE", URL, json={"revision": 0})
    assert response.status_code == 200 and response.json() == EMPTY
    assert calls == [(USER, WORKSPACE, "disconnect", 0, None, None)]


@pytest.mark.parametrize("dsn", ["postgresql://postgres:pw@db.test/postgres",
    "postgresql://thinkframe_runtime_login:pw@db.test/postgres",
    "postgresql://thinkframe_byok_login:pw@db.test/postgres?sslmode=disable"])
def test_no_privileged_or_unsafe_connection(dsn):
    with pytest.raises(ValueError):
        gemini_byok.connection_options(dsn)


def test_dedicated_tls_connection():
    result = gemini_byok.connection_options("postgresql://thinkframe_byok_login:synthetic@db.test/postgres")
    assert result["ssl"] == "verify-full" and result["statement_cache_size"] == 0
