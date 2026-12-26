"""Shared workspace read contracts and caller-scoped authorization."""

import json
from pathlib import Path

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/workspace-reads.json").read_text())
USER = FIXTURE["userId"]
WORKSPACE = FIXTURE["organization"]["workspace"]["id"]
HEADERS = {"Authorization": "Bearer synthetic-user-token"}
ORG_PATH = "/v1/workspaces/" + WORKSPACE


@pytest.fixture(autouse=True)
def configure(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_WORKSPACE_READS_ENABLED", "true")


def core(handler):
    def transport(request):
        assert request.headers["authorization"] == HEADERS["Authorization"]
        assert request.headers["apikey"] == "sb_publishable_fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        return handler(request)
    return TestClient(create_app(httpx.MockTransport(transport)), headers=HEADERS)


@pytest.mark.parametrize("kind", ["personal", "organization"])
def test_detail_contract(kind):
    expected = FIXTURE[kind]
    workspace = expected["workspace"]

    def handler(request):
        if request.url.path == "/rest/v1/workspaces":
            assert request.url.params["id"] == "eq." + workspace["id"]
            return httpx.Response(200, json=[workspace])
        assert kind == "organization" and request.url.path == "/rest/v1/organizations"
        assert request.url.params["id"] == "eq." + workspace["organization_id"]
        return httpx.Response(200, json=[expected["organization"]])

    with core(handler) as client:
        response = client.get("/v1/workspaces/" + workspace["id"])
    assert response.status_code == 200 and response.json() == expected


@pytest.mark.parametrize(("kind", "rows", "status"), [
    ("missing", [], 404),
    ("foreign", [FIXTURE["personal"]["workspace"]], 502),
    ("duplicate", [FIXTURE["organization"]["workspace"]] * 2, 502),
    ("malformed", [{"id": WORKSPACE}], 502),
])
def test_detail_rejects_unavailable_or_invalid_rows(kind, rows, status):
    def handler(request):
        assert request.url.path == "/rest/v1/workspaces", kind
        return httpx.Response(200, json=rows)
    with core(handler) as client:
        response = client.get(ORG_PATH)
    assert response.status_code == status


@pytest.mark.parametrize(("rows", "upstream_status", "status"), [
    ([], 200, 404),
    ([], 500, 500),
    ([dict(FIXTURE["organization"]["organization"], id=FIXTURE["personal"]["workspace"]["id"])], 200, 502),
])
def test_organization_visibility(rows, upstream_status, status):
    def handler(request):
        if request.url.path == "/rest/v1/workspaces":
            return httpx.Response(200, json=[FIXTURE["organization"]["workspace"]])
        return httpx.Response(upstream_status, json=rows)
    with core(handler) as client:
        assert client.get(ORG_PATH).status_code == status


def membership_handler(role="owner", status="active", rows=None, count=None):
    members = FIXTURE["members"]["members"]
    scoped = [{"workspace_id": WORKSPACE, **row} for row in members] if rows is None else rows

    def handler(request):
        assert request.url.path == "/rest/v1/workspace_members"
        assert request.url.params["workspace_id"] == "eq." + WORKSPACE
        if "user_id" in request.url.params:
            assert request.url.params["user_id"] == "eq." + USER
            assert request.url.params["status"] == "eq.active"
            return httpx.Response(200, json=[{"workspace_id": WORKSPACE, "user_id": USER, "role": role, "status": status}])
        assert role in ("owner", "admin") and status == "active"
        assert request.headers["prefer"] == "count=exact"
        return httpx.Response(200, json=scoped, headers={"Content-Range": count or f"0-{len(scoped)-1}/{len(scoped)}"})
    return handler


def test_member_contract():
    with core(membership_handler()) as client:
        response = client.get(ORG_PATH + "/members")
    assert response.status_code == 200 and response.json() == FIXTURE["members"]


@pytest.mark.parametrize(("role", "status"), [("viewer", "active"), ("member", "active"), ("manager", "active"), ("owner", "suspended")])
def test_member_role_denial(role, status):
    with core(membership_handler(role=role, status=status)) as client:
        assert client.get(ORG_PATH + "/members").status_code == 403


@pytest.mark.parametrize(("rows", "count", "status"), [
    ([{"workspace_id": WORKSPACE, **FIXTURE["members"]["members"][0]}], "0-0/2", 502),
    ([{"workspace_id": FIXTURE["personal"]["workspace"]["id"], **FIXTURE["members"]["members"][0]}], "0-0/1", 502),
    ([{"workspace_id": WORKSPACE, **FIXTURE["members"]["members"][0]}] * 2, "0-1/2", 502),
    ([{"workspace_id": WORKSPACE, **FIXTURE["members"]["members"][1]}], "0-0/1", 403),
])
def test_member_scope_and_revocation(rows, count, status):
    with core(membership_handler(rows=rows, count=count)) as client:
        assert client.get(ORG_PATH + "/members").status_code == status


@pytest.mark.parametrize(("suffix", "bad_status"), [("", 404), ("/members", 403)])
def test_disabled_auth_and_invalid_id(monkeypatch, suffix, bad_status):
    with TestClient(create_app(httpx.MockTransport(lambda _: pytest.fail("Unexpected upstream call")))) as client:
        assert client.get(ORG_PATH + suffix).status_code == 401
        monkeypatch.setenv("PYTHON_WORKSPACE_READS_ENABLED", "false")
        assert client.get(ORG_PATH + suffix, headers=HEADERS).status_code == 404
    monkeypatch.setenv("PYTHON_WORKSPACE_READS_ENABLED", "true")
    with core(lambda _: pytest.fail("Unexpected Data API call")) as client:
        assert client.get("/v1/workspaces/invalid" + suffix).status_code == bad_status
