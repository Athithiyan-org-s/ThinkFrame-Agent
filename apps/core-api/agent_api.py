"""Caller-authorized synthetic Agent Studio commands."""
import asyncio
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import Field, StrictInt

from agent_runtime import AgentDefinition, AgentRun
from offline_api import Bearer, rpc
from offline_contracts import CancelResult, FixtureModel, StrictRecord, offline_enabled


class AgentCommand(StrictRecord):
    workspace_id: UUID


class AgentList(AgentCommand):
    operation: Literal["agents"]


class AgentSave(AgentCommand):
    operation: Literal["save"]
    id: UUID
    expected_version: Annotated[StrictInt,Field(ge=0,le=19)]
    title: str = Field(min_length=1,max_length=120)
    instructions: str = Field(min_length=1,max_length=2000,repr=False)
    model: FixtureModel
    step_limit: Annotated[StrictInt,Field(ge=1,le=25)]
    unit_limit: Annotated[StrictInt,Field(ge=1024,le=65536)]
    timeout_seconds: Annotated[StrictInt,Field(ge=10,le=120)]


class AgentSubmit(AgentCommand):
    operation: Literal["submit"]
    id: UUID
    agent_id: UUID
    agent_version: Annotated[StrictInt,Field(ge=1,le=20)]
    prompt: str = Field(min_length=1,max_length=4000,repr=False)


class AgentRuns(AgentCommand):
    operation: Literal["runs"]
    agent_id: UUID


class AgentRunCommand(AgentCommand):
    operation: Literal["read","cancel"]
    id: UUID


Command=Annotated[AgentList|AgentSave|AgentSubmit|AgentRuns|AgentRunCommand,Field(discriminator="operation")]


class AgentResponse(StrictRecord):
    operation: Literal["agents","save","submit","runs","read","cancel"]
    data: list[AgentDefinition]|AgentDefinition|list[AgentRun]|AgentRun|CancelResult


def install_agent_routes(app,credentials,authenticated_user,client):
    @app.post("/v1/agents",response_model=AgentResponse)
    async def agent_command(body: Command,authorization: Bearer):
        if not offline_enabled():
            raise HTTPException(404,"NOT_FOUND")
        origin,headers=credentials(authorization)
        params={"p_workspace":str(body.workspace_id)}
        try:
            async with asyncio.timeout(10),client(origin) as upstream:
                await authenticated_user(upstream,headers)
                if isinstance(body,AgentSave):
                    name,shape="save_offline_agent",AgentDefinition
                    params.update(p_id=str(body.id),p_expected_version=body.expected_version,p_title=body.title,
                        p_instructions=body.instructions,p_model=body.model,p_step_limit=body.step_limit,
                        p_unit_limit=body.unit_limit,p_timeout=body.timeout_seconds)
                elif isinstance(body,AgentSubmit):
                    name,shape="submit_offline_agent_run",AgentRun
                    params.update(p_id=str(body.id),p_agent=str(body.agent_id),p_version=body.agent_version,p_prompt=body.prompt)
                elif isinstance(body,AgentRuns):
                    name,shape="list_offline_agent_runs",list[AgentRun]
                    params["p_agent"]=str(body.agent_id)
                elif isinstance(body,AgentRunCommand):
                    name,shape="read_offline_agent_run",AgentRun
                    params["p_id"]=str(body.id)
                    if body.operation=="cancel":
                        current = await rpc(upstream,headers,name,params,shape)
                        if current.workspace_id != body.workspace_id or current.id != body.id:
                            raise HTTPException(502, "Invalid agent run scope")
                        return AgentResponse(operation="cancel",data=CancelResult(status=await rpc(upstream,headers,"cancel_durable_job",params,str)))
                else:
                    name,shape="list_offline_agents",list[AgentDefinition]
                data=await rpc(upstream,headers,name,params,shape)
                rows=data if isinstance(data,list) else [data]
                if len(rows)>(50 if body.operation=="agents" else 20) or any(x.workspace_id!=body.workspace_id for x in rows):
                    raise HTTPException(502,"Invalid agent scope")
                if isinstance(body,(AgentSave,AgentSubmit,AgentRunCommand)) and data.id!=body.id:
                    raise HTTPException(502,"Invalid agent identity")
                if len({(x.id, getattr(x, "version", None)) for x in rows}) != len(rows):
                    raise HTTPException(502, "Duplicate agent resource")
                if isinstance(body, AgentSubmit) and (data.agent_id != body.agent_id or data.agent_version != body.agent_version):
                    raise HTTPException(502, "Invalid agent version binding")
                if isinstance(body,AgentRuns) and any(x.agent_id!=body.agent_id for x in rows):
                    raise HTTPException(502,"Invalid run history")
                return AgentResponse(operation=body.operation,data=data)
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Agent service unavailable") from None
