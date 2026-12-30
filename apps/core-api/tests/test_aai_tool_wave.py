"""Claim-to-artifact exercise with simulated PostgREST and framed sandbox IO."""
import asyncio
from hashlib import sha256
import json
import os
from types import SimpleNamespace
from uuid import uuid4

import httpx
import pytest

from aai_pipeline import CapabilityRegistry
from aai_worker import AAIRPC, make_aai_handler
from durable_worker import JobFailure, WorkerStore
from objective_intake import SaveToolDraft, stored_intake


# Each malformed response must stop the worker at the offending call.
INVALID_PLANNING = {
    "duplicate_grant": ("evaluate_capability_eligibility", b'{"eligible":false,"eligible":true}'),
    "duplicate_graph": ("validate_dependency_graph", b'{"valid":false,"valid":true}'),
    "duplicate_runtime": ("check_runtime_compatibility", b'{"compatible":false,"compatible":true}'),
    "graph_conflict": ("validate_dependency_graph", {"valid": True, "errors": ["cycle"]}),
    "graph_shape": ("validate_dependency_graph", []),
    "runtime_conflict": ("check_runtime_compatibility", {"compatible": True, "reasons": ["offline"]}),
    "runtime_shape": ("check_runtime_compatibility", {"compatible": False, "reasons": "bad"}),
    "optional_unknown": ("evaluate_capability_eligibility", {"eligible": 0}),
    "grant_shape": ("evaluate_capability_eligibility", []),
    "grant_reason": ("evaluate_capability_eligibility", {"eligible": True, "reason": {}}),
    **{f"truncated_{name}": (name, None) for name in (
        "record_plan_validation", "record_structured_plan", "record_plan_revision",
        "record_dependency_graph", "record_root_budget", "record_agent_identity",
    )},
}


@pytest.mark.parametrize("scenario", ["success", "before_write", "lost_reply", "duplicate_outcome", "wrong_error", "duplicate_result", "duplicate_marker", "partial", "text", "interpret",
                                      "report", "blocked", "missing_draft", "wrong_counts", "digests",
                                      "optional_denied", "revoked_before", "revoked_after",
                                      "summary_allowed", "summary_denied", "late_grant", "hashes_allowed", "hashes_denied", "intent_foreign", "intent_invalid",
                                      "intent_missing", "intent_rejected", "intent_count",
                                      "invalid_before", "invalid_after", *INVALID_PLANNING])
def test_tool_wave(monkeypatch, scenario):
    run_wave(monkeypatch, scenario, live=False)


@pytest.mark.skipif(os.environ.get("THINKFRAME_TEST_SANDBOX") != "true",
                    reason="requires a dedicated, running local Rust sandbox")
@pytest.mark.parametrize("scenario", ["summary_allowed", "summary_denied", "late_grant", "report", "digests", "hashes_denied", "revoked_after", "missing_draft"])
def test_live_rust_wave(monkeypatch, scenario):
    run_wave(monkeypatch, scenario, live=True)


def run_wave(monkeypatch, scenario, *, live):
    worker = uuid4()
    job = SimpleNamespace(id=uuid4(), workspace_id=uuid4(), actor_id=uuid4(), resource_id=uuid4(), fence=2)
    binding = WorkerStore.binding(job, worker)
    ids = dict(workspace_id=str(job.workspace_id), actor_id=str(job.actor_id), objective_id=str(job.resource_id))
    intake = dict(surface="agent_studio", instructions="Count the words", deliverables=[
        dict(id=key, outcome="Count " + key, completion="Return count",
             operation=dict(action="tool", tool="text_stats", input=key)) for key in ("a", "b")
    ])
    flexible = scenario in ("hashes_allowed", "hashes_denied")
    report = flexible or scenario in ("report", "blocked", "missing_draft", "digests")
    parents = ["original", "revised"]
    if scenario == "digests":
        parents.extend(["original_sha256", "revised_sha256"])
    summary = scenario in ("summary_allowed", "summary_denied", "late_grant")
    if summary:
        draft = SaveToolDraft(workspace_id=job.workspace_id, id=job.resource_id, operation="save_tool_draft",
                              task="summary_optional_sha256", original="a")
        intake = stored_intake(draft.submission().intake)
    if report:
        task = "revision_report_sha256" if scenario == "digests" else "revision_report"
        draft = SaveToolDraft(workspace_id=job.workspace_id, id=job.resource_id, operation="save_tool_draft",
                              task="revision_report_optional_sha256" if flexible else task,
                              original="a", revised="b")
        intake = stored_intake(draft.submission().intake)
    if scenario in ("optional_denied", "optional_unknown"):
        intake["deliverables"][1].update(required=False, operation=dict(action="tool", tool="sha256", input="b"))
        intake["deliverables"].append(dict(id="tail", outcome="Count more", completion="Return count",
            required=False, after=["b"], operation=dict(action="tool", tool="text_stats", input="c")))
    if scenario == "interpret":
        intake["interpretation_only"] = True
    if scenario == "text":
        intake.pop("deliverables")
    calls, writes, artifacts = [], [], []
    receipts, markers, retries, drafts = {}, {}, [], {}

    async def sample():
        from aai_capacity import _sandbox_ready
        return dict(cpu_count=2, ram_free_mb=512, sandbox_ready=await _sandbox_ready() if live else True)

    async def discover(self):
        return [{"name": name, "source": "rust"} for name in ("text_stats", "line_diff", "sha256")]

    original_connect = getattr(asyncio, "open_unix_connection", None)

    async def connect(path):
        if live:
            if original_connect is None:
                raise RuntimeError("Unix domain sockets unavailable on this platform")
            reader, writer = await original_connect(path)
            send = writer.write

            def observe(frame):
                request = json.loads(frame[4:])
                if request["input"] != "ready":
                    assert request["invocation_id"] in markers.values()
                    if request["name"] == "line_diff":
                        assert set(parents) <= receipts.keys() and "record_fan_in_result" in calls
                    writes.append(request["input"])
                send(frame)

            return reader, SimpleNamespace(write=observe, drain=writer.drain, close=writer.close,
                                           wait_closed=writer.wait_closed)

        if scenario == "before_write" or (scenario == "partial" and writes):
            raise OSError("offline")
        reader = asyncio.StreamReader()

        def write(frame):
            request = json.loads(frame[4:])
            assert request["invocation_id"] in markers.values()
            writes.append(request["input"])
            if scenario == "lost_reply":
                reader.feed_eof()
                return
            data = dict(bytes=1, characters=1, words=1, lines=1)
            error = None
            if scenario == "wrong_counts":
                data["words"] = 9
            if request["name"] == "sha256":
                data = {"sha256": sha256(request["input"].encode()).hexdigest()}
            if request["name"] == "line_diff":
                assert set(parents) <= receipts.keys() and "record_fan_in_result" in calls
                data = dict(added=1, removed=1, unchanged=0)
            elif scenario == "blocked" and request["input"] == "a":
                data, error = None, "INVALID_INPUT"
            reply = json.dumps(dict(invocation_id=request["invocation_id"], error=error, data=data)).encode()
            if scenario == "duplicate_result":
                reply = reply.replace(b'"words": 1', b'"words": 9, "words": 1')
            if scenario == "duplicate_outcome":
                reply = b'{"error":"INVALID_INPUT",' + reply[1:]
            if scenario == "wrong_error":
                reply = json.dumps(dict(invocation_id=request["invocation_id"], error="INVALID_JSON", data=None)).encode()
            reader.feed_data(len(reply).to_bytes(4, "big") + reply)

        return reader, SimpleNamespace(write=write, drain=lambda: asyncio.sleep(0),
                                       close=lambda: None, wait_closed=lambda: asyncio.sleep(0))

    monkeypatch.setenv("THINKFRAME_RUST_TOOLS_ENABLED", "true")
    monkeypatch.setattr("aai_capacity.sample_capacity", sample)
    monkeypatch.setattr(CapabilityRegistry, "get_all_capabilities", discover)
    monkeypatch.setattr(asyncio, "open_unix_connection", connect, raising=False)

    def respond(request):
        name = request.url.path.split("/")[-1]
        calls.append(name)
        if scenario in INVALID_PLANNING and name == INVALID_PLANNING[scenario][0]:
            reply = INVALID_PLANNING[scenario][1]
            if isinstance(reply, bytes):
                return httpx.Response(200, content=reply)
            return httpx.Response(200, content=b"{") if reply is None else httpx.Response(200, json=reply)
        p = json.loads(request.content)
        plan = p.get("p_plan_id")
        row = dict(state="recorded", plan_id=plan)
        if name == "read_claimed_aai_objective":
            assert p == binding
            row = dict(**ids, id=ids["objective_id"], job_id=str(job.id), worker_id=str(worker),
                       fence=2, objective_version=3, version=3, intake=intake, cancelled_at=None,
                       admitted_tools=["text_stats"] if scenario == "late_grant" else ["text_stats","sha256","line_diff"])
        elif name == "record_intent_assessment":
            if scenario == "intent_rejected":
                return httpx.Response(403)
            if scenario == "intent_invalid":
                return httpx.Response(200, content=b"{")
            if scenario == "intent_missing":
                return httpx.Response(200, json={})
            assert p["p_estimated_steps"] == len(intake["deliverables"])
            assert p["p_complexity"] == ("complex" if report else "moderate")
            row = dict(**ids, assessment_id=str(uuid4()), state="recorded",
                       complexity=p["p_complexity"], estimated_steps=p["p_estimated_steps"])
            if scenario == "intent_foreign":
                row["objective_id"] = str(uuid4())
            if scenario == "intent_count":
                row["estimated_steps"] = float(p["p_estimated_steps"])
        elif name == "bind_aai_attempt":
            assert binding.items() <= p.items()
            row = dict(job=str(job.id), fence=2, plan=p["p_plan"], steps=len(intake["deliverables"]), width=p["p_width"])
        elif name in ("begin_aai_sandbox_dispatch", "reserve_aai_preflight_retry"):
            assert binding.items() <= p.items() and p["p_step"] not in markers
            row = dict(job=str(job.id), fence=2, plan=p["p_plan"], step=p["p_step"])
            if name == "begin_aai_sandbox_dispatch":
                markers[p["p_step"]] = p["p_invocation"]
                row.update(worker=str(worker), invocation=p["p_invocation"], capability=p["p_capability"])
                if scenario == "duplicate_marker":
                    return httpx.Response(200, content=b'{"fence":0,' + json.dumps(row).encode()[1:])
            else:
                assert p["p_step"] not in retries
                retries.append(p["p_step"])
                row.update(allowed=True)
        elif name == "evaluate_capability_eligibility":
            denied = ((scenario in ("optional_denied", "hashes_denied", "summary_denied") and p["p_capability_name"] == "sha256")
                      or (scenario == "revoked_before" and "bind_aai_attempt" in calls)
                      or (scenario == "revoked_after" and writes))
            if ((scenario == "invalid_before" and "bind_aai_attempt" in calls)
                    or (scenario == "invalid_after" and writes)):
                return httpx.Response(200, json={"eligible": True, "reason": []})
            row.update(eligible=not denied)
        elif name == "record_delegation":
            assert p["p_child_steps"] == parents and p["p_parent_step_id"] == "line_diff"
            row.update(delegation_id=str(uuid4()), delegation_id_str=p["p_delegation_id"], delegation_type="synthesis")
        elif name == "record_fan_in_result":
            assert {c["step_id"]: c["receipt_id"] for c in p["p_child_results"]} == {
                key: receipts[key] for key in parents}
            row.update(delegation_id=p["p_delegation_id"], fan_in_id=str(uuid4()), success=p["p_success"])
        elif name == "record_replan_trigger":
            assert p["p_context"]["receipts"] == receipts
            if scenario == "optional_denied":
                assert p["p_context"]["actions"] == {"b": "permission"}
                assert p["p_context"]["blocked"] == {"tail": ["b"]}
                assert p["p_context"]["retained"] == ["a"]
            if scenario in ("summary_denied", "late_grant"):
                assert p["p_context"]["actions"] == {"sha256": "permission"}
                assert p["p_context"]["retained"] == ["text_stats"]
            if scenario == "hashes_denied":
                assert p["p_context"]["actions"] == {"original_sha256": "permission", "revised_sha256": "permission"}
                assert p["p_context"]["blocked"] == {}
            if scenario in ("revoked_before", "invalid_before"):
                assert p["p_context"]["actions"] == {"a": "permission", "b": "permission"}
            row.update(trigger_id=str(uuid4()), trigger_type=p["p_trigger_type"])
        elif name == "manage_aai_capability_fence":
            row = dict(job_fence=2, job_id=str(job.id), worker_id=str(worker), resource_id=p["p_resource"],
                       execution_id=p["p_plan"], fence_id=p["p_token"], state="acquired" if p["p_acquire"] else "released")
        elif name == "heartbeat_durable_job":
            row = "RENEWED"
        elif name == "record_deliverable_artifact":
            artifacts.append(p)
            row = dict(artifact_id=str(uuid4()), content_digest="b"*64, status="draft")
        elif name == "record_execution_step":
            if scenario in ("revoked_after", "invalid_after"):
                # A sibling that never dispatched can still record its denial.
                assert p["p_step_id"] not in markers and p["p_status"] == "failed"
                assert p["p_error"] == "AAI_TOOL_DENIED"
            row.update(step_id=str(uuid4()), step_id_str=p["p_step_id"], status=p["p_status"])
            if scenario != "missing_draft" or p["p_step_id"] != "original":
                row["artifact"] = dict(artifact_id=str(uuid4()), content_digest="a"*64, status="draft")
                receipts[p["p_step_id"]] = row["step_id"]
                drafts[p["p_step_id"]] = row["artifact"]["artifact_id"]
        elif name == "record_dependency_graph":
            row.update(graph_id=str(uuid4()), actor_id=p["p_actor"], workspace_id=p["p_workspace"],
                       node_count=len(p["p_nodes"]), edge_count=len(p["p_edges"]))
        elif name == "record_agent_identity":
            row.update(identity_id=str(uuid4()), agent_id=p["p_agent_id"], role=p["p_role"])
        elif name == "record_structured_plan":
            row.update(**ids, plan_id=str(uuid4()), plan_id_str=plan, status="validated")
        elif name == "record_root_budget":
            row.update(budget_id=str(uuid4()), total_tokens=p["p_total_tokens"], total_vram_mb=p["p_total_vram_mb"])
        else:
            row.update({
                "aai_capacity_tick": {"ready": True},
                "validate_dependency_graph": {"valid": True},
                "check_runtime_compatibility": {"compatible": True},
                "record_plan_validation": dict(validation_id=str(uuid4()), valid=True),
                "record_plan_revision": dict(revision_id=str(uuid4()), revision_number=1),
            }[name])
        return httpx.Response(200, json=row)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            rpc = AAIRPC(client, worker)
            return await make_aai_handler(client, {}, WorkerStore(rpc), worker, rpc)(job)

    if scenario in INVALID_PLANNING:
        with pytest.raises(JobFailure, match="AAI_PLAN_UNCONFIRMED") as caught:
            asyncio.run(run())
        assert not caught.value.retryable and calls[-1] == INVALID_PLANNING[scenario][0]
        assert "bind_aai_attempt" not in calls and not markers and not writes and not receipts and not artifacts
        return
    if scenario.startswith("intent_"):
        code = "AAI_PLAN_RPC_REJECTED" if scenario == "intent_rejected" else "AAI_PLAN_UNCONFIRMED"
        with pytest.raises(JobFailure, match=code) as caught:
            asyncio.run(run())
        assert not caught.value.retryable and calls[-1] == "record_intent_assessment"
        assert not markers and not writes and not receipts and not artifacts
        return
    if scenario == "duplicate_marker":
        with pytest.raises(JobFailure, match="AAI_DISPATCH_UNCONFIRMED") as caught:
            asyncio.run(run())
        assert not caught.value.retryable and markers and not writes and not retries and not artifacts
        return
    if scenario in ("lost_reply", "duplicate_outcome", "wrong_error", "duplicate_result", "missing_draft", "wrong_counts", "revoked_after", "invalid_after"):
        code = "AAI_DISPATCH_UNCONFIRMED" if scenario != "missing_draft" else "AAI_STEP_UNCONFIRMED"
        with pytest.raises(JobFailure, match=code) as caught:
            asyncio.run(run())
        assert not caught.value.retryable and not retries and not artifacts
        if scenario in ("revoked_after", "invalid_after"):
            assert 1 <= len(writes) == len(markers) <= 2
            assert set(writes) == markers.keys() and receipts.keys().isdisjoint(markers)
        else:
            assert len(writes) == len(markers) == 2 and "line_diff" not in markers
        return
    result = asyncio.run(run())
    if scenario in ("text", "interpret"):
        assert result["status"] == "limited" and calls == ["read_claimed_aai_objective"]
        return
    success = scenario in ("success", "report", "digests", "hashes_allowed", "summary_allowed")
    assert result["status"] == "executed" and result["execution"]["success"] is success
    assert len(writes) == len(markers) == {
        "hashes_allowed": 5, "hashes_denied": 3,
        "summary_denied": 1, "late_grant": 1, "before_write": 0, "partial": 1, "report": 3, "digests": 5, "revoked_before": 0, "invalid_before": 0, "optional_denied": 1,
    }.get(scenario, 2)
    assert len(retries) == {"before_write": 2, "partial": 1}.get(scenario, 0)
    assert len(artifacts) == 1 and artifacts[0]["p_provenance"]["claim"] == binding
    final = artifacts[0]["p_content"]
    assert final["objective_version"] == 3 and final["steps_total"] == len(intake["deliverables"])
    assert {item["deliverable_id"]: item["artifact_id"] for item in final["deliverable_outcomes"]} == drafts
    assert final["steps_succeeded"] == {
        "hashes_allowed": 5, "hashes_denied": 3,
        "summary_denied": 1, "late_grant": 1, "summary_allowed": 2, "partial": 1, "success": 2, "report": 3, "digests": 5, "blocked": 1, "optional_denied": 1,
    }.get(scenario, 0)
    if summary:
        assert result["execution"]["evaluation"]["required_complete"]
        assert set(markers) == ({"text_stats", "sha256"} if success else {"text_stats"})
        assert [s["required"] for s in final["deliverable_outcomes"]] == [True, False]
    if flexible:
        assert result["execution"]["evaluation"]["required_complete"]
        assert set(parents + ["line_diff"]) <= markers.keys()
        assert [s["required"] for s in final["deliverable_outcomes"]] == [True, True, False, False, True]
    fences = 6 if scenario in ("digests", "hashes_allowed") else 4 if report or scenario == "summary_allowed" else 2
    assert calls.count("manage_aai_capability_fence") == fences
    if not success:
        assert result["execution"]["evaluation"]["recovery"]["state"] == "review"
    if scenario == "blocked":
        assert "line_diff" not in markers and final["deliverable_outcomes"][-1]["step_status"] == "skipped"
    if scenario in ("report", "digests"):
        assert writes[-1] == "a\n--- revised ---\nb"
