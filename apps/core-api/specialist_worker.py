"""Optional isolated PostgreSQL consumers for bounded local specialist calls."""
import asyncio
import json
import os
from typing import Literal
from uuid import UUID, uuid4

import httpx
from pydantic import Field, ValidationError, model_validator

from durable_worker import JobFailure, WorkerRPC, WorkerUnavailable
from agent_sdk import execute_bound_step
from local_agent import Strict, TaskId, SUPPORT_OUTPUT_BYTES
from local_inference import ContextProfile, PromptMeasurement, LocalChatRequest, LocalChatResult, LocalInference, LocalUnavailable
from local_run_contracts import enabled
from local_registry import ModelRoute, specialist_identity


class SpecialistRPC(WorkerRPC):
    _names = frozenset({"local_specialist"})


class Reservation(Strict):
    id: UUID
    node: TaskId
    fence: int = Field(ge=0)
    claim: UUID


class Assignment(Reservation):
    request: LocalChatRequest
    model_route: ModelRoute | None = None
    context_profile: ContextProfile | None = None
    prompt_measurement: PromptMeasurement

    @model_validator(mode="after")
    def measured_request(self):
        if (self.model_route is None or self.model_route.mode != "registered"
                or self.context_profile is None
                or self.prompt_measurement.route != self.model_route
                or self.prompt_measurement.profile != self.context_profile
                or self.prompt_measurement.output_reserved != self.request.max_output_tokens):
            raise ValueError("Specialist assignment and exact prompt envelope differ")
        return self


class Observation(Strict):
    state: Literal["pending", "running", "completed", "failed"]
    result: LocalChatResult | None = None


def distributed():
    return enabled() and os.getenv("THINKFRAME_DISTRIBUTED_SPECIALISTS") == "true"


async def collect(rpc, binding, node, request=None, measurement=None):
    params = {**binding, "p_node":node}
    if request is not None:
        if measurement is None:
            raise LocalUnavailable("SPECIALIST_PROMPT_MEASUREMENT_REQUIRED")
        await rpc("local_specialist", {**params, "p_op":"publish", "p_data":{
            "request":request.model_dump(mode="json"),
            "prompt_measurement":measurement.model_dump(mode="json")}})
        from redis_coordination import signal_job
        await signal_job()
    else:
        # Adoption retains the immutable request, budget and original expiry.
        # An already running task under another fence cannot be reclaimed.
        raw = await rpc("local_specialist", {**params, "p_op":"adopt"})
        observed = Observation.model_validate_json(raw)
        if observed.state == "failed":
            raise LocalUnavailable("SPECIALIST_UNAVAILABLE")
    for _ in range(145):
        snapshot = Observation.model_validate_json(await rpc("local_specialist", {**params, "p_op":"observe"}))
        if snapshot.state == "completed" and snapshot.result:
            if snapshot.result.completion_tokens > 256 or len(snapshot.result.text.encode()) > SUPPORT_OUTPUT_BYTES:
                raise LocalUnavailable("INVALID_SPECIALIST_RESPONSE")
            return snapshot.result
        if snapshot.state == "failed":
            break
        await asyncio.sleep(0.5)
    raise LocalUnavailable("SPECIALIST_UNAVAILABLE")


async def serve():
    from local_run_worker import connection
    if not distributed():
        raise RuntimeError("Specialist dispatch disabled")
    origin, key = connection()
    worker = str(uuid4())
    runtime = LocalInference()
    async with httpx.AsyncClient(base_url=origin, headers={"apikey":key, "Authorization":"Bearer "+key},
                                 trust_env=False, follow_redirects=False, timeout=10) as client:
        rpc = SpecialistRPC(client)
        while True:
            try:
                raw = await rpc("local_specialist", {"p_op":"reserve", "p_worker":worker,"p_data":specialist_identity()})
                if json.loads(raw) == {}:
                    await asyncio.sleep(0.75)
                    continue
                ticket = Reservation.model_validate_json(raw)
                binding = {"p_worker":worker, "p_id":str(ticket.id), "p_node":ticket.node,
                           "p_claim":str(ticket.claim), "p_fence":ticket.fence}
                job = Assignment.model_validate_json(await rpc("local_specialist", {**binding,"p_op":"start"}))
                if ticket.model_dump()!=job.model_dump(exclude={"request","model_route","context_profile","prompt_measurement"}):
                    raise WorkerUnavailable("Unexpected specialist identity")
                try:
                    if job.request.max_output_tokens > 256 or len(job.request.messages) != 2:
                        raise LocalUnavailable("INVALID_ASSIGNMENT")
                    route,profile=await runtime.planning_context(job.request)
                    if route!=job.model_route or profile!=job.context_profile:
                        raise LocalUnavailable("SPECIALIST_ROUTE_CHANGED")
                    measurement=await runtime.measure_prompt(job.request,route,profile)
                    if measurement!=job.prompt_measurement:
                        raise LocalUnavailable("SPECIALIST_PROMPT_DIGEST_MISMATCH")
                    async def authorize(stage: Literal["preflight", "dispatch", "recheck"]):
                        reply=json.loads(await rpc("local_specialist",{**binding,"p_op":"authorize",
                            "p_data":{"stage":stage,"prompt_measurement":measurement.model_dump(mode="json")}}))
                        if reply!={"authorized":True,"stage":stage,"prompt_digest":measurement.prompt_digest}:
                            raise LocalUnavailable("SPECIALIST_RESERVATION_CHANGED")

                    async def reauthorize():
                        # Waiting for listener capacity and remeasuring the exact
                        # payload may recheck the lease repeatedly. This stage
                        # cannot create, consume, renew or settle a reservation.
                        await authorize("recheck")

                    await authorize("preflight")
                    await reauthorize()
                    # Consume dispatch once. A failed or uncertain callback
                    # never repeats this transition or retries the inference.
                    await authorize("dispatch")
                    response = await execute_bound_step(lambda: runtime.execute(job.request,
                        expected_route=route,expected_profile=profile,
                        expected_measurement=measurement,reauthorize=reauthorize))
                    if (len(response.text.encode()) > SUPPORT_OUTPUT_BYTES or not response.text.strip()
                            or response.completion_tokens > job.request.max_output_tokens
                            or response.prompt_tokens!=measurement.input_tokens):
                        raise LocalUnavailable("INVALID_SPECIALIST_RESPONSE")
                except (LocalUnavailable, JobFailure):
                    failed=json.loads(await rpc("local_specialist", {**binding, "p_op":"fail"}))
                    if failed not in ({"recorded":True}, {"recorded":True,"state":"pending"}):
                        raise WorkerUnavailable("Specialist failure outcome unknown")
                    continue
                completed=json.loads(await rpc("local_specialist", {**binding, "p_op":"complete",
                                               "p_data":response.model_dump(mode="json")}))
                if completed!={"recorded":True}:
                    raise WorkerUnavailable("Specialist completion outcome unknown")
            except (WorkerUnavailable, ValidationError, ValueError, OSError, KeyError):
                # The worker must never replay an ambiguous claim or completion.
                await asyncio.sleep(2)


if __name__ == "__main__":
    asyncio.run(serve())
