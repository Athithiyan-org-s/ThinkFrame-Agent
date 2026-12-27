"""Private, explicit Studio snapshots of verified objective results."""
import json
from hashlib import sha256
from uuid import UUID

from fastapi import HTTPException

from library_api import Artifact, Save, save_library_version


def reviewed_copy(view, *, references=False):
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
    plain = _document(view, view, "objective-studio-v1", source, text)
    if not plain or not answer or not view.get("citation_review") or execution.get("graph_revision") is None:
        return None if references else plain

    # Keep the original identity and size limit for plain copies. Source
    # IDs outlive the run only when the owner confirms the second offer.
    combined = text + "\n\nSource references\n" + "\n".join(view["citation_review"])
    target = {}
    annotated = _document(view, target, "objective-references-v1", source, combined)
    if annotated:
        view["reference_copy"] = target["studio_copy"]
    else:
        view["reference_copy_notice"] = "A copy with source references exceeds the document limit."
    return annotated if references else plain


def _document(view, target, schema, source, text):
    size = len(text.encode())
    ceiling = (view["intake"].get("ceilings") or {}).get("artifact_bytes")
    if ("\x00" in text or size > min(ceiling or 12000, 12000)
            or len(json.dumps({"studio": "documents", "text": text}, ensure_ascii=False).encode()) > 32000):
        target["studio_notice"] = "The full result exceeds the objective or Studio limits. No copy was made."
        return None

    identity = [schema, view["workspace_id"], view["actor_id"], view["id"], view["version"], *source, text]
    digest = sha256(json.dumps(identity, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
    key = UUID(hex=digest[:32], version=4)
    title = f"Objective {view['id'][:8]} · v{view['version']} · {digest[:8]}"
    target["studio_copy"] = {"id": str(key), "title": title, "digest": digest, "bytes": size, "saved": False}
    return Save(operation="save", kind="artifact", workspace_id=view["workspace_id"], id=key, revision=0,
                project="Objectives", title=title, content=Artifact(studio="documents", text=text))


async def tool_copies(upstream, headers, actor, view, command, snapshot, results, remaining, recovery_final):
    """Rebuild copy offers only for the current, fully linked attempt."""
    requested = command.operation == "save_tool_result"
    selected = None
    request = snapshot.request or {}
    if (results and results.linked and snapshot.activity and snapshot.activity.version == command.version
            and request.get("objective_version") == command.version and request.get("cancel_requested") is False
            and request.get("job_state") == "succeeded" and request.get("execution_status") == "executed"):
        for item in results.outputs:
            if item["plan"] != str(snapshot.activity.plan_id) or not (item["publishable"] or item["receipt"]):
                continue
            source = [request["id"], item["plan"], item["id"], item["version"], item["digest"]]
            document = _document(view, item, "tool-studio-v1", source, item["title"] + "\n\n" + item["answer"])
            if requested and document and item["id"] == str(command.artifact_id):
                selected = document, item["studio_copy"]
        if recovery_final and results.final and remaining and remaining.get("overview"):
            # Select the recovery artifact through the original objective only.
            # Neither individual artifact digest authorizes this derived copy.
            report = {"id": str(recovery_final.id)}
            source = [request["id"], remaining["draft"], remaining["digest"]]
            for artifact in (results.final, recovery_final):
                source.extend([str(artifact.plan_id), str(artifact.id), artifact.version, artifact.content_digest])
            document = _document(view, report, "recovery-studio-v1", source, remaining["overview"])
            remaining["report"] = report
            if requested and document and report["id"] == str(command.artifact_id):
                if selected:
                    raise HTTPException(409, "Review the result identity again")
                selected = document, report["studio_copy"]
    if not requested:
        return
    if not selected or not command.confirmed or selected[1]["digest"] != command.digest:
        raise HTTPException(409, "Review the current sandbox result before saving")
    document, offer = selected
    await save_library_version(upstream, headers, actor, document, recover_creation=True)
    offer["saved"] = True


async def retain_copy(upstream, headers, actor, view, body, document):
    offer = view.get("reference_copy" if body.operation == "save_referenced_answer" else "studio_copy")
    if (not document or not offer or not body.confirmed or body.actor_id != actor
            or body.version != view["version"] or body.digest != offer["digest"]):
        raise HTTPException(409, "Read and review the current released result before saving")
    await save_library_version(upstream, headers, actor, document, recover_creation=True)
    offer["saved"] = True
