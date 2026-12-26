"""Bounded synthetic agent execution, using the shared queue and gateway."""
import json
from datetime import datetime
from typing import Literal
from uuid import UUID, NAMESPACE_URL, uuid5

from pydantic import Field, model_validator

from agent_plan import Plan
from agent_engine import EngineBudget, run_plan
from agent_sdk import SDKGateway
from durable_worker import JobFailure, WorkerUnavailable
from offline_contracts import FixtureModel, RunState, StrictRecord, offline_enabled
from provider_contracts import ExecutionRequest, Message, ModelReference


class AgentDefinition(StrictRecord):
    id: UUID
    workspace_id: UUID
    version: int = Field(ge=1, le=20)
    title: str = Field(min_length=1, max_length=120)
    instructions: str = Field(min_length=1, max_length=2000, repr=False)
    model: FixtureModel
    step_limit: int = Field(ge=1, le=25)
    unit_limit: int = Field(ge=1024, le=65536)
    timeout_seconds: int = Field(ge=10, le=120)
    created_at: datetime


class AgentStep(StrictRecord):
    sequence: int = Field(ge=1, le=3)
    action: Literal["draft", "review", "finalize"]
    text: str = Field(min_length=1, max_length=1024, repr=False)
    input_units: int = Field(ge=1, le=65536)
    output_units: int = Field(ge=1, le=1024)

    @model_validator(mode="after")
    def check_units(self):
        if self.output_units != len(self.text.encode()) or self.action != ("draft","review","finalize")[self.sequence-1]:
            raise ValueError("Invalid step")
        return self


class AgentResult(StrictRecord):
    text: str = Field(min_length=1, max_length=1024, repr=False)
    completed_steps: int = Field(ge=1, le=3)
    total_units: int = Field(ge=1, le=65536)
    cost_status: Literal["not_applicable_synthetic"]


class AgentRun(StrictRecord):
    id: UUID
    workspace_id: UUID
    agent_id: UUID
    agent_version: int = Field(ge=1, le=20)
    prompt: str = Field(min_length=1, max_length=4000, repr=False)
    created_at: datetime
    state: RunState
    attempt: int = Field(ge=0, le=5)
    cancel_requested: bool
    steps: list[AgentStep] = Field(max_length=3)
    result: AgentResult | None
    error_code: str | None = Field(pattern=r"^[A-Z][A-Z0-9_]{0,63}$")

    @model_validator(mode="after")
    def validate_timeline(self):
        if ([s.sequence for s in self.steps] != list(range(1,len(self.steps)+1))
                or (self.state=="succeeded") != (self.result is not None)
                or (self.result and (not self.steps or self.result.text!=self.steps[-1].text
                    or self.result.completed_steps!=len(self.steps)
                    or self.result.total_units!=sum(s.input_units+s.output_units for s in self.steps)))):
            raise ValueError("Invalid agent timeline")
        return self


class AgentContext(StrictRecord):
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    prompt: str = Field(min_length=1, max_length=4000, repr=False)
    definition: AgentDefinition


def synthetic_plan(step_limit: int) -> Plan:
    actions=("draft","review","finalize")[:step_limit]
    return Plan.from_proposal({"version":1,"tasks":[{"id":a,"action":a,
        "after":[actions[i-1]] if i else []} for i,a in enumerate(actions)]},step_limit=step_limit)


def make_agent_handler(rpc, store, worker_id, gateway):
    async def handle(job):
        if not offline_enabled():
            raise JobFailure("LIVE_EXECUTION_DISABLED")
        binding=store.binding(job,worker_id)

        async def read():
            ctx=AgentContext.model_validate_json(await rpc("read_offline_agent_context",binding))
            if ((ctx.id,ctx.workspace_id,ctx.actor_id)!=(job.id,job.workspace_id,job.actor_id)
                    or ctx.definition.workspace_id!=job.workspace_id):
                raise WorkerUnavailable("Agent context mismatch")
            return ctx

        ctx=await read()
        definition=ctx.definition
        plan=synthetic_plan(definition.step_limit)
        async def authorize():
            if await read()!=ctx:
                raise WorkerUnavailable("Agent version changed")

        def request(task, previous):
            messages=(Message(role="system",content=definition.instructions),)
            if previous:
                messages+=(Message(role="assistant",content=next(iter(previous.values()))),)
            messages+=(Message(role="user",content=f"{task.action}: {ctx.prompt}"),)
            return ExecutionRequest(request_id=uuid5(NAMESPACE_URL,str(job.id)+":"+task.task_id),
                workspace_id=job.workspace_id,user_id=job.actor_id,
                model=ModelReference(provider_id="synthetic",model_id=definition.model),
                messages=messages,max_output_tokens=1024,timeout_seconds=min(20,definition.timeout_seconds))

        async def record(task, sequence, text, units, output):
            code=json.loads(await rpc("append_offline_agent_step",{**binding,"p_sequence":sequence,
                "p_action":task.action,"p_text":text,"p_input_units":units,"p_output_units":output}))
            if code!="RECORDED":
                raise WorkerUnavailable("Agent step fence lost")

        result=await run_plan(plan,EngineBudget(definition.step_limit,definition.unit_limit,definition.timeout_seconds),
            SDKGateway(gateway),allowed_actions=frozenset({"draft","review","finalize"}),
            build_request=request,reauthorize=authorize,record=record)
        return AgentResult(text=result.last_output,completed_steps=len(result.outputs),total_units=result.total_units,
            cost_status="not_applicable_synthetic").model_dump(mode="json")
    return handle
