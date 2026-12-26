"""Review retained objective answers using caller-scoped PostgREST fixtures."""
from copy import deepcopy
import json
from uuid import uuid4

from fastapi.testclient import TestClient
import httpx
import pytest

from main import create_app

WORKSPACE, ACTOR, ROOT, REQUEST, FIRST, SECOND = [str(uuid4()) for _ in range(6)]
PATH = "/v1/intelligence/objectives"
COMMAND = dict(workspace_id=WORKSPACE, id=ROOT)
HISTORY = dict(COMMAND, operation="clarification_history", request_id=REQUEST, version=4)
STAMP = "2026-01-01T00:00:00Z"


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    intake = dict(instructions="Summarize findings", surface="chat", privacy="local_only",
                  missing_inputs=[dict(id="style", question="Which format?"), dict(id="size", question="Length?")])
    prior = dict(intake=deepcopy(intake), previous_version=2,
                 clarifications=[dict(previous_version=1, answers=dict(style="Table", size="Short"),
                                      request_id=FIRST, received_at=STAMP)])
    row = dict(COMMAND, actor_id=ACTOR, state="clarification_required", intake=intake, version=4,
               answers=dict(size="Long"), intake_history=[prior],
               clarifications=[dict(previous_version=3, request_id=SECOND, received_at=STAMP, answers=dict(size="Long"))])
    calls = []
    turns = []

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        name = request.url.path.split("/")[-1]
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(request.content)
        assert params["p_workspace"] == WORKSPACE
        calls.append((name, params))
        if name == "objective_source_options":
            return httpx.Response(200, json=dict(actor_id=ACTOR, workspace_id=WORKSPACE, sources=[]))
        assert params["p_id"] == ROOT
        if name == "objective_turn_choices":
            return httpx.Response(200, json=dict(COMMAND, actor_id=ACTOR, version=4, choices=turns))
        assert name == "objective_intake" and params["p_operation"] == "read"
        return httpx.Response(200, json=row)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, row, calls, turns


def test_clarification_receipts_span_revisions_without_writing(service):
    api, _, calls, _ = service
    response = api.post(PATH, json=HISTORY)
    assert response.status_code == 200
    result = response.json()
    assert result["id"] == ROOT and result["history_count"] == 2
    assert result["execution_authorized"] is False
    current, prior = result["clarification_history"]
    assert current["current"] and current["answers"] == {"size": "Long"} and current["version"] == 4
    assert prior["questions"]["style"] == "Which format?" and prior["version"] == 2 and not prior["current"]
    assert [name for name, _ in calls] == ["objective_intake"]


def test_only_unanswered_identical_questions_can_be_reviewed(service):
    api, row, calls, _ = service
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert result["previous_answers"] == {"style": {"version": 2, "answer": "Table"}}
    assert result["answers"] == {"size": "Long"} and not result["execution_authorized"]
    assert [name for name, _ in calls] == ["objective_intake", "objective_source_options"]
    row["intake"]["missing_inputs"][0]["question"] = "Which audience?"
    assert "previous_answers" not in api.post(PATH, json=dict(COMMAND, operation="read")).json()


@pytest.mark.parametrize("update", [dict(privacy="review_hosted"), dict(instructions="Another task"),
                                    dict(constraints=["No tables"]), dict(conversation_anchor=FIRST)])
def test_changed_contract_suppresses_reuse(service, update):
    api, row, *_ = service
    row["intake"].update(update)
    assert "previous_answers" not in api.post(PATH, json=dict(COMMAND, operation="read")).json()


@pytest.mark.parametrize("update,code", [(dict(actor_id=FIRST), 502), (dict(workspace_id=FIRST), 502),
                                        (dict(id=REQUEST), 502), (dict(version=4.0), 409), (dict(version=5), 409),
                                        (dict(state="cancelled"), 409), (dict(intake=None), 409),
                                        (dict(clarifications=[]), 502), (dict(answers={}), 502)])
def test_unavailable_history_never_becomes_empty_success(service, update, code):
    api, row, *_ = service
    row.update(update)
    result = api.post(PATH, json=HISTORY)
    assert result.status_code == code and "Table" not in result.text


@pytest.mark.parametrize("update", [dict(request_id=SECOND), dict(previous_version=2), dict(answers={"unknown": "x"}),
                                    dict(received_at="invalid"), dict(answers={"style": " "})])
def test_invalid_old_receipt_does_not_hide_current_intake(service, update):
    api, row, *_ = service
    row["intake_history"][0]["clarifications"][0].update(update)
    assert api.post(PATH, json=HISTORY).status_code == 502
    current = api.post(PATH, json=dict(COMMAND, operation="read"))
    assert current.status_code == 200 and "previous_answers" not in current.json()
