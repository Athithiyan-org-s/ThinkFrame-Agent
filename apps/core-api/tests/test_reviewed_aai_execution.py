"""Exercise revision-bound submission and the shared dashboard status projection."""
import json
from uuid import uuid4

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from aai_deliverables import run_summary
from main import create_app


WORKSPACE, OWNER, OBJECTIVE, JOB = [str(uuid4()) for _ in range(4)]
PATH = "/v1/aai/execution-requests"
SUBMIT = dict(operation="submit", workspace_id=WORKSPACE, objective_id=OBJECTIVE, id=OBJECTIVE, objective_version=2)
REQUEST = dict(id=OBJECTIVE, workspace_id=WORKSPACE, objective_id=OBJECTIVE, objective_version=2,
               actor_id=OWNER, status="pending", config={"private": "ignored"})
RUN = dict(REQUEST, status="dispatched", job_id=JOB, job_state="running", cancel_requested=False)


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    calls = []
    receipt = dict(REQUEST)

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": OWNER})
        calls.append(request.url.path)
        data = json.loads(request.content)
        if request.url.path == "/rest/v1/rpc/objective_intake":
            assert data["p_workspace"] == WORKSPACE and data["p_id"] == OBJECTIVE and data["p_operation"] == "read"
            return httpx.Response(200, json=dict(id=OBJECTIVE, workspace_id=WORKSPACE, actor_id=OWNER,
                cancelled_at=None, state="ready_for_planning", version=2, intake=dict(
                    instructions="Count the words", surface="agent_studio", deliverables=[dict(
                        id="count", outcome="Word count", completion="Count returned",
                        operation=dict(action="tool", tool="text_stats", input="hello"))],
                    **receipt.pop("scope_change", {}))))
        if request.url.path == "/rest/v1/rpc/read_aai_execution_request":
            assert data == {"p_workspace": WORKSPACE, "p_id": OBJECTIVE, "p_limit": None}
            return httpx.Response(200, json=RUN)
        assert request.url.path == "/rest/v1/rpc/submit_reviewed_aai_execution"
        assert data == {"p_workspace": WORKSPACE, "p_id": OBJECTIVE, "p_objective_id": OBJECTIVE,
                        "p_version": 2, "p_config": {}}
        if "error" in receipt:
            return httpx.Response(receipt["error"], json={"message": "private database detail"})
        return httpx.Response(200, json=receipt)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, receipt, calls


def test_submit_and_read(service):
    api, _, _ = service
    response = api.post(PATH, json=SUBMIT)
    assert response.status_code == 200 and response.headers["cache-control"] == "no-store"
    assert response.json()["summary"] == "Autonomous run · revision 2 · pending"
    result = api.post(PATH, json=dict(SUBMIT, operation="read"))
    assert result.json()["summary"] == "Autonomous run · revision 2 · running"


def test_requires_reviewed_local_objective(service, monkeypatch):
    api, _, calls = service
    for version in (None, True, 0, 17, "1", 1.1):
        assert 400 <= api.post(PATH, json=dict(SUBMIT, objective_version=version)).status_code < 500
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    assert api.post(PATH, json=SUBMIT).status_code == 404
    assert not calls


@pytest.mark.parametrize("change", [
    {"error": 409}, {"error": 404}, {"actor_id": str(uuid4())}, {"workspace_id": str(uuid4())},
    {"objective_version": 1}, {"objective_id": str(uuid4())}, {"id": str(uuid4())},
])
def test_no_unversioned_fallback_or_foreign_receipt(service, change):
    api, receipt, calls = service
    receipt.update(change)
    response = api.post(PATH, json=SUBMIT)
    assert response.status_code >= 400 and "private" not in response.text
    assert calls == ["/rest/v1/rpc/objective_intake", "/rest/v1/rpc/submit_reviewed_aai_execution"]


@pytest.mark.parametrize(("change", "expected"), [
    ({"cancel_requested": True}, "cancellation requested"),
    ({"job_state": "reconciliation_required"}, "reconciliation required"),
    ({"job_state": "succeeded", "execution_status": "limited"}, "capability unavailable"),
    ({"job_state": "succeeded", "execution_success": True}, "review execution outcome"),
    ({"job_state": "succeeded", "execution_status": "executed", "execution_success": 1}, "review execution outcome"),
    ({"job_state": "succeeded", "execution_status": "executed", "execution_success": True}, "execution succeeded"),
    ({"job_state": "succeeded", "execution_status": "executed", "execution_success": False}, "execution incomplete"),
    ({"objective_version": None, "job_state": "succeeded", "execution_status": "executed",
      "execution_success": True}, "revision unconfirmed · review execution outcome"),
])
def test_worker_success_is_distinct_from_execution_success(change, expected):
    label = run_summary(dict(RUN, **change), WORKSPACE, OWNER, OBJECTIVE, OBJECTIVE)
    assert label.endswith(expected) and "private" not in label


@pytest.mark.parametrize("change", [{"status": "pending"}, {"job_state": "unknown"}, {"job_id": 12},
                                     {"objective_version": False}, {"cancel_requested": "no"}])
def test_rejects_inconsistent_run_evidence(change):
    with pytest.raises(HTTPException):
        run_summary(dict(RUN, **change), WORKSPACE, OWNER, OBJECTIVE, OBJECTIVE)

@pytest.mark.parametrize("scope", [
    {"interpretation_only": True}, {"constraints": ["Keep private"]}, {"exclusions": ["No counts"]},
    {"deadline": "2020-01-01T00:00:00Z"}, {"ceilings": {"cpu_millis": 1}},
    {"ceilings": {"artifact_bytes": 16383}}, {"missing_inputs": [{"id": "extra", "question": "Which file?"}]},
])
def test_unhandled_review_requirements_never_consume_a_queue_slot(service, scope):
    api, receipt, calls = service
    receipt["scope_change"] = scope
    response = api.post(PATH, json=SUBMIT)
    assert response.status_code == 409
    assert calls == ["/rest/v1/rpc/objective_intake"]


def test_admission_accepts_exact_artifact_bound_and_future_deadline(service):
    api, receipt, _ = service
    receipt["scope_change"] = dict(ceilings={"artifact_bytes": 16384}, deadline="2099-01-01T00:00:00Z")
    assert api.post(PATH, json=SUBMIT).status_code == 200
