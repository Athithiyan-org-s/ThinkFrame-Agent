"""Caller-bound knowledge visibility shared by local and hosted preview paths."""
from datetime import UTC, datetime

from fastapi import HTTPException
from knowledge_api import Document, Memory
from knowledge_lifecycle import exact_references
from offline_api import rpc


async def authorize_workspace(upstream, headers, workspace_id, user_id):
    response = await upstream.get("/rest/v1/workspace_members", headers=headers, params={
        "select": "workspace_id,user_id,role,status",
        "workspace_id": f"eq.{workspace_id}", "user_id": f"eq.{user_id}",
        "status": "eq.active", "limit": "2",
    })
    if response.status_code != 200:
        raise HTTPException(403, "Forbidden")
    rows = response.json()
    if (not isinstance(rows, list) or len(rows) != 1
            or not isinstance(rows[0], dict)
            or rows[0].get("workspace_id") != str(workspace_id)
            or rows[0].get("user_id") != str(user_id)
            or rows[0].get("status") != "active"
            or rows[0].get("role") not in {"owner", "admin", "manager", "member"}):
        raise HTTPException(403, "Forbidden")


def live_rows(rows, *, maximum=100):
    now = datetime.now(UTC)
    if len(rows) > maximum or len({row.id for row in rows}) != len(rows):
        raise ValueError("Invalid knowledge result")
    if any(row.expires_at.utcoffset() is None for row in rows):
        raise ValueError("Invalid knowledge expiry")
    return {row.id: row for row in rows if row.expires_at > now}


async def visible_context(upstream, headers, workspace, *, documents, memories):
    params = {"p_workspace": str(workspace)}
    docs = live_rows(await rpc(upstream, headers, "list_knowledge_documents", params, list[Document])) if documents else {}
    mems = live_rows(await rpc(upstream, headers, "list_knowledge_memories", params, list[Memory])) if memories else {}
    return docs, mems


async def documents_for_references(upstream, headers, workspace, references, *, private_only=False, actor=None):
    resolved = await exact_references(upstream, headers, workspace, references, [], private_only=private_only, actor=actor)
    docs = {}
    for expected, row in zip(references, resolved.documents, strict=True):
        if (hasattr(expected, "content") and expected.content != row.content
                or hasattr(expected, "start_character") and expected.start_character != row.start_character):
            raise HTTPException(403, "Knowledge citation changed")
        docs[row.document_id] = Document(id=row.document_id, title=row.title, visibility=row.visibility,
            revision=row.revision, created_at=row.created_at, expires_at=row.expires_at)
    return docs


async def confirm_context(upstream, headers, workspace, references, memories, *, private_only=False):
    # Exact identities remain resolvable outside the newest list page. This
    # rechecks current scope, source revision, chunk offsets and full digest;
    # a failed confirmation never reruns a model or broadens context transfer.
    resolved = await exact_references(upstream, headers, workspace, references, memories, private_only=private_only)
    mems = {row.id: Memory(id=row.id, author_id=row.author_id, content=row.content, visibility=row.visibility,
        created_at=row.created_at, expires_at=row.expires_at) for row in resolved.memories}
    if any(mems.get(memory.id) != memory for memory in memories):
        raise HTTPException(403, "Memory access changed")


