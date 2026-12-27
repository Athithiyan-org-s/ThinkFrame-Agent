"""Exercise both caller routes against the artifact RPC shapes, without a live store."""
from hashlib import sha256
import json
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

WORKSPACE, OWNER, OBJECTIVE, PLAN, STEP, FINAL = [str(uuid4()) for _ in range(6)]
QUERY = {"workspace_id": WORKSPACE, "objective_id": OBJECTIVE, "version": 3}
PATH = "/v1/aai/deliverables"
ARTIFACTS = "/v1/aai/artifacts"
WHEN = "2026-12-22T00:00:00Z"
DIGEST = "d" * 64
RECEIPT = sha256(f"{STEP}:{DIGEST}:1".encode()).hexdigest()
PUBLISH = dict(QUERY, operation="publish", artifact_id=STEP, artifact_version=1, content_digest=DIGEST)


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    objective = dict(QUERY, id=OBJECTIVE, actor_id=OWNER, state="ready_for_planning",
                     cancelled_at=None, intake={"instructions": "private prompt"})
    step = dict(QUERY, actor_id=OWNER, id=STEP, plan_id=PLAN, version=1, status="draft",
                created_at=WHEN, artifact_kind="intermediate", content_digest=DIGEST,
                title="<b>Saved result</b>", step_id="a", deliverable_id="a",
                provenance={"args": "private args"},
                content={"step_id": "a", "success": False, "error": "private error"})
    outcome = dict(deliverable_id="a", success=False, artifact_id=STEP, digest=DIGEST)
    final = dict(step, id=FINAL, artifact_kind="final", step_id=None, deliverable_id=None,
                 content=dict(plan_id=PLAN, objective_id=OBJECTIVE, steps_total=1, steps_succeeded=0,
                              deliverable_outcomes=[outcome], step_artifacts_saved=True, execution_complete=False))
    rows = [final, step]
    receipt = dict(outcome="PUBLISHED", artifact_id=STEP, receipt_digest=RECEIPT)
    calls = []
    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        path = request.url.path.split("/")[-1]
        calls.append(path)
        if path == "user":
            return httpx.Response(200, json={"id": OWNER})
        if path == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=OWNER, status="active", role="member")])
        command = json.loads(request.content)
        assert command["p_workspace"] == WORKSPACE
        if path == "objective_intake":
            assert command["p_id"] == OBJECTIVE and command["p_operation"] == "read"
            return httpx.Response(200, json=objective)
        if path == "read_aai_execution_request":
            assert command["p_id"] == OBJECTIVE and command["p_limit"] == 1
            return httpx.Response(200, json=dict(workspace_id=WORKSPACE, actor_id=OWNER,
                                  objective_id=OBJECTIVE, id=OBJECTIVE, objective_version=2, status="pending",
                                  config={"output": "private"}))
        if path == "read_deliverable_artifacts":
            assert command["p_objective_id"] == OBJECTIVE and command["p_limit"] == 50
            if rows and isinstance(rows[0], bytes):
                return httpx.Response(200, content=rows[0])
            return httpx.Response(200, json=rows)
        assert path == "publish_deliverable_artifact" and command["p_artifact_id"] == STEP
        return httpx.Response(200, json=receipt)
    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, rows, objective, receipt, calls


def test_scoped_summary_and_review(service):
    api, rows, _, _, calls = service
    response = api.post(PATH, json=QUERY)
    assert response.status_code == 200 and response.headers["cache-control"] == "no-store"
    assert response.json()["run_summary"] == "Autonomous run · revision 2 · pending"
    assert response.json()["items"][0]["steps_succeeded"] == 0
    assert "private" not in response.text and '"content"' not in response.text
    details = api.post(ARTIFACTS, json=dict(QUERY, operation="read"))
    assert details.json()[1]["content"] == rows[1]["content"] and "private args" not in details.text
    rows[1]["status"] = "revoked"
    items = api.post(PATH, json=QUERY).json()["items"]
    assert len(items) == 1 and "steps_total" not in items[0]
    assert api.post(PATH, json=PUBLISH).status_code >= 400
    assert "publish_deliverable_artifact" not in calls


@pytest.mark.parametrize("change", [{"plan_id": str(uuid4())}, {"content_digest": "0" * 64},
                                     {"content": {"step_id": "a", "success": True}}])
def test_no_inferred_completion(service, change):
    api, rows, *_ = service
    rows[1].update(change)
    assert "steps_succeeded" not in api.post(PATH, json=QUERY).json()["items"][0]


@pytest.mark.parametrize("change", [{"actor_id": str(uuid4())}, {"workspace_id": str(uuid4())},
                                     {"objective_id": str(uuid4())}, {"id": FINAL},
                                     {"publication_receipt_digest": RECEIPT}, {"version": True}])
def test_foreign_or_malformed(service, change):
    api, rows, *_ = service
    rows[1].update(change)
    response = api.post(PATH, json=QUERY)
    assert response.status_code >= 500 and "private" not in response.text


@pytest.mark.parametrize("change", [{"version": 4}, {"version": True}, {"cancelled_at": WHEN},
                                     {"state": "expired"}, {"intake": None}])
def test_inactive_revision_blocks_read_and_publish(service, change):
    api, _, objective, _, calls = service
    objective.update(change)
    assert api.post(ARTIFACTS, json=PUBLISH).status_code >= 400
    assert calls[-1] == "objective_intake"


def test_receipt_binding_and_replay(service):
    api, rows, _, receipt, calls = service
    for change in ({"content_digest": "0"*64}, {"artifact_version": 2}, {"artifact_id": str(uuid4())}):
        assert api.post(ARTIFACTS, json={**PUBLISH, **change}).status_code == 409
    assert "publish_deliverable_artifact" not in calls
    assert api.post(ARTIFACTS, json=PUBLISH).json() == receipt
    receipt.pop("artifact_id")
    receipt.update(outcome="ALREADY_PUBLISHED")
    assert api.post(ARTIFACTS, json=PUBLISH).json()["receipt_digest"] == RECEIPT
    receipt.update(receipt_digest="a"*64)
    assert api.post(ARTIFACTS, json=PUBLISH).status_code == 409
    rows[1].update(status="published", published_at=WHEN, publication_receipt_digest="a"*64)
    assert api.post(PATH, json=QUERY).status_code == 502
    rows[1].update(publication_receipt_digest=RECEIPT)
    assert api.post(PATH, json=QUERY).json()["items"][1]["publication_receipt_digest"] == RECEIPT


def test_no_hosted_access_or_anonymous_reads(service, monkeypatch):
    api, *_, calls = service
    assert api.post(PATH, json=QUERY, headers={"Authorization": ""}).status_code == 401
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    assert api.post(PATH, json=QUERY).status_code == 404
    assert not calls


def test_compatibility_review_escapes_titles_and_checks_identity(service):
    from web_ai import deliverable_review
    from fastapi import HTTPException
    api, rows, *_ = service
    page = api.post(PATH, json=QUERY).json()
    html = deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    assert "0 of 1" in html and "&lt;b&gt;" in html and "<b>" not in html
    with pytest.raises(HTTPException):
        deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 4)
    page["items"][0]["actor_id"] = str(uuid4())
    with pytest.raises(HTTPException):
        deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    rows.clear()
    assert "No recent results" in deliverable_review(api.post(PATH, json=QUERY).json(), WORKSPACE, OWNER, OBJECTIVE, 3)


@pytest.mark.parametrize("status", ["skipped", "failed", "completed"])
def test_each_status_needs_matching_step_and_synthesis_evidence(service, status):
    from fastapi import HTTPException
    from web_ai import deliverable_review

    api, rows, *_ = service
    summary, step = (row["content"] for row in rows)
    detail = summary["deliverable_outcomes"][0]
    success = status == "completed"
    summary.update(steps_succeeded=int(success), execution_complete=success)
    detail.update(step_status=status, success=success)
    step.update(step_status=status, success=success)
    page = api.post(PATH, json=QUERY).json()
    item = page["items"][0]
    failed, skipped = int(status == "failed"), int(status == "skipped")
    assert (item["steps_failed"], item["steps_skipped"]) == (failed, skipped)
    assert "content" not in item and "step_status" not in item
    assert f"{failed} failed · {skipped} skipped" in deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    item["steps_skipped"] = True
    with pytest.raises(HTTPException):
        deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    detail.update(step_status="completed" if not success else "failed")
    assert "steps_total" not in api.post(PATH, json=QUERY).json()["items"][0]
    step["step_status"] = detail["step_status"]
    assert "steps_skipped" not in api.post(PATH, json=QUERY).json()["items"][0]


def test_legacy_or_missing_status_cannot_invent_skip_counts(service):
    api, rows, *_ = service
    old = api.post(PATH, json=QUERY).json()["items"][0]
    assert old["steps_total"] == 1 and "steps_skipped" not in old and "steps_failed" not in old
    rows[1]["content"]["step_status"] = "failed"
    assert "steps_total" not in api.post(PATH, json=QUERY).json()["items"][0]


def reviewed(rows, revision=2):
    summary, step = (row["content"] for row in rows)
    summary["objective_version"] = revision
    step.update(objective_version=revision, required=True, step_status="failed")
    summary["deliverable_outcomes"][0].update(required=True, step_status="failed")


def test_history_keeps_revision_but_cannot_publish_old_draft(service):
    from web_ai import deliverable_review
    api, rows, _, receipt, calls = service
    reviewed(rows)
    page = api.post(PATH, json=QUERY).json()
    assert page["items"][1]["objective_version"] == 2
    assert page["items"][1]["version"] == 1
    assert "private" not in str(page)
    html = deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    assert "objective revision 2" in html and "0 of 1 required steps succeeded" in html
    assert api.post(ARTIFACTS, json=PUBLISH).status_code == 409
    assert "publish_deliverable_artifact" not in calls
    reviewed(rows, 3)
    assert api.post(ARTIFACTS, json=PUBLISH).json() == receipt
    receipt.update(outcome="STALE_REVISION")
    assert api.post(ARTIFACTS, json=PUBLISH).status_code == 409


@pytest.mark.parametrize("revision", [0, True, None, "3", 4, 17])
def test_unconfirmed_revision_cannot_publish(service, revision):
    api, rows, _, _, calls = service
    reviewed(rows, revision)
    assert api.post(PATH, json=QUERY).status_code in (409, 502)
    assert api.post(ARTIFACTS, json=PUBLISH).status_code in (409, 502)
    assert "publish_deliverable_artifact" not in calls


@pytest.mark.parametrize("change", [{"objective_version": 1}, {"required": False}, {"required": 1}])
def test_mixed_revision_or_requirement_invalidates_counts(service, change):
    api, rows, *_ = service
    reviewed(rows)
    rows[1]["content"].update(change)
    item = api.post(PATH, json=QUERY).json()["items"][0]
    assert "required_total" not in item and "steps_total" not in item


def test_required_steps_satisfied_with_optional_failure(service):
    from fastapi import HTTPException
    from web_ai import deliverable_review
    api, rows, *_ = service
    reviewed(rows)
    summary = rows[0]["content"]
    optional = summary["deliverable_outcomes"][0]
    rows[1]["content"]["required"] = optional["required"] = False
    saved = str(uuid4())
    rows.append(dict(rows[1], id=saved, deliverable_id="b", step_id="b", content_digest="f"*64,
                     content=dict(step_id="b", required=True, success=True, step_status="completed", objective_version=2)))
    summary.update(steps_total=2, steps_succeeded=1)
    summary["deliverable_outcomes"].append(dict(deliverable_id="b", success=True, step_status="completed",
                                                required=True, artifact_id=saved, digest="f"*64))
    page = api.post(PATH, json=QUERY).json()
    html = deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)
    assert "1 of 1 required steps succeeded" in html and "1 of 2 linked steps succeeded" in html
    page["items"][0].update(required_total=2, required_succeeded=0)
    with pytest.raises(HTTPException):
        deliverable_review(page, WORKSPACE, OWNER, OBJECTIVE, 3)


@pytest.mark.parametrize("prefix", [b'"success":true,', b'"usage":NaN,', b'"usage":1e400,'])
def test_ambiguous_artifacts_cannot_authorize_publication(service, prefix):
    api, rows, _, _, calls = service
    body = json.dumps(rows).encode().replace(b'"success": false', prefix + b'"success": false')
    rows[:] = [body]
    response = api.post(ARTIFACTS, json=PUBLISH)
    assert response.status_code == 503 and "private" not in response.text
    assert "publish_deliverable_artifact" not in calls
