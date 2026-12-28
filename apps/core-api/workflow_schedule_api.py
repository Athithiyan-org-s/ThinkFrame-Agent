"""Bounded persisted pure-tool schedule and authenticated webhook commands."""
import asyncio
import os
from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID
import httpx
from execution_json import checked_command
from fastapi import HTTPException, Request
from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, ValidationError, model_validator
from durable_worker import DurableJob
from offline_api import Bearer, rpc
from local_run_contracts import enabled as local_enabled, local_database
from workflow_runtime import WorkflowPlan, enabled
from tool_registry import enabled as tools_enabled

def schedules_enabled():
    return enabled() and tools_enabled() and os.getenv("THINKFRAME_WORKFLOW_SCHEDULES_ENABLED")=="true"

class Strict(BaseModel):
    model_config=ConfigDict(extra="forbid")

class ListSchedules(Strict):
    operation: Literal["list"]
    workspace_id: UUID

class Branch(Strict):
    also: list[Annotated[int, Field(strict=True,ge=0,le=5)]] | None = Field(default=None,min_length=1,max_length=5)
    parent: int = Field(strict=True,ge=0,le=5)
    when: Literal["complete","partial"] | None = None
    action: Literal["objective","text_stats","sha256"]
    goal: str | None = Field(default=None,max_length=400,repr=False)

    @model_validator(mode="after")
    def goal_bounds(self):
        if self.also and (self.action != "objective" or self.parent in self.also or len(set(self.also)) != len(self.also)):
            raise ValueError("Only objectives can join distinct inputs")
        if self.action == "objective":
            if not self.goal or not self.goal.strip() or len(self.goal.encode())>600:
                raise ValueError("Invalid branch objective")
        elif self.goal is not None:
            raise ValueError("Only objectives accept instructions")
        return self


class BranchRun(Strict):
    ordinal: int = Field(ge=1,le=6)
    outcome: Literal["queued","capacity_skipped","authorization_expired","source_unavailable","context_too_large","condition_skipped"]
    job: UUID | None
    state: Literal["queued","running","failed","succeeded","cancelled","reconciliation_required","removed"] | None


class Create(WorkflowPlan):
    branches: list[Branch] | None = Field(default=None,min_length=1,max_length=6)
    operation: Literal["create"]
    workspace_id: UUID
    id: UUID
    title: str=Field(min_length=1,max_length=120)
    trigger_kind: Literal["interval","webhook"]
    interval_minutes: int|None=Field(default=None,strict=True,ge=15,le=1440)
    max_runs: int=Field(strict=True,ge=1,le=100)
    consent: ExplicitConsent
    answer_tool: Literal["text_stats", "sha256"] | None = None
    objective_node: str | None = None
    objective: str | None = Field(default=None, max_length=600, repr=False)
    objective_consent: bool = Field(default=False, strict=True)

    @model_validator(mode="after")
    def schedule(self):
        if self.branches:
            if self.answer_tool or not self.objective_consent or len(self.branches)+len(self.plan)+1>8:
                raise ValueError("Invalid branch budget")
            actions = ["objective"]
            for branch in self.branches:
                if max([branch.parent, *(branch.also or [])]) >= len(actions) or ((branch.action != "objective" or branch.when is not None) and actions[branch.parent] != "objective"):
                    raise ValueError("Invalid branch dependency")
                actions.append(branch.action)
        if self.answer_tool and (not self.objective_consent or len(self.plan)>7):
            raise ValueError("A result tool needs consent and one available node")
        if self.objective_consent:
            if (not self.objective or not self.objective.strip() or len(self.objective.encode()) > 1000
                    or self.objective_node not in {node.id for node in self.plan}):
                raise ValueError("Invalid objective")
        elif self.objective_node is not None or self.objective is not None:
            raise ValueError("Missing objective consent")
        if not self.title.strip() or (self.trigger_kind=="interval")!=(self.interval_minutes is not None) or self.consent is not True:
            raise ValueError("Invalid schedule")
        return self

class History(Strict):
    operation: Literal["history"]
    workspace_id: UUID
    id: UUID
    before: UUID | None = None


class RunStep(Strict):
    kind: Literal["workflow","objective","answer_tool","branch"]
    ordinal: int = Field(ge=0, le=7)
    job_id: UUID | None
    outcome: Literal["queued","capacity_skipped","authorization_expired","source_unavailable",
                     "context_too_large","node_unavailable","answer_unavailable","condition_skipped"]
    state: Literal["queued","running","failed","succeeded","cancelled","reconciliation_required","removed"] | None
    cancel_requested: bool

    @model_validator(mode="after")
    def valid_release(self):
        if ((self.outcome=="queued") != (self.state is not None)
                or (self.job_id is None) != (self.state in (None,"removed"))):
            raise ValueError("Invalid scheduled job")
        return self


class Occurrence(Strict):
    job_id: UUID
    created_at: datetime
    steps: list[RunStep] = Field(min_length=1,max_length=8)

    @model_validator(mode="after")
    def valid_root(self):
        order = [s.ordinal for s in self.steps]
        if (order != sorted(set(order)) or order[0]!=0 or self.steps[0].kind!="workflow"
                or self.steps[0].job_id!=self.job_id):
            raise ValueError("Invalid schedule occurrence")
        return self


class ScheduleHistory(Strict):
    workspace_id: UUID
    actor_id: UUID
    id: UUID
    before: UUID | None
    more: bool
    events: list[Occurrence] = Field(max_length=10)


class Change(Strict):
    operation: Literal["pause","resume","revoke"]
    workspace_id: UUID
    id: UUID
    revision: int=Field(strict=True,ge=1,le=2147483647)

class Halt(Strict):
    operation: Literal["halt"]
    workspace_id: UUID
    id: UUID
    revision: int=Field(strict=True,ge=1,le=2147483647)
    consent: bool=Field(strict=True)


class Trigger(Strict):
    operation: Literal["trigger"]
    workspace_id: UUID
    id: UUID
    event_id: UUID

class Schedule(WorkflowPlan):
    branches: list[Branch] | None = Field(default=None,min_length=1,max_length=6)
    branch_runs: list[BranchRun] | None = Field(default=None,max_length=6)
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    title: str=Field(max_length=120)
    trigger_kind: Literal["interval","webhook"]
    interval_minutes: int|None=Field(ge=15,le=1440)
    max_runs: int=Field(ge=1,le=100)
    runs_created: int=Field(ge=0,le=100)
    state: Literal["active","paused","finished","revoked","expired"]
    revision: int=Field(ge=1,le=2147483647)
    next_at: datetime|None
    answer_tool: Literal["text_stats", "sha256"] | None = None
    objective_node: str | None = None
    objective: str | None = Field(default=None, max_length=600, repr=False)
    answer_job: UUID | None = None
    answer_outcome: Literal["queued","capacity_skipped","answer_unavailable","authorization_expired"] | None = None
    objective_job: UUID | None = None
    objective_outcome: Literal["queued","capacity_skipped","node_unavailable","context_too_large","authorization_expired"] | None = None
    last_job_id: UUID|None
    last_outcome: Literal["queued","capacity_skipped","revoked","expired"]|None
    created_at: datetime
    expires_at: datetime

    @model_validator(mode="after")
    def bounds(self):
        if (self.runs_created>self.max_runs or (self.trigger_kind=="interval")!=(self.interval_minutes is not None)
                or self.trigger_kind=="webhook" and self.next_at is not None):
            raise ValueError("Invalid schedule state")
        return self

COMMAND=TypeAdapter(Annotated[ListSchedules|History|Create|Change|Halt|Trigger,Field(discriminator="operation")])

def install_workflow_schedule_routes(app,credentials,authenticated_user,client):
    @app.post("/v1/workflow-schedules",response_model=Schedule|list[Schedule]|DurableJob|ScheduleHistory)
    async def workflow_schedules(request: Request,authorization: Bearer):
        if not schedules_enabled():
            raise HTTPException(404,"NOT_FOUND")
        if request.headers.get("content-type","").split(";",1)[0].strip().lower()!="application/json":
            raise HTTPException(400,"JSON required")
        data=bytearray()
        try:
            async with asyncio.timeout(5):
                async for chunk in request.stream():
                    if len(data)+len(chunk)>65536:
                        raise HTTPException(413,"Request too large")
                    data.extend(chunk)
            body=COMMAND.validate_json(checked_command(data))
        except (TimeoutError,ValueError,ValidationError):
            raise HTTPException(400,"Invalid schedule command") from None
        origin,headers=credentials(authorization)
        params={"p_workspace":str(body.workspace_id)}
        try:
            async with asyncio.timeout(10),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                def bind(row):
                    if (row.workspace_id,row.actor_id)!=(body.workspace_id,actor):
                        raise HTTPException(502,"Invalid schedule scope")
                    if not isinstance(body,ListSchedules) and row.id!=body.id:
                        raise HTTPException(502,"Invalid schedule identity")
                    return row
                if isinstance(body,ListSchedules):
                    values=await rpc(upstream,headers,"list_workflow_schedules",params,list[Schedule])
                    if len(values)>20 or len({row.id for row in values})!=len(values):
                        raise HTTPException(502,"Invalid schedule history")
                    return [bind(row) for row in values]
                params["p_id"]=str(body.id)
                if isinstance(body,History):
                    page=bind(await rpc(upstream,headers,"schedule_history",
                        {**params,"p_before":str(body.before) if body.before else None},ScheduleHistory))
                    ids={row.job_id for row in page.events}
                    if (page.before!=body.before or page.before in ids or len(ids)!=len(page.events)
                            or page.more and len(page.events)!=10):
                        raise HTTPException(502,"Invalid schedule page")
                    return page
                if isinstance(body,Create):
                    command = "create_workflow_schedule"
                    if body.objective_consent:
                        if (not local_enabled() or not local_database(origin)
                                or os.getenv("THINKFRAME_SCHEDULED_OBJECTIVES") != "true"):
                            raise HTTPException(404, "Local objective scheduling disabled")
                        command = "schedule_objective"
                        if body.branches:
                            command = "schedule_branches"
                            params["p_branches"] = [n.model_dump(exclude_none=True) for n in body.branches]
                        elif body.answer_tool:
                            command = "schedule_answer_tool"
                            params["p_tool"] = body.answer_tool
                        params.update(p_node=body.objective_node, p_objective=body.objective)
                    result=bind(await rpc(upstream,headers,command,{
                        **params,"p_title":body.title,"p_plan":[node.model_dump(exclude_none=True) for node in body.plan],
                        "p_trigger":body.trigger_kind,"p_interval":body.interval_minutes,"p_max_runs":body.max_runs,
                        "p_consent":True},Schedule))
                    if result.branches != body.branches:
                        raise HTTPException(409, "Schedule graph conflict")
                    if (result.objective_node, result.objective, result.answer_tool) != (body.objective_node, body.objective, body.answer_tool):
                        raise HTTPException(409, "Schedule objective conflict")
                    if (result.title,result.plan,result.trigger_kind,result.interval_minutes,result.max_runs)!=(
                        body.title,body.plan,body.trigger_kind,body.interval_minutes,body.max_runs):
                        raise HTTPException(502,"Invalid schedule binding")
                    return result
                if isinstance(body,Halt):
                    if not body.consent:
                        raise HTTPException(403,"Confirm cancellation of admitted jobs")
                    result=bind(await rpc(upstream,headers,"halt_workflow_schedule",{
                        **params,"p_revision":body.revision,"p_consent":True,
                    },Schedule))
                    if result.state!="revoked" or result.revision not in (body.revision,body.revision+1):
                        raise HTTPException(502,"Schedule halt not confirmed")
                    return result
                if isinstance(body,Trigger):
                    result=await rpc(upstream,headers,"trigger_workflow_schedule",{**params,"p_event":str(body.event_id)},DurableJob)
                    if (result.workspace_id,result.actor_id,result.kind,result.id)!=(body.workspace_id,actor,"workflow_run",result.resource_id):
                        raise HTTPException(502,"Invalid triggered job")
                    return result
                result=bind(await rpc(upstream,headers,"change_workflow_schedule",{**params,"p_revision":body.revision,"p_action":body.operation},Schedule))
                if result.revision!=body.revision+1:
                    raise HTTPException(502,"Invalid schedule revision")
                return result
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Workflow schedules unavailable") from None
