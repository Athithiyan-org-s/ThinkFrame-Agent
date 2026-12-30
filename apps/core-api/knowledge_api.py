"""Caller-authenticated document and memory commands, no provider transport."""
import asyncio
import csv
from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from document_intelligence import DocumentProcessor
from knowledge_index_review import IndexReview, IndexReceipt
from knowledge_ingestion import structured_text, extract_chunks, offline_embedding, OFFLINE_EMBEDDING_VERSION
from offline_api import Bearer, rpc
from offline_contracts import offline_enabled
from semantic_embeddings import semantic_enabled, embedding_version, embed


class KnowledgeCommand(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID


class KnowledgeList(KnowledgeCommand):
    operation: Literal["documents", "ingests", "memories", "filing"]


class OfficePreview(KnowledgeCommand):
    operation: Literal["office_preview"]
    include_images: bool = Field(default=False,strict=True)
    kind: Literal["docx", "odt", "pdf", "png", "xlsx", "xlsx_csv", "pptx", "ods", "odp"]
    content: str = Field(min_length=1, max_length=43692, repr=False)


class KnowledgeIngest(KnowledgeCommand):
    operation: Literal["ingest"]
    id: UUID
    title: str = Field(min_length=1, max_length=160)
    visibility: Literal["private", "workspace"]
    media_type: Literal["text/plain", "text/markdown", "text/csv", "application/json"]
    content: str = Field(min_length=1, max_length=32768, repr=False)


class KnowledgeReindex(KnowledgeCommand):
    operation: Literal["reindex"]
    id: UUID
    document_id: UUID


class KnowledgeSearch(KnowledgeCommand):
    operation: Literal["search"]
    query: str = Field(min_length=1, max_length=256)
    collection: str | None = Field(default=None, min_length=1, max_length=80)
    method: Literal["text", "vector", "hybrid"] = "text"


class KnowledgeRemember(KnowledgeCommand):
    operation: Literal["remember"]
    content: str = Field(min_length=1, max_length=1024, repr=False)
    visibility: Literal["private", "workspace"]
    retention_days: int = Field(ge=1, le=90)


class KnowledgeReplace(KnowledgeCommand):
    operation: Literal["replace_memory"]
    id: UUID
    content: str = Field(min_length=1, max_length=1024, repr=False)
    visibility: Literal["private", "workspace"]
    expires_at: datetime


class FileDocument(KnowledgeCommand):
    operation: Literal["file"]
    document_id: UUID
    collection: str | None = Field(min_length=1, max_length=80)


class KnowledgeForget(KnowledgeCommand):
    operation: Literal["forget_document", "forget_memory"]
    id: UUID


class KnowledgeConsolidate(KnowledgeCommand):
    """Review duplicate memories and similar documents without modifying sources."""
    operation: Literal["consolidate"]
    similarity_threshold: float = Field(default=0.85, strict=True, ge=0, le=1)
    max_results: int = Field(default=50, strict=True, ge=1, le=200)


class KnowledgeInvalidate(KnowledgeCommand):
    """Clear only the reviewed publication, retaining the document and keyword index."""
    operation: Literal["invalidate_index"]
    document_id: UUID
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    publication_id: UUID
    confirm: bool = Field(strict=True)


Command = Annotated[OfficePreview | FileDocument | KnowledgeList | KnowledgeIngest | KnowledgeReindex | KnowledgeSearch | KnowledgeRemember | KnowledgeReplace | KnowledgeForget | KnowledgeConsolidate | KnowledgeInvalidate,
                    Field(discriminator="operation")]


class KnowledgeRecord(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Filing(KnowledgeRecord):
    document_id: UUID
    collection: str = Field(min_length=1, max_length=80)


class Document(KnowledgeRecord):
    id: UUID
    title: str = Field(max_length=160)
    visibility: Literal["private", "workspace"]
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    created_at: datetime
    expires_at: datetime


class IngestStatus(KnowledgeRecord):
    id: UUID
    document_id: UUID
    state: Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]


class Citation(KnowledgeRecord):
    document_id: UUID
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    ordinal: int = Field(ge=0,le=511)
    start_character: int = Field(ge=0,le=262143)
    content: str = Field(max_length=1024,repr=False)
    distance: float | None = Field(default=None,ge=0,le=1)


class Memory(KnowledgeRecord):
    id: UUID
    author_id: UUID
    content: str = Field(max_length=1024,repr=False)
    visibility: Literal["private", "workspace"]
    created_at: datetime
    expires_at: datetime


class KnowledgeResponse(KnowledgeRecord):
    operation: Literal["office_preview","filing","file","documents","ingests","memories","ingest","reindex","search","remember","replace_memory","forget_document","forget_memory","consolidate","invalidate_index"]
    data: list[Filing] | list[Document] | list[IngestStatus] | list[Citation] | list[Memory] | IngestStatus | IndexReview | IndexReceipt | UUID | bool | str


async def search_parameters(query,method,collection,*,allow_offline=False):
    params={"p_limit":20}
    if method=="text":
        name="search_knowledge_documents"
        params["p_query"]=query
    else:
        if semantic_enabled():
            vector=(await embed([query],query=True))[0]
            version=embedding_version()
        elif allow_offline and offline_enabled():
            vector=offline_embedding(query)
            version=OFFLINE_EMBEDDING_VERSION
        else:
            raise HTTPException(404,"Semantic retrieval is disabled")
        if not any(vector):
            raise HTTPException(400,"Search requires a nonzero query embedding")
        name="match_knowledge_chunks"
        params.update(p_embedding=vector,p_version=version)
        if method == "hybrid":
            params.update(p_query=query, p_collection=collection)
            return "search_hybrid_knowledge", params
    if collection is not None:
        params["p_collection"]=collection
        name="search_filed_documents" if method=="text" else "match_filed_chunks"
    return name,params


def install_knowledge_routes(app,credentials,authenticated_user,client):
    @app.post("/v1/knowledge",response_model=KnowledgeResponse)
    async def knowledge_command(body: Command,authorization: Bearer):
        if not (offline_enabled() or semantic_enabled()):
            raise HTTPException(404,"NOT_FOUND")
        origin,headers=credentials(authorization)
        params={"p_workspace":str(body.workspace_id)}
        op=body.operation
        try:
            deadline = 70 if isinstance(body, KnowledgeSearch) and body.method != "text" else 10
            async with asyncio.timeout(deadline),client(origin) as upstream:
                actor = await authenticated_user(upstream,headers)
                if isinstance(body, OfficePreview):
                    from knowledge_context import authorize_workspace
                    from workspace_entitlements import require_execution_entitlement
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
                    if body.kind == "xlsx_csv":
                        await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "cpu_compute")
                    text = await DocumentProcessor.extract_preview(body.kind, body.content, body.include_images)
                    if body.kind == "xlsx_csv":
                        from local_tasks import profile_csv
                        try:
                            profile_csv(text)
                        except ValueError:
                            raise HTTPException(422, "Use a bounded table with unique headers in the first visible sheet") from None
                    if await authenticated_user(upstream, headers) != actor:
                        raise HTTPException(403, "Preview access changed")
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
                    return KnowledgeResponse(operation=op, data=text)
                if isinstance(body,KnowledgeList):
                    name,shape={
                        "filing":("list_knowledge_filing",list[Filing]),
                        "documents":("list_knowledge_documents",list[Document]),
                        "ingests":("list_knowledge_ingests",list[IngestStatus]),
                        "memories":("list_knowledge_memories",list[Memory])
                    }[op]
                elif isinstance(body, FileDocument):
                    name, shape = "file_knowledge_document", bool
                    params.update(p_document=str(body.document_id), p_collection=body.collection)
                elif isinstance(body,KnowledgeIngest):
                    raw=body.content.encode("utf-8")
                    if len(raw)>32768:
                        raise HTTPException(400,"Document exceeds 32 KiB acceptance bound")
                    try:
                        media, raw = structured_text(body.media_type, body.content)
                        chunks = extract_chunks(body.id, media, raw)
                    except (ValueError, csv.Error, RecursionError):
                        raise HTTPException(400,"Invalid document") from None
                    name,shape="queue_knowledge_ingest",IngestStatus
                    params.update(p_id=str(body.id),p_title=body.title,p_visibility=body.visibility,
                                  p_media_type=media,p_chunks=[c.text for c in chunks])
                elif isinstance(body,KnowledgeReindex):
                    if not semantic_enabled():
                        raise HTTPException(404,"NOT_FOUND")
                    name,shape="queue_knowledge_reindex",IngestStatus
                    params.update(p_id=str(body.id),p_document=str(body.document_id))
                elif isinstance(body,KnowledgeSearch):
                    if body.method != "text":
                        from knowledge_context import authorize_workspace
                        from workspace_entitlements import require_execution_entitlement
                        await authorize_workspace(upstream, headers, body.workspace_id, actor)
                        await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
                    name,search=await search_parameters(body.query,body.method,body.collection,allow_offline=True)
                    params.update(search)
                    shape=list[Citation]
                elif isinstance(body, KnowledgeReplace):
                    if body.expires_at.utcoffset() is None or not body.content.strip():
                        raise HTTPException(400, "Invalid preference")
                    name, shape = "replace_preference", UUID
                    params.update(p_memory=str(body.id), p_content=body.content,
                                  p_visibility=body.visibility, p_expires=body.expires_at.isoformat())
                elif isinstance(body,KnowledgeRemember):
                    name,shape="remember_preference",UUID
                    params.update(p_content=body.content,p_visibility=body.visibility,p_retention_days=body.retention_days)
                elif isinstance(body, KnowledgeForget) and op == "forget_document":
                    name, shape = "forget_knowledge_document", bool
                    params["p_document"] = str(body.id)
                elif isinstance(body, KnowledgeForget) and op == "forget_memory":
                    name, shape = "forget_preference", bool
                    params["p_memory"] = str(body.id)
                elif isinstance(body, (KnowledgeConsolidate, KnowledgeInvalidate)):
                    if not semantic_enabled():
                        raise HTTPException(404, "NOT_FOUND")
                    if isinstance(body, KnowledgeInvalidate) and not body.confirm:
                        raise HTTPException(400, "Review and confirm the index change")
                    from knowledge_context import authorize_workspace
                    from workspace_entitlements import require_execution_entitlement
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)
                    await require_execution_entitlement(upstream, headers, body.workspace_id, actor, "knowledge")
                    params["p_actor"] = str(actor)
                    if isinstance(body, KnowledgeConsolidate):
                        params.update(p_threshold=body.similarity_threshold, p_max_results=body.max_results)
                        data = await rpc(upstream, headers, "consolidate_knowledge", params, IndexReview)
                        if len(data.matches) > body.max_results or any(
                            item.similarity + 1e-7 < body.similarity_threshold for item in data.matches
                        ):
                            raise HTTPException(502, "Invalid review bounds")
                    else:
                        params.update(p_document=str(body.document_id), p_revision=body.revision,
                                      p_publication=str(body.publication_id), p_confirm=True)
                        data = await rpc(upstream, headers, "invalidate_reviewed_knowledge_index", params, IndexReceipt)
                        if (data.document_id, data.revision, data.publication_id) != (
                            body.document_id, body.revision, body.publication_id
                        ):
                            raise HTTPException(502, "Index receipt changed")
                    if data.workspace_id != body.workspace_id or data.actor_id != actor:
                        raise HTTPException(502, "Index scope changed")
                    return KnowledgeResponse(operation=op, data=data)
                else:
                    raise HTTPException(400, "Unsupported knowledge operation")
                data=await rpc(upstream,headers,name,params,shape)
                if isinstance(data,list) and len(data)>(20 if op=="search" else 100):
                    raise HTTPException(502,"Invalid bounded result")
                if isinstance(body,(KnowledgeIngest,KnowledgeReindex)) and data.id!=body.id:
                    raise HTTPException(502,"Invalid job binding")
                if isinstance(body,KnowledgeReindex) and data.document_id!=body.document_id:
                    raise HTTPException(502,"Invalid document binding")
                return KnowledgeResponse(operation=op,data=data)
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError):
            raise HTTPException(503,"Knowledge service unavailable") from None
