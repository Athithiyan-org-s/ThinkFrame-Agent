"""Only validated step identities and outcomes can explain dependency impact."""
from uuid import uuid4

import pytest

from objective_activity import Activity


def attempt(nodes):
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
    return activity, request, operations


def describe(nodes):
    activity, request, operations = attempt(nodes)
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


def test_elapsed_and_longest_required_path_are_distinct_from_agent_totals():
    from datetime import timedelta
    activity, request, operations = attempt([
        ("start", [], "completed", True),
        ("left", ["start"], "completed", True),
        ("right", ["start"], "completed", True),
        ("join", ["left", "right"], "completed", True),
        ("also", ["join"], "completed", False),
    ])
    request.update(job_state="succeeded", execution_success=True)
    activity.finished_at = activity.started_at + timedelta(microseconds=80_998)
    for step, duration in zip(activity.steps, (3, 6, 8, 1, 40), strict=True):
        step.duration_ms = duration
        step.tokens = 2
        step.vram_mb = 4
    activity.steps[2].agent = activity.steps[0].agent[:-1] + "1"
    report = activity.describe(request, 1, operations)
    lines = report["performance"]
    assert "58 ms summed step time" in report["usage"]
    assert lines == [
        "Elapsed from assignment to job finish · 80 ms",
        "Longest required path by summed step time · 12 ms · start → right → join",
        activity.steps[0].agent + " · text_stats · 4 of 4 outcomes recorded · 4 completed"
        " · 50 ms summed · 8 tokens · 4 MiB peak reported step VRAM",
        activity.steps[2].agent + " · text_stats · 1 of 1 outcomes recorded · 1 completed"
        " · 8 ms summed · 2 tokens · 4 MiB peak reported step VRAM",
    ]
    assert "private input" not in str(report)


@pytest.mark.parametrize("state", [None, "sent", "failed", "skipped"])
def test_no_finished_path_or_invented_totals_when_required_work_is_incomplete(state):
    activity, request, operations = attempt([("first", [], state, True)])
    lines = activity.describe(request, 1, operations)["performance"]
    assert len(lines) == 1 and "0 completed" in lines[0]
    if state in {None, "sent"}:
        assert "0 of 1 outcomes recorded" in lines[0] and "ms" not in lines[0]


def test_zero_duration_path_reaches_join_and_negative_clock_span_is_omitted():
    from datetime import timedelta
    activity, request, operations = attempt([
        ("first", [], "completed", True), ("second", ["first"], "completed", True),
        ("extra", [], "skipped", False),
    ])
    activity.finished_at = activity.started_at - timedelta(seconds=1)
    lines = activity.describe(request, 1, operations)["performance"]
    assert lines[0] == "Longest required path by summed step time · 0 ms · first → second"
    assert not any("Elapsed" in line for line in lines)


def test_queue_timing_uses_only_current_claim_and_ignores_repeated_running_events():
    from datetime import timedelta
    from objective_activity import Transition

    activity, request, operations = attempt([("first", [], None, True)])
    activity.attempt = request["attempt"] = 2

    def event(state, number, ms):
        return Transition(state=state, attempt=number, at=activity.started_at + timedelta(milliseconds=ms))

    activity.events = [event("queued", 0, -100), event("running", 1, -70), event("queued", 1, -50),
                       event("running", 2, -15), event("running", 2, 10)]
    assert activity.describe(request, 1, operations)["performance"][0] == (
        "Attempt 2 · queued to claim 35 ms · claim to assignment 15 ms")
    for events in (activity.events[3:], activity.events[2:4] * 2,
                   [event("queued", 1, -10), event("running", 2, -15)],
                   [event("queued", 1, -10), event("running", 2, 1)]):
        activity.events = events
        assert activity.queue_timing() == []


def test_lost_grant_does_not_reclassify_dispatched_completed_or_failed_work():
    activity, request, operations = attempt([
        ("done", [], "completed", True), ("sent", [], "sent", True),
        ("failed", [], "failed", True), ("blocked", ["failed"], None, True),
        ("pending", ["done"], None, True), ("dependent", ["pending"], None, False),
    ])
    impact = activity.describe(request, 1, operations, active={})["impact"]
    assert impact == ["failed failed. Required · blocked.",
                      "text_stats permission currently missing. Pending steps affected · pending, dependent"]
    assert activity.describe(request, 1, operations, active={"text_stats"})["impact"] == impact[:1]
    request["cancel_requested"] = True
    assert activity.describe(request, 1, operations, active={})["impact"] == impact[:1]


def test_capacity_tracks_live_limits_and_includes_unconfirmed_dispatches():
    activity, request, operations = attempt([
        ("first", [], "completed", True), ("second", [], "sent", True), ("waiting", [], None, False),
    ])
    activity.steps[1].agent = activity.steps[0].agent[:-1] + "1"
    activity.steps[1].tool = operations[1]["operation"]["tool"] = "sha256"
    request["dispatch_slots"] = {"first": {"occupied": 1, "limit": 1}, "second": {"occupied": 2, "limit": 2}}
    report = activity.describe(request, 1, operations)
    assert report["performance"][0] == "Peak reserved slots at dispatch · 2 · observed limit 1–2 · 2 dispatches"
    assert "unconfirmed" in report["steps"][1]
    request["dispatch_slots"]["first"] = {"occupied": 2, "limit": 2}
    assert activity.dispatch_capacity(request) == []


def test_one_reservation_and_unreliable_measurements():
    activity, request, operations = attempt([("first", [], "sent", True)])
    baseline = activity.describe(request, 1, operations)
    sample = {"occupied": 1, "limit": 2}
    request["dispatch_slots"] = {"first": sample}
    assert activity.dispatch_capacity(request) == [
        "Peak reserved slots at dispatch · 1 · observed limit 2 · 1 dispatch"]
    for samples in (None, {}, [], {"other": sample}, {"first": sample, "other": sample},
                    {"first": {**sample, "input": "private"}}, {"first": None},
                    *({"first": {"occupied": value, "limit": limit}} for value, limit in
                      [(True, 1), (1, True), (0, 1), (-1, 1), (2, 2), (1, 3), (1, 0)])):
        request["dispatch_slots"] = samples
        assert activity.describe(request, 1, operations) == baseline


def test_one_agent_cannot_reserve_two_concurrent_dispatches():
    activity, request, _ = attempt([("first", [], "completed", True), ("second", [], "sent", True)])
    request["dispatch_slots"] = {"first": {"occupied": 1, "limit": 2}, "second": {"occupied": 2, "limit": 2}}
    assert activity.dispatch_capacity(request) == []
