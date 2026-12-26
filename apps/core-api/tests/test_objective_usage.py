import json
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

WORKSPACE, ACTOR, ROOT, PROPOSAL = [str(uuid4()) for _ in range(4)]
SCOPE = dict(workspace_id=WORKSPACE, actor_id=ACTOR, id=ROOT)
PARAMS = dict(p_workspace=WORKSPACE, p_id=ROOT)
PATH = "/v1/intelligence/objectives"
READ = dict(operation="plans", workspace_id=WORKSPACE, id=ROOT)


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    proposal = dict(id=PROPOSAL, intake_version=2, state="accepted", digest="a"*64, plan={"routes": []})
    usage = dict(SCOPE, proposal_id=PROPOSAL, observed_at="2026-12-26T10:00:00+00:00",
                 known_attempts=2, timed_attempts=1, recorded_worker_ms=0, lease_ms=800, open_holds=2,
                 open_speech_holds=1, closed_hold_ms=None, measured_cpu_ms=None, gpu_utilization=None,
                 result_json_bytes=91, specialist_json_bytes=10, media_bytes=18, checkpoint_bytes=13,
                 caption_revision_bytes=17, media_reserved_bytes=30, media_limit_bytes=80)
    calls = []

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        name = request.url.path.split("/")[-1]
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(request.content)
        calls.append(name)
        if name == "objective_plan_review":
            assert params["p_operation"] == "read"
            row = dict(SCOPE, execution_authorized=False, proposals=[proposal])
        else:
            assert name == "objective_retained_usage" and params == PARAMS
            row = usage
        return httpx.Response(200, json=row)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, proposal, usage, calls


def read(api):
    response = api.post(PATH, json=READ)
    assert response.status_code == 200, response.text
    history = response.json()
    assert history["execution_authorized"] is False
    return history["proposals"][-1]


def test_usage_is_scoped_separate_and_read_only(service):
    api, proposal, usage, calls = service
    result = read(api)
    assert result["plan"] == proposal["plan"]
    assert result["resource_observation"]["recorded_worker_ms"] == 0
    notes = " ".join(result["review_notes"])
    assert "Lease time 800 ms" in notes and "closed holds unknown" in notes
    assert "0 ms recorded worker time" in notes and "30 of 80 bytes" in notes
    usage.update(timed_attempts=0, recorded_worker_ms=None, media_reserved_bytes=None, media_limit_bytes=None)
    assert "worker time unknown" in " ".join(read(api)["review_notes"])
    assert calls == ["objective_plan_review", "objective_retained_usage"] * 2


@pytest.mark.parametrize("change", [
    {field: str(uuid4())} for field in ("actor_id", "id", "workspace_id", "proposal_id")
] + [dict(timed_attempts=3), dict(recorded_worker_ms=None), dict(open_speech_holds=3),
     dict(lease_ms=True), dict(open_holds=-1), dict(media_limit_bytes=None), dict(media_limit_bytes=10),
     dict(observed_at="2026-12-26"), dict(observed_at=42), dict(measured_cpu_ms=1), dict(prompt="secret")])
def test_refuse_partial_or_unbound_receipts(service, change):
    api, proposal, usage, _ = service
    usage.update(change)
    proposal["resource_observation"] = {"forged": True}
    result = read(api)
    assert "resource_observation" not in result
    assert result["review_notes"][-1] == "Resource observations unavailable."
    assert "91 bytes" not in str(result)


def test_unadmitted_or_inactive_proposal(service):
    api, proposal, usage, calls = service
    usage.clear()
    assert "resource_observation" not in read(api)
    for state in ("superseded", "awaiting_review", "expired", "cancelled", "rejected"):
        proposal.update(state=state)
        assert "resource_observation" not in read(api)
    assert calls.count("objective_retained_usage") == 1
