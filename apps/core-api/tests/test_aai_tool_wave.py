"""Claim-to-artifact exercise with simulated PostgREST and framed sandbox IO."""
import asyncio
import json
from types import SimpleNamespace
from uuid import uuid4

import httpx
import pytest

from aai_pipeline import CapabilityRegistry
from aai_worker import AAIRPC, make_aai_handler
from durable_worker import JobFailure, WorkerStore


@pytest.mark.parametrize("scenario", ["success", "before_write", "lost_reply", "partial", "text", "interpret"])
def test_tool_wave(monkeypatch, scenario):
    worker = uuid4()
    job = SimpleNamespace(id=uuid4(), workspace_id=uuid4(), actor_id=uuid4(), resource_id=uuid4(), fence=2)
    binding = WorkerStore.binding(job, worker)
    ids = dict(workspace_id=str(job.workspace_id), actor_id=str(job.actor_id), objective_id=str(job.resource_id))
    intake = dict(surface="agent_studio", instructions="Count the words", deliverables=[
        dict(id=key, outcome="Count " + key, completion="Return count",
             operation=dict(action="tool", tool="text_stats", input=key)) for key in ("a", "b")
    ])
    if scenario == "interpret":
        intake["interpretation_only"] = True
    if scenario == "text":
        intake.pop("deliverables")
    calls, writes, artifacts = [], [], []
    receipts = {}

    async def sample():
        return dict(cpu_count=2, ram_free_mb=512, sandbox_ready=True)

    async def discover(self):
        return [{"name": "text_stats", "source": "rust"}]

    async def connect(_):
        if scenario == "before_write" or (scenario == "partial" and writes):
            raise OSError("offline")
        reader = asyncio.StreamReader()

        def write(frame):
            request = json.loads(frame[4:])
            writes.append(request["input"])
            if scenario == "lost_reply":
                reader.feed_eof()
                return
            reply = json.dumps(dict(invocation_id=request["invocation_id"], error=None,
                                    data=dict(bytes=1, characters=1, words=1, lines=1))).encode()
            reader.feed_data(len(reply).to_bytes(4, "big") + reply)

        return reader, SimpleNamespace(write=write, drain=lambda: asyncio.sleep(0),
                                       close=lambda: None, wait_closed=lambda: asyncio.sleep(0))

    monkeypatch.setenv("THINKFRAME_RUST_TOOLS_ENABLED", "true")
    monkeypatch.setattr("aai_capacity.sample_capacity", sample)
    monkeypatch.setattr(CapabilityRegistry, "get_all_capabilities", discover)
    monkeypatch.setattr(asyncio, "open_unix_connection", connect)

    def respond(request):
        name = request.url.path.split("/")[-1]
        calls.append(name)
        p = json.loads(request.content)
        plan = p.get("p_plan_id")
        row = dict(state="recorded", plan_id=plan)
        if name == "read_claimed_aai_objective":
            assert p == binding
            row = dict(**ids, id=ids["objective_id"], job_id=str(job.id), worker_id=str(worker),
                       fence=2, objective_version=3, version=3, intake=intake, cancelled_at=None)
        elif name == "manage_aai_capability_fence":
            row = dict(job_fence=2, job_id=str(job.id), worker_id=str(worker), resource_id=p["p_resource"],
                       execution_id=p["p_plan"], fence_id=p["p_token"], state="acquired" if p["p_acquire"] else "released")
        elif name == "heartbeat_durable_job":
            row = "RENEWED"
        elif name == "record_deliverable_artifact":
            artifacts.append(p)
            row = dict(artifact_id=str(uuid4()), content_digest="b"*64, status="draft")
        elif name == "record_execution_step":
            row.update(step_id=str(uuid4()), step_id_str=p["p_step_id"], status=p["p_status"])
            receipts[p["p_step_id"]] = row["step_id"]
        elif name == "record_agent_identity":
            row.update(identity_id=str(uuid4()), agent_id=p["p_agent_id"], role=p["p_role"])
        elif name == "record_structured_plan":
            row.update(**ids, plan_id=str(uuid4()), plan_id_str=plan, status="validated")
        elif name == "record_root_budget":
            row.update(budget_id=str(uuid4()), total_tokens=p["p_total_tokens"], total_vram_mb=p["p_total_vram_mb"])
        else:
            row.update({
                "record_intent_assessment": {}, "aai_capacity_tick": {"ready": True},
                "validate_dependency_graph": {"valid": True}, "evaluate_capability_eligibility": {"eligible": True},
                "check_runtime_compatibility": {"compatible": True},
                "record_plan_validation": dict(validation_id=str(uuid4()), valid=True),
                "record_plan_revision": dict(revision_id=str(uuid4()), revision_number=1),
                "record_dependency_graph": dict(graph_id=str(uuid4())),
            }[name])
        return httpx.Response(200, json=row)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            rpc = AAIRPC(client, worker)
            return await make_aai_handler(client, {}, WorkerStore(rpc), worker, rpc)(job)

    if scenario == "before_write":
        with pytest.raises(JobFailure, match="AAI_TOOL_UNAVAILABLE") as caught:
            asyncio.run(run())
        assert caught.value.retryable and not writes
        return
    result = asyncio.run(run())
    if scenario in ("text", "interpret"):
        assert result["status"] == "limited" and calls == ["read_claimed_aai_objective"]
        return
    assert result["status"] == "executed" and result["execution"]["success"] is (scenario == "success")
    assert len(writes) == (1 if scenario == "partial" else 2)
    assert len(artifacts) == 3 and all(p["p_provenance"]["claim"] == binding for p in artifacts)
    assert all(p["p_content"]["objective_version"] == 3 for p in artifacts)
    assert {p["p_step_id"]: p["p_provenance"]["execution_step_id"] for p in artifacts[:-1]} == receipts
    assert artifacts[-1]["p_content"]["steps_succeeded"] == {"partial": 1, "success": 2, "lost_reply": 0}[scenario]
    assert calls.count("manage_aai_capability_fence") == 2
