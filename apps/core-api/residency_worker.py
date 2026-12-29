"""Restore a queued, previously selected route on a dedicated operator-scoped pool."""
import asyncio
import fcntl
import logging
import os
from pathlib import Path
import time
from uuid import UUID

from execution_json import decode_execution_json
from durable_worker import WorkerUnavailable
from local_registry import (active_route, approved_inventory, configured_pool,
                            publish_target, read_selection, route_alias)


def scope():
    # Exactly one workspace and actor. Both outgoing and incoming artifacts
    # require unattended authorization. Shared inventories stay interactive.
    workspace, actor, digests = os.environ["THINKFRAME_AUTO_SWITCH_SCOPE"].split(":")
    workspace, actor = UUID(workspace), UUID(actor)
    for name in ("THINKFRAME_MODEL_CATALOG_ACTORS", "THINKFRAME_SWITCH_ACTORS"):
        if str(actor) not in {v.strip() for v in os.environ[name].split(",")}:
            raise PermissionError
    pool = configured_pool()
    allowed = set(digests.split(","))
    if not pool or not allowed.issubset(pool.split(",")):
        raise PermissionError
    current = active_route(workspace)
    if current.mode != "registered" or current.artifact_digest not in allowed:
        raise PermissionError
    routes = []
    for profile in approved_inventory().profiles:
        if profile.digest not in pool.split(","):
            continue
        if profile.workspaces != [str(workspace)]:
            raise PermissionError
        if (profile.digest in allowed and profile.engine == current.engine
                and current.device in profile.devices):
            routes.append(dict(current.model_dump(mode="json"), artifact_digest=profile.digest,
                               revision=profile.revision, max_output=profile.max_output,
                               alias=route_alias(current.engine, profile.digest, current.device,
                                                 current.device_identity)))
    return dict(p_actor=str(actor), p_workspace=str(workspace), p_routes=routes,
                p_current=current.model_dump(mode="json"))


async def restore(rpc, worker, stop):
    directory = Path("/run/thinkframe/selection")
    target = directory / "target"
    if target.is_symlink() or not target.is_file() or time.time() - target.stat().st_mtime < 210:
        return
    with (directory / ".guard").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        params = scope()
        selected, stamp = read_selection(target)
        if time.time() - stamp / 1e9 < 210:
            return
        start = time.monotonic()
        async with asyncio.timeout(4):
            ticket = decode_execution_json(await rpc("claim_pinned_residency", dict(params, p_worker=str(worker))))
        if ticket == {}:
            return
        if (not isinstance(ticket, dict) or ticket.get("route") not in params["p_routes"]
                or type(ticket.get("fence")) is not int or not 1 <= ticket["fence"] <= 3):
            raise ValueError("Invalid transition claim")
        receipt = dict(p_id=str(UUID(ticket["id"])), p_fence=ticket["fence"], p_worker=str(worker))
        if (params != scope() or read_selection(target) != (selected, stamp) or stop.is_set()
                or time.monotonic() - start >= 5):
            return
        publish_target(directory, ticket["route"]["artifact_digest"])
    # This receipt records publication only. Readiness and physical release
    # remain independent observations by the supervisor and listener.
    if decode_execution_json(await rpc("record_pinned_residency", receipt)) is not True:
        raise WorkerUnavailable("Publication outcome unknown")


async def recover_residency(rpc, worker, stop):
    while not stop.is_set():
        try:
            await restore(rpc, worker, stop)
        except (WorkerUnavailable, OSError, ValueError, TypeError, KeyError, TimeoutError):
            logging.getLogger("thinkframe.worker").warning("Pinned residency recovery unavailable")
        try:
            await asyncio.wait_for(stop.wait(), 10)
        except TimeoutError:
            pass
