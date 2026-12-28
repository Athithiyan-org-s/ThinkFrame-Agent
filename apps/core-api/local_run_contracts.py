"""Caller and worker contracts for explicitly local, durable inference."""
import os
from datetime import datetime
from typing import Annotated, Literal
from urllib.parse import urlsplit
from uuid import UUID
from pydantic import BaseModel, ConfigDict, Field, field_serializer, model_validator
from durable_worker import DurableJob
from local_agent import AgentPolicy, ExplicitGraph, LocalGraph, LocalPlanResult, Role, TaskId, ToolAssignment, ToolAgent, PureTool
from provider_contracts import Message
from local_registry import ModelRoute, RegisteredRoute

Mode = Literal["chat", "team"]
TERMINAL = {"succeeded","failed","cancelled","reconciliation_required"}


def enabled():
    return (os.getenv("THINKFRAME_LOCAL_DURABLE_ENABLED") == "true"
            and os.getenv("THINKFRAME_LOCAL_INFERENCE_ENABLED") == "true")


def local_database(origin: str) -> bool:
    # Durable local prompts must not be persisted on hosted Supabase.
    try:
        u = urlsplit(origin)
        return (u.scheme == "http" and u.hostname in {"localhost","127.0.0.1","::1"}
                and u.port is not None and not u.username and not u.password
                and u.path in ("","/") and not u.query and not u.fragment)
    except ValueError:
        return False


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class AnswerToolGrant(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    agent: Literal["answer","analyze","compose","outline","critique"]
    tool: Literal["text_stats", "sha256", "line_diff"]


def durable_grants_enabled():
    return os.getenv("THINKFRAME_DURABLE_TOOL_GRANTS") == "true"


class Submit(Strict):
    grant: AnswerToolGrant | None = None
    explicit_plan: ExplicitGraph | None = None
    policy: AgentPolicy | None = None
    operation: Literal["submit"]
    id: UUID
    workspace_id: UUID
    mode: Mode = "chat"
    prompt: str = Field(min_length=1,max_length=4000,repr=False)
    max_output: int = Field(default=256,strict=True,ge=1,le=512)
    parent_id: UUID | None = None
    collection: str | None = Field(default=None, min_length=1, max_length=80)
    use_documents: bool = Field(strict=True, default=False)
    use_memories: bool = Field(strict=True, default=False)

    @model_validator(mode="after")
    def bounds(self):
        if not self.prompt.strip() or len(self.prompt.encode()) > (2000 if self.mode == "team" else 4000):
            raise ValueError("Invalid prompt")
        if self.grant and (not self.policy or self.grant.agent != "answer" and self.grant.agent not in self.policy.roles):
            raise ValueError("Tool requires an authorized team role")
        if self.explicit_plan and (self.grant or self.mode != "team" or not self.policy
                                   or not self.explicit_plan.permits(self.policy)):
            raise ValueError("Explicit tool graph requires caller-authorized team policy")
        if self.policy and self.mode != "team":
            raise ValueError("Agent settings require a team objective")
        if self.parent_id and (self.use_documents or self.use_memories):
            raise ValueError("Select either conversation history or new references")
        if self.parent_id == self.id or (self.mode == "team" and self.parent_id is not None):
            raise ValueError("Invalid conversation reference")
        return self


class ReleasedEvidence(Strict):
    operation: Literal["released_evidence","evidence_preview"]
    digest: str | None = Field(default=None,pattern=r"^[a-f0-9]{64}$")
    workspace_id: UUID
    id: UUID
    sources: list[UUID] = Field(min_length=1, max_length=3)
    recovery_root: UUID | None = None
    objective: str = Field(min_length=1, max_length=400, repr=False)
    consent: bool = Field(strict=True)

    @model_validator(mode="after")
    def confirmed(self):
        if self.operation == "evidence_preview" and (self.consent or self.digest):
            raise ValueError("Preview cannot submit evidence")
        if ((self.operation == "released_evidence" and not self.consent) or not self.objective.strip() or len(self.objective.encode()) > 400
                or len(set(self.sources)) != len(self.sources) or self.id in self.sources
                or self.recovery_root is not None and (self.id == self.recovery_root
                    or self.operation == "released_evidence" and not self.digest)):
            raise ValueError("Invalid transfer")
        return self


class WorkflowObjective(Strict):
    operation: Literal["workflow_objective"]
    workspace_id: UUID
    id: UUID
    workflow_id: UUID
    citation_ranks: list[Annotated[int, Field(strict=True, ge=1, le=3)]] | None = Field(default=None, min_length=1, max_length=2)
    node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    objective: str = Field(min_length=1, max_length=600, repr=False)
    consent: bool = Field(strict=True)

    @model_validator(mode="after")
    def authorized(self):
        if not self.consent or not self.objective.strip() or self.id == self.workflow_id:
            raise ValueError("Explicit workflow consent required")
        if "citation_ranks" in self.model_fields_set and (
                not self.citation_ranks or self.citation_ranks != sorted(set(self.citation_ranks))):
            raise ValueError("Select distinct citations in search order")
        return self


class ReadCancel(Strict):
    operation: Literal["read","cancel","forget"]
    workspace_id: UUID
    id: UUID


class RevokeTool(Strict):
    operation: Literal["revoke_tool"]
    workspace_id: UUID
    id: UUID
    consent: Literal[True]


class RevokeNodeTool(Strict):
    operation: Literal["revoke_node_tool"]
    workspace_id: UUID
    id: UUID
    task_id: TaskId
    consent: Literal[True]


class ListRuns(Strict):
    operation: Literal["list"]
    workspace_id: UUID


Command = Annotated[Submit | ReleasedEvidence | WorkflowObjective | ReadCancel | RevokeTool | RevokeNodeTool | ListRuns,Field(discriminator="operation")]


class LocalActivity(Strict):
    id: TaskId
    role: Role
    state: Literal["pending", "running", "completed", "incomplete", "skipped"]


class KnowledgeRef(Strict):
    id: UUID
    kind: Literal["document", "memory"]
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    revision: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    ordinal: int | None = Field(default=None, ge=0, le=511)


class NodeToolActivity(Strict):
    task_id: TaskId
    agent: ToolAgent
    tool: PureTool
    payload_digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    expires_at: datetime
    state: Literal["available", "requested", "returned", "rejected", "revoked", "expired"]
    invocation_id: UUID | None = None
    dispatched_at: datetime | None = None
    revoked_at: datetime | None = None

    @model_validator(mode="after")
    def binding(self):
        if ((self.state in {"requested", "returned", "rejected"}) and self.invocation_id is None
                or self.dispatched_at is not None and self.invocation_id is None
                or (self.state == "revoked") != (self.revoked_at is not None)
                or self.revoked_at is not None and self.dispatched_at is not None
                or self.state == "returned" and self.dispatched_at is None):
            raise ValueError("Invalid node tool activity")
        return self


class PromptReservation(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    run_id: UUID
    node: TaskId
    state: Literal["reserved", "published", "preflight", "dispatched", "settled", "uncertain"]
    input_tokens: int = Field(ge=1, le=4096)
    output_tokens: int = Field(ge=1, le=512)
    actual_output_tokens: int | None = Field(ge=1, le=512)
    attempts: int = Field(ge=0, le=8192)
    blocked_reason: str | None = Field(max_length=256)

    @model_validator(mode="after")
    def settlement(self):
        if ((self.state == "settled") != (self.actual_output_tokens is not None)
                or (self.actual_output_tokens or 0) > self.output_tokens):
            raise ValueError("Invalid local token settlement")
        return self


class PromptAccounting(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    root_id: UUID
    input_limit: int = Field(ge=1, le=65536)
    input_reserved: int = Field(ge=0, le=65536)
    input_remaining: int = Field(ge=0, le=65536)
    output_limit: int = Field(ge=1, le=5120)
    output_reserved: int = Field(ge=0, le=5120)
    output_remaining: int = Field(ge=0, le=5120)
    nodes: list[PromptReservation] = Field(max_length=5120)

    @model_validator(mode="after")
    def balances(self):
        # Retention may remove individual receipts without refunding the root.
        if (self.input_reserved + self.input_remaining != self.input_limit
                or self.output_reserved + self.output_remaining != self.output_limit
                or len({(row.run_id, row.node) for row in self.nodes}) != len(self.nodes)
                or sum(row.input_tokens for row in self.nodes) > self.input_reserved
                or sum(row.output_tokens for row in self.nodes) > self.output_reserved):
            raise ValueError("Invalid local token balance")
        return self


class LocalRun(DurableJob):
    prompt_accounting: PromptAccounting | None = None
    model_route: ModelRoute | None = None
    explicit_plan: ExplicitGraph | None = None
    node_tool_activity: list[NodeToolActivity] | None = Field(default=None, min_length=1, max_length=3)
    grant: AnswerToolGrant | None = None
    tool_invocation: UUID | None = None
    tool_state: Literal["requested","returned","rejected"] | None = None
    tool_task_id: TaskId | None = None
    tool_payload_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    tool_dispatched_at: datetime | None = None
    tool_revoked_at: datetime | None = None
    policy: AgentPolicy | None = None
    knowledge_refs: list[KnowledgeRef] | None = Field(default=None, min_length=1, max_length=6)
    mode: Mode
    prompt: str = Field(min_length=1,max_length=4000,repr=False)
    max_output: int = Field(ge=1,le=512)
    parent_id: UUID | None
    expires_at: datetime
    created_at: datetime
    activity: list[LocalActivity] | None = Field(default=None, min_length=1, max_length=4)

    @field_serializer("prompt_accounting")
    def run_accounting(self, value: PromptAccounting | None) -> PromptAccounting | None:
        if value is None:
            return None
        # Shared limits apply to the whole objective. Only expose the
        # requested run's node identities and settlements in this response.
        return value.model_copy(update={"nodes": [r for r in value.nodes if r.run_id == self.id]})

    @model_validator(mode="after")
    def result_scope(self):
        if isinstance(self.model_route,RegisteredRoute) and self.model_route.max_output<self.max_output:
            raise ValueError("Invalid bound route budget")
        if self.explicit_plan:
            from hashlib import sha256
            nodes = [task for task in self.explicit_plan.tasks if isinstance(task, ToolAssignment)]
            history = self.node_tool_activity or []
            if (self.grant or self.mode != "team" or self.parent_id or not self.policy
                    or not self.explicit_plan.permits(self.policy)
                    or [(task.id, task.agent, task.tool) for task in nodes]
                        != [(row.task_id, row.agent, row.tool) for row in history]
                    or any(row.payload_digest != sha256(self.prompt.encode()).hexdigest() for row in history)):
                raise ValueError("Invalid explicit tool grant binding")
        elif self.node_tool_activity:
            raise ValueError("Tool history requires explicit graph")
        if ((self.tool_state is None) != (self.tool_invocation is None)
                or self.tool_state and self.grant is None
                or (self.tool_task_id is None) != (self.tool_payload_digest is None)
                or self.tool_task_id and (self.grant is None or self.tool_invocation is None)
                or self.tool_dispatched_at and (self.tool_task_id is None or self.tool_revoked_at is not None)
                or self.tool_revoked_at and self.grant is None
                or self.grant and (not self.policy or self.mode!="team" or self.parent_id)):
            raise ValueError("Invalid durable grant binding")
        if (self.state == "succeeded") != (self.result is not None):
            raise ValueError("Invalid terminal local result")
        if self.activity is not None and (
            len({task.id for task in self.activity}) != len(self.activity)
            or self.activity[-1].id != "answer"
            or (self.state in TERMINAL and any(task.state in {"pending", "running"} for task in self.activity))
        ):
            raise ValueError("Invalid local activity")
        if self.result is not None:
            result = LocalPlanResult.model_validate(self.result)
            if bool(result.explicit) != bool(self.explicit_plan):
                raise ValueError("Invalid explicit result")
            if self.explicit_plan:
                activity = {row.task_id: row for row in self.node_tool_activity or []}
                graph = {task.task_id: task for task in self.explicit_plan.graph().tasks}
                if set(graph) != {step.task_id for step in result.steps} | set(result.incomplete_tasks or []):
                    raise ValueError("Invalid explicit task coverage")
                for step in result.steps:
                    task = graph[step.task_id]
                    if step.role != task.action or set(step.after or []) != task.dependencies:
                        raise ValueError("Invalid explicit task evidence")
                    if step.role == "tool":
                        row = activity.get(step.task_id)
                        if not row or row.tool != step.tool or str(row.invocation_id) != step.invocation_id or row.state != "returned":
                            raise ValueError("Unbound tool step")
            if (len(result.text.encode()) > 12000
                    or result.completion_tokens > self.max_output
                    or (self.mode == "chat" and result.steps[-1].task_id is None
                        and result.steps[-1].role != "chat")):
                raise ValueError("Invalid local result binding")
        return self


class Context(Strict):
    reviewed_plan: LocalGraph | None = None
    explicit_plan: ExplicitGraph | None = None
    grant: AnswerToolGrant | None = None
    policy: AgentPolicy | None = None
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    mode: Mode
    messages: list[Message] = Field(min_length=1,max_length=3,repr=False)
    max_output: int = Field(strict=True,ge=1,le=512)

    @model_validator(mode="after")
    def valid_context(self):
        if self.reviewed_plan and (
            self.explicit_plan or self.grant or self.mode != "team" or not self.policy
            or not 2 <= len(self.reviewed_plan.tasks) <= 3 or not self.policy.permits(self.reviewed_plan)
        ):
            raise ValueError("Invalid reviewed local context")
        if self.explicit_plan and (self.grant or self.mode != "team" or not self.policy
                                   or not self.explicit_plan.permits(self.policy)):
            raise ValueError("Invalid explicit graph context")
        if self.grant and (self.mode!="team" or not self.policy or
                self.grant.agent!="answer" and self.grant.agent not in self.policy.roles):
            raise ValueError("Invalid tool context")
        roles = [m.role for m in self.messages]
        if roles not in (["user"],["user","assistant","user"]) or (self.mode == "team" and len(roles)!=1):
            raise ValueError("Invalid local context")
        if sum(len(m.content.encode()) for m in self.messages)>8192:
            raise ValueError("Context exceeds bound")
        return self
