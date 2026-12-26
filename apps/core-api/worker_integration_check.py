"""Actual competing workers and restart recovery against disposable PostgreSQL."""
import asyncio
import json
import os
import secrets
from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

import httpx

from durable_worker import DurableWorker, JobFailure, WorkerRPC, WorkerStore
from quota_integration_check import require_disposable_origin


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


async def main():
    origin = os.environ["SUPABASE_URL"]
    require_disposable_origin(origin)
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted", "Disposable runner required")
    service = os.environ["CORE_TEST_SERVICE_KEY"]
    public = os.environ["SUPABASE_PUBLIC_KEY"]
    async with httpx.AsyncClient(base_url=origin, timeout=10, trust_env=False,
                                follow_redirects=False, headers={"apikey": service, "Authorization": "Bearer " + service}) as db:
        rpc = WorkerRPC(db)
        store = WorkerStore(rpc)
        email = "worker-" + secrets.token_hex(16) + "@example.test"
        password = secrets.token_urlsafe(32)
        created = await db.post("/auth/v1/admin/users", json={"email": email, "password": password, "email_confirm": True})
        require(created.is_success, "Worker fixture account creation failed")
        actor = created.json()["id"]
        workspaces = await db.get("/rest/v1/workspaces", params={"select": "id", "created_by": "eq." + actor, "kind": "eq.personal"})
        require(workspaces.is_success and len(workspaces.json()) == 1, "Worker fixture workspace missing")
        workspace = workspaces.json()[0]["id"]
        caller = await db.post("/auth/v1/token", params={"grant_type": "password"},
                               headers={"apikey": public, "Authorization": "Bearer " + public},
                               json={"email": email, "password": password})
        require(caller.is_success, "Worker fixture authentication failed")
        caller_headers = {"apikey": public, "Authorization": "Bearer " + caller.json()["access_token"]}

        async def enqueue(kind="chat_response"):
            job_id = uuid4()
            params = {"p_id": str(job_id), "p_workspace": workspace, "p_actor": actor, "p_kind": kind,
                      "p_resource": str(uuid4()), "p_deadline": (datetime.now(UTC) + timedelta(minutes=3)).isoformat(),
                      "p_max_attempts": 3}
            first, second = await asyncio.gather(rpc("enqueue_durable_job", params), rpc("enqueue_durable_job", params))
            require(json.loads(first)["id"] == json.loads(second)["id"] == str(job_id), "Concurrent duplicate creation")
            return job_id

        job = await enqueue()
        one, two = uuid4(), uuid4()
        claims = await asyncio.gather(store.claim(one, 2, ("chat_response",)), store.claim(two, 2, ("chat_response",)))
        require(sum(item is not None for item in claims) == 1, "Competing workers duplicate claim")
        first = next(item for item in claims if item is not None)
        owner = one if claims[0] is not None else two
        other = two if owner == one else one
        require(first.id == job and first.fence == 1, "Incorrect initial fence")
        require(not await store.heartbeat(first, other, 2), "Wrong worker renewed lease")
        # Simulate a crashed process by abandoning the lease; a replacement worker reconnects.
        await asyncio.sleep(2.2)
        require(json.loads(await rpc("reap_durable_jobs", {"p_limit": 10})) == 1, "Expired job was not requeued")
        await asyncio.sleep(2.2)
        async with httpx.AsyncClient(base_url=origin, timeout=10, trust_env=False, follow_redirects=False,
                                    headers={"apikey": service, "Authorization": "Bearer " + service}) as replacement:
            recovered_store = WorkerStore(WorkerRPC(replacement))
            successor = await recovered_store.claim(other, 10, ("chat_response",))
            require(successor is not None and successor.id == job and successor.fence == 2, "Restart fencing failed")
            require(await store.finish(first, owner, "succeeded", {"stale": True}) == "LOST", "Stale completion accepted")
            require(await recovered_store.finish(successor, other, "succeeded", {"deterministic": True}) == "SUCCEEDED", "Recovery did not settle")
        persisted = await store.read(job)
        require(persisted is not None and persisted.result == {"deterministic": True}, "Recovered result not durable")

        # Execute through the actual engine, not merely a SQL claim test.
        job = await enqueue("comparison")
        executions = []
        async def handler(lease):
            executions.append(lease.id)
            await asyncio.sleep(0.2)
            return {"resource_id": str(lease.resource_id), "fixture": True}
        a = DurableWorker(store, {"comparison": handler}, lease_seconds=3)
        b = DurableWorker(store, {"comparison": handler}, lease_seconds=3)
        worked = await asyncio.gather(a.run_once(), b.run_once())
        require(sum(worked) == 1 and executions == [job], "Competing worker handlers dispatched twice")
        persisted = await store.read(job)
        require(persisted is not None and persisted.state == "succeeded", "Worker result not settled")

        job = await enqueue("agent_run")
        entered = asyncio.Event()
        async def cancellable(lease):
            require(lease.id == job, "Wrong cancellation job")
            entered.set()
            await asyncio.sleep(30)
            return {"must_not_commit": True}
        engine = DurableWorker(store, {"agent_run": cancellable}, lease_seconds=3)
        task = asyncio.create_task(engine.run_once())
        await asyncio.wait_for(entered.wait(), timeout=10)
        cancel = await db.post("/rest/v1/rpc/cancel_durable_job", headers=caller_headers,
                               json={"p_id": str(job), "p_workspace": workspace})
        require(cancel.is_success and cancel.json() == "CANCEL_REQUESTED", "Caller cancellation failed")
        await asyncio.wait_for(task, timeout=10)
        await asyncio.sleep(3.2)
        await rpc("reap_durable_jobs", {"p_limit": 10})
        persisted = await store.read(job)
        require(persisted is not None and persisted.state == "cancelled" and persisted.result is None, "Cancelled work committed")

        job = await enqueue("knowledge_ingest")
        async def retryable(_):
            raise JobFailure("TEMPORARY", retryable=True)
        retry = DurableWorker(store, {"knowledge_ingest": retryable}, lease_seconds=3)
        require(await retry.run_once(), "Retry handler did not run")
        record = await store.read(job)
        require(record is not None and record.state == "queued" and record.attempt == 1, "Retry was not durably scheduled")
        # Retire this deliberately resource-less fixture through the same caller
        # cancellation boundary. Later feature checks share the actual queue.
        cancelled = await db.post("/rest/v1/rpc/cancel_durable_job", headers=caller_headers,
                                  json={"p_id": str(job), "p_workspace": workspace})
        require(cancelled.is_success and cancelled.json() == "CANCELLED", "Retry fixture cancellation failed")
        record = await store.read(job)
        require(record is not None and record.state == "cancelled" and record.attempt == 1
                and record.result is None, "Retry fixture leaked eligible work")

        job = await enqueue("workflow_run")
        marked = await store.claim(one, 2, ("workflow_run",))
        require(marked is not None and marked.id == job and await store.mark_effect(marked, one), "Effect barrier failed")
        require(not await store.mark_effect(marked, one), "Duplicate effect barrier accepted")
        await asyncio.sleep(2.2)
        await rpc("reap_durable_jobs", {"p_limit": 10})
        record = await store.read(job)
        require(record is not None and record.state == "reconciliation_required", "Ambiguous effect automatically replayed")
        require(await store.claim(two, 3, ("workflow_run",)) is None, "Ambiguous effect reclaimed")
        # Untrusted caller cannot reach service-only claims.
        denied = await db.post("/rest/v1/rpc/claim_durable_job", headers=caller_headers,
                               json={"p_worker": str(UUID(int=0)), "p_lease_seconds": 3, "p_kinds": ["chat_response"]})
        require(not denied.is_success, "Caller claimed privileged work")
    print("Disposable competing workers, atomic idempotency, lease expiry, restart fencing, cancellation, retry and effect reconciliation passed.")


if __name__ == "__main__":
    asyncio.run(main())
