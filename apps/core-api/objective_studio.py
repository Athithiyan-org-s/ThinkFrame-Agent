"""Private, explicit Studio snapshots of verified objective results."""
import json
from hashlib import sha256
from uuid import UUID

from fastapi import HTTPException

from library_api import Artifact, Save, save_library_version


def reviewed_copy(view):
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
    size = len(text.encode())
    ceiling = (intake.get("ceilings") or {}).get("artifact_bytes")
    if ("\x00" in text or size > min(ceiling or 12000, 12000)
            or len(json.dumps({"studio": "documents", "text": text}, ensure_ascii=False).encode()) > 32000):
        view["studio_notice"] = "The full result exceeds the objective or Studio limits. No copy was made."
        return None

    identity = ["objective-studio-v1", view["workspace_id"], view["actor_id"], view["id"],
                view["version"], execution.get("proposal_id"), execution.get("deadline"),
                execution.get("graph_revision"), execution.get("graph_digest"), text]
    digest = sha256(json.dumps(identity, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
    key = UUID(hex=digest[:32], version=4)
    title = f"Objective {view['id'][:8]} · v{view['version']} · {digest[:8]}"
    view["studio_copy"] = {"id": str(key), "title": title, "digest": digest, "bytes": size, "saved": False}
    return Save(operation="save", kind="artifact", workspace_id=view["workspace_id"], id=key, revision=0,
                project="Objectives", title=title, content=Artifact(studio="documents", text=text))


async def retain_copy(upstream, headers, actor, view, body, document):
    offer = view.get("studio_copy")
    if (not document or not offer or not body.confirmed or body.actor_id != actor
            or body.version != view["version"] or body.digest != offer["digest"]):
        raise HTTPException(409, "Read and review the current released result before saving")
    await save_library_version(upstream, headers, actor, document, recover_creation=True)
    offer["saved"] = True
