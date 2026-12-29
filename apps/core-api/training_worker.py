"""Fenced training broker; model execution remains in the offline supervisor."""
import asyncio
from contextlib import suppress
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import signal
from uuid import UUID, uuid4

import httpx
from pydantic import TypeAdapter

from durable_worker import (DurableWorker, WorkerStore, WorkerRPC, WorkerUnavailable,
                            JobCommitted, JobFailure, JobOutcomeUnknown)
from local_run_worker import connection
from execution_json import decode_execution_json
from training_contracts import RegisteredTraining, TrainingPreparation, TrainingReceipt, canonical


SOCKET = "/run/thinkframe/training/trainer.sock"
MAX_WIRE = 32768


class TrainingRPC(WorkerRPC):
    _names = WorkerRPC._names | {"claim_training_job", "training_context", "settle_training_receipt",
                                "training_reconciliation", "erase_training_receipt"}


def registry(*, maintenance=False):
    if not maintenance and os.getenv("THINKFRAME_TRAINING_ENABLED") != "true":
        raise WorkerUnavailable("Managed training is disabled")
    path = Path("/run/thinkframe/training.json")
    if path.is_symlink() or not path.is_file():
        raise WorkerUnavailable("Approved training registry unavailable")
    with path.open("rb") as stream:
        raw = stream.read(131073)
    digest = hashlib.sha256(raw).hexdigest()
    if len(raw) > 131072 or digest != os.getenv("THINKFRAME_TRAINING_REGISTRY_SHA256"):
        raise WorkerUnavailable("Training registry changed")
    data = decode_execution_json(raw)
    if not isinstance(data, dict) or set(data) != {"profiles"}:
        raise ValueError("Invalid training inventory")
    profiles = TypeAdapter(list[RegisteredTraining]).validate_python(data["profiles"])
    if (not 1 <= len(profiles) <= 16 or len({p.sha256 for p in profiles}) != len(profiles)
            or len({p.profile.id for p in profiles}) != len(profiles)):
        raise ValueError("Bounded unique training profiles required")
    return digest, profiles


async def response(reader):
    size = int.from_bytes(await reader.readexactly(4), "big")
    if not 1 <= size <= MAX_WIRE:
        raise ValueError("Invalid trainer response size")
    result = decode_execution_json(await reader.readexactly(size))
    if not isinstance(result, dict):
        raise ValueError("Invalid trainer response")
    return result


async def exchange(payload=None, *, seconds=5):
    async with asyncio.timeout(seconds):
        reader, writer = await asyncio.open_unix_connection(SOCKET)
        try:
            raw = canonical(payload) if payload is not None else b""
            if len(raw) > MAX_WIRE:
                raise ValueError("Training payload exceeds bound")
            writer.write(len(raw).to_bytes(4, "big") + raw)
            await writer.drain()
            return await response(reader)
        finally:
            # Disconnect terminates the isolated attempt. Its eventual private
            # receipt is recovered without dispatching another training call.
            writer.close()
            with suppress(OSError):
                await writer.wait_closed()


def dispatch(value, job, registered, registry_sha, *, authorized):
    keys = {"schema", "job_id", "workspace_id", "actor_id", "fence", "profile_sha256", "registry_sha256",
            "profile", "deadline", "retained_until", "decision_digest", "dispatch_authorized", "preparation"}
    if not isinstance(value, dict) or set(value) != keys or value["schema"] != "thinkframe.training-dispatch.v1":
        raise ValueError("Invalid training dispatch")
    if type(value["fence"]) is not int or (value["job_id"], value["workspace_id"], value["actor_id"], value["fence"]) != (
            str(job.id), str(job.workspace_id), str(job.actor_id), job.fence):
        raise ValueError("Training worker fence changed")
    profile = next((p for p in registered if p.sha256 == value["profile_sha256"]), None)
    if (profile is None or canonical(profile.profile.model_dump(mode="json")) != canonical(value["profile"])
            or value["registry_sha256"] != registry_sha or value["dispatch_authorized"] is not authorized
            or datetime.fromisoformat(value["deadline"]) != job.deadline
            or datetime.fromisoformat(profile.profile.expires_at) < job.deadline):
        raise ValueError("Training approval or source changed")
    if authorized:
        preparation(value["preparation"], {**value, "dispatch_authorized": False, "preparation": None})
    elif value["preparation"] is not None:
        raise ValueError("Unexpected preparation on training preview")
    return value


def preparation(value, preview):
    result = TrainingPreparation.model_validate(value)
    if (str(result.job_id), str(result.workspace_id), str(result.actor_id), result.fence,
        result.profile_sha256, result.registry_sha256, result.decision_digest, result.dispatch_sha256) != (
            preview["job_id"], preview["workspace_id"], preview["actor_id"], preview["fence"],
            preview["profile_sha256"], preview["registry_sha256"], preview["decision_digest"],
            hashlib.sha256(canonical(preview)).hexdigest()):
        raise ValueError("Training preparation binding changed")
    return value


def receipt(value, d):
    result = TrainingReceipt.model_validate(value)
    if (str(result.job_id), result.fence, str(result.workspace_id), str(result.actor_id),
        result.profile_sha256, result.registry_sha256, result.device) != (
            d["job_id"], d["fence"], d["workspace_id"], d["actor_id"], d["profile_sha256"],
            d["registry_sha256"], d["profile"]["device"]):
        raise ValueError("Training receipt identity changed")
    return value


async def settle(rpc, d, value):
    value = receipt(value, d)
    result = decode_execution_json(await rpc("settle_training_receipt", {
        "p_id": d["job_id"], "p_fence": d["fence"], "p_receipt": value,
    }))
    if (not isinstance(result, dict) or result.get("id") != d["job_id"]
            or type(result.get("fence")) is not int or result["fence"] != d["fence"]
            or result.get("state") not in ("succeeded", "failed", "cancelled")
            or type(result.get("reused")) is not bool
            or result["state"] != "cancelled" and (result["state"] == "succeeded") != (value["outcome"] == "succeeded")
            or result.get("receipt_digest") != hashlib.sha256(canonical(value)).hexdigest()):
        raise WorkerUnavailable("Training settlement outcome unknown")


class Store(WorkerStore):
    def __init__(self, rpc):
        super().__init__(rpc)
        self.last_reconciliation = 0.0

    async def reconcile(self, sha, profiles):
        loop = asyncio.get_running_loop()
        if loop.time() - self.last_reconciliation < 10:
            return
        self.last_reconciliation = loop.time()
        rows = decode_execution_json(await self._rpc("training_reconciliation", {
            "p_registry": sha, "p_profiles": [p.sha256 for p in profiles],
        }))
        if not isinstance(rows, list) or len(rows) > 16:
            raise WorkerUnavailable("Invalid training reconciliation set")
        for row in rows:
            try:
                d = row["dispatch"]
                profile = next((p for p in profiles if p.sha256 == d["profile_sha256"]), None)
                if (profile is None or canonical(profile.profile.model_dump(mode="json")) != canonical(d["profile"])
                        or type(row["erase"]) is not bool or type(row["release_unconfirmed"]) is not bool
                        or type(row["fence"]) is not int or type(d["fence"]) is not int
                        or d["dispatch_authorized"] is not True
                        or any(row[key] != d[key] for key in ("actor_id", "workspace_id", "profile_sha256",
                                                              "registry_sha256", "decision_digest"))
                        or d["registry_sha256"] != sha or d["job_id"] != row["id"] or d["fence"] != row["fence"]
                        or (str(profile.profile.workspace_id), str(profile.profile.actor_id)) != (d["workspace_id"], d["actor_id"])):
                    raise ValueError("Training recovery identity changed")
                preparation(d["preparation"], {**d, "dispatch_authorized": False, "preparation": None})
                observed = await exchange({"action": "receipt", "dispatch": d})
                erased_receipt = {"erased": True, "job_id": d["job_id"], "fence": d["fence"]}
                if canonical(observed) == canonical(erased_receipt) and row["erase"] and not row["release_unconfirmed"]:
                    accepted = decode_execution_json(await self._rpc("erase_training_receipt", {
                        "p_id": d["job_id"], "p_fence": d["fence"], "p_decision": d["decision_digest"],
                    }))
                    if accepted is not True:
                        raise WorkerUnavailable("Training erasure not confirmed")
                    continue
                if set(observed) != {"receipt"}:
                    continue
                if row["release_unconfirmed"]:
                    await settle(self._rpc, d, observed["receipt"])
                    # Re-read the durable release state before erasing evidence.
                    continue
                else:
                    receipt(observed["receipt"], d)
                if row["erase"]:
                    erased = await exchange({"action": "erase", "dispatch": d}, seconds=15)
                    if canonical(erased) != canonical(erased_receipt):
                        raise ValueError("Training erasure receipt changed")
                    accepted = decode_execution_json(await self._rpc("erase_training_receipt", {
                        "p_id": d["job_id"], "p_fence": d["fence"], "p_decision": d["decision_digest"],
                    }))
                    if accepted is not True:
                        raise WorkerUnavailable("Training erasure not confirmed")
            except (ValueError, KeyError, TypeError, OSError, TimeoutError, asyncio.IncompleteReadError, WorkerUnavailable):
                # Inaccessible artifacts or unconfirmed process release keep
                # the reservation. Never infer absence from a failed read.
                continue

    async def claim(self, worker, lease_seconds, kinds):
        if kinds != ("model_training",):
            raise WorkerUnavailable("Dedicated training claim required")
        try:
            sha, profiles = registry(maintenance=True)
            await self.reconcile(sha, profiles)
            if os.getenv("THINKFRAME_TRAINING_ENABLED") != "true":
                return None
            health = await exchange()
            if (health.get("registry_sha256") != sha or health.get("process_release_confirmed") is not True
                    or health.get("activated") is not False or not isinstance(health.get("profiles"), list)):
                raise ValueError("Training supervisor unavailable")
            available = [p for p in profiles if p.sha256 in health["profiles"]
                         and datetime.fromisoformat(p.profile.expires_at) > datetime.now(timezone.utc)]
            if not available:
                return None
            job = await self._job("claim_training_job", {"p_worker": str(worker), "p_lease_seconds": lease_seconds,
                "p_registry": sha, "p_profiles": [p.model_dump(mode="json") for p in available]})
            if job and (job.kind != "model_training" or job.id != job.resource_id or job.state != "running"
                    or job.effect_started or job.cancel_requested or job.fence < 1 or job.lease_until is None
                    or job.result is not None or not 1 <= job.attempt <= job.max_attempts):
                raise ValueError("Invalid training claim")
            return job
        except (ValueError, TypeError, KeyError, OSError, TimeoutError, asyncio.IncompleteReadError):
            raise WorkerUnavailable("Registered training admission unavailable") from None


def handler(rpc, worker):
    async def run(job):
        dispatch_requested = False
        binding = WorkerStore.binding(job, worker)
        try:
            sha, profiles = registry()
            preview = dispatch(decode_execution_json(await rpc("training_context", {**binding, "p_dispatch": False})),
                               job, profiles, sha, authorized=False)
            prepared = await exchange({"action": "prepare", "dispatch": preview})
            if set(prepared) != {"preparation"}:
                raise ValueError("Durable training preparation unavailable")
            proof = preparation(prepared["preparation"], preview)
            # The supervisor has already persisted the exact preview. SQL
            # binds that receipt before authorizing any child process launch.
            dispatch_requested = True
            authorized = dispatch(decode_execution_json(await rpc("training_context", {
                **binding, "p_dispatch": True, "p_preparation": proof})),
                                  job, profiles, sha, authorized=True)
            if {**preview, "dispatch_authorized": True, "preparation": proof} != authorized:
                raise JobOutcomeUnknown()
            remaining = (job.deadline - datetime.now(timezone.utc)).total_seconds()
            result = await exchange({"action": "run", "dispatch": authorized}, seconds=max(0.01, remaining))
            if set(result) != {"receipt"}:
                raise JobOutcomeUnknown()
            await settle(rpc, authorized, result["receipt"])
        except JobOutcomeUnknown:
            raise
        except (WorkerUnavailable, ValueError, TypeError, KeyError, RecursionError,
                OSError, TimeoutError, asyncio.IncompleteReadError):
            if dispatch_requested:
                raise JobOutcomeUnknown() from None
            raise JobFailure("TRAINING_AUTHORIZATION_UNAVAILABLE", retryable=True) from None
        raise JobCommitted()
    return run


async def main():
    registry(maintenance=True)
    origin, key = connection()
    worker = uuid4()
    stop = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    async with httpx.AsyncClient(base_url=origin, headers={"apikey": key, "Authorization": "Bearer " + key},
                                trust_env=False, follow_redirects=False, timeout=10) as client:
        rpc = TrainingRPC(client)
        await DurableWorker(Store(rpc), {"model_training": handler(rpc, worker)}, lease_seconds=30, worker_id=worker).serve(stop)


if __name__ == "__main__":
    asyncio.run(main())
