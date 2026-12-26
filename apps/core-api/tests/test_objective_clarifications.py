"""Review retained objective answers using caller-scoped PostgREST fixtures."""
from copy import deepcopy
from hashlib import sha256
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
    intake.update(ceilings={"local_output_tokens": 400})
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
        if name == "read_gemini_chat":
            turn = next(t for t in turns if t["reference"]["id"] == params["p_id"])
            return httpx.Response(200, json=turn["run"])
        assert params["p_id"] == ROOT
        if name == "objective_release_clarifications":
            return httpx.Response(200, json=row["_release"])
        if name == "objective_candidate_review":
            if "_review" not in row:
                return httpx.Response(404)
            return httpx.Response(200, json=row["_review"])
        if name == "objective_turn_choices":
            return httpx.Response(200, json=dict(COMMAND, actor_id=ACTOR, version=4, choices=[{k:v for k,v in t.items() if k != "run"} for t in turns]))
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


ANCHOR, THREAD = str(uuid4()), str(uuid4())


@pytest.fixture
def conversation(service, monkeypatch):
    api, row, calls, turns = service
    row["intake"].update(conversation_anchor=ANCHOR)
    monkeypatch.setattr("objective_candidates.caller_allowed", lambda *_: True)
    for i, (key, content) in enumerate([(ANCHOR, "today"), (SECOND, "other notes"), (FIRST, "Summarize findings")]):
        stamp = f"2026-01-01T00:00:0{3-i}Z"
        turns.append(dict(reference=dict(id=key, version=f"{ANCHOR}/{THREAD}", kind="conversation_turn",
                                         digest=sha256(content.encode()).hexdigest()), created_at=stamp,
                          run=dict(id=key, workspace_id=WORKSPACE, actor_id=ACTOR, kind="gemini_chat",
                                   state="succeeded", prompt="Private prompt", model_id="models/fixture",
                                   max_output=100, created_at=stamp, expires_at="2099-01-01T00:00:00Z",
                                   error_code=None, answer_state="available", answer=content,
                                   usage=dict(input_tokens=8, output_tokens=6, total_tokens=14, cost_status="zero_verified"))))
    return api, row, calls, turns


def test_authorized_discovery_ranks_distinct_verified_answers(conversation):
    api, _, calls, turns = conversation
    for op, key in (("discover_candidates", "candidates"), ("rank_candidates", "ranked_candidates")):
        result = api.post(PATH, json=dict(HISTORY, operation=op))
        assert result.status_code == 200 and "Private prompt" not in result.text
        assert result.json()["id"] == ROOT and not result.json()["execution_authorized"]
        choices = result.json()[key]
        assert [c["candidate_turn_id"] for c in choices] == [FIRST, SECOND]
        assert choices[0]["word_overlap"] == 1
        assert choices[0]["reference"] == turns[-1]["reference"]
    assert all(name in {"objective_intake", "objective_turn_choices", "read_gemini_chat"} for name, _ in calls)


def test_metadata_discovery_keeps_distinct_references_and_never_reads_answers(conversation, monkeypatch):
    api, _, calls, turns = conversation
    monkeypatch.setattr("objective_candidates.caller_allowed", lambda *_: False)
    turns.pop(0)
    result = api.post(PATH, json=dict(HISTORY, operation="discover_candidates")).json()
    assert result["anchor_index"] is None and result["candidate_count"] == 2
    assert all("candidate_text_preview" not in c for c in result["candidates"])
    assert api.post(PATH, json=dict(HISTORY, operation="preview_candidate", candidate_turn_id=FIRST)).status_code == 403
    assert not any(name == "read_gemini_chat" for name, _ in calls)


def test_compare_preserves_order_and_does_not_fetch_unrelated_turns(conversation):
    api, _, calls, turns = conversation
    result = api.post(PATH, json=dict(HISTORY, operation="compare_candidates", candidate_ids=[FIRST, ROOT, SECOND]))
    assert result.status_code == 200
    first, missing, second = result.json()["comparison"]
    assert first["candidate_text_preview"] == "Summarize findings" and not missing["available"]
    assert second["created_at"] == turns[1]["created_at"]
    assert {p["p_id"] for n, p in calls if n == "read_gemini_chat"} == {FIRST, SECOND}
    assert api.post(PATH, json=dict(HISTORY, operation="compare_candidates", candidate_ids=[FIRST, FIRST])).status_code == 400


@pytest.mark.parametrize("change", [dict(actor_id=SECOND), dict(workspace_id=SECOND), dict(id=SECOND),
                                    dict(answer="Other text"), dict(created_at=STAMP), dict(expires_at=STAMP)])
def test_preview_requires_current_actor_thread_digest_and_time(conversation, change):
    api, _, _, turns = conversation
    request = dict(HISTORY, operation="preview_candidate", candidate_turn_id=FIRST)
    assert api.post(PATH, json=request).json()["candidate_text_preview"] == "Summarize findings"
    turns[-1]["run"].update(change)
    result = api.post(PATH, json=request)
    assert result.status_code == 409 and "Other text" not in result.text


@pytest.mark.parametrize("change", [dict(id=ANCHOR), dict(version=f"{ANCHOR}/{ROOT}"), dict(kind="artifact"),
                                    dict(version=f"{ROOT}/{THREAD}"), dict(digest="fake")])
def test_invalid_turn_metadata_denies_entire_snapshot(conversation, change):
    api, _, calls, turns = conversation
    turns[-1]["reference"].update(change)
    result = api.post(PATH, json=dict(HISTORY, operation="discover_candidates"))
    assert result.status_code == 502 and not any(n == "read_gemini_chat" for n, _ in calls)


def test_ambiguity_uses_objective_scope_and_rejects_unbound_anchor(conversation):
    api, row, *_ = conversation
    row["intake"]["instructions"] = "Use the previous option"
    result = api.post(PATH, json=dict(HISTORY, operation="detect_ambiguity", candidate_ids=[FIRST, FIRST]))
    assert result.json()["id"] == ROOT and result.json()["ambiguous"]
    assert api.post(PATH, json=dict(HISTORY, operation="discover_candidates", anchor_turn_id=ROOT)).status_code == 409


def event(turn, action="candidate_selection", previous=None):
    return dict(candidate_id=str(uuid4()), candidate_turn_id=turn["reference"]["id"], action=action,
                previous_candidate_id=previous, created_at=STAMP, reference=turn["reference"], available=True)


def receipt(**values):
    return dict(COMMAND, actor_id=ACTOR, intake_version=4, anchor_turn_id=ANCHOR, execution_authorized=False, **values)


def test_select_correct_and_invalidate_each_use_one_authenticated_transaction(conversation):
    api, row, calls, turns = conversation
    first = event(turns[1])
    row["_review"] = receipt(**first, request_id=REQUEST)
    selected = api.post(PATH, json=dict(HISTORY, operation="clarify_candidate", anchor_turn_id=ANCHOR,
                                       candidate_turn_id=SECOND, selection_reason="Most recent"))
    assert selected.json()["candidate_id"] == first["candidate_id"]
    correction = event(turns[2], "candidate_correction", first["candidate_id"])
    row["_review"] = receipt(**correction, request_id=ROOT)
    corrected = api.post(PATH, json=dict(HISTORY, request_id=ROOT, operation="correct_candidate",
                          previous_candidate_id=first["candidate_id"], candidate_turn_id=FIRST, anchor_turn_id=ANCHOR,
                          candidate_text_digest=turns[2]["reference"]["digest"], candidate_text_preview="invented"))
    assert corrected.json()["state"] == "candidate_corrected"
    assert "invented" not in str(calls)
    withdrawal = event(turns[2], "candidate_invalidation", correction["candidate_id"])
    row["_review"] = receipt(**withdrawal, request_id=FIRST)
    revoked = api.post(PATH, json=dict(HISTORY, operation="invalidate_candidate", request_id=FIRST,
                       candidate_id=correction["candidate_id"], reason="No longer applicable"))
    assert revoked.json()["candidate_id"] == correction["candidate_id"]
    assert revoked.json()["execution_authorized"] is False
    assert [n for n, _ in calls] == ["objective_candidate_review"] * 3
    assert [p["p_request"] for _, p in calls] == [REQUEST, ROOT, FIRST]
    row["_review"] = receipt(events=[first, correction, withdrawal])
    summary = api.post(PATH, json=dict(HISTORY, operation="retrieve_candidates")).json()
    assert summary["selected_candidates"] == []
    assert summary["corrected_candidates"] == [first]
    assert summary["invalidated_candidates"] == [correction]
    assert api.post(PATH, json=dict(HISTORY, operation="replan_candidate")).status_code == 409


@pytest.mark.parametrize("bad", [dict(actor_id=FIRST), dict(execution_authorized=True), dict(intake_version=4.0),
                                 dict(request_id=ROOT), dict(candidate_turn_id=ROOT), dict(anchor_turn_id=SECOND)])
def test_misbound_candidate_receipt_cannot_confirm_mutation(conversation, bad):
    api, row, calls, turns = conversation
    row["_review"] = receipt(**event(turns[1]), request_id=REQUEST)
    row["_review"].update(bad)
    response = api.post(PATH, json=dict(HISTORY, operation="clarify_candidate", anchor_turn_id=ANCHOR,
                                       candidate_turn_id=SECOND, selection_reason="Recent"))
    assert response.status_code == 502 and len(calls) == 1


def test_replan_returns_only_a_reviewable_exact_reference_draft(conversation):
    api, row, calls, turns = conversation
    first = event(turns[1])
    row["_review"] = receipt(events=[first])
    response = api.post(PATH, json=dict(HISTORY, operation="replan_candidate"))
    assert response.status_code == 200 and "other notes" not in response.text
    draft = response.json()
    assert draft["requires_revision"] and not draft["execution_authorized"]
    assert draft["revised_intake"]["sources"] == [turns[1]["reference"]]
    assert draft["revised_plan"]["tasks"][0]["inputs"]["exact_sources"] == [SECOND]
    assert [n for n, _ in calls] == ["objective_candidate_review", "objective_intake"]
    assert "sources" not in row["intake"]
    first["available"] = False
    assert api.post(PATH, json=dict(HISTORY, operation="replan_candidate")).status_code == 409


def test_candidate_history_rejects_double_correction(conversation):
    api, row, _, turns = conversation
    first = event(turns[1])
    correction = event(turns[2], "candidate_correction", first["candidate_id"])
    row["_review"] = receipt(events=[first, correction, event(turns[1], "candidate_invalidation", first["candidate_id"])])
    assert api.post(PATH, json=dict(HISTORY, operation="retrieve_candidates")).status_code == 502


def test_shortlist_read_exposes_only_current_turn_metadata_and_revision_for_review(conversation):
    api, row, calls, turns = conversation
    selected = event(turns[1])
    row["_review"] = receipt(events=[selected], can_select=True)
    response = api.post(PATH, json=dict(COMMAND, operation="read"))
    assert response.status_code == 200 and "other notes" not in response.text
    result = response.json()
    assert not result["execution_authorized"] and not result["intake"].get("sources")
    assert json.loads(result["shortlist_revision"])["sources"] == [turns[1]["reference"]]
    assert result["shortlist_options"][0]["selection"] == selected["candidate_id"]
    assert "selection" not in result["shortlist_options"][1]
    assert calls[-1][1]["p_action"] == "read"
    row["_review"]["can_select"] = False
    selected["available"] = False
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert "shortlist_revision" not in result
    assert len(result["shortlist_options"]) == 1 and "limit" in result["shortlist_notice"]
    assert result["shortlist_options"][0]["label"].startswith("Remove unavailable answer")


def test_missing_shortlist_migration_keeps_individual_attachment_available(conversation):
    api, _, _, _ = conversation
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert result["shortlist_notice"] and not result.get("shortlist_revision")
    assert len(result["reference_choices"]) == 3


RELEASE = dict(HISTORY, operation="clarify_released", anchor="work_1", released_digest="d" * 64,
               answers=dict(optional_extra="Use a line chart"))


@pytest.fixture
def released(service):
    api, row, calls, _ = service
    row.update(state="admitted", execution=dict(proposal_id=FIRST, graph_open=True, state="succeeded"))
    row["intake"]["deliverables"] = [
        dict(id="base", outcome="Report", completion="Summarize", required=True),
        dict(id="extra", outcome="Add chart", completion="Draw chart", required=False)]
    row["_release"] = dict(COMMAND, actor_id=ACTOR, intake_version=4, proposal_id=FIRST,
                           released_digest=RELEASE["released_digest"], released_preserved=True, execution_authorized=False)
    return api, row["_release"], calls


def test_optional_release_review_and_saved_answer(released):
    api, proof, calls = released
    proof.update(questions=[dict(anchor="work_1", key="optional_extra", outcome="Add chart")], saved=[])
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert result["release_notes"][0]["answer"] == ""
    assert calls[-1][1]["p_request"] is None
    proof.update(questions=[], saved=[dict(anchor="work_1", answers=RELEASE["answers"])])
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert result["release_notes"][0]["answer"] == "Use a line chart"
    proof.update(proposal_id=SECOND)
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert "release_notes" not in result and result["release_notice"]


def test_note_submission_cannot_launch_or_revise(released):
    api, proof, calls = released
    proof.update(request_id=REQUEST, replay_id=SECOND, anchor="work_1")
    result = api.post(PATH, json=RELEASE).json()
    assert result["id"] == ROOT and result["replay_id"] == SECOND
    assert result["released_preserved"] and not result["execution_authorized"]
    assert calls == [("objective_release_clarifications", dict(p_workspace=WORKSPACE, p_id=ROOT, p_version=4,
        p_request=REQUEST, p_anchor="work_1", p_digest="d" * 64, p_answers=RELEASE["answers"]))]


@pytest.mark.parametrize("change", [dict(released_preserved=False), dict(actor_id=SECOND), dict(anchor="work_2"),
                                    dict(request_id=ROOT), dict(released_digest="a"*64), dict(execution_authorized=True)])
def test_untrusted_release_receipt(released, change):
    api, proof, calls = released
    proof.update(request_id=REQUEST, replay_id=SECOND, anchor="work_1")
    proof.update(change)
    assert api.post(PATH, json=RELEASE).status_code == 502 and len(calls) == 1


@pytest.mark.parametrize("change", [dict(answers={"optional_extra": "é"*201}), dict(answers={"optional_extra": " "}),
                                    dict(anchor="finish"), dict(answers={"optional_extra": "A", "optional_b": "B"})])
def test_invalid_release_note_never_reaches_sql(released, change):
    api, _, calls = released
    assert api.post(PATH, json={**RELEASE, **change}).status_code == 400
    assert not calls


def test_deadline_change_retains_verbatim_answers_without_new_receipts(service):
    api, row, *_ = service
    row["intake"].pop("ceilings")
    row["intake"]["deadline"] = "2099-01-01T00:00:00Z"
    row["intake"]["missing_inputs"][1]["question"] = "New length?"
    row["answers"]["style"] = "Table"
    row["state"] = "ready_for_planning"
    result = api.post(PATH, json=HISTORY).json()
    current, earlier = result["clarification_history"]
    assert earlier["active_keys"] == ["style"] and earlier["version"] == 2
    assert current["active_keys"] == ["size"]
    row["answers"]["style"] = "Changed without a receipt"
    assert api.post(PATH, json=HISTORY).status_code == 502


def test_later_revision_suggests_original_version_after_carry(service):
    api, row, *_ = service
    previous = deepcopy(row["intake_history"][0]["intake"])
    previous["deadline"] = "2099-01-01T00:00:00Z"
    row["intake_history"].append(dict(previous_version=3, intake=previous, clarifications=[]))
    row["answers"] = {}
    row["clarifications"] = []
    result = api.post(PATH, json=dict(COMMAND, operation="read")).json()
    assert result["previous_answers"]["style"] == {"version": 2, "answer": "Table"}
    assert result["previous_answers"]["size"] == {"version": 2, "answer": "Short"}
