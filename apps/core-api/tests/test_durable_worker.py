import asyncio
import json
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from durable_worker import DurableWorker, JobCommitted, JobFailure, WorkerStore, WorkerUnavailable


def fixture():
    now = datetime.now(UTC)
    return {"id": str(uuid4()), "workspace_id": str(uuid4()), "actor_id": str(uuid4()), "kind": "agent_run",
            "resource_id": str(uuid4()), "state": "running", "attempt": 1, "max_attempts": 3, "fence": 1,
            "deadline": (now + timedelta(seconds=30)).isoformat(), "lease_until": (now + timedelta(seconds=5)).isoformat(),
            "effect_started": False, "cancel_requested": False, "result": None, "error_code": None}


def usage_receipt(row, params):
    assert params["p_id"] == row["id"] and params["p_fence"] == row["fence"]
    assert 0 <= params["p_elapsed_ms"] <= 86400000
    return json.dumps({"job_id": row["id"], "fence": row["fence"],
                       "state": "recorded", "receipt_digest": "a" * 64}).encode()


def test_worker_dispatch_and_fenced_result():
    row = fixture()
    calls = []
    async def rpc(name, params):
        calls.append((name, params))
        if name == "record_job_resource_usage":
            return usage_receipt(row, params)
        return json.dumps(row if name == "claim_durable_job" else "SUCCEEDED").encode()
    async def handler(job):
        assert str(job.resource_id) == row["resource_id"]
        return {"fixture": True}
    worker = DurableWorker(WorkerStore(rpc), {"agent_run": handler}, lease_seconds=3)
    assert asyncio.run(worker.run_once())
    assert calls[0][0] == "claim_durable_job"
    name, params = calls[1]
    assert name == "finish_durable_job" and params["p_fence"] == 1
    assert params["p_worker"] == str(worker.id)
    assert params["p_result"] == {"fixture": True}


@pytest.mark.parametrize("field,value", [("state","queued"),("fence",0),("effect_started",True),
                                          ("cancel_requested",True),("kind","workflow_run"),("lease_until",None)])
def test_rejects_unsafe_lease_before_dispatch(field,value):
    row = fixture()
    row[field] = value
    async def rpc(name, params):
        assert name == "claim_durable_job"
        return json.dumps(row).encode()
    async def forbidden(_):
        raise AssertionError("Invalid lease dispatched")
    worker = DurableWorker(WorkerStore(rpc), {"agent_run": forbidden}, lease_seconds=3)
    with pytest.raises(WorkerUnavailable):
        asyncio.run(worker.run_once())


def test_retryable_handler_requests_bounded_retry():
    row = fixture()
    calls = []
    async def rpc(name, params):
        calls.append((name, params))
        if name == "record_job_resource_usage":
            return usage_receipt(row, params)
        return json.dumps(row if name == "claim_durable_job" else "QUEUED").encode()
    async def handler(_):
        raise JobFailure("TEMPORARY", retryable=True)
    assert asyncio.run(DurableWorker(WorkerStore(rpc), {"agent_run": handler}).run_once())
    assert [name for name, _ in calls] == [
        "claim_durable_job", "finish_durable_job", "record_job_resource_usage"]
    assert calls[1][1]["p_outcome"] == "retry"
    assert calls[1][1]["p_error"] == "TEMPORARY"


def test_unknown_finish_outcome_is_never_replayed():
    row = fixture()
    calls = []
    async def rpc(name, params):
        calls.append(name)
        if name == "claim_durable_job":
            return json.dumps(row).encode()
        raise WorkerUnavailable("Outcome unknown")
    async def handler(_):
        return {"fixture": True}
    assert asyncio.run(DurableWorker(WorkerStore(rpc), {"agent_run": handler}).run_once())
    # Observe once, then reconcile only the independent resource receipt.
    assert calls == ["claim_durable_job", "finish_durable_job", "read_durable_job",
                     "record_job_resource_usage", "reconcile_job_resource_usage"]


def test_lost_heartbeat_cancels_handler_and_never_finishes():
    row = fixture()
    calls = []
    async def rpc(name, params):
        calls.append(name)
        if name == "record_job_resource_usage":
            return json.dumps({"job_id": row["id"], "fence": 1, "state": "stale"}).encode()
        return json.dumps(row if name == "claim_durable_job" else "LOST").encode()
    async def handler(_):
        await asyncio.sleep(10)
        return {"stale": True}
    assert asyncio.run(DurableWorker(WorkerStore(rpc), {"agent_run": handler}, lease_seconds=3).run_once())
    assert calls == ["claim_durable_job", "heartbeat_durable_job", "record_job_resource_usage"]


def test_atomic_handler_commit_is_not_finished_twice():
    row = fixture()
    row["kind"] = "knowledge_ingest"
    calls = []
    async def rpc(name, params):
        calls.append((name, params))
        if name == "record_job_resource_usage":
            return usage_receipt(row, params)
        return json.dumps(row).encode()
    async def committed(_):
        raise JobCommitted()
    worker = DurableWorker(WorkerStore(rpc), {"knowledge_ingest": committed}, lease_seconds=3)
    assert asyncio.run(worker.run_once())
    assert [name for name, _ in calls] == ["claim_durable_job", "record_job_resource_usage"]
