"""Caller-scoped submission, read, and cancellation of durable pure-tool workflows."""
import asyncio
import json
import os
import re
from local_run_contracts import local_database
from redis_coordination import signal_job
from typing import Annotated, Literal
from uuid import UUID
from datetime import datetime

import httpx
from fastapi import HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, ValidationError

from durable_worker import DurableJob
from knowledge_context import authorize_workspace
from local_agent import SPECIALTIES
from offline_api import Bearer, rpc
from workflow_runtime import WorkflowPlan, enabled
from neural_media import NeuralCommand, NeuralView, execute_neural
from caption_revisions import CaptionCommand, CaptionView, execute_caption
from caption_regeneration import (
    CaptionRegenerationCommand, CaptionRegenerationCandidates, CaptionRegenerationReview,
    CaptionRegenerationAdoption, execute_caption_regeneration,
)
from longform_media import LongformCommand, LongformView, execute_longform
from streaming_caption_media import StreamingCaptionCommand, StreamingCaptionView, execute_streaming_captions
from video_interval_media import VideoIntervalCommand, VideoIntervalView, execute_video_intervals
from root_resources import RootResourceCommand, RootResourceView, read_root_resources
from private_media import MediaItem, MediaList, MediaReserve, media_library
from media_render_contracts import RenderCommand, RenderRow
from tool_registry import CAPABILITIES, ToolCapability, ToolName, enabled as tools_enabled


class Submit(WorkflowPlan):
    operation: Literal["submit"]
    workspace_id: UUID
    id: UUID


class ReadCancel(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["read","cancel"]
    workspace_id: UUID
    id: UUID


class ListRuns(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["list"]
    workspace_id: UUID


class ProgressRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["progress"]
    workspace_id: UUID
    id: UUID


class StepActivity(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    tool: ToolName
    state: Literal["pending","completed","skipped","unavailable"]


class Progress(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    actor_id: UUID
    id: UUID
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    attempt: int = Field(ge=0, le=5)
    nodes: list[StepActivity] = Field(min_length=1, max_length=8)


class CatalogRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["catalog"]
    workspace_id: UUID


class SpeechCommand(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["speech"]
    workspace_id: UUID
    action: Literal["submit","list","cancel","erase"]
    id: UUID | None = None
    path: str | None = Field(default=None,pattern=r"^[a-f0-9-]{36}/[a-f0-9-]{36}/[a-f0-9-]{36}\.(wav|aiff|mp3|flac|ogg|m4a|mp4|mov|webm|mkv)$")
    consent: bool = Field(default=False,strict=True)


class SpeechJob(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    path: str = Field(pattern=r"^[a-f0-9-]{36}/[a-f0-9-]{36}/[a-f0-9-]{36}\.(wav|aiff|mp3|flac|ogg|m4a|mp4|mov|webm|mkv)$")
    model: str = Field(pattern=r"^[a-f0-9]{64}$")
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    expires_at: datetime
    text: str | None = Field(max_length=4096,repr=False)


class WorkflowTemplate(WorkflowPlan):
    id: Literal["text-summary", "json-inventory"]
    title: str = Field(min_length=1, max_length=80)
    version: Literal[1] = 1


class CapabilityCatalog(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    tools: list[ToolCapability]
    templates: list[WorkflowTemplate]
    local_specialties: dict[str, str]


TEMPLATES = [
    WorkflowTemplate(id="text-summary", title="Fingerprint text statistics", plan=[
        {"id": "measure", "tool": "text_stats", "input": ""},
        {"id": "digest", "tool": "sha256", "from_node": "measure"},
    ]),
    WorkflowTemplate(id="json-inventory", title="Top-level JSON keys", plan=[
        {"id": "fields", "tool": "json_keys", "input": "{}"},
    ]),
]


class CancelStatus(BaseModel):
    status: Literal["CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"]


Command = Annotated[RootResourceCommand | ProgressRequest | CaptionCommand | CaptionRegenerationCommand | LongformCommand | StreamingCaptionCommand | VideoIntervalCommand | NeuralCommand | RenderCommand | SpeechCommand | Submit | ReadCancel | ListRuns | CatalogRequest | MediaList | MediaReserve, Field(discriminator="operation")]


async def read_workflow_command(request: Request):
    if (request.headers.get("content-type", "").split(";", 1)[0].strip().lower() != "application/json"
            or request.headers.get("content-encoding", "identity").lower() != "identity"):
        raise HTTPException(415, "Application JSON required")
    declared = request.headers.get("content-length")
    if len(request.headers.getlist("content-length")) > 1:
        raise HTTPException(400, "Ambiguous workflow content length")
    if declared is not None and (len(declared) > 10 or not declared.isdecimal() or int(declared) > 1048576):
        raise HTTPException(413, "Workflow request exceeds its byte ceiling")
    raw = bytearray()
    try:
        async with asyncio.timeout(10):
            async for chunk in request.stream():
                if len(raw) + len(chunk) > 1048576:
                    raise HTTPException(413, "Workflow request exceeds its byte ceiling")
                raw.extend(chunk)
    except TimeoutError:
        raise HTTPException(408, "Workflow request body timed out") from None
    if declared is not None and int(declared) != len(raw):
        raise HTTPException(400, "Workflow content length changed")
    def pairs(items):
        value = {}
        for key, item in items:
            if key in value:
                raise ValueError("Duplicate JSON member")
            value[key] = item
        return value
    def reject_constant(value):
        raise ValueError("Nonfinite JSON value")
    try:
        value = json.loads(raw, object_pairs_hook=pairs, parse_constant=reject_constant)
        if not isinstance(value, dict):
            raise ValueError("Workflow object required")
        json.dumps(value, ensure_ascii=False, allow_nan=False).encode("utf-8")
        expanded = value.get("operation") == "caption_revisions" and value.get("action") == "append"
        if len(raw) > 65536 and not expanded:
            raise HTTPException(413, "Workflow request exceeds its ordinary byte ceiling")
        # This exception only carries bounded text to the authoritative caption
        # revision contract. It does not select or widen the parent's profile.
        return TypeAdapter(Command).validate_python(value)
    except (ValueError, TypeError, UnicodeError, RecursionError, ValidationError):
        raise HTTPException(422, "Invalid workflow command") from None


def install_workflow_routes(app,credentials,authenticated_user,client):
    @app.post("/v1/workflows",response_model=RootResourceView | CaptionView | CaptionRegenerationCandidates | CaptionRegenerationReview | CaptionRegenerationAdoption | LongformView | StreamingCaptionView | VideoIntervalView | NeuralView | Progress | DurableJob | list[DurableJob] | CancelStatus | CapabilityCatalog | list[MediaItem] | list[SpeechJob] | list[RenderRow],
              response_model_exclude_none=False)
    async def workflow(request: Request,authorization: Bearer):
        body = await read_workflow_command(request)
        if not isinstance(body, (RootResourceCommand, CaptionCommand, CaptionRegenerationCommand, LongformCommand, StreamingCaptionCommand, VideoIntervalCommand, NeuralCommand, SpeechCommand, MediaList, MediaReserve)) and (not enabled() or not tools_enabled()):
            raise HTTPException(404,"NOT_FOUND")
        origin,headers=credentials(authorization)
        params={"p_workspace":str(body.workspace_id)}
        try:
            async with asyncio.timeout(10),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                if isinstance(body, RootResourceCommand):
                    if not local_database(origin):
                        raise HTTPException(404,"Local objective resources unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    return await read_root_resources(body,upstream,headers,actor)
                if isinstance(body, (CaptionCommand, CaptionRegenerationCommand)):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404,"Private caption storage unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    if isinstance(body, CaptionRegenerationCommand):
                        return await execute_caption_regeneration(body,upstream,headers,actor)
                    return await execute_caption(body,upstream,headers,actor)
                if isinstance(body, LongformCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404,"Private long-form storage unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    return await execute_longform(body,upstream,headers,actor)
                if isinstance(body, StreamingCaptionCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED") != "true":
                        raise HTTPException(404,"Local streaming captions unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    return await execute_streaming_captions(body,upstream,headers,actor)
                if isinstance(body, VideoIntervalCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404,"Private video interval storage unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    return await execute_video_intervals(body,upstream,headers,actor)
                if isinstance(body, ProgressRequest):
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    activity = await rpc(upstream,headers,"workflow_activity",
                                         {**params,"p_id":str(body.id)}, Progress)
                    if ((activity.workspace_id,activity.actor_id,activity.id)!=(body.workspace_id,actor,body.id)
                            or len(set(item.id for item in activity.nodes))!=len(activity.nodes)):
                        raise HTTPException(502,"Invalid workflow activity")
                    return activity
                if isinstance(body,NeuralCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404,"Local media storage unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    return await execute_neural(body,upstream,headers,actor)
                if isinstance(body,RenderCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404,"Local media rendering unavailable")
                    await authorize_workspace(upstream,headers,body.workspace_id,actor)
                    rows=await rpc(upstream,headers,"media_render_jobs",{
                        **params,"p_id":str(body.id) if body.id else None,"p_action":body.action,
                        "p_design":body.design.model_dump(mode="json") if body.design else None,
                        "p_consent":body.consent},list[RenderRow])
                    if (len(rows)>20 or len({row.id for row in rows})!=len(rows)
                            or any(row.workspace_id!=body.workspace_id or row.actor_id!=actor
                                   or (body.action!="read" and row.artifact is not None) for row in rows)
                            or body.action=="erase" and any(row.id==body.id for row in rows)
                            or body.action in ("submit","read") and (len(rows)!=1 or rows[0].id!=body.id)):
                        raise HTTPException(502,"Invalid media render scope")
                    if body.action=="submit":
                        if rows[0].mime!=("image/bmp" if body.design.kind=="graphic" else "audio/wav"):
                            raise HTTPException(502,"Invalid media render type")
                        await signal_job()
                    if body.action=="read" and rows[0].state=="succeeded" and rows[0].artifact is None:
                        raise HTTPException(502,"Missing retained artifact")
                    return rows
                if isinstance(body, SpeechCommand):
                    if not local_database(origin) or os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED")!="true":
                        raise HTTPException(404, "Speech storage unavailable")
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    digest = os.getenv("THINKFRAME_SPEECH_DIGEST","")
                    prefix = f"{body.workspace_id}/{actor}/"
                    if body.action=="submit":
                        if (os.getenv("THINKFRAME_LOCAL_SPEECH")!="true"
                                or os.getenv("THINKFRAME_SPEECH_WORKSPACE")!=str(body.workspace_id)
                                or not re.fullmatch("[0-9a-f]{64}",digest)):
                            raise HTTPException(404,"Speech unavailable")
                        if not body.path or not body.path.startswith(prefix) or not body.consent:
                            raise HTTPException(403,"Private audio and explicit consent required")
                    rows=await rpc(upstream,headers,"speech_jobs",{
                        **params,"p_id":str(body.id) if body.id else None, "p_action":body.action,
                        "p_path":body.path,"p_model":digest if body.action=="submit" else None,
                        "p_consent":body.consent},list[SpeechJob])
                    if (len(rows)>20 or len({row.id for row in rows})!=len(rows)
                            or any(row.actor_id!=actor or row.workspace_id!=body.workspace_id
                                   or not row.path.startswith(prefix) or row.text is not None and row.state!="succeeded"
                                   for row in rows)):
                        raise HTTPException(502,"Invalid speech history")
                    if body.action=="submit":
                        if not any((row.id,row.path,row.model)==(body.id,body.path,digest) for row in rows):
                            raise HTTPException(502,"Invalid speech submission")
                        await signal_job()
                    return rows
                if isinstance(body, (MediaList, MediaReserve)):
                    return await media_library(body, upstream, headers, actor)
                if isinstance(body, CatalogRequest):
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    return CapabilityCatalog(
                        workspace_id=body.workspace_id,
                        templates=TEMPLATES, tools=[v for v in CAPABILITIES.values() if v.name!="render_media"],
                        local_specialties=(SPECIALTIES if os.getenv("THINKFRAME_LOCAL_INFERENCE_ENABLED") == "true" else {}),
                    )
                if isinstance(body,ListRuns):
                    data=await rpc(upstream,headers,"list_tool_workflows",params,list[DurableJob])
                    if len(data)>10 or len({j.id for j in data})!=len(data) or any(
                        j.id!=j.resource_id or j.workspace_id!=body.workspace_id
                        or j.actor_id!=actor or j.kind!="workflow_run" for j in data):
                        raise HTTPException(502,"Invalid workflow history")
                    return data
                params["p_id"]=str(body.id)
                if isinstance(body,Submit):
                    if any(n.tool=="render_media" for n in body.plan):
                        raise HTTPException(400,"Use the private media render operation")
                    data=await rpc(upstream,headers,"submit_tool_workflow",
                        {**params,"p_plan":[n.model_dump(exclude_none=True) for n in body.plan]},DurableJob)
                else:
                    data=await rpc(upstream,headers,"read_tool_workflow",params,DurableJob)
                if (data.id,data.resource_id,data.workspace_id,data.actor_id,data.kind)!=(
                    body.id,body.id,body.workspace_id,actor,"workflow_run"):
                    raise HTTPException(502,"Invalid workflow scope")
                if body.operation=="cancel":
                    value=await rpc(upstream,headers,"cancel_durable_job",params,str)
                    if value not in {"CANCEL_REQUESTED","CANCELLED","SUCCEEDED","FAILED","RECONCILIATION_REQUIRED"}:
                        raise HTTPException(502,"Invalid cancellation result")
                    return CancelStatus(status=value)
                return data
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Workflow service unavailable") from None
