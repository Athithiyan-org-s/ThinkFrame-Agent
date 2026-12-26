"""Caller-scoped template reviews and private marketplace governance.

Templates are untrusted definitions. A review permits copying a specific
definition; it carries no credentials, private-context bindings or execution
authority. PostgreSQL rechecks its audience and digest at every mutation.
"""
from typing import Annotated, Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, model_validator

from offline_api import rpc


Digest = Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
Kind = Literal["workflow", "agent"]
MAX_REVISION = 2147483647


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)


class Dependency(Record):
    node: str = Field(min_length=1, max_length=40)
    input_from: str | None
    condition_from: str | None
    capability: str = Field(min_length=1, max_length=80)
    fixed_input_digest: Digest | None


class Requirement(Record):
    capability: str = Field(min_length=1, max_length=80)
    engine: Literal["postgresql-knowledge", "procedural-media", "rust-sandbox", "registered-local-worker"]
    execution_permission: Literal["new_exact_invocation", "new_measured_prompt_and_resource_admission"]
    external_effect: Literal[False]


class TemplateManifest(Record):
    schema_name: Literal["thinkframe.template-manifest.v1"] = Field(alias="schema")
    supported: StrictBool
    kind: Kind
    permissions: list[Literal["workflows", "tools", "knowledge", "media", "agents", "local_inference"]] = Field(max_length=6)
    dependencies: list[Dependency] = Field(max_length=8)
    requirements: list[Requirement] = Field(max_length=8)
    declared_output_ceiling: int = Field(strict=True, ge=0, le=512)
    declared_support_ceiling: int | None = Field(ge=0, le=768)
    exact_prompt_tokens_measured: Literal[False]
    credentials: Literal["not_included"]
    private_context: Literal["not_included"]
    execution_grants: Literal["not_included"]
    execution_authorized: Literal[False]
    content_is_untrusted: Literal[True]
    reason: Literal["UNSUPPORTED_OR_PRIVILEGED_TEMPLATE"] | None = None

    @model_validator(mode="after")
    def coherent(self):
        if self.supported == (self.reason is not None) or len(set(self.permissions)) != len(self.permissions):
            raise ValueError("Invalid template compatibility manifest")
        if len({node.node for node in self.dependencies}) != len(self.dependencies):
            raise ValueError("Repeated template dependency")
        return self


class ReviewPolicy(Record):
    state: Literal["unmanaged", "active", "renewal_due", "suspended", "cancelled", "expired"]
    revision: int | None = Field(ge=1, le=MAX_REVISION)
    missing_features: list[str] = Field(max_length=6)
    installation_copies_data_only: Literal[True]


class TemplateReviewCommand(Record):
    operation: Literal["template_review"]
    workspace_id: UUID
    kind: Kind
    action: Literal["install", "upgrade"]
    copy_id: UUID
    copy_revision: int = Field(strict=True, ge=0, le=99)
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest


class TemplateReview(Record):
    schema_name: Literal["thinkframe.template-review.v1"] = Field(alias="schema")
    workspace_id: UUID
    actor_id: UUID
    kind: Kind
    action: Literal["install", "upgrade"]
    copy_id: UUID
    copy_revision: int = Field(strict=True, ge=0, le=99)
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest
    listing_revision: int = Field(strict=True, ge=1, le=MAX_REVISION)
    listing_digest: Digest
    review_digest: Digest
    manifest: TemplateManifest
    policy: ReviewPolicy
    execution_authorized: Literal[False]
    grants_inherited: Literal[False]


class GovernanceChange(Record):
    id: UUID
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest
    listing_revision: int = Field(strict=True, ge=0, le=MAX_REVISION - 1)
    consent: StrictBool
    reason: str = Field(min_length=1, max_length=200, pattern=r"^[^\x00-\x1f\x7f]+$")

    @model_validator(mode="after")
    def confirmed(self):
        if not self.consent or not self.reason.strip():
            raise ValueError("Confirm the exact template, audience and reason")
        return self


class ShareTemplate(GovernanceChange):
    action: Literal["publish", "share_users", "share_group"]
    recipients: list[UUID] = Field(max_length=25)
    group_id: UUID | None
    group_revision: int | None = Field(ge=1, le=MAX_REVISION)
    members_digest: Digest | None
    expires_at: AwareDatetime | None

    @model_validator(mode="after")
    def exact_audience(self):
        if len(set(self.recipients)) != len(self.recipients):
            raise ValueError("Select each recipient once")
        group = (self.group_id, self.group_revision, self.members_digest)
        if self.action == "publish":
            valid = not self.recipients and all(value is None for value in group) and self.expires_at is None
        elif self.action == "share_users":
            valid = bool(self.recipients) and all(value is None for value in group) and self.expires_at is not None
        else:
            valid = not self.recipients and all(value is not None for value in group) and self.expires_at is not None
        if not valid:
            raise ValueError("Review one exact workspace, recipient or private-group audience")
        return self


class RestrictTemplate(GovernanceChange):
    action: Literal["withdraw", "restrict", "restore"]


class GovernanceCommand(Record):
    operation: Literal["marketplace_governance"]
    workspace_id: UUID
    kind: Kind
    action: Literal["list", "history"]
    query: str = Field(default="", max_length=80)
    offset: int = Field(default=0, ge=0, le=30000)
    publisher: UUID | None = None
    source_id: UUID | None = None
    change: Annotated[ShareTemplate | RestrictTemplate, Field(discriminator="action")] | None = None

    @model_validator(mode="after")
    def exact_history(self):
        if (self.publisher is None) != (self.source_id is None) or self.action == "history" and self.source_id is None:
            raise ValueError("Select the exact publisher and template for history")
        if self.change is not None and self.publisher is not None and (
            self.publisher, self.source_id
        ) != (self.change.publisher, self.change.source_id):
            raise ValueError("The governance command must match the selected template")
        return self


class ListingMetadata(Record):
    schema_name: Literal["thinkframe.template-listing.v1"] = Field(alias="schema")
    status: Literal["unpublished", "listed", "withdrawn", "blocked", "deleted"]
    visibility: Literal["private", "workspace", "users", "group"]
    recipients: list[UUID] = Field(max_length=25)
    group_id: UUID | None
    group_revision: int | None = Field(ge=1, le=MAX_REVISION)
    members_digest: Digest | None
    expires_at: AwareDatetime | None
    blocked: StrictBool
    previous_revision: int | None = Field(default=None, ge=0, le=MAX_REVISION)
    reason: str | None = Field(default=None, max_length=200)
    origin: Literal["retained_publication", "explicit_author_or_administrator_command", "author_library_deletion"] | None = None


class Listing(ListingMetadata):
    revision: int = Field(strict=True, ge=0, le=MAX_REVISION)
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest


class GovernanceEntry(Record):
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest
    title: str = Field(min_length=1, max_length=100)
    project: str = Field(min_length=1, max_length=80)
    own: StrictBool
    can_manage: StrictBool
    can_moderate: StrictBool
    manifest: TemplateManifest
    listing: Listing


class SharingGroup(Record):
    id: UUID
    name: str = Field(min_length=1, max_length=80)
    revision: int = Field(strict=True, ge=1, le=MAX_REVISION)
    members_digest: Digest
    members: list[UUID] = Field(min_length=1, max_length=25)


class SharingRecipient(Record):
    id: UUID
    groups: list[UUID] = Field(max_length=100)


class GovernanceHistory(Record):
    id: UUID
    actor_id: UUID | None
    publisher: UUID | None
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    action: Literal["legacy_publication", "publish", "share_users", "share_group", "withdraw", "restrict", "restore", "delete"]
    fingerprint: Digest
    listing_revision: int = Field(strict=True, ge=1, le=MAX_REVISION)
    created_at: AwareDatetime
    metadata: ListingMetadata


class GovernanceReceipt(Record):
    id: UUID
    action: Literal["publish", "share_users", "share_group", "withdraw", "restrict", "restore"]
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest
    listing_revision: int = Field(strict=True, ge=1, le=MAX_REVISION)


class GovernanceView(Record):
    workspace_id: UUID
    actor_id: UUID
    kind: Kind
    can_admin: StrictBool
    entries: list[GovernanceEntry] = Field(max_length=30)
    groups: list[SharingGroup] = Field(max_length=100)
    recipients: list[SharingRecipient] = Field(max_length=100)
    recipients_complete: StrictBool
    history: list[GovernanceHistory] = Field(max_length=50)
    history_complete: StrictBool
    execution_authorized: Literal[False]
    command_id: UUID | None = None
    receipt: GovernanceReceipt | None = None
    reused: StrictBool | None = None


class InstallationReceipt(Record):
    id: UUID
    action: Literal["install", "upgrade", "uninstall", "detach"]
    copy_id: UUID
    copy_revision: int = Field(strict=True, ge=1, le=100)
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: Digest
    review_digest: Digest | None


async def review_template(upstream, headers, actor: UUID, body: TemplateReviewCommand) -> TemplateReview:
    view = await rpc(upstream, headers, "review_template_installation", {
        "p_workspace": str(body.workspace_id), "p_kind": body.kind, "p_operation": body.action,
        "p_copy": str(body.copy_id), "p_copy_revision": body.copy_revision,
        "p_publisher": str(body.publisher), "p_source": str(body.source_id),
        "p_source_revision": body.source_revision, "p_fingerprint": body.fingerprint,
    }, TemplateReview)
    fields = ("workspace_id", "kind", "action", "copy_id", "copy_revision", "publisher", "source_id", "source_revision", "fingerprint")
    if view.actor_id != actor or any(getattr(view, field) != getattr(body, field) for field in fields) or view.manifest.kind != body.kind:
        raise HTTPException(502, "Template review identity changed")
    if any(feature not in view.manifest.permissions for feature in view.policy.missing_features):
        raise HTTPException(502, "Template review policy changed")
    return view


async def govern_templates(upstream, headers, actor: UUID, body: GovernanceCommand) -> GovernanceView:
    params = {
        "p_workspace": str(body.workspace_id), "p_kind": body.kind, "p_action": body.action,
        "p_query": body.query, "p_offset": body.offset,
        "p_publisher": str(body.publisher) if body.publisher else None,
        "p_source": str(body.source_id) if body.source_id else None,
        "p_change": body.change.model_dump(mode="json") if body.change else None,
    }
    try:
        view = await rpc(upstream, headers, "template_governance", params, GovernanceView)
        return _require_governance(view, actor, body)
    except HTTPException as error:
        if body.change is None or error.status_code not in (502, 503, 504):
            raise
        view = await rpc(upstream, headers, "template_governance_ack", params, GovernanceView)
        if view.reused is not True:
            raise HTTPException(502, "Listing change unconfirmed")
        return _require_governance(view, actor, body)


def _require_governance(view, actor, body):
    if (view.workspace_id, view.actor_id, view.kind) != (body.workspace_id, actor, body.kind):
        raise HTTPException(502, "Marketplace governance scope changed")
    for entry in view.entries:
        if (entry.manifest.kind != body.kind or entry.own != (entry.publisher == actor)
                or entry.can_manage != entry.own or entry.can_moderate and not view.can_admin
                or (entry.listing.publisher, entry.listing.source_id) != (entry.publisher, entry.source_id)
                or not entry.own and not view.can_admin
                or body.publisher is not None and (entry.publisher, entry.source_id) != (body.publisher, body.source_id)):
            raise HTTPException(502, "Template governance entry changed")
    if (any(actor not in group.members or len(set(group.members)) != len(group.members) for group in view.groups)
            or len({group.id for group in view.groups}) != len(view.groups)
            or len({person.id for person in view.recipients}) != len(view.recipients)
            or any(event.publisher != actor and not view.can_admin for event in view.history)
            or body.publisher is not None and any((event.publisher, event.source_id) != (body.publisher, body.source_id) for event in view.history)):
        raise HTTPException(502, "Private sharing scope changed")
    if body.change is None:
        if view.command_id is not None or view.receipt is not None or view.reused is not None:
            raise HTTPException(502, "Unexpected marketplace mutation receipt")
        return view
    change, receipt = body.change, view.receipt
    fields = ("id", "action", "publisher", "source_id", "source_revision", "fingerprint")
    if (view.command_id != change.id or receipt is None or view.reused is None
            or any(getattr(receipt, field) != getattr(change, field) for field in fields)
            or receipt.listing_revision != change.listing_revision + 1):
        raise HTTPException(502, "Marketplace governance receipt changed")
    return view
