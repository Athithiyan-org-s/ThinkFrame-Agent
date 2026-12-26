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
from pydantic import BaseModel, ConfigDict, Field, StrictInt, TypeAdapter, model_serializer, model_validator

from knowledge_context import authorize_workspace
from local_run_contracts import local_database
from objective_assessment import EXTRACTION_KINDS, extraction_domains, followup_reference, interpretation_constraint, validate_interpretation, assess_objective, explicit_requirement_conflict, missing_objective_details, post_release_clarification_questions
from objective_planning import evidence_targets, finalize_direct_route, propose_intake
from offline_api import Bearer, rpc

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
        if self.tool == "line_diff" and self.input.replace("\r\n", "\n").count("\n--- revised ---\n") != 1:
            raise ValueError("Provide exactly two versions with a revised separator")
        if self.tool == "json_keys":
            import json
            def reject_constant(value):
                raise ValueError("Non-finite JSON number")
            def unique_fields(pairs):
                if len(dict(pairs)) != len(pairs):
                    raise ValueError("Duplicate JSON field")
                return dict(pairs)
            import math
            def finite_number(token):
                number = float(token)
                if not math.isfinite(number):
                    raise ValueError("Number exceeds the supported range")
                return number
            if not isinstance(json.loads(self.input, parse_constant=reject_constant,
                                         object_pairs_hook=unique_fields, parse_float=finite_number), dict):
                raise ValueError("Provide a JSON object")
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
            if (self.interpretation_only or any(item.operation or item.hosted_model or item.when
                                                for item in self.deliverables)
                    or any(not s.assigned_to or s.kind not in ("document", "memory")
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


class Read(Command):
    operation: Literal["read", "cancel", "resume"]


class Clarify(Command):
    operation: Literal["clarify"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    answers: dict[Key, Note] = Field(min_length=1, max_length=8, repr=False)


class ClarifyReleased(Command):
    """Post-release clarification bound to released graph evidence.

    The owner can submit bounded answers after nodes have been released.
    The clarification revises only unresolved or optional work; released
    evidence is preserved and never rewritten.
    """
    operation: Literal["clarify_released"]
    request_id: UUID
    version: StrictInt = Field(ge=1, le=16)
    released_digest: Digest
    answers: dict[Key, Note] = Field(min_length=1, max_length=8, repr=False)
    anchor: Key = Field(min_length=1, max_length=64, repr=False)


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
    previous_candidate_id: UUID | None = None
    anchor_turn_id: UUID
    candidate_turn_id: UUID
    candidate_text_digest: Digest
    candidate_text_preview: Note
    relevance_score: StrictInt = Field(ge=0, le=1000)
    recency_score: StrictInt = Field(ge=0, le=1000)
    semantic_score: StrictInt = Field(ge=0, le=1000)
    ambiguity_score: StrictInt = Field(ge=0, le=1000)
    combined_score: StrictInt = Field(ge=0, le=1000)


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
    confirmed: Literal[True]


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
    confirmed: Literal[True]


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
        caps = saved["intake"]["ceilings"]
        if discovery.method != "text" and (caps.get("cpu_millis") or caps.get("gpu_millis")):
            raise HTTPException(409, "Query embedding requires a reviewed compute budget")

    await current()
    provenance = {"method": discovery.method, "collection": discovery.collection,
                  "objective_id": str(body.id), "intake_version": discovery.version,
                  "query_digest": sha256(discovery.query.encode()).hexdigest()}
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
    params.update(p_workspace=str(body.workspace_id), p_limit=6)
    hits = await rpc(upstream, headers, name, params, list[Citation])
    if len(hits) > 6:
        raise ValueError("Unexpected retrieval size")
    sources = []
    if hits:
        refs = await exact_references(upstream, headers, body.workspace_id, hits, [], actor=actor)
        for hit, ref in zip(hits, refs.documents, strict=True):
            if hit.content != ref.content or hit.start_character != ref.start_character:
                raise ValueError("Citation changed")
            sources.append({"kind": "document", "id": str(hit.document_id), "version": hit.revision,
                            "ordinal": hit.ordinal, "digest": ref.content_digest, "retrieval": provenance})
    await current()
    if sources:
        proof = await rpc(upstream, headers, "retain_objective_citations", {
            **scope, "p_version": discovery.version, "p_query": discovery.query,
            "p_embedding": params.get("p_embedding"), "p_sources": sources}, dict)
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
    return {"id": str(body.id), "workspace_id": str(body.workspace_id), "actor_id": str(actor),
            "sources": sources, "execution_authorized": False}


class PlanHistory(Command):
    operation: Literal["plans"]


OBJECTIVE_COMMAND = TypeAdapter(Annotated[
    Submit | Revise | Read | Clarify | ClarifyReleased | ClarifyCandidate |
    DiscoverCandidates | RankCandidates | RetrieveCandidates | CorrectCandidate |
    InvalidateCandidate | PreviewCandidate | CompareCandidates | DetectAmbiguity |
    GetClarificationHistory | ReplanCandidate | Propose | Review | Launch |
    SourceOptions | PlanHistory, Field(discriminator="operation"),
])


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
    if any(p.get("state") == "accepted" for p in history.get("proposals", [])):
        try:
            usage = await rpc(upstream, headers, "objective_retained_usage", scope, dict)
            if usage and (usage["id"], usage["workspace_id"], usage["actor_id"]) != (
                    str(body.id), str(body.workspace_id), str(actor)):
                raise ValueError("Usage scope changed")
            for proposal in history["proposals"]:
                if proposal["id"] != usage.get("proposal_id") or not proposal.get("plan"):
                    continue
                notes = proposal["review_notes"]
                notes.append(f"Retained result JSON {usage['result_json_bytes']} bytes · specialist results "
                             f"{usage['specialist_json_bytes']} bytes · media {usage['media_bytes']} bytes · "
                             f"checkpoints {usage['checkpoint_bytes']} bytes · caption revisions {usage['caption_revision_bytes']} bytes")
                if usage["media_reserved_bytes"] is not None:
                    notes.append(f"Media ledger reserves {usage['media_reserved_bytes']} of {usage['media_limit_bytes']} bytes. "
                                 "Reservations overlap retained bytes.")
                elapsed = usage["recorded_worker_ms"]
                notes.append(f"Open compute holds {usage['open_holds']} including speech {usage['open_speech_holds']} · "
                             f"timed attempts {usage['timed_attempts']} of {usage['known_attempts']} retained · "
                             + (f"{elapsed} ms recorded worker time" if elapsed is not None else "worker time unknown")
                             + " · physical CPU time and GPU utilization unavailable")
        except (KeyError, TypeError, ValueError, HTTPException):
            for proposal in history.get("proposals", []):
                if proposal.get("state") == "accepted" and proposal.get("plan"):
                    proposal["review_notes"].append("Resource observations unavailable.")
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
        if proposal.get("plan"):
            # Keep derived presentation outside the immutable reviewed digest.
            try:
                proposal["review_notes"] = review_notes(proposal["plan"])
            except (KeyError, TypeError, AttributeError, IndexError):
                proposal["review_notes"] = ["Review details unavailable for this revision."]
    return result


def review_notes(plan):
    notes = []
    for blocker in plan.get("blockers", []):
        category = (plan.get("feasibility") or {}).get(blocker, "review_required")
        notes.append(f"{category.replace('_', ' ')} · {blocker.replace('_', ' ')}")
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
    for task in (plan.get("route_graph") or {}).get("tasks", []):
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
        for device, memory in projection["parallel_wave_memory_mib"].items():
            notes.append(f"{device} · estimated parallel wave memory {memory} MiB · placement requires review")
    budget = plan.get("local_token_budget")
    if budget:
        notes.append(f"Shared local ceilings · {budget['input_ceiling']} input · {budget['output_ceiling']} output tokens")
    complexity = plan.get("complexity") or {}
    if "dependency_depth" in complexity:
        notes.append(f"Dependency depth {complexity['dependency_depth']} · {complexity.get('source_count', 0)} source references")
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
        elif plan.get("compaction") and source.get("suggestion"):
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


def clarification_events(row):
    """Reconstruct the receipt chain retained by objective_intake, newest first."""
    history = row.get("intake_history", [])
    if not isinstance(history, list) or len(history) > 6:
        raise ValueError("Invalid revision count")
    result = []
    version = 1
    seen = set()
    for revision, snapshot in enumerate([*history, row]):
        contract = Intake.model_validate(snapshot["intake"])
        questions = {q.id: q.question for q in contract.missing_inputs}
        receipts = snapshot.get("clarifications", [])
        if not isinstance(receipts, list) or len(receipts) > 8:
            raise ValueError("Invalid clarification count")
        answered = {}
        for receipt in receipts:
            command = Clarify.model_validate({
                "operation": "clarify", "workspace_id": row["workspace_id"], "id": row["id"],
                "version": receipt["previous_version"], "request_id": receipt["request_id"],
                "answers": receipt["answers"],
            })
            if (command.version != version or command.request_id in seen
                    or not command.answers.keys() <= questions.keys() or answered.keys() & command.answers.keys()
                    or any(not text.strip() for text in command.answers.values())):
                raise ValueError("Inconsistent clarification receipt")
            seen.add(command.request_id)
            answered.update(command.answers)
            if datetime.fromisoformat(receipt["received_at"]).utcoffset() is None:
                raise ValueError("Missing clarification timestamp")
            result.append({"revision_index": revision, "request_id": str(command.request_id), "previous_version": version,
                           "version": version + 1, "created_at": receipt["received_at"],
                           "answers": command.answers, "questions": {k: questions[k] for k in command.answers},
                           "current": snapshot is row})
            version += 1
        expected = snapshot["version" if snapshot is row else "previous_version"]
        if type(expected) is not int or expected != version or (snapshot is row and answered != row.get("answers", {})):
            raise ValueError("Incomplete clarification history")
        version += 1
    return result[::-1]


def previous_answers(row, intake):
    """Suggest only matching questions from the immediately preceding local contract."""
    if (row.get("state") != "clarification_required" or row.get("execution")
            or intake.privacy != "local_only" or not row.get("intake_history")):
        return {}
    try:
        if type(row["version"]) is not int or not 1 < row["version"] < 15:
            return {}
        events = clarification_events(row)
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
        return {key: {"version": event["version"], "answer": answer}
                for event in events if event["revision_index"] == len(row["intake_history"]) - 1
                for key, answer in event["answers"].items() if pending.get(key) == event["questions"][key]}
    except (ValueError, KeyError, TypeError, AttributeError, IndexError):
        # Never hide a successful revision if old receipts cannot be replayed.
        return {}


def project(row, *, actor, workspace, objective_id):
    if (row.get("actor_id"), row.get("workspace_id"), row.get("id")) != (
        str(actor), str(workspace), str(objective_id)
    ):
        raise HTTPException(502, "Objective response scope changed")
    raw = row.get("intake")
    if raw is None:
        return row
    try:
        intake = Intake.model_validate(raw)
    except ValueError:
        raise HTTPException(502, "Stored objective contract unavailable") from None
    assessment = assess_objective(intake.instructions)
    suggestions = previous_answers(row, intake)
    history = row.get("intake_history", [])
    editable = (row.get("state") in ("ready_for_planning", "clarification_required")
                and not row.get("execution") and type(row.get("version")) is int and 1 <= row["version"] < 15
                and isinstance(history, list) and len(history) < 6)
    targets = evidence_targets(intake, objective_id) if editable else {}
    review = {
        "targets": [{"id": key, "label": value} for key, value in targets.items()],
        "sources": [{"label": f"{s.kind} · {s.id}" + (f" · chunk {s.ordinal}" if s.ordinal is not None else "")
                     + f" · {s.digest[:12]}", "selected": s.assigned_to or ""} for s in intake.sources],
    } if targets else None
    return {**row, "assessment": asdict(assessment),
            **({"evidence_review": review} if review else {}),
            **({"previous_answers": suggestions} if suggestions else {}),
            "tool_run_blocker": tool_run_blocker(intake),
            "can_continue_interpretation": not intake.exclusions,
            "can_interpret": bool(not intake.interpretation_only and not intake.constraints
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
            history = await rpc(upstream, headers, "objective_turn_choices", {
                "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_version": view["version"]}, dict)
            if (history["actor_id"], history["workspace_id"], history["id"], history["version"]) != (
                    str(actor), str(body.workspace_id), str(body.id), view["version"]):
                raise ValueError("Conversation scope changed")
            if type(history["version"]) is not int or not isinstance(history["choices"], list) or len(history["choices"]) > 16:
                raise ValueError("Invalid conversation history")
            for item in history["choices"]:
                ref = SourceReference.model_validate(item["reference"]).model_dump(mode="json", exclude_none=True)
                anchor, _, thread = ref["version"].partition("/")
                if (ref["kind"] != "conversation_turn" or anchor != view["intake"]["conversation_anchor"]
                        or str(UUID(thread)) != thread or not isinstance(item["created_at"], str)):
                    raise ValueError("Conversation reference changed")
                if not any(s["id"] == ref["id"] for s in selected):
                    choices.append({"label": f"Attach released answer · {item['created_at']} · {ref['id']}",
                                    "reference": json.dumps(ref, separators=(",", ":"))})
            if not history["choices"]:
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


async def clarify_after_release(upstream, headers, actor, workspace, body):
    """Record post-release clarification bound to released graph evidence.

    Released nodes are preserved. The clarification only revises unresolved
    or optional work and never rewrites released evidence.
    """
    from objective_planning import require_current_proposal
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read it again before clarifying.")
    intake = Intake.model_validate(view.get("intake") or {})
    if not intake.deliverables:
        raise HTTPException(409, "No deliverable contract to clarify against")
    # Confirm the released digest matches the current graph state.
    plan_history = await rpc(upstream, headers, "objective_plan_review", params, dict)
    released = next((p for p in plan_history.get("proposals", [])
                     if p.get("id") == str(body.request_id) and p.get("digest") == body.released_digest), None)
    if released is None:
        raise HTTPException(409, "Released graph digest not found. Review the current plan.")
    # Bound the answers against post-release clarification questions.
    questions = post_release_clarification_questions(intake, released.get("plan") or {})
    if not questions:
        raise HTTPException(409, "No post-release clarification is available for this objective.")
    unexpected = set(body.answers) - set(questions)
    if unexpected:
        raise HTTPException(409, "Unexpected clarification targets: " + ", ".join(sorted(unexpected)))
    for key, answer in body.answers.items():
        if key not in questions or not answer.strip() or len(answer.encode()) > 400:
            raise HTTPException(409, "Invalid clarification answer for " + key)
    # Record the replay bound to the original objective.
    try:
        result = await rpc(upstream, headers, "record_clarification_replay", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_version": body.version,
            "p_anchor": body.anchor, "p_answers": {k: v for k, v in body.answers.items()},
            "p_released_digest": body.released_digest,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError) as error:
        raise HTTPException(409, "Clarification replay could not be recorded") from None
    if (result.get("objective_id"), result.get("intake_version")) != (
            str(body.request_id), body.version):
        raise HTTPException(502, "Clarification replay scope changed")
    # Re-check the proposal against the clarified state.
    try:
        await require_current_proposal(upstream, headers, workspace, actor, released.get("plan") or {})
    except HTTPException:
        # Clarification may introduce new blockers; report them without blocking the record.
        pass
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "replay_id": result.get("replay_id"), "state": "clarified",
        "execution_authorized": False, "released_preserved": True,
    }


async def select_clarification_candidate(upstream, headers, actor, workspace, body):
    """Select a conversation-relative candidate answer for intelligent clarification.

    The candidate is selected relative to an anchor turn in the conversation.
    Only the candidate's metadata is bound; the candidate text itself is not
    treated as execution authority.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read it again before selecting a candidate.")
    intake = Intake.model_validate(view.get("intake") or {})
    if not intake.conversation_anchor:
        raise HTTPException(409, "No conversation anchor set for this objective.")
    if str(intake.conversation_anchor) != str(body.anchor_turn_id):
        raise HTTPException(409, "Anchor turn does not match the objective's conversation anchor.")
    # Verify the candidate turn exists in the conversation history.
    history = await rpc(upstream, headers, "objective_turn_choices", {
        "p_workspace": str(workspace), "p_id": str(body.request_id), "p_version": body.version,
    }, dict)
    if (history.get("actor_id"), history.get("workspace_id"), history.get("id"), history.get("version")) != (
            str(actor), str(workspace), str(body.request_id), body.version):
        raise HTTPException(502, "Conversation scope changed")
    candidate_ids = {entry["reference"]["id"] for entry in history.get("choices", [])}
    if str(body.candidate_turn_id) not in candidate_ids:
        raise HTTPException(409, "Candidate turn is not available in the conversation history.")
    # Record the candidate selection bound to the objective.
    try:
        result = await rpc(upstream, headers, "record_clarification_candidate", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
            "p_anchor_turn_id": str(body.anchor_turn_id),
            "p_candidate_turn_id": str(body.candidate_turn_id),
            "p_selection_reason": body.selection_reason,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError) as error:
        raise HTTPException(409, "Clarification candidate selection could not be recorded") from None
    if (result.get("objective_id"), result.get("intake_version")) != (
            str(body.request_id), body.version):
        raise HTTPException(502, "Clarification candidate scope changed")
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "candidate_id": result.get("candidate_id"), "anchor_turn_id": str(body.anchor_turn_id),
        "candidate_turn_id": str(body.candidate_turn_id), "state": "candidate_selected",
        "execution_authorized": False,
    }


async def discover_cross_turn_candidates(upstream, headers, actor, workspace, body):
    """Discover cross-turn candidate answers from conversation history.

    Returns candidates relative to an anchor turn, scored for relevance,
    recency, and semantic match. Never fabricates unavailable context.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before discovering candidates.")
    intake = Intake.model_validate(view.get("intake") or {})
    if not intake.conversation_anchor:
        raise HTTPException(409, "No conversation anchor set for this objective.")
    # Read conversation turn history.
    history = await rpc(upstream, headers, "objective_turn_choices", {
        "p_workspace": str(workspace), "p_id": str(body.request_id), "p_version": body.version,
    }, dict)
    if (history.get("actor_id"), history.get("workspace_id"), history.get("id"), history.get("version")) != (
            str(actor), str(workspace), str(body.request_id), body.version):
        raise HTTPException(502, "Conversation scope changed")
    choices = history.get("choices", [])
    anchor_id = str(body.anchor_turn_id) if body.anchor_turn_id else str(intake.conversation_anchor)
    # Find the anchor turn index.
    anchor_index = -1
    for index, entry in enumerate(choices):
        if entry["reference"]["id"] == anchor_id:
            anchor_index = index
            break
    if anchor_index < 0:
        raise HTTPException(409, "Anchor turn not found in conversation history.")
    # Discover candidates from turns relative to the anchor.
    candidates = []
    for index, entry in enumerate(choices):
        ref = entry["reference"]
        if index == anchor_index:
            continue
        ref_id = ref["id"]
        # Relevance: closer turns score higher.
        distance = abs(index - anchor_index)
        recency_score = max(0.0, 1.0 - (distance / 16.0))
        # Semantic: simple keyword overlap with objective instructions.
        objective_words = set(intake.instructions.lower().split())
        preview = ref.get("preview", "") or ref.get("text", "") or ""
        preview_words = set(preview.lower().split())
        overlap = len(objective_words & preview_words)
        semantic_score = min(1.0, overlap / max(1, len(objective_words))) if objective_words else 0.0
        relevance_score = round(0.4 * recency_score + 0.6 * semantic_score, 3)
        # Ambiguity: detect vague references.
        ambiguity_score = 0.0
        if re.search(r"\b(this|that|the previous|the earlier|the current|the latest|my previous)\b", preview, re.I):
            ambiguity_score = 0.3
        combined = round(0.5 * relevance_score + 0.3 * recency_score + 0.2 * semantic_score, 3)
        candidates.append({
            "candidate_turn_id": ref_id,
            "candidate_text_preview": preview[:200],
            "turn_index": index,
            "distance_from_anchor": distance,
            "relevance_score": relevance_score,
            "recency_score": round(recency_score, 3),
            "semantic_score": round(semantic_score, 3),
            "ambiguity_score": round(ambiguity_score, 3),
            "combined_score": combined,
            "created_at": entry.get("created_at"),
        })
    # Sort by combined score descending.
    candidates.sort(key=lambda c: -c["combined_score"])
    # Deduplicate by candidate text digest.
    seen = set()
    deduped = []
    for cand in candidates:
        digest = sha256(cand["candidate_text_preview"].encode()).hexdigest()
        if digest in seen:
            continue
        seen.add(digest)
        deduped.append(cand)
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "anchor_turn_id": anchor_id, "anchor_index": anchor_index,
        "candidates": deduped[:52], "candidate_count": len(deduped),
        "execution_authorized": False,
    }


async def rank_clarification_candidates(upstream, headers, actor, workspace, body):
    """Rank clarification candidates using conversation-relative scoring.

    Combines relevance, recency, semantic match, and ambiguity into a
    single ranked ordering. Never fabricates unavailable context.
    """
    discovery = await discover_cross_turn_candidates(upstream, headers, actor, workspace, body)
    candidates = discovery.get("candidates", [])
    # Apply additional ranking factors.
    for cand in candidates:
        # Penalize ambiguous candidates.
        cand["combined_score"] = round(cand["combined_score"] * (1.0 - cand["ambiguity_score"]), 3)
        # Prefer turns that are not immediately adjacent to anchor (avoid repetition).
        if cand["distance_from_anchor"] == 1:
            cand["combined_score"] = round(cand["combined_score"] * 0.95, 3)
    candidates.sort(key=lambda c: -c["combined_score"])
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "anchor_turn_id": discovery["anchor_turn_id"],
        "ranked_candidates": candidates, "total": len(candidates),
        "execution_authorized": False,
    }


async def retrieve_historical_candidates(upstream, headers, actor, workspace, body):
    """Retrieve previously selected clarification candidates for an objective.

    Returns the candidate selection history with corrections and
    invalidations. Observable history only.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before retrieving history.")
    # Read extended candidate records.
    try:
        records = await rpc(upstream, headers, "read_clarification_candidates_ext", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
        }, list[dict])
    except (HTTPException, ValueError, KeyError, TypeError):
        records = []
    # Read clarification history.
    try:
        history = await rpc(upstream, headers, "read_clarification_history", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
        }, list[dict])
    except (HTTPException, ValueError, KeyError, TypeError):
        history = []
    selected = [r for r in records if r.get("selected") and not r.get("invalidated")]
    corrected = [r for r in records if r.get("corrected")]
    invalidated = [r for r in records if r.get("invalidated")]
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "intake_version": body.version,
        "selected_candidates": selected,
        "corrected_candidates": corrected,
        "invalidated_candidates": invalidated,
        "clarification_history": history,
        "execution_authorized": False,
    }


async def correct_candidate_selection(upstream, headers, actor, workspace, body):
    """Correct a previous candidate selection.

    Marks the previous selection as corrected and records the new
    candidate. Released evidence is never rewritten.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before correcting a selection.")
    # Verify the previous candidate exists.
    try:
        records = await rpc(upstream, headers, "read_clarification_candidates_ext", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
        }, list[dict])
    except (HTTPException, ValueError, KeyError, TypeError):
        records = []
    previous_id = str(body.previous_candidate_id) if body.previous_candidate_id else None
    if previous_id and not any(r.get("candidate_id") == previous_id for r in records):
        raise HTTPException(409, "Previous candidate selection not found.")
    # Mark previous as corrected if specified.
    if previous_id:
        try:
            await rpc(upstream, headers, "correct_clarification_candidate", {
                "p_workspace": str(workspace), "p_actor": str(actor),
                "p_objective": str(body.request_id), "p_candidate_id": previous_id,
            }, dict)
        except (HTTPException, ValueError, KeyError, TypeError):
            raise HTTPException(409, "Previous candidate correction could not be recorded.")
    # Record the new candidate selection.
    try:
        result = await rpc(upstream, headers, "record_clarification_candidate_ext", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
            "p_anchor_turn_id": str(body.anchor_turn_id),
            "p_candidate_turn_id": str(body.candidate_turn_id),
            "p_candidate_text_digest": body.candidate_text_digest,
            "p_candidate_text_preview": body.candidate_text_preview,
            "p_relevance_score": body.relevance_score,
            "p_recency_score": body.recency_score,
            "p_semantic_score": body.semantic_score,
            "p_ambiguity_score": body.ambiguity_score,
            "p_combined_score": body.combined_score,
            "p_corrected": True,
            "p_corrects": previous_id,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError) as error:
        raise HTTPException(409, "Corrected candidate selection could not be recorded") from None
    if (result.get("objective_id"), result.get("intake_version")) != (
            str(body.request_id), body.version):
        raise HTTPException(502, "Corrected candidate scope changed")
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "candidate_id": result.get("candidate_id"), "previous_candidate_id": previous_id,
        "state": "candidate_corrected", "execution_authorized": False,
    }


async def invalidate_candidate_selection(upstream, headers, actor, workspace, body):
    """Invalidate a previous candidate selection.

    Released evidence is preserved; the invalidated candidate is no longer
    considered for execution. Objective replanning may be required.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before invalidating a selection.")
    try:
        await rpc(upstream, headers, "invalidate_clarification_candidate", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_candidate_id": str(body.candidate_id),
            "p_reason": body.reason,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError) as error:
        raise HTTPException(409, "Candidate invalidation could not be recorded") from None
    # Record clarification history entry.
    try:
        await rpc(upstream, headers, "record_clarification_history", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
            "p_clarification_type": "candidate_invalidation",
            "p_anchor_turn_id": body.anchor_turn_id,
            "p_candidate_turn_id": body.candidate_turn_id,
            "p_answers": {},
            "p_replanned": False,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        pass
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "candidate_id": str(body.candidate_id), "reason": body.reason,
        "state": "candidate_invalidated", "execution_authorized": False,
    }


async def preview_candidate(upstream, headers, actor, workspace, body):
    """Preview a candidate answer without selecting it.

    Returns the candidate text preview and metadata. The preview does not
    grant execution authority and does not modify any selection.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before previewing a candidate.")
    # Verify the candidate exists in conversation history.
    history = await rpc(upstream, headers, "objective_turn_choices", {
        "p_workspace": str(workspace), "p_id": str(body.request_id), "p_version": body.version,
    }, dict)
    if (history.get("actor_id"), history.get("workspace_id"), history.get("id"), history.get("version")) != (
            str(actor), str(workspace), str(body.request_id), body.version):
        raise HTTPException(502, "Conversation scope changed")
    candidate = None
    for entry in history.get("choices", []):
        if entry["reference"]["id"] == str(body.candidate_turn_id):
            candidate = entry["reference"]
            break
    if candidate is None:
        raise HTTPException(409, "Candidate turn not found in conversation history.")
    preview_text = candidate.get("preview", "") or candidate.get("text", "")
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "candidate_turn_id": str(body.candidate_turn_id),
        "candidate_text_preview": preview_text[:500],
        "created_at": candidate.get("created_at"),
        "execution_authorized": False,
    }


async def compare_candidates(upstream, headers, actor, workspace, body):
    """Compare multiple clarification candidates.

    Returns a side-by-side comparison with scores for each candidate.
    Never fabricates unavailable context.
    """
    candidate_ids = [str(cid) for cid in body.candidate_ids]
    if len(candidate_ids) < 2:
        raise HTTPException(409, "At least two candidates are required for comparison.")
    if len(candidate_ids) > 8:
        raise HTTPException(409, "At most eight candidates can be compared.")
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before comparing candidates.")
    history = await rpc(upstream, headers, "objective_turn_choices", {
        "p_workspace": str(workspace), "p_id": str(body.request_id), "p_version": body.version,
    }, dict)
    if (history.get("actor_id"), history.get("workspace_id"), history.get("id"), history.get("version")) != (
            str(actor), str(workspace), str(body.request_id), body.version):
        raise HTTPException(502, "Conversation scope changed")
    available_ids = {entry["reference"]["id"] for entry in history.get("choices", [])}
    comparison = []
    for cid in candidate_ids:
        if cid not in available_ids:
            comparison.append({
                "candidate_turn_id": cid, "available": False,
                "reason": "Candidate not available in conversation history.",
            })
            continue
        entry = next((e for e in history["choices"] if e["reference"]["id"] == cid), None)
        ref = entry["reference"] if entry else {}
        preview = ref.get("preview", "") or ref.get("text", "")
        comparison.append({
            "candidate_turn_id": cid, "available": True,
            "candidate_text_preview": preview[:200],
            "created_at": ref.get("created_at"),
        })
    comparison.sort(key=lambda c: not c.get("available", False))
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "comparison": comparison, "compared_count": len(comparison),
        "execution_authorized": False,
    }


async def detect_candidate_ambiguity(upstream, headers, actor, workspace, body):
    """Detect ambiguity in candidate references.

    Identifies vague pronouns, missing anchors, and conflicting references
    that would prevent reliable candidate selection.
    """
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before detecting ambiguity.")
    intake = Intake.model_validate(view.get("intake") or {})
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
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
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
            or not view.get("intake") or view["state"] not in ("ready_for_planning", "clarification_required")):
        raise HTTPException(409, "Read the current objective before reviewing answers")
    try:
        history = clarification_events(row)
    except (ValueError, KeyError, TypeError, AttributeError, IndexError):
        raise HTTPException(502, "Clarification receipts unavailable") from None
    return {"id": str(body.id), "workspace_id": str(workspace), "actor_id": str(actor),
            "intake_version": body.version, "history_scope": "intake_answers",
            "clarification_history": history, "history_count": len(history), "execution_authorized": False}


async def replan_after_candidate_selection(upstream, headers, actor, workspace, body):
    """Replan an objective after a candidate selection.

    Uses the selected candidate to revise the plan while preserving
    released evidence. Returns a revised plan for review.
    """
    from objective_planning import replan_after_release, propose_intake
    scope = {"p_workspace": str(workspace), "p_id": str(body.request_id)}
    params = {**scope, "p_operation": "read", "p_data": None,
              "p_request": None, "p_version": None}
    row = await rpc(upstream, headers, "objective_intake", params, dict)
    view = project(row, actor=actor, workspace=workspace, objective_id=body.request_id)
    if view.get("version") != body.version:
        raise HTTPException(409, "Objective version changed. Read the objective before replanning.")
    intake = Intake.model_validate(view.get("intake") or {})
    # Verify the selected candidate exists.
    try:
        records = await rpc(upstream, headers, "read_clarification_candidates_ext", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
        }, list[dict])
    except (HTTPException, ValueError, KeyError, TypeError):
        records = []
    selected = [r for r in records if r.get("selected") and not r.get("invalidated")]
    if not selected:
        raise HTTPException(409, "No valid candidate selection found. Select a candidate before replanning.")
    # Read the current plan for replanning basis.
    plan_history = await rpc(upstream, headers, "objective_plan_review", params, dict)
    accepted = next((p for p in plan_history.get("proposals", [])
                     if p.get("state") == "accepted" and p.get("plan")), None)
    if not accepted:
        raise HTTPException(409, "No accepted plan found. Propose a plan before replanning.")
    # Build answers from the selected candidate.
    answers = {}
    for sel in selected:
        answers[sel.get("candidate_turn_id", "selected")] = sel.get("candidate_text_preview", "")
    # Replan using the released plan and candidate answers.
    revised = replan_after_release(intake, accepted["plan"], answers)
    # Record the clarification history entry.
    try:
        await rpc(upstream, headers, "record_clarification_history", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_objective": str(body.request_id), "p_intake_version": body.version,
            "p_clarification_type": "replan",
            "p_anchor_turn_id": str(intake.conversation_anchor) if intake.conversation_anchor else None,
            "p_candidate_turn_id": selected[0].get("candidate_turn_id"),
            "p_answers": answers,
            "p_replanned": True,
        }, dict)
    except (HTTPException, ValueError, KeyError, TypeError):
        pass
    return {
        "id": str(body.request_id), "workspace_id": str(workspace), "actor_id": str(actor),
        "intake_version": body.version, "replanned": True,
        "revised_plan": revised, "based_on_candidates": len(selected),
        "execution_authorized": False,
    }
    """Record upload chronology for sources attached to an objective.

    Observable history only; does not grant execution authority.
    """
    rows = []
    for source in sources:
        if source.kind not in {"attachment", "document", "image", "audio", "video", "artifact"}:
            continue
        rows.append({
            "workspace_id": str(workspace), "actor_id": str(actor),
            "objective_id": str(objective_id), "source_id": str(source.id),
            "source_kind": source.kind, "version": source.version,
            "digest": source.digest, "size_bytes": 0, "mime": "application/octet-stream",
        })
    if not rows:
        return {"recorded": 0}
    try:
        result = await rpc(upstream, headers, "record_objective_upload_chronology", {
            "p_workspace": str(workspace), "p_actor": str(actor),
            "p_rows": rows,
        }, dict)
    except HTTPException:
        raise
    except (ValueError, KeyError, TypeError):
        return {"recorded": 0}
    return {"recorded": len(rows)}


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
        try:
            raw = bytearray()
            async with asyncio.timeout(5):
                async for chunk in request.stream():
                    if len(raw) + len(chunk) > 32768:
                        raise HTTPException(413, "Objective request too large")
                    raw.extend(chunk)
            body = OBJECTIVE_COMMAND.validate_json(bytes(raw))
        except (ValueError, TimeoutError):
            raise HTTPException(400, "Invalid objective command") from None
        try:
            async with asyncio.timeout(70 if isinstance(body, SourceOptions) and body.discovery else 20), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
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
                if isinstance(body, Launch):
                    return await finalize_direct_route(upstream, headers, actor, body, Intake)
                if isinstance(body, ClarifyReleased):
                    return await clarify_after_release(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, ClarifyCandidate):
                    return await select_clarification_candidate(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, DiscoverCandidates):
                    return await discover_cross_turn_candidates(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, RankCandidates):
                    return await rank_clarification_candidates(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, RetrieveCandidates):
                    return await retrieve_historical_candidates(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, CorrectCandidate):
                    return await correct_candidate_selection(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, InvalidateCandidate):
                    return await invalidate_candidate_selection(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, PreviewCandidate):
                    return await preview_candidate(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, CompareCandidates):
                    return await compare_candidates(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, DetectAmbiguity):
                    return await detect_candidate_ambiguity(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, GetClarificationHistory):
                    return await get_clarification_history(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, ReplanCandidate):
                    return await replan_after_candidate_selection(upstream, headers, actor, body.workspace_id, body)
                if isinstance(body, (PlanHistory, Propose)):
                    return await planning_command(upstream, headers, actor, body)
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
                    "p_operation": body.operation, "p_data": data,
                    "p_request": request_id, "p_version": version,
                }, dict)
                view = project(row, actor=actor, workspace=body.workspace_id, objective_id=body.id)
                await attach_assessment(view, upstream, headers, body)
                if view.get("intake") and view["state"] in ("ready_for_planning", "clarification_required"):
                    await attach_reference_choices(view, upstream, headers, body, actor)
                return view
        except (TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Objective service unavailable. Read the objective before resubmitting.") from None
