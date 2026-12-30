import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

USER = "11111111-1111-4111-8111-111111111111"
OTHER = "22222222-2222-4222-8222-222222222222"
PROFILE = {"user_id": USER, "display_name": "Test", "avatar_path": None, "preferences": {}, "updated_at": "2026-01-01T00:00:00Z"}
AUTH = {"Authorization": "Bearer user-token"}


@pytest.fixture(autouse=True)
def config(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_test")


def api(handler):
    return TestClient(create_app(httpx.MockTransport(handler)))


def test_health():
    result = api(lambda _: pytest.fail("unexpected upstream request")).get("/health")
    assert result.json() == {"status": "healthy", "service": "python-core"}
    assert result.headers["cache-control"] == "no-store"


@pytest.mark.parametrize("header", [{}, {"Authorization": "Basic x"}, {"Authorization": "Bearer"}])
def test_no_auth(header):
    assert api(lambda _: pytest.fail("unexpected upstream request")).get("/v1/profile", headers=header).status_code == 401


@pytest.mark.parametrize("status", [400, 401, 403, 429, 500, 302])
def test_auth_rejection(status):
    def handler(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(status, json={"secret": "do not leak"})
    response = api(handler).get("/v1/profile", headers=AUTH)
    assert response.status_code == (401 if status in (400, 401, 403) else 503)
    assert "do not leak" not in response.text


def test_anonymous_user_denied():
    def handler(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(200, json={"id": USER, "is_anonymous": True})
    assert api(handler).get("/v1/profile", headers=AUTH).status_code == 401


@pytest.mark.parametrize("rows,status", [([PROFILE], 200), ([], 200), ([dict(PROFILE, user_id=OTHER)], 502), ([PROFILE, PROFILE], 502), ([{}], 502)])
def test_profile_scope_and_contract(rows, status):
    calls = []
    def handler(request):
        calls.append(request.url.path)
        assert request.headers["apikey"] == "sb_publishable_test"
        assert request.headers["authorization"] == "Bearer user-token"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        assert request.url.path == "/rest/v1/profiles"
        assert request.url.params["user_id"] == f"eq.{USER}"
        return httpx.Response(200, json=rows)
    response = api(handler).get("/v1/profile", headers=AUTH, params={"user_id": OTHER})
    assert calls == ["/auth/v1/user", "/rest/v1/profiles"]
    assert response.status_code == status
    assert response.headers["cache-control"] == "no-store"
    if status == 200:
        assert response.json() == {"profile": rows[0] if rows else None}
    else:
        assert OTHER not in response.text


def test_configuration_and_readiness(monkeypatch):
    client = api(lambda _: httpx.Response(200))
    assert client.get("/ready").status_code == 200
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_secret_test")
    assert client.get("/ready").status_code == 503
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_test")
    monkeypatch.setenv("SUPABASE_URL", "http://example.com")
    assert client.get("/ready").status_code == 503


def test_timeout():
    def handler(request):
        raise httpx.ReadTimeout("sensitive detail", request=request)
    response = api(handler).get("/v1/profile", headers=AUTH)
    assert response.status_code == 502
    assert "sensitive detail" not in response.text
    assert api(handler).get("/ready").status_code == 503

@pytest.mark.parametrize("path", ["/v1/profile", "/v1/workspaces"])
def test_invalid_identity_shape(path):
    def handler(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(200, json={"id": 123})
    assert api(handler).get(path, headers=AUTH).status_code == 502


def test_workspace_endpoint_authenticates_before_reading():
    calls = []
    def handler(request):
        calls.append(request.url.path)
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        assert request.url.params["user_id"] == f"eq.{USER}"
        return httpx.Response(200, json=[], headers={"Content-Range": "*/0"})
    client = api(handler)
    assert client.get("/v1/workspaces").status_code == 401
    assert not calls
    response = client.get("/v1/workspaces", headers=AUTH, params={"user_id": OTHER})
    assert response.status_code == 200
    assert response.json() == {"workspaces": []}
    assert calls == ["/auth/v1/user", "/rest/v1/workspace_members"]


def test_workspace_endpoint_rejects_bad_token_without_data_access():
    def handler(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(401)
    response = api(handler).get("/v1/workspaces", headers=AUTH)
    assert response.status_code == 401
    assert response.headers["cache-control"] == "no-store"


def test_version_is_offline_and_responses_have_unique_trace_ids():
    from uuid import UUID

    client = api(lambda _: pytest.fail("unexpected upstream request"))
    version = client.get("/api/v1/version")
    denied = client.get("/v1/profile")
    assert version.json() == {"version": "1"}
    assert denied.status_code == 401
    assert UUID(version.headers["x-request-id"]) != UUID(denied.headers["x-request-id"])
