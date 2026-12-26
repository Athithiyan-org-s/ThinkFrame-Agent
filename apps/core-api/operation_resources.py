"""Fenced observations of pure workflow calls, separate from authorization."""
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
from hashlib import sha256
import json
import logging
import re
import time

from durable_worker import JobOutcomeUnknown, WorkerUnavailable


@dataclass
class Observation:
    # A dispatch attempt can time out without a returned tool/SQL receipt.
    # Missing evidence is never counted as a confirmed completed invocation.
    response_received: bool = False
    dispatched: bool = False

    def mark_dispatched(self):
        self.dispatched = True

    def mark_response(self):
        self.response_received = True


@asynccontextmanager
async def observe_operation(rpc, binding, node, raw):
    observation = Observation()
    started = time.monotonic()
    outcome = "succeeded"
    try:
        yield observation
    except asyncio.CancelledError:
        outcome = "cancelled"
        raise
    except JobOutcomeUnknown:
        outcome = "outcome_unknown"
        raise
    except BaseException:
        outcome = "failed"
        raise
    finally:
        if observation.dispatched and not observation.response_received:
            # The attempt crossed a dispatch boundary, but there is no
            # validated response. Cancellation or a retryable pure-tool error
            # is not proof that the first call never ran.
            outcome = "outcome_unknown"
        elapsed = min(3600000, max(0, int((time.monotonic() - started) * 1000)))
        payload = {
            **binding, "p_node": node.id, "p_tool": node.tool,
            "p_input_digest": sha256(raw.encode()).hexdigest(),
            "p_elapsed_ms": elapsed, "p_outcome": outcome,
            "p_response_received": observation.response_received,
        }
        await _record_receipt(rpc, payload)


async def _record_receipt(rpc, payload):
    logger = logging.getLogger(__name__)
    # Reconciliation checks for the exact immutable receipt under the
    # database lock before handing a missing receipt to the fenced writer.
    for operation in ("record_workflow_operation_usage", "reconcile_workflow_operation_usage"):
        try:
            async with asyncio.timeout(2):
                receipt = json.loads(await rpc(operation, payload))
            if (not isinstance(receipt, dict)
                    or receipt.get("job_id") != str(payload["p_id"])
                    or receipt.get("node") != payload["p_node"]
                    or type(receipt.get("fence")) is not int
                    or receipt["fence"] != payload["p_fence"]
                    or receipt.get("state") not in {"recorded", "already_recorded", "stale"}
                    or (receipt.get("state") != "stale" and (
                        not isinstance(receipt.get("receipt_digest"), str)
                        or not re.fullmatch(r"[a-f0-9]{64}", receipt["receipt_digest"])))):
                raise WorkerUnavailable("Invalid operation resource receipt")
        except (WorkerUnavailable, ValueError, TypeError, RecursionError, TimeoutError):
            continue
        if receipt["state"] == "stale":
            logger.info("operation_resource_receipt_stale")
        return
    logger.info("operation_resource_receipt_unavailable")
