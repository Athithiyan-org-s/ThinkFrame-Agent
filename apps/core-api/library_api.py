"""Local, versioned project assets. Template installation only copies data."""
import asyncio
from datetime import date, datetime
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator

from artifact_dispatch import Delivery, Inbox, enabled as delivery_enabled
from knowledge_context import authorize_workspace
from workspace_entitlements import require_execution_entitlement
from local_agent import AgentPolicy
from local_tasks import DataProfile, profile_csv, GroupedTable, grouped_csv
from local_run_contracts import local_database
from marketplace_governance import (
    GovernanceCommand, GovernanceView, InstallationReceipt, TemplateManifest,
    TemplateReview, TemplateReviewCommand, govern_templates, review_template,
)
from offline_api import Bearer, rpc
from project_dependency_contracts import BoardTask, DependencyReceipt
from workflow_runtime import WorkflowPlan


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class AgentPreset(Record):
    policy: AgentPolicy | None = None
    objective: str = Field(min_length=1, max_length=2000, repr=False)
    max_output: int = Field(strict=True, ge=1, le=512)


class Artifact(Record):
    studio: Literal["creative", "documents", "coding", "research", "data"]
    text: str = Field(min_length=1, max_length=12000, repr=False)


class Scope(Record):
    workspace_id: UUID
    kind: Literal["workflow", "artifact", "agent"]


class Page(Scope):
    operation: Literal["browse", "market"]
    offset: int = Field(default=0, ge=0, le=30000)


class History(Scope):
    operation: Literal["history"]
    id: UUID
    offset: int = Field(default=0, ge=0, le=300)


class Target(Scope):
    id: UUID
    revision: int = Field(strict=True, ge=0, le=100)


class ExportDocument(Target):
    operation: Literal["export_document"]
    kind: Literal["artifact"]
    revision: int = Field(strict=True, ge=1, le=100)
    format: Literal["docx", "pdf", "xlsx", "pptx"]


class DocumentDownload(ExportDocument):
    actor_id: UUID
    sha256: str = Field(pattern="^[a-f0-9]{64}$")
    data: str = Field(min_length=1, max_length=524288, repr=False)


class Change(Target):
    operation: Literal["publish", "withdraw", "delete"]


class Asset(Target):
    project: str = Field(min_length=1, max_length=80)
    title: str = Field(min_length=1, max_length=100)
    content: WorkflowPlan | AgentPreset | Artifact

    @model_validator(mode="after")
    def match_kind(self):
        expected = {"workflow": WorkflowPlan, "agent": AgentPreset, "artifact": Artifact}
        if not isinstance(self.content, expected[self.kind]) or not self.title.strip() or not self.project.strip():
            raise ValueError("Invalid asset")
        if isinstance(self.content, AgentPreset) and (
                not self.content.objective.strip() or len(self.content.objective.encode()) > 2000):
            raise ValueError("Invalid preset")
        return self


class Save(Asset):
    operation: Literal["save"]


class RestoreReview(Record):
    revision: int = Field(strict=True, ge=2, le=99)
    digest: str = Field(pattern="^[a-f0-9]{64}$")


class RestoreDocument(RestoreReview):
    workspace_id: UUID
    actor_id: UUID
    id: UUID
    operation: Literal["restore_document"]
    kind: Literal["artifact"]
    source_revision: int = Field(strict=True, ge=1, le=98)
    confirmed: bool = Field(strict=True)


class Version(Asset):
    restore: RestoreReview | None = None
    actor_id: UUID
    created_at: datetime
    published: bool


class Board(Scope):
    operation: Literal["board"]
    kind: Literal["artifact"]
    action: Literal["list","create","read","rename","add","remove","task","move","discard","share","withdraw","delete","propose","accept","dismiss","set_dependencies"]
    replacement: str | None = Field(default=None, max_length=12000, repr=False)
    board: UUID | None = None
    revision: int | None = Field(default=None, strict=True, ge=1, le=2147483647)
    person: UUID | None = None
    title: str | None = Field(default=None, min_length=1, max_length=200)
    item: UUID | None = None
    version: int | None = Field(default=None, ge=1, le=100)
    consent: bool = Field(default=False, strict=True)
    state: Literal["planned","active","done"] | None = None
    due: date | None = None
    command_id: UUID | None = None
    dependencies: list[UUID] | None = Field(default=None, max_length=16)

    @model_validator(mode="after")
    def dependency_command(self):
        if self.action == "set_dependencies":
            if (self.board is None or self.item is None or self.revision is None
                    or self.command_id is None or self.dependencies is None or not self.consent
                    or any(value is not None for value in (
                        self.person, self.title, self.version, self.replacement, self.state, self.due))
                    or len(set(self.dependencies)) != len(self.dependencies) or self.item in self.dependencies):
                raise ValueError("Exact project dependency command and consent required")
            self.dependencies = sorted(self.dependencies, key=str)
        elif self.command_id is not None or self.dependencies is not None:
            raise ValueError("Unexpected project dependency fields")
        return self


class BoardInfo(Record):
    id: UUID
    name: str
    owner_id: UUID
    revision: int


class EditProposal(Record):
    id: UUID
    author: UUID
    artifact: UUID
    version: int
    proposer: UUID
    replacement: str = Field(max_length=12000, repr=False)
    created_at: datetime


class BoardView(Record):
    edits: list[EditProposal] | None = Field(default=None, max_length=12)
    workspace_id: UUID
    actor_id: UUID
    boards: list[BoardInfo] = Field(max_length=100)
    members: list[UUID] | None = Field(default=None, max_length=25)
    tasks: list[BoardTask] | None = Field(default=None, max_length=100)
    artifacts: list[Version] | None = Field(default=None, max_length=20)
    dependency_limit: Literal[16]
    execution_authorized: Literal[False]
    command_id: UUID | None = None
    dependency_receipt: DependencyReceipt | None = None
    reused: bool | None = Field(default=None, strict=True)


def checked_board_dependencies(view: BoardView, body: Board):
    """Validate bounded response identities and exact receipts, not task policy."""
    tasks = view.tasks or []
    task_ids = {task.id for task in tasks}
    if len(task_ids) != len(tasks):
        raise HTTPException(502, "Duplicate project task identity")
    for task in tasks:
        if (set(task.missing_dependencies) != set(task.dependencies) - task_ids
                or not set(task.dependents) <= task_ids or not set(task.reopen_blocked_by) <= task_ids):
            raise HTTPException(502, "Invalid project dependency projection")
    if body.action == "set_dependencies":
        receipt = view.dependency_receipt
        if (receipt is None or view.command_id != body.command_id or view.reused is None
                or (receipt.id, receipt.board, receipt.task, receipt.previous_revision, receipt.dependencies)
                != (body.command_id, body.board, body.item, body.revision, body.dependencies)
                or receipt.revision != receipt.previous_revision + int(receipt.changed)
                or len(view.boards) != 1 or view.boards[0].revision < receipt.revision
                or receipt.created_at.tzinfo is None):
            raise HTTPException(502, "Exact project dependency receipt changed")
        if not view.reused:
            target = next((task for task in tasks if task.id == body.item), None)
            if (target is None or target.dependencies != body.dependencies
                    or view.boards[0].revision != receipt.revision):
                raise HTTPException(502, "Project dependency mutation was not confirmed")
    elif view.command_id is not None or view.dependency_receipt is not None or view.reused is not None:
        raise HTTPException(502, "Unexpected project dependency receipt")
    return view


class InstallationChange(Record):
    id: UUID
    copy_id: UUID
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True,ge=1,le=100)
    copy_revision: int = Field(strict=True,ge=0,le=100)
    fingerprint: str = Field(pattern=r"^[0-9a-f]{64}$")
    operation: Literal["install","upgrade","uninstall","detach"]
    consent: bool = Field(strict=True)
    review_digest: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")


class Installation(Record):
    copy_id: UUID
    kind: Literal["workflow", "agent"]
    publisher: UUID
    source_id: UUID
    source_revision: int = Field(strict=True, ge=1, le=100)
    copy_revision: int = Field(strict=True, ge=1, le=100)
    fingerprint: str = Field(pattern=r"^[0-9a-f]{64}$")
    review_digest: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    manifest: TemplateManifest | None = None
    listing_revision: int | None = Field(default=None, ge=1, le=2147483647)


class Marketplace(Record):
    workspace_id: UUID
    kind: Literal["workflow","agent"]
    operation: Literal["installations"]
    action: Literal["catalog","installed"]
    query: str = Field(default="",max_length=80)
    offset: int = Field(default=0,ge=0,le=30000)
    change: InstallationChange | None = None


class Catalog(Record):
    workspace_id: UUID
    actor_id: UUID
    kind: Literal["workflow","agent"]
    entries: list[dict] = Field(max_length=10)
    history: list[dict] = Field(max_length=50)
    review_before_install: Literal[True]
    execution_authorized: Literal[False]
    command_id: UUID | None = None
    receipt: InstallationReceipt | None = None
    reused: bool | None = Field(default=None, strict=True)


async def marketplace(upstream,headers,actor,body):
    async def page(change):
        view=await rpc(upstream,headers,"template_manager",{
            "p_workspace":str(body.workspace_id),"p_kind":body.kind,"p_action":body.action,
            "p_query":body.query,"p_offset":body.offset,"p_change":change},Catalog)
        if (view.workspace_id,view.actor_id,view.kind)!=(body.workspace_id,actor,body.kind):
            raise HTTPException(502,"Marketplace scope changed")
        if body.change is None:
            if view.command_id is not None or view.receipt is not None or view.reused is not None:
                raise HTTPException(502, "Unexpected installation receipt")
        else:
            command, receipt = body.change, view.receipt
            fields = ("id", "copy_id", "publisher", "source_id", "source_revision", "fingerprint", "review_digest")
            if (view.command_id != command.id or receipt is None or view.reused is None
                    or any(getattr(receipt, field) != getattr(command, field) for field in fields)
                    or receipt.action != command.operation
                    or receipt.copy_revision != command.copy_revision + (1 if command.operation in ("install", "upgrade") else 0)):
                raise HTTPException(502, "Exact installation receipt changed")
        for row in view.entries:
            current=row.get("installation")
            actions=[]
            row.update(actions=actions,compatibility="requires_review",permissions=[],grants_inherited=False)
            if current:
                installed = Installation.model_validate(current)
                if installed.kind != body.kind or installed.manifest is not None and installed.manifest.kind != body.kind:
                    raise HTTPException(502,"Invalid installation")
                actions.append({**{k:current[k] for k in ("copy_id","copy_revision","publisher","source_id",
                    "source_revision","fingerprint")},"operation":"detach" if row.get("changed") else "uninstall"})
            if not row.get("publication"):
                row.update(compatibility="withdrawn")
                continue
            try:
                v=Version.model_validate(row["publication"])
                if v.workspace_id!=body.workspace_id or v.kind!=body.kind or not v.published:
                    raise HTTPException(502,"Invalid publication")
                manifest = TemplateManifest.model_validate(row.get("compatibility_review"))
                if manifest.kind != body.kind:
                    raise HTTPException(502, "Template capability identity changed")
            except ValueError:
                row.update(compatibility="unsupported",publication=None)
                continue
            row["compatibility_review"] = manifest.model_dump(mode="json", by_alias=True)
            row["permissions"] = manifest.permissions
            if not manifest.supported:
                row.update(compatibility="unsupported")
                continue
            if not current or (not row.get("changed") and v.revision>current["source_revision"]
                               and current["copy_revision"]<100):
                actions.append({"operation":"upgrade" if current else "install","publisher":str(v.actor_id),
                    "source_id":str(v.id),"source_revision":v.revision,"fingerprint":row["digest"],
                    "copy_revision":current["copy_revision"] if current else 0,
                    **({"copy_id":current["copy_id"]} if current else {})})
        return view

    if body.change and not body.change.consent:
        raise HTTPException(409, "Confirm the reviewed template operation")
    # The authenticated ledger checks the complete immutable review and command
    # identity. A paginated catalog or recent-history window is not mutation
    # authority and cannot safely decide whether an older command is a replay.
    return await page(body.change.model_dump(mode="json", exclude_none=True) if body.change else None)


class ProfileTable(Record):
    workspace_id: UUID
    operation: Literal["profile_csv"]
    csv: str = Field(min_length=1, max_length=16384, repr=False)


class GroupTable(Record):
    workspace_id: UUID
    operation: Literal["group_csv"]
    csv: str = Field(min_length=1,max_length=16384,repr=False)
    group_by: str = Field(min_length=1,max_length=40)
    measure: str = Field(min_length=1,max_length=40)


Command = Annotated[GroupTable | ProfileTable | Marketplace | TemplateReviewCommand | GovernanceCommand | Delivery | Board | Page | History | Change | Save | ExportDocument | RestoreDocument, Field(discriminator="operation")]


def exact_saved_version(body: Save, actor: UUID, rows: list[Version]) -> Version:
    if len(rows) != 1:
        raise HTTPException(502, "Library save receipt missing")
    row = rows[0]
    if (row.workspace_id != body.workspace_id or row.actor_id != actor or row.kind != body.kind
            or row.id != body.id or row.revision != body.revision + 1
            or (row.title, row.project, row.content) != (body.title, body.project, body.content)
            or row.published):
        raise HTTPException(502, "Library save receipt differs from the reviewed version")
    return row


async def save_library_version(upstream, headers, actor, body: Save, *, recover_creation=False):
    workspace = str(body.workspace_id)
    command = body.model_dump(mode="json", exclude={"workspace_id"}, exclude_none=True)
    try:
        rows = await rpc(upstream, headers, "workspace_library", {
            "p_workspace": workspace, "p_command": command,
        }, list[Version])
        return [exact_saved_version(body, actor, rows)]
    except HTTPException as error:
        # Deterministic private snapshots can race a duplicate confirmation.
        duplicate = recover_creation and body.revision == 0 and error.status_code == 409
        if not duplicate and error.status_code not in (502, 503, 504):
            raise
    # A second save could append another revision. Only recognize the exact
    # requested successor while it is still the newest retained version.
    history = await rpc(upstream, headers, "workspace_library", {
        "p_workspace": workspace,
        "p_command": {"operation": "history", "kind": body.kind, "id": str(body.id), "offset": 0},
    }, list[Version])
    if len(history) > 30 or any(
            (item.workspace_id, item.actor_id, item.id, item.kind)
            != (body.workspace_id, actor, body.id, body.kind) for item in history):
        raise HTTPException(502, "Library history scope changed")
    if any(item.revision > body.revision + 1 for item in history):
        raise HTTPException(409, "A newer version exists. Reopen the library before editing.")
    return [exact_saved_version(body, actor, [item for item in history if item.revision == body.revision + 1])]


async def document_history(upstream, headers, actor, body: History | RestoreDocument):
    """Only a reviewed private document can become a new revision. No client-supplied content."""
    restore = isinstance(body, RestoreDocument)
    if restore and (not body.confirmed or body.actor_id != actor or body.source_revision >= body.revision):
        raise HTTPException(409, "Confirm the earlier version under the reviewing account")
    rows = await rpc(upstream, headers, "document_history", {
        "p_workspace": str(body.workspace_id), "p_id": str(body.id), "p_offset": 0 if restore else body.offset,
        "p_restore": body.model_dump(mode="json", exclude={"operation", "kind", "id", "workspace_id"}) if restore else None,
    }, list[Version])
    if len(rows) > 30 or any(
            row.workspace_id != body.workspace_id or row.actor_id != actor or row.kind != "artifact"
            or row.id != body.id or row.published or row.revision < 1
            or (row.restore and row.restore.revision <= row.revision) for row in rows):
        raise HTTPException(502, "Invalid document history")
    if not restore:
        heads = {row.restore.revision for row in rows if row.restore}
        if (any(a.revision != b.revision + 1 for a, b in zip(rows, rows[1:]))
                or heads and heads != {rows[0].revision + body.offset}):
            raise HTTPException(502, "Inconsistent document revisions")
        return rows
    if (len(rows) != 2 or rows[0].revision != body.source_revision or rows[1].restore
            or rows[0].restore != RestoreReview(revision=body.revision, digest=body.digest)):
        raise HTTPException(502, "Restored source could not be confirmed")
    source = rows[0]
    expected = Save(operation="save", kind="artifact", workspace_id=body.workspace_id, id=body.id,
                    revision=body.revision, title=source.title, project=source.project, content=source.content)
    return [exact_saved_version(expected, actor, rows[1:])]


async def current_export(upstream, headers, actor, body: ExportDocument):
    rows = await rpc(upstream, headers, "workspace_library", {
        "p_workspace": str(body.workspace_id),
        "p_command": {"operation": "history", "kind": "artifact", "id": str(body.id), "offset": 0},
    }, list[Version])
    if len(rows) > 30 or any((item.actor_id, item.workspace_id, item.id, item.kind) != (
            actor, body.workspace_id, body.id, "artifact") for item in rows):
        raise HTTPException(502, "Invalid artifact scope")
    if not rows or rows[0].revision != body.revision or any(row.revision >= body.revision for row in rows[1:]):
        raise HTTPException(409, "Open the current saved artifact before downloading")
    return rows[0]


async def export_document(upstream, headers, actor, body: ExportDocument, authenticated_user):
    """Read the current private version under the caller. Never publish or copy it into storage."""
    import base64
    from hashlib import sha256
    from studio_documents import render_artifact

    item = await current_export(upstream, headers, actor, body)
    if body.format == "xlsx" and item.content.studio == "data":
        await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "cpu_compute")
    data = await asyncio.to_thread(render_artifact, item.title, item.content.text, item.content.studio, body.format)
    if await authenticated_user(upstream, headers) != actor:
        raise HTTPException(403, "Document access changed")
    await authorize_workspace(upstream, headers, body.workspace_id, actor)
    if await current_export(upstream, headers, actor, body) != item:
        raise HTTPException(409, "Document changed during export")
    receipt = DocumentDownload(**body.model_dump(), actor_id=actor, sha256=sha256(data).hexdigest(),
                               data=base64.b64encode(data).decode("ascii"))
    return JSONResponse(receipt.model_dump(mode="json"), headers={"Cache-Control": "no-store"})


def install_library_routes(app, credentials, authenticated_user, client):
    @app.post("/v1/library", response_model=GroupedTable | DataProfile | list[Version] | BoardView | Inbox | Catalog | TemplateReview | GovernanceView | DocumentDownload, response_model_exclude_none=True)
    async def library(body: Command, authorization: Bearer):
        origin, headers = credentials(authorization)
        # Library reads and copying definitions do not start inference or tools.
        # Runtime availability belongs to the later exact execution admission.
        if not local_database(origin):
            raise HTTPException(404, "Local library unavailable")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                if isinstance(body,(ProfileTable,GroupTable)):
                    await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "cpu_compute")
                    try:
                        if isinstance(body,GroupTable):
                            return grouped_csv(body.csv,body.group_by,body.measure)
                        return profile_csv(body.csv)
                    except ValueError:
                        raise HTTPException(422, "Invalid table or CSV limits exceeded") from None
                if isinstance(body, (History, RestoreDocument)) and body.kind == "artifact":
                    return await document_history(upstream, headers, actor, body)
                if isinstance(body, ExportDocument):
                    return await export_document(upstream, headers, actor, body, authenticated_user)
                if isinstance(body, Save):
                    return await save_library_version(upstream, headers, actor, body)
                if isinstance(body, TemplateReviewCommand):
                    review = await review_template(upstream, headers, actor, body)
                    return JSONResponse(review.model_dump(mode="json", by_alias=True), headers={"Cache-Control": "no-store"})
                if isinstance(body, GovernanceCommand):
                    view = await govern_templates(upstream, headers, actor, body)
                    return JSONResponse(view.model_dump(mode="json", by_alias=True), headers={"Cache-Control": "no-store"})
                if isinstance(body, Marketplace):
                    catalog = await marketplace(upstream,headers,actor,body)
                    return JSONResponse(catalog.model_dump(mode="json", by_alias=True), headers={"Cache-Control": "no-store"})
                if isinstance(body, Delivery):
                    if not delivery_enabled():
                        raise HTTPException(404, "Unavailable")
                    inbox = await rpc(upstream, headers, "artifact_delivery", {
                        "p_workspace": str(body.workspace_id),
                        "p_command": body.model_dump(mode="json", exclude_none=True),
                    }, Inbox)
                    if not inbox.matches(body, actor):
                        raise HTTPException(502, "Invalid delivery scope")
                    return inbox
                if isinstance(body, Board):
                    view = await rpc(upstream, headers, "project_board", {
                        "p_workspace": str(body.workspace_id),
                        "p_command": body.model_dump(mode="json", exclude_none=True),
                    }, BoardView)
                    if (view.workspace_id != body.workspace_id or view.actor_id != actor
                            or body.action not in ("list","delete") and
                                (len(view.boards)!=1 or view.boards[0].id!=body.board or actor not in (view.members or []))
                            or any(actor not in (e.author, e.proposer) or
                                   e.author not in (view.members or []) or e.proposer not in (view.members or [])
                                   for e in view.edits or [])
                            or any(row.workspace_id!=body.workspace_id or row.kind!="artifact"
                                   or row.actor_id not in (view.members or []) for row in view.artifacts or [])):
                        raise HTTPException(502, "Invalid project scope")
                    return checked_board_dependencies(view, body)
                rows = await rpc(upstream, headers, "workspace_library", {
                    "p_workspace": str(body.workspace_id),
                    "p_command": body.model_dump(mode="json", exclude={"workspace_id"}, exclude_none=True),
                }, list[Version])
                if len(rows) > 30 or any(
                    row.workspace_id != body.workspace_id or row.kind != body.kind
                    or (not row.published if body.operation == "market" else row.actor_id != actor)
                    or (not isinstance(body, Page) and row.id != body.id)
                    for row in rows
                ):
                    raise HTTPException(502, "Invalid library response")
                return rows
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Library unavailable") from None
