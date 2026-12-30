"""Run-specific, caller-authenticated local model switch history."""
import json
from uuid import uuid4

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from main import create_app
from web_ai import model_handoff

PATH = "/v1/autonomous/model-history"
RUN, WORKSPACE, ACTOR = (str(uuid4()) for _ in range(3))
BODY = {"id": RUN, "workspace_id": WORKSPACE}
STAMP = "2026-12-21T10:11:12+00:00"
ATTEMPT = {"attempt": 1, "requested": STAMP, "published": None, "expired": True}


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    history = {"context_bound": True, "attempts": [dict(ATTEMPT, attempt=2, published=STAMP), ATTEMPT]}
    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": ACTOR})
        assert request.url.path == "/rest/v1/rpc/read_residency_history"
        assert json.loads(request.content) == {"p_workspace": WORKSPACE, "p_id": RUN}
        return httpx.Response(200, json=history)
    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, history


def test_history_bound_to_requested_run(service):
    api, history = service
    response = api.post(PATH, json=BODY)
    assert response.status_code == 200
    data = response.json()
    text = model_handoff(data, RUN)
    assert "selection published" in text and "lease expired" in text and "profile bound" in text
    with pytest.raises(HTTPException):
        model_handoff(data, str(uuid4()))
    history.update(context_bound=False, attempts=[])
    assert "No worker switch" in model_handoff(api.post(PATH, json=BODY).json(), RUN)


@pytest.mark.parametrize("invalid", [
    [ATTEMPT, ATTEMPT], [dict(ATTEMPT, attempt=True)], [dict(ATTEMPT, attempt=4)],
    [dict(ATTEMPT, expired="false")], [dict(ATTEMPT, published="bad")],
    [dict(ATTEMPT, worker_id="private")],
])
def test_malformed_history_fails_closed(service, invalid):
    api, history = service
    history["attempts"] = invalid
    response = api.post(PATH, json=BODY)
    assert response.status_code == 503 and "private" not in response.text


def test_history_requires_local_storage_and_auth(service, monkeypatch):
    api, _ = service
    assert api.post(PATH, json=BODY, headers={"Authorization": ""}).status_code == 401
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    assert api.post(PATH, json=BODY).status_code == 404
