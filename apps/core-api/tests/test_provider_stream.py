import asyncio
import json
from contextlib import aclosing

import pytest

from provider_contracts import Finish, ProviderStreamError, TextDelta, TokenUsage
from provider_stream import StreamLimits, decode_text_stream


def frame(value):
    return 'data: ' + (value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)) + '\n\n'


def chunk(text=None, reason=None, **extra):
    return {"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": reason}], **extra}


async def fragments(data, width=1):
    if isinstance(data, str):
        data = data.encode()
    for i in range(0, len(data), width):
        yield data[i:i + width]


def collect(data, protocol="openai", **kwargs):
    async def run():
        return [event async for event in decode_text_stream(fragments(data), protocol, **kwargs)]
    return asyncio.run(run())


@pytest.mark.parametrize("protocol", ["openai", "openrouter", "groq"])
@pytest.mark.parametrize("eol", ["\n", "\r\n", "\r"])
def test_compatible_fragmented_unicode_and_usage(protocol, eol):
    data = ': keepalive\n\n' + frame(chunk("Hello 🌍")) + frame(chunk(reason="stop")) + frame({"choices": [], "usage": {"prompt_tokens": 4, "completion_tokens": 2, "total_tokens": 6}}) + frame('[DONE]')
    assert collect(data.replace('\n', eol), protocol) == [TextDelta("Hello 🌍"), Finish("stop", TokenUsage(4, 2, 6))]


def test_groq_nested_usage_and_missing_cost():
    data = frame(chunk("a")) + frame(chunk(reason="length", x_groq={"usage": {"prompt_tokens": 2, "completion_tokens": 1, "total_tokens": 3}})) + frame('[DONE]')
    assert collect(data, "groq") == [TextDelta("a"), Finish("length", TokenUsage(2, 1, 3))]


def test_compatible_missing_usage_not_free_and_terminal_once():
    assert collect(frame(chunk(reason="stop")) + frame('[DONE]') * 2) == [Finish("stop", None)]


def test_reported_zero_cost_is_only_metadata():
    data = frame(chunk(reason="stop", usage={"cost": "0.00"})) + frame('[DONE]')
    assert collect(data) == [Finish("stop", TokenUsage(None, None, None, "zero_reported"))]


@pytest.mark.parametrize("cost", [1, -1, 0.1, "unknown", "0.1", True, {}])
def test_paid_or_invalid_cost_rejected(cost):
    with pytest.raises(ProviderStreamError, match="^PROVIDER_COST_UNSAFE$"):
        collect(frame(chunk(reason="stop", usage={"cost": cost})) + frame('[DONE]'))


def test_underflow_is_not_zero_cost():
    with pytest.raises(ProviderStreamError, match="^PROVIDER_COST_UNSAFE$"):
        collect(frame('{"choices":[],"usage":{"cost":1e-400}}'))


@pytest.mark.parametrize("data,code", [
    (frame('[DONE]'), "TRUNCATED"),
    (frame(chunk("partial")), "TRUNCATED"),
    (frame(chunk(reason="stop")), "TRUNCATED"),
    ('data: [DONE]', "TRUNCATED"),
    (frame('{bad'), "INVALID"),
    (frame('{"choices":[],"choices":[]}'), "INVALID"),
    (b'data: \xff\n\n', "INVALID"),
    (frame({"error": {"message": "private secret"}}), "FAILED"),
    ('event: error\ndata: private\n\n', "FAILED"),
    (frame({"choices": [{"delta": {"tool_calls": []}}]}), "UNSUPPORTED"),
    (frame({"choices": [{"index": 1, "delta": {}}]}), "UNSUPPORTED"),
    (frame({"choices": [{}, {}]}), "INVALID"),
    (frame(chunk(reason="stop")) + frame(chunk("late")), "INVALID"),
    (frame(chunk(reason="stop", usage={"total_tokens": True})), "INVALID"),
    (frame(chunk(reason="stop", usage={"total_tokens": -1})), "INVALID"),
    (frame(chunk(reason="tool_calls")), "UNSUPPORTED"),
    (frame(chunk(reason="error")), "FAILED"),
])
def test_compatible_errors(data, code):
    with pytest.raises(ProviderStreamError, match="^PROVIDER_STREAM_" + code + "$"):
        collect(data)


def gemini(text=None, reason=None, **extra):
    candidate = {"index": 0}
    if text is not None:
        candidate["content"] = {"parts": [{"text": text}]}
    if reason is not None:
        candidate["finishReason"] = reason
    return {"candidates": [candidate], **extra}


def test_gemini_native_sse():
    data = frame(gemini("First 🌍", usageMetadata={"promptTokenCount": 3, "candidatesTokenCount": 1, "totalTokenCount": 4}))
    data += frame({"candidates": [{"content": {"parts": [{"text": "hidden", "thought": True}, {"text": " second"}]}, "finishReason": "STOP"}], "usageMetadata": {"promptTokenCount": 3, "candidatesTokenCount": 2, "totalTokenCount": 7}})
    assert collect(data, "gemini") == [TextDelta("First 🌍"), TextDelta(" second"), Finish("stop", TokenUsage(3, 2, 7))]


@pytest.mark.parametrize("reason,expected", [("MAX_TOKENS", "length"), ("SAFETY", "content_filter"), ("RECITATION", "content_filter")])
def test_gemini_finish(reason, expected):
    assert collect(frame(gemini(reason=reason)), "gemini") == [Finish(expected, None)]


def test_gemini_prompt_block():
    assert collect(frame({"promptFeedback": {"blockReason": "SAFETY"}}), "gemini") == [Finish("content_filter", None)]


@pytest.mark.parametrize("data,code", [
    (frame(gemini("partial")), "TRUNCATED"),
    (frame(gemini(reason="STOP")) * 2, "INVALID"),
    (frame(gemini(reason="STOP")) + frame('[DONE]'), "INVALID"),
    (frame(gemini(reason="MALFORMED_FUNCTION_CALL")), "UNSUPPORTED"),
    (frame({"candidates": [{"content": {"parts": [{"functionCall": {}}]}}]}), "UNSUPPORTED"),
    (frame(gemini("a", usageMetadata={"totalTokenCount": 5})) + frame(gemini(reason="STOP", usageMetadata={"totalTokenCount": 4})), "INVALID"),
])
def test_gemini_errors(data, code):
    with pytest.raises(ProviderStreamError, match="^PROVIDER_STREAM_" + code + "$"):
        collect(data, "gemini")


@pytest.mark.parametrize("limits", [StreamLimits(max_bytes=12), StreamLimits(max_frame=12), StreamLimits(max_events=1)])
def test_bounds(limits):
    with pytest.raises(ProviderStreamError, match="^PROVIDER_STREAM_LIMIT$"):
        collect(frame(chunk("a")) + frame(chunk(reason="stop")) + frame('[DONE]'), limits=limits)


def test_multiline_data_and_comments():
    data = 'data: {"choices":\ndata: [{"delta":{"content":"ok"}}]}\n\n' + frame(chunk(reason="stop")) + frame('[DONE]')
    assert collect(data) == [TextDelta("ok"), Finish("stop", None)]


@pytest.mark.parametrize("mode", ["timeout", "event", "task"])
def test_pending_reader_cancellation_timeout_and_cleanup(mode):
    async def run():
        started, closed, cancel = asyncio.Event(), asyncio.Event(), asyncio.Event()

        async def stalled():
            try:
                started.set()
                await asyncio.Event().wait()
                yield b''
            finally:
                closed.set()

        async def consume():
            return [event async for event in decode_text_stream(stalled(), "openai", limits=StreamLimits(timeout_seconds=0.05 if mode == "timeout" else 2), cancel=cancel)]

        task = asyncio.create_task(consume())
        await started.wait()
        if mode == "task":
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        else:
            if mode == "event":
                cancel.set()
            with pytest.raises(ProviderStreamError, match="^PROVIDER_STREAM_" + ("CANCELLED" if mode == "event" else "TIMEOUT") + "$"):
                await task
        assert closed.is_set()

    asyncio.run(run())


def test_terminal_and_early_close_clean_up_source():
    async def run():
        for complete in (True, False):
            closed = asyncio.Event()

            async def source():
                try:
                    yield frame(chunk("x")).encode()
                    yield (frame(chunk(reason="stop")) + frame('[DONE]')).encode()
                    await asyncio.Event().wait()
                finally:
                    closed.set()

            async with aclosing(decode_text_stream(source(), "openai")) as events:
                assert await events.__anext__() == TextDelta("x")
                if complete:
                    assert await events.__anext__() == Finish("stop", None)
                    assert closed.is_set()
            assert closed.is_set()
    asyncio.run(run())
