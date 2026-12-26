import json

from export_openapi import OUTPUT
from main import create_app


def test_checked_in_contract_matches_app():
    assert json.loads(OUTPUT.read_text()) == create_app().openapi()


def test_profile_read_matches_web_bridge_fixture(monkeypatch):
    import httpx
    from fastapi.testclient import TestClient

    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    fixture = OUTPUT.parents[2] / "packages/contracts/fixtures/profile-read.json"
    expected = json.loads(fixture.read_text())
    profile = expected["profile"]

    def upstream(request):
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": profile["user_id"]})
        assert request.url.path == "/rest/v1/profiles"
        return httpx.Response(200, json=[profile])

    with TestClient(create_app(httpx.MockTransport(upstream))) as client:
        response = client.get("/v1/profile", headers={"Authorization": "Bearer fixture"})
    assert response.status_code == 200
    assert response.json() == expected


def test_workspace_and_mutation_responses_match_web_bridge(monkeypatch):
    import httpx
    from fastapi.testclient import TestClient

    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setenv("PYTHON_CORE_WRITES_ENABLED", "true")
    fixture = OUTPUT.parents[2] / "packages/contracts/fixtures/core-operations.json"
    cases = json.loads(fixture.read_text())
    profile = cases["profilePatch"]["response"]["profile"]
    member = cases["workspaceList"]["workspaces"][0]
    org = cases["organization"]

    def upstream(request):
        assert request.headers["authorization"] == "Bearer fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": profile["user_id"]})
        if request.url.path == "/rest/v1/workspace_members":
            return httpx.Response(200, json=[{**member, "user_id": profile["user_id"]}], headers={"Content-Range": "0-0/1"})
        if request.url.path == "/rest/v1/profiles":
            assert json.loads(request.content) == cases["profilePatch"]["request"]
            return httpx.Response(200, json=[profile])
        assert request.url.path == "/rest/v1/rpc/create_organization_workspace"
        return httpx.Response(200, json=org["response"]["workspaceId"])

    with TestClient(create_app(httpx.MockTransport(upstream)), headers={"Authorization": "Bearer fixture"}) as client:
        listing = client.get("/v1/workspaces")
        assert listing.status_code == 200 and listing.json() == cases["workspaceList"]
        patch = client.patch("/v1/profile", json=cases["profilePatch"]["request"])
        assert patch.status_code == 200 and patch.json() == cases["profilePatch"]["response"]
        created = client.post("/v1/workspaces", json=org["request"])
        assert created.status_code == 201 and created.json() == org["response"]
