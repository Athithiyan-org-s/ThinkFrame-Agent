"""Strict caller-visible Gemini jobs and private worker context."""
import os
from datetime import datetime, UTC, timedelta
from typing import Annotated, Literal, Union
from uuid import UUID
from pathlib import Path

from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field, model_validator
from execution_policy import AccountEvidence, ModelEvidence
from provider_health import AccountHealth

class Strict(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")

class Routes(Strict):
    operation: Literal["routes"]
    priority: Literal["bound","first","elapsed","tokens","completion"] | None = None
    workspace_id: UUID
    source_id: UUID


class Reroute(Strict):
    operation: Literal["reroute"]
    workspace_id: UUID
    source_id: UUID
    id: UUID
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$",max_length=200)
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    consent: ExplicitConsent


class RouteOption(Strict):
    binding: str = Field(pattern=r"^[0-9a-f]{64}$")
    remaining_requests: int = Field(ge=1, le=2**53-1)
    samples: int = Field(ge=0, le=24)
    median_ms: int | None = Field(ge=0,le=120000)
    median_first_ms: int | None = Field(ge=0,le=120000)
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$",max_length=200)
    input_limit: int = Field(ge=1, le=2**53-1)
    output_limit: int = Field(ge=1, le=2**53-1)


class ComparableRoute(RouteOption):
    median_tokens: int | None = Field(ge=1,le=2**53-1)
    length_stops: int = Field(ge=0,le=24)

    @model_validator(mode="after")
    def evidence(self):
        if (self.length_stops>self.samples or (self.samples==0)!=(self.median_tokens is None)
                or (self.samples==0)!=(self.median_first_ms is None)
                or (self.samples==0)!=(self.median_ms is None)
                or self.samples and self.median_first_ms>self.median_ms):
            raise ValueError("Invalid route samples")
        return self


class Browse(Strict):
    operation: Literal["browse"]
    workspace_id: UUID
    archived: bool
    query: str = Field(max_length=100, repr=False)


class Organize(Strict):
    conversation_stamp: str | None = Field(default=None, pattern=r"^[a-f0-9]{32}$")
    operation: Literal["organize"]
    workspace_id: UUID
    id: UUID
    revision: int = Field(ge=0, le=2147483646)
    title: str = Field(max_length=100, repr=False)
    archived: bool
    pinned: bool


class HistoryEntry(Strict):
    conversation_stamp: str = Field(pattern=r"^[a-f0-9]{32}$")
    turn_count: int = Field(ge=1)
    workspace_id: UUID
    actor_id: UUID
    id: UUID
    created_at: datetime
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    title: str | None = Field(max_length=100, repr=False)
    preview: str = Field(max_length=100, repr=False)
    objective: bool
    revision: int = Field(ge=0)
    archived: bool
    pinned: bool


class HostedEffectCapacity(Strict):
    operation: Literal["hosted_capacity"]
    workspace_id: UUID


class HostedEffectCapacityView(Strict):
    workspace_id: UUID
    actor_id: UUID
    revision: int = Field(ge=0, le=2147483646)
    enforced: bool
    policy_valid_until: datetime | None
    one_in_flight: Literal[True]
    scope_status: Literal["inactive", "expired", "missing", "blocked", "configured"]
    own_claimed: int = Field(ge=0)
    own_uncertain: int = Field(ge=0)

    @model_validator(mode="after")
    def policy_shape(self):
        if self.enforced != (self.policy_valid_until is not None) or (
            self.enforced == (self.scope_status == "inactive")
        ):
            raise ValueError("Invalid hosted policy status")
        return self


class ListRuns(Strict):
    operation: Literal["list"]
    workspace_id: UUID

class Submit(Strict):
    operation: Literal["submit"]
    workspace_id: UUID
    id: UUID
    prompt: str = Field(min_length=1,max_length=4000,repr=False)
    max_output: int = Field(ge=1,le=512)
    consent: ExplicitConsent

    @model_validator(mode="after")
    def bounded(self):
        if not self.prompt.strip() or len(self.prompt.encode("utf-8"))>4000 or self.consent is not True:
            raise ValueError("Invalid Gemini submission")
        return self

class ReviewedTurn(Strict):
    operation: Literal["turn_preview","turn_submit"]
    workspace_id: UUID
    source_id: UUID
    id: UUID
    action: Literal["continue","edit","regenerate"]
    prompt: str | None = Field(default=None,min_length=1,max_length=4000,repr=False)
    max_output: int | None = Field(default=None,ge=1,le=512)
    decision: str | None = Field(default=None,pattern="^[a-f0-9]{64}$")
    consent: bool = False

    @model_validator(mode="after")
    def exact(self):
        submit=self.operation=="turn_submit"
        if self.id==self.source_id or self.consent!=submit or submit!=(self.decision is not None):
            raise ValueError("Separate decision required")
        if self.action=="regenerate":
            if self.prompt is not None or self.max_output is not None:
                raise ValueError("Original prompt required")
        elif (not self.prompt or not self.prompt.strip() or self.max_output is None or
              len(self.prompt.encode())>(2000 if self.action=="continue" else 4000)):
            raise ValueError("Invalid message")
        return self


class Edit(Submit):
    operation: Literal["edit"]
    source_id: UUID

class ThreadPage(Strict):
    operation: Literal["thread"]
    workspace_id: UUID
    source_id: UUID
    offset: int = Field(default=0, strict=True, ge=0, le=90)

class ForgetThread(Strict):
    operation: Literal["forget_thread"]
    id: UUID
    workspace_id: UUID
    conversation_stamp: str = Field(pattern="^[a-f0-9]{32}$")
    turn_count: int = Field(ge=1, le=100)
    consent: ExplicitConsent


class RunAction(Strict):
    operation: Literal["read","cancel","forget"]
    workspace_id: UUID
    id: UUID

class Regenerate(Strict):
    operation: Literal["regenerate"]
    workspace_id: UUID
    id: UUID
    source_id: UUID
    consent: ExplicitConsent

    @model_validator(mode="after")
    def distinct(self):
        if self.source_id == self.id or self.consent is not True:
            raise ValueError("Invalid regeneration")
        return self


class Compare(Strict):
    operation: Literal["compare"]
    workspace_id: UUID
    ids: list[UUID] = Field(min_length=2, max_length=3)

    @model_validator(mode="after")
    def distinct(self):
        if len(set(self.ids)) != len(self.ids):
            raise ValueError("Duplicate comparison run")
        return self


class Continue(Strict):
    operation: Literal["continue"]
    workspace_id: UUID
    id: UUID
    source_id: UUID
    prompt: str = Field(min_length=1, max_length=2000, repr=False)
    max_output: int = Field(ge=1, le=512)
    consent: ExplicitConsent

    @model_validator(mode="after")
    def bounded(self):
        if (self.source_id == self.id or self.consent is not True
                or not self.prompt.strip() or len(self.prompt.encode("utf-8")) > 2000):
            raise ValueError("Invalid continuation")
        return self


StageName = Literal["draft", "review", "finalize"]


class ObjectiveInput(Strict):
    workspace_id: UUID
    id: UUID
    task: str = Field(min_length=1, max_length=1200, repr=False)
    max_output: int = Field(ge=1, le=512)
    consent: ExplicitConsent

    @model_validator(mode="after")
    def bounded(self):
        if not self.task.strip() or len(self.task.encode("utf-8")) > 1200 or self.consent is not True:
            raise ValueError("Invalid agent task")
        return self


class AgentStart(ObjectiveInput):
    operation: Literal["agent_start"]


class AgentList(Strict):
    operation: Literal["agent_list"]
    workspace_id: UUID


class AgentRead(Strict):
    operation: Literal["agent_read"]
    workspace_id: UUID
    root_id: UUID


class AgentAdvance(Strict):
    operation: Literal["agent_advance"]
    workspace_id: UUID
    root_id: UUID
    stage: Literal["review", "finalize"]
    consent: ExplicitConsent

    @model_validator(mode="after")
    def confirmed(self):
        if self.consent is not True:
            raise ValueError("Explicit consent required")
        return self


class ContextSelection(Strict):
    method: Literal["text","vector","hybrid"]="text"
    collection: str | None = Field(default=None,min_length=1,max_length=80)
    workspace_id: UUID
    id: UUID
    mode: Literal["chat", "agent", "objective"]
    prompt: str = Field(min_length=1, max_length=2000, repr=False)
    max_output: int = Field(ge=1, le=512)
    document_query: str | None = Field(default=None, min_length=1, max_length=256)
    use_memories: bool = False

    @model_validator(mode="after")
    def selection_bounds(self):
        if (not self.prompt.strip()
                or len(self.prompt.encode("utf-8")) > (400 if self.mode != "chat" else 2000)
                or not (self.document_query or self.use_memories)
                or (not self.document_query and (self.method!="text" or self.collection is not None))
                or (self.collection is not None and self.collection.strip()!=self.collection)
                or (self.document_query is not None and not self.document_query.strip())):
            raise ValueError("Invalid context selection")
        return self


class ContextPreview(ContextSelection):
    operation: Literal["context_preview"]


class ContextSubmit(ContextSelection):
    operation: Literal["context_submit"]
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    consent: ExplicitConsent

    @model_validator(mode="after")
    def confirmed(self):
        if self.consent is not True:
            raise ValueError("Explicit context consent required")
        return self


class ContextDocument(Strict):
    document_id: UUID
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    ordinal: int = Field(ge=0, le=511)


class GeminiContextPreview(Strict):
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    mode: Literal["chat", "agent", "objective"]
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$", max_length=200)
    max_output: int = Field(ge=1, le=512)
    prompt: str = Field(min_length=1, max_length=4000, repr=False)
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    documents: list[ContextDocument] = Field(max_length=4)
    memory_ids: list[UUID] = Field(max_length=2)


class ObjectiveStart(ObjectiveInput):
    aggregate_input_limit: int | None = Field(default=None,strict=True,ge=1,le=3999996)
    aggregate_total_limit: int | None = Field(default=None,strict=True,ge=2,le=4001280)
    allow_local_recovery: bool = False
    operation: Literal["objective_start"]
    task: str = Field(min_length=1, max_length=2400, repr=False)

    @model_validator(mode="after")
    def bounded(self):
        # Keep the separate local recovery consent envelope unchanged.
        limit = 1200 if self.allow_local_recovery else 2400
        if self.consent is not True or not self.task.strip() or len(self.task.encode()) > limit:
            raise ValueError("Invalid objective")
        return self


class ObjectiveRead(Strict):
    operation: Literal["objective_read"]
    workspace_id: UUID
    root_id: UUID


class ObjectiveStop(Strict):
    operation: Literal["objective_stop"]
    workspace_id: UUID
    root_id: UUID

class ObjectiveRecovery(Strict):
    operation: Literal["objective_recovery"]
    workspace_id: UUID
    root_id: UUID


class ObjectiveForget(Strict):
    operation: Literal["objective_forget"]
    workspace_id: UUID
    root_id: UUID
    ids: list[UUID] = Field(min_length=1, max_length=4)
    consent: ExplicitConsent

    @model_validator(mode="after")
    def unique_ids(self):
        if len(set(self.ids)) != len(self.ids) or self.consent is not True:
            raise ValueError("Exact group consent required")
        return self


class ObjectiveRecoveryEntry(Strict):
    id: UUID
    node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,23}$")
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    created_at: datetime
    expires_at: datetime
    answer_state: Literal["not_available","accounting_pending","available"]
    receipt_id: UUID | None
    released_output_tokens: int | None = Field(ge=1, le=512)

    @model_validator(mode="after")
    def released(self):
        if (self.created_at.utcoffset() is None or self.expires_at.utcoffset() is None
                or self.expires_at <= self.created_at
                or (self.answer_state == "available") != (self.released_output_tokens is not None)
                or self.answer_state != "available" and self.receipt_id is not None
                or self.answer_state == "available" and self.state != "succeeded"):
            raise ValueError("Invalid retained evidence")
        return self


class ObjectiveRecoveryView(Strict):
    root_id: UUID
    workspace_id: UUID
    actor_id: UUID
    root_status: Literal["retained","unavailable"]
    entries: list[ObjectiveRecoveryEntry] = Field(min_length=1, max_length=4)

    @model_validator(mode="after")
    def scope(self):
        ids = {entry.id for entry in self.entries}
        if (len(ids) != len(self.entries)
                or len({entry.node for entry in self.entries}) != len(self.entries)
                or (self.root_id in ids) != (self.root_status == "retained")):
            raise ValueError("Invalid objective lineage")
        return self


class HostedObjectiveTokenBudget(Strict):
    workspace_id: UUID
    actor_id: UUID
    root_id: UUID
    input_limit: int = Field(ge=1,le=3999996)
    total_limit: int = Field(ge=2,le=4001280)
    input_reserved: int = Field(ge=1,le=4000000)
    total_reserved: int = Field(ge=2,le=4000000)
    input_charged: int = Field(ge=0,le=4000000)
    total_charged: int = Field(ge=0,le=4000000)
    verified_input: int = Field(ge=0,le=4000000)
    verified_total: int = Field(ge=0,le=4000000)
    reservations: int = Field(ge=1,le=4)
    unsettled: int = Field(ge=0,le=4)
    within_limit: bool

    @model_validator(mode="after")
    def consistent(self):
        if (not 1 <= self.total_limit-self.input_limit <= 1280
                or not self.verified_input <= self.input_charged <= self.input_reserved <= self.total_reserved
                or not self.verified_total <= self.total_charged <= self.total_reserved
                or self.input_charged > self.total_charged or self.verified_input > self.verified_total
                or self.unsettled > self.reservations
                or self.within_limit != (self.input_charged <= self.input_limit and self.total_charged <= self.total_limit)):
            raise ValueError("Invalid objective token accounting")
        return self


class ObjectiveControl(Strict):
    local_job: UUID | None = None
    local_outcome: Literal["pending","queued","expired","unavailable"] | None = None
    stopped: bool
    missing: bool


class ObjectivePlanState(Strict):
    root_id: UUID
    workspace_id: UUID
    actor_id: UUID
    revision: int = Field(ge=1, le=2147483646)
    manifest_digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    manifest: dict[str, object]
    plan: dict[str, object]
    plan_digest: str = Field(pattern=r"^[a-f0-9]{64}$")


class SiblingConsent(Strict):
    id: UUID
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    consent: ExplicitConsent


class ObjectiveSiblings(Strict):
    operation: Literal["objective_siblings"]
    workspace_id: UUID
    root_id: UUID
    revision: int = Field(ge=1, le=2147483646)
    children: list[SiblingConsent] = Field(min_length=2, max_length=2)

    @model_validator(mode="after")
    def distinct(self):
        if len({child.id for child in self.children}) != 2 or len({child.digest for child in self.children}) != 2:
            raise ValueError("Two distinct consents required")
        return self


class GeminiSiblingPolicy(Strict):
    workspace_id: UUID
    actor_id: UUID
    root_id: UUID
    revision: int | None = Field(ge=1, le=2147483646)


class ObjectiveAdvance(Strict):
    operation: Literal["objective_advance"]
    workspace_id: UUID
    root_id: UUID
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    consent: bool

    @model_validator(mode="after")
    def confirmed(self):
        if not self.consent:
            raise ValueError("Explicit consent required")
        return self


Command = Annotated[Union[ReviewedTurn, ForgetThread, Routes, Reroute, ObjectiveStop, ThreadPage, Edit, Browse, Organize, ObjectiveStart, ObjectiveRead, ObjectiveAdvance, ObjectiveSiblings, ObjectiveRecovery, ObjectiveForget, HostedEffectCapacity, ListRuns, Submit, RunAction, Regenerate, Compare, Continue,
                          AgentStart, AgentList, AgentRead, AgentAdvance, ContextPreview, ContextSubmit],
                    Field(discriminator="operation")]

class VerifiedUsage(Strict):
    input_tokens: int = Field(ge=0,le=1000000)
    output_tokens: int = Field(ge=1,le=512)
    total_tokens: int = Field(ge=1,le=1000000)
    cost_status: Literal["zero_verified"]

    @model_validator(mode="after")
    def sums(self):
        if self.total_tokens < self.input_tokens+self.output_tokens:
            raise ValueError("Invalid usage")
        return self

class ReleasedTiming(Strict):
    first_delta_ms: int = Field(ge=0, le=120000)
    stream_ms: int = Field(ge=0, le=120000)
    finish_reason: Literal["stop", "length"]


class ReleasedReceipt(Strict):
    id: UUID
    request_id: UUID
    verified_at: datetime
    recorded_at: datetime
    release_delay_ms: int = Field(ge=0, le=9007199254740991)


class GeminiRun(Strict):
    receipt: ReleasedReceipt | None = None
    timing: ReleasedTiming | None = None
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    kind: Literal["gemini_chat"]
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    prompt: str = Field(min_length=1,max_length=4000,repr=False)
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$",max_length=200)
    max_output: int = Field(ge=1,le=512)
    created_at: datetime
    expires_at: datetime
    error_code: str | None
    answer_state: Literal["not_available","accounting_pending","available"]
    answer: str | None = Field(repr=False,max_length=12000)
    usage: VerifiedUsage | None
    queue_to_answer_ms: int | None = Field(default=None, ge=0)

    @model_validator(mode="after")
    def release(self):
        if self.receipt is not None and (
            self.answer_state != "available" or self.receipt.request_id != self.id
            or self.receipt.verified_at.utcoffset() is None or self.receipt.recorded_at.utcoffset() is None
        ):
            raise ValueError("Invalid released receipt")
        if self.timing is not None and (
            self.answer_state != "available" or self.timing.first_delta_ms > self.timing.stream_ms
        ):
            raise ValueError("Invalid released timing")
        if self.answer_state == "available":
            if self.state != "succeeded" or not self.answer or not self.answer.strip() or self.usage is None:
                raise ValueError("Unverified release")
            if len(self.answer.encode("utf-8"))>12000 or self.usage.output_tokens>self.max_output:
                raise ValueError("Invalid answer bound")
        elif self.answer is not None or self.usage is not None:
            raise ValueError("Unreleased response")
        if (self.answer_state=="accounting_pending" and self.state!="succeeded"
                or self.state=="succeeded" and self.answer_state=="not_available"):
            raise ValueError("Invalid accounting state")
        return self

class AgentStage(Strict):
    role: StageName
    id: UUID
    run: GeminiRun | None


class GeminiAgentView(Strict):
    root_id: UUID
    workspace_id: UUID
    actor_id: UUID
    task: str = Field(min_length=1, max_length=1200, repr=False)
    max_output: int = Field(ge=1, le=512)
    stages: list[AgentStage] = Field(min_length=3, max_length=3)
    next_stage: Literal["review", "finalize"] | None


class Context(Strict):
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    prompt: str = Field(min_length=1,max_length=4000,repr=False)
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$",max_length=200)
    max_output: int = Field(ge=1,le=512)
    catalog_input_limit: int = Field(ge=1,le=2**53-1)
    catalog_output_limit: int = Field(ge=1,le=2**53-1)
    remaining_requests: int = Field(ge=0,le=2**53-1)
    account: AccountEvidence = Field(repr=False)
    evidence: ModelEvidence = Field(repr=False)
    health: AccountHealth

class TokenProfile(Strict):
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$",max_length=200)
    max_prompt_bytes: int = Field(ge=1,le=4000)
    input_tokens_upper_bound: int = Field(ge=1,le=999999)
    context_window: int = Field(ge=2,le=1000000)
    max_output_tokens: int = Field(ge=1,le=512)
    verified_at: datetime
    expires_at: datetime
    evidence_sha256: str = Field(pattern=r"^[a-f0-9]{64}$")

    def authorize(self, context: Context):
        self.check_bounds(context.model_id, context.prompt, context.max_output,
                          context.catalog_input_limit, context.catalog_output_limit)

    def check_bounds(self, model, prompt, maximum, input_limit, output_limit):
        now = datetime.now(UTC)
        if (self.verified_at.utcoffset() is None or self.expires_at.utcoffset() is None
                or not now-timedelta(hours=24)<=self.verified_at<=now<self.expires_at
                or self.expires_at-self.verified_at>timedelta(hours=24)
                or self.model_id!=model
                or len(prompt.encode("utf-8"))>self.max_prompt_bytes
                or maximum>min(self.max_output_tokens,output_limit)
                or self.input_tokens_upper_bound>input_limit
                or self.input_tokens_upper_bound+maximum>self.context_window):
            raise ValueError("Invalid token evidence")

def enabled():
    return (os.getenv("THINKFRAME_GEMINI_CHAT_ENABLED")=="true"
            and os.getenv("PYTHON_GEMINI_BYOK_ENABLED")=="true"
            and os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED")!="true")

def caller_allowed(user_id, workspace_id):
    try:
        return (enabled() and UUID(os.environ["AI_GEMINI_LIVE_USER_ID"])==user_id
                and UUID(os.environ["AI_GEMINI_LIVE_WORKSPACE_ID"])==workspace_id)
    except (KeyError,ValueError):
        return False

def authorized_model(model):
    primary = os.environ.get("AI_GEMINI_MODEL_ID")
    if not primary or not model:
        return False
    if model == primary:
        return True
    extra = os.getenv("THINKFRAME_GEMINI_EXTRA_MODELS", "").split(",")
    return 1 <= len(extra) <= 8 and model in extra


def profile_for(model):
    from pydantic import TypeAdapter
    if not authorized_model(model):
        raise ValueError("Unapproved model")
    path = Path(os.environ["THINKFRAME_GEMINI_TOKEN_PROFILE_FILE"])
    with path.open("rb") as source:
        raw = source.read(32769)
    if len(raw)>32768:
        raise ValueError("Token profiles too large")
    profiles = (TypeAdapter(list[TokenProfile]).validate_json(raw)
                if raw.lstrip().startswith(b"[") else [TokenProfile.model_validate_json(raw)])
    if not 1 <= len(profiles) <= 9 or len({p.model_id for p in profiles}) != len(profiles):
        raise ValueError("Invalid token profiles")
    profile, = [p for p in profiles if p.model_id == model]
    return profile


def read_profile(context):
    profile = profile_for(context.model_id)
    profile.authorize(context)
    return profile
