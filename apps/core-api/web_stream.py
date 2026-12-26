"""Bounded SSE snapshots from the existing caller-authorized durable run API."""

import asyncio
import json

from fastapi import HTTPException, Request
from fastapi.responses import StreamingResponse

POLL_SECONDS = 1
STREAM_SECONDS = 20
MAX_STREAMS = 16
TERMINAL = {"succeeded", "failed", "cancelled", "reconciliation_required"}
STATES = TERMINAL | {"queued", "running"}


def bounded_text(value, limit=8192):
    if not isinstance(value, str) or len(value.encode("utf-8")) > limit:
        raise HTTPException(502, "Invalid run snapshot")
    return value


def records(value, maximum):
    if not isinstance(value, list) or len(value) > maximum or any(not isinstance(row, dict) for row in value):
        raise HTTPException(502, "Invalid run snapshot")
    return value


def snapshot(run, *, agent=False, kind=None):
    state = run.get("state")
    if state not in STATES:
        raise HTTPException(502, "Invalid run state")
    lines = []
    result = run.get("result")
    if result is not None and not isinstance(result, dict):
        raise HTTPException(502, "Invalid run snapshot")
    if kind == "gemini":
        answer_state = run.get("answer_state")
        if (run.get("kind") != "gemini_chat" or result is not None
                or answer_state not in ("not_available", "accounting_pending", "available")):
            raise HTTPException(502, "Invalid Gemini snapshot")
        if answer_state == "available":
            usage = run.get("usage")
            if (state != "succeeded" or not isinstance(usage, dict)
                    or usage.get("cost_status") != "zero_verified"):
                raise HTTPException(502, "Unverified answer")
            lines.append(bounded_text(run.get("answer"), 12000))
        elif run.get("answer") is not None or run.get("usage") is not None:
            raise HTTPException(502, "Unreleased answer")
        elif answer_state == "accounting_pending":
            if state != "succeeded":
                raise HTTPException(502, "Invalid accounting state")
            lines.append("Answer held pending independent zero-cost verification.")
    elif kind == "local":
        if run.get("kind") != "local_chat" or run.get("mode") not in ("chat", "team"):
            raise HTTPException(502, "Invalid local snapshot")
        if result is not None:
            if result.get("model") != "thinkframe-local" or result.get("cost_status") != "local_no_provider_charge":
                raise HTTPException(502, "Invalid local result")
            if run["mode"] == "team":
                for step in records(result.get("steps"), 4 if result.get("structured") is True else 3):
                    lines.append(bounded_text(step.get("role"), 64) + ": " + bounded_text(step.get("text"), 1800))
            lines.append("Result: " + bounded_text(result.get("text"), 12000))
    elif kind == "workflow":
        if run.get("kind") != "workflow_run":
            raise HTTPException(502, "Invalid workflow snapshot")
        if result is not None:
            nodes = result.get("nodes")
            if not isinstance(nodes, dict) or len(nodes) > 8:
                raise HTTPException(502, "Invalid workflow result")
            lines.append(bounded_text(json.dumps(nodes, ensure_ascii=False, indent=2), 64000))
    elif agent:
        for step in records(run.get("steps"), 3):
            lines.append(bounded_text(step.get("action"), 64) + ": " + bounded_text(step.get("text"), 4096))
        if result:
            lines.append("Result: " + bounded_text(result.get("text"), 4096))
    elif result is not None:
        for lane in records(result.get("lanes"), 3):
            lines.append(bounded_text(lane.get("model_id"), 200) + ": " + bounded_text(lane.get("text") or lane.get("error_code") or ""))
    else:
        lines.append("".join(bounded_text(delta.get("text"), 2048) for delta in records(run.get("deltas"), 128)))
    if run.get("error_code"):
        lines.append(bounded_text(run["error_code"], 64))
    output = bounded_text("\n".join(lines), 128 * 1024)
    value = {"state": state, "output": output}
    if kind == "gemini":
        value["answer_state"] = answer_state
    return value


def panel(path):
    # path is built exclusively from validated UUIDs and fixed route names.
    return f'<section data-run-stream="{path}/events" aria-label="Live run updates"><p data-run-status role="status">Connecting to run updates...</p><pre data-run-output></pre><p><a href="{path}">Refresh complete result</a></p></section>'


class RunStreams:
    def __init__(self):
        self.active = 0

    async def response(self, request: Request, load, *, agent=False, kind=None):
        if request.headers.get("sec-fetch-site") not in (None, "same-origin", "none") or request.query_params:
            raise HTTPException(403, "Invalid stream request")
        if self.active >= MAX_STREAMS:
            raise HTTPException(429, "Too many run streams")
        # Verify resource access before committing an SSE response. The loader
        # repeats identity and workspace authorization on every subsequent read.
        try:
            async with asyncio.timeout(12):
                initial = snapshot(await load(), agent=agent, kind=kind)
        except TimeoutError:
            raise HTTPException(503, "Run state unavailable") from None

        async def events():
            if self.active >= MAX_STREAMS:
                yield 'event: unavailable\ndata: {}\n\n'
                return
            self.active += 1
            try:
                async with asyncio.timeout(STREAM_SECONDS):
                    value = initial
                    previous = None
                    while not await request.is_disconnected():
                        encoded = json.dumps(value, ensure_ascii=True, separators=(",", ":"))
                        if encoded != previous:
                            yield "data: " + encoded + "\n\n"
                            previous = encoded
                        else:
                            yield ": heartbeat\n\n"
                        if value["state"] in TERMINAL and value.get("answer_state") != "accounting_pending":
                            return
                        await asyncio.sleep(POLL_SECONDS)
                        value = snapshot(await load(), agent=agent, kind=kind)
            except TimeoutError:
                # A new connection reads a fresh durable snapshot, never replays a mutation.
                yield 'event: reconnect\ndata: {}\n\n'
            except HTTPException:
                yield 'event: unavailable\ndata: {}\n\n'
            finally:
                self.active -= 1

        return StreamingResponse(events(), media_type="text/event-stream", headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
