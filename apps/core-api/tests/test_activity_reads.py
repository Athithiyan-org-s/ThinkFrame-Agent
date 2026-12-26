"""Activity pages use caller tokens, current roles and stable keyset cursors."""
import json
from pathlib import Path

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/activity-reads.json").read_text())
USER = FIXTURE["user_id"]
WORKSPACE = FIXTURE["workspace_id"]
EVENTS = FIXTURE["events"]
PATH = f"/v1/workspaces/{WORKSPACE}/activity"
HEADERS = {"Authorization": "Bearer synthetic-user-token"}


@pytest.fixture(autouse=True)
def configure(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_ACTIVITY_READS_ENABLED", "true")


def core(rows, *, roles=("owner", "owner"), check_query=None):
    role_iter = iter(roles)

    def transport(request):
        assert request.headers["authorization"] == HEADERS["Authorization"]
        assert request.headers["apikey"] == "sb_publishable_fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": USER})
        if request.url.path == "/rest/v1/workspace_members":
            assert request.url.params["user_id"] == "eq." + USER
            assert request.url.params["workspace_id"] == "eq." + WORKSPACE
            assert request.url.params["status"] == "eq.active"
            role = next(role_iter)
            return httpx.Response(200, json=[] if role is None else [{
                "workspace_id": WORKSPACE, "user_id": USER, "status": "active", "role": role,
            }])
        assert request.url.path == "/rest/v1/audit_events"
        assert request.url.params["workspace_id"] == "eq." + WORKSPACE
        assert request.url.params["order"] == "created_at.desc,id.desc"
        assert request.url.params["select"] == "id,actor_user_id,workspace_id,event_type,created_at"
        if check_query:
            check_query(request.url.params)
        return httpx.Response(200, json=rows)

    return TestClient(create_app(httpx.MockTransport(transport)), headers=HEADERS)


def test_page_cursor_and_tie_break():
    def query(params):
        assert params["limit"] == "3"
        assert "or" not in params

    with core(EVENTS, check_query=query) as client:
        response = client.get(PATH, params={"limit": 2})
    assert response.status_code == 200
    assert response.json() == {"events": EVENTS[:2], "next_cursor": {
        "id": EVENTS[1]["id"], "created_at": EVENTS[1]["created_at"],
    }}


def test_next_page_and_empty_page():
    cursor = EVENTS[1]
    def query(params):
        assert params["or"] == f"(created_at.lt.{cursor['created_at']},and(created_at.eq.{cursor['created_at']},id.lt.{cursor['id']}))"

    with core(EVENTS[2:], check_query=query) as client:
        response = client.get(PATH, params={"before_created_at": cursor["created_at"], "before_id": cursor["id"]})
    assert response.json() == {"events": EVENTS[2:], "next_cursor": None}
    with core([]) as client:
        assert client.get(PATH).json() == {"events": [], "next_cursor": None}


@pytest.mark.parametrize("role", ["member", "viewer", "manager", None])
def test_denied_roles(role):
    with core([], roles=(role,)) as client:
        assert client.get(PATH).status_code == 403


def test_stale_admin_cannot_receive_events():
    with core(EVENTS, roles=("admin", "viewer")) as client:
        assert client.get(PATH).status_code == 403


@pytest.mark.parametrize("rows", [
    [dict(EVENTS[0], workspace_id=FIXTURE["foreign_id"])],
    [dict(EVENTS[0], metadata={"email": "synthetic@example.test"})],
    [dict(EVENTS[0], created_at="not a date")],
    [EVENTS[0], EVENTS[0]],
    [EVENTS[1], EVENTS[0]],
])
def test_rejects_inconsistent_upstream(rows):
    with core(rows) as client:
        assert client.get(PATH).status_code == 502


@pytest.mark.parametrize("params,status", [
    ({"limit": 0}, 422),
    ({"limit": 101}, 422),
    ({"before_id": EVENTS[0]["id"]}, 400),
    ({"before_id": EVENTS[0]["id"], "before_created_at": "invalid"}, 400),
    ({"before_id": "invalid", "before_created_at": EVENTS[0]["created_at"]}, 400),
    ({"user_id": FIXTURE["foreign_id"]}, 400),
    ([("limit", "1"), ("limit", "2")], 400),
])
def test_invalid_pagination(params, status):
    with core([], roles=()) as client:
        assert client.get(PATH, params=params).status_code == status


def test_disabled_and_missing_auth(monkeypatch):
    with TestClient(create_app(httpx.MockTransport(lambda _: pytest.fail("Unexpected upstream call")))) as client:
        assert client.get(PATH).status_code == 401
        monkeypatch.setenv("PYTHON_ACTIVITY_READS_ENABLED", "false")
        assert client.get(PATH, headers=HEADERS).status_code == 404
