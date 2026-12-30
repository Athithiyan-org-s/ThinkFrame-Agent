"""Read-only browser-server contract against disposable Auth and the private core."""

import os
import re
import time

import httpx

from web_auth import CSRF_COOKIE, SESSION_COOKIE

ORIGIN = "http://127.0.0.1:8010"


def main():
    assert os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
    assert os.getenv("SUPABASE_URL") in {"http://127.0.0.1:55433", "http://localhost:55433"}
    assert os.getenv("PYTHON_WEB_ORIGIN") == ORIGIN
    assert os.getenv("PYTHON_WEB_CORE_URL") == "http://127.0.0.1:8000"
    email, password = os.environ["E2E_TEST_EMAIL"], os.environ["E2E_TEST_PASSWORD"]
    assert email.endswith("@example.test")
    with httpx.Client(base_url=ORIGIN, timeout=15, follow_redirects=False, trust_env=False) as client:
        for attempt in range(30):
            try:
                if client.get("/health").status_code == 200:
                    break
            except httpx.HTTPError:
                pass
            time.sleep(0.5)
        else:
            raise AssertionError("Python web not ready")
        landing = client.get("/")
        assert landing.status_code == 200 and "ThinkFrame" in landing.text
        assert client.get("/brand/thinkframe.svg").status_code == 200
        assert client.get("/assets/python-web.css").status_code == 200
        assert client.get("/app").status_code == 303
        assert client.get("/login").status_code == 200
        response = client.post("/login", headers={"Origin": ORIGIN}, data={"csrf": client.cookies[CSRF_COOKIE], "email": email, "password": password})
        assert response.status_code == 303 and response.headers.get("location") == "/app"
        assert SESSION_COOKIE in client.cookies
        for route, heading in (("/app", "Dashboard"), ("/app/profile", "Profile"), ("/app/workspaces", "Workspaces")):
            response = client.get(route)
            assert response.status_code == 200 and f"<h1>{heading}</h1>" in response.text
        # The synthetic confirmed account owns at least its personal workspace.
        listing = client.get("/app/workspaces")
        match = re.search(r'href="/app/workspaces/([0-9a-f-]{36})">[^<]*</a> · owner', listing.text)
        assert match is not None, "No owned workspace available for acceptance"
        workspace_id = match.group(1)
        response = client.post("/app/workspaces/active", headers={"Origin": ORIGIN}, data={"csrf": client.cookies[CSRF_COOKIE], "workspace_id": workspace_id})
        assert response.status_code == 303 and response.headers.get("location") == "/app"
        assert f'value="{workspace_id}" selected' in client.get("/app").text
        for suffix, heading in (("settings", "Workspace settings"), ("team", "Workspace team")):
            response = client.get(f"/app/workspaces/{workspace_id}/{suffix}")
            assert response.status_code == 200 and f"<h1>{heading}</h1>" in response.text
        # Read the migrated screens through Python, not the Next.js BFF.
        for suffix, heading in (("chat", "Chat"), ("compare", "Compare"), ("agents", "Agent Studio"),
                                ("knowledge", "Knowledge and memory"), ("activity", "Workspace activity"),
                                ("usage", "Workspace usage"), ("ai-settings", "Gemini connection")):
            response = client.get(f"/app/workspaces/{workspace_id}/{suffix}")
            assert response.status_code == 200 and f"<h1>{heading}</h1>" in response.text, suffix
        response = client.get("/app/models", params={"provider": "openrouter"})
        assert response.status_code == 200 and "<h1>Model Hub</h1>" in response.text
        assert "Synthetic Hub Alpha" in response.text
        response = client.post("/auth/signout", headers={"Origin": ORIGIN}, data={"csrf": client.cookies[CSRF_COOKIE]})
        assert response.status_code == 303 and SESSION_COOKIE not in client.cookies
        assert client.get("/app").status_code == 303
        assert client.get("/v1/profile").status_code == 404
    print("Python web: disposable Auth, scoped workspace selection, settings/team reads, logout and isolation passed")


if __name__ == "__main__":
    main()
