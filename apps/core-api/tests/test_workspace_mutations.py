"""Workspace mutation parity through the caller's existing RLS/RPC boundary."""

import json
from pathlib import Path

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

F = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/workspace-mutations.json").read_text())
USER, TARGET, WORKSPACE = F["actorId"], F["targetId"], F["workspaceId"]
TOKEN = {"Authorization": "Bearer synthetic-token"}
PATH = "/v1/workspaces/" + WORKSPACE
UNKNOWN = {"detail": "Mutation outcome unknown. Reload before retrying."}


@pytest.fixture(autouse=True)
def configure(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_CORE_WRITES_ENABLED", "true")
    monkeypatch.setenv("PYTHON_WORKSPACE_MUTATIONS_ENABLED", "true")


def api(handler):
    def transport(request):
        assert request.headers["authorization"] == TOKEN["Authorization"]
        assert request.headers["apikey"] == "sb_publishable_fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        return handler(request)
    return TestClient(create_app(httpx.MockTransport(transport)), headers=TOKEN)


@pytest.mark.parametrize("kind", ["personal", "organization"])
def test_workspace_settings_uses_existing_atomic_rpc(kind):
    calls = []

    def handler(request):
        calls.append(request.method)
        if request.url.path == "/rest/v1/workspaces":
            assert request.url.params["id"] == "eq." + WORKSPACE
            return httpx.Response(200, json=[{"id": WORKSPACE, "kind": kind}])
        assert request.url.path == "/rest/v1/rpc/update_workspace_settings"
        payload = {"p_workspace_id": WORKSPACE, "p_workspace_name": F["settings"][kind]["workspaceName"].strip()}
        if kind == "organization":
            payload.update(p_organization_name="New organization", p_organization_slug="new-org")
        assert json.loads(request.content) == payload
        return httpx.Response(200, json=WORKSPACE)

    with api(handler) as client:
        result = client.patch(PATH, json={**F["settings"][kind], "workspaceId": TARGET})
    assert result.status_code == 200 and result.json() == F["settings"]["response"]
    assert calls == ["GET", "POST"]


@pytest.mark.parametrize(("kind", "body", "status"), [
    ("personal", {"workspaceName": "name", "organizationName": None}, 400),
    ("organization", {"workspaceName": "name"}, 400),
    ("personal", {"workspaceName": 3}, 400),
    ("organization", {"workspaceName": "name", "organizationName": "org", "organizationSlug": 5}, 400),
])
def test_settings_validation(kind, body, status):
    def handler(request):
        assert request.method == "GET"
        return httpx.Response(200, json=[{"id": WORKSPACE, "kind": kind}])
    with api(handler) as client:
        assert client.patch(PATH, json=body).status_code == status


@pytest.mark.parametrize(("rows", "status"), [([], 404), ([{"id": TARGET, "kind": "personal"}], 503)])
def test_settings_scope(rows, status):
    with api(lambda request: httpx.Response(200, json=rows) if request.method == "GET" else pytest.fail("unexpected mutation")) as client:
        assert client.patch(PATH, json=F["settings"]["personal"]).status_code == status


@pytest.mark.parametrize(("upstream_status", "code", "status", "message"), [
    (409, "23505", 403, "Organization slug already exists."),
    (403, "42501", 403, "Workspace settings update denied."),
    (500, "unknown", 503, UNKNOWN["detail"]),
])
def test_settings_errors(upstream_status, code, status, message):
    def handler(request):
        if request.method == "GET":
            return httpx.Response(200, json=[{"id": WORKSPACE, "kind": "organization"}])
        return httpx.Response(upstream_status, json={"code": code, "message": "private error"})
    with api(handler) as client:
        result = client.patch(PATH, json=F["settings"]["organization"])
    assert result.status_code == status and result.json() == {"detail": message}


@pytest.mark.parametrize("operation", ["role", "remove"])
def test_member_mutations_preserve_contract_and_scope(operation):
    def handler(request):
        assert request.url.path == "/rest/v1/workspace_members"
        assert request.url.params["workspace_id"] == "eq." + WORKSPACE
        assert request.url.params["user_id"] == "eq." + TARGET
        assert request.headers["prefer"] == "return=representation"
        if operation == "role":
            assert request.method == "PATCH"
            assert json.loads(request.content) == {"role": "viewer"}
            return httpx.Response(200, json=[F["role"]["response"]["member"]])
        assert request.method == "DELETE"
        assert not request.content
        return httpx.Response(200, json=[{"workspace_id": WORKSPACE, "user_id": TARGET}])
    with api(handler) as client:
        result = client.request("PATCH" if operation == "role" else "DELETE", PATH + "/members",
                                json={**F[operation]["request"], "workspaceId": TARGET, "status": "revoked"})
    assert result.status_code == 200 and result.json() == F[operation]["response"]


@pytest.mark.parametrize(("method", "body", "status"), [
    ("PATCH", {"userId": TARGET, "role": "owner"}, 400),
    ("PATCH", {"userId": TARGET, "role": ["admin"]}, 400),
    ("PATCH", {"userId": 3, "role": "viewer"}, 400),
    ("DELETE", {}, 400),
    ("DELETE", {"userId": "../profile"}, 403),
])
def test_invalid_member_mutation_never_reaches_data_api(method, body, status):
    with api(lambda _: pytest.fail("unexpected write")) as client:
        assert client.request(method, PATH + "/members", json=body).status_code == status


@pytest.mark.parametrize("operation", ["role", "remove"])
def test_rls_filtered_mutation_is_denial(operation):
    with api(lambda _: httpx.Response(200, json=[])) as client:
        result = client.request("PATCH" if operation == "role" else "DELETE", PATH + "/members", json=F[operation]["request"])
    assert result.status_code == 403


@pytest.mark.parametrize(("operation", "row"), [
    ("role", dict(F["role"]["response"]["member"], workspace_id=TARGET)),
    ("role", dict(F["role"]["response"]["member"], user_id=USER)),
    ("role", dict(F["role"]["response"]["member"], role="admin")),
    ("remove", {"workspace_id": WORKSPACE, "user_id": USER}),
])
def test_wrong_mutation_receipt_is_ambiguous(operation, row):
    with api(lambda _: httpx.Response(200, json=[row])) as client:
        result = client.request("PATCH" if operation == "role" else "DELETE", PATH + "/members", json=F[operation]["request"])
    assert result.status_code == 503 and result.json() == UNKNOWN


def test_transport_timeout_never_retries():
    calls = []

    def handler(request):
        calls.append(request.url.path)
        raise httpx.ReadTimeout("private transport details", request=request)

    with api(handler) as client:
        result = client.request("DELETE", PATH + "/members", json=F["remove"]["request"])
    assert result.status_code == 503 and result.json() == UNKNOWN
    assert calls == ["/rest/v1/workspace_members"]


@pytest.mark.parametrize("flag", ["PYTHON_CORE_WRITES_ENABLED", "PYTHON_WORKSPACE_MUTATIONS_ENABLED"])
def test_both_write_flags_required(monkeypatch, flag):
    monkeypatch.setenv(flag, "false")
    with api(lambda _: pytest.fail("disabled write")) as client:
        assert client.patch(PATH, json=F["settings"]["personal"]).status_code == 503


def test_invalid_token_never_mutates():
    def deny(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(401)
    with TestClient(create_app(httpx.MockTransport(deny)), headers=TOKEN) as client:
        assert client.patch(PATH, json=F["settings"]["personal"]).status_code == 401
