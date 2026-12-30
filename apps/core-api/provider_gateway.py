"""Provider registry and offline-only execution. No production inference transport."""

import asyncio
from collections.abc import AsyncIterator, Mapping
from contextlib import aclosing

from provider_contracts import (
    CatalogDiscovery, CatalogMetadata, ExecutionAdapter, ExecutionDecision, ExecutionPolicy,
    ExecutionRequest, ExecutionResponse, Finish, HostedProvider, ProviderStreamError, StreamEvent, TextDelta, TokenUsage,
)


class GatewayError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


class DiscoveryRegistry:
    """Fixed, trusted adapter registration; does not accept arbitrary URLs or credentials."""
    def __init__(self, adapters: Mapping[HostedProvider, CatalogDiscovery]):
        required = {"openrouter", "gemini", "groq"}
        if not required <= set(adapters) <= required | {"deepseek"}:
            raise ValueError("Incomplete provider registry")
        self._adapters = dict(adapters)

    async def discover(self, provider: HostedProvider) -> CatalogMetadata:
        adapter = self._adapters.get(provider)
        if adapter is None:
            raise GatewayError("PROVIDER_UNKNOWN")
        result = await adapter()
        if (result.verifiedHostedFree != 0 or result.totalDiscovered != len(result.models)
                or any(getattr(model, "providerId", None) != provider or getattr(model, "freeEligible", None) is not False for model in result.models)):
            raise GatewayError("FREE_PROVIDER_NOT_VERIFIED")
        return result


def _valid_usage(usage: TokenUsage | None) -> bool:
    return usage is None or (isinstance(usage, TokenUsage)
        and usage.cost_status in ("unknown", "zero_reported")
        and all(value is None or (type(value) is int and 0 <= value <= 2**53 - 1)
                for value in (usage.input_tokens, usage.output_tokens, usage.total_tokens)))


class DenyExecutionPolicy:
    async def authorize(self, request: ExecutionRequest) -> ExecutionDecision:
        return ExecutionDecision(False, "LIVE_EXECUTION_DISABLED")


class OfflineGateway:
    """Injected synthetic adapter only. Never resolves or executes real providers."""
    def __init__(self, adapter: ExecutionAdapter | None = None, policy: ExecutionPolicy | None = None):
        if adapter is not None and adapter.provider_id != "synthetic":
            raise ValueError("Real execution disabled")
        self._adapter = adapter
        self._policy = policy or DenyExecutionPolicy()

    async def stream(self, request: ExecutionRequest) -> AsyncIterator[StreamEvent]:
        if request.model.provider_id != "synthetic" or request.credential is not None or self._adapter is None:
            raise GatewayError("LIVE_EXECUTION_DISABLED")
        if sum(len(message.content.encode("utf-8")) for message in request.messages) > 64 * 1024:
            raise GatewayError("INVALID_REQUEST")
        terminal = None
        total = 0
        count = 0
        deadline = asyncio.get_running_loop().time() + request.timeout_seconds
        try:
            async with asyncio.timeout_at(deadline):
                decision = await self._policy.authorize(request)
            if not decision.allowed or decision.code != "AUTHORIZED":
                raise GatewayError(decision.code if not decision.allowed and decision.code != "AUTHORIZED" else "FREE_PROVIDER_NOT_VERIFIED")
            async with aclosing(self._adapter.stream(request)) as events:
                while True:
                    try:
                        async with asyncio.timeout_at(deadline):
                            event = await events.__anext__()
                    except StopAsyncIteration:
                        break
                    count += 1
                    if count > 10_000 or terminal is not None:
                        raise GatewayError("PROVIDER_STREAM_INVALID")
                    if isinstance(event, TextDelta):
                        if not isinstance(event.text, str):
                            raise GatewayError("PROVIDER_STREAM_INVALID")
                        total += len(event.text.encode("utf-8"))
                        if total > 4 * 1024 * 1024:
                            raise GatewayError("PROVIDER_STREAM_LIMIT")
                        yield event
                    elif isinstance(event, Finish):
                        if event.reason not in ("stop", "length", "content_filter") or not _valid_usage(event.usage):
                            raise GatewayError("PROVIDER_STREAM_INVALID")
                        terminal = event
                    else:
                        raise GatewayError("PROVIDER_STREAM_INVALID")
                if terminal is None:
                    raise GatewayError("PROVIDER_STREAM_TRUNCATED")
            yield terminal
        except TimeoutError:
            raise GatewayError("PROVIDER_STREAM_TIMEOUT") from None
        except ProviderStreamError as error:
            raise GatewayError(error.code) from None
        except GatewayError:
            raise
        except Exception:
            raise GatewayError("PROVIDER_STREAM_FAILED") from None

    async def execute(self, request: ExecutionRequest) -> ExecutionResponse:
        pieces: list[str] = []
        terminal: Finish | None = None
        async with aclosing(self.stream(request)) as events:
            async for event in events:
                if isinstance(event, TextDelta):
                    pieces.append(event.text)
                else:
                    terminal = event
        if terminal is None:
            raise GatewayError("PROVIDER_STREAM_TRUNCATED")
        return ExecutionResponse("".join(pieces), terminal)
