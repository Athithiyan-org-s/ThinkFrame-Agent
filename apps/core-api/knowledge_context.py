"""Caller-bound knowledge visibility shared by local and hosted preview paths."""
from datetime import UTC, datetime

from caller_identity import require_workspace_role
from fastapi import HTTPException
from knowledge_api import Document, Memory
from knowledge_lifecycle import exact_references
from offline_api import rpc


async def authorize_workspace(upstream, headers, workspace_id, user_id):
    await require_workspace_role(upstream, headers, workspace_id, user_id, ("owner", "admin", "manager", "member"))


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




def rank_memories(rows, question, actor):
    """Prefer distinctive matching terms, then recency, within the visible page."""
    from collections import Counter
    import math
    import re
    import unicodedata

    def terms(text):
        return set(re.findall(r"[^\W_]{2,}", unicodedata.normalize("NFKC", text).casefold()))

    query = terms(question)
    indexed = []
    counts = Counter()
    seen = set()
    for row in sorted(rows, key=lambda item: (item.created_at, str(item.id)), reverse=True):
        if row.visibility == "private" and row.author_id != actor:
            raise HTTPException(403, "Invalid memory visibility")
        normalized = " ".join(row.content.split())
        if not normalized or normalized in seen:
            continue
        seen.add(normalized)
        overlap = query & terms(normalized)
        counts.update(overlap)
        indexed.append((row, overlap))
    weights = {word: math.log1p(len(indexed) / n) for word, n in counts.items()}
    indexed.sort(key=lambda item: math.fsum(weights[word] for word in item[1]), reverse=True)
    return [row for row, _ in indexed]
