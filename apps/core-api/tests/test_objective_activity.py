"""Only validated step identities and outcomes can explain dependency impact."""
from uuid import uuid4

import pytest

from objective_activity import Activity


def describe(nodes):
    plan, job = str(uuid4()), str(uuid4())
    operations, steps = [], []
    for key, parents, state, required in nodes:
        recorded = state in {"completed", "skipped", "failed"}
        operations.append(dict(id=key, after=parents, required=required,
                               operation=dict(tool="text_stats", input="private input")))
        steps.append(dict(id=key, after=parents, agent=f"agent_{plan[:8]}_0", tool="text_stats",
                          retry=False, required=required, marked=state in {"completed", "sent"},
                          status=state if recorded else None, duration_ms=0 if recorded else None,
                          tokens=0 if recorded else None, vram_mb=0 if recorded else None))
    activity = Activity(job_id=job, plan_id=plan, attempt=1, version=1, width=2,
                        started_at="2026-12-26T12:00:00Z", deadline="2026-12-26T12:05:00Z",
                        finished_at=None, steps=steps, events=[])
    request = dict(job_id=job, objective_version=1, attempt=1, job_state="running")
    return activity.describe(request, 1, operations)["impact"]


def test_branch_join_deduplicates_shared_root_and_preserves_plan_order():
    assert describe([
        ("scan", [], "failed", True),
        ("left", ["scan"], "skipped", True),
        ("right", ["scan"], "skipped", False),
        ("unrelated", [], "completed", True),
        ("review", [], "sent", True),
        ("report", ["left", "right", "review"], None, True),
    ]) == [
        "scan failed. Required · left, report. Optional · right.",
        "review has an unconfirmed dispatch. Required · report.",
    ]


@pytest.mark.parametrize("state", [None, "completed"])
def test_normal_queue_and_confirmed_progress_raise_no_alert(state):
    assert describe([("input", [], state, True), ("next", ["input"], None, True)]) == []


def test_skip_is_not_reported_as_failed_or_dispatched():
    assert describe([("scan", [], "skipped", True), ("output", ["scan"], None, True)]) == [
        "scan was skipped. Required · output."
    ]


def test_impossible_dispatch_is_rejected_before_presenting_impact():
    with pytest.raises(ValueError, match="Unconfirmed dependency"):
        describe([("scan", [], "failed", True), ("output", ["scan"], "sent", True)])
