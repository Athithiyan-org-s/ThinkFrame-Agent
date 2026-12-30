"""Private, explicit Studio snapshots of verified objective results."""
import asyncio
import json
from hashlib import sha256
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import Field

from library_api import Artifact, Record, Save, save_library_version
from offline_api import rpc


class CopyState(Record):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=100)
    title: str | None
    digest: str | None


class CopyStatus(Record):
    workspace_id: UUID
    actor_id: UUID
    copies: list[CopyState] = Field(max_length=14)


async def restore_copies(upstream, headers, actor, offers, *, tool_receipt=False):
    """Reconcile unconfirmed offers only. A successful save has its own exact receipt."""
    pending = {doc.id: (target, key, doc) for target, key, doc in offers if not target[key]["saved"]}
    if not pending or len(pending) > 14:
        return
    workspace = next(iter(pending.values()))[2].workspace_id
    try:
        async with asyncio.timeout(2):
            status = await rpc(upstream, headers, "objective_copy_status", {
                "p_workspace": str(workspace), "p_ids": [str(key) for key in pending],
            }, CopyStatus)
    except (HTTPException, TimeoutError, httpx.HTTPError):
        # A status outage must neither hide released output nor acknowledge a save.
        return
    ids = {row.id for row in status.copies}
    if (status.workspace_id != workspace or str(status.actor_id) != str(actor)
            or len(ids) != len(status.copies) or not ids.issubset(pending)):
        return
    for row in status.copies:
        target, key, document = pending[row.id]
        exact = (row.revision == 1 and row.title == document.title
                 and row.digest == sha256(document.content.text.encode()).hexdigest())
        if exact and not tool_receipt:
            target[key]["saved"] = True
            continue
        # Tool command clients require exactly one saved receipt for the requested
        # artifact. Display earlier saves as notices until the next full review.
        del target[key]
        notice = "reference_copy_notice" if key == "reference_copy" else "studio_notice"
        target[notice] = (f"{document.title} is already saved privately in Studio under Objectives."
                          if exact else f"{document.title} differs in Studio. Open the library to review it.")


def reviewed_copy(view, *, references=False, offers=None):
    """Build from server-projected output only. Bind the notice as part of the document."""
    execution = view.get("execution") or {}
    intake = view.get("intake")
    if (not intake or not isinstance(execution, dict) or view.get("execution_authorized") is not False
            or type(view.get("version")) is not int or execution.get("graph_active", 0) != 0
            or execution.get("cancellation_requested") is not False
            or execution.get("state") != "succeeded" or view.get("state") != "admitted"):
        return None
    answer, tool = view.get("synthesis_output"), view.get("sandbox_output")
    if bool(answer) == bool(tool):
        return None
    label = view.get("synthesis_notice") if answer else "Sandbox result"
    if not label:
        return None
    text = label + "\n\n" + (answer or tool)
    source = [execution.get("proposal_id"), execution.get("deadline"),
              execution.get("graph_revision"), execution.get("graph_digest")]
    plain = _document(view, view, "objective-studio-v1", source, text, offers)
    if not plain or not answer or not view.get("citation_review") or execution.get("graph_revision") is None:
        return None if references else plain

    # Keep the original identity and size limit for plain copies. Source
    # IDs outlive the run only when the owner confirms the second offer.
    combined = text + "\n\nSource references\n" + "\n".join(view["citation_review"])
    annotated = _document(view, view, "objective-references-v1", source, combined, offers, key="reference_copy")
    return annotated if references else plain


def _document(view, target, schema, source, text, offers, *, key="studio_copy"):
    size = len(text.encode())
    ceiling = (view["intake"].get("ceilings") or {}).get("artifact_bytes")
    if ("\x00" in text or size > min(ceiling or 12000, 12000)
            or len(json.dumps({"studio": "documents", "text": text}, ensure_ascii=False).encode()) > 32000):
        if key == "reference_copy":
            target["reference_copy_notice"] = "A copy with source references exceeds the document limit."
        else:
            target["studio_notice"] = "The full result exceeds the objective or Studio limits. No copy was made."
        return None

    identity = [schema, view["workspace_id"], view["actor_id"], view["id"], view["version"], *source, text]
    digest = sha256(json.dumps(identity, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
    identity_id = UUID(hex=digest[:32], version=4)
    title = f"Objective {view['id'][:8]} · v{view['version']} · {digest[:8]}"
    target[key] = {"id": str(identity_id), "title": title, "digest": digest, "bytes": size, "saved": False}
    document = Save(operation="save", kind="artifact", workspace_id=view["workspace_id"], id=identity_id,
                    revision=0, project="Objectives", title=title, content=Artifact(studio="documents", text=text))
    if offers is not None:
        offers.append((target, key, document))
    return document


async def tool_copies(upstream, headers, actor, view, command, snapshot, results, remaining, recovery_final):
    """Rebuild copy offers only for the current, fully linked attempt."""
    requested = command.operation == "save_tool_result"
    offers = []
    selected = None
    request = snapshot.request or {}
    if (results and results.linked and snapshot.activity and snapshot.activity.version == command.version
            and request.get("objective_version") == command.version and request.get("cancel_requested") is False
            and request.get("job_state") == "succeeded" and request.get("execution_status") == "executed"):
        for item in results.outputs:
            if item["plan"] != str(snapshot.activity.plan_id) or not (item["publishable"] or item["receipt"]):
                continue
            source = [request["id"], item["plan"], item["id"], item["version"], item["digest"]]
            document = _document(view, item, "tool-studio-v1", source, item["title"] + "\n\n" + item["answer"], offers)
            if requested and document and item["id"] == str(command.artifact_id):
                selected = document, item["studio_copy"]
        if recovery_final and results.final and remaining and remaining.get("overview"):
            # Select the recovery artifact through the original objective only.
            # Neither individual artifact digest authorizes this derived copy.
            report = {"id": str(recovery_final.id)}
            source = [request["id"], remaining["draft"], remaining["digest"]]
            for artifact in (results.final, recovery_final):
                source.extend([str(artifact.plan_id), str(artifact.id), artifact.version, artifact.content_digest])
            document = _document(view, report, "recovery-studio-v1", source, remaining["overview"], offers)
            remaining["report"] = report
            if requested and document and report["id"] == str(command.artifact_id):
                if selected:
                    raise HTTPException(409, "Review the result identity again")
                selected = document, report["studio_copy"]
    if not requested:
        if request.get("has_library_items") is True:
            await restore_copies(upstream, headers, actor, offers)
        return
    if not selected or not command.confirmed or selected[1]["digest"] != command.digest:
        raise HTTPException(409, "Review the current sandbox result before saving")
    document, offer = selected
    await save_library_version(upstream, headers, actor, document, recover_creation=True)
    offer["saved"] = True
    if request.get("has_library_items") is True:
        await restore_copies(upstream, headers, actor, offers, tool_receipt=True)


async def retain_copy(upstream, headers, actor, view, body, document):
    offer = view.get("reference_copy" if body.operation == "save_referenced_answer" else "studio_copy")
    if (not document or not offer or not body.confirmed or body.actor_id != actor
            or body.version != view["version"] or body.digest != offer["digest"]):
        raise HTTPException(409, "Read and review the current released result before saving")
    await save_library_version(upstream, headers, actor, document, recover_creation=True)
    offer["saved"] = True
