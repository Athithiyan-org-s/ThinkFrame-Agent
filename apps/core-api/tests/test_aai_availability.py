"""Only return bounded aggregate worker observations to the authenticated caller."""
import json
from uuid import uuid4

import httpx
from fastapi.testclient import TestClient

from main import create_app


def test_host_snapshot_scope_and_validation(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    actor, workspace = str(uuid4()), str(uuid4())
    data = dict(ready_workers=0, busy_workers=2, observed_at="2026-12-26T16:30:00+05:30", private="hidden")
    status = 200

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": actor})
        assert request.url.path == "/rest/v1/rpc/aai_worker_availability"
        assert json.loads(request.content) == {"p_workspace": workspace}
        return httpx.Response(status, json=data)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        def read():
            return api.post("/v1/aai/availability", json={"workspace_id": workspace})
        result = read()
        assert result.headers["cache-control"] == "no-store"
        assert result.json() == dict(actor_id=actor, workspace_id=workspace, ready_workers=0, busy_workers=2,
                                    observed_at="2026-12-26T11:00:00+00:00",
                                    summary="Worker hosts at 2026-12-26T11:00:00+00:00 · 0 ready · 2 busy. No capacity reserved.")
        for key, invalid in [("ready_workers", True), ("busy_workers", -1), ("observed_at", "2026-12-26"),
                             ("ready_workers", 2**40), ("observed_at", None)]:
            previous, data[key] = data[key], invalid
            assert read().status_code == 503
            data[key] = previous
        status = 403
        assert read().status_code == 403
