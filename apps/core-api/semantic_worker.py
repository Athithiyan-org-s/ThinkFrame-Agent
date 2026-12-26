"""Separate semantic knowledge worker; never load privileged keys in public APIs."""
import asyncio
import base64
import json
import os
import re
import signal
from urllib.parse import urlsplit
from uuid import uuid4

import httpx
from worker_secret import worker_secret
from durable_worker import DurableWorker, WorkerRPC, WorkerStore
from knowledge_worker import make_knowledge_handler
from semantic_embeddings import semantic_enabled, embedding_version


class KnowledgeRPC(WorkerRPC):
    _names = WorkerRPC._names | {"read_knowledge_ingest", "publish_knowledge_batch", "confirm_knowledge_batch", "finish_attested_knowledge_ingest"}


def connection():
    origin = os.environ.get("THINKFRAME_KNOWLEDGE_WORKER_SUPABASE_URL", "").rstrip("/")
    try:
        key = worker_secret("THINKFRAME_KNOWLEDGE_WORKER_SERVICE_ROLE_KEY")
        url = urlsplit(origin)
        _ = url.port
        if (not url.hostname or url.username or url.password or url.path or url.query or url.fragment
                or not (url.scheme == "https" or (url.scheme == "http" and url.hostname in {"localhost", "127.0.0.1", "::1"}))
                or not 1 <= len(key) <= 8192 or not re.fullmatch(r"[A-Za-z0-9_.-]+", key)):
            raise ValueError
        _, payload, _ = key.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if not isinstance(claims, dict) or claims.get("role") != "service_role":
            raise ValueError
    except Exception:
        raise RuntimeError("Knowledge worker configuration unavailable") from None
    return origin, key


async def serve_interruptibly(worker, stop):
    # A semantic worker shutdown must disconnect a live private embedding
    # request, rather than wait out its full inference deadline. The durable
    # worker's normal cancellation path leaves the lease for recovery and never
    # retries an uncertain publication. The supervisor retains its execution
    # slot until the isolated child is actually reaped.
    if stop.is_set():
        return
    serving = asyncio.create_task(worker.serve(stop))
    stopping = asyncio.create_task(stop.wait())
    try:
        done, _ = await asyncio.wait((serving, stopping), return_when=asyncio.FIRST_COMPLETED)
        if serving in done:
            await serving
    finally:
        for task in (serving, stopping):
            if not task.done():
                task.cancel()
        await asyncio.gather(serving, stopping, return_exceptions=True)


async def main():
    if not semantic_enabled():
        raise RuntimeError("Semantic knowledge worker is disabled")
    embedding_version()
    origin, key = connection()
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, stop.set)
        except NotImplementedError:
            signal.signal(sig, lambda *_: loop.call_soon_threadsafe(stop.set))
    async with httpx.AsyncClient(base_url=origin, headers={"apikey": key, "Authorization": "Bearer " + key},
                                 trust_env=False, follow_redirects=False, timeout=10) as client:
        rpc = KnowledgeRPC(client)
        store = WorkerStore(rpc)
        worker_id = uuid4()
        worker = DurableWorker(store, {"knowledge_ingest": make_knowledge_handler(rpc, store, worker_id, semantic=True)},
                               lease_seconds=30, worker_id=worker_id)
        await serve_interruptibly(worker, stop)


if __name__ == "__main__":
    asyncio.run(main())
