"""Receipt-safe, caller-bound durable run snapshots.

This is a delivery transport, not a provider stream or job dispatcher.
Every snapshot is obtained through the existing authenticated read path.
The server never queues a job or emits a held Gemini answer.
"""
import asyncio
from collections.abc import Awaitable, Callable
from uuid import UUID

from fastapi import HTTPException, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

MAX_FRAME = 256 * 1024
MAX_BYTES = 4 * 1024 * 1024
MAX_FRAMES = 64
MAX_ACTIVE = 16
TERMINAL = frozenset({"succeeded", "failed", "cancelled", "reconciliation_required"})
UNAVAILABLE = b'event: unavailable\ndata: {}\n\n'
RECONNECT = b'event: reconnect\ndata: {}\n\n'


class DurableRunEvents:
    def __init__(self):
        self.active = 0

    async def response(self, request: Request, workspace_id: UUID, run_id: UUID,
                       load: Callable[[], Awaitable[BaseModel]], *, gemini=False):
        if (len(request.query_params.multi_items()) != 1
                or request.query_params.get("workspace_id") != str(workspace_id)):
            raise HTTPException(400, "Invalid run stream scope")
        if request.headers.get("sec-fetch-site") not in (None, "same-origin", "none"):
            raise HTTPException(403, "Invalid stream origin")
        if self.active >= MAX_ACTIVE:
            raise HTTPException(429, "Run stream capacity reached")

        async def current(actor=None):
            row = await load()
            if (row.workspace_id != workspace_id or row.id != run_id
                    or (actor is not None and row.actor_id != actor)
                    or row.kind != ("gemini_chat" if gemini else "local_chat")):
                raise HTTPException(502, "Invalid run stream binding")
            if gemini and row.answer_state != "available" and (row.answer is not None or row.usage is not None):
                raise HTTPException(502, "Unreleased answer")
            raw = row.model_dump_json().encode("utf-8")
            if len(raw) > MAX_FRAME - 8:
                raise HTTPException(502, "Run snapshot exceeds bound")
            return row, b"data: " + raw + b"\n\n"

        # Check access before committing response headers. Later reads
        # independently validate the caller, membership and source scope.
        row, frame = await current()

        async def events():
            if self.active >= MAX_ACTIVE:
                yield UNAVAILABLE
                return
            self.active += 1
            try:
                previous = None
                result, encoded = row, frame
                remaining = MAX_BYTES
                count = 0
                async with asyncio.timeout(20):
                    while not await request.is_disconnected():
                        message = encoded if encoded != previous else b": heartbeat\n\n"
                        if len(message) > remaining or count >= MAX_FRAMES - 1:
                            yield RECONNECT
                            return
                        yield message
                        remaining -= len(message)
                        count += 1
                        previous = encoded
                        if result.state in TERMINAL and (not gemini or result.answer_state != "accounting_pending"):
                            return
                        await asyncio.sleep(2)
                        result, encoded = await current(row.actor_id)
            except TimeoutError:
                yield RECONNECT
            except HTTPException:
                yield UNAVAILABLE
            finally:
                self.active -= 1

        return StreamingResponse(events(), media_type="text/event-stream",
            headers={"Cache-Control": "no-store, no-transform", "X-Accel-Buffering": "no",
                     "X-Content-Type-Options": "nosniff"})
