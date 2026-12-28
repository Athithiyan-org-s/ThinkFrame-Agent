"""Typed low-risk tool boundary. Caller data is never executable code."""
import asyncio
from hashlib import sha256
import json
import os
import re
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, model_validator
from execution_json import decode_execution_json
from media_render_contracts import parse_design, validate_artifact
from text_evidence import check_text_receipt

SOCKET = "/run/thinkframe/tools/tool.sock"
MAX_FRAME = 64 * 1024
ToolName = Literal["text_stats", "sha256", "json_keys", "media_info", "line_diff", "render_media", "knowledge_search", "graph_advance"]


class ToolCapability(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    name: ToolName
    description: str
    fields: tuple[str, ...]
    agent_grant: bool
    input_bytes: int = 16384
    external_effect: Literal[False] = False


CAPABILITIES = {tool.name: tool for tool in (
    ToolCapability(name="text_stats", description="Count UTF-8 bytes, characters, lines and whitespace-delimited words.",
                   fields=("bytes","characters","lines","words"), agent_grant=True),
    ToolCapability(name="sha256", description="SHA-256 of the exact UTF-8 input.",
                   fields=("sha256",), agent_grant=True),
    ToolCapability(name="line_diff", description="Compare up to 512 lines per version separated by a line containing --- revised ---.",
                   fields=("added","removed","unchanged"), agent_grant=True),
    ToolCapability(name="json_keys", description="List the top-level names of a JSON object.",
                   fields=("keys",), agent_grant=False),
    ToolCapability(name="render_media", description="Render one reviewed small procedural graphic or melody.",
                   fields=("mime","bytes","sha256","hex"), agent_grant=False,input_bytes=4096),
    ToolCapability(name="media_info", description="Inspect a hexadecimal media header sample, up to 4096 raw bytes.",
                   fields=("metadata","bytes","sha256"), agent_grant=False, input_bytes=8192),
    ToolCapability(name="knowledge_search", description="Search actor-authorized workspace knowledge and return source-bound citations.",
                   fields=("count","citations"), agent_grant=False, input_bytes=512),
)}


def json_object_keys(source: str) -> list[str]:
    value = decode_execution_json(source)
    if not isinstance(value, dict) or len(value) > 128 or any(len(key.encode()) > 256 for key in value):
        raise ValueError("Expected a bounded JSON object")
    return sorted(value)


class ToolRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    invocation_id: UUID
    workspace_id: UUID
    name: ToolName
    input: str = Field(max_length=16384, repr=False)
    payload_digest: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")


    @model_validator(mode="after")
    def structured_input(self):
        if self.name == "json_keys":
            json_object_keys(self.input)
        elif self.name == "render_media":
            parse_design(self.input)
        return self


class ToolResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    invocation_id: UUID
    data: dict | None = Field(repr=False)
    error: str | None


def _checked_reply(frame: bytes, request: ToolRequest) -> ToolResult:
    # The same field cannot be both a failure and a success. Check duplicate
    # names (including nested names) before model validation can erase them.
    raw = decode_execution_json(frame)
    if not isinstance(raw, dict) or raw.get("invocation_id") != str(request.invocation_id):
        raise ValueError("Invalid invocation binding")
    result = ToolResult.model_validate(raw)
    if (result.error is None) == (result.data is None):
        raise ValueError("Invalid tool outcome")
    if result.error is None:
        verify_tool_result(request.name, result.data, request.input)
    elif result.error not in {"INVALID_INPUT", "TOOL_NOT_ALLOWED"} and result.error not in {
        "json_keys": {"INVALID_JSON", "JSON_OBJECT_REQUIRED", "JSON_KEYS_EXCEED_BOUND"},
        "media_info": {"INVALID_MEDIA_SAMPLE"},
        "render_media": {"INVALID_MEDIA_DESIGN"},
    }.get(request.name, ()):
        raise ValueError("Invalid tool error")
    return result


class ToolUnavailable(Exception):
    pass


def enabled():
    return os.getenv("THINKFRAME_RUST_TOOLS_ENABLED") == "true"


class ToolRegistry:
    """The trusted caller must authenticate and reauthorize the workspace.
    Only pure text/hash/JSON tools are accepted. Approvals cannot grant
    additional capabilities or arbitrary execution through this registry.
    """
    def __init__(self):
        self.capacity = asyncio.Semaphore(4)

    async def execute(self, request: ToolRequest, *, authorize, on_dispatch=None, on_response=None, before_dispatch=None):
        if request.name == "graph_advance":
            raise ToolUnavailable("INTERNAL_GRAPH_CONTROLLER_ONLY")
        if not enabled():
            raise ToolUnavailable("TOOL_DISABLED")
        request = ToolRequest.model_validate(request.model_dump())
        if request.name=="knowledge_search":
            raise ToolUnavailable("KNOWLEDGE_SEARCH_REQUIRES_FENCED_WORKFLOW")
        input_bytes = request.input.encode("utf-8")
        if (len(input_bytes) > CAPABILITIES[request.name].input_bytes
                or (request.payload_digest is not None and
                    sha256(input_bytes).hexdigest() != request.payload_digest)):
            raise ToolUnavailable("INVALID_INPUT")
        async with asyncio.timeout(4), self.capacity:
            await authorize(request.workspace_id)
            body = json.dumps({"invocation_id": str(request.invocation_id),
                "name": request.name, "input": request.input,
                **({"input_digest": request.payload_digest} if request.payload_digest else {})}, ensure_ascii=False,
                separators=(",", ":")).encode()
            if len(body) > MAX_FRAME:
                raise ToolUnavailable("INVALID_INPUT")
            reader = writer = None
            try:
                reader, writer = await asyncio.open_unix_connection(SOCKET)
                if before_dispatch is not None:
                    await before_dispatch()
                if on_dispatch is not None:
                    on_dispatch()
                writer.write(len(body).to_bytes(4, "big") + body)
                await writer.drain()
                length = int.from_bytes(await reader.readexactly(4), "big")
                if not 1 <= length <= MAX_FRAME:
                    raise ValueError("Invalid frame")
                result = _checked_reply(await reader.readexactly(length), request)
                # A validated response is accounting evidence even if the
                # following authorization check prevents its publication.
                if on_response is not None:
                    on_response()
                await authorize(request.workspace_id)
                return result
            except (OSError, ValueError, RecursionError, asyncio.IncompleteReadError):
                raise ToolUnavailable("TOOL_UNAVAILABLE") from None
            finally:
                if writer is not None:
                    writer.close()
                    try:
                        await writer.wait_closed()
                    except OSError:
                        pass


def valid_media_result(data: dict) -> bool:
    if (set(data) != {"bytes", "sha256", "metadata"}
            or type(data["bytes"]) is not int or not 8 <= data["bytes"] <= 4096
            or not isinstance(data["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", data["sha256"])
            or not isinstance(data["metadata"], dict)):
        return False
    metadata = data["metadata"]
    match metadata.get("format"):
        case "png":
            ranges = {"width": (1, 1000000), "height": (1, 1000000)}
        case "pcm-wav":
            ranges = {
                "channels": (1, 8), "sample_rate": (1, 384000), "bits_per_sample": (8, 32),
                "frames": (0, 4096), "duration_ms": (0, 4096000),
                "peak_per_mille": (0, 1000), "rms_per_mille": (0, 1000),
            }
        case "mp4-container":
            return (metadata.keys() == {"format", "major_brand"}
                    and metadata["major_brand"] in ("isom", "iso2", "mp41", "mp42", "avc1", "M4V "))
        case _:
            return False
    return metadata.keys() == {"format", *ranges} and all(
        type(metadata[key]) is int and low <= metadata[key] <= high
        for key, (low, high) in ranges.items()
    )


def _check_media_sample(source: str, data: dict) -> None:
    if not re.fullmatch(r"(?:[a-fA-F0-9]{2}){8,4096}", source):
        raise ValueError("Invalid media sample")
    raw = bytes.fromhex(source)
    if len(raw) != data["bytes"] or sha256(raw).hexdigest() != data["sha256"]:
        raise ValueError("Media sample changed")
    info = data["metadata"]
    if info["format"] == "png":
        valid = (len(raw) >= 33 and raw[:16] == b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
                 and info["width"] == int.from_bytes(raw[16:20], "big")
                 and info["height"] == int.from_bytes(raw[20:24], "big"))
    elif info["format"] == "mp4-container":
        size = int.from_bytes(raw[:4], "big")
        valid = (16 <= size <= len(raw) and size % 4 == 0 and raw[4:8] == b"ftyp"
                 and raw[8:12] == info["major_brand"].encode())
    else:
        valid = (raw[:4] == b"RIFF" and raw[8:12] == b"WAVE"
                 and int.from_bytes(raw[4:8], "little") + 8 == len(raw)
                 and info["duration_ms"] == info["frames"] * 1000 // info["sample_rate"]
                 and info["bits_per_sample"] in (8, 16, 24, 32)
                 and info["rms_per_mille"] <= info["peak_per_mille"])
    if not valid:
        raise ValueError("Inconsistent media header")


def verify_tool_result(name: ToolName, data: object, source: str) -> list[str]:
    """Check the wire shape before comparing values (bool equals int in Python)."""
    if not valid_tool_result(name, data):
        raise ValueError("Invalid tool result")
    if name in ("text_stats", "sha256", "line_diff"):
        return check_text_receipt(name, source, data)
    if name in ("json_keys", "media_info", "render_media"):
        if not isinstance(source, str) or len(source.encode()) > CAPABILITIES[name].input_bytes:
            raise ValueError("Invalid tool input")
    if name == "json_keys":
        if data["keys"] != json_object_keys(source):
            raise ValueError("Unconfirmed JSON fields")
    elif name == "media_info":
        _check_media_sample(source, data)
    elif name == "render_media":
        design = parse_design(source)
        if design.kind == "graphic":
            palette = b"".join(bytes((b, g, r, 0)) for r, g, b in design.palette)
            if (data["mime"] != "image/bmp" or data["bytes"] != 54 + len(palette) + 16384
                    or not bytes.fromhex(data["hex"])[54:].startswith(palette)):
                raise ValueError("Unconfirmed image palette")
        elif data["mime"] != "audio/wav" or data["bytes"] != 44 + design.duration_ms * 8:
            raise ValueError("Unconfirmed audio duration")
    return []


def valid_tool_result(name: ToolName, data: object) -> bool:
    """Use the same result boundary for fresh and checkpointed pure tools."""
    if not isinstance(data, dict) or (name not in CAPABILITIES and name != "graph_advance"):
        return False
    if name == "sha256":
        valid = set(data) == {"sha256"} and isinstance(data["sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", data["sha256"])
    elif name == "text_stats":
        valid = set(data) == {"bytes", "characters", "words", "lines"} and all(
            type(v) is int and 0 <= v <= 16384 for v in data.values())
    elif name == "line_diff":
        valid = (set(data) == {"added","removed","unchanged"}
                 and all(type(n) is int and 0 <= n <= 512 for n in data.values())
                 and max(data["added"],data["removed"]) + data["unchanged"] <= 512)
    elif name == "media_info":
        valid = valid_media_result(data)
    elif name == "render_media":
        valid = validate_artifact(data)
    elif name == "knowledge_search":
        citations=data.get("citations")
        valid=(set(data)=={"count","citations"} and type(data.get("count")) is int
            and 0<=data["count"]<=3 and isinstance(citations,list)
            and len(citations)==data["count"] and all(
                isinstance(item,dict) and set(item)=={
                    "document_id","revision","ordinal","start_character","excerpt"}
                and isinstance(item["document_id"],str) and re.fullmatch(
                    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",item["document_id"])
                and isinstance(item["revision"],str) and re.fullmatch(r"[a-f0-9]{64}",item["revision"])
                and type(item["ordinal"]) is int and 0<=item["ordinal"]<=511
                and type(item["start_character"]) is int and 0<=item["start_character"]<=262143
                and isinstance(item["excerpt"],str) and 1<=len(item["excerpt"])<=240
                and "\x00" not in item["excerpt"]
                for item in citations))
    elif name == "graph_advance":
        admitted=data.get("admitted")
        waiting=data.get("waiting")
        blocked=data.get("blocked")
        valid=(set(data)=={"admitted","waiting","blocked"}
            and isinstance(admitted,list) and len(admitted)<=15
            and all(isinstance(item,dict) and set(item)=={"node","job_id"}
                and isinstance(item["node"],str) and re.fullmatch(r"[a-z][a-z0-9_-]{0,15}",item["node"])
                and isinstance(item["job_id"],str) and re.fullmatch(
                    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",item["job_id"])
                for item in admitted)
            and isinstance(waiting,list) and len(waiting)<=15
            and all(isinstance(item,str) and re.fullmatch(r"[a-z][a-z0-9_-]{0,15}",item) for item in waiting)
            and isinstance(blocked,list) and len(blocked)<=15
            and all(isinstance(item,str) and re.fullmatch(r"[a-z][a-z0-9_-]{0,15}",item) for item in blocked))
        if valid:
            identities = [item["node"] for item in admitted] + waiting + blocked
            jobs = [item["job_id"] for item in admitted]
            valid = (len(identities) <= 15 and len(set(identities)) == len(identities)
                     and len(set(jobs)) == len(jobs))
    else:
        valid = set(data) == {"keys"} and isinstance(data["keys"], list) and len(data["keys"]) <= 128 and all(
            isinstance(k, str) and len(k.encode()) <= 256 for k in data["keys"])
    return bool(valid)
