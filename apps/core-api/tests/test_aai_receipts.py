"""Dependency release must follow scoped step persistence."""
import asyncio
from types import SimpleNamespace
from uuid import uuid4

import pytest

from aai_execution import AAIExecutionEngine, ExecutionReceiptError
from aai_pipeline import AAIOrchestrator, StructuredPlan
from durable_worker import JobFailure


class Ledger:
    parallel_limit = 2

    def __init__(self):
        self.workspace, self.actor = uuid4(), uuid4()
        self.events, self.drafts = [], []
        self.failed = None
        self.fault = None
        self.first_id = str(uuid4())

    async def run_sandbox(self, step):
        self.events.append(("run", step["id"]))
        await asyncio.sleep(0)
        return SimpleNamespace(success=self.failed != step["id"], result={}, error="DENIED")

    async def record_execution_step(self, **row):
        key = row["step_id"]
        self.events.append((row["status"], key))
        receipt = dict(step_id=self.first_id if key == "a" else str(uuid4()),
                       step_id_str=key, plan_id=row["plan_id"], status=row["status"], state="recorded")
        if key == "b":
            if self.fault == "ownership":
                raise JobFailure("AAI_LEASE_LOST")
            if self.fault == "duplicate":
                receipt["step_id"] = self.first_id
            if self.fault in receipt:
                receipt[self.fault] = "foreign"
        return receipt

    async def record_deliverable_artifact(self, **row):
        self.drafts.append(row)
        return dict(artifact_id=str(uuid4()), status="draft",
                    content_digest="bad" if self.fault == "digest" else "a" * 64)


def execute(ledger):
    deps = {"a": [], "b": [], "join": ["a", "b"], "tail": ["join"]}
    steps = [dict(id=key, depends_on=parents, source="rust", capability="text_stats")
             for key, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(ledger.workspace), str(ledger.actor),
                          steps, deps, 0, 0)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    engine = AAIExecutionEngine(ledger)
    try:
        return asyncio.run(engine.execute_plan(plan, agents, graph, budget))
    finally:
        assert not engine._fence._fences


def test_parallel_wave_persisted_before_join():
    ledger = Ledger()
    result = execute(ledger)
    assert result["success"] and result["evaluation"]["recorded_steps"] == 4
    assert ledger.events[:5] == [("run", "a"), ("run", "b"), ("completed", "a"),
                                 ("completed", "b"), ("run", "join")]
    assert ledger.drafts[-1]["content"]["execution_complete"]


def test_failure_blocks_descendants_but_records_independent_branch():
    ledger = Ledger()
    ledger.failed = "a"
    assert not execute(ledger)["success"]
    assert ledger.events[2:] == [("failed", "a"), ("completed", "b"),
                                 ("skipped", "join"), ("skipped", "tail")]


@pytest.mark.parametrize("fault", ["step_id", "plan_id", "step_id_str", "status", "state", "duplicate", "ownership"])
def test_receipt_failure_stops_scheduling(fault):
    ledger = Ledger()
    ledger.fault = fault
    with pytest.raises(JobFailure if fault == "ownership" else ExecutionReceiptError):
        execute(ledger)
    assert ("run", "join") not in ledger.events and not ledger.drafts


def test_invalid_artifact_digest_prevents_final_synthesis():
    ledger = Ledger()
    ledger.fault = "digest"
    assert not execute(ledger)["success"]
    assert [item["artifact_kind"] for item in ledger.drafts] == ["intermediate"]
