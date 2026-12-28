"""Caller-scoped Gemini queue, history, cancellation, and verified answer release."""
import asyncio
import os
import hmac
import json
from fractions import Fraction
from hashlib import sha256
from gemini_chat_contracts import ReviewedTurn, Routes, Reroute, RouteOption, ComparableRoute, profile_for
from uuid import UUID
import httpx
from execution_json import checked_command
from fastapi import HTTPException, Request
from pydantic import TypeAdapter, ValidationError
from offline_api import Bearer,rpc
from run_events import DurableRunEvents
from gemini_chat_contracts import (AgentAdvance, AgentList, AgentRead, AgentStart, Command, Compare, Continue, RunAction,
                                   ContextPreview, ContextSubmit, GeminiContextPreview,
                                   GeminiAgentView, GeminiRun, ListRuns, Regenerate, Submit, caller_allowed)
from gemini_chat_contracts import HostedEffectCapacity, HostedEffectCapacityView, ForgetThread, ObjectiveStop, ObjectiveControl, ThreadPage, Edit, Browse, Organize, HistoryEntry, ObjectiveStart, ObjectiveRead, ObjectiveAdvance, ObjectiveSiblings, GeminiSiblingPolicy, ObjectivePlanState, ObjectiveRecovery, ObjectiveForget, ObjectiveRecoveryView
from gemini_chat_contracts import HostedObjectiveTokenBudget
from gemini_objective import objective_view, root_request
from gemini_context import build_preview
from gemini_agent import agent_prompt, continuation_prompt, output_limit, read_agent, root_manifest

COMMAND=TypeAdapter(Command)

def ranking(entry, priority):
    # Sparse observations are shown but cannot beat measured candidates on
    # performance. A released length stop is not proof of answer quality.
    fallback=(entry["input_bound"],entry["median_ms"] if entry["samples"]>=3 else 120001,entry["model_id"])
    if priority in (None,"bound"):
        return fallback
    if entry["samples"]<3:
        return (1,0,*fallback)
    score={"first":entry["median_first_ms"],"elapsed":entry["median_ms"],
           "tokens":entry["median_tokens"],"completion":Fraction(entry["length_stops"],entry["samples"])}
    return (0,score[priority],*fallback)


def install_gemini_chat_routes(app,credentials,authenticated_user,client):
    streams = DurableRunEvents()
    @app.post("/v1/gemini/chats",response_model=GeminiRun | list[GeminiRun] | list[HistoryEntry] | GeminiAgentView | GeminiContextPreview | ObjectiveRecoveryView | HostedEffectCapacityView | dict)
    async def gemini_chats(request: Request,authorization: Bearer):
        if request.headers.get("content-type","").split(";",1)[0].strip().lower()!="application/json":
            raise HTTPException(400,"JSON required")
        raw=bytearray()
        try:
            async with asyncio.timeout(5):
                async for chunk in request.stream():
                    if len(raw)+len(chunk)>16384:
                        raise HTTPException(413,"Request too large")
                    raw.extend(chunk)
            body=COMMAND.validate_json(checked_command(raw))
        except (ValidationError,ValueError,TimeoutError):
            raise HTTPException(400,"Invalid Gemini chat command") from None
        return await execute(body, authorization)

    @app.get("/v1/gemini/chats/{run_id}/events", include_in_schema=False)
    async def gemini_events(run_id: UUID, workspace_id: UUID, request: Request, authorization: Bearer):
        async def load():
            return await execute(RunAction(operation="read", workspace_id=workspace_id, id=run_id), authorization)
        return await streams.response(request, workspace_id, run_id, load, gemini=True)

    async def execute(body: Command, authorization):
        origin,headers=credentials(authorization)
        params={"p_workspace":str(body.workspace_id)}
        try:
            # Only locally composed vector-context preview/submission needs
            # the embedding service's bounded startup and request window.
            deadline = 70 if isinstance(body, (ContextPreview, ContextSubmit)) and body.document_query and body.method in ("vector", "hybrid") else 10
            async with asyncio.timeout(deadline),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                def bind(row, identifier=None):
                    if (row.workspace_id, row.actor_id) != (body.workspace_id, actor):
                        raise HTTPException(502, "Invalid Gemini scope")
                    if identifier is not None and row.id != identifier:
                        raise HTTPException(502, "Invalid Gemini identity")
                    return row

                async def read(identifier):
                    return bind(await rpc(upstream, headers, "read_gemini_chat",
                                          {**params, "p_id": str(identifier)}, GeminiRun), identifier)
                async def submit(identifier, prompt, maximum):
                    model = os.getenv("AI_GEMINI_MODEL_ID")
                    if not model or getattr(body,"consent",False) is not True:
                        raise HTTPException(403,"Explicit Gemini consent required")
                    data = bind(await rpc(upstream, headers, "submit_authorized_gemini", {
                        **params, "p_id": str(identifier), "p_prompt": prompt,
                        "p_max_output": maximum, "p_model": model, "p_consent": True}, GeminiRun), identifier)
                    if (data.prompt, data.max_output, data.model_id) != (prompt, maximum, model):
                        raise HTTPException(502, "Invalid Gemini request binding")
                    return data

                async def current_objective(root):
                    stop = isinstance(body, ObjectiveStop)
                    control = None
                    if stop:
                        # A damaged optional checkpoint must never prevent a stop.
                        control = await rpc(upstream, headers, "objective_control", {
                            **params, "p_root": str(root.id), "p_stop": True, "p_active": None,
                        }, ObjectiveControl)
                    parallel_revision = None
                    if not stop and root.answer_state == "available" and os.getenv("THINKFRAME_GEMINI_PARALLEL_SIBLINGS") == "true":
                        policy = bind(await rpc(upstream, headers, "gemini_sibling_policy", {
                            **params, "p_root": str(root.id),
                        }, GeminiSiblingPolicy))
                        if policy.root_id != root.id:
                            raise HTTPException(502, "Invalid sibling policy scope")
                        parallel_revision = policy.revision
                    if not stop and os.getenv("THINKFRAME_GEMINI_OBJECTIVE_PLAN_LEDGER") == "true":
                        async def plan_call(action, manifest, digest, revision=None, plan=None, shape=ObjectivePlanState):
                            state = await rpc(upstream, headers, "gemini_objective_plan", {
                                **params, "p_root": str(root.id), "p_action": action,
                                "p_revision": revision, "p_manifest_digest": digest,
                                "p_manifest": manifest, "p_plan": plan,
                            }, shape)
                            if state is not None and (
                                state.root_id != root.id or state.workspace_id != root.workspace_id
                                or state.actor_id != root.actor_id or state.manifest_digest != digest
                                or state.manifest != manifest
                            ):
                                raise HTTPException(502, "Invalid objective plan scope")
                            return state

                        async def read_plan(manifest, digest):
                            return await plan_call("read", manifest, digest, shape=ObjectivePlanState | None)

                        async def save_plan(revision, manifest, digest, plan):
                            return await plan_call("save", manifest, digest, revision, plan, ObjectivePlanState)

                        view = await objective_view(root, read, read_plan, save_plan, parallel_revision)
                    else:
                        view = await objective_view(root, read, parallel_revision=parallel_revision)
                    if not stop:
                        token_budget = await rpc(upstream, headers, "hosted_objective_token_budget", {
                            **params, "p_root": str(root.id),
                        }, HostedObjectiveTokenBudget | None)
                        if token_budget is not None:
                            if (token_budget.root_id,token_budget.workspace_id,token_budget.actor_id)!=(root.id,root.workspace_id,root.actor_id):
                                raise HTTPException(502,"Invalid objective token budget scope")
                            view["token_budget"]=token_budget.model_dump(mode="json")
                        if view["status"]=="ready":
                            available=token_budget is not None and token_budget.within_limit
                            if available:
                                # This is an advisory preflight only. SQL independently
                                # charges the actual worker profile at claim and dispatch.
                                try:
                                    profile=profile_for(root.model_id)
                                    def fits(pending):
                                        bound=profile.input_tokens_upper_bound*len(pending)
                                        return (token_budget.input_charged+bound<=token_budget.input_limit
                                            and token_budget.total_charged+bound+sum(p["max_output"] for p in pending)<=token_budget.total_limit)
                                    available=fits([view["next"]])
                                    siblings=view.get("siblings")
                                    if siblings and not fits(siblings["children"]):
                                        view.pop("siblings",None)
                                except (OSError,ValueError,KeyError,TypeError):
                                    available=False
                            if not available:
                                view.pop("siblings",None)
                                view.update(status="blocked",next=None,reason="budget_unavailable")
                    if control is None:
                        control = await rpc(upstream, headers, "objective_control", {
                            **params, "p_root": str(root.id), "p_stop": False, "p_active": None,
                        }, ObjectiveControl)
                    if control.local_outcome:
                        view.update(local_job=control.local_job,local_outcome=control.local_outcome)
                    if control.stopped or control.missing:
                        view.pop("siblings", None)
                        view.update(status="blocked", next=None,
                                    reason="stopped" if control.stopped else "missing_request")
                    return view

                if isinstance(body, HostedEffectCapacity):
                    return bind(await rpc(upstream, headers, "hosted_effect_capacity",
                                          params, HostedEffectCapacityView))

                if isinstance(body, ObjectiveRecovery):
                    result = await rpc(upstream, headers, "hosted_objective_recovery", {
                        **params, "p_root": str(body.root_id),
                    }, ObjectiveRecoveryView)
                    if (result.root_id, result.workspace_id, result.actor_id) != (body.root_id, body.workspace_id, actor):
                        raise HTTPException(502, "Invalid objective recovery scope")
                    return result

                if isinstance(body, ObjectiveForget):
                    removed = await rpc(upstream, headers, "forget_hosted_objective", {
                        **params, "p_root": str(body.root_id),
                        "p_ids": [str(identifier) for identifier in body.ids], "p_consent": body.consent,
                    }, bool)
                    if not removed:
                        raise HTTPException(409, "Objective group changed")
                    return {"removed": True}

                if isinstance(body, (ObjectiveStart, ObjectiveRead, ObjectiveAdvance, ObjectiveSiblings, ObjectiveStop)):
                    if isinstance(body, (ObjectiveRead, ObjectiveStop)):
                        return await current_objective(await read(body.root_id))
                    if not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    if isinstance(body, ObjectiveStart):
                        prompt, limit = root_request(body.id, body.task, body.max_output, adaptive="auto",
                            aggregate_input_limit=body.aggregate_input_limit,aggregate_total_limit=body.aggregate_total_limit)
                        if body.aggregate_input_limit is not None or body.aggregate_total_limit is not None:
                            try:
                                profile=profile_for(os.getenv("AI_GEMINI_MODEL_ID"))
                                profile.check_bounds(profile.model_id,prompt,limit,profile.context_window,profile.max_output_tokens)
                                bound=profile.input_tokens_upper_bound
                            except (ValueError,TypeError,OSError,KeyError):
                                raise HTTPException(409,"Current model token evidence unavailable") from None
                            if ((body.aggregate_input_limit is not None and bound>body.aggregate_input_limit)
                                    or (body.aggregate_total_limit is not None and bound+limit>body.aggregate_total_limit)):
                                raise HTTPException(400,"Aggregate ceiling is below the first request's conservative reservation")
                        if body.allow_local_recovery:
                            from local_run_contracts import enabled as local_enabled, local_database
                            if (not local_database(origin) or not local_enabled()
                                    or os.getenv("THINKFRAME_HYBRID_RECOVERY")!="true"):
                                raise HTTPException(404, "Hybrid recovery unavailable")
                            root = bind(await rpc(upstream, headers, "hybrid_root", {
                                **params,"p_id":str(body.id),"p_prompt":prompt,
                                "p_max_output":limit,"p_consent":True,
                            },GeminiRun),body.id)
                            if (root.prompt,root.max_output)!=(prompt,limit):
                                raise HTTPException(502,"Invalid objective binding")
                            return await current_objective(root)
                        return await current_objective(await submit(body.id, prompt, limit))
                    root = await read(body.root_id)
                    view = await current_objective(root)
                    if isinstance(body, ObjectiveSiblings):
                        proposal = view.get("siblings")
                        if (not proposal or body.revision != proposal["revision"]
                                or root.model_id != os.getenv("AI_GEMINI_MODEL_ID")):
                            raise HTTPException(409, "Sibling policy or objective changed")
                        children = proposal["children"]
                        if any(consent.id != UUID(child["id"]) or
                               not hmac.compare_digest(consent.digest, child["digest"])
                               for consent, child in zip(body.children, children)):
                            raise HTTPException(409, "Sibling consent changed")
                        admitted = await rpc(upstream, headers, "submit_confirmed_gemini_siblings", {
                            **params, "p_root": str(root.id), "p_revision": body.revision,
                            "p_children": [{"id": child["id"], "prompt": child["prompt"],
                                "max_output": child["max_output"], "digest": child["digest"],
                                "consent": True, "sources": [key for key in child["sources"] if key != str(root.id)]}
                                for child in children],
                        }, list[GeminiRun])
                        if len(admitted) != 2:
                            raise HTTPException(502, "Invalid sibling admission")
                        for row, child in zip(admitted, children):
                            bind(row, UUID(child["id"]))
                            if (row.prompt, row.max_output, row.model_id) != (
                                    child["prompt"], child["max_output"], root.model_id):
                                raise HTTPException(502, "Invalid sibling dispatch")
                        return await current_objective(root)
                    pending = view["next"]
                    if (not pending or not hmac.compare_digest(pending["digest"], body.digest)
                            or root.model_id != os.getenv("AI_GEMINI_MODEL_ID")
                            or not caller_allowed(actor, body.workspace_id)):
                        raise HTTPException(409, "Objective changed or unavailable")
                    child = bind(await rpc(upstream, headers, "submit_confirmed_gemini_child", {
                        **params, "p_root": str(root.id), "p_id": pending["id"],
                        "p_prompt": pending["prompt"], "p_max_output": pending["max_output"],
                        "p_digest": body.digest, "p_consent": body.consent,
                        # The RPC locks and checks the root independently. A structural
                        # root is also evidence, so list only the other two sources.
                        "p_sources": [key for key in pending["sources"] if key!=str(root.id)],
                    }, GeminiRun), UUID(pending["id"]))
                    if (child.prompt, child.max_output, child.model_id) != (
                            pending["prompt"], pending["max_output"], root.model_id):
                        raise HTTPException(502, "Invalid objective dispatch")
                    return await current_objective(root)

                if isinstance(body, (ContextPreview, ContextSubmit)):
                    if not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    preview = await build_preview(upstream, headers, body, actor)
                    if isinstance(body, ContextPreview):
                        return preview
                    if not hmac.compare_digest(preview.digest, body.digest):
                        raise HTTPException(409, "Context changed; preview again before confirming")
                    if await authenticated_user(upstream, headers) != actor or not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    # Confirmation copies the exact user-approved prompt into
                    # the existing durable request; no new credential or effect.
                    result = bind(await rpc(upstream,headers,"submit_context_gemini",{
                        **params, "p_id":str(body.id), "p_prompt":preview.prompt,
                        "p_max_output":preview.max_output, "p_model":preview.model_id,
                        "p_consent":body.consent,
                    },GeminiRun),body.id)
                    if (result.prompt,result.max_output,result.model_id) != (
                            preview.prompt,preview.max_output,preview.model_id):
                        raise HTTPException(409, "Gemini model configuration changed")
                    return result

                if isinstance(body, ForgetThread):
                    return {"removed": await rpc(upstream, headers, "forget_conversation", {
                        **params, "p_source": str(body.id), "p_stamp": body.conversation_stamp,
                        "p_count": body.turn_count, "p_consent": body.consent,
                    }, bool)}
                if isinstance(body, (Browse, Organize)):
                    entries = await rpc(upstream, headers, "gemini_history_index", {
                        **params, "p_command":body.model_dump(mode="json", exclude={"workspace_id"}),
                    }, list[HistoryEntry])
                    if len(entries) > 100 or len({row.id for row in entries}) != len(entries):
                        raise HTTPException(502, "Invalid history index")
                    if isinstance(body, Organize) and (len(entries) != 1 or entries[0].revision != body.revision + 1):
                        raise HTTPException(409, "History changed")
                    return [bind(row, body.id if isinstance(body, Organize) else None) for row in entries]
                if isinstance(body, (ListRuns, AgentList)):
                    rows=await rpc(upstream,headers,"list_gemini_chats",params,list[GeminiRun])
                    if len(rows)>10 or len({row.id for row in rows})!=len(rows):
                        raise HTTPException(502,"Invalid Gemini history")
                    rows = [bind(row) for row in rows]
                    return [row for row in rows if root_manifest(row) is not None] if isinstance(body, AgentList) else rows
                if isinstance(body, AgentRead):
                    return await read_agent(await read(body.root_id), read)
                if isinstance(body, (AgentStart, AgentAdvance)):
                    if not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    if isinstance(body, AgentStart):
                        prompt = agent_prompt(body.id, body.task, body.max_output, "draft", [])
                        root = await submit(body.id, prompt, output_limit(body.max_output, "draft"))
                        return await read_agent(root, read)
                    root = await read(body.root_id)
                    if root.model_id != os.getenv("AI_GEMINI_MODEL_ID"):
                        raise HTTPException(409, "Agent model configuration changed")
                    view = await read_agent(root, read)
                    target = next(stage for stage in view.stages if stage.role == body.stage)
                    if target.run is not None:
                        return view
                    if view.next_stage != body.stage:
                        raise HTTPException(409, "Agent dependency not released")
                    dependencies = []
                    for stage in view.stages:
                        if stage.role == body.stage:
                            break
                        if stage.run is None or stage.run.answer_state != "available":
                            raise HTTPException(409, "Agent dependency not released")
                        dependencies.append((stage.role, stage.run))
                    prompt = agent_prompt(root.id, view.task, view.max_output, body.stage, dependencies)
                    await submit(target.id, prompt, output_limit(view.max_output, body.stage))
                    return await read_agent(root, read)
                if isinstance(body, (Routes, Reroute)):
                    if not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    source = await read(body.source_id)
                    route = {**params, "p_source":str(source.id)}
                    priority = body.priority if isinstance(body,Routes) else None
                    if priority is not None:
                        options = await rpc(upstream,headers,"comparable_routes",route,list[ComparableRoute])
                    else:
                        options = await rpc(upstream,headers,"route_observations",route,list[RouteOption])
                    candidates = []
                    bindings = {}
                    for option in options:
                        try:
                            profile = profile_for(option.model_id)
                            profile.check_bounds(option.model_id, source.prompt, source.max_output,
                                                 option.input_limit, option.output_limit)
                        except (OSError, ValueError, KeyError):
                            continue
                        if option.model_id in bindings or (option.samples>0)!=(
                            option.median_first_ms is not None and option.median_ms is not None):
                            raise HTTPException(502, "Invalid route observations")
                        # Usage observations can change between preview and consent.
                        # Any grant, profile, account or prompt change requires a fresh preview.
                        binding = [str(actor),str(body.workspace_id),str(source.id),option.binding,
                                   profile.model_dump_json(),source.max_output,source.prompt]
                        digest = sha256("\n".join(map(str,binding)).encode()).hexdigest()
                        bindings[option.model_id]=option.binding
                        candidates.append({"model_id":option.model_id,"digest":digest,
                                           "input_bound":profile.input_tokens_upper_bound,
                                           "remaining_requests":option.remaining_requests,"samples":option.samples,
                                           "median_ms":option.median_ms,"median_first_ms":option.median_first_ms})
                        if isinstance(option,ComparableRoute):
                            candidates[-1].update(median_tokens=option.median_tokens,length_stops=option.length_stops)
                    candidates.sort(key=lambda entry:ranking(entry,priority))
                    if isinstance(body, Routes):
                        return {"workspace_id":body.workspace_id,"actor_id":actor,"source_id":source.id,
                                "prompt":source.prompt,"max_output":source.max_output,"options":candidates,
                                **({"priority":priority} if priority is not None else {})}
                    if not any(c["model_id"] == body.model_id and hmac.compare_digest(c["digest"],body.digest)
                               for c in candidates):
                        raise HTTPException(409, "Routing evidence changed")
                    result = bind(await rpc(upstream,headers,"submit_observed_route", {
                        "p_binding":bindings[body.model_id],
                        **route,"p_id":str(body.id),"p_model":body.model_id,"p_consent":True,
                        "p_prompt":source.prompt,"p_maximum":source.max_output,
                    },GeminiRun),body.id)
                    if (result.model_id,result.prompt,result.max_output)!=(body.model_id,source.prompt,source.max_output):
                        raise HTTPException(502,"Route mismatch")
                    return result
                if isinstance(body, Compare):
                    # Comparison is a read-only operation on independently
                    # settled responses, never a second provider invocation.
                    pending_reads = [asyncio.create_task(read(identifier)) for identifier in body.ids]
                    try:
                        results = await asyncio.gather(*pending_reads)
                    finally:
                        for task in pending_reads:
                            if not task.done():
                                task.cancel()
                        await asyncio.gather(*pending_reads, return_exceptions=True)
                    if any(row.answer_state != "available" for row in results):
                        raise HTTPException(409, "Comparison requires released answers")
                    return results
                if isinstance(body, ThreadPage):
                    rows = await rpc(upstream, headers, "gemini_turn", {
                        **params, "p_source": str(body.source_id), "p_action": "thread",
                        "p_id": None, "p_prompt": None, "p_max_output": None, "p_offset": body.offset,
                    }, list[GeminiRun])
                    if len(rows) > 10 or len({row.id for row in rows}) != len(rows):
                        raise HTTPException(502, "Invalid thread")
                    return [bind(row) for row in rows]
                if isinstance(body,ReviewedTurn):
                    if not caller_allowed(actor,body.workspace_id):
                        raise HTTPException(403,"Gemini execution not authorized")
                    source=await read(body.source_id)
                    if source.state not in ("succeeded","failed","cancelled") or source.answer_state=="accounting_pending":
                        raise HTTPException(409,"Source run is not settled")
                    prompt,maximum=body.prompt,body.max_output
                    if body.action=="continue":
                        prompt=continuation_prompt(source,prompt)
                    elif body.action=="regenerate":
                        prompt,maximum=source.prompt,source.max_output
                    inventory=await rpc(upstream,headers,"intelligence_inventory",{
                        **params,"p_source":None,"p_hosted":True},dict)
                    model=source.model_id
                    option=next((x for x in inventory["models"] if x["model_id"]==model and x["primary_model"]),None)
                    if not option or inventory["actor_id"]!=str(actor) or inventory["workspace_id"]!=str(body.workspace_id):
                        raise HTTPException(409,"Source model or connection unavailable")
                    profile=profile_for(model)
                    profile.check_bounds(model,prompt,maximum,option["input_limit"],option["output_limit"])
                    view={"id":str(body.id),"workspace_id":str(body.workspace_id),"actor_id":str(actor),
                          "source_id":str(source.id),"action":body.action,"model_id":model,"prompt":prompt,
                          "max_output":maximum,"binding":option["binding"],"evidence":profile.evidence_sha256,
                          "destination":"https://generativelanguage.googleapis.com/v1beta/"+model+":streamGenerateContent?alt=sse"}
                    digest=sha256(json.dumps(view,sort_keys=True,separators=(",",":")).encode()).hexdigest()
                    if body.operation=="turn_preview":
                        return {**view,"decision":digest}
                    if not hmac.compare_digest(digest,body.decision):
                        raise HTTPException(409,"Review the changed transfer")
                    row=bind(await rpc(upstream,headers,"submit_reviewed_turn",{
                        **params,"p_source":str(source.id),"p_action":body.action,"p_id":str(body.id),
                        "p_prompt":prompt,"p_max_output":maximum,"p_model":model,"p_consent":body.consent,
                        "p_binding":option["binding"],"p_evidence":profile.evidence_sha256,"p_decision":digest,
                    },GeminiRun),body.id)
                    if (row.prompt,row.max_output,row.model_id)!=(prompt,maximum,model):
                        raise HTTPException(502,"Changed turn scope")
                    return row
                if isinstance(body, (Submit, Regenerate, Continue)):
                    if not caller_allowed(actor, body.workspace_id):
                        raise HTTPException(403, "Gemini execution not authorized")
                    if isinstance(body, Regenerate):
                        source = await read(body.source_id)
                        if source.state not in {"succeeded", "failed", "cancelled"} or source.answer_state == "accounting_pending":
                            raise HTTPException(409, "Source run is not settled")
                        prompt, maximum = source.prompt, source.max_output
                    elif isinstance(body, Continue):
                        source = await read(body.source_id)
                        prompt, maximum = continuation_prompt(source, body.prompt), body.max_output
                    else:
                        prompt, maximum = body.prompt, body.max_output
                    # Each request remains explicitly consented, independently
                    # queued and independently subject to verified-cost release.
                    if isinstance(body, (Edit, Regenerate, Continue)):
                        row = bind(await rpc(upstream, headers, "submit_authorized_gemini_turn", {
                            **params, "p_source": str(body.source_id), "p_action": body.operation,
                            "p_id": str(body.id), "p_prompt": prompt, "p_max_output": maximum,
                            "p_model": (await read(body.source_id)).model_id if isinstance(body, Edit) else source.model_id,
                            "p_consent": body.consent,
                        }, GeminiRun), body.id)
                        if (row.prompt, row.max_output) != (prompt, maximum):
                            raise HTTPException(502, "Invalid turn binding")
                        return row
                    return await submit(body.id, prompt, maximum)
                data = await read(body.id)
                params["p_id"] = str(body.id)
                if body.operation=="cancel":
                    status=await rpc(upstream,headers,"cancel_durable_job",params,str)
                    if status not in {"CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"}:
                        raise HTTPException(502,"Invalid cancellation status")
                    return {"status":status}
                if body.operation=="forget":
                    return {"removed":await rpc(upstream,headers,"forget_gemini_chat",params,bool)}
                return data
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Gemini chat unavailable") from None
