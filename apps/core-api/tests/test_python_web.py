"""Synthetic Auth and private-core boundary checks; no external network."""

import json
import re

import httpx
import pytest
from fastapi.testclient import TestClient

from python_web import create_app
from web_auth import CSRF_COOKIE, SESSION_COOKIE

ORIGIN = "http://127.0.0.1:8010"
USER = "10000000-0000-4000-8000-000000000001"
WORKSPACE = "20000000-0000-4000-8000-000000000002"
OTHER = "20000000-0000-4000-8000-000000000003"
FOREIGN = "20000000-0000-4000-8000-000000000004"
ORG = "30000000-0000-4000-8000-000000000001"
MEMBER = "10000000-0000-4000-8000-000000000002"
TOKENS = {"access_token": "synthetic-access", "refresh_token": "synthetic-refresh", "expires_in": 3600}


@pytest.fixture
def web(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:55433")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_synthetic")
    monkeypatch.setenv("PYTHON_WEB_ORIGIN", ORIGIN)
    calls = []
    workspaces = {WORKSPACE: {"id": WORKSPACE, "kind": "personal", "name": "Personal", "organization_id": None}, OTHER: {"id": OTHER, "kind": "organization", "name": "Team", "organization_id": ORG}}
    roles = {WORKSPACE: "owner", OTHER: "owner"}
    members = {USER: {"user_id": USER, "role": "owner", "status": "active"}, MEMBER: {"user_id": MEMBER, "role": "member", "status": "active"}}

    def auth(request):
        path = request.url.path
        data = json.loads(request.content) if request.content else {}
        calls.append((request.method, path, dict(request.url.params), data))
        assert request.headers["apikey"] == "sb_publishable_synthetic"
        if path.endswith("/token"):
            return httpx.Response(200, json=TOKENS)
        if path.endswith("/user"):
            assert request.headers["authorization"] == "Bearer synthetic-access"
            return httpx.Response(200, json={"id": USER, "email_confirmed_at": "2026-01-01", "is_anonymous": False})
        if path.endswith("/logout"):
            return httpx.Response(204)
        if path.endswith(("/signup", "/recover")):
            return httpx.Response(200, json={})
        raise AssertionError(path)

    def core(request):
        path = request.url.path
        body = json.loads(request.content) if request.content else {}
        calls.append((request.method, path, dict(request.url.params), body))
        assert request.headers["authorization"] == "Bearer synthetic-access"
        if path == "/v1/profile":
            return httpx.Response(200, json={"profile": {"display_name": '<script>alert(1)</script>'}})
        if path == "/v1/workspaces":
            if request.method == "POST":
                return httpx.Response(201, json={"workspaceId": WORKSPACE})
            return httpx.Response(200, json={"workspaces": [{"workspace_id": key, "role": roles[key], "status": "active", "workspaces": row} for key, row in workspaces.items()]})
        if path in (f"/v1/workspaces/{WORKSPACE}", f"/v1/workspaces/{OTHER}"):
            key = path.rsplit("/", 1)[-1]
            if request.method == "PATCH":
                workspaces[key]["name"] = body["workspaceName"]
                return httpx.Response(200, json={"workspaceId": key})
            org = {"id": ORG, "name": "Example org", "slug": "example"} if key == OTHER else None
            return httpx.Response(200, json={"workspace": workspaces[key], "organization": org})
        if path == f"/v1/workspaces/{OTHER}/members":
            if request.method == "PATCH":
                members[body["userId"]]["role"] = body["role"]
                return httpx.Response(200, json={"member": {**members[body["userId"]], "workspace_id": OTHER}})
            if request.method == "DELETE":
                del members[body["userId"]]
                return httpx.Response(200, json={"ok": True})
            return httpx.Response(200, json={"members": list(members.values())})
        if path == "/v1/dashboard/summary":
            key = request.url.params.get("workspace_id")
            return httpx.Response(200, json={"workspace": workspaces.get(key), "visible_workspace_count": len(workspaces)})
        raise AssertionError(path)

    app = create_app(httpx.MockTransport(auth), httpx.MockTransport(core))
    with TestClient(app, base_url=ORIGIN) as client:
        yield client, calls, app


def submit(client, path, **data):
    return client.post(path, data={"csrf": client.cookies[CSRF_COOKIE], **data}, headers={"Origin": ORIGIN}, follow_redirects=False)


def login(client):
    response = client.get("/login")
    assert response.status_code == 200
    return submit(client, "/login", email="USER@example.test", password="synthetic password", next="//evil.example")


def test_login_and_caller_bound_pages(web):
    client, calls, _ = web
    assert client.get("/app", follow_redirects=False).headers["location"] == "/login?next=%2Fapp"
    response = login(client)
    assert response.status_code == 303
    assert response.headers["location"] == "/app"
    assert "synthetic-access" not in response.headers["set-cookie"]
    assert "HttpOnly" in response.headers["set-cookie"]
    assert "SameSite=lax" in response.headers["set-cookie"]
    assert client.get("/app").status_code == 200
    profile = client.get("/app/profile")
    assert "&lt;script&gt;" in profile.text and "<script>" not in profile.text
    assert submit(client, "/app/profile", display_name="Updated").status_code == 303
    assert ("PATCH", "/v1/profile", {}, {"display_name": "Updated"}) in calls
    assert "Personal" in client.get("/app/workspaces").text
    assert client.get(f"/app/workspaces/{WORKSPACE}").status_code == 200
    assert submit(client, "/app/workspaces", name="Example", slug="example", workspaceName="Team").status_code == 303
    assert submit(client, "/auth/signout").status_code == 303
    assert SESSION_COOKIE not in client.cookies
    assert client.get("/app", follow_redirects=False).status_code == 303


def test_csrf_host_and_private_api_rejection(web):
    client, calls, _ = web
    client.get("/login")
    assert client.post("/login", data={"csrf": client.cookies[CSRF_COOKIE]}, headers={"Origin": "http://evil.example"}).status_code == 403
    assert client.post("/login", data={"csrf": "invalid"}, headers={"Origin": ORIGIN}).status_code == 403
    assert client.get("/", headers={"Host": "evil.example"}).status_code == 400
    assert client.get("/v1/profile").status_code == 404
    assert not calls


def test_recovery_pkce_one_use_and_no_normal_access(web):
    client, calls, _ = web
    client.get("/forgot-password")
    assert submit(client, "/forgot-password", email="user@example.test").status_code == 200
    challenge = calls[-1][3]["code_challenge"]
    assert re.fullmatch(r"[A-Za-z0-9_-]{43}", challenge)
    callback = client.get("/auth/callback?code=synthetic", follow_redirects=False)
    assert callback.headers["location"] == "/reset-password"
    assert client.get("/app", follow_redirects=False).status_code == 303
    assert client.get("/auth/callback?code=synthetic", follow_redirects=False).status_code == 401
    assert client.get("/reset-password").status_code == 200
    assert submit(client, "/reset-password", password="new password 123", confirm="new password 123").status_code == 200
    assert SESSION_COOKIE not in client.cookies
    assert client.get("/reset-password").status_code == 401


def test_signup_and_verified_callback(web):
    client, calls, _ = web
    client.get("/signup")
    response = submit(client, "/signup", name="Example User", email="user@example.test", password="new password 123", confirm="new password 123")
    assert response.status_code == 200
    assert calls[-1][1] == "/auth/v1/signup"
    assert calls[-1][3]["data"] == {"display_name": "Example User"}
    assert client.get("/auth/callback?code=synthetic", follow_redirects=False).headers["location"] == "/app"
    assert client.get("/app").status_code == 200


def test_missing_or_hosted_auth_fails_closed(web, monkeypatch):
    client, calls, _ = web
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    assert login(client).status_code == 503
    assert not calls


def test_refresh_rotates_server_side(web):
    client, calls, app = web
    login(client)
    session = app.state.auth.sessions[client.cookies[SESSION_COOKIE]]
    session.refresh_at = 0
    assert client.get("/app").status_code == 200
    assert any(params.get("grant_type") == "refresh_token" for _, _, params, _ in calls)


def test_workspace_switch_is_caller_bound_and_session_local(web):
    client, calls, app = web
    login(client)
    first = client.get("/app")
    assert "Active workspace: Personal" in first.text
    assert submit(client, "/app/workspaces/active", workspace_id=OTHER).status_code == 303
    assert "Active workspace: Team" in client.get("/app").text
    assert ("GET", "/v1/dashboard/summary", {"workspace_id": OTHER}, {}) in calls
    assert submit(client, "/app/workspaces/active", workspace_id=FOREIGN).status_code == 404
    assert client.get(f"/app/workspaces/{FOREIGN}").status_code == 404
    assert "Active workspace: Team" in client.get("/app").text
    session = app.state.auth.sessions[client.cookies[SESSION_COOKIE]]
    assert str(session.active_workspace) == OTHER
    assert not any(FOREIGN in path for _, path, _, _ in calls)
    submit(client, "/auth/signout")
    login(client)
    assert "Active workspace: Personal" in client.get("/app").text


def test_workspace_settings_use_exact_scoped_core_contract(web):
    client, calls, _ = web
    login(client)
    personal = f"/app/workspaces/{WORKSPACE}/settings"
    organization = f"/app/workspaces/{OTHER}/settings"
    assert "Organization slug" not in client.get(personal).text
    assert "Organization slug" in client.get(organization).text
    assert submit(client, personal, workspaceName="Updated", organizationName="Forged").status_code == 400
    assert submit(client, personal, workspaceName="<updated>").status_code == 303
    assert "&lt;updated&gt;" in client.get(personal).text
    payload = {"workspaceName": "New team", "organizationName": "New org", "organizationSlug": "new-org"}
    assert submit(client, organization, **payload).status_code == 303
    assert ("PATCH", f"/v1/workspaces/{OTHER}", {}, payload) in calls
    assert submit(client, f"/app/workspaces/{FOREIGN}/settings", workspaceName="Denied").status_code == 404
    assert not any(FOREIGN in path for _, path, _, _ in calls)


def test_team_controls_reject_owner_self_unknown_and_unconfirmed_removal(web):
    client, calls, _ = web
    login(client)
    path = f"/app/workspaces/{OTHER}/team"
    assert "Workspace team" in client.get(path).text
    assert submit(client, path + "/role", userId=USER, role="viewer").status_code == 403
    assert submit(client, path + "/role", userId=FOREIGN, role="admin").status_code == 403
    assert submit(client, path + "/role", userId=MEMBER, role="owner").status_code == 400
    assert submit(client, path + "/remove", userId=MEMBER).status_code == 400
    assert submit(client, path + "/role", userId=MEMBER, role="viewer").status_code == 303
    assert ("PATCH", f"/v1/workspaces/{OTHER}/members", {}, {"userId": MEMBER, "role": "viewer"}) in calls
    assert submit(client, path + "/remove", userId=MEMBER, confirm="yes").status_code == 303
    assert ("DELETE", f"/v1/workspaces/{OTHER}/members", {}, {"userId": MEMBER}) in calls
    assert MEMBER not in client.get(path).text


def test_native_form_referrer_policy_preserves_origin_boundary(web):
    client, calls, _ = web
    assert client.get("/").headers["referrer-policy"] == "no-referrer"
    for path in ("/login", "/signup", "/forgot-password"):
        response = client.get(path)
        assert response.status_code == 200
        assert response.headers["referrer-policy"] == "same-origin"
        assert "form-action 'self'" in response.headers["content-security-policy"]
    data = {"csrf": client.cookies[CSRF_COOKIE], "email": "user@example.test", "password": "synthetic"}
    for headers in ({}, {"Origin": "null"}, {"Origin": "http://evil.example"}):
        denied = client.post("/login", data=data, headers=headers, follow_redirects=False)
        assert denied.status_code == 403
        assert denied.headers["referrer-policy"] == "no-referrer"
    assert not calls
    response = client.post("/login", data=data, headers={"Origin": ORIGIN}, follow_redirects=False)
    assert response.status_code == 303
    assert response.headers["referrer-policy"] == "no-referrer"
    assert client.get("/app").headers["referrer-policy"] == "same-origin"
    assert client.get("/auth/callback?code=invalid", follow_redirects=False).headers["referrer-policy"] == "no-referrer"
