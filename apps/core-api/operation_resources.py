"""Fenced observations of pure workflow calls, separate from authorization."""
import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
from hashlib import sha256
import logging
import time

from durable_worker import JobOutcomeUnknown, WorkerUnavailable, resource_digest
from execution_json import decode_execution_json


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
async def observe_operation(rpc, binding, node, raw, job):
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
        await _record_receipt(rpc, payload, job)


def _operation_digest(payload, job):
    return resource_digest(
        job, payload["p_worker"], "thinkframe.workflow-resource.v1",
        **{key: payload["p_" + key] for key in (
            "node", "tool", "input_digest", "elapsed_ms", "outcome", "response_received",
        )},
    )


async def _record_receipt(rpc, payload, job):
    logger = logging.getLogger(__name__)
    # Reconciliation checks for the exact immutable receipt under the
    # database lock before handing a missing receipt to the fenced writer.
    for operation in ("record_workflow_operation_usage", "reconcile_workflow_operation_usage"):
        try:
            async with asyncio.timeout(2):
                receipt = decode_execution_json(await rpc(operation, payload))
            if (not isinstance(receipt, dict)
                    or receipt.get("job_id") != str(payload["p_id"])
                    or receipt.get("node") != payload["p_node"]
                    or type(receipt.get("fence")) is not int
                    or receipt["fence"] != payload["p_fence"]
                    or receipt.get("state") not in {"recorded", "already_recorded", "stale"}
                    or set(receipt) != ({"job_id", "node", "fence", "state"} |
                        (set() if receipt["state"] == "stale" else {"receipt_digest"}))
                    or (receipt["state"] != "stale" and
                        receipt["receipt_digest"] != _operation_digest(payload, job))):
                raise WorkerUnavailable("Invalid operation resource receipt")
        except (WorkerUnavailable, ValueError, TypeError, RecursionError, TimeoutError):
            continue
        if receipt["state"] == "stale":
            logger.info("operation_resource_receipt_stale")
        return
    logger.info("operation_resource_receipt_unavailable")
