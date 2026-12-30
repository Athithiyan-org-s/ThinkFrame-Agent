"""Read-only review of an original objective and one separately confirmed successor."""
import asyncio
import json
from hashlib import sha256
from copy import deepcopy
from uuid import uuid4

import httpx
import pytest

from objective_intake import SaveToolDraft, stored_intake
from objective_tools import ReviewTools, tool_controls

ACTOR, SPACE, ROOT, CHILD = [str(uuid4()) for _ in range(4)]
NOW = "2026-12-27T00:00:00Z"
SCOPE = dict(actor_id=ACTOR, workspace_id=SPACE)
RESULTS = {
    "original": dict(bytes=3, characters=3, lines=2, words=2),
    "revised": dict(bytes=5, characters=5, lines=1, words=3),
    "line_diff": dict(removed=2, added=1, unchanged=0),
}


def run_records(identity, intake, statuses):
    plan, job = str(uuid4()), str(uuid4())
    original = identity == ROOT
    version = 3 if original else 1
    objective = dict(SCOPE, id=identity, version=version, cancelled_at=None, state="ready_for_planning", intake=intake)
    request = dict(SCOPE, objective_id=identity, id=identity, job_id=job, attempt=1, objective_version=version,
                   status="dispatched", job_state="succeeded", execution_status="executed",
                   execution_success=all(status == "completed" for status in statuses), cancel_requested=False)
    activity = dict(plan_id=plan, job_id=job, attempt=1, version=version, width=2, started_at=NOW,
                    deadline="2026-12-27T00:05:00Z", finished_at="2026-12-27T00:01:00Z", steps=[], events=[])
    snapshot = dict(SCOPE, id=identity, version=version, request=request, activity=activity, owner=False,
                    workers=dict(ready_workers=0, busy_workers=0, observed_at=NOW), permissions={}, timeline=[])
    if original:
        snapshot.update(remaining=dict(plan=plan, draft=CHILD, digest="a"*64),
                        recovery=dict(version=version, retained=["original"], actions={"revised": "availability"},
                                      blocked={"line_diff": ["revised"]}))
    base = dict(SCOPE, objective_id=identity, plan_id=plan, title="Private draft", version=1,
                status="draft", created_at=NOW)
    artifacts, links = [], []
    for i, (item, status) in enumerate(zip(intake["deliverables"], statuses, strict=True)):
        key, tool = item["id"], item["operation"]["tool"]
        completed = status == "completed"
        activity["steps"].append(dict(id=key, after=item["after"], required=item["required"], retry=False, marked=completed,
            agent=f"agent_{plan[:8]}_{i}", tool=tool, status=status, duration_ms=i, tokens=0, vram_mb=0))
        if completed:
            snapshot["timeline"].append(dict(step=key, capability=tool, marked_at=NOW, outcome=status, duration_ms=i))
        outcome = dict(required=item["required"], success=completed, step_status=status)
        artifact = dict(base, artifact_kind="intermediate", id=str(uuid4()), content_digest=str(i)*64,
                        step_id=key, deliverable_id=key, content=dict(outcome, step_id=key, objective_version=version,
                            result=deepcopy(RESULTS[key]) if completed else None))
        artifacts.append(artifact)
        links.append(dict(outcome, deliverable_id=key, artifact_id=artifact["id"], digest=artifact["content_digest"]))
    done = len(snapshot["timeline"])
    snapshot.update(dispatch_markers=done, recorded_steps=done)
    artifacts.append(dict(base, id=str(uuid4()), content_digest="f"*64, artifact_kind="final", content=dict(
        plan_id=plan, objective_id=identity, objective_version=version, deliverable_outcomes=links,
        steps_total=len(links), steps_succeeded=done, step_artifacts_saved=True, execution_complete=done == len(links))))
    return objective, snapshot, artifacts


@pytest.fixture
def records():
    draft = SaveToolDraft(workspace_id=SPACE, id=ROOT, operation="save_tool_draft",
                          task="revision_report", original="a\nb", revised="b c d")
    first = stored_intake(draft.submission().intake)
    next_intake = deepcopy(first)
    next_intake["instructions"] = f"Complete the remaining local tool outputs from objective {ROOT}."
    next_intake["deliverables"].pop(0)
    next_intake["deliverables"][-1]["after"] = ["revised"]
    return {ROOT: run_records(ROOT, first, ["completed", "failed", "skipped"]),
            CHILD: run_records(CHILD, next_intake, ["completed", "completed"])}


def controls_for(records, identity):
    def respond(req):
        assert req.headers["authorization"] == "Bearer fixture"
        name = req.url.path.split("/")[-1]
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=SPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(req.content)
        assert params["p_workspace"] == SPACE
        if name == "objective_intake":
            assert params["p_operation"] == "read"
            value = records[params["p_id"]][0]
        elif name == "objective_tool_review":
            value = records[params["p_id"]][1]
        else:
            assert name == "read_deliverable_artifacts"
            value = records[params["p_objective_id"]][2]
        return httpx.Response(200, json=value)

    async def call():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            command = ReviewTools(id=identity, workspace_id=SPACE, version=records[identity][0]["version"],
                                  operation="review_tools")
            return await tool_controls(client, {"authorization": "Bearer fixture"}, ACTOR, command)

    value = asyncio.run(call())
    assert value["execution_authorized"] is False
    return value["tool_review"]


def review(records):
    controls = controls_for(records, ROOT)
    assert len(controls["results"]) == 4 and not controls["results"][0]["publishable"]
    assert all(item["plan"] == records[ROOT][1]["activity"]["plan_id"] for item in controls["results"])
    priority = "Required" if records[ROOT][0]["intake"]["deliverables"][-1]["required"] else "Optional"
    assert controls["activity"]["impact"] == [f"revised failed. {priority} · line_diff."]
    assert controls["remaining"]["draft"] == CHILD and "digest" not in controls
    return controls["remaining"]["overview"]


def test_reconstruct_confirmed_results_in_original_order(records):
    answer = review(records)
    assert "Net change · +1 word · +2 characters · -1 line · +2 bytes" in answer
    assert answer.index("original · original run") < answer.index("revised · recovery run") < answer.index("line_diff · recovery run")
    assert "Original lines 1–2 → revised line 1" in answer
    assert "b c d" not in answer and "Private draft" not in answer
    for _, snapshot, _ in records.values():
        assert snapshot["activity"]["plan_id"] in answer


@pytest.mark.parametrize("case", [
    "edited", "new_version", "foreign", "wrong_snapshot", "wrong_request", "wrong_attempt", "foreign_artifact",
    "missing_final", "mismatched_link", "line_totals", "wrong_words", "dispatch", "cancelled", "recursive", "duplicate", "marked",
])
def test_unconfirmed_successor_keeps_original_history(records, case):
    saved, snapshot, artifacts = records[CHILD]
    if case == "edited":
        saved["intake"]["deliverables"][0]["operation"]["input"] = "different"
    elif case == "new_version":
        saved["version"] = 2
    elif case == "foreign":
        saved["actor_id"] = str(uuid4())
    elif case == "wrong_snapshot":
        snapshot["workspace_id"] = str(uuid4())
    elif case == "wrong_request":
        snapshot["request"]["objective_id"] = ROOT
    elif case == "wrong_attempt":
        snapshot["activity"]["attempt"] = 2
    elif case == "foreign_artifact":
        artifacts[0]["objective_id"] = ROOT
    elif case == "missing_final":
        artifacts.pop()
    elif case == "mismatched_link":
        artifacts[0]["content_digest"] = "a"*64
    elif case == "wrong_words":
        artifacts[0]["content"]["result"]["words"] = 12
    elif case == "line_totals":
        artifacts[1]["content"]["result"]["removed"] = 1
    elif case == "dispatch":
        snapshot["timeline"][0]["duration_ms"] = 9
    elif case == "cancelled":
        saved["cancelled_at"] = NOW
    elif case == "recursive":
        snapshot["remaining"] = records[ROOT][1]["remaining"]
    elif case == "duplicate":
        artifacts[0]["id"] = artifacts[-1]["content"]["deliverable_outcomes"][0]["artifact_id"] = records[ROOT][2][0]["id"]
    elif case == "marked":
        root = records[ROOT][1]
        root["activity"]["steps"][1]["marked"] = True
        root["timeline"].append(dict(step="revised", capability="text_stats", marked_at=NOW, outcome="failed", duration_ms=1))
        root.update(dispatch_markers=2, recorded_steps=2)
    assert review(records).startswith("Combined results unavailable")


def test_draft_and_running_status_are_separate_from_completion(records):
    snapshot = records[CHILD][1]
    snapshot.update(request=None, activity=None, timeline=[], dispatch_markers=0, recorded_steps=0)
    records[CHILD][2].clear()
    assert "No run requested" in review(records)
    snapshot["request"] = dict(SCOPE, objective_id=CHILD, id=CHILD, objective_version=1, status="dispatched",
                               job_id=str(uuid4()), job_state="running", cancel_requested=False)
    assert "running" in review(records)


@pytest.mark.parametrize("required", [True, False])
def test_partial_recovery_does_not_infer_missing_results(records, required):
    root, child = records[ROOT][0]["intake"], records[CHILD][0]["intake"]
    for intake in (root, child):
        intake["deliverables"][-1]["required"] = required
    for _, snapshot, artifacts in records.values():
        snapshot["activity"]["steps"][-1]["required"] = required
        artifacts[-2]["content"]["required"] = required
        artifacts[-1]["content"]["deliverable_outcomes"][-1]["required"] = required
    _, snapshot, artifacts = records[CHILD]
    snapshot["request"]["execution_success"] = False
    snapshot["activity"]["steps"][-1]["status"] = "failed"
    snapshot["timeline"][-1]["outcome"] = "failed"
    artifacts[-2]["content"].update(success=False, step_status="failed", result=None)
    final = artifacts[-1]["content"]
    final.update(execution_complete=False, steps_succeeded=1)
    final["deliverable_outcomes"][-1].update(success=False, step_status="failed")
    answer = review(records)
    assert "2 of 3 steps complete" in answer and "Net change" not in answer
    assert "line_diff · recovery run · failed" in answer
    assert ("Required work remains incomplete." if required else "Required work complete.") in answer


def test_direct_recovery_review_shares_combined_view_only(records):
    # Requests from outside the dashboard can have an independent replay key.
    for _, snapshot, _ in records.values():
        snapshot["request"]["id"] = str(uuid4())
    records[ROOT][1]["activity"]["steps"][1].update(tokens=5, vram_mb=18)
    records[CHILD][1]["activity"]["steps"][1].update(tokens=8, vram_mb=14)
    controls = controls_for(records, CHILD)
    summary = review(records)
    assert controls["original"] == {"id": ROOT, "overview": summary}
    assert "3 tool dispatches" in summary and "4 ms summed step time" in summary
    assert "13 reported tokens" in summary and "18 MiB highest" in summary
    assert len(controls["results"]) == 3
    assert all(item["plan"] == records[CHILD][1]["activity"]["plan_id"] for item in controls["results"])
    assert not set(controls).intersection({"remaining", "digest", "request_id"})


@pytest.mark.parametrize("change", [
    "different_link", "no_link", "expired", "foreign", "new_revision", "wrong_request", "wrong_plan",
    "self", "noncanonical", "changed_input", "missing_receipt", "different_attempt", "cancel_requested",
])
def test_hint_cannot_establish_original_or_hide_child_results(records, change):
    row, snapshot, artifacts = records[ROOT]
    intake = records[CHILD][0]["intake"]
    if change == "different_link":
        snapshot["remaining"]["draft"] = str(uuid4())
    elif change == "no_link":
        del snapshot["remaining"]
    elif change == "expired":
        row["cancelled_at"] = NOW
    elif change == "foreign":
        snapshot["actor_id"] = str(uuid4())
    elif change == "new_revision":
        row["version"] += 1
    elif change == "wrong_request":
        snapshot["request"]["objective_id"] = str(uuid4())
    elif change == "wrong_plan":
        snapshot["remaining"]["plan"] = str(uuid4())
    elif change == "self":
        intake["instructions"] = intake["instructions"].replace(ROOT, CHILD)
    elif change == "noncanonical":
        intake["instructions"] += " Run now."
    elif change == "changed_input":
        row["intake"]["deliverables"][1]["operation"]["input"] = "different"
    elif change == "missing_receipt":
        artifacts.pop()
    elif change == "different_attempt":
        snapshot["activity"]["attempt"] += 1
    elif change == "cancel_requested":
        snapshot["request"]["cancel_requested"] = True
    controls = controls_for(records, CHILD)
    assert "original" not in controls and len(controls["results"]) == 3


def test_live_progress_separates_dispatch_from_completed_work(records):
    _, snapshot, artifacts = records[CHILD]
    snapshot["request"].update(job_state="running", execution_status=None, execution_success=None)
    snapshot["activity"]["finished_at"] = None
    snapshot["activity"]["steps"][1].update(status=None, duration_ms=None, tokens=None, vram_mb=None)
    snapshot["timeline"][1].update(outcome="unconfirmed", duration_ms=None)
    snapshot["recorded_steps"] = 1
    # Artifact reads may have raced ahead of the activity read.
    overview = review(records)
    assert "Retained · original" in overview and "1 of 2 outcomes recorded" in overview
    assert "dispatch recorded, outcome unconfirmed" in overview and "No combined result confirmed" in overview
    assert "Net change" not in overview and "b c d" not in overview
    assert controls_for(records, CHILD)["original"]["overview"] == overview
    snapshot["request"]["cancel_requested"] = True
    assert "cancellation requested" in review(records)
    snapshot["activity"]["steps"][1]["after"] = []
    assert review(records).startswith("Combined results unavailable")


def test_confirm_required_comparison_without_optional_digests_across_two_plans():
    draft = SaveToolDraft(workspace_id=SPACE, id=ROOT, operation="save_tool_draft",
                          task="revision_report_optional_sha256", original="a\nb", revised="b c d")
    first = stored_intake(draft.submission().intake)
    other = deepcopy(first)
    other["instructions"] = f"Complete the remaining local tool outputs from objective {ROOT}."
    other["deliverables"].pop(0)
    other["deliverables"][-1]["after"] = ["revised"]
    records = {ROOT: run_records(ROOT, first, ["completed", "failed", "skipped", "skipped", "skipped"]),
               CHILD: run_records(CHILD, other, ["completed", "skipped", "skipped", "completed"])}
    denied = {"original_sha256": "permission", "revised_sha256": "permission"}
    records[ROOT][1]["recovery"]["actions"].update(denied)
    records[CHILD][1]["recovery"] = dict(version=1, retained=["revised", "line_diff"], actions=denied, blocked={})
    for _, snapshot, _ in records.values():
        for step in snapshot["activity"]["steps"]:
            if step["id"] in denied:
                step.update(tool=None, agent=None)
    overview = controls_for(records, ROOT)["remaining"]["overview"]
    assert overview == controls_for(records, CHILD)["original"]["overview"]
    assert "3 of 5 steps complete · 3 of 3 required" in overview
    assert "Net change · +1 word" in overview and "SHA-256 comparison unavailable" in overview
    assert "LF-normalized UTF-8 text" not in overview and "3 tool dispatches" in overview
    # Skipped outputs still need their own matching records.
    records[CHILD][2].pop(1)
    assert controls_for(records, ROOT)["remaining"]["overview"].startswith("Combined results unavailable")
    assert "original" not in controls_for(records, CHILD)


@pytest.mark.parametrize("state,cancel,advice", [
    ("running", False, "Wait for results"),
    ("running", True, "Cancellation cannot confirm"),
    ("cancelled", False, "Cancellation cannot confirm"),
    ("reconciliation_required", False, "Verify the outcome"),
    ("failed", False, "Verify the outcome"),
])
def test_unconfirmed_dispatch_in_both_reviews(records, state, cancel, advice):
    _, snapshot, artifacts = records[CHILD]
    snapshot["request"].update(job_state=state, cancel_requested=cancel, execution_success=None,
                               execution_status=None)
    snapshot["activity"]["steps"][-1].update(status=None, duration_ms=None, tokens=None, vram_mb=None)
    snapshot["timeline"][-1].update(outcome="unconfirmed", duration_ms=None)
    snapshot["recorded_steps"] -= 1
    del artifacts[-2:]
    controls = controls_for(records, CHILD)
    notice = controls["dispatch_notice"]
    assert notice.startswith("Unconfirmed tool outcomes · line_diff. ") and advice in notice
    assert "revised" not in notice and "b c d" not in notice
    assert notice in review(records)
    assert not set(controls).intersection({"remaining", "digest"})


def test_dispatch_notice_requires_missing_outcomes(records):
    for key in (ROOT, CHILD):
        assert "dispatch_notice" not in controls_for(records, key)


def test_success_cannot_coexist_with_an_unconfirmed_dispatch(records):
    from objective_tools import Snapshot

    _, snapshot, _ = records[CHILD]
    snapshot.update(activity=None, timeline=None, recorded_steps=1)
    legacy = Snapshot.model_validate(snapshot)
    with pytest.raises(ValueError, match="Inconsistent sandbox receipts"):
        legacy.check_evidence([])
    legacy.request["execution_success"] = None
    legacy.check_evidence([])
    assert legacy.dispatch_notice().startswith("Some tool outcomes are unconfirmed.")


def test_pending_grant_impact_refreshes_in_both_reviews(records):
    _, snapshot, _ = records[CHILD]
    snapshot["request"].update(job_state="running", execution_status=None, execution_success=None)
    snapshot.update(timeline=[], dispatch_markers=0, recorded_steps=0, permissions={"line_diff": "2099-01-01T00:00:00Z"})
    snapshot["activity"]["finished_at"] = None
    for step in snapshot["activity"]["steps"]:
        step.update(marked=False, status=None, duration_ms=None, tokens=None, vram_mb=None)
    warning = "text_stats permission currently missing. Pending steps affected · revised, line_diff"
    controls = controls_for(records, CHILD)
    assert controls["activity"]["impact"] == [warning]
    assert warning in controls["original"]["overview"] == review(records)
    snapshot["permissions"]["text_stats"] = "2099-01-01T00:00:00Z"
    assert not controls_for(records, CHILD)["activity"]["impact"]
    assert warning not in review(records)

@pytest.mark.parametrize("changed", ["none", "lost_final", "cancelled", "bad_input", "changed_requirement"])
def test_optional_only_recovery_has_separate_scope_and_requires_original_receipts(changed, monkeypatch):
    draft = SaveToolDraft(workspace_id=SPACE, id=ROOT, operation="save_tool_draft",
                          task="revision_report_optional_sha256", original="a\nb", revised="b c d")
    first = stored_intake(draft.submission().intake)
    second = deepcopy(first)
    second["instructions"] = f"Complete the remaining local tool outputs from objective {ROOT}."
    second["deliverables"] = second["deliverables"][2:4]
    for output in second["deliverables"]:
        output["required"] = True
        monkeypatch.setitem(RESULTS, output["id"], {"sha256": sha256(output["operation"]["input"].encode()).hexdigest()})
    records = {ROOT: run_records(ROOT, first, ["completed", "completed", "skipped", "skipped", "completed"]),
               CHILD: run_records(CHILD, second, ["completed", "completed"])}
    _, snapshot, artifacts = records[ROOT]
    omitted = {"original_sha256": "permission", "revised_sha256": "permission"}
    snapshot["recovery"].update(retained=["original","revised","line_diff"], actions=omitted, blocked={})
    for step in snapshot["activity"]["steps"]:
        if step["id"] in omitted:
            step.update(tool=None, agent=None)
    offer = snapshot["remaining"]
    del offer["draft"]
    offer["intake"] = second
    if changed == "lost_final":
        artifacts.pop()
    if changed == "cancelled":
        snapshot["request"]["cancel_requested"] = True
    if changed in ("lost_final", "cancelled"):
        assert "remaining" not in controls_for(records, ROOT)
        return
    if changed in ("bad_input", "changed_requirement"):
        from fastapi import HTTPException
        if changed == "bad_input":
            second["deliverables"][0]["operation"]["input"] = "foreign"
        else:
            second["deliverables"][0]["required"] = False
        with pytest.raises(HTTPException) as fault:
            controls_for(records, ROOT)
        assert fault.value.status_code == 502
        return
    preview = controls_for(records, ROOT)["remaining"]
    assert "only in the new draft" in preview["notice"]
    assert [json.loads(row)["id"] for row in preview["steps"]] == list(omitted)
    assert all(json.loads(row)["required"] for row in preview["steps"])
    assert not first["deliverables"][2]["required"]
    del offer["intake"]
    offer["draft"] = CHILD
    overview = controls_for(records, ROOT)["remaining"]["overview"]
    assert overview == controls_for(records, CHILD)["original"]["overview"]
    assert "5 of 5 steps complete · 3 of 3 required" in overview and "5 tool dispatches" in overview
    assert "LF-normalized UTF-8 text differs" in overview
