"""Document and artifact intelligence for Phase 15/25.

Supports approved formats:
- PDF, DOCX, XLSX, PPTX, ODT, ODS, ODP, TXT, Markdown, CSV, JSON, HTML, Source code
- Images, Audio, Video

Implements:
- Document reading, content extraction, structured analysis
- Document editing, format conversion, document generation
- Table creation, spreadsheet processing, formula generation
- Presentation creation, report generation, template application
- File preview, artifact download, artifact version history
- Artifact replacement, artifact ownership, artifact sharing controls
- Publication evidence

Local draft helpers are process-local. Published records belong to the PostgreSQL ledger.
No Ollama dependency. No production inference transport.
"""
import asyncio
import base64
import csv
import hashlib
import io
import json
import os
import re
from copy import deepcopy
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field, replace
from datetime import datetime, timezone
from enum import StrEnum
from typing import Literal
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field


class DocumentFormat(StrEnum):
    pdf = "pdf"
    docx = "docx"
    odt = "odt"
    ods = "ods"
    odp = "odp"
    xlsx = "xlsx"
    pptx = "pptx"
    txt = "txt"
    markdown = "markdown"
    csv = "csv"
    json = "json"
    html = "html"
    source_code = "source_code"
    image = "image"
    audio = "audio"
    video = "video"


class ArtifactType(StrEnum):
    document = "document"
    spreadsheet = "spreadsheet"
    presentation = "presentation"
    report = "report"
    chart = "chart"
    diagram = "diagram"
    code_artifact = "code_artifact"
    media = "media"
    template = "template"


class ProcessingOperation(StrEnum):
    read = "read"
    extract = "extract"
    edit = "edit"
    convert = "convert"
    generate = "generate"
    create_table = "create_table"
    process_spreadsheet = "process_spreadsheet"
    generate_formula = "generate_formula"
    create_presentation = "create_presentation"
    generate_report = "generate_report"
    apply_template = "apply_template"
    preview = "preview"
    download = "download"
    version_history = "version_history"
    replace = "replace"
    ownership = "ownership"
    share = "share"
    publish = "publish"


@dataclass(frozen=True)
class DocumentMetadata:
    document_id: str
    format: DocumentFormat
    title: str
    size_bytes: int
    content_hash: str
    page_count: int | None = None
    word_count: int | None = None
    created_at: datetime | None = None
    modified_at: datetime | None = None
    author: str | None = None


@dataclass(frozen=True)
class ExtractedContent:
    text: str
    tables: list[list[list[str]]] | None = None
    images: list[dict] | None = None
    metadata: DocumentMetadata | None = None
    structure: dict | None = None


@dataclass(frozen=True)
class Artifact:
    artifact_id: str
    artifact_type: ArtifactType
    format: DocumentFormat
    title: str
    content: str | bytes
    size_bytes: int
    content_hash: str
    workspace_id: str
    owner_id: str
    version: int = 1
    parent_artifact_id: str | None = None
    created_at: datetime | None = None
    updated_at: datetime | None = None
    metadata: dict = field(default_factory=dict)
    provenance: dict = field(default_factory=dict)
    visibility: Literal["private", "workspace", "public"] = "private"
    tags: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class ArtifactVersion:
    artifact_id: str
    version: int
    content_hash: str
    content: str | bytes
    size_bytes: int
    created_at: datetime
    created_by: str
    change_description: str | None = None


class DocumentProcessor:
    """Processes documents for reading, extraction, editing, and conversion."""

    BINARY_FORMATS = {
        DocumentFormat.pdf, DocumentFormat.docx, DocumentFormat.xlsx, DocumentFormat.pptx,
        DocumentFormat.odt, DocumentFormat.ods, DocumentFormat.odp,
    }
    SUPPORTED_FORMATS = BINARY_FORMATS | {
        DocumentFormat.txt, DocumentFormat.markdown, DocumentFormat.csv,
        DocumentFormat.json, DocumentFormat.html, DocumentFormat.source_code,
    }

    @staticmethod
    async def extract_preview(kind: str, encoded: str, include_images: bool = False) -> str:
        """Use only the bounded converter and OCR services enabled for this installation."""
        from knowledge_ingestion import isolated_office_preview, pdf_text

        if not 1 <= len(encoded) <= 43692:
            raise HTTPException(400, "Invalid document size")
        try:
            if kind == "png":
                if os.getenv("THINKFRAME_PNG_OCR") != "true":
                    raise HTTPException(404, "Image recognition disabled")
                return await pdf_text(encoded, recognize=True)
            if kind == "pdf":
                if os.getenv("THINKFRAME_PDF_PREVIEW") != "true":
                    raise HTTPException(404, "PDF preview disabled")
                return await pdf_text(encoded, scan_pdf=os.getenv("THINKFRAME_PDF_OCR") == "true")
            images = include_images and kind in ("docx", "odt", "pptx")
            if images and os.getenv("THINKFRAME_PNG_OCR") != "true":
                raise HTTPException(404, "Embedded image recognition disabled")
            return await isolated_office_preview(kind, encoded, images)
        except OSError:
            raise HTTPException(503, "Document converter unavailable") from None
        except ValueError:
            raise HTTPException(400, "Invalid, protected or oversized office document") from None

    async def read_document(
        self,
        content: bytes,
        format: DocumentFormat,
    ) -> ExtractedContent:
        """Read and extract content from a document."""
        if format not in self.SUPPORTED_FORMATS:
            raise HTTPException(400, f"Unsupported document format: {format}")
        if format in self.BINARY_FORMATS:
            if not 1 <= len(content) <= 32768:
                raise HTTPException(400, "Invalid document size")
            text = await self.extract_preview(str(format), base64.b64encode(content).decode("ascii"))
            return ExtractedContent(text=text, tables=None, images=None, metadata=DocumentMetadata(
                document_id=str(uuid4()), format=format, title=f"{format.upper()} Document",
                size_bytes=len(content), content_hash=hashlib.sha256(content).hexdigest(),
                word_count=len(text.split()),
            ))
        readers = {
            DocumentFormat.txt: self._read_txt, DocumentFormat.markdown: self._read_markdown,
            DocumentFormat.csv: self._read_csv, DocumentFormat.json: self._read_json,
            DocumentFormat.html: self._read_html, DocumentFormat.source_code: self._read_source_code,
        }
        try:
            return await readers[format](content)
        except UnicodeDecodeError:
            raise HTTPException(400, "Document requires UTF-8 text") from None

    async def _read_txt(self, content: bytes) -> ExtractedContent:
        """Read plain text file."""
        text = content.decode("utf-8")
        return ExtractedContent(
            text=text,
            tables=None,
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.txt,
                title="Text Document",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
                word_count=len(text.split()),
            ),
        )

    async def _read_markdown(self, content: bytes) -> ExtractedContent:
        """Read Markdown file."""
        text = content.decode("utf-8")
        return ExtractedContent(
            text=text,
            tables=None,
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.markdown,
                title="Markdown Document",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
                word_count=len(text.split()),
            ),
        )

    async def _read_csv(self, content: bytes) -> ExtractedContent:
        """Read CSV and extract tables."""
        text = content.decode("utf-8")
        reader = csv.reader(io.StringIO(text))
        rows = list(reader)
        return ExtractedContent(
            text="",
            tables=[rows] if rows else [],
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.csv,
                title="CSV Data",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
            ),
        )

    async def _read_json(self, content: bytes) -> ExtractedContent:
        """Read JSON file."""
        text = content.decode("utf-8")
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            raise HTTPException(400, "Invalid JSON")
        return ExtractedContent(
            text=text,
            tables=None,
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.json,
                title="JSON Document",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
            ),
            structure=data,
        )

    async def _read_html(self, content: bytes) -> ExtractedContent:
        """Read HTML file."""
        text = content.decode("utf-8")
        # Simple HTML text extraction
        text_content = re.sub(r"<[^>]+>", " ", text)
        text_content = re.sub(r"\s+", " ", text_content).strip()
        return ExtractedContent(
            text=text_content,
            tables=None,
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.html,
                title="HTML Document",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
            ),
        )

    async def _read_source_code(self, content: bytes) -> ExtractedContent:
        """Read source code file."""
        text = content.decode("utf-8")
        return ExtractedContent(
            text=text,
            tables=None,
            images=None,
            metadata=DocumentMetadata(
                document_id=str(uuid4()),
                format=DocumentFormat.source_code,
                title="Source Code",
                size_bytes=len(content),
                content_hash=hashlib.sha256(content).hexdigest(),
            ),
        )


class ArtifactManager:
    """Local document drafts. Shared workspace reads require a live membership check."""

    def __init__(self, is_member: Callable[[str, str], Awaitable[bool]] | None = None):
        self._is_member = is_member
        self._artifacts: dict[str, Artifact] = {}
        self._versions: dict[str, list[ArtifactVersion]] = {}
        self._deleted: set[str] = set()
        self._lock = asyncio.Lock()

    def _lookup(self, artifact_id, workspace_id, actor_id, *, member=False, owner_only=True):
        artifact = self._artifacts.get(artifact_id)
        if not artifact or artifact_id in self._deleted:
            raise HTTPException(404, "Artifact not found")
        if not actor_id or artifact.workspace_id != workspace_id:
            raise HTTPException(403, "Artifact access denied")
        if actor_id == artifact.owner_id:
            return artifact
        if not owner_only:
            if artifact.visibility == "public":
                return artifact
            recipients = artifact.provenance.get("shared_with", [])
            if member and artifact.visibility == "workspace" and (not recipients or actor_id in recipients):
                return replace(artifact, provenance={k: v for k, v in artifact.provenance.items() if k != "shared_with"})
        raise HTTPException(403, "Artifact access denied")

    async def create_artifact(
        self,
        workspace_id: str,
        owner_id: str,
        artifact_type: ArtifactType,
        format: DocumentFormat,
        title: str,
        content: str | bytes,
        visibility: Literal["private", "workspace", "public"] = "private",
        parent_artifact_id: str | None = None,
        metadata: dict | None = None,
        tags: list[str] | None = None,
    ) -> Artifact:
        """Create a new artifact."""
        if not workspace_id or not owner_id or visibility not in ("private", "workspace", "public"):
            raise HTTPException(422, "Invalid artifact scope")
        if visibility == "workspace" and self._is_member is None:
            raise HTTPException(409, "Workspace membership verification unavailable")
        content_bytes = content.encode("utf-8") if isinstance(content, str) else content
        size_bytes = len(content_bytes)
        content_hash = hashlib.sha256(content_bytes).hexdigest()

        artifact = Artifact(
            artifact_id=str(uuid4()),
            artifact_type=artifact_type,
            format=format,
            title=title,
            content=content,
            size_bytes=size_bytes,
            content_hash=content_hash,
            workspace_id=workspace_id,
            owner_id=owner_id,
            parent_artifact_id=parent_artifact_id,
            metadata=deepcopy(metadata or {}),
            provenance={
                "source": "creation",
                "created_at": datetime.now(timezone.utc).isoformat(),
            },
            visibility=visibility,
            tags=list(tags or []),
        )

        async with self._lock:
            if parent_artifact_id is not None:
                self._lookup(parent_artifact_id, workspace_id, owner_id)
            self._artifacts[artifact.artifact_id] = artifact
            self._versions[artifact.artifact_id] = [
                ArtifactVersion(
                    artifact_id=artifact.artifact_id,
                    version=1,
                    content_hash=content_hash,
                    content=content,
                    size_bytes=size_bytes,
                    created_at=datetime.now(timezone.utc),
                    created_by=owner_id,
                    change_description="Initial creation",
                )
            ]

        return deepcopy(artifact)

    async def get_artifact(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
    ) -> Artifact:
        """Get an artifact by ID."""
        async with self._lock:
            current = self._artifacts.get(artifact_id)
            needs_check = (current and current.workspace_id == workspace_id and actor_id
                           and current.owner_id != actor_id and current.visibility == "workspace")
            if not needs_check or not self._is_member:
                return deepcopy(self._lookup(artifact_id, workspace_id, actor_id, owner_only=False))
        member = await self._is_member(workspace_id, actor_id)
        async with self._lock:
            return deepcopy(self._lookup(artifact_id, workspace_id, actor_id, member=member is True, owner_only=False))

    async def update_artifact(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
        content: str | bytes | None = None,
        title: str | None = None,
        metadata: dict | None = None,
        visibility: Literal["private", "workspace", "public"] | None = None,
        tags: list[str] | None = None,
        change_description: str | None = None,
    ) -> Artifact:
        """Update an artifact with new version."""
        async with self._lock:
            artifact = self._lookup(artifact_id, workspace_id, actor_id)
            if visibility is not None and visibility != artifact.visibility:
                raise HTTPException(422, "Change visibility through explicit sharing")
            return self._revise(artifact, actor_id, artifact.content if content is None else content,
                                change_description, title=artifact.title if title is None else title,
                                metadata=artifact.metadata if metadata is None else deepcopy(metadata),
                                tags=artifact.tags if tags is None else list(tags))

    def _revise(self, artifact, actor_id, content, description, **changes):
        data = content.encode() if isinstance(content, str) else content
        now = datetime.now(timezone.utc)
        # Sharing a previous version does not authorize disclosure of new or restored content.
        updated = replace(artifact, content=content, size_bytes=len(data), updated_at=now, visibility="private",
                          content_hash=hashlib.sha256(data).hexdigest(), version=artifact.version + 1, **changes)
        self._versions[artifact.artifact_id].append(ArtifactVersion(
            artifact_id=artifact.artifact_id, version=updated.version, content_hash=updated.content_hash,
            content=content, size_bytes=len(data), created_at=now, created_by=actor_id,
            change_description=description))
        self._artifacts[artifact.artifact_id] = updated
        return deepcopy(updated)

    async def delete_artifact(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
    ) -> bool:
        """Delete an artifact (soft delete - mark as deleted)."""
        async with self._lock:
            self._lookup(artifact_id, workspace_id, actor_id)
            self._deleted.add(artifact_id)
            return True

    async def get_version_history(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
    ) -> list[ArtifactVersion]:
        """Get version history for an artifact."""
        async with self._lock:
            self._lookup(artifact_id, workspace_id, actor_id)
            return list(self._versions[artifact_id])

    async def restore_version(
        self,
        artifact_id: str,
        version: int,
        workspace_id: str,
        actor_id: str,
    ) -> Artifact:
        """Restore an artifact to a previous version."""
        async with self._lock:
            artifact = self._lookup(artifact_id, workspace_id, actor_id)
            target = self._version(artifact_id, version)
            return self._revise(artifact, actor_id, target.content, f"Restored from version {version}")

    async def share_artifact(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
        visibility: Literal["private", "workspace", "public"],
        shared_with: list[str] | None = None,
    ) -> Artifact:
        """Share an artifact with updated visibility."""
        async with self._lock:
            artifact = self._lookup(artifact_id, workspace_id, actor_id)
            if visibility not in ("private", "workspace", "public") or (shared_with and visibility != "workspace"):
                raise HTTPException(422, "Invalid sharing scope")
            if visibility == "workspace" and self._is_member is None:
                raise HTTPException(409, "Workspace membership verification unavailable")
            now = datetime.now(timezone.utc)
            updated = replace(artifact, visibility=visibility, updated_at=now, provenance={
                **artifact.provenance, "shared_at": now.isoformat(), "shared_by": actor_id,
                "shared_with": list(shared_with or []),
            })
            self._artifacts[artifact_id] = updated
            return deepcopy(updated)

    async def download_artifact(
        self,
        artifact_id: str,
        workspace_id: str,
        actor_id: str,
    ) -> tuple[bytes, str, str]:
        """Download artifact content."""
        artifact = await self.get_artifact(artifact_id, workspace_id, actor_id)
        data = artifact.content.encode() if isinstance(artifact.content, str) else artifact.content
        return data, artifact.content_hash, artifact.format.value

    async def get_version(
        self,
        artifact_id: str,
        version: int,
        workspace_id: str,
        actor_id: str,
    ) -> ArtifactVersion:
        """Get a specific version of an artifact."""
        async with self._lock:
            self._lookup(artifact_id, workspace_id, actor_id)
            return self._version(artifact_id, version)

    def _version(self, artifact_id, version):
        versions = self._versions[artifact_id]
        if type(version) is not int or not 1 <= version <= len(versions):
            raise HTTPException(404, "Version not found")
        return versions[version - 1]


class DocumentGenerator:
    """Generates documents: reports, presentations, tables, spreadsheets."""

    async def generate_report(
        self,
        title: str,
        sections: list[dict],
        format: DocumentFormat = DocumentFormat.pdf,
        template: str | None = None,
    ) -> tuple[bytes, str]:
        """Generate a report document."""
        if template is not None:
            raise HTTPException(422, "Custom templates are not supported")
        if format in (DocumentFormat.docx, DocumentFormat.pdf):
            from studio_documents import render_report
            return await asyncio.to_thread(render_report, title, sections, format), format.value
        if format not in (DocumentFormat.markdown, DocumentFormat.txt):
            raise HTTPException(422, "Unsupported report format")
        content_parts = [f"# {title}\n\n"]

        for section in sections:
            content_parts.append(f"## {section.get('title', 'Section')}\n\n")
            content_parts.append(f"{section.get('content', '')}\n\n")

            if "table" in section:
                table = section["table"]
                if isinstance(table, list) and table:
                    # Generate markdown table
                    headers = table[0] if table else []
                    rows = table[1:] if len(table) > 1 else []
                    header_row = "| " + " | ".join(str(h) for h in headers) + " |"
                    separator = "| " + " | ".join(["---"] * len(headers)) + " |"
                    rows = ["| " + " | ".join(str(cell) for cell in row) + " |" for row in rows]
                    content_parts.append(header_row + "\n" + separator + "\n" + "\n".join(rows) + "\n\n")

        content = "".join(content_parts)

        return content.encode("utf-8"), "md" if format == DocumentFormat.markdown else "txt"

    async def create_spreadsheet(
        self,
        sheets: list[dict],
        format: DocumentFormat = DocumentFormat.xlsx,
    ) -> bytes:
        """Create a spreadsheet with multiple sheets."""
        from studio_documents import render_sheet
        if format != DocumentFormat.xlsx:
            raise HTTPException(422, "Unsupported workbook format")
        return await asyncio.to_thread(render_sheet, sheets)

    async def create_presentation(
        self,
        title: str,
        slides: list[dict],
        format: DocumentFormat = DocumentFormat.pptx,
    ) -> bytes:
        """Create a presentation."""
        from studio_documents import render_slides
        if format != DocumentFormat.pptx:
            raise HTTPException(422, "Unsupported presentation format")
        return await asyncio.to_thread(render_slides, title, slides)

    async def generate_table(
        self,
        headers: list[str],
        rows: list[list[str]],
        format: DocumentFormat = DocumentFormat.markdown,
    ) -> bytes:
        """Generate a table in specified format."""
        from studio_documents import table_rows
        data = table_rows([headers, *rows])
        if not headers or any(len(row) != len(headers) for row in rows):
            raise HTTPException(422, "Use equal table widths")
        if format == DocumentFormat.xlsx:
            return await self.create_spreadsheet([{"rows": data}])
        if format == DocumentFormat.csv:
            stream = io.StringIO(newline="")
            writer = csv.writer(stream)
            for row in data:
                writer.writerow(["'" + str(v) if str(v).lstrip().startswith(("=", "+", "-", "@"))
                                 else v for v in row])
            return stream.getvalue().encode("utf-8")
        if format == DocumentFormat.markdown:
            def line(row):
                return "| " + " | ".join(str(v).replace("|", "\\|").replace("\n", "<br>") for v in row) + " |"
            return "\n".join([line(headers), line(["---"] * len(headers)), *map(line, rows)]).encode()
        raise HTTPException(422, "Unsupported table format")

    async def generate_formula(
        self,
        formula: str,
        sheet_name: str = "Sheet1",
        cell: str = "A1",
    ) -> dict:
        """Generate a formula for spreadsheet."""
        return {
            "formula": formula,
            "sheet": sheet_name,
            "cell": cell,
            "description": "Generated formula",
        }


class DocumentPreviewer:
    """Generates previews for documents and artifacts."""

    async def generate_preview(
        self,
        content: bytes,
        format: DocumentFormat,
        max_chars: int = 5000,
    ) -> dict:
        """Generate a text preview of a document."""
        if type(max_chars) is not int or max_chars < 1:
            raise HTTPException(400, "Invalid preview length")
        if format in DocumentProcessor.SUPPORTED_FORMATS:
            result = await (await get_document_processor()).read_document(content, format)
            text = result.text
        else:
            text = f"[Binary {format.value} document - {len(content)} bytes]"
        truncated = len(text) > max_chars
        return {
            "format": format.value,
            "size_bytes": len(content),
            "preview": text[:max_chars] + ("... [truncated]" if truncated else ""),
            "truncated": truncated,
        }


_document_processor: DocumentProcessor | None = None
_artifact_manager: ArtifactManager | None = None
_document_generator: DocumentGenerator | None = None
_document_previewer: DocumentPreviewer | None = None


async def get_document_processor() -> DocumentProcessor:
    global _document_processor
    if _document_processor is None:
        _document_processor = DocumentProcessor()
    return _document_processor


async def get_artifact_manager() -> ArtifactManager:
    global _artifact_manager
    if _artifact_manager is None:
        _artifact_manager = ArtifactManager()
    return _artifact_manager


async def get_document_generator() -> DocumentGenerator:
    global _document_generator
    if _document_generator is None:
        _document_generator = DocumentGenerator()
    return _document_generator


async def get_document_previewer() -> DocumentPreviewer:
    global _document_previewer
    if _document_previewer is None:
        _document_previewer = DocumentPreviewer()
    return _document_previewer


# FastAPI helper functions
async def read_document_content(
    content: bytes,
    format: DocumentFormat,
) -> ExtractedContent:
    processor = await get_document_processor()
    return await processor.read_document(content, format)


async def create_artifact_document(
    workspace_id: str,
    owner_id: str,
    artifact_type: ArtifactType,
    format: DocumentFormat,
    title: str,
    content: str | bytes,
    visibility: Literal["private", "workspace", "public"] = "private",
    parent_artifact_id: str | None = None,
    metadata: dict | None = None,
    tags: list[str] | None = None,
) -> Artifact:
    manager = await get_artifact_manager()
    return await manager.create_artifact(
        workspace_id, owner_id, artifact_type, format, title, content,
        visibility, parent_artifact_id, metadata, tags
    )


async def get_artifact_by_id(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
) -> Artifact:
    manager = await get_artifact_manager()
    return await manager.get_artifact(artifact_id, workspace_id, actor_id)


async def update_artifact_content(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
    content: str | bytes | None = None,
    title: str | None = None,
    metadata: dict | None = None,
    visibility: Literal["private", "workspace", "public"] | None = None,
    tags: list[str] | None = None,
    change_description: str | None = None,
) -> Artifact:
    manager = await get_artifact_manager()
    return await manager.update_artifact(
        artifact_id, workspace_id, actor_id, content, title, metadata,
        visibility, tags, change_description
    )


async def delete_artifact_by_id(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
) -> bool:
    manager = await get_artifact_manager()
    return await manager.delete_artifact(artifact_id, workspace_id, actor_id)


async def get_artifact_versions(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
) -> list[ArtifactVersion]:
    manager = await get_artifact_manager()
    return await manager.get_version_history(artifact_id, workspace_id, actor_id)


async def restore_artifact_version(
    artifact_id: str,
    version: int,
    workspace_id: str,
    actor_id: str,
) -> Artifact:
    manager = await get_artifact_manager()
    return await manager.restore_version(artifact_id, version, workspace_id, actor_id)


async def share_artifact_content(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
    visibility: Literal["private", "workspace", "public"],
    shared_with: list[str] | None = None,
) -> Artifact:
    manager = await get_artifact_manager()
    return await manager.share_artifact(artifact_id, workspace_id, actor_id, visibility, shared_with)


async def download_artifact_file(
    artifact_id: str,
    workspace_id: str,
    actor_id: str,
) -> tuple[bytes, str, str]:
    manager = await get_artifact_manager()
    return await manager.download_artifact(artifact_id, workspace_id, actor_id)


async def get_artifact_version_content(
    artifact_id: str,
    version: int,
    workspace_id: str,
    actor_id: str,
) -> ArtifactVersion:
    manager = await get_artifact_manager()
    return await manager.get_version(artifact_id, version, workspace_id, actor_id)


async def generate_report_document(
    title: str,
    sections: list[dict],
    format: DocumentFormat = DocumentFormat.pdf,
    template: str | None = None,
) -> tuple[bytes, str]:
    generator = await get_document_generator()
    return await generator.generate_report(title, sections, format, template)


async def create_spreadsheet_document(
    sheets: list[dict],
    format: DocumentFormat = DocumentFormat.xlsx,
) -> bytes:
    generator = await get_document_generator()
    return await generator.create_spreadsheet(sheets, format)


async def create_presentation_document(
    title: str,
    slides: list[dict],
    format: DocumentFormat = DocumentFormat.pptx,
) -> bytes:
    generator = await get_document_generator()
    return await generator.create_presentation(title, slides, format)


async def generate_table_data(
    headers: list[str],
    rows: list[list[str]],
    format: DocumentFormat = DocumentFormat.markdown,
) -> bytes:
    generator = await get_document_generator()
    return await generator.generate_table(headers, rows, format)


async def generate_spreadsheet_formula(
    formula: str,
    sheet_name: str = "Sheet1",
    cell: str = "A1",
) -> dict:
    generator = await get_document_generator()
    return await generator.generate_formula(formula, sheet_name, cell)


async def preview_document(
    content: bytes,
    format: DocumentFormat,
    max_chars: int = 5000,
) -> dict:
    previewer = await get_document_previewer()
    return await previewer.generate_preview(content, format, max_chars)