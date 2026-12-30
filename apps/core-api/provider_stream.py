"""Bounded offline SSE normalization; this module never opens a network connection."""

import asyncio
import codecs
import math
import re
from collections.abc import AsyncIterator
from contextlib import aclosing, suppress
from dataclasses import dataclass
from decimal import Decimal
from typing import Literal, cast

from catalog_support import decode_catalog_json
from provider_contracts import Finish, FinishReason, ProviderStreamError, StreamEvent, TextDelta, TokenUsage

Protocol = Literal["openai", "openrouter", "groq", "gemini", "deepseek"]


@dataclass(frozen=True, slots=True)
class StreamLimits:
    max_bytes: int = 4 * 1024 * 1024
    max_frame: int = 128 * 1024
    max_events: int = 10_000
    timeout_seconds: float = 30

    def __post_init__(self):
        if not (type(self.max_bytes) is int and 0 < self.max_bytes <= 4 * 1024 * 1024
                and type(self.max_frame) is int and 0 < self.max_frame <= 128 * 1024
                and type(self.max_events) is int and 0 < self.max_events <= 10_000
                and type(self.timeout_seconds) in (float, int) and math.isfinite(self.timeout_seconds)
                and 0 < self.timeout_seconds <= 30):
            raise ValueError("Invalid stream bounds")


async def _next_chunk(source: AsyncIterator[bytes], deadline: float, cancel: asyncio.Event | None) -> bytes:
    remaining = deadline - asyncio.get_running_loop().time()
    if cancel is not None and cancel.is_set():
        raise ProviderStreamError("PROVIDER_STREAM_CANCELLED")
    if remaining <= 0:
        raise ProviderStreamError("PROVIDER_STREAM_TIMEOUT")
    read = asyncio.ensure_future(source.__anext__())
    watch = asyncio.create_task(cancel.wait()) if cancel is not None else None
    tasks = (read, watch) if watch is not None else (read,)
    try:
        done, _ = await asyncio.wait(tasks, timeout=remaining, return_when=asyncio.FIRST_COMPLETED)
        if watch is not None and watch in done:
            raise ProviderStreamError("PROVIDER_STREAM_CANCELLED")
        if read not in done:
            raise ProviderStreamError("PROVIDER_STREAM_TIMEOUT")
        return read.result()
    finally:
        for task in tasks:
            if not task.done():
                task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


async def _close(source: AsyncIterator[bytes]) -> None:
    close = getattr(source, "aclose", None)
    if close is not None:
        with suppress(Exception):
            async with asyncio.timeout(1):
                await close()


async def _frames(source: AsyncIterator[bytes], limits: StreamLimits, cancel: asyncio.Event | None) -> AsyncIterator[tuple[str, str]]:
    decoder = codecs.getincrementaldecoder("utf-8")("strict")
    deadline = asyncio.get_running_loop().time() + limits.timeout_seconds
    buffer = ""
    data_lines: list[str] = []
    name = ""
    frame_bytes = 0
    total = 0
    events = 0

    def line_event(line: str) -> tuple[str, str] | None:
        nonlocal frame_bytes, name, events
        if not line:
            event, payload = name, "\n".join(data_lines)
            data_lines.clear()
            name, frame_bytes = "", 0
            if event == "error" or payload:
                events += 1
                if events > limits.max_events:
                    raise ProviderStreamError("PROVIDER_STREAM_LIMIT")
                return event, payload
            return None
        frame_bytes += len(line.encode("utf-8")) + 1
        if frame_bytes > limits.max_frame:
            raise ProviderStreamError("PROVIDER_STREAM_LIMIT")
        if line.startswith(":"):
            return None
        field, _, value = line.partition(":")
        if value.startswith(" "):
            value = value[1:]
        if field == "data":
            data_lines.append(value)
        elif field == "event":
            name = value
        return None

    try:
        while True:
            eof = False
            try:
                chunk = await _next_chunk(source, deadline, cancel)
                if not isinstance(chunk, bytes):
                    raise ProviderStreamError("PROVIDER_STREAM_INVALID")
                total += len(chunk)
                if total > limits.max_bytes:
                    raise ProviderStreamError("PROVIDER_STREAM_LIMIT")
                buffer += decoder.decode(chunk)
            except StopAsyncIteration:
                eof = True
                buffer += decoder.decode(b"", final=True)
            start = 0
            for match in re.finditer(r"\r\n|\r|\n", buffer):
                if match.group() == "\r" and match.end() == len(buffer) and not eof:
                    break
                event = line_event(buffer[start:match.start()])
                start = match.end()
                if cancel is not None and cancel.is_set():
                    raise ProviderStreamError("PROVIDER_STREAM_CANCELLED")
                if asyncio.get_running_loop().time() >= deadline:
                    raise ProviderStreamError("PROVIDER_STREAM_TIMEOUT")
                if event is not None:
                    yield event
            buffer = buffer[start:]
            if frame_bytes + len(buffer.encode("utf-8")) > limits.max_frame:
                raise ProviderStreamError("PROVIDER_STREAM_LIMIT")
            if eof:
                if buffer or data_lines or name:
                    raise ProviderStreamError("PROVIDER_STREAM_TRUNCATED")
                return
    except UnicodeError:
        raise ProviderStreamError("PROVIDER_STREAM_INVALID") from None
    except ProviderStreamError:
        raise
    except Exception:
        raise ProviderStreamError("PROVIDER_STREAM_FAILED") from None
    finally:
        await _close(source)


def _record(value: object) -> dict:
    if not isinstance(value, dict):
        raise ProviderStreamError("PROVIDER_STREAM_INVALID")
    return value


def _count(value: object) -> int | None:
    if value is None:
        return None
    if type(value) is not int or not 0 <= value <= 2**53 - 1:
        raise ProviderStreamError("PROVIDER_STREAM_INVALID")
    return value


def _usage(value: object, fields: tuple[str, str, str]) -> TokenUsage:
    data = _record(value)
    cost = data.get("cost")
    zero = False
    if cost is not None:
        zero = (type(cost) in (int, Decimal) and cost == 0) or (isinstance(cost, str) and re.fullmatch(r"0+(?:\.0+)?", cost) is not None)
        if not zero:
            raise ProviderStreamError("PROVIDER_COST_UNSAFE")
    return TokenUsage(*(_count(data.get(field)) for field in fields), cost_status="zero_reported" if zero else "unknown")


_OPENAI_FIELDS = ("prompt_tokens", "completion_tokens", "total_tokens")
_GEMINI_FIELDS = ("promptTokenCount", "candidatesTokenCount", "totalTokenCount")


def _payload(data: str) -> dict:
    try:
        return _record(decode_catalog_json(data.encode("utf-8"), exact_floats=True))
    except (ValueError, ArithmeticError, UnicodeError, RecursionError):
        raise ProviderStreamError("PROVIDER_STREAM_INVALID") from None


def _single(value: object) -> list:
    if not isinstance(value, list) or len(value) > 1:
        raise ProviderStreamError("PROVIDER_STREAM_INVALID")
    return value


def _index(choice: dict) -> None:
    if "index" in choice and (type(choice["index"]) is not int or choice["index"] != 0):
        raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")


class _Compatible:
    def __init__(self, groq: bool):
        self.reason: FinishReason | None = None
        self.usage: TokenUsage | None = None
        self.groq = groq

    def consume(self, data: str) -> StreamEvent | None:
        if data == "[DONE]":
            if self.reason is None:
                raise ProviderStreamError("PROVIDER_STREAM_TRUNCATED")
            return Finish(self.reason, self.usage)
        chunk = _payload(data)
        if chunk.get("error") is not None:
            raise ProviderStreamError("PROVIDER_STREAM_FAILED")
        raw_usage = chunk.get("usage")
        nested = None
        if self.groq and chunk.get("x_groq") is not None:
            nested = _record(chunk["x_groq"]).get("usage")
        if raw_usage is not None or nested is not None:
            if self.usage is not None:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            self.usage = _usage(raw_usage if raw_usage is not None else nested, _OPENAI_FIELDS)
            if raw_usage is not None and nested is not None and _usage(nested, _OPENAI_FIELDS) != self.usage:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
        choices = _single(chunk.get("choices"))
        if not choices:
            if raw_usage is None and nested is None:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            return None
        if self.reason is not None:
            raise ProviderStreamError("PROVIDER_STREAM_INVALID")
        choice = _record(choices[0])
        _index(choice)
        delta = _record(choice.get("delta") if choice.get("delta") is not None else {})
        if any(delta.get(key) is not None for key in ("tool_calls", "function_call", "audio", "images")):
            raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
        reason = choice.get("finish_reason")
        if reason in ("error", "insufficient_system_resource", "aborted"):
            raise ProviderStreamError("PROVIDER_STREAM_FAILED")
        if reason is not None:
            if reason not in ("stop", "length", "content_filter"):
                raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
            self.reason = cast(FinishReason, reason)
        text = delta.get("content")
        if text is None or text == "":
            return None
        if not isinstance(text, str):
            raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
        return TextDelta(text)


class _Gemini:
    def __init__(self):
        self.reason: FinishReason | None = None
        self.usage: TokenUsage | None = None
        self.seen_candidate = False

    def consume(self, data: str) -> TextDelta | None:
        chunk = _payload(data)
        if chunk.get("error") is not None:
            raise ProviderStreamError("PROVIDER_STREAM_FAILED")
        if chunk.get("usageMetadata") is not None:
            current = _usage(chunk["usageMetadata"], _GEMINI_FIELDS)
            if self.usage is not None:
                for before, after in zip((self.usage.input_tokens, self.usage.output_tokens, self.usage.total_tokens), (current.input_tokens, current.output_tokens, current.total_tokens)):
                    if before is not None and (after is None or after < before):
                        raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            self.usage = current
        candidates = _single(chunk.get("candidates", []))
        feedback = chunk.get("promptFeedback")
        blocked = _record(feedback).get("blockReason") if feedback is not None else None
        if blocked and blocked != "BLOCK_REASON_UNSPECIFIED":
            if candidates or self.seen_candidate or self.reason is not None:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            if blocked not in ("SAFETY", "BLOCKLIST", "PROHIBITED_CONTENT", "IMAGE_SAFETY"):
                raise ProviderStreamError("PROVIDER_STREAM_FAILED")
            self.reason = "content_filter"
            return None
        if not candidates:
            if chunk.get("usageMetadata") is None:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            return None
        if self.reason is not None:
            raise ProviderStreamError("PROVIDER_STREAM_INVALID")
        self.seen_candidate = True
        candidate = _record(candidates[0])
        _index(candidate)
        reason = candidate.get("finishReason")
        if reason not in (None, "", "FINISH_REASON_UNSPECIFIED"):
            if reason == "STOP":
                self.reason = "stop"
            elif reason == "MAX_TOKENS":
                self.reason = "length"
            elif reason in ("SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"):
                self.reason = "content_filter"
            else:
                raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
        content = candidate.get("content")
        if content is None:
            if self.reason is None:
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            return None
        parts = _record(content).get("parts", [])
        if not isinstance(parts, list):
            raise ProviderStreamError("PROVIDER_STREAM_INVALID")
        text = []
        for value in parts:
            part = _record(value)
            if set(part) - {"text", "thought", "thoughtSignature"}:
                raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
            if not isinstance(part.get("text"), str) or ("thought" in part and type(part["thought"]) is not bool):
                raise ProviderStreamError("PROVIDER_STREAM_INVALID")
            if not part.get("thought", False):
                text.append(part["text"])
        return TextDelta("".join(text)) if any(text) else None


async def decode_text_stream(source: AsyncIterator[bytes], protocol: Protocol, *, limits: StreamLimits | None = None, cancel: asyncio.Event | None = None) -> AsyncIterator[StreamEvent]:
    """Normalize text only. Compatible streams need [DONE]; Gemini needs clean EOF after finishReason."""
    if protocol not in ("openai", "openrouter", "groq", "gemini", "deepseek"):
        await _close(source)
        raise ProviderStreamError("PROVIDER_STREAM_UNSUPPORTED")
    state = _Gemini() if protocol == "gemini" else _Compatible(protocol == "groq")
    terminal: Finish | None = None
    async with aclosing(_frames(source, limits or StreamLimits(), cancel)) as frames:
        async for name, data in frames:
            if name == "error":
                raise ProviderStreamError("PROVIDER_STREAM_FAILED")
            event = state.consume(data)
            if isinstance(event, Finish):
                terminal = event
                break
            if event is not None:
                yield event
        if terminal is None:
            if protocol != "gemini" or state.reason is None:
                raise ProviderStreamError("PROVIDER_STREAM_TRUNCATED")
            terminal = Finish(state.reason, state.usage)
    yield terminal
