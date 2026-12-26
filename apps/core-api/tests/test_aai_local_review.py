"""One authenticated local preview can be confirmed only through the durable model gate."""
from hashlib import sha256
import json
from types import SimpleNamespace
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

import autonomous_executor
import local_registry
from main import create_app


WORKSPACE, OWNER, OBJECTIVE, JOB = [str(uuid4()) for _ in range(4)]
SUBJECT = {"workspace_id": WORKSPACE, "objective_id": OBJECTIVE}
PLAN = "/v1/aai/execute-plan"
ROUTE = "/v1/autonomous/model-route"
DISPATCH = "/v1/autonomous/model-dispatch"


@pytest.fixture
def review(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    monkeypatch.setattr(autonomous_executor, "durable_enabled", lambda: True)
    intake = dict(instructions="Explain a private example", surface="chat", deliverables=[])
    row = dict(workspace_id=WORKSPACE, actor_id=OWNER, id=OBJECTIVE, version=2,
               cancelled_at=None, state="ready_for_planning", intake=intake)
    active = SimpleNamespace(name="approved", revision=7, digest="a"*64)
    registered = [active]
    monkeypatch.setattr(local_registry, "inventory", lambda workspace: registered)
    monkeypatch.setattr(local_registry, "objective_candidate", lambda *args: active)
    calls = []

    async def measure(context, text, *, selection):
        assert selection and str(context.workspace) == WORKSPACE and str(context.actor) == OWNER
        assert text == intake["instructions"]
        calls.append("measure")
        route = dict(artifact_digest=active.digest, revision=active.revision)
        return SimpleNamespace(route=SimpleNamespace(model_dump=lambda **kw: route),
                               selected_model=SimpleNamespace(engine="llama.cpp", context_length=4096),
                               device="cpu", input_tokens=40, output_reserved=128,
                               prompt_digest=sha256(text.encode()).hexdigest())

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        path = request.url.path.split("/")[-1]
        calls.append(path)
        if path == "user":
            return httpx.Response(200, json={"id": OWNER})
        body = json.loads(request.content)
        assert body["p_workspace"] == WORKSPACE
        if path == "objective_intake":
            assert body["p_operation"] == "read" and body["p_id"] == OBJECTIVE
            return httpx.Response(200, json=row)
        assert path == "dispatch_objective_model"
        assert (body["p_objective"], body["p_version"], body["p_input"], body["p_output"]) == (OBJECTIVE, 2, 40, 128)
        return httpx.Response(200, json={"id": JOB, "state": "queued"})

    monkeypatch.setattr(autonomous_executor, "_resident_preview", measure)
    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as client:
        yield client, row, registered, calls


def test_shared_review_requires_confirmation_and_current_measurement(review):
    client, row, _, calls = review
    response = client.post(PLAN, json=SUBJECT)
    assert response.status_code == 200 and response.headers["cache-control"] == "no-store"
    assert calls == ["user", "objective_intake", "measure"]
    value = response.json()
    assert value["status"] == "review_required" and value["fast_path"] is True
    assert value["execution_authorized"] is False and "private example" not in response.text
    preview = value["preview"]
    assert preview["capacity_reserved"] is False and preview["dispatch_allowed"] is True
    assert client.post(ROUTE, json=SUBJECT).json() == preview
    command = dict(SUBJECT, confirmed=True, objective_version=2, route_token=preview["route_token"])
    assert client.post(DISPATCH, json=dict(command, confirmed=False)).status_code == 400
    assert client.post(DISPATCH, json=dict(command, objective_version=1)).status_code == 409
    row["intake"]["instructions"] += " changed"
    assert client.post(DISPATCH, json=command).status_code == 409
    assert "dispatch_objective_model" not in calls
    command["route_token"] = client.post(PLAN, json=SUBJECT).json()["preview"]["route_token"]
    assert client.post(DISPATCH, json=command).json() == dict(id=JOB, state="queued")
    assert calls.count("dispatch_objective_model") == 1


@pytest.mark.parametrize("change", [
    {"state": "clarification_required"}, {"cancelled_at": "now"}, {"intake": None},
    {"workspace_id": str(uuid4())}, {"actor_id": str(uuid4())}, {"id": str(uuid4())},
])
def test_no_measurement_for_inactive_or_foreign_objective(review, change):
    client, row, _, calls = review
    row.update(change)
    result = client.post(PLAN, json=SUBJECT)
    assert result.status_code in (404, 409, 502)
    assert calls == ["user", "objective_intake"]


def test_constrained_objective_still_requires_a_plan(review):
    client, row, _, calls = review
    row["intake"]["constraints"] = ["Include exact citations"]
    value = client.post(PLAN, json=SUBJECT).json()
    assert value["status"] == "plan_required" and value["fast_path"] is False
    assert value["preview"]["dispatch_allowed"] is False
    command = dict(SUBJECT, confirmed=True, objective_version=2, route_token=value["preview"]["route_token"])
    assert client.post(DISPATCH, json=command).status_code == 409
    assert "dispatch_objective_model" not in calls


def test_disabled_durability_and_revoked_catalog_block_dispatch(review, monkeypatch):
    client, _, registered, calls = review
    monkeypatch.setattr(autonomous_executor, "durable_enabled", lambda: False)
    preview = client.post(PLAN, json=SUBJECT).json()["preview"]
    assert preview["dispatch_allowed"] is False
    monkeypatch.setattr(autonomous_executor, "durable_enabled", lambda: True)
    registered.clear()
    command = dict(SUBJECT, confirmed=True, objective_version=2, route_token=preview["route_token"])
    assert client.post(DISPATCH, json=command).status_code == 409
    assert "dispatch_objective_model" not in calls


def test_hosted_database_cannot_use_local_fast_path(review, monkeypatch):
    client, _, _, calls = review
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    assert client.post(PLAN, json=SUBJECT).status_code == 404
    assert "measure" not in calls


def test_switch_token_is_separate_and_bound_to_recommended_model(review, monkeypatch):
    client, _, _, calls = review
    suggested = SimpleNamespace(name="alternative", digest="b"*64)
    monkeypatch.setattr(local_registry, "objective_candidate", lambda *args: suggested)
    requests = []

    def request(*args):
        requests.append(args)
        return "d"*64

    monkeypatch.setattr(local_registry, "request_residency", request)
    preview = client.post(PLAN, json=SUBJECT).json()["preview"]
    assert preview["suggested_model"] == "alternative" and not requests
    path = "/v1/autonomous/model-prepare"
    command = dict(SUBJECT, objective_version=2, confirmed=True, route_token=preview["transition_token"])
    assert client.post(path, json=dict(command, route_token=preview["route_token"])).status_code == 409
    suggested.digest = "c"*64
    assert client.post(path, json=command).status_code == 409
    assert not requests
    suggested.digest = "b"*64
    assert client.post(path, json=command).json()["state"] == "requested"
    assert len(requests) == 1 and requests[0][3] == suggested.digest
    assert "dispatch_objective_model" not in calls
