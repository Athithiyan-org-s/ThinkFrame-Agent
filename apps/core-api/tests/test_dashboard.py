"""Dashboard domain tests exercise real query helpers through injected HTTP."""

import asyncio
import json
from pathlib import Path
from uuid import UUID

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from main import create_app
from dashboard import read_dashboard_summary

USER = UUID("11111111-1111-4111-8111-111111111111")
WORKSPACE = UUID("22222222-2222-4222-8222-222222222222")
ORG = UUID("33333333-3333-4333-8333-333333333333")
FOREIGN = UUID("44444444-4444-4444-8444-444444444444")
HEADERS = {"apikey": "sb_publishable_fixture", "Authorization": "Bearer synthetic-dashboard"}
STAMP = "2026-12-06T00:00:00Z"
WORKSPACE_ROW = {
    "id": str(WORKSPACE), "name": "Test workspace", "kind": "organization",
    "organization_id": str(ORG), "created_at": STAMP,
}
ORG_ROW = {"id": str(ORG), "name": "Test organization", "slug": "test-org"}


def execute(*, selected=WORKSPACE, roles=("owner", "owner"), count="0-0/2",
            event_rows=None, count_rows=None, absent=False, null_relation=False, api=False, query=None):
    calls = []
    membership_roles = iter(roles)

    def upstream(request):
        assert request.headers["apikey"] == HEADERS["apikey"]
        assert request.headers["authorization"] == HEADERS["Authorization"]
        p = request.url.params
        path = request.url.path
        calls.append(path)
        if path == "/auth/v1/user":
            return httpx.Response(200, json={"id": str(USER)})
        if path == "/rest/v1/workspace_members" and p.get("order") == "workspace_id.asc":
            assert p["user_id"] == f"eq.{USER}"
            assert p["status"] == "eq.active"
            role = next(membership_roles)
            rows = [] if absent else [{
                "workspace_id": str(WORKSPACE), "user_id": str(USER), "role": role,
                "status": "active", "workspaces": None if null_relation else WORKSPACE_ROW,
            }]
            return httpx.Response(200, json=rows, headers={"Content-Range": "*/0" if not rows else "0-0/1"})
        if path == "/rest/v1/workspaces":
            assert p["id"] == f"eq.{WORKSPACE}"
            return httpx.Response(200, json=[{
                **WORKSPACE_ROW, "created_by": str(USER), "updated_at": STAMP,
            }])
        if path == "/rest/v1/organizations":
            assert p["id"] == f"eq.{ORG}"
            return httpx.Response(200, json=[ORG_ROW])
        if path == "/rest/v1/workspace_members":
            assert p["workspace_id"] == f"eq.{WORKSPACE}"
            assert p["status"] == "eq.active"
            if p["select"] == "workspace_id,status":
                assert request.headers["prefer"] == "count=exact"
                assert p["limit"] == "1"
                rows = [{"workspace_id": str(WORKSPACE), "status": "active"}] if count_rows is None else count_rows
                return httpx.Response(200, json=rows, headers={"Content-Range": count})
            assert p["user_id"] == f"eq.{USER}"
            return httpx.Response(200, json=[{
                "workspace_id": str(WORKSPACE), "user_id": str(USER),
                "status": "active", "role": roles[0],
            }])
        assert path == "/rest/v1/audit_events"
        assert p["workspace_id"] == f"eq.{WORKSPACE}"
        assert p["limit"] == "11"
        assert p["select"] == "id,actor_user_id,workspace_id,event_type,created_at"
        return httpx.Response(200, json=[] if event_rows is None else event_rows)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(upstream)) as client:
            return await read_dashboard_summary(client, HEADERS, USER, selected)

    if api:
        with TestClient(create_app(httpx.MockTransport(upstream)), headers={"Authorization": HEADERS["Authorization"]}) as client:
            params = query if query is not None else ({"workspace_id": str(selected)} if selected else {})
            return client.get("/v1/dashboard/summary", params=params), calls
    return asyncio.run(run()).model_dump(mode="json"), calls


def test_owner_summary_has_exact_count_and_known_empty_activity():
    summary, calls = execute()
    assert summary == {
        "visible_workspace_count": 1,
        "workspace": {"id": str(WORKSPACE), "name": "Test workspace", "kind": "organization", "role": "owner"},
        "organization": ORG_ROW,
        "active_member_count": 2,
        "recent_activity": {"events": [], "next_cursor": None},
    }
    assert len(calls) == 10


@pytest.mark.parametrize("role", ["viewer", "member", "manager"])
def test_non_admin_never_reads_member_counts_or_audit(role):
    summary, calls = execute(roles=(role, role))
    assert summary["workspace"]["role"] == role
    assert summary["active_member_count"] is None
    assert summary["recent_activity"] is None
    assert calls == [
        "/rest/v1/workspace_members", "/rest/v1/workspaces",
        "/rest/v1/organizations", "/rest/v1/workspace_members",
    ]


@pytest.mark.parametrize("flags", [{"absent": True}, {"null_relation": True}])
def test_empty_visible_workspaces(flags):
    summary, calls = execute(selected=None, **flags)
    assert summary == {
        "visible_workspace_count": 0, "workspace": None, "organization": None,
        "active_member_count": None, "recent_activity": None,
    }
    assert calls == ["/rest/v1/workspace_members"]


def test_no_selection_does_not_choose_workspace():
    summary, calls = execute(selected=None)
    assert summary["visible_workspace_count"] == 1
    assert summary["workspace"] is None
    assert len(calls) == 1


@pytest.mark.parametrize("flags", [{"selected": FOREIGN}, {"absent": True}, {"null_relation": True}])
def test_foreign_or_hidden_selection_denied(flags):
    with pytest.raises(HTTPException) as failure:
        execute(**flags)
    assert failure.value.status_code == 404


def test_stale_admin_membership_is_denied_before_return():
    with pytest.raises(HTTPException) as failure:
        execute(roles=("owner", "viewer"))
    assert failure.value.status_code == 403


@pytest.mark.parametrize("count", ["0-0/*", "*/0", "0-0/0", "0-0/9007199254740992", "missing"])
def test_unknown_or_impossible_count_is_not_zero(count):
    with pytest.raises(ValueError, match="Invalid active member count"):
        execute(count=count)


def test_foreign_member_count_row_is_rejected():
    with pytest.raises(ValueError, match="Invalid active member count"):
        execute(count_rows=[{"workspace_id": str(FOREIGN), "status": "active"}])


def test_foreign_activity_is_rejected():
    with pytest.raises(ValueError, match="Invalid activity scope"):
        execute(event_rows=[{
            "id": str(ORG), "actor_user_id": str(USER), "workspace_id": str(FOREIGN),
            "event_type": "workspace.settings.updated", "created_at": STAMP,
        }])

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/dashboard-summary.json").read_text())


@pytest.fixture
def enable_dashboard(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", HEADERS["apikey"])
    monkeypatch.setenv("PYTHON_DASHBOARD_READS_ENABLED", "true")


@pytest.mark.parametrize("case,options", [
    ("owner", {}),
    ("member", {"roles": ("member", "member")}),
    ("empty", {"selected": None, "absent": True}),
])
def test_private_dashboard_shared_contract(enable_dashboard, case, options):
    response, calls = execute(api=True, **options)
    assert response.status_code == 200
    assert response.json() == FIXTURE[case]
    assert response.headers["cache-control"] == "no-store"
    assert calls[0] == "/auth/v1/user"


@pytest.mark.parametrize("options,status", [
    ({"selected": FOREIGN}, 404),
    ({"roles": ("owner", "viewer")}, 403),
    ({"count": "0-0/*"}, 502),
    ({"query": {"workspace_id": "invalid"}}, 400),
    ({"query": {"user_id": str(FOREIGN)}}, 400),
    ({"query": [("workspace_id", str(WORKSPACE)), ("workspace_id", str(FOREIGN))]}, 400),
])
def test_private_dashboard_rejects_invalid_scope(enable_dashboard, options, status):
    response, _ = execute(api=True, **options)
    assert response.status_code == status


def test_dashboard_disabled_and_missing_or_invalid_auth(enable_dashboard, monkeypatch):
    def upstream(request):
        assert request.url.path == "/auth/v1/user"
        return httpx.Response(401)

    with TestClient(create_app(httpx.MockTransport(upstream))) as client:
        assert client.get("/v1/dashboard/summary").status_code == 401
        assert client.get("/v1/dashboard/summary", headers={"Authorization": "Bearer invalid"}).status_code == 401
        monkeypatch.setenv("PYTHON_DASHBOARD_READS_ENABLED", "false")
        assert client.get("/v1/dashboard/summary", headers={"Authorization": HEADERS["Authorization"]}).status_code == 404
