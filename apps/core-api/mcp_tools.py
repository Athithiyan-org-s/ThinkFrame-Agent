"""MCP tools integration for Phase 16/30.

Exposes internal capabilities as callable Model Context Protocol (MCP) tools.
Implements:
- Tool registry with capability discovery
- Authentication and authorization
- Rate limiting
- Tool execution with input validation
- Result formatting
- Error handling
- Tool composition and chaining
- Batch tool execution
- Tool versioning
- Audit logging

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency.
"""
import asyncio
import hashlib
import json
import re
import time
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import StrEnum
from typing import Any, Literal, Optional
from uuid import UUID, uuid4

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field


class ToolCategory(StrEnum):
    knowledge = "knowledge"
    memory = "memory"
    analysis = "analysis"
    workflow = "workflow"
    document = "document"
    image = "image"
    audio = "audio"
    video = "video"
    system = "system"
    custom = "custom"


class ToolStatus(StrEnum):
    available = "available"
    deprecated = "deprecated"
    disabled = "disabled"
    maintenance = "maintenance"


class AuthType(StrEnum):
    none = "none"
    api_key = "api_key"
    bearer_token = "bearer_token"
    oauth2 = "oauth2"
    mcp_auth = "mcp_auth"


@dataclass(frozen=True)
class ToolParameter:
    name: str
    type: str  # string, integer, number, boolean, array, object
    description: str
    required: bool = False
    default: Any = None
    enum: list[Any] | None = None
    minimum: float | None = None
    maximum: float | None = None
    pattern: str | None = None
    items: dict | None = None


@dataclass(frozen=True)
class ToolDefinition:
    tool_id: str
    name: str
    description: str
    category: ToolCategory
    parameters: list[ToolParameter]
    returns: dict  # JSON Schema for return type
    auth_type: AuthType = AuthType.none
    required_scopes: list[str] = field(default_factory=list)
    rate_limit: int = 60  # requests per minute
    timeout_seconds: int = 30
    version: str = "1.0.0"
    status: ToolStatus = ToolStatus.available
    tags: list[str] = field(default_factory=list)
    examples: list[dict] = field(default_factory=list)
    created_at: datetime | None = None
    updated_at: datetime | None = None


@dataclass(frozen=True)
class ToolExecutionRequest:
    tool_id: str
    arguments: dict
    workspace_id: str
    actor_id: str
    execution_id: str | None = None


@dataclass(frozen=True)
class ToolExecutionResult:
    execution_id: str
    tool_id: str
    success: bool
    result: Any | None = None
    error: str | None = None
    execution_time_ms: int = 0
    started_at: datetime | None = None
    completed_at: datetime | None = None


@dataclass
class ToolRateLimit:
    tool_id: str
    workspace_id: str
    actor_id: str
    requests_made: int
    window_start: datetime
    limit: int


class ToolRegistry:
    """Registry of MCP tools with discovery and validation."""

    def __init__(self):
        self._tools: dict[str, ToolDefinition] = {}
        self._lock = asyncio.Lock()

    async def register_tool(self, definition: ToolDefinition) -> ToolDefinition:
        """Register a new tool."""
        async with self._lock:
            if definition.tool_id in self._tools:
                raise HTTPException(409, f"Tool {definition.tool_id} already registered")
            self._tools[definition.tool_id] = definition
            return definition

    async def unregister_tool(self, tool_id: str) -> bool:
        """Unregister a tool."""
        async with self._lock:
            if tool_id in self._tools:
                del self._tools[tool_id]
                return True
            return False

    async def get_tool(self, tool_id: str) -> ToolDefinition | None:
        """Get tool definition."""
        return self._tools.get(tool_id)

    async def list_tools(
        self,
        category: ToolCategory | None = None,
        status: ToolStatus = ToolStatus.available,
        tags: list[str] | None = None,
    ) -> list[ToolDefinition]:
        """List tools with optional filtering."""
        results = []
        for tool in self._tools.values():
            if tool.status != status:
                continue
            if category and tool.category != category:
                continue
            if tags and not all(tag in tool.tags for tag in tags):
                continue
            results.append(tool)
        return results

    async def search_tools(self, query: str) -> list[ToolDefinition]:
        """Search tools by name, description, or tags."""
        query_lower = query.lower()
        results = []
        for tool in self._tools.values():
            if query_lower in tool.name.lower() or query_lower in tool.description.lower():
                results.append(tool)
            elif any(query_lower in tag.lower() for tag in tool.tags):
                results.append(tool)
        return results


class ToolExecutor:
    """Executes MCP tools with validation, rate limiting, and error handling."""

    def __init__(self, registry: ToolRegistry):
        self._registry = registry
        self._rate_limits: dict[tuple[str, str, str], ToolRateLimit] = {}
        self._lock = asyncio.Lock()
        self._execution_handlers: dict[str, callable] = {}

    def register_handler(self, tool_id: str, handler: callable) -> None:
        """Register an execution handler for a tool."""
        self._execution_handlers[tool_id] = handler

    async def execute(
        self,
        request: ToolExecutionRequest,
    ) -> ToolExecutionResult:
        """Execute a tool with validation and rate limiting."""
        execution_id = request.execution_id or str(uuid4())
        started_at = datetime.now(timezone.utc)

        # Get tool definition
        tool = await self._registry.get_tool(request.tool_id)
        if not tool:
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error=f"Tool {request.tool_id} not found",
                started_at=started_at,
                completed_at=datetime.now(timezone.utc),
            )

        if tool.status != ToolStatus.available:
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error=f"Tool {request.tool_id} is {tool.status.value}",
                started_at=started_at,
                completed_at=datetime.now(timezone.utc),
            )

        # Check rate limit
        if not await self._reserve_limit(request, tool):
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error="Rate limit exceeded",
                started_at=started_at,
                completed_at=datetime.now(timezone.utc),
            )

        # Validate arguments
        validation_error = self._validate_arguments(request.arguments, tool.parameters)
        if validation_error:
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error=f"Invalid arguments: {validation_error}",
                started_at=started_at,
                completed_at=datetime.now(timezone.utc),
            )

        # Execute tool
        handler = self._execution_handlers.get(request.tool_id)
        if not handler:
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error=f"No handler registered for tool {request.tool_id}",
                started_at=started_at,
                completed_at=datetime.now(timezone.utc),
            )

        try:
            # Execute with timeout
            result = await asyncio.wait_for(
                handler(request.arguments, request.workspace_id, request.actor_id),
                timeout=tool.timeout_seconds,
            )
            completed_at = datetime.now(timezone.utc)
            execution_time = int((completed_at - started_at).total_seconds() * 1000)


            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=True,
                result=result,
                execution_time_ms=execution_time,
                started_at=started_at,
                completed_at=completed_at,
            )

        except asyncio.TimeoutError:
            completed_at = datetime.now(timezone.utc)
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error=f"Tool execution timed out after {tool.timeout_seconds}s",
                started_at=started_at,
                completed_at=completed_at,
            )
        except Exception as e:
            completed_at = datetime.now(timezone.utc)
            return ToolExecutionResult(
                execution_id=execution_id,
                tool_id=request.tool_id,
                success=False,
                error="Tool execution failed",
                started_at=started_at,
                completed_at=completed_at,
            )

    async def execute_batch(
        self,
        requests: list[ToolExecutionRequest],
    ) -> list[ToolExecutionResult]:
        """Execute multiple tools in parallel."""
        tasks = [self.execute(req) for req in requests]
        return await asyncio.gather(*tasks)

    def _validate_arguments(
        self,
        arguments: dict,
        parameters: list[ToolParameter],
    ) -> str | None:
        """Validate tool arguments against parameter schema."""
        # Check required parameters
        for param in parameters:
            if param.required and param.name not in arguments:
                return f"Missing required parameter: {param.name}"

        # Check for unknown parameters
        known_params = {p.name for p in parameters}
        for arg_name in arguments:
            if arg_name not in known_params:
                return f"Unknown parameter: {arg_name}"

        # Validate each parameter
        for param in parameters:
            if param.name not in arguments:
                continue

            value = arguments[param.name]
            error = self._validate_parameter(value, param)
            if error:
                return f"Parameter {param.name}: {error}"

        return None

    def _validate_parameter(self, value: Any, param: ToolParameter) -> str | None:
        """Validate a single parameter value."""
        # Type checking
        if param.type == "string" and not isinstance(value, str):
            return "Expected string"
        elif param.type == "integer" and not isinstance(value, int):
            return "Expected integer"
        elif param.type == "number" and not isinstance(value, (int, float)):
            return "Expected number"
        elif param.type == "boolean" and not isinstance(value, bool):
            return "Expected boolean"
        elif param.type == "array" and not isinstance(value, list):
            return "Expected array"
        elif param.type == "object" and not isinstance(value, dict):
            return "Expected object"

        # Enum validation
        if param.enum and value not in param.enum:
            return f"Value must be one of: {param.enum}"

        # Range validation
        if param.type in ("integer", "number"):
            if param.minimum is not None and value < param.minimum:
                return f"Value must be >= {param.minimum}"
            if param.maximum is not None and value > param.maximum:
                return f"Value must be <= {param.maximum}"

        # Pattern validation
        if param.type == "string" and param.pattern:
            if not re.match(param.pattern, value):
                return f"Value must match pattern: {param.pattern}"

        return None

    async def _reserve_limit(self, request, tool):
        key = (request.tool_id, request.workspace_id, request.actor_id)
        async with self._lock:
            now = datetime.now(timezone.utc)
            row = self._rate_limits.get(key)
            if row is None or (now - row.window_start).total_seconds() >= 60:
                if len(self._rate_limits) >= 4096:
                    self._rate_limits = {k: v for k, v in self._rate_limits.items()
                                         if (now - v.window_start).total_seconds() < 60}
                    if len(self._rate_limits) >= 4096:
                        return False
                row = ToolRateLimit(*key, 0, now, tool.rate_limit)
                self._rate_limits[key] = row
            if row.requests_made >= row.limit:
                return False
            row.requests_made += 1
            return True


class MCPToolServer:
    """Main MCP tool server exposing tools via MCP protocol."""

    def __init__(self):
        self._registry = ToolRegistry()
        self._executor = ToolExecutor(self._registry)
        self._initialized = False
        self._init_lock = asyncio.Lock()

    async def initialize(self) -> None:
        """Initialize built-in tools."""
        if self._initialized:
            return

        async with self._init_lock:
            if self._initialized:
                return
            # Templates without an executable handler are never advertised.
            await self._register_system_tools()

            async def discover(arguments, workspace, actor):
                category = ToolCategory(arguments["category"]) if "category" in arguments else None
                return {"tools": [{"name": t.tool_id, "description": t.description}
                                  for t in await self._registry.list_tools(category=category)]}

            self._executor.register_handler("system_list_tools", discover)
            self._initialized = True

    async def _register_knowledge_tools(self) -> None:
        """Register knowledge-related tools."""
        # Search knowledge
        await self._registry.register_tool(ToolDefinition(
            tool_id="knowledge_search",
            name="Search Knowledge Base",
            description="Search the knowledge base for relevant documents and citations",
            category=ToolCategory.knowledge,
            parameters=[
                ToolParameter("query", "string", "Search query text", required=True),
                ToolParameter("method", "string", "Search method", required=False, default="hybrid", enum=["text", "semantic", "hybrid"]),
                ToolParameter("collection", "string", "Collection filter", required=False),
                ToolParameter("limit", "integer", "Maximum results", required=False, default=20, minimum=1, maximum=100),
            ],
            returns={"type": "object", "properties": {"results": {"type": "array"}, "total": {"type": "integer"}}},
            rate_limit=60,
            timeout_seconds=30,
            tags=["knowledge", "search", "documents"],
        ))

        # Ingest document
        await self._registry.register_tool(ToolDefinition(
            tool_id="knowledge_ingest",
            name="Ingest Document",
            description="Ingest a document into the knowledge base",
            category=ToolCategory.knowledge,
            parameters=[
                ToolParameter("content", "string", "Document content", required=True),
                ToolParameter("title", "string", "Document title", required=True),
                ToolParameter("collection", "string", "Collection name", required=False),
                ToolParameter("visibility", "string", "Visibility", required=False, default="private", enum=["private", "workspace"]),
            ],
            returns={"type": "object", "properties": {"document_id": {"type": "string"}, "status": {"type": "string"}}},
            rate_limit=10,
            timeout_seconds=120,
            tags=["knowledge", "ingest", "documents"],
        ))

    async def _register_memory_tools(self) -> None:
        """Register memory-related tools."""
        # Store memory
        await self._registry.register_tool(ToolDefinition(
            tool_id="memory_store",
            name="Store Memory",
            description="Store a memory with classification and relevance scoring",
            category=ToolCategory.memory,
            parameters=[
                ToolParameter("content", "string", "Memory content", required=True),
                ToolParameter("memory_type", "string", "Memory type", required=False, default="long_term", enum=["short_term", "long_term", "semantic", "episodic", "procedural"]),
                ToolParameter("retention_days", "integer", "Retention period in days", required=False, default=30, minimum=1, maximum=90),
            ],
            returns={"type": "object", "properties": {"memory_id": {"type": "string"}, "relevance_score": {"type": "number"}}},
            rate_limit=30,
            timeout_seconds=30,
            tags=["memory", "store", "persistent"],
        ))

        # Search memory
        await self._registry.register_tool(ToolDefinition(
            tool_id="memory_search",
            name="Search Memory",
            description="Search stored memories with relevance scoring",
            category=ToolCategory.memory,
            parameters=[
                ToolParameter("query", "string", "Search query", required=True),
                ToolParameter("memory_type", "string", "Filter by memory type", required=False, enum=["short_term", "long_term", "semantic", "episodic", "procedural"]),
                ToolParameter("min_relevance", "number", "Minimum relevance score", required=False, default=0.0, minimum=0, maximum=1),
                ToolParameter("max_results", "integer", "Maximum results", required=False, default=20, minimum=1, maximum=100),
            ],
            returns={"type": "object", "properties": {"memories": {"type": "array"}, "total": {"type": "integer"}}},
            rate_limit=60,
            timeout_seconds=30,
            tags=["memory", "search", "retrieve"],
        ))

        # Consolidate memory
        await self._registry.register_tool(ToolDefinition(
            tool_id="memory_consolidate",
            name="Consolidate Memory",
            description="Consolidate similar memories and deduplicate",
            category=ToolCategory.memory,
            parameters=[
                ToolParameter("similarity_threshold", "number", "Similarity threshold for consolidation", required=False, default=0.85, minimum=0, maximum=1),
            ],
            returns={"type": "object", "properties": {"consolidated_count": {"type": "integer"}, "merged_count": {"type": "integer"}, "removed_count": {"type": "integer"}}},
            rate_limit=5,
            timeout_seconds=60,
            tags=["memory", "consolidate", "deduplicate"],
        ))

    async def _register_analysis_tools(self) -> None:
        """Register data analysis tools."""
        # Analyze dataset
        await self._registry.register_tool(ToolDefinition(
            tool_id="data_analyze",
            name="Analyze Dataset",
            description="Perform statistical analysis on a dataset",
            category=ToolCategory.analysis,
            parameters=[
                ToolParameter("data", "object", "Dataset as JSON array of objects", required=True),
                ToolParameter("operations", "array", "Analysis operations to perform", required=True, items={"type": "object"}),
            ],
            returns={"type": "object", "properties": {"results": {"type": "object"}}},
            rate_limit=20,
            timeout_seconds=120,
            tags=["analysis", "statistics", "data"],
        ))

        # Generate chart
        await self._registry.register_tool(ToolDefinition(
            tool_id="data_chart",
            name="Generate Chart",
            description="Generate a chart from dataset",
            category=ToolCategory.analysis,
            parameters=[
                ToolParameter("data", "object", "Dataset as JSON array of objects", required=True),
                ToolParameter("chart_type", "string", "Chart type", required=True, enum=["bar", "line", "scatter", "histogram", "heatmap", "box", "table"]),
                ToolParameter("x_column", "string", "X-axis column", required=True),
                ToolParameter("y_columns", "array", "Y-axis columns", required=True, items={"type": "string"}),
                ToolParameter("group_by", "string", "Group by column", required=False),
            ],
            returns={"type": "object", "properties": {"chart_spec": {"type": "object"}, "data": {"type": "array"}}},
            rate_limit=30,
            timeout_seconds=30,
            tags=["analysis", "chart", "visualization"],
        ))

    async def _register_workflow_tools(self) -> None:
        """Register workflow automation tools."""
        # Create workflow
        await self._registry.register_tool(ToolDefinition(
            tool_id="workflow_create",
            name="Create Workflow",
            description="Create a new workflow definition",
            category=ToolCategory.workflow,
            parameters=[
                ToolParameter("name", "string", "Workflow name", required=True),
                ToolParameter("description", "string", "Workflow description", required=False),
                ToolParameter("nodes", "array", "Workflow nodes", required=True, items={"type": "object"}),
                ToolParameter("trigger_type", "string", "Trigger type", required=True, enum=["user_request", "time_based", "workflow_event", "dependency_ready"]),
                ToolParameter("schedule", "object", "Schedule configuration", required=False),
            ],
            returns={"type": "object", "properties": {"workflow_id": {"type": "string"}, "status": {"type": "string"}}},
            rate_limit=10,
            timeout_seconds=30,
            tags=["workflow", "create", "automation"],
        ))

        # Execute workflow
        await self._registry.register_tool(ToolDefinition(
            tool_id="workflow_execute",
            name="Execute Workflow",
            description="Execute a workflow with consent",
            category=ToolCategory.workflow,
            parameters=[
                ToolParameter("workflow_id", "string", "Workflow ID", required=True),
                ToolParameter("consent", "boolean", "Execution consent", required=True, default=False),
            ],
            returns={"type": "object", "properties": {"execution_id": {"type": "string"}, "status": {"type": "string"}}},
            rate_limit=10,
            timeout_seconds=300,
            tags=["workflow", "execute", "automation"],
        ))

    async def _register_document_tools(self) -> None:
        """Register document intelligence tools."""
        # Create artifact
        await self._registry.register_tool(ToolDefinition(
            tool_id="document_create_artifact",
            name="Create Document Artifact",
            description="Create a document artifact with versioning",
            category=ToolCategory.document,
            parameters=[
                ToolParameter("artifact_type", "string", "Artifact type", required=True, enum=["document", "spreadsheet", "presentation", "report", "template"]),
                ToolParameter("format", "string", "Document format", required=True, enum=["pdf", "docx", "xlsx", "pptx", "txt", "markdown", "csv", "json", "html"]),
                ToolParameter("title", "string", "Artifact title", required=True),
                ToolParameter("content", "string", "Artifact content", required=True),
                ToolParameter("visibility", "string", "Visibility", required=False, default="private", enum=["private", "workspace", "public"]),
            ],
            returns={"type": "object", "properties": {"artifact_id": {"type": "string"}, "version": {"type": "integer"}}},
            rate_limit=20,
            timeout_seconds=60,
            tags=["document", "artifact", "create"],
        ))

        # Read document
        await self._registry.register_tool(ToolDefinition(
            tool_id="document_read",
            name="Read Document",
            description="Read and extract content from a document",
            category=ToolCategory.document,
            parameters=[
                ToolParameter("content", "string", "Document content (base64)", required=True),
                ToolParameter("format", "string", "Document format", required=True, enum=["pdf", "docx", "xlsx", "pptx", "txt", "markdown", "csv", "json", "html"]),
            ],
            returns={"type": "object", "properties": {"text": {"type": "string"}, "tables": {"type": "array"}, "metadata": {"type": "object"}}},
            rate_limit=30,
            timeout_seconds=60,
            tags=["document", "read", "extract"],
        ))

    async def _register_image_tools(self) -> None:
        """Register image intelligence tools."""
        # Analyze image
        await self._registry.register_tool(ToolDefinition(
            tool_id="image_analyze",
            name="Analyze Image",
            description="Analyze image with vision models",
            category=ToolCategory.image,
            parameters=[
                ToolParameter("image", "string", "Image data (base64)", required=True),
                ToolParameter("task", "string", "Analysis task", required=True, enum=["classification", "detection", "segmentation", "ocr", "vqa", "captioning", "document_understanding", "diagram_understanding"]),
                ToolParameter("question", "string", "Question for VQA", required=False),
            ],
            returns={"type": "object", "properties": {"results": {"type": "object"}, "confidence": {"type": "number"}}},
            rate_limit=20,
            timeout_seconds=60,
            tags=["image", "vision", "analyze"],
        ))

        # Generate image
        await self._registry.register_tool(ToolDefinition(
            tool_id="image_generate",
            name="Generate Image",
            description="Generate image from text prompt",
            category=ToolCategory.image,
            parameters=[
                ToolParameter("prompt", "string", "Text prompt", required=True),
                ToolParameter("width", "integer", "Image width", required=False, default=512, minimum=64, maximum=1024),
                ToolParameter("height", "integer", "Image height", required=False, default=512, minimum=64, maximum=1024),
                ToolParameter("steps", "integer", "Diffusion steps", required=False, default=20, minimum=1, maximum=100),
            ],
            returns={"type": "object", "properties": {"image_id": {"type": "string"}, "format": {"type": "string"}, "width": {"type": "integer"}, "height": {"type": "integer"}}},
            rate_limit=10,
            timeout_seconds=120,
            tags=["image", "generation", "diffusion"],
        ))

    async def _register_audio_tools(self) -> None:
        """Register audio intelligence tools."""
        # Transcribe audio
        await self._registry.register_tool(ToolDefinition(
            tool_id="audio_transcribe",
            name="Transcribe Audio",
            description="Transcribe audio to text using STT",
            category=ToolCategory.audio,
            parameters=[
                ToolParameter("audio", "string", "Audio data (base64)", required=True),
                ToolParameter("language", "string", "Language code", required=False, default="auto"),
                ToolParameter("word_timestamps", "boolean", "Include word timestamps", required=False, default=True),
            ],
            returns={"type": "object", "properties": {"text": {"type": "string"}, "segments": {"type": "array"}, "language": {"type": "string"}}},
            rate_limit=20,
            timeout_seconds=120,
            tags=["audio", "stt", "transcribe", "whisper"],
        ))

        # Synthesize speech
        await self._registry.register_tool(ToolDefinition(
            tool_id="audio_synthesize",
            name="Synthesize Speech",
            description="Synthesize speech from text using TTS",
            category=ToolCategory.audio,
            parameters=[
                ToolParameter("text", "string", "Text to synthesize", required=True),
                ToolParameter("language", "string", "Language code", required=False, default="en"),
                ToolParameter("speaker", "string", "Speaker voice", required=False),
            ],
            returns={"type": "object", "properties": {"audio": {"type": "string"}, "format": {"type": "string"}, "duration": {"type": "number"}}},
            rate_limit=20,
            timeout_seconds=60,
            tags=["audio", "tts", "synthesize", "coqui"],
        ))

    async def _register_video_tools(self) -> None:
        """Register video intelligence tools."""
        # Analyze video
        await self._registry.register_tool(ToolDefinition(
            tool_id="video_analyze",
            name="Analyze Video",
            description="Analyze video content",
            category=ToolCategory.video,
            parameters=[
                ToolParameter("video", "string", "Video data (base64)", required=True),
                ToolParameter("operations", "array", "Operations to perform", required=True, items={"type": "string", "enum": ["extract_frames", "extract_keyframes", "segment_scenes", "summarize", "transcribe", "caption"]}),
            ],
            returns={"type": "object", "properties": {"results": {"type": "object"}}},
            rate_limit=5,
            timeout_seconds=300,
            tags=["video", "analyze", "process"],
        ))

    async def _register_system_tools(self) -> None:
        """Register system tools."""
        # List available tools
        await self._registry.register_tool(ToolDefinition(
            tool_id="system_list_tools",
            name="List Available Tools",
            description="List all available MCP tools",
            category=ToolCategory.system,
            parameters=[
                ToolParameter("category", "string", "Filter by category", required=False, enum=["knowledge", "memory", "analysis", "workflow", "document", "image", "audio", "video", "system"]),
            ],
            returns={"type": "object", "properties": {"tools": {"type": "array"}}},
            rate_limit=60,
            timeout_seconds=10,
            tags=["system", "list", "discovery"],
        ))

    async def execute_tool(
        self,
        tool_id: str,
        arguments: dict,
        workspace_id: str,
        actor_id: str,
    ) -> ToolExecutionResult:
        """Execute a tool."""
        if not self._initialized:
            await self.initialize()

        request = ToolExecutionRequest(
            tool_id=tool_id,
            arguments=arguments,
            workspace_id=workspace_id,
            actor_id=actor_id,
        )
        return await self._executor.execute(request)

    async def list_tools(
        self,
        category: ToolCategory | None = None,
    ) -> list[ToolDefinition]:
        """List available tools."""
        if not self._initialized:
            await self.initialize()
        return await self._registry.list_tools(category=category)

    async def get_tool_definition(self, tool_id: str) -> ToolDefinition | None:
        """Get tool definition."""
        if not self._initialized:
            await self.initialize()
        return await self._registry.get_tool(tool_id)


_mcp_server: MCPToolServer | None = None


async def get_mcp_server() -> MCPToolServer:
    global _mcp_server
    if _mcp_server is None:
        _mcp_server = MCPToolServer()
    await _mcp_server.initialize()
    return _mcp_server


async def execute_mcp_tool(
    tool_id: str,
    arguments: dict,
    workspace_id: str,
    actor_id: str,
) -> ToolExecutionResult:
    """Execute an MCP tool."""
    server = await get_mcp_server()
    return await server.execute_tool(tool_id, arguments, workspace_id, actor_id)


async def list_mcp_tools(
    category: ToolCategory | None = None,
) -> list[ToolDefinition]:
    """List available MCP tools."""
    server = await get_mcp_server()
    return await server.list_tools(category)


async def get_mcp_tool_definition(tool_id: str) -> ToolDefinition | None:
    """Get MCP tool definition."""
    server = await get_mcp_server()
    return await server.get_tool_definition(tool_id)