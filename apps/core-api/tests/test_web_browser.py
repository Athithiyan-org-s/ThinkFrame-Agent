"""Opt-in Python-driven Chromium acceptance for the independent web runtime."""

import json
import os
import re
import socket
import threading
import time

import httpx
import pytest
import uvicorn

from python_web import create_app

pytestmark = pytest.mark.skipif(os.getenv("THINKFRAME_BROWSER_CHECK") != "1", reason="Opt-in Chromium acceptance")
USER = "10000000-0000-4000-8000-000000000001"
WORKSPACE = "20000000-0000-4000-8000-000000000002"


def test_python_browser_chat_and_native_stream(monkeypatch):
    from playwright.sync_api import expect, sync_playwright

    threads, runs = {}, {}
    marker = "<img src=x onerror=alert(1)>"
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    port = listener.getsockname()[1]
    origin = f"http://127.0.0.1:{port}"
    for name, value in {"PYTHON_WEB_ORIGIN": origin, "SUPABASE_URL": "http://127.0.0.1:55433",
                        "SUPABASE_PUBLIC_KEY": "sb_publishable_synthetic", "RUNNER_ENVIRONMENT": "github-hosted",
                        "PYTHON_OFFLINE_EXECUTION_ENABLED": "true"}.items():
        monkeypatch.setenv(name, value)
    for name in ("PYTHON_WEB_SESSION_DB", "PYTHON_WEB_SESSION_KEY"):
        monkeypatch.delenv(name, raising=False)

    def auth(request):
        if request.url.path.endswith("/token"):
            return httpx.Response(200, json={"access_token": "synthetic-access", "refresh_token": "synthetic-refresh", "expires_in": 3600})
        if request.url.path.endswith("/user"):
            return httpx.Response(200, json={"id": USER, "email_confirmed_at": "2026-01-01"})
        if request.url.path.endswith("/logout"):
            return httpx.Response(204)
        raise AssertionError(request.url.path)

    def core(request):
        path = request.url.path
        assert request.headers["authorization"] == "Bearer synthetic-access"
        body = json.loads(request.content) if request.content else {}
        if path == "/v1/workspaces":
            return httpx.Response(200, json={"workspaces": [{"workspace_id": WORKSPACE, "role": "owner", "status": "active", "workspaces": {"id": WORKSPACE, "kind": "personal", "name": "Personal"}}]})
        if path == "/v1/dashboard/summary":
            return httpx.Response(200, json={"workspace": {"id": WORKSPACE, "name": "Personal"}, "visible_workspace_count": 1})
        if path == "/v1/offline/threads":
            if request.method == "POST":
                threads[body["id"]] = body
                return httpx.Response(200, json=body)
            return httpx.Response(200, json=list(threads.values()))
        if path == "/v1/offline/runs":
            if request.method == "POST":
                row = {**body, "kind": "chat_response", "state": "queued", "deltas": [], "result": None}
                runs[body["id"]] = (row, 0)
                return httpx.Response(200, json=row)
            return httpx.Response(200, json=[row for row, _ in runs.values()])
        if path.startswith("/v1/offline/runs/"):
            key = path.rsplit("/", 1)[1]
            row, reads = runs[key]
            if reads == 1:
                row.update(state="running", deltas=[{"text": "Partial " + marker}])
            if reads >= 2:
                row.update(state="succeeded", result={"lanes": [{"model_id": "fixture/alpha", "text": "Completed " + marker}]})
            runs[key] = (row, reads + 1)
            return httpx.Response(200, json=row)
        raise AssertionError(path)

    server = uvicorn.Server(uvicorn.Config(create_app(httpx.MockTransport(auth), httpx.MockTransport(core)),
                                          host="127.0.0.1", port=port, access_log=False, proxy_headers=False, log_level="error"))
    thread = threading.Thread(target=server.run, kwargs={"sockets": [listener]}, daemon=True)
    thread.start()
    try:
        for _ in range(100):
            if server.started:
                break
            time.sleep(0.05)
        assert server.started
        with sync_playwright() as driver:
            options = {"headless": True}
            if os.getenv("THINKFRAME_BROWSER_EXECUTABLE"):
                options["executable_path"] = os.environ["THINKFRAME_BROWSER_EXECUTABLE"]
            browser = driver.chromium.launch(**options)
            try:
                context = browser.new_context(viewport={"width": 390, "height": 844})
                page = context.new_page()
                errors = []
                page.on("pageerror", lambda exc: errors.append(str(exc)))
                page.route("**/*", lambda route: route.continue_() if route.request.url.startswith(origin + "/") else route.abort())
                page.goto(origin + "/login")
                page.get_by_label("Email").fill("user@example.test")
                page.get_by_label("Password").fill("synthetic")
                page.get_by_role("button", name="Sign in").click()
                expect(page.get_by_role("heading", name="Dashboard", exact=True)).to_be_visible()
                page.get_by_role("link", name="Chat", exact=True).click()
                page.get_by_label("Conversation title").fill("Python browser check")
                page.get_by_role("button", name="Create conversation").click()
                page.get_by_label("Message", exact=True).fill("Synthetic browser prompt")
                page.get_by_role("button", name="Send message").click()
                expect(page).to_have_url(re.compile(r"/runs/[0-9a-f-]{36}$"))
                expect(page.locator("[data-run-status]")).to_contain_text("State: succeeded", timeout=15000)
                expect(page.locator("[data-run-output]")).to_contain_text("Completed " + marker)
                assert page.locator("[data-run-output] img").count() == 0
                assert not errors
                page.get_by_role("link", name="Refresh complete result").click()
                expect(page.get_by_text("Completed " + marker, exact=True)).to_be_visible()
                page.get_by_role("button", name="Sign out").click()
                expect(page.get_by_role("heading", name="Sign in", exact=True)).to_be_visible()
                context.close()
            finally:
                browser.close()
    finally:
        server.should_exit = True
        thread.join(timeout=10)
        listener.close()
        assert not thread.is_alive()
