"""Organization activity never widens the caller's workspace audit scope."""

import json
from pathlib import Path

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/organization-activity.json").read_text())
USER = FIXTURE["user_id"]
ORG = FIXTURE["organization_id"]
FOREIGN_ORG = FIXTURE["foreign_organization_id"]
A, B = FIXTURE["admin_workspaces"]
C = FIXTURE["member_workspace"]
D = FIXTURE["foreign_workspace"]
EVENTS = FIXTURE["events"]
START = FIXTURE["from_created_at"]
END = FIXTURE["to_created_at"]
PATH = f"/v1/organizations/{ORG}/activity"
HEADERS = {"Authorization": "Bearer synthetic-organization-activity"}


@pytest.fixture(autouse=True)
def enable(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_ORG_ACTIVITY_READS_ENABLED", "true")


def memberships(roles=("owner", "admin", "member", "owner")):
    return [{
        "user_id": USER, "workspace_id": workspace, "status": "active", "role": role,
        "workspaces": {"id": workspace, "name": "Synthetic", "kind": "organization",
                       "organization_id": org, "created_at": START},
    } for workspace, org, role in zip((A, B, C, D), (ORG, ORG, ORG, FOREIGN_ORG), roles)]


def request(*, rows=None, initial=None, final=None, params=None, scope=(A, B), org_row=None,
            path=PATH, raw_params=None):
    calls = []
    lists = iter([initial if initial is not None else memberships(),
                  final if final is not None else memberships()])

    def transport(req):
        calls.append(req.url.path)
        assert req.headers["apikey"] == "sb_publishable_fixture"
        assert req.headers["authorization"] == HEADERS["Authorization"]
        q = req.url.params
        if req.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        if req.url.path == "/rest/v1/workspace_members":
            assert q["user_id"] == f"eq.{USER}"
            assert q["status"] == "eq.active"
            items = next(lists)
            return httpx.Response(200, json=items, headers={"Content-Range": f"0-{len(items)-1}/{len(items)}" if items else "*/0"})
        if req.url.path == "/rest/v1/organizations":
            assert q["id"] == f"eq.{ORG}" and q["select"] == "id"
            return httpx.Response(200, json=[{"id": ORG}] if org_row is None else org_row)
        assert req.url.path == "/rest/v1/audit_events"
        assert q["workspace_id"] == "in.(" + ",".join(sorted(scope)) + ")"
        assert q["select"] == "id,actor_user_id,workspace_id,event_type,created_at"
        assert q["order"] == "created_at.desc,id.desc"
        assert q["and"] == f"(created_at.gte.{START},created_at.lt.{END})"
        if params and "category" in params:
            assert q["event_type"] == f"like.{params['category']}.*"
        if params and "before_id" in params:
            time = params["before_created_at"]
            identifier = params["before_id"]
            assert q["or"] == f"(created_at.lt.{time},and(created_at.eq.{time},id.lt.{identifier}))"
        assert int(q["limit"]) == int((params or {}).get("limit", 25)) + 1
        return httpx.Response(200, json=EVENTS if rows is None else rows)

    query = raw_params if raw_params is not None else {
        "from_created_at": START, "to_created_at": END, **(params or {}),
    }
    with TestClient(create_app(httpx.MockTransport(transport)), headers=HEADERS) as client:
        return client.get(path, params=query), calls


def test_multi_workspace_scope_and_stable_tie_break():
    response, calls = request(params={"limit": 2, "category": "workspace"})
    assert response.status_code == 200
    assert response.json() == {"events": EVENTS[:2], "next_cursor": {
        "created_at": EVENTS[1]["created_at"], "id": EVENTS[1]["id"],
    }}
    assert calls == ["/auth/v1/user", "/rest/v1/workspace_members", "/rest/v1/organizations",
                     "/rest/v1/audit_events", "/rest/v1/workspace_members"]


def test_next_page_and_explicit_workspace():
    response, _ = request(rows=EVENTS[2:], params={
        "limit": 2, "before_created_at": EVENTS[1]["created_at"], "before_id": EVENTS[1]["id"],
    })
    assert response.json() == {"events": EVENTS[2:], "next_cursor": None}
    response, _ = request(rows=[EVENTS[0], EVENTS[2]], params={"workspace_id": B}, scope=(B,))
    assert response.status_code == 200
    assert response.json()["events"] == [EVENTS[0], EVENTS[2]]


@pytest.mark.parametrize("selected", [C, D])
def test_member_or_foreign_workspace_denied(selected):
    response, calls = request(params={"workspace_id": selected})
    assert response.status_code == 403
    assert "/rest/v1/audit_events" not in calls


def test_no_admin_scope_denied():
    response, calls = request(initial=memberships(("member", "viewer", "manager", "owner")))
    assert response.status_code == 403
    assert "/rest/v1/audit_events" not in calls


def test_stale_admin_scope_denied_after_query():
    response, _ = request(final=memberships(("owner", "viewer", "member", "owner")))
    assert response.status_code == 403


@pytest.mark.parametrize("rows", [
    [dict(EVENTS[0], workspace_id=C)], [dict(EVENTS[0], workspace_id=D)],
    [dict(EVENTS[0], metadata={"email": "synthetic@example.test"})],
    [dict(EVENTS[0], created_at="2026-12-07T00:00:00+00:00")],
    [dict(EVENTS[0], event_type="organization.settings.updated")],
    [EVENTS[0], EVENTS[0]], [EVENTS[1], EVENTS[0]],
])
def test_malformed_or_out_of_scope_rows_denied(rows):
    response, _ = request(rows=rows, params={"category": "workspace"})
    assert response.status_code == 502


@pytest.mark.parametrize("params", [
    {"from_created_at": "invalid"},
    {"to_created_at": "2027-01-10T00:00:00+00:00"},
    {"to_created_at": START},
    {"category": "workspace,*"},
    {"category": "workspace_"},
    {"before_id": EVENTS[0]["id"]},
    {"before_created_at": "2026-12-05T00:00:00+00:00", "before_id": EVENTS[0]["id"]},
    {"user_id": D},
])
def test_invalid_filters_fail_before_audit(params):
    response, calls = request(params=params)
    assert response.status_code == 400
    assert "/rest/v1/audit_events" not in calls


def test_organization_identity_and_empty_page():
    response, _ = request(org_row=[{"id": FOREIGN_ORG}])
    assert response.status_code == 502
    response, _ = request(rows=[])
    assert response.json() == {"events": [], "next_cursor": None}


def test_disabled_and_missing_auth(monkeypatch):
    query = {"from_created_at": START, "to_created_at": END}
    with TestClient(create_app(httpx.MockTransport(lambda _: pytest.fail("Unexpected upstream")))) as client:
        assert client.get(PATH, params=query).status_code == 401
        monkeypatch.setenv("PYTHON_ORG_ACTIVITY_READS_ENABLED", "false")
        assert client.get(PATH, params=query, headers=HEADERS).status_code == 404
