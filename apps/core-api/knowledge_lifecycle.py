"""Exact knowledge lifecycle requests over existing tenant and source ledgers."""
import asyncio
from datetime import datetime, timezone
from hashlib import sha256

import httpx
from fastapi import HTTPException
from fastapi.responses import JSONResponse

from knowledge_lifecycle_contracts import (ExactCitation, KnowledgeLifecycleCommand,
    KnowledgeLifecycleReport, KnowledgeReferences)
from offline_api import Bearer, rpc


def checked_citation(citation: ExactCitation, workspace, actor, *, private_only=False):
    if (citation.workspace_id != workspace or citation.expires_at <= datetime.now(timezone.utc)
            or citation.created_at >= citation.expires_at
            or citation.visibility == "private" and citation.author_id != actor
            or private_only and (citation.visibility != "private" or citation.author_id != actor)
            or citation.end_character - citation.start_character != len(citation.content)
            or sha256(citation.content.encode("utf-8")).hexdigest() != citation.content_digest):
        raise ValueError("Citation source or payload changed")


async def exact_references(upstream, headers, workspace, documents, memories, *, private_only=False, actor=None):
    refs = [{"document_id": str(ref.document_id), "revision": ref.revision, "ordinal": ref.ordinal} for ref in documents]
    ids = [str(memory.id) for memory in memories]
    if len(refs) > 20 or len(ids) > 2:
        raise ValueError("Bounded references required")
    raw = await rpc(upstream, headers, "read_knowledge_references", {
        "p_workspace": str(workspace), "p_documents": refs, "p_memories": ids, "p_private_only": private_only,
    }, dict)
    result = KnowledgeReferences.model_validate(raw)
    if (result.workspace_id != workspace or result.private_only != private_only
            or actor is not None and result.actor_id != actor
            or [(str(row.document_id), row.revision, row.ordinal) for row in result.documents] != [
                (row["document_id"], row["revision"], row["ordinal"]) for row in refs]
            or [str(row.id) for row in result.memories] != ids):
        raise ValueError("Knowledge reference scope changed")
    for citation in result.documents:
        checked_citation(citation, workspace, result.actor_id, private_only=private_only)
    for memory in result.memories:
        if (memory.workspace_id != workspace or memory.expires_at <= datetime.now(timezone.utc)
                or memory.created_at >= memory.expires_at
                or memory.visibility == "private" and memory.author_id != result.actor_id
                or private_only and (memory.visibility != "private" or memory.author_id != result.actor_id)
                or sha256(memory.content.encode("utf-8")).hexdigest() != memory.content_digest):
            raise ValueError("Memory source or payload changed")
    return result


def checked_report(raw, body, actor):
    report = KnowledgeLifecycleReport.model_validate(raw)
    mutation = body.action in ("retention", "forget")
    if ((report.workspace_id, report.actor_id, report.action, report.command_id, report.source_kind, report.source_id) != (
            body.workspace_id, actor, body.action, body.command_id, body.source_kind, body.source_id)
            or report.reused and not mutation or mutation != (report.receipt is not None)
            or (body.action == "citation") != (report.citation is not None)
            or body.action != "list" and (report.sources or report.next_cursor is not None)
            or body.action == "list" and report.source is not None
            or body.action in ("read", "citation") and report.source is None
            or body.action == "forget" and report.source is not None
            or body.action == "retention" and not report.reused and report.source is None):
        raise ValueError("Knowledge lifecycle response changed")
    sources = [*report.sources, *([report.source] if report.source is not None else [])]
    if len({(row.source_kind, row.source_id) for row in report.sources}) != len(report.sources):
        raise ValueError("Duplicate source identity")
    for source in sources:
        if (source.workspace_id != body.workspace_id or source.editable != (source.author_id == actor)
                or source.visibility == "private" and source.author_id != actor
                or source.state == "expired" and source.author_id != actor):
            raise ValueError("Knowledge lifecycle source scope changed")
    if report.source is not None and (report.source.source_kind, report.source.source_id) != (body.source_kind, body.source_id):
        raise ValueError("Knowledge lifecycle returned another source")
    ordered = [(row.created_at, row.source_kind, str(row.source_id)) for row in report.sources]
    if ordered != sorted(ordered, reverse=True) or body.before is not None and any(
            key >= (body.before.created_at, body.before.source_kind, str(body.before.source_id)) for key in ordered):
        raise ValueError("Knowledge cursor ordering changed")
    if report.next_cursor is not None and (len(report.sources) != 50 or (
            report.next_cursor.created_at, report.next_cursor.source_kind, str(report.next_cursor.source_id)) != ordered[-1]):
        raise ValueError("Knowledge pagination binding changed")
    if len({row.command_id for row in report.history}) != len(report.history):
        raise ValueError("Duplicate knowledge history command")
    for receipt in [*report.history, *([report.receipt] if report.receipt is not None else [])]:
        if ((receipt.workspace_id, receipt.actor_id) != (body.workspace_id, actor)
                or receipt.revision != receipt.previous_revision + 1
                or (receipt.action == "forget") != receipt.payload_erased
                or (receipt.action == "retention") != (receipt.expires_at is not None)
                or receipt.expires_at is not None and receipt.expires_at <= receipt.created_at):
            raise ValueError("Knowledge lifecycle history changed")
    if report.receipt is not None:
        receipt = report.receipt
        if ((receipt.command_id, receipt.action, receipt.source_kind, receipt.source_id, receipt.source_digest,
                receipt.previous_revision, receipt.expires_at) != (body.command_id, body.action, body.source_kind,
                body.source_id, body.source_digest, body.expected_revision, body.expires_at)
                or report.source is not None and (report.source.source_digest != receipt.source_digest
                    or report.source.lifecycle_revision < receipt.revision)
                or report.source is not None and report.source.lifecycle_revision == receipt.revision
                    and report.source.expires_at != receipt.expires_at):
            raise ValueError("Exact knowledge lifecycle receipt changed")
    if report.citation is not None:
        citation = report.citation
        checked_citation(citation, body.workspace_id, actor)
        if (report.source is None or citation.document_id != body.source_id or citation.ordinal != body.ordinal
                or citation.revision != report.source.source_digest or citation.author_id != report.source.author_id
                or citation.visibility != report.source.visibility or citation.expires_at != report.source.expires_at):
            raise ValueError("Citation does not match the selected source")
    return raw


def install_knowledge_lifecycle(app, credentials, authenticated_user, client):
    @app.post("/v1/knowledge-lifecycle")
    async def lifecycle(body: KnowledgeLifecycleCommand, authorization: Bearer):
        # Source control remains available when ingestion/model execution is
        # disabled or an execution entitlement is suspended.
        from knowledge_context import authorize_workspace
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                result = await rpc(upstream, headers, "knowledge_lifecycle", {
                    "p_workspace": str(body.workspace_id), "p_action": body.action,
                    "p_command": str(body.command_id) if body.command_id else None, "p_kind": body.source_kind,
                    "p_source": str(body.source_id) if body.source_id else None, "p_digest": body.source_digest,
                    "p_revision": body.expected_revision, "p_ordinal": body.ordinal,
                    "p_expires": body.expires_at.isoformat() if body.expires_at is not None else None,
                    "p_before": body.before.model_dump(mode="json") if body.before is not None else None,
                    "p_consent": body.consent,
                }, dict)
                result = checked_report(result, body, actor)
        except (ValueError, KeyError, TypeError):
            raise HTTPException(502, "Knowledge response could not be bound to this request") from None
        except TimeoutError:
            raise HTTPException(504, "Knowledge command outcome is unknown; retain the same command identity") from None
        except httpx.HTTPError:
            raise HTTPException(503, "Knowledge service unavailable; retain the same command identity") from None
        if body.action in ("retention", "forget"):
            from redis_coordination import signal_job
            await signal_job()
        return JSONResponse(result, headers={"Cache-Control": "no-store"})
