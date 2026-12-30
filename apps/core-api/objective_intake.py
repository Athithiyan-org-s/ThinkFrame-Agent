"""Caller-scoped intake and clarification before reviewed graph execution."""
import asyncio
import re
from dataclasses import asdict
from datetime import datetime, timezone
from hashlib import sha256
from typing import Annotated, Literal
from uuid import UUID, uuid4

import httpx
from fastapi import HTTPException, Request, Response
from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field, StrictInt, TypeAdapter, field_validator, model_serializer, model_validator

from execution_json import checked_command
from knowledge_context import authorize_workspace
from local_run_contracts import local_database
from objective_assessment import EXTRACTION_KINDS, extraction_domains, followup_reference, interpretation_constraint, validate_interpretation, assess_objective, explicit_requirement_conflict, missing_objective_details
from objective_candidates import candidate_scope, read_candidates, review_candidates, turn_choices
from objective_planning import (
    assigned_evidence_fits, conditional_evidence_safe, evidence_targets, finalize_direct_route,
    propose_intake, retained_compaction, summary_revision, media_overlap_notes, specialist_waves,
)
from objective_usage import attach_usage
from objective_tools import PermitTool, PublishToolResult, QueueTools, ReviewTools, SaveRemaining, SaveToolResult, StopTools, tool_controls
from offline_api import read_json_body, Bearer, rpc
from text_evidence import REVISION_SEPARATOR

Key = Annotated[str, Field(pattern=r"^[a-z][a-z0-9_-]{0,31}$")]
Digest = Annotated[str, Field(pattern=r"^[a-f0-9]{64}$")]
Note = Annotated[str, Field(min_length=1, max_length=400)]
ModelId = Annotated[str, Field(pattern=r"^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,95}$")]


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ToolOutput(Strict):
    action: Literal["tool"]
    tool: Literal["text_stats", "sha256", "json_keys", "line_diff", "media_info"]
    input: str = Field(min_length=1, max_length=512, repr=False)

    @model_validator(mode="after")
    def valid_input(self):
        from workflow_runtime import Node
        Node(id="result", tool=self.tool, input=self.input)
        if self.tool == "line_diff" and self.input.replace("\r\n", "\n").count(REVISION_SEPARATOR) != 1:
            raise ValueError("Provide exactly two versions with a revised separator")
        if self.tool == "media_info" and not re.fullmatch(r"(?:[a-f0-9]{2}){8,256}", self.input):
            raise ValueError("Expected an exact bounded hexadecimal sample")
        return self


class GeneratedOutput(Strict):
    action: Literal["media"]
    family: Literal["stable-diffusion", "musicgen", "vits", "text-to-video", "blip-vqa", "stable-edit",
                    "image-filter", "audio-filter", "video-frame", "video-clip", "speech-caption-srt",
                    "speech-caption-vtt", "video-understanding"]
    prompt: str = Field(min_length=1, max_length=256, repr=False)
    seed: StrictInt = Field(ge=0, le=2147483647)

    @model_validator(mode="after")
    def valid_prompt(self):
        from neural_media import PRESETS
        if self.family in PRESETS and (self.prompt not in PRESETS[self.family] or self.seed != 0):
            raise ValueError("Use an approved single-operation preset and zero seed")
        if self.family == "video-understanding" and self.prompt == "video-intervals":
            raise ValueError("Use separate interval review for expanded operations")
        if not self.prompt.strip() or not self.prompt.isprintable() or len(self.prompt.encode()) > 256:
            raise ValueError("A bounded single-line media request is required")
        return self


class ReleasedCondition(Strict):
    node: Key
    field: Literal["kind", "text"]
    op: Literal["exists", "equals", "not_equals", "contains"]
    value: str | None = Field(default=None, min_length=1, max_length=240, repr=False)

    @model_validator(mode="after")
    def validate_predicate(self):
        if (self.op == "exists") != (self.value is None):
            raise ValueError("Only existence checks omit a comparison")
        if self.value is not None and (not self.value.strip() or "\x00" in self.value or len(self.value.encode()) > 256):
            raise ValueError("Invalid comparison")
        if self.field == "text" and self.op not in ("exists", "contains"):
            raise ValueError("A bounded released excerpt only supports positive matches")
        if self.field == "kind" and self.value is not None and (
                self.op == "contains" or self.value not in {"local_chat", "gemini_chat", "workflow_run", "neural_media"}):
            raise ValueError("Choose a typed released outcome")
        return self


class RequestedDeliverable(Strict):
    when: ReleasedCondition | None = None
    id: Key
    outcome: Note = Field(repr=False)
    completion: Note = Field(repr=False)
    required: bool = Field(default=True, strict=True)
    after: list[Key] = Field(default_factory=list, max_length=8)
    hosted_model: ModelId | None = None
    operation: ToolOutput | GeneratedOutput | None = None

    @model_serializer(mode="wrap")
    def retained_contract(self, handler):
        data = handler(self)
        if self.when is None:
            data.pop("when", None)
        elif self.when.value is None:
            data["when"].pop("value", None)
        if self.hosted_model is None:
            data.pop("hosted_model", None)
        if self.operation is None:
            data.pop("operation", None)
        return data


class ReviewedExcerpt(Strict):
    start: StrictInt = Field(ge=0, le=65535)
    end: StrictInt = Field(ge=1, le=65536)
    digest: Digest

    @model_validator(mode="after")
    def bounded(self):
        if not 1 <= self.end - self.start <= 1600:
            raise ValueError("Choose a bounded nonempty character range")
        return self


class RetrievalProvenance(Strict):
    receipt_id: UUID | None = None
    method: Literal["text", "vector", "hybrid"]
    collection: str | None = Field(default=None, min_length=1, max_length=80)
    objective_id: UUID
    intake_version: StrictInt = Field(ge=1, le=16)
    query_digest: Digest
    embedding_version: str | None = Field(default=None, pattern="^egemma256v2:[0-9a-f]{64}$")
    model_revision: str | None = Field(default=None, pattern="^[a-f0-9]{40}$")
    request_digest: Digest | None = None
    vectors_digest: Digest | None = None


class SourceReference(Strict):
    assigned_to: str | None = Field(default=None, pattern=r"^work_([1-9]|10|11)$")
    retrieval: RetrievalProvenance | None = None
    excerpt: ReviewedExcerpt | None = None
    id: UUID
    kind: Literal["attachment", "document", "collection", "memory", "artifact", "image", "audio", "video",
                  "conversation_turn", "released_evidence", "workflow", "image_extraction", "video_extraction", "audio_extraction"]
    version: str = Field(min_length=1, max_length=128)
    digest: Digest
    ordinal: StrictInt | None = Field(default=None, ge=0, le=511)

    @model_validator(mode="after")
    def citation_scope(self):
        if self.retrieval and (self.kind != "document" or self.ordinal is None):
            raise ValueError("Retrieval requires an exact document chunk")
        if self.excerpt and self.kind not in ("document", "memory"):
            raise ValueError("Only exact text references support reviewed excerpts")
        if self.ordinal is not None and self.kind != "document":
            raise ValueError("Chunk ordinal requires a document reference")
        return self


class MissingInput(Strict):
    id: Key
    question: Note = Field(repr=False)


class Ceilings(Strict):
    local_input_tokens: StrictInt | None = Field(default=None, ge=1, le=65536)
    local_output_tokens: StrictInt | None = Field(default=None, ge=1, le=5120)
    hosted_tokens: StrictInt | None = Field(default=None, ge=2, le=4001280)
    cpu_millis: StrictInt | None = Field(default=None, ge=1, le=3600000)
    gpu_millis: StrictInt | None = Field(default=None, ge=1, le=3600000)
    artifact_bytes: StrictInt | None = Field(default=None, ge=1, le=1073741824)


class Intake(Strict):
    conversation_anchor: UUID | None = None
    followup_model: ModelId | None = None
    continue_after_interpretation: bool = Field(default=False, strict=True)
    interpretation_only: bool = Field(default=False, strict=True)
    instructions: str = Field(min_length=1, max_length=2400, repr=False)
    surface: Literal["chat", "agent_studio", "workflow", "productivity", "knowledge", "media"]
    deliverables: list[RequestedDeliverable] = Field(default_factory=list, max_length=12)
    constraints: list[Note] = Field(default_factory=list, max_length=8, repr=False)
    exclusions: list[Note] = Field(default_factory=list, max_length=8, repr=False)
    sources: list[SourceReference] = Field(default_factory=list, max_length=12, repr=False)
    missing_inputs: list[MissingInput] = Field(default_factory=list, max_length=8, repr=False)
    privacy: Literal["local_only", "review_hosted"] = "local_only"
    models: list[ModelId] = Field(default_factory=list, max_length=8)
    ceilings: Ceilings = Field(default_factory=Ceilings)
    deadline: datetime | None = None

    @model_validator(mode="after")
    def validate_scope(self):
        if any(s.assigned_to for s in self.sources):
            if (self.interpretation_only or any(item.operation or item.hosted_model for item in self.deliverables)
                    or not conditional_evidence_safe([item.model_dump() for item in self.deliverables])
                    or any(not s.assigned_to or s.kind not in {"document", "memory", *EXTRACTION_KINDS}
                           or int(s.assigned_to[5:]) >= len(self.deliverables)
                           or not self.deliverables[int(s.assigned_to[5:])].required for s in self.sources)):
                raise ValueError("Assign each reviewed reference to one required local evidence node")
        for source in self.sources:
            if source.kind == "conversation_turn" and (
                    not self.conversation_anchor or not source.version.startswith(str(self.conversation_anchor) + "/")
                    or str(UUID(source.version[37:])) != source.version[37:]):
                raise ValueError("Select a released answer from the retained conversation")
        if self.followup_model is not None and (
                not self.continue_after_interpretation or self.privacy != "review_hosted" or self.sources
                or not self.followup_model.startswith("models/") or self.models and self.followup_model not in self.models):
            raise ValueError("Hosted follow-up needs independent text-only review")
        if (not self.instructions.strip() or "\x00" in self.instructions
                or len(self.instructions.encode()) > 2400
                or self.deadline and self.deadline.utcoffset() is None):
            raise ValueError("Invalid objective text or deadline")
        if (len({(source.kind, source.id, source.ordinal) for source in self.sources}) != len(self.sources)
                or len({item.id for item in self.missing_inputs}) != len(self.missing_inputs)
                or len(set(self.models)) != len(self.models)):
            raise ValueError("Duplicate input identity")
        contracts = {(" ".join(item.outcome.split()).casefold(), " ".join(item.completion.split()).casefold(),
                      frozenset(item.after)) for item in self.deliverables}
        if len(contracts) != len(self.deliverables):
            raise ValueError("Duplicate deliverable contract")
        known = set()
        required = set()
        for item in self.deliverables:
            if (not item.outcome.strip() or not item.completion.strip()
                    or item.id in known or len(set(item.after)) != len(item.after) or set(item.after) - known
                    or item.required and set(item.after) - required):
                raise ValueError("Invalid deliverable dependency")
            if item.when and (item.required or item.when.node not in item.after
                              or item.when.node == self.deliverables[0].id):
                raise ValueError("Only optional work may depend on a typed released specialist condition")
            if item.hosted_model and (not known or item.operation or self.sources or self.privacy != "review_hosted"
                    or not item.hosted_model.startswith("models/") or self.models and item.hosted_model not in self.models):
                raise ValueError("Hosted specialists require source-free, separately reviewed downstream model tasks")
            if item.required:
                required.add(item.id)
            known.add(item.id)
        if self.deliverables and not required:
            raise ValueError("At least one deliverable must be required")
        return self


class Command(Strict):
    workspace_id: UUID
    id: UUID


class Submit(Command):
    operation: Literal["submit"]
    intake: Intake = Field(repr=False)


class SaveToolDraft(Command):
    """Expand text-only shortcuts into the same saved contract as advanced intake."""
    operation: Literal["save_tool_draft"]
    task: Literal["summary", "summary_optional_sha256", "sha256", "text_stats", "line_diff", "revision_report",
                  "revision_report_sha256", "revision_report_optional_sha256"]
    original: str = Field(min_length=1, max_length=512, repr=False)
    revised: str | None = Field(default=None, min_length=1, max_length=512, repr=False)

    def submission(self) -> Submit:
        report = self.task in ("revision_report", "revision_report_sha256", "revision_report_optional_sha256")
        optional_digests = self.task in ("summary_optional_sha256", "revision_report_optional_sha256")
        if (self.task == "line_diff" or report) != (self.revised is not None):
            raise ValueError("Only a comparison takes revised text")
        original = self.original.replace("\r\n", "\n")
        revised = self.revised.replace("\r\n", "\n") if self.revised is not None else None
        source = original
        if revised is not None:
            source = original + REVISION_SEPARATOR + revised
            # Match Rust's CRLF normalization and non-overlapping split. A
            # trailing CR or separator at a boundary can move the split.
            if source.replace("\r\n", "\n").split(REVISION_SEPARATOR) != [original, revised]:
                raise ValueError("Ambiguous comparison boundary")
        if "\x00" in source or not self.original.strip() or self.revised is not None and not self.revised.strip():
            raise ValueError("Provide nonempty text")
        labels = {
            "text_stats": ("Count text", "Return byte, character, line and word counts."),
            "sha256": ("Calculate SHA-256", "Return the SHA-256 digest of the UTF-8 text."),
            "line_diff": ("Compare text versions", "Count added, removed and unchanged lines."),
        }
        outputs = []
        if report and revised is not None:
            for key, value in (("original", original), ("revised", revised)):
                outputs.append(RequestedDeliverable(
                    id=key, outcome=f"Counts for {key} text",
                    completion=f"Count bytes, characters, lines and words in the {key} text.",
                    operation=ToolOutput(action="tool", tool="text_stats", input=value),
                ))
            if self.task == "revision_report_sha256" or optional_digests:
                for key, value in (("original", original), ("revised", revised)):
                    outputs.append(RequestedDeliverable(
                        id=f"{key}_sha256", outcome=f"SHA-256 for {key} text", required=not optional_digests,
                        completion=f"Hash the LF-normalized UTF-8 bytes of the {key} text.",
                        operation=ToolOutput(action="tool", tool="sha256", input=value),
                    ))
            tasks = ("line_diff",)
        elif self.task in ("summary", "summary_optional_sha256"):
            tasks = ("text_stats", "sha256")
        else:
            tasks = (self.task,)
        prerequisites = [item.id for item in outputs if item.required]
        outputs.extend(RequestedDeliverable(
            id=name, outcome=labels[name][0], completion=labels[name][1], after=prerequisites,
            required=not (name == "sha256" and optional_digests),
            operation=ToolOutput(action="tool", tool=name, input=source),
        ) for name in tasks)
        instructions = " ".join(("" if item.required else "Optional · ") + item.completion for item in outputs)
        return Submit(workspace_id=self.workspace_id, id=self.id, operation="submit",
                      intake=Intake(instructions=instructions,
                                    surface="workflow", privacy="local_only", deliverables=outputs))


class Revise(Command):
    operation: Literal["revise"]
    source_assignments: list[Key] | None = Field(default=None, min_length=1, max_length=12)
    intake: Intake = Field(repr=False)
    version: StrictInt = Field(ge=1, le=16)
    request_id: UUID

    @model_validator(mode="after")
    def assign_sources(self):
        if self.source_assignments is not None:
            targets = evidence_targets(self.intake, self.id)
            if (len(self.source_assignments) != len(self.intake.sources)
                    or any(target not in targets for target in self.source_assignments)):
                raise ValueError("Choose a required local output for each source")
            if self.source_assignments == [s.assigned_to for s in self.intake.sources]:
                raise ValueError("Evidence assignments have not changed")
            data = self.intake.model_dump(mode="json")
            for source, target in zip(data["sources"], self.source_assignments, strict=True):
                source["assigned_to"] = target
            self.intake = Intake.model_validate(data)
        return self


class RecentObjectives(Command):
    operation: Literal["recent"]
    before: UUID | None = None


class RecentEntry(Strict):
    id: UUID
    version: StrictInt = Field(ge=1)
    created_at: datetime
    expires_at: datetime
    cancelled: bool = Field(strict=True)


class RecentIndex(Strict):
    workspace_id: UUID
    actor_id: UUID
    items: list[RecentEntry] = Field(max_length=32)


class Read(Command):
    operation: Literal["read", "cancel", "resume"]


class SaveAnswer(Command):
    operation: Literal["save_answer", "save_referenced_answer"]
    version: StrictInt = Field(ge=1, le=16)
    actor_id: UUID
    digest: Digest
    confirmed: bool = Field(strict=True)


class Clarify(Command):
    operation: Literal["clarify"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    answers: dict[Key, Note] = Field(min_length=1, max_length=8, repr=False)


class ClarifyReleased(Command):
    """Record one optional clarification for review without changing an admitted graph."""
    operation: Literal["clarify_released"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    released_digest: Digest
    answers: dict[Annotated[str, Field(pattern=r"^optional_[a-z][a-z0-9_-]{0,31}$")], Note] = Field(
        min_length=1, max_length=1, repr=False)
    anchor: str = Field(pattern=r"^work_([1-9]|10|11)$")


class ChooseReleaseNote(Command):
    """Opt one saved note into or out of a future local task review."""
    operation: Literal["choose_release_note"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    replay_id: UUID
    anchor: str = Field(pattern=r"^work_([1-9]|10|11)$")
    released_digest: Digest
    choice_version: StrictInt = Field(ge=0, le=7)
    selected: bool = Field(strict=True)
    confirmed: bool = Field(strict=True)


class ClarifyCandidate(Command):
    """Conversation-relative candidate selection for intelligent clarification.

    Selects a candidate answer from the conversation relative to an anchor
    turn. The candidate is bound to the objective but does not grant
    execution authority. Released evidence is never rewritten.
    """
    operation: Literal["clarify_candidate"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    anchor_turn_id: UUID
    candidate_turn_id: UUID
    candidate_text_digest: Digest | None = None
    selection_reason: Note = Field(min_length=1, max_length=200, repr=False)


class DiscoverCandidates(Command):
    """Discover cross-turn candidate answers from conversation history.

    Returns candidates relative to an anchor turn, scored for relevance,
    recency, and semantic match. Never fabricates unavailable context.
    """
    operation: Literal["discover_candidates"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    anchor_turn_id: UUID | None = None


class RankCandidates(Command):
    """Rank clarification candidates using conversation-relative scoring.

    Combines relevance, recency, semantic match, and ambiguity into a
    single ranked ordering.
    """
    operation: Literal["rank_candidates"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)


class RetrieveCandidates(Command):
    """Retrieve previously selected clarification candidates for an objective.

    Returns the candidate selection history with corrections and
    invalidations. Observable history only.
    """
    operation: Literal["retrieve_candidates"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)


class CorrectCandidate(Command):
    """Correct a previous candidate selection.

    Marks the previous selection as corrected and records the new
    candidate. Released evidence is never rewritten.
    """
    operation: Literal["correct_candidate"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    previous_candidate_id: UUID
    anchor_turn_id: UUID
    candidate_turn_id: UUID
    candidate_text_digest: Digest
    # Older clients send advisory fields. Never persist or score from them.
    candidate_text_preview: Note | None = Field(default=None, repr=False)
    relevance_score: StrictInt | None = Field(default=None, ge=0, le=1000)
    recency_score: StrictInt | None = Field(default=None, ge=0, le=1000)
    semantic_score: StrictInt | None = Field(default=None, ge=0, le=1000)
    ambiguity_score: StrictInt | None = Field(default=None, ge=0, le=1000)
    combined_score: StrictInt | None = Field(default=None, ge=0, le=1000)


class InvalidateCandidate(Command):
    """Invalidate a previous candidate selection.

    Released evidence is preserved; the invalidated candidate is no longer
    considered for execution. Objective replanning may be required.
    """
    operation: Literal["invalidate_candidate"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    candidate_id: UUID
    reason: Note
    anchor_turn_id: UUID | None = None
    candidate_turn_id: UUID | None = None


class PreviewCandidate(Command):
    """Preview a candidate answer without selecting it.

    Returns the candidate text preview and metadata. The preview does not
    grant execution authority and does not modify any selection.
    """
    operation: Literal["preview_candidate"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    candidate_turn_id: UUID


class CompareCandidates(Command):
    """Compare multiple clarification candidates.

    Returns a side-by-side comparison with scores for each candidate.
    Never fabricates unavailable context.
    """
    operation: Literal["compare_candidates"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    candidate_ids: list[UUID] = Field(min_length=2, max_length=8, repr=False)


class DetectAmbiguity(Command):
    """Detect ambiguity in candidate references.

    Identifies vague pronouns, missing anchors, and conflicting references
    that would prevent reliable candidate selection.
    """
    operation: Literal["detect_ambiguity"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    candidate_ids: list[UUID] = Field(default_factory=list, max_length=8, repr=False)


class GetClarificationHistory(Command):
    """Read answers saved on this objective and its retained revisions."""
    operation: Literal["clarification_history"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)


class ReplanCandidate(Command):
    """Replan an objective after a candidate selection.

    Uses the selected candidate to revise the plan while preserving
    released evidence. Returns a revised plan for review.
    """
    operation: Literal["replan_candidate"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)


class Propose(Command):
    operation: Literal["propose"]
    proposal_id: UUID
    version: StrictInt = Field(ge=1, le=16)


class Review(Propose):
    operation: Literal["accept", "reject"]
    digest: Digest
    confirmed: ExplicitConsent


class Launch(Command):
    operation: Literal["launch_preview", "launch"]
    proposal_id: UUID
    digest: Digest
    decision: Digest | None = None
    confirmed: bool = Field(default=False, strict=True)
    transfer_confirmed: bool = Field(default=False, strict=True)
    seconds: StrictInt = Field(default=30, ge=30, le=300)

    @model_validator(mode="after")
    def exact_consent(self):
        if (self.operation == "launch") != (self.confirmed and self.decision is not None):
            raise ValueError("Confirm the exact route before launch")
        if self.operation == "launch_preview" and (self.confirmed or self.transfer_confirmed or self.decision):
            raise ValueError("Preview cannot authorize launch")
        return self


class Discovery(Strict):
    method: Literal["text", "vector", "hybrid"]
    query: str = Field(min_length=1, max_length=256, repr=False)
    collection: str | None = Field(default=None, min_length=1, max_length=80)
    version: StrictInt = Field(ge=1, le=16)
    confirmed: ExplicitConsent

    @field_validator("query")
    @classmethod
    def nonempty_query(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("Enter a nonempty query")
        return value


class SourceOptions(Command):
    operation: Literal["source_options"]
    discovery: Discovery | None = None


async def retrieve_candidates(upstream, headers, actor, body):
    from hashlib import sha256
    from knowledge_api import Citation, search_parameters
    from knowledge_lifecycle import exact_references
    from semantic_embeddings import embed_attested
    from workspace_entitlements import require_execution_entitlement

    discovery = body.discovery
    selected = set()
    scope = {"p_workspace": str(body.workspace_id), "p_id": str(body.id)}
    async def current():
        await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
        saved = await rpc(upstream, headers, "objective_intake", {
            **scope, "p_operation": "read", "p_data": None, "p_request": None, "p_version": None,
        }, dict)
        if ((saved.get("actor_id"), saved.get("workspace_id"), saved.get("id"), saved.get("version"))
                != (str(actor), str(body.workspace_id), str(body.id), discovery.version)
                or saved.get("state") not in ("clarification_required", "ready_for_planning")):
            raise HTTPException(409, "Objective scope or revision changed")
        intake = saved["intake"]
        existing = intake.get("sources", [])
        if discovery.version >= 15 or len(saved.get("intake_history", [])) >= 6 or intake.get("followup_model"):
            raise HTTPException(409, "This objective cannot accept a new document revision")
        if len(existing) >= 12 or any(item.get("assigned_to") for item in existing):
            raise HTTPException(409, "Review the existing source assignments first")
        selected.update((item["id"], item.get("ordinal")) for item in existing if item["kind"] == "document")
        caps = intake["ceilings"]
        if discovery.method != "text" and (caps.get("cpu_millis") or caps.get("gpu_millis")):
            raise HTTPException(409, "Query embedding requires a reviewed compute budget")

    await current()
    provenance = {"method": discovery.method, "collection": discovery.collection,
                  "objective_id": str(body.id), "intake_version": discovery.version,
                  "query_digest": sha256(discovery.query.encode()).hexdigest()}
    keyword_provenance = {**provenance, "method": "text"}
    if discovery.method == "text":
        name, params = await search_parameters(discovery.query, "text", discovery.collection)
    else:
        batch = await embed_attested([discovery.query], query=True)
        evidence = batch.evidence
        if not any(batch.vectors[0]):
            raise ValueError("Empty query vector")
        provenance.update(embedding_version=evidence.version, model_revision=evidence.model_revision,
                          request_digest=evidence.request_digest, vectors_digest=evidence.vectors_digest)
        params = {"p_embedding": batch.vectors[0], "p_version": evidence.version}
        if discovery.method == "hybrid":
            name = "search_hybrid_knowledge"
            params.update(p_query=discovery.query, p_collection=discovery.collection)
        elif discovery.collection:
            name = "match_filed_chunks"
            params.update(p_collection=discovery.collection)
        else:
            name = "match_knowledge_chunks"
    await current()
    # A selected chunk can occupy a top rank. Read at most 17 rows from
    # the bounded search RPC, then attest only the first six new matches.
    window = 6 + len(selected)
    params.update(p_workspace=str(body.workspace_id), p_limit=window)
    hits = await rpc(upstream, headers, name, params, list[Citation])
    if len(hits) > window or len({(hit.document_id, hit.ordinal) for hit in hits}) != len(hits):
        raise ValueError("Unexpected retrieval size")
    hits = [hit for hit in hits if (str(hit.document_id), hit.ordinal) not in selected][:6]
    sources = []
    if hits:
        refs = await exact_references(upstream, headers, body.workspace_id, hits, [], actor=actor)
        for hit, ref in zip(hits, refs.documents, strict=True):
            if hit.content != ref.content or hit.start_character != ref.start_character:
                raise ValueError("Citation changed")
            # Hybrid ranking is a full join. A row absent from the vector
            # ranking has a null distance. Retain it only with independent
            # keyword verification, even if other rows carry model evidence.
            if discovery.method == "vector" and hit.distance is None:
                raise ValueError("Missing distance for vector citation")
            evidence = keyword_provenance if discovery.method == "hybrid" and hit.distance is None else provenance
            sources.append({"kind": "document", "id": str(hit.document_id), "version": hit.revision,
                            "ordinal": hit.ordinal, "digest": ref.content_digest, "retrieval": evidence})
    await current()
    if sources:
        proof = await rpc(upstream, headers, "retain_objective_citations", {
            **scope, "p_version": discovery.version, "p_query": discovery.query,
            "p_embedding": params.get("p_embedding") if any(
                row["retrieval"]["method"] != "text" for row in sources
            ) else None, "p_sources": sources}, dict)
        if (proof["workspace_id"], proof["actor_id"], proof["id"], proof["version"]) != (
                str(body.workspace_id), str(actor), str(body.id), discovery.version):
            raise ValueError("Citation scope changed")
        receipts = proof["receipts"]
        if (type(proof["version"]) is not int or not isinstance(receipts, list)
                or not all(isinstance(item, str) for item in receipts)):
            raise ValueError("Invalid citation receipts")
        identities = [UUID(item) for item in receipts]
        if len(set(identities)) != len(sources) or any(not identity.int for identity in identities):
            raise ValueError("Unconfirmed citation receipts")
        for source, identity in zip(sources, identities, strict=True):
            source["retrieval"] = {**source["retrieval"], "receipt_id": str(identity)}
    # Reuse the revision editor's exact-reference format on native clients.
    # Labels carry no passage, query or private collection text.
    choices = []
    for source in sources:
        reference = SourceReference.model_validate(source)
        method = reference.retrieval.method
        choices.append({
            "label": f"Attach {method} match · {reference.id} · chunk {reference.ordinal}",
            "reference": reference.model_dump_json(exclude_none=True),
        })
    return {"id": str(body.id), "workspace_id": str(body.workspace_id), "actor_id": str(actor),
            "version": discovery.version, "reference_choices": choices,
            "sources": sources, "execution_authorized": False}


class ApplyCompaction(Command):
    operation: Literal["apply_compaction"]
    version: StrictInt = Field(ge=1, le=14)
    request_id: UUID
    proposal_id: UUID
    digest: Digest
    confirmed: bool = Field(strict=True)


class PlanHistory(Command):
    operation: Literal["plans"]


OBJECTIVE_COMMAND = TypeAdapter(Annotated[
    RecentObjectives | SaveToolDraft | Submit | Revise | Read | SaveAnswer | Clarify | ClarifyReleased | ChooseReleaseNote | ClarifyCandidate |
    DiscoverCandidates | RankCandidates | RetrieveCandidates | CorrectCandidate |
    InvalidateCandidate | PreviewCandidate | CompareCandidates | DetectAmbiguity |
    GetClarificationHistory | ReplanCandidate | Propose | Review | Launch |
    ReviewTools | QueueTools | SaveRemaining | SaveToolResult | StopTools | PermitTool | PublishToolResult | SourceOptions | PlanHistory | ApplyCompaction, Field(discriminator="operation"),
])


async def reviewed_compaction_edit(upstream, headers, actor, body, proposal, stage, view):
    from objective_planning import inspect_sources, scoped_range_suggestions

    if view.get("execution") or view.get("execution_authorized") is not False:
        raise ValueError("Intake admitted")
    if view["version"] == body.version + 1 and view["state"] in ("ready_for_planning", "clarification_required"):
        # A concurrent save may finish between reading the plan and the
        # intake. Null sources can only read the already committed receipt.
        matches = [entry for entry in view.get("intake_history", [])
                   if entry.get("previous_version") == body.version
                   and entry.get("request_id") == str(body.request_id)]
        if len(matches) == 1:
            return None
    if view["state"] != "ready_for_planning" or view["version"] != body.version:
        raise ValueError("Intake changed")
    intake = Intake.model_validate(view["intake"])
    group_texts = {}
    observed = await inspect_sources(upstream, headers, body.workspace_id, actor,
                                     intake.sources, body.id, body.version, group_texts=group_texts)
    observed = scoped_range_suggestions(observed, proposal["plan"].get("specialist_minimum_bytes"),
                                        proposal["plan"].get("specialist_overflow_positions"))
    if "specialist_range_estimates" in proposal["plan"]:
        from objective_range_budget import fit_group_ranges
        plan = proposal["plan"]
        observed, projected = fit_group_ranges(observed, group_texts, plan["route_graph"],
                                                plan["specialist_minimum_bytes"],
                                                plan.get("specialist_overflow_positions", {}))
        if projected != proposal["plan"]["specialist_range_estimates"]:
            raise ValueError("Range estimate changed")
    if (observed != proposal["plan"]["sources"] or any(
            item["state"] != "retained_exact_reference" for item in observed)):
        raise ValueError("Source measurements changed")
    sources = [item.model_dump(mode="json", exclude_none=True) for item in intake.sources]
    if "groups" in stage:
        targets = evidence_targets(intake, body.id)
        for group in stage["groups"]:
            if group["assigned_to"] not in targets:
                raise ValueError("Output changed")
            for position in group["positions"]:
                sources[position - 1]["assigned_to"] = group["assigned_to"]
    else:
        for span in stage["ranges"]:
            index = span["position"] - 1
            sources[index]["excerpt"] = observed[index]["suggestion"]
    expected = {**view["intake"], "sources": sources}
    Intake.model_validate(expected)
    return expected


async def apply_compaction(upstream, headers, actor, body):
    """Recompute the reviewed, source-only edit. SQL fences the proposal and request at commit."""
    from workspace_entitlements import require_execution_entitlement

    if not body.confirmed:
        raise HTTPException(400, "Confirm the proposed evidence revision")
    scope = {"p_workspace": str(body.workspace_id), "p_id": str(body.id)}
    history = await rpc(upstream, headers, "objective_plan_review", {
        **scope, "p_operation": "read", "p_proposal": None, "p_version": None, "p_plan": None, "p_digest": None,
    }, dict)
    try:
        proposals = scoped_plan(history, actor, body)["proposals"]
        proposal, = [row for row in proposals if row["id"] == str(body.proposal_id)
                     and row["digest"] == body.digest and row["intake_version"] == body.version]
        stage = proposal["compaction_review"]
        expected = None
        if proposal.get("applied_version") != body.version + 1:
            if not proposal.get("compaction_action"):
                raise ValueError("Edit unavailable")
            await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
            row = await rpc(upstream, headers, "objective_intake", {
                **scope, "p_operation": "read", "p_data": None, "p_version": None, "p_request": None,
            }, dict)
            view = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
            expected = await reviewed_compaction_edit(upstream, headers, actor, body, proposal, stage, view)
    except (ValueError, KeyError, TypeError, IndexError, AttributeError):
        raise HTTPException(409, "Read the current objective and request a fresh evidence proposal") from None

    result = await rpc(upstream, headers, "objective_apply_compaction", {
        **scope, "p_version": body.version, "p_proposal": str(body.proposal_id), "p_digest": body.digest,
        "p_request": str(body.request_id), "p_sources": expected["sources"] if expected else None,
    }, dict)
    if (result.get("version") != body.version + 1 or result.get("execution_authorized") is not False
            or result.get("compaction_proposal") != str(body.proposal_id)
            or result.get("compaction_request") != str(body.request_id) or result.get("execution")
            or result.get("state") not in ("ready_for_planning", "clarification_required")
            or not result.get("intake") or (expected is not None and result["intake"] != expected)):
        raise HTTPException(502, "Read the objective to confirm the saved evidence revision")
    return project(result, actor=actor, workspace=body.workspace_id, objective_id=body.id)


async def planning_command(upstream, headers, actor, body):
    scope = {"p_workspace": str(body.workspace_id), "p_id": str(body.id)}
    params = {**scope, "p_operation": "read", "p_proposal": None,
              "p_version": None, "p_plan": None, "p_digest": None}
    if isinstance(body, Review):
        if body.operation == "accept":
            from objective_planning import require_current_proposal
            history = await rpc(upstream, headers, "objective_plan_review", params, dict)
            match = next((entry for entry in history["proposals"]
                          if entry["id"] == str(body.proposal_id) and entry["digest"] == body.digest
                          and entry["intake_version"] == body.version), None)
            if not match or not match.get("plan"):
                raise HTTPException(409, "Review the current proposal")
            if match["state"] != "accepted":
                await require_current_proposal(upstream, headers, body.workspace_id, actor, match["plan"])
        params.update(p_operation=body.operation, p_digest=body.digest,
                      p_proposal=str(body.proposal_id), p_version=body.version)
    elif isinstance(body, Propose):
        old = await rpc(upstream, headers, "objective_plan_review", params, dict)
        existing = next((item for item in old["proposals"] if item["id"] == str(body.proposal_id)), None)
        if existing is None:
            row = await rpc(upstream, headers, "objective_intake", {
                **scope, "p_operation": "resume", "p_data": None, "p_request": None, "p_version": None,
            }, dict)
            retained = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
            if retained["version"] != body.version:
                raise HTTPException(409, "Objective version changed. Read it again before proposing.")
            intake = Intake.model_validate(retained["intake"])
            fence = str(uuid4())
            attempt = {**scope, "p_proposal": str(body.proposal_id), "p_version": body.version, "p_fence": fence}
            await rpc(upstream, headers, "objective_planning_attempt", {**attempt, "p_operation": "begin"}, dict)
            try:
                plan = await propose_intake(upstream, headers, actor, body.workspace_id, body.id, body.version, intake, retained["answers"])
                plan["planning_fence"] = fence
                params.update(p_operation="propose", p_plan=plan, p_proposal=str(body.proposal_id), p_version=body.version)
                result = await rpc(upstream, headers, "objective_plan_review", params, dict)
                return scoped_plan(result, actor, body)
            except (HTTPException, ValueError, KeyError, TypeError) as error:
                status = error.status_code if isinstance(error, HTTPException) else 400
                failure = ("authorization_blocked" if status == 403 else
                           "invalid" if status in (400, 409, 422) else "unavailable")
                try:
                    await rpc(upstream, headers, "objective_planning_attempt", {**attempt, "p_operation": failure}, dict)
                except HTTPException:
                    # A failed acknowledgement cannot change a retained completion.
                    pass
                if isinstance(error, HTTPException):
                    raise
                raise HTTPException(409, "Objective plan could not be validated") from None
        elif existing["intake_version"] != body.version:
            raise HTTPException(409, "Proposal identity already bound")
    result = await rpc(upstream, headers, "objective_plan_review", params, dict)
    history = scoped_plan(result, actor, body)
    await attach_usage(history["proposals"], upstream, headers, scope, actor)
    candidates = [p for p in history.get("proposals", []) if (p.get("plan") or {}).get("interpretation_only")
                  and p.get("state") == "accepted"]
    if candidates:
        row = await rpc(upstream, headers, "objective_intake", {
            **scope, "p_operation": "read", "p_data": None, "p_request": None, "p_version": None,
        }, dict)
        view = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
        await attach_assessment(view, upstream, headers, body)
        result = view.get("model_assessment")
        for proposal in candidates:
            if proposal["intake_version"] != view["version"] or not result:
                continue
            if result.get("proposal_id") != proposal["id"]:
                if "proposal_id" not in result:
                    proposal["review_notes"].append("Interpretation unavailable or invalid. Specify the outputs explicitly.")
                continue
            proposal["review_notes"].append(result["state"].replace("_", " "))
            continuation = result.get("continuation")
            if continuation:
                proposal["review_notes"].append(
                    f"Graph revision {continuation['graph_revision']} · remaining local input {continuation['local_input_remaining']} "
                    f"and output {continuation['local_output_remaining']} tokens · hosted allowance "
                    + (str(continuation["hosted_remaining"]) if continuation.get("hosted_remaining") is not None else "not authorized"))
            if result["state"] in {"clarification_required", "operation_clarification_required"}:
                proposal["review_notes"].append("Downstream work is blocked. Clarify the marked clauses before requesting execution.")
            for index, item in enumerate(result["rows"], 1):
                parents = ", ".join(str(i + 1) for i in item["after"]) or "none"
                proposal["review_notes"].append(
                    f"Clause {index} · {item['intent']} · predecessors {parents}" +
                    (" · clarify" if item["ambiguous"] and result["state"] == "clarification_required" else ""))
    return history


async def attach_direct_answer(view, upstream, headers, body, actor):
    """Read a model answer through the existing scoped release policy, without retrying execution."""
    execution = view["execution"]
    intake = view.get("intake") or {}
    outputs = intake.get("deliverables", [])
    if (not execution.get("proposal_id") or not intake or intake.get("interpretation_only")
            or (len(outputs) == 1 and (outputs[0].get("operation") or {}).get("action") == "tool")):
        return
    async with asyncio.timeout(3):
        receipt = await rpc(upstream, headers, "objective_direct_result", {
            "p_workspace": str(body.workspace_id), "p_id": str(body.id),
            "p_version": view["version"], "p_proposal": execution["proposal_id"],
        }, dict)
    if (receipt.get("id") != str(body.id) or receipt.get("actor_id") != str(actor)
            or receipt.get("workspace_id") != str(body.workspace_id)
            or receipt.get("proposal_id") != execution["proposal_id"]
            or type(receipt.get("version")) is not int or receipt["version"] != view["version"]
            or receipt.get("kind") not in ("local_chat", "gemini_chat")
            or not isinstance(receipt.get("text"), str) or not receipt["text"].strip()
            or sha256(receipt["text"].encode()).hexdigest() != receipt["digest"]):
        raise ValueError("Direct release changed")
    reason = receipt.get("finish_reason")
    view["synthesis_notice"] = {
        "stop": "Released answer", "length": "Partial answer · Output limit reached",
    }.get(reason, "Released answer · Completion status unavailable")
    view["synthesis_output"] = receipt["text"]


async def attach_synthesis(view, upstream, headers, body, actor):
    """Project only the caller's released answer, never the coordinator or specialist prompts."""
    from graph_routing import validate_snapshot

    execution = view.get("execution")
    if (view.get("state") != "admitted" or not isinstance(execution, dict)
            or execution.get("id") != str(body.id) or execution.get("state") != "succeeded"
            or execution.get("cancellation_requested") is not False):
        return
    try:
        if "graph_revision" not in execution:
            return await attach_direct_answer(view, upstream, headers, body, actor)
        if type(execution["graph_revision"]) is not int or execution.get("graph_active") != 0:
            return
        async with asyncio.timeout(3):
            report = await rpc(upstream, headers, "review_route_graph", {
                "p_workspace": str(body.workspace_id), "p_root": str(body.id),
                "p_bind": False, "p_digest": None,
            }, dict)
        graph = validate_snapshot(report, body.workspace_id, actor, body.id)
        if (graph["state"] != "bound" or graph["graph_revision"] != execution["graph_revision"]
                or graph["graph_digest"] != execution["graph_digest"]
                or len(graph["nodes"]) != execution["graph_nodes"]
                or graph.get("synthesis_history_unavailable")):
            raise ValueError()
        if graph.get("objective_state") not in ("completed", "partially_completed"):
            return
        final = graph["nodes"][-1]
        parts = graph["synthesis_parts"]
        if (not parts or final["execution_status"] != "released" or final.get("cancellation_requested")
                or final.get("entitlement_blocked_reason") or parts[-1]["job_id"] != final["job_id"]):
            raise ValueError()
        limited = parts[-1]["finish_reason"] == "length" or graph.get("synthesis_output_limited")
        missing = graph.get("missing_citations", [])
        if not isinstance(missing, list) or any(not isinstance(item, str) or not item.strip() for item in missing):
            raise ValueError()
        partial = (graph["objective_state"] != "completed" or limited or missing or graph.get("omitted_work")
                   or graph.get("execution_history_erased") or final.get("unavailable_dependencies"))
        message = "Partial answer" if partial else "Released answer"
        if limited:
            message += " · Output limit reached"
        if missing:
            message += " · Missing citations for " + ", ".join(missing)
        if any("manifest" not in part for part in parts):
            message += " · Release manifest incomplete"
        if graph.get("citation_review"):
            view["citation_review"] = graph["citation_review"]
        view["synthesis_notice"] = message
        view["synthesis_output"] = "".join(part["text"] for part in parts)
    except (HTTPException, TimeoutError, httpx.HTTPError, KeyError, TypeError, ValueError):
        view["synthesis_notice"] = "The retained answer could not be verified. Refresh the objective to retry."


async def attach_sandbox_output(view, upstream, headers, body, actor):
    """Read a retained one-tool result under the current caller. Never run a tool."""
    import json
    from durable_worker import DurableJob
    from tool_registry import enabled as tools_enabled, verify_tool_result
    from workflow_runtime import enabled as workflows_enabled

    execution = view.get("execution")
    outputs = (view.get("intake") or {}).get("deliverables", [])
    if (view.get("state") != "admitted" or not isinstance(execution, dict)
            or execution.get("state") != "succeeded" or execution.get("id") != str(body.id)
            or execution.get("cancellation_requested") is not False
            or len(outputs) != 1 or (outputs[0].get("operation") or {}).get("action") != "tool"):
        return
    try:
        operation = ToolOutput.model_validate(outputs[0]["operation"])
        if not tools_enabled() or not workflows_enabled():
            raise ValueError("Workflow reading disabled")
        async with asyncio.timeout(3):
            job = await rpc(upstream, headers, "read_tool_workflow", {
                "p_workspace": str(body.workspace_id), "p_id": str(body.id),
            }, DurableJob)
        if ((job.workspace_id, job.actor_id, job.id, job.resource_id, job.kind, job.state) !=
                (body.workspace_id, actor, body.id, body.id, "workflow_run", "succeeded")
                or job.cancel_requested or job.error_code is not None
                or job.deadline != datetime.fromisoformat(execution["deadline"])
                or not job.result or set(job.result) != {"nodes"}):
            raise ValueError("Workflow receipt changed")
        nodes = job.result["nodes"]
        if not isinstance(nodes, dict) or set(nodes) != {"result"}:
            raise ValueError("Unexpected workflow output")
        changes = verify_tool_result(operation.tool, nodes["result"], operation.input)
        # Render untrusted keys as data. No tool arguments or other nodes.
        output = {operation.tool: nodes["result"]}
        if changes:
            output["line_changes"] = changes
        view["sandbox_output"] = json.dumps(output, indent=2, sort_keys=True, allow_nan=False)
    except (HTTPException, TimeoutError, httpx.HTTPError, KeyError, TypeError, ValueError):
        view["sandbox_notice"] = "The sandbox job succeeded, but its retained output could not be verified."


async def attach_assessment(view, upstream, headers, body):
    contract = view.get("intake") or {}
    if contract.get("interpretation_only") and (view.get("execution") or {}).get("state") == "succeeded":
        from hashlib import sha256
        receipt = await rpc(upstream, headers, "objective_interpretation_result", {
            "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_version": view["version"]}, dict)
        try:
            output = receipt["excerpt"]
            if sha256(output.encode()).hexdigest() != receipt["digest"]:
                raise ValueError("Partial release")
            rows = validate_interpretation(contract["instructions"], output)
            if contract.get("continue_after_interpretation"):
                for item in rows:
                    if item["intent"] in {"workflow", "audio", "image", "video", "unclassified"} - extraction_domains(Intake.model_validate(contract)):
                        view["model_assessment"] = {"state": "operation_clarification_required",
                                                    "proposal_id": receipt["proposal_id"], "rows": rows}
                        return
            structure = await rpc(upstream, headers, "record_interpretation_structure", {
                "p_workspace": str(body.workspace_id), "p_id": str(body.id),
                "p_version": view["version"], "p_digest": receipt["digest"]}, dict)
            if structure.get("needs_clarification") is not any(r["ambiguous"] for r in rows):
                raise ValueError("Review structure changed")
            view["model_assessment"] = {"observed_at": structure["observed_at"], "rows": rows, "model": receipt["model"],
                "proposal_id": receipt["proposal_id"], "input_digest": receipt["input_digest"],
                "digest": receipt["digest"], "revision": view["version"],
                "state": "clarification_required" if any(r["ambiguous"] for r in rows) else "review_required"}
            if contract.get("continue_after_interpretation"):
                continuation = structure.get("continuation") or {"state": "continuation_unavailable"}
                view["model_assessment"].update(continuation=continuation, state=continuation["state"])
            if (view["model_assessment"]["state"] in {"review_required", "operation_review_required"}
                    and all(r["anchor"][1] - r["anchor"][0] <= 400 and len(r["after"]) <= 8 for r in rows)):
                outputs = [{
                    "id": f"output_{index}",
                    "outcome": contract["instructions"][slice(*item["anchor"])],
                    "completion": "Address the original clause and identify any unresolved evidence.",
                    "required": item["required"],
                    "after": [f"output_{parent + 1}" for parent in item["after"]],
                } for index, item in enumerate(rows, 1)]
                draft = Intake.model_validate({**contract, "interpretation_only": False, "continue_after_interpretation": False, "followup_model": None,
                                               "constraints": [], "deliverables": outputs})
                view["model_assessment"]["proposed_outputs"] = stored_intake(draft)["deliverables"]
        except (KeyError, TypeError, ValueError, RecursionError):
            view["model_assessment"] = {"state": "invalid_interpretation_revise_explicit_outputs"}


def scoped_plan(result, actor, body):
    if (result.get("id"), result.get("workspace_id"), result.get("actor_id"), result.get("execution_authorized")) != (
        str(body.id), str(body.workspace_id), str(actor), False
    ):
        raise HTTPException(502, "Plan review response scope changed")
    for proposal in result.get("proposals", []):
        proposal.pop("compaction_review", None)
        proposal.pop("compaction_action", None)
        if proposal.get("plan"):
            # Keep derived presentation outside the immutable reviewed digest.
            try:
                plan = proposal["plan"]
                notes = []
                if plan.get("compaction"):
                    try:
                        stage = retained_compaction(body.workspace_id, body.id, proposal["intake_version"], plan)
                        proposal["compaction_review"] = stage
                        if "groups" in stage:
                            if stage["method"] == "reviewed_range_groups_v2":
                                notes.append("The split keeps the previously selected ranges. Omitted text stays excluded.")
                            notes.append(f"Proposed split keeps all {stage['source_count']} sources in "
                                         f"{len(stage['groups'])} groups. Largest estimated input "
                                         f"{stage['peak_group_bytes']} bytes before instructions.")
                        else:
                            for span in stage["ranges"]:
                                notes.append(f"Source {span['position']} · proposed excerpt keeps {span['kept']} "
                                             f"characters and omits {span['omitted']}. Review the full source first.")
                    except (KeyError, TypeError, ValueError, AttributeError, IndexError):
                        plan = {**plan, "compaction": None}
                        notes.append("Source measurements unavailable. Request a fresh proposal before revising evidence.")
                proposal["review_notes"] = notes + review_notes(plan)
                if "compaction_review" in proposal:
                    applied = proposal.get("applied_version")
                    if type(applied) is int and applied == proposal["intake_version"] + 1:
                        proposal["review_notes"].insert(0, f"Saved as intake version {applied}. This edit did not start a run.")
                    elif (proposal.get("can_compact") is True and proposal.get("state") == "awaiting_review"
                          and all(item.get("kind") in ("document", "memory") and item.get("state") == "retained_exact_reference"
                                  for item in plan["sources"])):
                        if stage["method"] == "reviewed_range_groups_v2":
                            proposal["compaction_action"] = "Assign current sources and excerpts to the proposed outputs"
                        elif "groups" in stage:
                            proposal["compaction_action"] = "Assign all sources to the proposed outputs"
                        else:
                            proposal["compaction_action"] = "Use all proposed excerpts"
            except (KeyError, TypeError, AttributeError, IndexError):
                proposal["review_notes"] = ["Review details unavailable for this revision."]
    return result


def review_notes(plan):
    notes = []
    for blocker in plan.get("blockers", []):
        if blocker == "review_retained_media_assignments":
            notes.append("Name the retained observation in its assigned output. Fresh media processing needs a separate operation.")
            continue
        if blocker == "local_evidence_group_limit_exceeded":
            notes.append("Use at most six sources per output, including at most four document chunks and two memories.")
            continue
        category = (plan.get("feasibility") or {}).get(blocker, "review_required")
        notes.append(f"{category.replace('_', ' ')} · {blocker.replace('_', ' ')}")
    measurement = plan.get("context_measurement")
    if isinstance(measurement, dict):
        prompt, total = measurement.get("prompt_bytes"), measurement.get("input_bytes")
        scope = measurement.get("scope")
        if (type(total) is int and type(prompt) is int and 0 < prompt <= total
                and measurement.get("limit_bytes") == 2000 and scope in ("root", "coordinator")
                and total == (plan.get("complexity") or {}).get("input_bytes")
                and plan.get("context_digest") and (scope != "coordinator" or total == prompt)):
            evidence = ("Assigned sources are measured separately." if scope == "coordinator" else
                        f"References and formatting add {total - prompt} bytes.")
            room = (f"{2000 - total} bytes remaining" if total <= 2000 else f"{total - 2000} bytes over limit")
            notes.append(f"Local {scope} input · {total} of 2000 bytes · {room}. {evidence}")
    sizes = plan.get("specialist_minimum_bytes")
    assigned = {s.get("assigned_to") for s in plan.get("sources", []) if s.get("assigned_to")}
    overflow = plan.get("specialist_overflow_positions", {})
    if (isinstance(sizes, dict) and isinstance(overflow, dict)
            and sizes.keys() | overflow.keys() == assigned and not sizes.keys() & overflow.keys()
            and 1 <= len(assigned) <= 11
            and all(isinstance(k, str) and re.fullmatch(r"work_([1-9]|10|11)", k)
                    and isinstance(v, list) and all(type(i) is int for i in v)
                    and v == [i for i, s in enumerate(plan["sources"], 1) if s.get("assigned_to") == k]
                    for k, v in overflow.items())
            and all(isinstance(k, str) and re.fullmatch(r"work_([1-9]|10|11)", k)
                    and type(n) is int and 0 < n < 65536 for k, n in sizes.items())):
        for target in sorted(assigned, key=lambda name: int(name[5:])):
            estimates = plan.get("specialist_range_estimates", {})
            if isinstance(estimates, dict) and target in estimates:
                cost = estimates[target]
                if cost is None:
                    notes.append(f"{target} · No smaller prefix edit fits within 2000 bytes. "
                                 "Reassign sources or revise the existing selections.")
                elif type(cost) is int and 0 < cost <= 2000:
                    notes.append(f"{target} · Estimated minimum after the proposed edit is {cost} of 2000 bytes. "
                                 "Request a fresh plan to check the saved ranges.")
            if target in overflow:
                positions = ", ".join(map(str, overflow[target]))
                notes.append(f"{target} · sources {positions} exceed the evidence limit. "
                             "Review a smaller group before running. Exact input size is unavailable.")
                continue
            size = sizes[target]
            advice = ("Review a smaller group before running." if size > 2000 else
                      "Released dependencies still need space.")
            fixed = plan.get("specialist_fixed_bytes")
            if isinstance(fixed, dict) and type(fixed.get(target)) is int and 0 < fixed[target] < size:
                advice = ("Review a smaller group before running." if size > 2000 else
                          f"Longer excerpts can add up to {2000 - size} bytes. Actual releases are checked again.")
                notes.append(f"{target} · at least {size} of 2000 bytes including a minimum of "
                             f"{size - fixed[target]} bytes for dependencies. {advice}")
            elif "specialist_fixed_bytes" not in plan:
                notes.append(f"{target} · at least {size} of 2000 bytes before released inputs. {advice}")
    if plan.get("continue_after_interpretation"):
        notes.append("Original instructions are restored before exact operation measurement. The 2,000-byte prompt limit includes all evidence.")
        if any(route.get("state") == "eligible" for route in plan.get("hosted_routes", [])):
            notes.append("Gemini interpretation requires exact transfer approval. Downstream work waits for verified zero-cost settlement and fresh authorization.")
        notes.append("Interpretation runs first. Review the released interpretation before authorizing work_1 and final synthesis under the same budget.")
    elif plan.get("interpretation_only"):
        notes.append("Interpretation only. This consumes the reviewed request. No task execution is authorized.")
    if plan.get("deterministic"):
        notes.append("Direct Rust sandbox · " + plan["deterministic"]["tool"] + " · no inference or synthesis · five-minute deadline")
    interpretation = plan.get("interpretation")
    if interpretation:
        notes.append("Interpreted intent · " + ", ".join([interpretation["primary"], *interpretation["secondary"]]))
        for item in interpretation["outputs"]:
            if item["formats"]:
                notes.append(item["id"] + " · requested format · " + ", ".join(item["formats"]))
    registry = (plan.get("capabilities") or {}).get("registry") or {}
    if "index" in registry:
        index = registry["index"].get("items")
        notes.append(("Visible index sample" if index["sampled"] else "Visible index scope") +
                     f" · text {index['text']} · attested vector {index['vector']} · hybrid {index['hybrid']} · pending {index['pending']} · query service unconfirmed"
                     if index else "Index coverage unavailable")
    for route in plan.get("routes", []):
        if "workload" not in route:
            continue
        load = route["workload"]
        notes.append(f"{route['model']} · worker {load['state']} · observed {load.get('observed_at', 'unknown')} · "
                     f"free slots {load.get('free_slots') if load.get('free_slots') is not None else 'unknown'} · "
                     f"your assignments running {load.get('own_running', 'unknown')}, pending {load.get('own_pending', 'unknown')}")
    for entry in registry.get("connectors", {}).get("items", []):
        notes.append(f"{entry['id']} · {entry['state']} · {entry.get('capacity', 'unknown')} capacity · no operation granted")
        for item in entry.get("operation_states", []):
            notes.append(f"{entry['id']} · {item['operation']} · {item['state']} · {item['consent']} · "
                         f"{item['agent_grant']} · quota {item['quota']} · no write access".replace("_", " "))
    if registry.get("persistent_agents", {}).get("state") == "synthetic_only":
        notes.append("Saved fixture agents cannot execute live objectives.")
    operations = (plan.get("route_graph") or {}).get("tasks", [])
    if operations:
        from graph_routing import join_estimate

        for task in operations:
            if estimate := join_estimate(task, final=task is operations[-1]):
                notes.append(estimate)
    for task in operations:
        parents = ", ".join(task["after"]) or "root"
        notes.append(f"{task['id']} · {task['action']} · released dependencies {parents}")
        if check := task.get("when"):
            notes.append(f"Optional {task['id']} · {check['node']} {check['field']} {check['op']} "
                         f"{check.get('value', '')} · only the first 240 released characters are compared")
    for node, route in plan.get("specialist_routes", {}).items():
        notes.append(f"{node} · {route['model']} · {route['ceiling']} proposed tokens · separate evidence transfer and exact request consent required")
    for upload in plan.get("media_inputs", []):
        notes.append(f"Measured {upload['mime']} · {upload['size']} bytes · SHA-256 {upload['sha256']} · separate media grant required")
    projection = plan.get("resource_projection")
    if projection and projection["media"]:
        notes.append(f"Media ceilings · {projection['media_output_bytes']} output bytes · {projection['media_cpu_seconds']} CPU seconds · no reservation yet")
        if plan.get("route_graph"):
            try:
                notes.extend(media_overlap_notes(plan["route_graph"], projection["media"]))
            except (ValueError, TypeError, KeyError, IndexError, AttributeError):
                notes.append("Media overlap estimate unavailable for this revision.")
    budget = plan.get("local_token_budget")
    if budget:
        notes.append(f"Shared local ceilings · {budget['input_ceiling']} input · {budget['output_ceiling']} output tokens")
    complexity = plan.get("complexity") or {}
    if "dependency_depth" in complexity:
        notes.append(f"Dependency depth {complexity['dependency_depth']} · {complexity.get('source_count', 0)} source references")
    if plan.get("local_graph") and plan.get("local_policy"):
        from local_agent import LocalGraph
        try:
            graph = LocalGraph.model_validate(plan["local_graph"])
            waves = list(specialist_waves(graph))
            limit = plan["local_policy"]["parallelism"]
            notes.append(f"Local team · up to {limit} simultaneous specialists · "
                         f"{plan['local_policy']['support_tokens']} shared support tokens. "
                         "Capacity is checked again at launch.")
            for index, wave in enumerate(waves, 1):
                notes.append(f"Dependency level {index} · {', '.join(wave)}")
        except ValueError:
            notes.append("Local dependency schedule unavailable for this revision.")
    for worker in (plan.get("local_graph") or {}).get("tasks", []):
        covers = [task["id"] for task in plan["tasks"] if task.get("assignment") == worker["id"]]
        notes.append(f"{worker['id']} · {worker['role']} · {', '.join(covers) or worker['objective']}")
    for item in plan.get("obligations", []):
        scope = "Required" if item["required"] else "Optional"
        evidence = " · evidence requested" if item.get("evidence_required") else ""
        notes.append(f"{scope} · {item['id']} · {', '.join(item['intents'])}{evidence}")
    if staged := (plan.get("compaction") or {}).get("groups"):
        notes.append("Alternative local evidence groups require a new revision. Keep every original source and instruction.")
        destinations = {f"work_{index}": item["id"] for index, item in enumerate(plan.get("requirements", []))
                        if index and item.get("required")}
        for group in staged:
            target = group["assigned_to"]
            if target not in destinations:
                notes.append("Review required local outputs before assigning these sources.")
                continue
            output = destinations[target]
            notes.append(f"Assign source positions {group['positions']} to {output} ({target}). "
                         "Review the revised plan before running it.")
    for source in plan.get("sources", []):
        if source.get("assigned_to"):
            notes.append(f"{source['assigned_to']} only · {source['id']} · revision {source['version']} · exact input review before execution")
        if source.get("kind") in EXTRACTION_KINDS:
            notes.append("Retained extraction only. Video observations are sampled. No new source processing or hosted transfer.")
        if source.get("retrieval"):
            provenance = source["retrieval"]
            if provenance.get("receipt_id"):
                notes.append(f"Retrieval receipt {provenance['receipt_id']} · {source.get('assigned_to') or 'reviewed root context'}")
            notes.append(f"{provenance['method']} citation · revision {source['version']} · chunk {source['ordinal']} · verify against current document")
        if source.get("excerpt"):
            notes.append(f"Reviewed selection · {source['id']} · {source['excerpt']['start']} to {source['excerpt']['end']} exclusive · all other characters omitted")
        elif (plan.get("compaction") or {}).get("method") == "utf8_prefix_review_v1" and source.get("suggestion"):
            import json
            notes.append(f"Optional revision for {source['id']} chunk {source.get('ordinal')} · add excerpt " +
                         json.dumps(source["suggestion"]) + f" · full length {source['characters']}. Review omitted evidence before accepting.")
        notes.append(f"{source['kind']} · {source['id']} · {source['state'].replace('_', ' ')}")
    for route in plan.get("hosted_routes", []):
        ceiling = route.get("reserved_token_ceiling")
        notes.append(f"Gemini · {route['model']} · {route['state']} · {route['reason']}" +
                     (f" · proposed ceiling {ceiling} tokens" if ceiling is not None else ""))
    if plan.get("hosted_routes"):
        notes.append("Hosted transfer and execution each require confirmation. No capacity reserved by this plan.")
    if plan.get("route_graph"):
        notes.append("Each downstream operation requires independent authorization.")
    return notes


def tool_run_blocker(intake: Intake) -> str | None:
    """Static requirements for a self-contained team_run, never a tool grant."""
    from tool_registry import CAPABILITIES

    if intake.interpretation_only or intake.continue_after_interpretation:
        return "Review the interpretation before choosing any tools."
    if not intake.deliverables:
        return "Check local model fit for text, or specify the tools and inputs for a tool run."
    if (intake.sources or intake.constraints or intake.exclusions or intake.missing_inputs
            or intake.models or intake.conversation_anchor or any(d.hosted_model for d in intake.deliverables)):
        return "Use plan review to include sources, model choices, clarifications or constraints."
    required = [d for d in intake.deliverables if d.required]
    if not required or any(not isinstance(d.operation, ToolOutput) or d.when
                           or not CAPABILITIES[d.operation.tool].agent_grant for d in required):
        return "A tool run needs an explicit supported sandbox operation for every required output."
    if intake.deadline and intake.deadline <= datetime.now(timezone.utc):
        return "The objective deadline has passed."
    if intake.ceilings.cpu_millis is not None:
        return "This sandbox cannot reserve a per-objective CPU time limit."
    # Each hashed JSONB body, including the synthesis, is bounded by the
    # artifact ledger. Do not promise a smaller budget based on an estimate.
    limit = intake.ceilings.artifact_bytes
    if limit is not None and limit < (len(intake.deliverables) + 1) * 8192:
        return "The artifact limit cannot cover every step and the final summary."
    return None


def clarification_chain(row):
    """Reconstruct the receipt chain retained by objective_intake, newest first."""
    history = row.get("intake_history", [])
    if not isinstance(history, list) or len(history) > 6:
        raise ValueError("Invalid revision count")
    result = []
    version = 1
    seen = set()
    prior_scope = None
    prior_questions = {}
    origins = {}
    for revision, snapshot in enumerate([*history, row]):
        contract = Intake.model_validate(snapshot["intake"])
        questions = {q.id: q.question for q in contract.missing_inputs}
        receipts = snapshot.get("clarifications", [])
        if not isinstance(receipts, list) or len(receipts) > 8:
            raise ValueError("Invalid clarification count")
        # Migration 07700 carries matching answers on a deadline or question
        # edit. The receipt stays on its original revision and is never copied.
        prior_origins = origins
        scope = {k: v for k, v in snapshot["intake"].items() if k not in ("deadline", "missing_inputs")}
        origins = {key: event for key, event in prior_origins.items()
                   if scope == prior_scope and prior_questions[key] == questions.get(key)
                   and key not in ("source_evidence", "objective_conflict")}
        prior_scope, prior_questions = scope, questions
        for receipt in receipts:
            command = Clarify.model_validate({
                "operation": "clarify", "workspace_id": row["workspace_id"], "id": row["id"],
                "version": receipt["previous_version"], "request_id": receipt["request_id"],
                "answers": receipt["answers"],
            })
            if (command.version != version or command.request_id in seen
                    or not command.answers.keys() <= questions.keys() or origins.keys() & command.answers.keys()
                    or any(not text.strip() for text in command.answers.values())):
                raise ValueError("Inconsistent clarification receipt")
            seen.add(command.request_id)
            if datetime.fromisoformat(receipt["received_at"]).utcoffset() is None:
                raise ValueError("Missing clarification timestamp")
            result.append({"revision_index": revision, "request_id": str(command.request_id), "previous_version": version,
                           "version": version + 1, "created_at": receipt["received_at"],
                           "answers": command.answers, "questions": {k: questions[k] for k in command.answers},
                           "current": snapshot is row})
            origins.update(dict.fromkeys(command.answers, result[-1]))
            version += 1
        expected = snapshot["version" if snapshot is row else "previous_version"]
        answered = {key: event["answers"][key] for key, event in origins.items()}
        if type(expected) is not int or expected != version or (snapshot is row and answered != row.get("answers", {})):
            raise ValueError("Incomplete clarification history")
        version += 1
    for event in result:
        event["active_keys"] = [key for key in event["answers"] if origins.get(key) is event]
    return result[::-1], prior_origins


def answer_history(row, intake):
    """Show only reconstructed receipts. An answer can survive a later revision."""
    if not row.get("intake") or row.get("state") not in {
        "ready_for_planning", "clarification_required", "admitted"
    }:
        return {}
    if not (row.get("answers") or row.get("clarifications") or row.get("intake_history")):
        return {}
    try:
        events, prior_origins = clarification_chain(row)
    except (ValueError, KeyError, TypeError, AttributeError, IndexError):
        return {"answer_history_notice": "Saved answer history could not be verified."}
    view = {"answer_history": [
        {"version": event["version"], "question": event["questions"][key],
         "answer": answer, "active": key in event["active_keys"]}
        for event in events for key, answer in event["answers"].items()
    ]} if events else {}
    suggestions = previous_answers(row, intake, prior_origins)
    if suggestions:
        view["previous_answers"] = suggestions
    return view


def previous_answers(row, intake, prior_origins):
    """Suggest only matching questions from the immediately preceding local contract."""
    if (row.get("state") != "clarification_required" or row.get("execution")
            or intake.privacy != "local_only" or not row.get("intake_history")):
        return {}
    try:
        if type(row["version"]) is not int or not 1 < row["version"] < 15:
            return {}
        prior = row["intake_history"][-1]
        old = Intake.model_validate(prior["intake"])
        # Assignment-only revisions preserve the source identity, but answers
        # must still be explicitly selected and saved against the new version.
        ignore = {"missing_inputs": True, "deadline": True, "ceilings": True,
                  "sources": {"__all__": {"assigned_to"}}}
        if old.model_dump(exclude=ignore) != intake.model_dump(exclude=ignore):
            return {}
        pending = {q.id: q.question for q in intake.missing_inputs
                   if q.id not in {"source_evidence", "objective_conflict"} and q.id not in row["answers"]}
        return {key: {"version": event["version"], "answer": event["answers"][key]}
                for key, event in prior_origins.items() if pending.get(key) == event["questions"][key]}
    except (ValueError, KeyError, TypeError, AttributeError, IndexError):
        # Never hide a successful revision if old receipts cannot be replayed.
        return {}


def project(row, *, actor, workspace, objective_id):
    if (row.get("actor_id"), row.get("workspace_id"), row.get("id")) != (
        str(actor), str(workspace), str(objective_id)
    ):
        raise HTTPException(502, "Objective response scope changed")
    row = {k: v for k, v in row.items() if k not in ("sandbox_output", "sandbox_notice", "synthesis_output", "synthesis_notice",
                                                        "studio_copy", "studio_notice", "summary_revision", "citation_review",
                                                        "reference_copy", "reference_copy_notice",
                                                        "answer_history", "answer_history_notice", "previous_answers")}
    raw = row.get("intake")
    if raw is None:
        return row
    try:
        intake = Intake.model_validate(raw)
    except ValueError:
        raise HTTPException(502, "Stored objective contract unavailable") from None
    assessment = assess_objective(intake.instructions)
    history = row.get("intake_history", [])
    editable = (row.get("state") in ("ready_for_planning", "clarification_required")
                and not row.get("execution") and type(row.get("version")) is int and 1 <= row["version"] < 15
                and isinstance(history, list) and len(history) < 6)
    targets = evidence_targets(intake, objective_id) if editable else {}
    summary = (summary_revision(intake, objective_id)
               if editable and row["state"] == "ready_for_planning" and not row.get("answers") else None)
    review = {
        "targets": [{"id": key, "label": value} for key, value in targets.items()],
        "sources": [{"label": ("Sampled " if s.kind == "video_extraction" else "") + f"{s.kind} · {s.id}" + (f" · chunk {s.ordinal}" if s.ordinal is not None else "")
                     + f" · {s.digest[:12]}", "selected": s.assigned_to or ""} for s in intake.sources],
    } if targets else None
    return {**row, **answer_history(row, intake), "assessment": asdict(assessment),
            **({"evidence_review": review} if review else {}),
            **({"summary_revision": summary} if summary else {}),
            "tool_run_blocker": tool_run_blocker(intake),
            "can_continue_interpretation": not intake.exclusions,
            "can_interpret": bool(not intake.interpretation_only and not intake.constraints
                                  and not any(s.assigned_to for s in intake.sources)
                                  and all(s.kind in {"document", "memory", "artifact", "conversation_turn", "released_evidence", *EXTRACTION_KINDS} for s in intake.sources)
                                  and not intake.missing_inputs and not intake.deliverables
                                  and interpretation_constraint(intake.instructions)), "execution_authorized": False,
            "source_authorization": "review_required" if intake.sources else "not_requested"}


class ObjectiveRecord(Strict):
    """Lightweight retained-objective projection for autonomous execution consumers.

    Carries only the fields the autonomous executor and AAI pipeline require so
    they can read an authoritative objective without re-validating the full
    intake contract. ``objective_text`` is the retained ``intake.instructions``.
    """

    id: str
    workspace_id: str
    actor_id: str
    version: int = Field(default=1, ge=1)
    objective_text: str = ""
    state: str | None = None
    intake: dict | None = None


async def read_objective(upstream, headers, actor, workspace_id, objective_id) -> ObjectiveRecord | None:
    """Read a retained objective through the authoritative intake RPC.

    Returns ``None`` when the objective does not exist or carries no retained
    identity in the caller's response. Raises :class:`HTTPException` when the
    returned row is scoped to a different actor/workspace or the stored
    contract cannot be read. This is the operational read path used by the
    autonomous executor and AAI pipeline; it never fabricates an objective.
    """
    scope = {"p_workspace": str(workspace_id), "p_id": str(objective_id)}
    params = {**scope, "p_operation": "read", "p_data": None, "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    if not isinstance(row, dict) or row.get("id") is None:
        return None
    if (row.get("actor_id"), row.get("workspace_id"), str(row.get("id"))) != (
            str(actor), str(workspace_id), str(objective_id)):
        raise HTTPException(502, "Objective response scope changed")
    intake_raw = row.get("intake")
    objective_text = ""
    if isinstance(intake_raw, dict):
        instructions = intake_raw.get("instructions")
        if isinstance(instructions, str):
            objective_text = instructions
    state = row.get("state")
    version = row.get("version")
    if type(version) is not int or version < 1 or "cancelled_at" not in row:
        raise HTTPException(502, "Invalid objective revision")
    if row["cancelled_at"] is not None:
        return None
    return ObjectiveRecord(
        id=str(row["id"]),
        workspace_id=str(row.get("workspace_id") or workspace_id),
        actor_id=str(row.get("actor_id") or actor),
        version=version,
        objective_text=objective_text,
        state=state if isinstance(state, str) else None,
        intake=intake_raw if isinstance(intake_raw, dict) else None,
    )


def stored_intake(intake: Intake):
    if not assigned_evidence_fits(intake.sources):
        raise HTTPException(400, "Use at most six sources per output, including at most four chunks and two memories")
    data = intake.model_dump(mode="json")
    if intake.conversation_anchor is None:
        data.pop("conversation_anchor", None)
    if intake.followup_model is None:
        data.pop("followup_model", None)
    if not intake.continue_after_interpretation:
        data.pop("continue_after_interpretation", None)
    if intake.continue_after_interpretation:
        instruction = interpretation_constraint(intake.instructions)
        work = [{"id": "interpret", "outcome": "Interpret the objective only", "completion": "Return the constrained JSON.",
                 "required": True, "after": []},
                {"id": "execute", "outcome": followup_reference(intake.instructions), "completion": "Address every required clause.",
                 "required": True, "after": ["interpret"]}]
        if intake.followup_model:
            work[1]["hosted_model"] = intake.followup_model
        if (not intake.interpretation_only or not instruction or len(instruction) > 400
                or intake.exclusions
                or any(s.kind not in {"document", "memory", "artifact", "conversation_turn", "released_evidence", *EXTRACTION_KINDS} for s in intake.sources)
                or intake.missing_inputs or data["deliverables"] not in ([], work)
                or intake.constraints not in ([], [instruction])):
            raise HTTPException(409, "Use supported local text evidence for reviewed continuation")
        data.update(deliverables=work, constraints=[instruction])
    elif intake.interpretation_only:
        instruction = interpretation_constraint(intake.instructions)
        if (not instruction or len(instruction) > 400
                or any(s.kind not in {"document", "memory", "artifact", "conversation_turn", "released_evidence", *EXTRACTION_KINDS} for s in intake.sources)
                or intake.deliverables or intake.missing_inputs
                or intake.constraints not in ([], [instruction])):
            raise HTTPException(409, "Assessment requires compound instructions and supported retained text evidence")
        data["constraints"] = [instruction]
    else:
        data.pop("interpretation_only", None)
    data["sources"] = [source.model_dump(mode="json", exclude_none=True) for source in intake.sources]
    if intake.deadline:
        data["deadline"] = intake.deadline.astimezone(timezone.utc).isoformat()
    # A reference explicitly supplied by the intake resolves this question.
    # Quoted attachments in external context are never admitted by this check.
    from objective_assessment import GENERATED_QUESTIONS, revision_questions

    missing = [item for item in data["missing_inputs"]
               if item["id"] not in {"source_evidence", "objective_conflict"}
               and GENERATED_QUESTIONS.get(item["id"]) != item["question"]]
    gaps = missing_objective_details(intake.instructions, has_sources=bool(intake.sources),
                                     has_outputs=bool(intake.deliverables))
    missing.extend({"id": key, "question": question} for key, question in gaps.items()
                   if not any(item["id"] == key for item in missing))
    missing.extend({"id": key, "question": value} for key, value in revision_questions(intake).items())
    if len(missing) > 8:
        raise HTTPException(400, "The objective has more than eight missing inputs. Revise its constraints or source requirements.")
    data["missing_inputs"] = missing
    return data


async def attach_shortlist(view, upstream, headers, body, actor, turns):
    """Keep legacy attachment choices usable before the review migration is installed."""
    import json
    if (view.get("execution") or view["version"] >= 15 or len(view.get("intake_history") or []) >= 6):
        return
    try:
        command = RetrieveCandidates(operation="retrieve_candidates", workspace_id=body.workspace_id, id=body.id,
                                     version=view["version"], request_id=uuid4())
        async with asyncio.timeout(3):
            result = await review_candidates(upstream, headers, actor, command)
        anchor = view["intake"]["conversation_anchor"]
        if result["anchor_turn_id"] != anchor:
            raise ValueError("Conversation changed")
        selected = {item["candidate_turn_id"]: item for item in result["selected_candidates"]}
        attached = {s["id"] for s in view["intake"].get("sources", []) if s["kind"] == "conversation_turn"}
        options = []
        for key, item in selected.items():
            current = item["available"] and turns.get(key, {}).get("reference") == item["reference"]
            label = "Remove from shortlist" if current else "Remove unavailable answer"
            options.append({"label": f"{label} · {key}", "anchor": anchor, "turn": key,
                            "selection": item["candidate_id"], "digest": item["reference"]["digest"]})
        if result["can_select"]:
            for key, item in turns.items():
                if key not in selected and key not in attached:
                    options.append({"label": f"Shortlist answer · {item['created_at']} · {key}",
                                    "anchor": anchor, "turn": key, "digest": item["reference"]["digest"]})
        else:
            view["shortlist_notice"] = "Selection limit reached. You can still withdraw selections or attach answers."
        view["shortlist_options"] = options
        if selected and all(s["available"] and turns.get(k, {}).get("reference") == s["reference"]
                            for k, s in selected.items()):
            additions = [s["reference"] for k, s in selected.items() if k not in attached]
            if additions:
                draft = {**view["intake"], "sources": [*view["intake"].get("sources", []), *additions]}
                try:
                    reviewed = stored_intake(Intake.model_validate(draft))
                    view["shortlist_revision"] = json.dumps(reviewed, ensure_ascii=False, separators=(",", ":"))
                except (ValueError, HTTPException):
                    view["shortlist_notice"] = "Review the source limit and objective contract before attaching the shortlist."
    except (TimeoutError, httpx.HTTPError, HTTPException, KeyError, TypeError, ValueError):
        view["shortlist_notice"] = "Shortlist unavailable. Read the objective again before changing selections."


async def attach_reference_choices(view, upstream, headers, body, actor):
    """Optional discovery. Failure must not hide an already committed revision."""
    import json
    selected = view["intake"].get("sources", [])
    if len(selected) >= 12 or any(s.get("assigned_to") for s in selected):
        # A coordinator attachment cannot be mixed with node-scoped inputs.
        return
    try:
        async with asyncio.timeout(3):
            catalog = await rpc(upstream, headers, "objective_source_options", {
                "p_workspace": str(body.workspace_id)}, dict)
        if (catalog["actor_id"], catalog["workspace_id"]) != (str(actor), str(body.workspace_id)):
            raise ValueError("Wrong source scope")
        choices = []
        if view["intake"].get("conversation_anchor"):
            turns = await turn_choices(upstream, headers, actor, body.workspace_id, body.id,
                                       view["version"], view["intake"]["conversation_anchor"])
            await attach_shortlist(view, upstream, headers, body, actor, turns)
            for item in turns.values():
                ref = item["reference"]
                if not any(s["id"] == ref["id"] for s in selected):
                    choices.append({"label": f"Attach released answer · {item['created_at']} · {ref['id']}",
                                    "reference": json.dumps(ref, separators=(",", ":"))})
            if not turns:
                view["reference_notice"] = "No eligible retained answers at this turn. Review the selected turn or supply evidence."
        elif any(q["id"] == "source_evidence" for q in view["intake"].get("missing_inputs", [])):
            view["reference_notice"] = "For earlier chat answers, set conversation_anchor to the retained Gemini turn ID in the objective revision."
        for source in catalog["sources"]:
            if source["kind"] == "artifact" and not any(s["id"] == source["id"] for s in selected):
                ref = SourceReference.model_validate(source).model_dump(mode="json", exclude_none=True)
                choices.append({"label": f"Attach workspace artifact · revision {ref['version']} · {ref['id']}",
                                "reference": json.dumps(ref, separators=(",", ":"))})
        for source in catalog["sources"]:
            if source["kind"] not in EXTRACTION_KINDS or any(s["id"] == source["id"] for s in selected):
                continue
            ref = SourceReference.model_validate(source).model_dump(mode="json", exclude_none=True)
            name = ref["kind"].replace("_", " ")
            prefix = "sampled " if ref["kind"] == "video_extraction" else ""
            choices.append({"label": f"Attach {prefix}{name} · {ref['id']} · {ref['digest'][:12]}",
                            "reference": json.dumps(ref, separators=(",", ":"))})
        view["reference_choices"] = choices[:52]
    except (TimeoutError, httpx.HTTPError, HTTPException, KeyError, TypeError, ValueError):
        view["reference_notice"] = "Source discovery unavailable. Read the saved objective again."


async def choose_release_note(upstream, headers, actor, body):
    if not body.confirmed or body.selected != (body.choice_version % 2 == 0):
        raise HTTPException(400, "Confirm the current local context change")
    result = await rpc(upstream, headers, "choose_objective_note", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_version": body.version,
        "p_request": str(body.request_id), "p_replay": str(body.replay_id), "p_anchor": body.anchor,
        "p_digest": body.released_digest, "p_revision": body.choice_version,
        "p_selected": body.selected, "p_confirmed": body.confirmed,
    }, dict)
    receipt = {
        "id": str(body.id), "workspace_id": str(body.workspace_id), "actor_id": str(actor),
        "intake_version": body.version, "anchor": body.anchor, "released_digest": body.released_digest,
        "request_id": str(body.request_id), "replay_id": str(body.replay_id),
        "choice_version": body.choice_version + 1, "selected": body.selected,
        "execution_authorized": False, "released_preserved": True,
    }
    if any(type(result.get(k)) is not type(value) or result.get(k) != value for k, value in receipt.items()):
        raise HTTPException(502, "Read the objective to confirm the saved context")
    return receipt


async def release_clarifications(upstream, headers, actor, body, view=None):
    """SQL rechecks the released root and current ungranted graph node in one transaction."""
    saving = isinstance(body, ClarifyReleased)
    version = body.version if saving else view["version"]
    if saving and any(not text.strip() or len(text.encode()) > 400 for text in body.answers.values()):
        raise HTTPException(400, "Enter an answer of at most 400 UTF-8 bytes")
    result = await rpc(upstream, headers, "objective_release_clarifications", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_version": version,
        "p_request": str(body.request_id) if saving else None, "p_anchor": body.anchor if saving else None,
        "p_digest": body.released_digest if saving else None, "p_answers": body.answers if saving else None,
    }, dict)
    try:
        if ((result["actor_id"], result["workspace_id"], result["id"], result["intake_version"]) !=
                (str(actor), str(body.workspace_id), str(body.id), version)
                or type(result["intake_version"]) is not int or result["execution_authorized"] is not False
                or result["released_preserved"] is not True or not re.fullmatch("[a-f0-9]{64}", result["released_digest"])
                or str(UUID(result["proposal_id"])) != result["proposal_id"]):
            raise ValueError
        if saving:
            if ((result["request_id"], result["anchor"], result["released_digest"]) !=
                    (str(body.request_id), body.anchor, body.released_digest)
                    or str(UUID(result["replay_id"])) != result["replay_id"]):
                raise ValueError
            return {"id": str(body.id), "workspace_id": str(body.workspace_id), "actor_id": str(actor),
                    "state": "clarified", "replay_id": result["replay_id"], "anchor": body.anchor,
                    "released_preserved": True, "execution_authorized": False}
        if result["proposal_id"] != view["execution"]["proposal_id"]:
            raise ValueError
        items = Intake.model_validate(view["intake"]).deliverables
        notes = {}
        for saved, rows in ((False, result["questions"]), (True, result["saved"])):
            if not isinstance(rows, list) or len(rows) > 11:
                raise ValueError
            for row in rows:
                label = row["anchor"]
                if label in notes or not re.fullmatch("work_([1-9]|10|11)", label):
                    raise ValueError
                item = items[int(label[5:])]
                key = "optional_" + item.id
                if item.required:
                    raise ValueError
                answer = ""
                if saved:
                    answer = row["answers"][key]
                    if (set(row["answers"]) != {key} or not isinstance(answer, str)
                            or not answer.strip() or len(answer.encode()) > 400):
                        raise ValueError
                elif row["key"] != key or row["outcome"] != item.outcome:
                    raise ValueError
                notes[label] = {"anchor": label, "key": key, "outcome": item.outcome,
                                "answer": answer, "digest": result["released_digest"]}
                if saved and "choice_version" in row:
                    revision = row["choice_version"]
                    if (type(revision) is not int or not 0 <= revision <= 8
                            or row["selected"] is not bool(revision % 2) or type(row["editable"]) is not bool
                            or str(UUID(row["replay_id"])) != row["replay_id"]
                            or row["editable"] and (revision == 8 or item.hosted_model or item.operation)):
                        raise ValueError
                    notes[label].update(selected=row["selected"], editable=row["editable"],
                                        choice_version=revision, replay_id=row["replay_id"])
        return list(notes.values())
    except (ValueError, TypeError, KeyError, IndexError, AttributeError):
        raise HTTPException(502, "Review the current released objective again") from None


async def detect_candidate_ambiguity(upstream, headers, actor, workspace, body):
    intake = await candidate_scope(upstream, headers, actor, body)
    ambiguity = []
    # Check for vague references in instructions.
    vague_patterns = [
        r"\b(this|that|the previous|the earlier|the current|the latest|my previous|the one)\b",
        r"\b(option|answer|result|response|one)\b.*\b(above|below|before|after|earlier)\b",
    ]
    for pattern in vague_patterns:
        for match in re.finditer(pattern, intake.instructions, re.I):
            ambiguity.append({
                "type": "vague_reference",
                "text": match.group(0),
                "position": match.start(),
                "suggestion": "Specify the exact candidate turn or anchor reference.",
            })
    # Check for ambiguous conversation anchor.
    if not intake.conversation_anchor:
        ambiguity.append({
            "type": "missing_anchor",
            "text": "No conversation anchor set",
            "suggestion": "Set conversation_anchor to a retained turn ID.",
        })
    # Check for duplicate candidate references.
    candidate_ids = [str(cid) for cid in body.candidate_ids] if body.candidate_ids else []
    if len(candidate_ids) != len(set(candidate_ids)):
        ambiguity.append({
            "type": "duplicate_reference",
            "text": "Duplicate candidate references detected",
            "suggestion": "Provide unique candidate turn IDs.",
        })
    return {
        "id": str(body.id), "workspace_id": str(workspace), "actor_id": str(actor),
        "ambiguous": len(ambiguity) > 0,
        "ambiguity_items": ambiguity,
        "execution_authorized": False,
    }


async def get_clarification_history(upstream, headers, actor, workspace, body):
    """Return durable intake answer receipts, without claiming candidate or release events."""
    row = await rpc(upstream, headers, "objective_intake", {
        "p_workspace": str(workspace), "p_id": str(body.id), "p_operation": "read",
        "p_data": None, "p_request": None, "p_version": None,
    }, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.id)
    if (type(view.get("version")) is not int or view["version"] != body.version
            or not view.get("intake") or view.get("state") not in ("ready_for_planning", "clarification_required", "admitted")):
        raise HTTPException(409, "Read the current objective before reviewing answers")
    try:
        history, _ = clarification_chain(row)
    except (ValueError, KeyError, TypeError, AttributeError, IndexError):
        raise HTTPException(502, "Clarification receipts unavailable") from None
    return {"id": str(body.id), "workspace_id": str(workspace), "actor_id": str(actor),
            "intake_version": body.version, "history_scope": "intake_answers",
            "clarification_history": history, "history_count": len(history), "execution_authorized": False}


async def record_project_genealogy(upstream, headers, actor, workspace, objective_id, ancestor_objective, relationship):
    """Record project genealogy linking an objective to its ancestor.

    Observable history only; does not grant execution authority.
    """
    if not ancestor_objective or relationship not in {"follow_up", "revision", "continuation", "branch", "synthesis"}:
        return {"recorded": False}
    try:
        result = await rpc(upstream, headers, "record_objective_project_genealogy", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_ancestor": str(ancestor_objective),
            "p_relationship": relationship,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


async def bind_query_receipt(upstream, headers, actor, workspace, objective_id, intake_version, receipt):
    """Bind a durable query receipt to an objective without granting execution.

    Retrieval evidence is recorded independently of any inference grant.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_query_receipt", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_method": receipt.get("method", "text"),
            "p_query_digest": receipt.get("query_digest", ""),
            "p_collection": receipt.get("collection"),
            "p_embedding_version": receipt.get("embedding_version"),
            "p_model_revision": receipt.get("model_revision"),
            "p_request_digest": receipt.get("request_digest"),
            "p_vectors_digest": receipt.get("vectors_digest"),
            "p_receipt_id": receipt.get("receipt_id"),
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"bound": False}
    return {"bound": True}


async def record_staged_storage(upstream, headers, actor, workspace, objective_id, intake_version, staged_bytes, source_kind, source_id, digest):
    """Record staged storage bytes attributed to an objective root.

    Observable history only; does not grant execution or storage authority.
    """
    if staged_bytes < 0:
        raise HTTPException(409, "Staged bytes cannot be negative")
    try:
        result = await rpc(upstream, headers, "record_objective_staged_storage", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_staged_bytes": staged_bytes,
            "p_source_kind": source_kind, "p_source_id": str(source_id),
            "p_digest": digest,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"attributed": False}
    return {"attributed": True}


async def record_compaction_stage(upstream, headers, actor, workspace, objective_id, intake_version, stage_index, method, groups, omitted, alternatives, requires_revision):
    """Record a multi-stage compaction group for bounded source alternatives.

    Observable history only; does not grant execution authority.
    """
    try:
        result = await rpc(upstream, headers, "record_objective_compaction_stage", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(objective_id), "p_intake_version": intake_version,
            "p_stage_index": stage_index, "p_method": method,
            "p_groups": groups, "p_omitted": omitted, "p_alternatives": alternatives,
            "p_requires_revision": requires_revision,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": False}
    return {"recorded": True}


def install_objective_intake(app, credentials, authenticated_user, client):
    @app.post("/v1/intelligence/objectives")
    async def objective_intake(request: Request, response: Response, authorization: Bearer = None):
        response.headers["Cache-Control"] = "no-store"
        origin, headers = credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404, "Private objective intake unavailable")
        raw = await read_json_body(request, 32768)
        try:
            body = OBJECTIVE_COMMAND.validate_json(checked_command(raw))
            if isinstance(body, SaveToolDraft):
                body = body.submission()
        except (ValueError, TimeoutError):
            raise HTTPException(400, "Invalid objective command") from None
        try:
            async with asyncio.timeout(70 if isinstance(body, SourceOptions) and body.discovery else 20), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                if isinstance(body, RecentObjectives):
                    arguments = {"p_workspace": str(body.workspace_id)}
                    if body.before:
                        arguments["p_before"] = str(body.before)
                    index = await rpc(upstream, headers, "recent_objective_intakes", arguments, RecentIndex)
                    keys = [(item.created_at, item.id) for item in index.items]
                    if (index.workspace_id != body.workspace_id or index.actor_id != actor
                            or any(item.created_at.tzinfo is None or item.id == body.before for item in index.items)
                            or keys != sorted(keys, reverse=True)
                            or len({item.id for item in index.items}) != len(index.items)):
                        raise HTTPException(502, "Objective index scope changed")
                    return {**index.model_dump(mode="json"), "id": str(body.id), "execution_authorized": False}
                if isinstance(body, SourceOptions):
                    if body.discovery:
                        try:
                            return await retrieve_candidates(upstream, headers, actor, body)
                        except (ValueError, KeyError, TypeError):
                            raise HTTPException(409, "Authorized retrieval or exact citation unavailable") from None
                    catalog = await rpc(upstream, headers, "objective_source_options", {"p_workspace": str(body.workspace_id)}, dict)
                    if (catalog.get("workspace_id"), catalog.get("actor_id")) != (str(body.workspace_id), str(actor)):
                        raise HTTPException(502, "Source catalog scope changed")
                    return {**catalog, "id": str(body.id), "execution_authorized": False}
                if isinstance(body, ReviewTools):
                    return await tool_controls(upstream, headers, actor, body)
                if isinstance(body, ApplyCompaction):
                    return await apply_compaction(upstream, headers, actor, body)
                if isinstance(body, Launch):
                    return await finalize_direct_route(upstream, headers, actor, body, Intake)
                if isinstance(body, ChooseReleaseNote):
                    return await choose_release_note(upstream, headers, actor, body)
                if isinstance(body, ClarifyReleased):
                    return await release_clarifications(upstream, headers, actor, body)
                if isinstance(body, (DiscoverCandidates, RankCandidates, PreviewCandidate, CompareCandidates)):
                    return await read_candidates(upstream, headers, actor, body)
                if isinstance(body, (ClarifyCandidate, RetrieveCandidates, CorrectCandidate, InvalidateCandidate, ReplanCandidate)):
                    return await review_candidates(upstream, headers, actor, body)
                if isinstance(body, DetectAmbiguity):
                    return await detect_candidate_ambiguity(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, GetClarificationHistory):
                    return await get_clarification_history(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, (PlanHistory, Propose)):
                    return await planning_command(upstream, headers, actor, body)
                if isinstance(body, SaveAnswer) and (actor != body.actor_id or not body.confirmed):
                    raise HTTPException(409, "Confirm the private copy under the reviewing account")
                data = None
                request_id = None
                version = None
                if isinstance(body, (Submit, Revise)):
                    for source in body.intake.sources:
                        if source.retrieval and (not isinstance(body, Revise) or source.retrieval.objective_id != body.id
                                                or source.retrieval.intake_version > body.version):
                            raise HTTPException(409, "Retrieval belongs to a different objective or revision")
                    data = stored_intake(body.intake)
                    if isinstance(body, Revise):
                        request_id = str(body.request_id)
                        version = body.version
                elif isinstance(body, Clarify):
                    data = body.answers
                    request_id = str(body.request_id)
                    version = body.version
                row = await rpc(upstream, headers, "objective_intake", {
                    "p_workspace": str(body.workspace_id), "p_id": str(body.id),
                    "p_operation": "read" if isinstance(body, SaveAnswer) else body.operation, "p_data": data,
                    "p_request": request_id, "p_version": version,
                }, dict)
                view = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
                if (body.operation == "read" and view.get("state") == "admitted"
                        and isinstance(view.get("execution"), dict)
                        and view["execution"].get("graph_open") is True and view["execution"].get("state") == "succeeded"
                        and any(not d.get("required", True) for d in (view.get("intake") or {}).get("deliverables", []))):
                    try:
                        async with asyncio.timeout(3):
                            view["release_notes"] = await release_clarifications(upstream, headers, actor, body, view)
                    except (HTTPException, TimeoutError, httpx.HTTPError):
                        view["release_notice"] = "No current optional release review could be confirmed."
                if body.operation == "read" or isinstance(body, SaveAnswer):
                    from objective_studio import restore_copies, reviewed_copy, retain_copy

                    await attach_sandbox_output(view, upstream, headers, body, actor)
                    await attach_synthesis(view, upstream, headers, body, actor)
                    offers = []
                    document = reviewed_copy(view, references=body.operation == "save_referenced_answer", offers=offers)
                    if isinstance(body, SaveAnswer):
                        await retain_copy(upstream, headers, actor, view, body, document)
                    await restore_copies(upstream, headers, actor, offers)
                    if isinstance(body, SaveAnswer):
                        return view
                await attach_assessment(view, upstream, headers, body)
                if view.get("intake") and view["state"] in ("ready_for_planning", "clarification_required"):
                    await attach_reference_choices(view, upstream, headers, body, actor)
                return view
        except (TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Objective service unavailable. Read the objective before resubmitting.") from None
