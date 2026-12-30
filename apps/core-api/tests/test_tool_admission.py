"""End-to-end review commands with a caller-scoped simulated permission ledger."""
import json
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app
from objective_intake import SaveToolDraft, stored_intake

PATH = "/v1/intelligence/objectives"
ACTOR, WORKSPACE, ROOT = (str(uuid4()) for _ in range(3))
SCOPE = dict(workspace_id=WORKSPACE, id=ROOT)
REVIEW = dict(SCOPE, operation="review_tools", version=1)
UNTIL = "2099-04-05T10:00:00Z"
LATER = "2099-04-05T10:30:00Z"
SUBMIT = "submit_reviewed_aai_execution"
CHANGE = "change_reviewed_aai_permission"


@pytest.fixture
def ledger(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    draft = SaveToolDraft(**SCOPE, operation="save_tool_draft", task="revision_report_sha256",
                          original="private original", revised="private revised")
    intake = stored_intake(draft.submission().intake)
    for step in intake["deliverables"][2:]:
        step["required"] = False
    row = dict(SCOPE, actor_id=ACTOR, state="ready_for_planning", version=1, cancelled_at=None, intake=intake)
    snapshot = dict(SCOPE, actor_id=ACTOR, version=1, owner=True, request=None,
                    workers=dict(ready_workers=1, busy_workers=0, observed_at="2099-04-05T09:00:00Z"),
                    permissions={"text_stats": UNTIL, "line_diff": UNTIL})
    calls = []
    simulated = {"after": None, "conflict": False}

    def respond(req):
        name = req.url.path.split("/")[-1]
        calls.append(name)
        assert req.headers["authorization"] == "Bearer fixture"
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="owner")])
        params = json.loads(req.content)
        assert params["p_workspace"] == WORKSPACE
        if name == "objective_intake":
            assert params["p_id"] == ROOT and params["p_operation"] == "read"
            value = row
        elif name == "objective_tool_review":
            assert params["p_version"] == 1 and params["p_id"] == ROOT
            value = snapshot
        elif name == CHANGE:
            assert params["p_expected_grants"].keys() == snapshot["permissions"].keys()
            assert params["p_capability"] == "sha256" and params["p_version"] == 1 and params["p_id"] == ROOT
            assert params["p_expected_expiry"] == (None if params["p_enabled"] else UNTIL.replace("Z", "+00:00"))
            snapshot["permissions"].pop("sha256", None)
            if simulated["conflict"]:
                return httpx.Response(409)
            if simulated["after"]:
                snapshot["permissions"]["sha256"] = simulated["after"]
            value = dict(capability="sha256", enabled=params["p_enabled"], expires_at=UNTIL)
        else:
            assert name == SUBMIT and params["p_config"] == {}
            assert params["p_version"] == 1 and params["p_id"] == params["p_objective_id"] == ROOT
            assert params["p_expected_grants"].keys() == snapshot["permissions"].keys()
            snapshot["request"] = value = dict(SCOPE, actor_id=ACTOR, objective_id=ROOT,
                                               queued_grants=params["p_expected_grants"],
                                               objective_version=1, status="pending")
        return httpx.Response(200, json=value)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, snapshot, intake, calls, simulated


def review(api):
    response = api.post(PATH, json=REVIEW)
    assert response.status_code == 200, response.text
    assert response.json()["execution_authorized"] is False
    return response.json()["tool_review"]


def permission(controls, name):
    return next(p for p in controls["permissions"] if p["name"] == name)


def queue(api, digest):
    return api.post(PATH, json=dict(REVIEW, operation="queue_tools", confirmed=True, digest=digest))


def test_preview_transitive_optional_impact_and_recheck_at_queue(ledger):
    api, snapshot, intake, calls, _ = ledger
    controls = review(api)
    notes = controls["permission_review"]
    assert "Unavailable · original_sha256 (optional) · sha256 permission missing" in notes
    assert "Unavailable · line_diff (optional) · depends on original_sha256, revised_sha256" in notes
    assert "Dependency level 1 · original (required), revised (required)" in notes
    assert "First required permission expires at 2099-04-05T10:00:00+00:00" in notes
    assert "private" not in str(notes)
    # Worker counts are advisory. A changed optional grant affects the reviewed plan.
    snapshot["workers"]["ready_workers"] = 0
    assert review(api)["digest"] == controls["digest"]
    snapshot["permissions"]["sha256"] = UNTIL
    assert queue(api, controls["digest"]).status_code == 409
    updated = review(api)
    assert "Dependency level 2 · line_diff (optional)" in updated["permission_review"]
    assert "Unavailable" not in str(updated["permission_review"]) and updated["digest"] != controls["digest"]
    snapshot["permissions"]["text_stats"] = LATER
    assert queue(api, updated["digest"]).status_code == 409
    assert SUBMIT not in calls
    approved = review(api)["digest"]
    snapshot["permissions"]["text_stats"] = "2099-04-05T16:00:00+05:30"
    result = queue(api, approved)
    assert result.status_code == 200 and result.json()["tool_review"]["live"] is True
    assert not {"digest", "permission_review"}.intersection(review(api)) and calls.count(SUBMIT) == 1


@pytest.mark.parametrize("case", ["equal", "past", "in_transit", "removed", "deadline"])
def test_expiry_blocks_stale_confirmation(ledger, case):
    api, snapshot, intake, calls, _ = ledger
    grants = snapshot["permissions"]
    if case == "deadline":
        intake["deadline"] = UNTIL
    digest = review(api)["digest"]
    if case == "removed":
        del grants["text_stats"]
    elif case == "in_transit":
        snapshot["workers"]["observed_at"] = "2000-01-01T00:00:00Z"
        grants["text_stats"] = "2000-01-01T01:00:00Z"
    else:
        snapshot["workers"]["observed_at"] = LATER if case == "past" else UNTIL
    controls = review(api)
    assert "digest" not in controls
    assert ("deadline" if case == "deadline" else "text_stats") in controls["blocker"]
    assert not any(item["active"] for item in controls["permissions"] if item["name"] == "text_stats")
    assert queue(api, digest).status_code == 409
    assert SUBMIT not in calls


@pytest.mark.parametrize("enabled,observed,expected", [
    (True, UNTIL, 200), (True, None, 409), (True, LATER, 409), (False, None, 200), (False, UNTIL, 409),
])
def test_permission_receipt_must_agree_with_refreshed_snapshot(ledger, enabled, observed, expected):
    api, snapshot, _, calls, simulated = ledger
    if not enabled:
        snapshot["permissions"]["sha256"] = UNTIL
    digest = permission(review(api), "sha256")["digest"]
    simulated["after"] = observed
    calls.clear()
    response = api.post(PATH, json=dict(REVIEW, operation="tool_permission", capability="sha256",
                                        enabled=enabled, confirmed=True, digest=digest))
    assert response.status_code == expected, response.text
    assert calls.count(CHANGE) == 1 and calls.count("objective_tool_review") == 2
    assert SUBMIT not in calls


def test_missing_required_grant_traces_descendants_even_with_an_independent_grant(ledger):
    api, snapshot, intake, calls, _ = ledger
    before = review(api)["digest"]
    snapshot["permissions"] = {"line_diff": UNTIL, "sha256": LATER}
    controls = review(api)
    notes = controls["permission_review"]
    assert "Unavailable · original (required) · text_stats permission missing" in notes
    assert "Unavailable · line_diff (optional) · depends on original, revised" in notes
    assert "Dependency level 1 · original_sha256 (optional), revised_sha256 (optional)" in notes
    assert "digest" not in controls and not any("First required" in note for note in notes)
    assert queue(api, before).status_code == 409 and SUBMIT not in calls


def test_deadline_is_independent_of_permission_expiry(ledger):
    api, snapshot, intake, calls, _ = ledger
    intake["deadline"] = "2099-04-05T09:15:00Z"
    controls = review(api)
    assert "Objective deadline · 2099-04-05T09:15:00+00:00" in controls["permission_review"]
    snapshot["workers"]["observed_at"] = intake["deadline"]
    latest = review(api)
    assert all(item["active"] for item in latest["permissions"] if item["name"] != "sha256")
    assert "deadline" in latest["blocker"] and "digest" not in latest
    assert queue(api, controls["digest"]).status_code == 409 and SUBMIT not in calls

def test_permission_preview_traces_the_whole_plan_without_inputs(ledger):
    api, snapshot, _, calls, _ = ledger
    controls = review(api)
    grant = permission(controls, "sha256")
    assert "Optional · original_sha256, revised_sha256, line_diff" in grant["impact"]
    assert "Required · original, revised" in permission(controls, "text_stats")["impact"]
    assert "line_diff" not in permission(controls, "text_stats")["impact"]
    assert "private" not in str(controls["permissions"])
    assert grant["digest"] != controls["digest"]
    snapshot["permissions"]["sha256"] = UNTIL
    revoke = permission(review(api), "text_stats")
    assert "Optional · line_diff" in revoke["impact"]
    snapshot["owner"] = False
    assert all("impact" not in p and "digest" not in p for p in review(api)["permissions"])
    assert CHANGE not in calls and SUBMIT not in calls


@pytest.mark.parametrize("case", ["target", "sibling", "direction", "other_tool", "queue",
                                   "input", "missing", "expired", "renewed", "owner", "race"])
def test_changed_permission_does_not_replay_or_overwrite(ledger, case):
    api, snapshot, intake, calls, simulated = ledger
    enabled = case not in {"expired", "renewed"}
    if not enabled:
        snapshot["permissions"]["sha256"] = UNTIL
    controls = review(api)
    digest = permission(controls, "sha256")["digest"]
    if case in ("target", "renewed"):
        snapshot["permissions"]["sha256"] = LATER
    elif case == "sibling":
        snapshot["permissions"]["line_diff"] = LATER
    elif case == "direction":
        enabled = False
    elif case == "other_tool":
        digest = permission(controls, "line_diff")["digest"]
    elif case == "queue":
        digest = controls["digest"]
    elif case == "input":
        intake["deliverables"][0]["operation"]["input"] = "changed"
    elif case == "missing":
        digest = None
    elif case == "expired":
        snapshot["workers"]["observed_at"] = UNTIL
    elif case == "owner":
        snapshot["owner"] = False
    elif case == "race":
        simulated["conflict"] = True
    response = api.post(PATH, json=dict(REVIEW, operation="tool_permission", capability="sha256",
                                        enabled=enabled, confirmed=True, digest=digest))
    assert response.status_code == (403 if case == "owner" else 409), response.text
    assert calls.count(CHANGE) == int(case == "race")
    assert SUBMIT not in calls and "set_aai_sandbox_permission" not in calls


def test_permissions_include_indirect_blockers_and_first_expiring_sibling(ledger):
    api, snapshot, intake, calls, _ = ledger
    snapshot["permissions"] = {}
    steps = intake["deliverables"]
    steps[2]["after"] = ["original"]
    steps[3]["after"] = ["original", "revised"]
    steps[4]["after"] = ["original_sha256", "revised_sha256"]
    notes = review(api)["permission_review"]
    assert "line_diff · Missing permissions · line_diff, sha256, text_stats" in notes
    assert "original_sha256, revised_sha256 · Missing permissions · sha256, text_stats" in notes
    snapshot["permissions"] = dict(text_stats=UNTIL, sha256=UNTIL, line_diff=LATER)
    notes = review(api)["permission_review"]
    assert ("original_sha256, revised_sha256, line_diff · First expiry · sha256, text_stats "
            "at 2099-04-05T10:00:00+00:00") in notes
    intake["deadline"] = UNTIL
    assert any("line_diff · Deadline and permission expiry coincide" in n for n in review(api)["permission_review"])
    intake["deadline"] = "2099-04-05T09:30:00Z"
    assert any("line_diff · Objective deadline comes first" in n for n in review(api)["permission_review"])
    assert CHANGE not in calls and SUBMIT not in calls


def test_grants_cannot_fix_non_sandbox_ancestors(ledger):
    api, _, intake, _, _ = ledger
    del intake["deliverables"][2]["operation"]
    notes = review(api)["permission_review"]
    windows = notes[notes.index("Permission limits including prerequisites") + 1:]
    assert "revised_sha256 · Missing permissions · sha256" in windows
    assert "original_sha256" not in str(windows) and "line_diff" not in str(windows)


@pytest.mark.parametrize("field,value", [
    ("deadline", LATER), ("ceilings", {"artifact_bytes": 65536}),
    ("instructions", "Review the revised draft only."), ("privacy", "review_hosted"),
])
def test_changed_scope_invalidates_both_confirmations_even_with_same_version(ledger, field, value):
    api, _, intake, calls, _ = ledger
    intake["deadline"] = UNTIL
    controls = review(api)
    intake["deadline"] = "2099-04-05T15:30:00+05:30"
    assert review(api)["digest"] == controls["digest"]
    intake[field] = value
    assert queue(api, controls["digest"]).status_code == 409
    change = dict(REVIEW, operation="tool_permission", capability="sha256", enabled=True,
                  confirmed=True, digest=permission(controls, "sha256")["digest"])
    assert api.post(PATH, json=change).status_code == 409
    assert CHANGE not in calls and SUBMIT not in calls

def test_new_and_replaced_grants_do_not_expand_a_pending_run(ledger):
    api, snapshot, _, calls, _ = ledger
    result = queue(api, review(api)["digest"])
    assert result.status_code == 200
    snapshot["permissions"].update(sha256=LATER, text_stats=LATER)
    controls = review(api)
    assert "Outside this run when queued · sha256" in controls["queue_notice"]
    assert "replaced · text_stats" in controls["queue_notice"]
    assert permission(controls, "sha256")["active"]
    assert calls.count(SUBMIT) == 1 and CHANGE not in calls
    snapshot["request"].update(status="cancelled")
    assert "queue_notice" not in review(api)


@pytest.mark.parametrize("grants", [True, {"text_stats": 0}, {"other": UNTIL}, {"text_stats": "2026-01-01"}])
def test_invalid_admission_evidence_prevents_changes(ledger, grants):
    api, snapshot, _, calls, _ = ledger
    snapshot["request"] = dict(SCOPE, actor_id=ACTOR, objective_id=ROOT, objective_version=1,
                               status="pending", queued_grants=grants)
    assert api.post(PATH, json=REVIEW).status_code == 502
    assert SUBMIT not in calls and CHANGE not in calls
