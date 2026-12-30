"""Exercise the caller API with private storage and tool receipts simulated."""
from hashlib import sha256
import json
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from aai_deliverables import result_text
from main import create_app
from objective_intake import SaveToolDraft

PATH = "/v1/intelligence/objectives"
WORKSPACE, ACTOR, ROOT, PLAN, JOB = [str(uuid4()) for _ in range(5)]
SCOPE = dict(workspace_id=WORKSPACE, id=ROOT)
DRAFT = dict(SCOPE, operation="save_tool_draft", task="revision_report", original="a\r\nb", revised="b c d")
WHEN = "2026-12-26T11:00:00Z"


@pytest.mark.parametrize("original,revised", [
    ("x", None), (" ", "b"), ("a", " "), ("x"*495, "b"), ("a\x00", "b"),
    ("a\n--- revised ---", "b"), ("a\r", "b"), ("a", "b\n--- revised ---\nc"),
])
def test_refuse_ambiguous_or_oversize_inputs(original, revised):
    with pytest.raises(ValueError):
        SaveToolDraft(**{**DRAFT, "original": original, "revised": revised}).submission()


def test_limits_and_existing_shortcuts():
    data = dict(DRAFT, original="a"*494, revised="b")
    assert len(SaveToolDraft(**data).submission().intake.deliverables[-1].operation.input) == 512
    data.update(task="line_diff")
    assert len(SaveToolDraft(**data).submission().intake.deliverables) == 1
    data.update(task="summary", revised=None)
    pair = SaveToolDraft(**data).submission().intake.deliverables
    assert [(d.operation.tool, d.after) for d in pair] == [("text_stats", []), ("sha256", [])]


@pytest.mark.parametrize("task", ["revision_report", "revision_report_sha256", "revision_report_optional_sha256"])
def test_review_revision_and_refuse_disputed_publish(monkeypatch, task):
    expanded = task != "revision_report"
    optional = task == "revision_report_optional_sha256"
    size = 5 if expanded else 3
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    objective = dict(SCOPE, actor_id=ACTOR, state="ready_for_planning", version=1, cancelled_at=None)
    scope = dict(workspace_id=WORKSPACE, actor_id=ACTOR, objective_id=ROOT)
    request = dict(scope, id=ROOT, objective_version=1, attempt=1, job_id=JOB, status="dispatched",
                   job_state="succeeded", cancel_requested=False, execution_status="executed", execution_success=True)
    activity = dict(job_id=JOB, plan_id=PLAN, attempt=1, version=1, width=2, started_at=WHEN,
                    deadline="2026-12-26T11:02:00Z", finished_at="2026-12-26T11:01:00Z", steps=[], events=[])
    snapshot = dict(SCOPE, actor_id=ACTOR, version=1, owner=True, permissions={}, request=request,
                    workers=dict(ready_workers=1, busy_workers=0, observed_at=WHEN), activity=activity,
                    dispatch_markers=size, recorded_steps=size, timeline=[])
    rows, calls = [], []

    def respond(req):
        name = req.url.path.split("/")[-1]
        calls.append(name)
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(req.content)
        assert params["p_workspace"] == WORKSPACE
        if name == "objective_intake":
            assert params["p_id"] == ROOT
            if params["p_operation"] == "submit":
                objective["intake"] = params["p_data"]
            else:
                assert params["p_operation"] == "read"
            value = objective
        elif name == "objective_source_options":
            value = dict(workspace_id=WORKSPACE, actor_id=ACTOR, sources=[])
        elif name == "objective_tool_review":
            value = snapshot
        else:
            assert name == "read_deliverable_artifacts" and params["p_objective_id"] == ROOT
            value = rows
        return httpx.Response(200, json=value)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        response = api.post(PATH, json=dict(DRAFT, task=task))
        assert response.status_code == 200, response.text
        view = response.json()
        assert view["execution_authorized"] is False and view["tool_run_blocker"] is None
        assert calls.count("objective_intake") == 1 and "objective_tool_review" not in calls
        assert view["intake"]["privacy"] == "local_only"
        outputs = view["intake"]["deliverables"]
        versions = ["a\nb", "b c d"]
        inputs = versions * (2 if expanded else 1) + ["a\nb\n--- revised ---\nb c d"]
        assert [o["operation"]["input"] for o in outputs] == inputs
        assert [o["required"] for o in outputs] == ([True, True, False, False, True] if optional else [True] * size)
        assert outputs[-1]["after"] == [o["id"] for o in outputs[:-1] if o["required"]]
        results = [dict(words=2, characters=3, lines=2, bytes=3), dict(words=3, characters=5, lines=1, bytes=5)]
        if expanded:
            assert [o["id"] for o in outputs[2:4]] == ["original_sha256", "revised_sha256"]
            results.extend(dict(sha256=sha256(text.encode()).hexdigest()) for text in versions)
        results.append(dict(added=1, removed=2, unchanged=0))
        common = dict(scope, plan_id=PLAN, version=1, status="draft", created_at=WHEN)
        outcomes = []
        for i, (output, result) in enumerate(zip(outputs, results, strict=True)):
            key, tool = output["id"], output["operation"]["tool"]
            activity["steps"].append(dict(id=key, after=output["after"], agent=f"agent_{PLAN[:8]}_{i}",
                tool=tool, required=output["required"], retry=False, marked=True, status="completed", duration_ms=i, tokens=0, vram_mb=0))
            snapshot["timeline"].append(dict(step=key, capability=tool, marked_at=WHEN, outcome="completed", duration_ms=i))
            identity, digest = str(uuid4()), str(i)*64
            success = dict(success=True, step_status="completed", required=output["required"])
            rows.append(dict(common, id=identity, title=output["outcome"], artifact_kind="intermediate",
                step_id=key, deliverable_id=key, content_digest=digest,
                content=dict(success, objective_version=1, step_id=key, result=result)))
            outcomes.append(dict(success, deliverable_id=key, artifact_id=identity, digest=digest))
        rows.append(dict(common, id=str(uuid4()), title="Summary", artifact_kind="final", content_digest="a"*64,
            content=dict(plan_id=PLAN, objective_id=ROOT, objective_version=1, steps_total=size, steps_succeeded=size,
                         deliverable_outcomes=outcomes, step_artifacts_saved=True, execution_complete=True)))
        read = dict(SCOPE, operation="review_tools", version=1)
        response = api.post(PATH, json=read)
        assert response.status_code == 200, response.text
        final = response.json()["tool_review"]["results"][0]
        assert final["publishable"] and "Net change · +1 word · +2 characters · -1 line · +2 bytes" in final["answer"]
        assert "b c d" not in final["answer"]
        assert "Original lines 1–2 → revised line 1" in final["answer"]
        publish = dict(read, operation="publish_tool_result", plan_id=PLAN, artifact_id=final["id"],
                       artifact_version=1, digest=final["digest"], confirmed=True)
        for field, changed in (("cancel_requested", True), ("execution_success", False),
                               ("execution_success", None), ("execution_success", 1)):
            original = request[field]
            request[field] = changed
            disputed = api.post(PATH, json=read).json()["tool_review"]
            assert "Publication unavailable" in disputed["summary"]
            assert len(disputed["results"]) == size + 1
            assert not any(item["publishable"] for item in disputed["results"])
            assert api.post(PATH, json=publish).status_code == 409
            assert calls[-1] == "objective_tool_review" and "publish_reviewed_tool_result" not in calls
            request[field] = original
        request.update(job_state="running", execution_status=None, execution_success=None)
        assert api.post(PATH, json=publish).status_code == 409
        assert calls[-1] == "objective_tool_review"
        request.update(job_state="succeeded", execution_status="executed", execution_success=True)
        if expanded:
            assert "LF-normalized UTF-8 text differs." in final["answer"]
            assert all(r["sha256"] in final["answer"] for r in results[2:4])
            rows[2]["content"]["result"], rows[3]["content"]["result"] = results[3], results[2]
            assert "results" not in api.post(PATH, json=read).json()["tool_review"]
            rows[2]["content"]["result"], rows[3]["content"]["result"] = results[2], results[3]
        if optional:
            # One or both digests can be unavailable, but each skipped step
            # still needs an exact, linked outcome and no dispatch marker.
            for i in (3, 2):
                request["execution_success"] = False
                activity["steps"][i].update(status="skipped", marked=False, agent=None, tool=None)
                snapshot["timeline"].pop(i)
                snapshot.update(dispatch_markers=i + 1, recorded_steps=i + 1)
                rows[i]["content"].update(success=False, result=None, step_status="skipped")
                outcomes[i].update(success=False, step_status="skipped")
                rows[-1]["content"].update(execution_complete=False, steps_succeeded=i + 1)
                final = api.post(PATH, json=read).json()["tool_review"]["results"][0]
                assert final["publishable"] and "Required work is complete" in final["answer"]
                assert "Net change · +1 word" in final["answer"] and "SHA-256 comparison unavailable" in final["answer"]
                assert "LF-normalized UTF-8 text" not in final["answer"]
                assert results[i]["sha256"] not in final["answer"]
            outcomes[2]["digest"] = "9"*64
            assert "results" not in api.post(PATH, json=read).json()["tool_review"]
            outcomes[2]["digest"] = rows[2]["content_digest"]
        # A structurally plausible comparison with matching line totals can
        # nevertheless claim an unchanged line that the inputs do not share.
        results[-1].update(added=0, removed=1, unchanged=1)
        assert "results" not in api.post(PATH, json=read).json()["tool_review"]
        command = dict(read, operation="publish_tool_result", plan_id=PLAN, artifact_id=final["id"],
                       artifact_version=1, digest=final["digest"], confirmed=True)
        assert api.post(PATH, json=command).status_code == 502
        assert "publish_reviewed_tool_result" not in calls
        results[-1].update(added=1, removed=2, unchanged=0)
        results[-1]["removed"] = 1
        assert "results" not in api.post(PATH, json=read).json()["tool_review"]
        results[-1]["removed"] = 2
        # Both counters completed, but the timing receipts were swapped.
        snapshot["timeline"][0]["duration_ms"], snapshot["timeline"][1]["duration_ms"] = 1, 0
        assert api.post(PATH, json=command).status_code == 502
        assert calls[-1] == "objective_tool_review"


def test_single_word_and_line_counts_in_original_and_recovered_results():
    assert result_text("text_stats", dict(words=1, lines=1, characters=1, bytes=1)) == (
        "1 word · 1 character · 1 line · 1 UTF-8 byte")
    assert result_text("line_diff", dict(added=1, removed=1, unchanged=0)) == (
        "1 line added · 1 removed · 0 unchanged")
    assert result_text("text_stats", dict(words=0, lines=2, characters=2, bytes=2)) == (
        "0 words · 2 characters · 2 lines · 2 UTF-8 bytes")
