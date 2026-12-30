"""Caller-authorized private API for disposable synthetic conversations."""
import asyncio
import json
import os
from typing import Annotated
from uuid import UUID

import httpx
from fastapi import HTTPException, Query, Request, Response, Security
from fastapi.security import APIKeyHeader
from fastapi.responses import StreamingResponse
from pydantic import TypeAdapter, ValidationError

from execution_json import checked_command, decode_execution_json
from offline_contracts import (
    CancelRequest, CancelResult, CancelRunCommand, CreateThreadCommand,
    ListRunsCommand, ListThreadsCommand, OfflineCommand, ReadRunCommand,
    Run, RunCreate, SubmitRunCommand, Thread, ThreadCreate, TERMINAL, offline_enabled,
)

Bearer = Annotated[str | None, Security(APIKeyHeader(name="Authorization", scheme_name="SupabaseAccessToken",
    description="Bearer followed by the caller's Supabase access token.",auto_error=False))]

RPC_NAMES = {"personal_chat_copies", "recent_objective_intakes", "consolidate_knowledge", "invalidate_reviewed_knowledge_index", "document_history", "objective_copy_status", "objective_evidence_usage", "objective_retained_usage", "objective_apply_compaction", "objective_release_clarifications", "objective_candidate_review", "objective_turn_choices", "objective_specialist_capacity", "objective_group_input",
             "retain_objective_citations", "interpretation_instructions","interpretation_local_context","record_interpretation_structure","objective_interpretation_result","objective_direct_result","objective_media_inputs","objective_index_readiness","launch_objective_tool","objective_source_options","objective_intake","objective_plan_review","objective_planning_attempt","preview_objective_knowledge","read_objective_launch","launch_objective_intake","launch_objective_gemini","search_private_outputs","route_siblings","submit_reviewed_turn","stop_route_tree","template_manager","workspace_billing","read_workspace_invoice","read_workspace_billing_history","hosted_route_readiness","compute_availability","vision_library","neural_jobs","intelligence_inventory","submit_intelligence_route","submit_retained_local_recovery","hosted_objective_token_budget","submit_mixed_objective","revoke_mixed_tool","gemini_sibling_policy","submit_confirmed_gemini_siblings","hosted_effect_capacity","submit_authorized_gemini","submit_authorized_gemini_turn","revoke_local_tool","private_context_search","submit_context_gemini","role_admission","route_observations","comparable_routes","submit_observed_route","quoted_statements","schedule_branches","speech_jobs","media_render_jobs","forget_conversation","schedule_answer_tool","capacity_report","capacity_timeline","artifact_delivery","hybrid_root","submit_agent_objective","submit_granted_objective","reporting_documents","gemini_routes","project_board","local_tool_journal","objective_control","schedule_objective","gemini_turn","list_knowledge_filing","file_knowledge_document","search_filed_documents","match_filed_chunks","media_library","workspace_statement","gemini_history_index","workspace_execution_policy","workspace_library","create_workflow_schedule","list_workflow_schedules","schedule_history","change_workflow_schedule","halt_workflow_schedule","trigger_workflow_schedule","submit_confirmed_gemini_child","gemini_objective_plan","hosted_objective_recovery","forget_hosted_objective","list_gemini_chats","read_gemini_chat","forget_gemini_chat","request_knowledge_share","list_knowledge_shares","change_knowledge_share","submit_workflow_citations", "submit_workflow_continuation","submit_local_ai_run","submit_local_with_context","list_local_ai_runs","read_local_ai_run","forget_local_ai_run","save_offline_agent","list_offline_agents","submit_offline_agent_run","list_offline_agent_runs","read_offline_agent_run",
             "create_offline_thread","list_offline_threads","submit_offline_run","list_offline_runs",
             "read_offline_run","cancel_durable_job","cancel_offline_lane",
             "workflow_activity","submit_tool_workflow","read_tool_workflow","list_tool_workflows","queue_knowledge_reindex","list_knowledge_documents","list_knowledge_ingests","list_knowledge_memories","queue_knowledge_ingest",
             "search_knowledge_documents","match_knowledge_chunks","search_hybrid_knowledge","remember_preference","replace_preference","forget_knowledge_document","forget_preference",
             "objective_tool_review", "cancel_objective_tool_run", "publish_reviewed_tool_result", "save_remaining_tool_work",
             "choose_objective_note", "review_route_graph","submit_reviewed_graph_operation","read_graph_operation_admission",
             "authorize_graph_nodes","revoke_graph_node_authorization","cancel_reviewed_graph_nodes",
             "review_graph_media_sources","authorize_graph_media_operation","read_graph_media_authorization",
             "review_graph_model_operation","authorize_graph_model_operation","read_graph_model_operation_authorization",
             "caption_revisions","caption_regeneration_candidates","review_caption_regeneration","adopt_caption_regeneration","read_caption_adoption_ack",
             "billing_command_ack","template_governance_ack","read_graph_budget_acknowledgement","read_graph_resource_usage","configure_graph_resource_limits",
             "read_graph_adaptation","propose_graph_revision","accept_graph_revision","reject_graph_neural_revision",
             "workspace_entitlements","check_workspace_execution_entitlement","read_neural_longform_progress",
             "read_streaming_pcm_sources","read_neural_streaming_progress",
             "review_template_installation","template_governance","read_connector_registry","training_jobs","knowledge_lifecycle","read_knowledge_references",
             "read_neural_operation_capabilities","read_neural_video_progress","neural_execution_statuses","graph_neural_replacement_statuses","submit_neural_replacement","neural_erased_execution_history","upsert_autonomous_execution","record_autonomous_execution_step","submit_reviewed_aai_execution","read_aai_execution_request","cancel_aai_execution_request","dispatch_aai_execution_requests","record_deliverable_artifact","publish_deliverable_artifact","read_deliverable_artifacts","set_aai_sandbox_permission", "change_reviewed_aai_permission","aai_worker_availability","read_residency_history","read_local_release_receipts","dispatch_objective_model","direct_tool_consent"}


# Review, authorization and publication must see the same unambiguous
# decisions as the worker, including nested step and artifact records.
_EXECUTION_RESPONSES = frozenset({
    "consolidate_knowledge", "invalidate_reviewed_knowledge_index",
    "document_history", "objective_intake", "recent_objective_intakes", "objective_tool_review", "objective_copy_status", "read_aai_execution_request",
    "submit_reviewed_aai_execution", "set_aai_sandbox_permission", "change_reviewed_aai_permission", "save_remaining_tool_work",
    "cancel_objective_tool_run", "read_deliverable_artifacts", "publish_deliverable_artifact",
    "publish_reviewed_tool_result",
})


async def evidence_limit_reached(response):
    """Classify only known private renderer limits. Never surface database error text."""
    body = bytearray()
    async for chunk in response.aiter_bytes():
        if len(body) + len(chunk) > 2048:
            return False
        body.extend(chunk)
    try:
        error = decode_execution_json(body)
    except (ValueError, RecursionError):
        return False
    return (isinstance(error, dict) and error.get("code") == "22023"
            and error.get("message") in ("Evidence too large", "Full evidence exceeds context limit"))


async def rpc(upstream,headers,name,params,shape):
    if name not in RPC_NAMES:
        raise HTTPException(500,"Unavailable")
    try:
        async with upstream.stream("POST","/rest/v1/rpc/"+name,headers=headers,json=params) as response:
            if response.status_code!=200:
                if response.status_code==401:
                    raise HTTPException(401,"Unauthorized")
                if response.status_code==403:
                    raise HTTPException(403,"Forbidden")
                if response.status_code==409:
                    raise HTTPException(409,"Request conflict")
                if response.status_code==400:
                    if name == "preview_objective_knowledge" and await evidence_limit_reached(response):
                        raise HTTPException(413, "Local evidence exceeds the context budget")
                    raise HTTPException(400,"Invalid request")
                raise HTTPException(503,"Offline service unavailable")
            body=bytearray()
            async for chunk in response.aiter_bytes():
                if len(body)+len(chunk)>2*1024*1024:
                    raise HTTPException(502,"Offline response too large")
                body.extend(chunk)
        adapter = TypeAdapter(shape)
        if name in _EXECUTION_RESPONSES:
            value = adapter.validate_python(decode_execution_json(body))
        else:
            value = adapter.validate_json(checked_command(body))
        if (name == "gemini_turn" and params.get("p_action") != "thread") or name in {"dispatch_objective_model", "submit_reviewed_turn","submit_retained_local_recovery","submit_mixed_objective","submit_authorized_gemini","submit_authorized_gemini_turn","hybrid_root","submit_agent_objective","submit_granted_objective","submit_offline_run", "submit_offline_agent_run", "queue_knowledge_ingest", "queue_knowledge_reindex", "submit_tool_workflow", "submit_workflow_citations", "submit_workflow_continuation","submit_local_ai_run","submit_local_with_context","submit_confirmed_gemini_child","submit_confirmed_gemini_siblings", "trigger_workflow_schedule"}:
            from redis_coordination import signal_job
            await signal_job()
        return value
    except (httpx.HTTPError,ValidationError,ValueError):
        raise HTTPException(503,"Offline service unavailable") from None


COMMAND = TypeAdapter(OfflineCommand)
MAX_COMMAND_BYTES = 32000
MAX_RESPONSE_BYTES = 2 * 1024 * 1024
MAX_STREAM_BYTES = 4 * 1024 * 1024
MAX_STREAM_FRAMES = 150
UNAVAILABLE_FRAME = 'event: unavailable\ndata: {"code": "STREAM_INTERRUPTED"}\n\n'


def bound_record(data, workspace_id, identifier):
    if data.workspace_id != workspace_id or data.id != identifier:
        raise HTTPException(502, "Invalid offline resource scope")
    return data


def bound_command_result(command, result):
    if isinstance(command, CancelRunCommand):
        return result
    rows = result if isinstance(result, list) else [result]
    maximum = 100 if isinstance(command, ListThreadsCommand) else 50 if isinstance(command, ListRunsCommand) else 1
    if len(rows) > maximum or any(row.workspace_id != command.workspace_id for row in rows):
        raise HTTPException(502, "Invalid offline result scope")
    if len({row.id for row in rows}) != len(rows):
        raise HTTPException(502, "Invalid offline resource identity")
    if isinstance(command, (ReadRunCommand, CreateThreadCommand, SubmitRunCommand)):
        bound_record(result, command.workspace_id, command.id)
    if isinstance(command, ListRunsCommand) and any(row.thread_id != command.thread_id for row in rows):
        raise HTTPException(502, "Invalid offline run history")
    if isinstance(command, SubmitRunCommand) and (
        result.thread_id != command.thread_id or result.models != command.models
    ):
        raise HTTPException(502, "Invalid offline run binding")
    return result


async def read_json_body(request: Request, limit: int, *, timeout=5, media_status=400, timeout_status=400):
    if (len(request.headers.getlist("content-type")) != 1
            or len(request.headers.getlist("content-encoding")) > 1
            or request.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "application/json"
            or request.headers.get("content-encoding", "identity").lower() != "identity"):
        raise HTTPException(media_status, "Application JSON required")
    declared = request.headers.get("content-length")
    if len(request.headers.getlist("content-length")) > 1:
        raise HTTPException(400, "Ambiguous request content length")
    if declared is not None and (len(declared) > 10 or not declared.isascii() or not declared.isdecimal() or int(declared) > limit):
        raise HTTPException(413, "Request exceeds its byte ceiling")
    raw = bytearray()
    try:
        async with asyncio.timeout(timeout):
            async for chunk in request.stream():
                if len(raw) + len(chunk) > limit:
                    raise HTTPException(413, "Request exceeds its byte ceiling")
                raw.extend(chunk)
    except TimeoutError:
        raise HTTPException(timeout_status, "Request body timed out") from None
    if declared is not None and int(declared) != len(raw):
        raise HTTPException(400, "Request content length changed")
    return raw


async def read_command(request: Request):
    body = await read_json_body(request, MAX_COMMAND_BYTES)
    try:
        return COMMAND.validate_json(checked_command(body))
    except (ValidationError, TimeoutError, UnicodeError, ValueError):
        # Do not reflect prompts or validation inputs.
        raise HTTPException(400, "Invalid offline command") from None


def install_offline_routes(app,credentials,authenticated_user,client):
    async def invoke(authorization,name,params,shape):
        if not offline_enabled():
            raise HTTPException(404,"NOT_FOUND")
        origin,headers=credentials(authorization)
        try:
            async with asyncio.timeout(10),client(origin) as upstream:
                await authenticated_user(upstream,headers)
                return await rpc(upstream,headers,name,params,shape)
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Offline service unavailable") from None

    @app.get("/v1/offline/threads",response_model=list[Thread])
    async def list_threads(authorization: Bearer, workspace_id: UUID,limit: Annotated[int,Query(ge=1,le=100)]=100):
        return await invoke(authorization,"list_offline_threads",{"p_workspace":str(workspace_id),"p_limit":limit},list[Thread])

    @app.post("/v1/offline/threads",response_model=Thread)
    async def create_thread(body: ThreadCreate,authorization: Bearer):
        return await invoke(authorization,"create_offline_thread",{"p_workspace":str(body.workspace_id),"p_id":str(body.id),"p_title":body.title},Thread)

    @app.get("/v1/offline/runs",response_model=list[Run])
    async def list_runs(authorization: Bearer,workspace_id: UUID,thread_id: UUID | None=None,
                        limit: Annotated[int,Query(ge=1,le=50)]=50):
        return await invoke(authorization,"list_offline_runs",{"p_workspace":str(workspace_id),"p_thread":str(thread_id) if thread_id else None,"p_limit":limit},list[Run])

    @app.post("/v1/offline/runs",response_model=Run)
    async def submit(body: RunCreate,authorization: Bearer):
        return await invoke(authorization,"submit_offline_run",{"p_workspace":str(body.workspace_id),"p_id":str(body.id),
            "p_thread":str(body.thread_id) if body.thread_id else None,"p_prompt":body.prompt,"p_models":body.models,
            "p_regenerate":str(body.regenerate_id) if body.regenerate_id else None},Run)

    @app.get("/v1/offline/runs/{run_id}",response_model=Run)
    async def read_run(run_id: UUID,authorization: Bearer,workspace_id: UUID):
        data = await invoke(authorization,"read_offline_run",{"p_workspace":str(workspace_id),"p_id":str(run_id)},Run)
        return bound_record(data, workspace_id, run_id)

    @app.post("/v1/offline/runs/{run_id}/cancel",response_model=CancelResult)
    async def cancel(run_id: UUID,body: CancelRequest,authorization: Bearer):
        params={"p_workspace":str(body.workspace_id),"p_id":str(run_id)}
        # Verify ownership of this feature resource before calling the generic cancel RPC.
        await read_run(run_id, authorization, body.workspace_id)
        if body.model:
            params["p_model"]=body.model
        code=await invoke(authorization,"cancel_offline_lane" if body.model else "cancel_durable_job",params,str)
        try:
            return CancelResult(status=code)
        except ValidationError:
            raise HTTPException(502, "Invalid cancellation result") from None

    @app.post("/internal/offline/command", include_in_schema=False)
    async def offline_command(request: Request, authorization: Bearer):
        if not offline_enabled() or os.getenv("PYTHON_OFFLINE_COMMANDS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        command = await read_command(request)
        # Reuse the same caller-authenticated resource handlers and RPCs.
        # There is no separate mutation path or replay after an uncertain write.
        if isinstance(command, ListThreadsCommand):
            result = await list_threads(authorization, command.workspace_id)
        elif isinstance(command, CreateThreadCommand):
            result = await create_thread(command, authorization)
        elif isinstance(command, ListRunsCommand):
            result = await list_runs(authorization, command.workspace_id, command.thread_id)
        elif isinstance(command, SubmitRunCommand):
            result = await submit(command, authorization)
        elif isinstance(command, ReadRunCommand):
            result = await read_run(command.id, authorization, command.workspace_id)
        else:
            result = await cancel(command.id, command, authorization)
        result = bound_command_result(command, result)
        data = [row.model_dump(mode="json") for row in result] if isinstance(result, list) else result.model_dump(mode="json")
        encoded = json.dumps({"data": data}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if len(encoded) > MAX_RESPONSE_BYTES:
            raise HTTPException(502, "Offline response too large")
        return Response(encoded, media_type="application/json", headers={"Cache-Control": "no-store"})

    @app.get("/v1/offline/runs/{run_id}/events",response_class=StreamingResponse,
             responses={200:{"content":{"text/event-stream":{}}}})
    async def events(run_id: UUID,authorization: Bearer,workspace_id: UUID,request: Request):
        initial = await read_run(run_id, authorization, workspace_id)
        async def stream():
            current=initial
            previous=None
            bytes_sent = 0
            frames_sent = 0
            try:
                async with asyncio.timeout(30):
                    while True:
                        if await request.is_disconnected():
                            return
                        encoded=current.model_dump_json()
                        if encoded!=previous:
                            frame = "data: " + encoded + "\n\n"
                            size = len(frame.encode("utf-8"))
                            if (bytes_sent + size + len(UNAVAILABLE_FRAME.encode()) > MAX_STREAM_BYTES
                                    or frames_sent + 2 > MAX_STREAM_FRAMES):
                                yield UNAVAILABLE_FRAME
                                return
                            yield frame
                            bytes_sent += size
                            frames_sent += 1
                            previous=encoded
                        if current.state in TERMINAL:
                            return
                        await asyncio.sleep(0.3)
                        current = await read_run(run_id, authorization, workspace_id)
            except (TimeoutError,HTTPException):
                # No terminal success is fabricated. The caller may reconnect and read durable state.
                if not await request.is_disconnected():
                    yield UNAVAILABLE_FRAME
        return StreamingResponse(stream(),media_type="text/event-stream",headers={"Cache-Control":"no-store","X-Accel-Buffering":"no"})
