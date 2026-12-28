"""Private, single-slot local AI worker; never calls a hosted model or database."""
import asyncio
import base64
from hashlib import sha256
import json
import logging
import os
import re
import signal
from uuid import uuid4

import httpx
from worker_secret import worker_secret
from specialist_worker import collect, distributed
from local_agent import Checkpoint, Strict, PureToolResult, ToolAssignment, execute_local_plan
from durable_worker import DurableWorker, JobFailure, JobOutcomeUnknown, WorkerRPC, WorkerStore, WorkerUnavailable
from local_inference import BoundLocalInference, ContextProfile, LocalChatRequest, LocalInference, LocalUnavailable
from local_registry import ROUTE, active_route, configured, eligible_deployment_routes
from graph_model_contracts import LocalGraphAuthorization, read_graph_model_contract
from tool_registry import CAPABILITIES, ToolRegistry, ToolRequest, ToolUnavailable, enabled as tools_enabled
from local_run_contracts import durable_grants_enabled, Context, enabled, local_database
from pydantic import Field


class LocalRPC(WorkerRPC):
    _names = WorkerRPC._names | {"claim_pinned_residency", "record_pinned_residency", "local_objective_route","route_still_current","consume_mixed_tool","consume_bound_local_tool","dispatch_branch","dispatch_answer_tool","dispatch_local_recovery","dispatch_objective", "read_local_ai_context", "purge_expired_local_ai_runs", "local_objective_checkpoint", "local_specialist", "bind_local_model_route","claim_profiled_text_capacity","local_context_binding",
        "reserve_local_prompt_tokens","reserve_local_checkpoint","dispatch_local_prompt_tokens","settle_local_checkpoint","mark_local_prompt_uncertain","read_local_prompt_budget",
        "read_graph_model_authorization","recover_graph_local_prompt_checkpoint","read_reserved_local_prompt"}


class LocalWorkerStore(WorkerStore):
    """Route-filter the shared queue before consuming a lease."""
    def __init__(self,rpc):
        super().__init__(rpc)
        self.listener=LocalInference()

    async def claim(self,worker,lease_seconds,kinds):
        if not configured():
            return await super().claim(worker,lease_seconds,kinds)
        if kinds!=("local_chat",):
            raise WorkerUnavailable("Registered local claim only")
        try:
            route,workspaces=eligible_deployment_routes()
            profile=await self.listener.listener_profile(route.alias)
            if profile is None or profile.engine!=route.engine:
                raise WorkerUnavailable("Registered listener unavailable")
        except (ValueError,OSError,KeyError,RecursionError):
            raise WorkerUnavailable("Registered deployment unavailable") from None
        job=await self._job("claim_profiled_text_capacity",{
            "p_worker":str(worker),"p_lease_seconds":lease_seconds,
            "p_route":route.model_dump(mode="json"),"p_workspaces":workspaces,"p_context":profile.effective,
            "p_slots":min(profile.slots,2 if route.engine=="llama.cpp" and os.getenv("THINKFRAME_LOCAL_INFERENCE_SLOTS")=="2" else 1),
            "p_profile":profile.model_dump(mode="json")})
        if job and (job.state!="running" or job.kind!="local_chat" or str(job.workspace_id) not in workspaces
                    or job.fence<1 or not 1<=job.attempt<=job.max_attempts or job.effect_started
                    or job.cancel_requested or job.lease_until is None or job.lease_until.tzinfo is None
                    or job.deadline.tzinfo is None or job.lease_until>job.deadline or job.result is not None):
            raise WorkerUnavailable("Invalid registered claim")
        return job


class StoredCheckpoint(Strict):
    version: int = Field(ge=0, le=16)
    snapshot: Checkpoint | None


def connection():
    origin=os.getenv("THINKFRAME_LOCAL_WORKER_SUPABASE_URL","").rstrip("/")
    try:
        key = worker_secret("THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY")
        if not local_database(origin) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,8192}",key):
            raise ValueError
        _,payload,_=key.split(".")
        claims=json.loads(base64.urlsafe_b64decode(payload+"="*(-len(payload)%4)))
        if not isinstance(claims,dict) or claims.get("role")!="service_role":
            raise ValueError
    except Exception:
        raise RuntimeError("Local worker configuration unavailable") from None
    return origin,key


def make_handler(rpc,store,worker_id):
    runtime=LocalInference()
    registry=ToolRegistry()
    transport = rpc

    async def handle(job):
        # A route read and a token reservation can take the same job and
        # entitlement locks in opposite order. Serialize only this lease's
        # RPCs. Concurrent generations and other leases remain independent.
        ledger = asyncio.Lock()

        async def rpc(name, parameters):
            async with ledger:
                return await transport(name, parameters)

        if not enabled():
            raise JobFailure("LOCAL_DISABLED")
        binding=store.binding(job,worker_id)

        async def require_selected_route(route):
            selection = json.loads(await rpc("local_objective_route", binding))
            if selection == {}:
                return None
            allowed = os.getenv("THINKFRAME_MODEL_CATALOG_ACTORS", "").split(",")
            if (not isinstance(selection, dict) or selection.get("route") != route.model_dump(mode="json")
                    or route.mode != "registered"
                    or str(job.actor_id) not in {actor.strip() for actor in allowed}):
                raise JobFailure("LOCAL_ROUTE_CHANGED")
            tokens = selection.get("input_tokens")
            if type(tokens) is not int or not 1 <= tokens <= 4096:
                raise JobFailure("INVALID_LOCAL_CONTEXT")
            return tokens

        async def read():
            value=Context.model_validate_json(await rpc("read_local_ai_context",binding))
            if json.loads(await rpc("route_still_current",{**binding,"p_evidence":None})) is not True:
                raise JobFailure("INVALID_LOCAL_CONTEXT")
            if (value.id,value.workspace_id,value.actor_id)!=(job.id,job.workspace_id,job.actor_id):
                raise JobFailure("INVALID_LOCAL_CONTEXT")
            return value

        async def read_graph_authorization():
            try:
                value=read_graph_model_contract(await rpc("read_graph_model_authorization",binding))
                if value is not None:
                    if not isinstance(value,LocalGraphAuthorization):
                        raise ValueError("Graph operation type changed")
                    value.require_scope(job.id,job.workspace_id,job.actor_id)
                return value
            except (ValueError,TypeError,KeyError,RecursionError):
                raise JobFailure("LOCAL_GRAPH_AUTHORIZATION_UNAVAILABLE") from None

        try:
            context = await read()
            graph_authorization=await read_graph_authorization()
            reviewed_plan = context.reviewed_plan
            request=LocalChatRequest(workspace_id=job.workspace_id,messages=context.messages,
                max_output_tokens=context.max_output)
            if graph_authorization is not None and (
                    graph_authorization.request!=request or context.grant is not None
                    or context.explicit_plan is not None):
                raise JobFailure("LOCAL_GRAPH_PROMPT_CHANGED")
            try:
                route = active_route(job.workspace_id,context.max_output)
            except (ValueError,OSError,KeyError,RecursionError):
                raise JobFailure("LOCAL_MODEL_RESTRICTED") from None
            selected_input = await require_selected_route(route)
            saved = ROUTE.validate_json(await rpc("bind_local_model_route",{
                **binding,"p_route":route.model_dump(mode="json")}))
            if saved != route:
                raise JobFailure("LOCAL_ROUTE_CHANGED")
            async def authorize():
                if await require_selected_route(saved) != selected_input:
                    raise JobFailure("LOCAL_ROUTE_CHANGED")
                if await read() != context:
                    raise JobFailure("LOCAL_CONTEXT_CHANGED")
                if await read_graph_authorization()!=graph_authorization:
                    raise JobFailure("LOCAL_GRAPH_AUTHORIZATION_CHANGED")
                try:
                    if active_route(job.workspace_id,context.max_output)!=saved:
                        raise JobFailure("LOCAL_ROUTE_CHANGED")
                except (ValueError,OSError,KeyError,RecursionError):
                    raise JobFailure("LOCAL_MODEL_RESTRICTED") from None

            profile=None
            if saved.mode=="registered":
                manifest=json.loads(await rpc("local_context_binding",binding))
                if (manifest.get("objective")!=str(job.id) or manifest.get("route")!=saved.model_dump(mode="json")
                        or manifest.get("max_output")!=context.max_output):
                    raise JobFailure("LOCAL_CONTEXT_CHANGED")
                try:
                    profile=ContextProfile.model_validate(manifest["profile"])
                except (ValueError,KeyError,TypeError):
                    raise JobFailure("LOCAL_CONTEXT_UNAVAILABLE") from None
                if await runtime.listener_profile(saved.alias)!=profile:
                    raise JobFailure("LOCAL_CONTEXT_CHANGED")
            if graph_authorization is not None and (
                    saved!=graph_authorization.prompt_measurement.route
                    or profile!=graph_authorization.prompt_measurement.profile
                    or manifest.get("root")!=str(graph_authorization.root_id)):
                raise JobFailure("LOCAL_GRAPH_PROFILE_CHANGED")
            bound_runtime=BoundLocalInference(runtime,saved,reauthorize=authorize,profile=profile)
            reserved_input_tokens=0
            reserved_output_tokens=0
            prompt_reservations={}
            resumable = {}
            if saved.mode=="registered":
                budget=json.loads(await rpc("read_local_prompt_budget",binding))
                if not isinstance(budget,dict) or budget.get("available") not in (True,False):
                    raise JobFailure("LOCAL_PROMPT_BUDGET_UNAVAILABLE")
                if budget["available"]:
                    run_input=budget.get("run_input_reserved")
                    run_output=budget.get("run_output_reserved")
                    nodes=budget.get("node_reservations")
                    if (type(run_input) is not int or type(run_output) is not int
                            or not isinstance(nodes,list) or len(nodes)>16):
                        raise JobFailure("LOCAL_PROMPT_BUDGET_UNAVAILABLE")
                    for item in nodes:
                        if (not isinstance(item,dict) or not isinstance(item.get("node"),str)
                                or type(item.get("input_tokens")) is not int
                                or type(item.get("output_tokens")) is not int
                                or item["node"] in prompt_reservations):
                            raise JobFailure("LOCAL_PROMPT_BUDGET_UNAVAILABLE")
                        prompt_reservations[item["node"]]=(item["input_tokens"],item["output_tokens"])
                    if (sum(x[0] for x in prompt_reservations.values())!=run_input
                            or sum(x[1] for x in prompt_reservations.values())!=run_output):
                        raise JobFailure("LOCAL_PROMPT_BUDGET_UNAVAILABLE")
                    reserved_input_tokens=run_input
                    reserved_output_tokens=run_output

            def require_exact_prompt(node,prompt,measurement):
                if selected_input is not None and (
                        node != "answer" or prompt != request or measurement.route != saved
                        or measurement.input_tokens != selected_input
                        or measurement.output_reserved != request.max_output_tokens):
                    raise JobFailure("LOCAL_GRAPH_PROMPT_CHANGED")
                if graph_authorization is not None and (
                        node!="answer" or prompt!=graph_authorization.request
                        or measurement!=graph_authorization.prompt_measurement):
                    raise JobFailure("LOCAL_GRAPH_PROMPT_CHANGED")

            async def reserve_prompt(node, prompt, measurement, start: Checkpoint | None = None):
                nonlocal reserved_input_tokens, reserved_output_tokens, version
                require_exact_prompt(node,prompt,measurement)
                if graph_authorization is not None:
                    await authorize()
                if saved.mode!="registered":
                    return
                if node in resumable and (
                        measurement.prompt_digest != resumable[node]
                        or (measurement.input_tokens, measurement.output_reserved) != prompt_reservations[node]):
                    raise JobFailure("LOCAL_PROMPT_CHANGED")
                payload = {
                    **binding,"p_node":node,"p_prompt_digest":measurement.prompt_digest,
                    "p_input_tokens":measurement.input_tokens,"p_output_tokens":measurement.output_reserved,
                    "p_route":measurement.route.model_dump(mode="json"),
                    "p_profile":measurement.profile.model_dump(mode="json"),
                }
                if start is None:
                    reply = json.loads(await rpc("reserve_local_prompt_tokens", payload))
                else:
                    # A missing acknowledgement leaves the lease recoverable.
                    # Never dispatch on a partial reservation or checkpoint.
                    raw = await rpc("reserve_local_checkpoint", {
                        **payload, "p_expected": version,
                        "p_snapshot": start.model_dump(mode="json", exclude_none=True),
                    })
                    try:
                        response = json.loads(raw)
                        written = StoredCheckpoint.model_validate_json(json.dumps(response["checkpoint"]))
                        reply = response["reservation"]
                    except (ValueError, TypeError, KeyError, RecursionError):
                        raise JobOutcomeUnknown from None
                    if written.version != version + 1 or written.snapshot != start:
                        raise JobOutcomeUnknown
                    version = written.version
                if (not isinstance(reply,dict)
                        or reply.get("prompt_digest")!=measurement.prompt_digest
                        or reply.get("input_tokens")!=measurement.input_tokens
                        or reply.get("output_tokens")!=measurement.output_reserved
                        or reply.get("route")!=measurement.route.model_dump(mode="json")
                        or reply.get("profile")!=measurement.profile.model_dump(mode="json")
                        or reply.get("root_id")!=manifest.get("root")):
                    raise JobOutcomeUnknown
                existing=prompt_reservations.get(node)
                amounts=(measurement.input_tokens,measurement.output_reserved)
                if existing is not None and existing!=amounts:
                    raise JobFailure("LOCAL_PROMPT_RESERVATION_CONFLICT")
                if existing is None:
                    prompt_reservations[node]=amounts
                    reserved_input_tokens+=measurement.input_tokens
                    reserved_output_tokens+=measurement.output_reserved

            async def dispatch_prompt(node,prompt,measurement):
                require_exact_prompt(node,prompt,measurement)
                if graph_authorization is not None:
                    await authorize()
                reply=json.loads(await rpc("dispatch_local_prompt_tokens",{
                    **binding,"p_node":node,"p_prompt_digest":measurement.prompt_digest,
                    "p_route":measurement.route.model_dump(mode="json"),
                    "p_profile":measurement.profile.model_dump(mode="json"),
                }))
                if reply!={"authorized":True,"prompt_digest":measurement.prompt_digest}:
                    raise JobOutcomeUnknown

            # The coordinator writes completed siblings one at a time. Keep
            # each measurement bound to its reply until that exact snapshot
            # commits. Delegated specialists have their own settlement RPC.
            pending_settlements = {}

            async def stage_settlement(node, prompt, measurement, result):
                require_exact_prompt(node, prompt, measurement)
                if node in pending_settlements:
                    raise JobOutcomeUnknown
                pending_settlements[node] = (measurement, result)

            async def uncertain_prompt(node,measurement):
                reply=json.loads(await rpc("mark_local_prompt_uncertain",{
                    **binding,"p_node":node,"p_prompt_digest":measurement.prompt_digest,
                }))
                if reply!={"state":"uncertain","prompt_digest":measurement.prompt_digest}:
                    raise JobOutcomeUnknown

            grant = context.grant
            explicit = context.explicit_plan
            if explicit and (not durable_grants_enabled() or not tools_enabled()):
                raise JobFailure("LOCAL_TOOL_DISABLED")
            if grant and (not durable_grants_enabled() or not tools_enabled() or
                          not CAPABILITIES[grant.tool].agent_grant):
                raise JobFailure("LOCAL_TOOL_DISABLED")
            consumed = False

            async def tool_for(role, task):
                nonlocal consumed
                if consumed or not grant or role != grant.agent:
                    return None
                consumed = True
                invocation = uuid4()
                args = {**binding,"p_agent":role,"p_task":task,"p_tool":grant.tool,
                        "p_invocation":str(invocation)}
                digest = None
                dispatched = False

                async def transition(state):
                    reply = json.loads(await rpc("consume_bound_local_tool",{
                        **args,"p_state":state,"p_digest":digest}))
                    if state=="requested" and reply in ({"state":"spent"},{"state":"revoked"}):
                        return None
                    if (reply.get("invocation")!=str(invocation) or reply.get("state")!=state
                            or reply.get("agent_id")!=task
                            or not re.fullmatch(r"[a-f0-9]{64}", reply.get("payload_digest") or "")
                            or (digest is not None and reply["payload_digest"]!=digest)):
                        raise JobOutcomeUnknown
                    return reply

                async def check(workspace):
                    nonlocal dispatched
                    if workspace!=context.workspace_id:
                        raise JobFailure("INVALID_LOCAL_CONTEXT")
                    await authorize()
                    await transition("authorize" if dispatched else "dispatch")
                    dispatched = True

                receipt = await transition("requested")
                if receipt is None:
                    # A previous attempt reserved this permission. Never replay it.
                    return None
                prompt=receipt.get("prompt")
                digest=receipt["payload_digest"]
                if (not isinstance(prompt,str) or not prompt.strip() or len(prompt.encode())>2000
                        or sha256(prompt.encode()).hexdigest()!=digest
                        or not context.messages[-1].content.startswith(prompt)):
                    raise JobFailure("INVALID_LOCAL_CONTEXT")
                try:
                    response = await registry.execute(ToolRequest(invocation_id=invocation,
                        workspace_id=context.workspace_id,name=grant.tool,input=prompt,
                        payload_digest=digest),authorize=check)
                except (ToolUnavailable, TimeoutError):
                    # Dispatch may have occurred. Keep the spent request unresolved.
                    raise JobFailure("LOCAL_TOOL_UNAVAILABLE") from None
                if response.error or response.data is None:
                    await transition("rejected")
                    raise JobFailure("LOCAL_TOOL_REJECTED")
                await transition("returned")
                return "\n\nTool result for the original user prompt: " + json.dumps(response.data)

            async def mixed_transition(assignment, state, invocation=None, digest=None, data=None):
                reply = json.loads(await rpc("consume_mixed_tool", {
                    **binding, "p_task": assignment.id, "p_tool": assignment.tool,
                    "p_invocation": str(invocation) if invocation else None,
                    "p_state": state, "p_digest": digest, "p_result": data,
                }))
                if not isinstance(reply, dict):
                    raise JobOutcomeUnknown
                if reply in ({"state":"spent"}, {"state":"revoked"}, {"state":"expired"}, {"state":"unavailable"}):
                    if state not in ("requested", "observe"):
                        raise JobOutcomeUnknown
                    return reply
                if (reply.get("state") != ("returned" if state == "observe" else state)
                        or reply.get("agent_id") != assignment.id or reply.get("tool") != assignment.tool
                        or not re.fullmatch(r"[a-f0-9]{64}", reply.get("payload_digest") or "")
                        or (invocation is not None and reply.get("invocation") != str(invocation))
                        or (digest is not None and reply["payload_digest"] != digest)):
                    raise JobOutcomeUnknown
                return reply

            async def execute_node(assignment: ToolAssignment):
                invocation = uuid4()
                claim = await mixed_transition(assignment, "requested", invocation)
                if claim["state"] in ("revoked", "expired"):
                    raise JobFailure("LOCAL_TOOL_REVOKED")
                if claim["state"] != "requested":
                    # A lost response is not permission to execute again.
                    raise JobFailure("LOCAL_TOOL_UNAVAILABLE")
                prompt, digest = claim.get("prompt"), claim["payload_digest"]
                if (not isinstance(prompt, str) or not prompt.strip() or len(prompt.encode()) > 2000
                        or sha256(prompt.encode()).hexdigest() != digest
                        or not context.messages[-1].content.startswith(prompt)):
                    raise JobFailure("INVALID_LOCAL_CONTEXT")
                dispatched = False

                async def check(workspace):
                    nonlocal dispatched
                    if workspace != context.workspace_id:
                        raise JobFailure("INVALID_LOCAL_CONTEXT")
                    await authorize()
                    await mixed_transition(assignment, "authorize" if dispatched else "dispatch",
                                           invocation, digest)
                    dispatched = True

                try:
                    response = await registry.execute(ToolRequest(invocation_id=invocation,
                        workspace_id=context.workspace_id, name=assignment.tool, input=prompt,
                        payload_digest=digest), authorize=check)
                except (ToolUnavailable, TimeoutError):
                    raise JobFailure("LOCAL_TOOL_UNAVAILABLE") from None
                if response.error or response.data is None:
                    await mixed_transition(assignment, "rejected", invocation, digest)
                    raise JobFailure("LOCAL_TOOL_REJECTED")
                result = PureToolResult(tool=assignment.tool, invocation_id=str(invocation), data=response.data)
                receipt = await mixed_transition(assignment, "returned", invocation, digest, result.data)
                if receipt.get("result") != result.data:
                    raise JobOutcomeUnknown
                return result

            stored = StoredCheckpoint.model_validate_json(await rpc("local_objective_checkpoint", binding))
            if (stored.version == 0) != (stored.snapshot is None):
                raise JobFailure("INVALID_OBJECTIVE_CHECKPOINT")
            version = stored.version

            async def write_checkpoint(operation, parameters, snapshot: Checkpoint):
                nonlocal version
                expected_version = version + 1
                invalid_receipt = (WorkerUnavailable, TimeoutError, ValueError, TypeError, RecursionError)
                request = {**binding, "p_expected": version, **parameters}
                for attempt in range(2):
                    try:
                        async with asyncio.timeout(2 if attempt else None):
                            written = StoredCheckpoint.model_validate_json(await rpc(operation, request))
                    except invalid_receipt:
                        written = None
                    if written is None or written.version != expected_version or written.snapshot != snapshot:
                        # Only the current lease can confirm a lost acknowledgement.
                        try:
                            async with asyncio.timeout(2):
                                written = StoredCheckpoint.model_validate_json(await rpc(
                                    "local_objective_checkpoint", binding,
                                ))
                        except invalid_receipt:
                            raise JobOutcomeUnknown from None
                        # Retry only the atomic database write with the same version
                        # and result. Inference must never be repeated here.
                        if operation == "settle_local_checkpoint" and written.version == version and not attempt:
                            continue
                        if written.version != expected_version or written.snapshot != snapshot:
                            raise JobOutcomeUnknown
                    version = written.version
                    return

            async def save(snapshot: Checkpoint):
                payload = {"p_snapshot": snapshot.model_dump(mode="json", exclude_none=True)}
                completed = [node for node in pending_settlements
                             if (snapshot.planning is not None if node == "planner" else node in snapshot.outputs)]
                if not completed:
                    await write_checkpoint("local_objective_checkpoint", payload, snapshot)
                    return
                if len(completed) != 1:
                    raise JobOutcomeUnknown
                node = completed[0]
                measurement, result = pending_settlements[node]
                evidence = snapshot.planning if node == "planner" else snapshot.outputs[node]
                if (evidence.prompt_tokens != result.prompt_tokens
                        or evidence.completion_tokens != result.completion_tokens
                        or node != "planner" and evidence != result):
                    raise JobOutcomeUnknown
                await write_checkpoint("settle_local_checkpoint", {
                    **payload, "p_node": node, "p_prompt_digest": measurement.prompt_digest,
                    "p_route": measurement.route.model_dump(mode="json"),
                    "p_profile": measurement.profile.model_dump(mode="json"),
                }, snapshot)
                del pending_settlements[node]

            async def delegate(node, request, measurement):
                result=await collect(rpc, binding, node, request, measurement)
                if result.prompt_tokens!=measurement.input_tokens:
                    raise JobFailure("LOCAL_TOKEN_ACCOUNTING_MISMATCH")
                return result

            initial = stored.snapshot
            async def pending_digest(node):
                proof = json.loads(await rpc("read_reserved_local_prompt", {
                    **binding, "p_expected": version, "p_node": node,
                }))
                if proof == {}:
                    return None
                if (not isinstance(proof, dict)
                        or set(proof) != {"version", "prompt_digest", "input_tokens", "output_tokens"}
                        or any(type(proof[key]) is not int for key in ("version", "input_tokens", "output_tokens"))
                        or proof["version"] != version or not isinstance(proof["prompt_digest"], str)
                        or not re.fullmatch("[0-9a-f]{64}", proof["prompt_digest"])
                        or (proof["input_tokens"], proof["output_tokens"]) != prompt_reservations[node]):
                    raise JobFailure("INVALID_OBJECTIVE_CHECKPOINT")
                return proof["prompt_digest"]

            if (initial is not None and job.attempt > 1 and saved.mode == "registered"
                    and graph_authorization is None and grant is None and explicit is None):
                # The single empty pre-planner snapshot is distinct from a
                # completed plan selecting the direct answer. A prior dispatch
                # never qualifies, even if the worker lost its response.
                if (version == 1 and set(prompt_reservations) == {"planner"}
                        and initial == Checkpoint(proposal={"tasks": []})):
                    digest = await pending_digest("planner")
                    if digest:
                        resumable["planner"] = digest
                        initial = None
                elif initial.started == ["answer"] and "answer" in prompt_reservations:
                    digest = await pending_digest("answer")
                    if digest:
                        resumable["answer"] = digest
                elif not distributed() and "answer" not in initial.started:
                    for node in initial.started:
                        if node in prompt_reservations and node != "planner":
                            digest = await pending_digest(node)
                            if digest:
                                resumable[node] = digest
                    if resumable:
                        # Preserve completed siblings. Ambiguous starts still
                        # follow the ordinary missing-evidence path.
                        initial = initial.update(started=[n for n in initial.started if n not in resumable])
            if graph_authorization is not None and initial is not None and initial.started == ["answer"]:
                # Only PostgreSQL can distinguish a saved start marker from
                # an actual dispatch. A reserved, never-dispatched prompt may
                # resume under this replacement fence without another charge.
                recovered_checkpoint = initial.update(started=[])
                await write_checkpoint(
                    "recover_graph_local_prompt_checkpoint", {
                        "p_prompt_digest": graph_authorization.prompt_measurement.prompt_digest,
                    }, recovered_checkpoint,
                )
                initial = recovered_checkpoint
            recovered = {}
            if explicit and initial:
                if initial.proposal != explicit:
                    raise JobFailure("INVALID_EXPLICIT_GRAPH")
                for assignment in explicit.tasks:
                    if not isinstance(assignment, ToolAssignment):
                        continue
                    previous = initial.outputs.get(assignment.id)
                    if previous is None and assignment.id not in initial.started:
                        continue
                    receipt = await mixed_transition(assignment, "observe")
                    result = (PureToolResult(tool=assignment.tool, invocation_id=receipt["invocation"],
                              data=receipt["result"]) if receipt["state"] == "returned" else None)
                    if previous is not None and result != previous:
                        raise JobFailure("INVALID_TOOL_CHECKPOINT")
                    if previous is None and result is not None:
                        recovered[assignment.id] = result
            if distributed() and initial and initial.started and "answer" not in initial.started:
                # Recover tool receipts and model replies against the same original
                # checkpoint revision; advancing it early would fence a live sibling.
                tool_ids = {task.id for task in explicit.tasks if isinstance(task, ToolAssignment)} if explicit else set()
                # Adopt only model requests. Pure-tool permissions are never handed
                # to another specialist worker or replayed after an uncertain claim.
                async def recover(node):
                    try:
                        return node, await collect(rpc, binding, node)
                    except LocalUnavailable:
                        return node, None

                pending = [asyncio.create_task(recover(node)) for node in initial.started if node not in tool_ids]
                try:
                    replies = await asyncio.gather(*pending)
                finally:
                    for task in pending:
                        task.cancel()
                    await asyncio.gather(*pending, return_exceptions=True)
                recovered.update({node: result for node, result in replies if result is not None})
            if recovered:
                initial = initial.update(
                    outputs=initial.outputs | recovered,
                    started=[key for key in initial.started if key not in recovered],
                )
                await save(initial)

            result = await execute_local_plan(bound_runtime, request,
                mode=context.mode, policy=context.policy, reauthorize=authorize, initial=initial, save=save,
                bound_tool_for=tool_for if grant else None,
                delegate=delegate if selected_input is None and distributed() and graph_authorization is None and reviewed_plan is None else None,
                reserve_prompt=reserve_prompt if saved.mode=="registered" else None,
                reserve_start=reserve_prompt if (
                    saved.mode == "registered" and job.attempt == 1 and initial is None
                    and not distributed() and graph_authorization is None and grant is None and explicit is None
                ) else None,
                dispatch_prompt=dispatch_prompt if saved.mode=="registered" else None,
                settle_prompt=stage_settlement if saved.mode=="registered" else None,
                uncertain_prompt=uncertain_prompt if saved.mode=="registered" else None,
                explicit_plan=explicit, execute_tool_node=execute_node if explicit else None,
                exact_prompt_measurement=graph_authorization.prompt_measurement if graph_authorization else None,
                reviewed_plan=reviewed_plan, resume_answer_digest=resumable.get("answer"))
            if saved.mode=="registered":
                if pending_settlements:
                    raise JobOutcomeUnknown
                if (result.total_prompt_tokens>reserved_input_tokens
                        or result.total_completion_tokens>reserved_output_tokens):
                    raise JobFailure("LOCAL_TOKEN_ACCOUNTING_MISMATCH")
                final_budget=json.loads(await rpc("read_local_prompt_budget",binding))
                if (not isinstance(final_budget,dict) or final_budget.get("available") is not True
                        or final_budget.get("run_input_reserved")!=reserved_input_tokens
                        or final_budget.get("run_output_reserved")!=reserved_output_tokens
                        or type(final_budget.get("root_input_remaining")) is not int
                        or type(final_budget.get("root_output_remaining")) is not int
                        or final_budget["root_input_remaining"]<0
                        or final_budget["root_output_remaining"]<0
                        or result.total_prompt_tokens>final_budget.get("run_input_reserved",0)
                        or result.total_completion_tokens>final_budget.get("run_output_reserved",0)):
                    raise JobFailure("LOCAL_ROOT_BUDGET_RECONCILIATION_FAILED")
        except WorkerUnavailable:
            # The fenced checkpoint may have committed before transport failed.
            # Leave the existing lease eligible for bounded recovery.
            raise JobOutcomeUnknown from None
        return result.model_dump(mode="json", exclude_none=True)
    return handle


async def dispatch_objectives(rpc, stop, operation):
    from redis_coordination import signal_job
    while not stop.is_set():
        try:
            for _ in range(5):
                outcome = json.loads(await rpc(operation, {}))
                if outcome == "idle":
                    break
                if outcome == "queued":
                    await signal_job()
        except (WorkerUnavailable, ValueError, TypeError):
            logging.getLogger("thinkframe.worker").warning("Objective dispatch unavailable")
        try:
            await asyncio.wait_for(stop.wait(), timeout=5)
        except TimeoutError:
            pass


async def main():
    if not enabled():
        raise RuntimeError("Local durable execution disabled")
    origin,key=connection()
    stop=asyncio.Event()
    loop=asyncio.get_running_loop()
    for sig in (signal.SIGTERM,signal.SIGINT):
        try:
            loop.add_signal_handler(sig,stop.set)
        except NotImplementedError:
            signal.signal(sig,lambda *_:loop.call_soon_threadsafe(stop.set))
    async with httpx.AsyncClient(base_url=origin,headers={"apikey":key,"Authorization":"Bearer "+key},
                                trust_env=False,follow_redirects=False,timeout=10) as client:
        rpc=LocalRPC(client)
        store=LocalWorkerStore(rpc)
        worker_id=uuid4()
        worker=DurableWorker(store,{"local_chat":make_handler(rpc,store,worker_id)},lease_seconds=30,worker_id=worker_id)
        # Retention is enforced by read/context RPCs. Physical cleanup is an
        # explicit maintenance operation, not a hidden destructive startup step.
        logging.getLogger("thinkframe.worker").info("Local durable worker started")
        async with asyncio.TaskGroup() as group:
            if os.getenv("THINKFRAME_SCHEDULED_OBJECTIVES") == "true":
                group.create_task(dispatch_objectives(rpc, stop,"dispatch_objective"))
                group.create_task(dispatch_objectives(rpc, stop,"dispatch_answer_tool"))
                group.create_task(dispatch_objectives(rpc, stop,"dispatch_branch"))
            if os.getenv("THINKFRAME_HYBRID_RECOVERY") == "true":
                group.create_task(dispatch_objectives(rpc, stop,"dispatch_local_recovery"))
            if os.getenv("THINKFRAME_AUTO_SWITCH_SCOPE"):
                from residency_worker import recover_residency
                group.create_task(recover_residency(rpc, worker_id, stop))
            group.create_task(worker.serve(stop))


if __name__=="__main__":
    asyncio.run(main())
