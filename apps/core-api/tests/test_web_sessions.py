"""Restart persistence and fail-closed storage using disposable local fixtures."""

import sqlite3
import time

import httpx
import pytest
from fastapi.testclient import TestClient

from python_web import create_app
from web_auth import CSRF_COOKIE, FLOW_COOKIE, SESSION_COOKIE
from web_session_store import SessionStore

ORIGIN = "http://127.0.0.1:8010"
USER = "10000000-0000-4000-8000-000000000001"
WORKSPACE = "20000000-0000-4000-8000-000000000002"
KEY = "12" * 32


@pytest.fixture
def storage(tmp_path, monkeypatch):
    tmp_path.chmod(0o700)
    path = tmp_path / "sessions.sqlite3"
    for name, value in {"PYTHON_WEB_SESSION_DB": str(path), "PYTHON_WEB_SESSION_KEY": KEY,
                        "PYTHON_WEB_ORIGIN": ORIGIN, "SUPABASE_URL": "http://127.0.0.1:55433",
                        "SUPABASE_PUBLIC_KEY": "sb_publishable_synthetic"}.items():
        monkeypatch.setenv(name, value)
    state = {"valid": True, "refresh_fails": False, "refreshes": 0}

    def auth(request):
        route = request.url.path
        if route.endswith("/token"):
            refresh = request.url.params.get("grant_type") == "refresh_token"
            if refresh:
                state["refreshes"] += 1
                if state["refresh_fails"]:
                    return httpx.Response(503)
            return httpx.Response(200, json={"access_token": "private-access-rotated" if refresh else "private-access",
                                               "refresh_token": "private-refresh-rotated" if refresh else "private-refresh", "expires_in": 3600})
        if route.endswith("/user"):
            assert request.headers["authorization"] in ("Bearer private-access", "Bearer private-access-rotated")
            return httpx.Response(200, json={"id": USER, "email_confirmed_at": "2026-01-01"}) if state["valid"] else httpx.Response(401)
        if route.endswith("/logout"):
            return httpx.Response(204)
        if route.endswith("/recover"):
            return httpx.Response(200, json={})
        raise AssertionError(route)

    def core(request):
        if request.url.path == "/v1/workspaces":
            return httpx.Response(200, json={"workspaces": [{"workspace_id": WORKSPACE, "role": "owner", "status": "active", "workspaces": {"id": WORKSPACE, "kind": "personal", "name": "Personal"}}]})
        if request.url.path == "/v1/dashboard/summary":
            return httpx.Response(200, json={"workspace": {"id": WORKSPACE, "name": "Personal"}, "visible_workspace_count": 1})
        raise AssertionError(request.url.path)

    def app():
        return create_app(httpx.MockTransport(auth), httpx.MockTransport(core))

    return path, state, app


def submit(client, path, **values):
    return client.post(path, headers={"Origin": ORIGIN}, data={"csrf": client.cookies[CSRF_COOKIE], **values}, follow_redirects=False)


def login(client):
    client.get("/login")
    assert submit(client, "/login", email="user@example.test", password="synthetic").status_code == 303
    return httpx.Cookies(client.cookies)


def test_restart_encryption_refresh_and_logout(storage):
    path, state, app = storage
    first = app()
    with TestClient(first, base_url=ORIGIN) as client:
        cookies = login(client)
        assert submit(client, "/app/workspaces/active", workspace_id=WORKSPACE).status_code == 303
        assert client.get("/app").status_code == 200
        session = first.state.auth.sessions[cookies[SESSION_COOKIE]]
        session.refresh_at = time.time() - 1
        assert client.get("/app").status_code == 200
        assert state["refreshes"] == 1
    raw = path.read_bytes()
    assert b"private-access" not in raw and b"private-refresh" not in raw
    assert cookies[SESSION_COOKIE].encode() not in raw
    second = app()
    with TestClient(second, base_url=ORIGIN, cookies=cookies) as client:
        session = second.state.auth.sessions[cookies[SESSION_COOKIE]]
        assert session.refresh == "private-refresh-rotated"
        assert str(session.active_workspace) == WORKSPACE
        assert client.get("/app").status_code == 200
        assert submit(client, "/auth/signout").status_code == 303
    with TestClient(app(), base_url=ORIGIN, cookies=cookies) as client:
        assert client.get("/app", follow_redirects=False).status_code == 303


def test_recovery_flow_survives_restart_and_is_single_use(storage):
    _, _, app = storage
    with TestClient(app(), base_url=ORIGIN) as client:
        client.get("/forgot-password")
        assert submit(client, "/forgot-password", email="user@example.test").status_code == 200
        cookies = httpx.Cookies(client.cookies)
        assert FLOW_COOKIE in cookies
    with TestClient(app(), base_url=ORIGIN, cookies=cookies) as client:
        result = client.get("/auth/callback?code=synthetic", follow_redirects=False)
        assert result.headers["location"] == "/reset-password"
        assert client.get("/app", follow_redirects=False).status_code == 303
    with TestClient(app(), base_url=ORIGIN, cookies=cookies) as client:
        assert client.get("/auth/callback?code=synthetic", follow_redirects=False).status_code == 401


def test_wrong_key_and_second_writer_fail_closed(storage, monkeypatch):
    _, _, app = storage
    with TestClient(app(), base_url=ORIGIN) as client:
        login(client)
        with pytest.raises(RuntimeError, match="Encrypted session storage"):
            with TestClient(app(), base_url=ORIGIN):
                pass
    monkeypatch.setenv("PYTHON_WEB_SESSION_KEY", "34" * 32)
    with pytest.raises(RuntimeError, match="Encrypted session storage"):
        with TestClient(app(), base_url=ORIGIN):
            pass


def test_tampered_snapshot_rejected(storage):
    path, _, app = storage
    with TestClient(app(), base_url=ORIGIN) as client:
        login(client)
    with sqlite3.connect(path) as db:
        blob = db.execute("SELECT payload FROM snapshot").fetchone()[0]
        db.execute("UPDATE snapshot SET payload=?", (blob[:-1] + bytes([blob[-1] ^ 1]),))
    with pytest.raises(RuntimeError, match="Encrypted session storage"):
        with TestClient(app(), base_url=ORIGIN):
            pass


def test_uncertain_refresh_drops_persistent_session(storage):
    _, state, app = storage
    first = app()
    with TestClient(first, base_url=ORIGIN) as client:
        cookies = login(client)
        first.state.auth.sessions[cookies[SESSION_COOKIE]].refresh_at = 0
        state["refresh_fails"] = True
        assert client.get("/app", follow_redirects=False).status_code == 503
    with TestClient(app(), base_url=ORIGIN, cookies=cookies) as client:
        assert client.get("/app", follow_redirects=False).status_code == 303


def test_expired_snapshot_pruned(storage):
    path, _, app = storage
    with TestClient(app(), base_url=ORIGIN) as client:
        cookies = login(client)
    store = SessionStore(str(path), KEY, ORIGIN + "|http://127.0.0.1:55433")
    try:
        snapshot = store.load()
        snapshot["sessions"][cookies[SESSION_COOKIE]]["expires"] = 0
        store.save(snapshot)
        assert store.load()["sessions"][cookies[SESSION_COOKIE]]["expires"] == 0
    finally:
        store.close()
    with TestClient(app(), base_url=ORIGIN, cookies=cookies) as client:
        assert client.get("/app", follow_redirects=False).status_code == 303
