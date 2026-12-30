import asyncio
from types import SimpleNamespace
from uuid import uuid4

import pytest
from pydantic import ValidationError

from provider_contracts import CredentialReference, ExecutionDecision, ExecutionRequest, Finish, Message, ModelReference, TextDelta, TokenUsage
from provider_gateway import DiscoveryRegistry, GatewayError, OfflineGateway


class FakePolicy:
    def __init__(self, code="AUTHORIZED"):
        self.code = code

    async def authorize(self, request):
        return ExecutionDecision(self.code == "AUTHORIZED", self.code)


class FakeProvider:
    provider_id = "synthetic"

    def __init__(self, mode="success"):
        self.mode = mode
        self.called = 0
        self.closed = False
        self.started = asyncio.Event()

    async def stream(self, request):
        self.called += 1
        try:
            self.started.set()
            if self.mode == "failure":
                raise RuntimeError("private provider details")
            if self.mode == "stall":
                await asyncio.Event().wait()
            if self.mode == "malformed":
                yield {"type": "finish"}
                return
            yield TextDelta("synthetic ")
            yield TextDelta("answer")
            if self.mode == "truncated":
                return
            yield Finish("stop", TokenUsage(4, -1 if self.mode == "usage" else 2, 6))
            if self.mode == "duplicate":
                yield Finish("stop", None)
        finally:
            self.closed = True


def request(provider="synthetic", credential=None, **kwargs):
    return ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(), model=ModelReference(provider_id=provider, model_id="synthetic-test"), messages=(Message(role="user", content="fixture"),), max_output_tokens=16, credential=credential, **kwargs)


def test_offline_success():
    adapter = FakeProvider()
    result = asyncio.run(OfflineGateway(adapter, FakePolicy()).execute(request()))
    assert result.text == "synthetic answer" and result.finish == Finish("stop", TokenUsage(4, 2, 6))
    assert adapter.called == 1 and adapter.closed


@pytest.mark.parametrize("mode,code", [("failure", "FAILED"), ("malformed", "INVALID"), ("truncated", "TRUNCATED"), ("usage", "INVALID"), ("duplicate", "INVALID"), ("stall", "TIMEOUT")])
def test_offline_failures(mode, code):
    adapter = FakeProvider(mode)
    with pytest.raises(GatewayError, match="^PROVIDER_STREAM_" + code + "$"):
        asyncio.run(OfflineGateway(adapter, FakePolicy()).execute(request(timeout_seconds=1)))
    assert adapter.called == 1 and adapter.closed


def test_offline_task_cancellation():
    async def run():
        adapter = FakeProvider("stall")
        task = asyncio.create_task(OfflineGateway(adapter, FakePolicy()).execute(request()))
        await adapter.started.wait()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert adapter.closed
    asyncio.run(run())


@pytest.mark.parametrize("code", ["FORBIDDEN", "FREE_CAPACITY_EXHAUSTED", "ALREADY_RESERVED", "IDEMPOTENCY_CONFLICT", "FREE_PROVIDER_NOT_VERIFIED"])
def test_policy_denies_before_adapter(code):
    adapter = FakeProvider()
    with pytest.raises(GatewayError, match="^" + code + "$"):
        asyncio.run(OfflineGateway(adapter, FakePolicy(code)).execute(request()))
    assert adapter.called == 0


def test_default_denial_and_real_provider_never_executable():
    adapter = FakeProvider()
    for gateway, candidate in [(OfflineGateway(adapter), request()), (OfflineGateway(), request()), (OfflineGateway(adapter, FakePolicy()), request("openrouter")), (OfflineGateway(adapter, FakePolicy()), request(credential=CredentialReference(account_id=uuid4(), credential_id=uuid4(), provider_id="openrouter")))]:
        with pytest.raises(GatewayError, match="^LIVE_EXECUTION_DISABLED$"):
            asyncio.run(gateway.execute(candidate))
    assert not adapter.called
    adapter.provider_id = "openrouter"
    with pytest.raises(ValueError, match="Real execution disabled"):
        OfflineGateway(adapter, FakePolicy())


def test_request_strict_validation():
    with pytest.raises(ValidationError):
        request(timeout_seconds=True)
    with pytest.raises(ValidationError):
        ModelReference(provider_id="openrouter", model_id="https://evil.example?key=abc")


def test_registry_resolves_only_registered_adapters():
    calls = []

    def discovery(provider):
        async def discover():
            calls.append(provider)
            return SimpleNamespace(verifiedHostedFree=0, totalDiscovered=1, models=[SimpleNamespace(providerId=provider, freeEligible=False)])
        return discover

    registry = DiscoveryRegistry({provider: discovery(provider) for provider in ("openrouter", "gemini", "groq")})
    for provider in ("gemini", "groq", "openrouter"):
        assert asyncio.run(registry.discover(provider)).models[0].providerId == provider
    assert calls == ["gemini", "groq", "openrouter"]
    with pytest.raises(GatewayError, match="PROVIDER_UNKNOWN"):
        asyncio.run(registry.discover("synthetic"))
    with pytest.raises(ValueError, match="Incomplete provider registry"):
        DiscoveryRegistry({})


def test_registry_refuses_entitlement_from_discovery():
    async def bad():
        return SimpleNamespace(verifiedHostedFree=0, totalDiscovered=1, models=[SimpleNamespace(providerId="openrouter", freeEligible=True)])
    registry = DiscoveryRegistry({provider: bad for provider in ("openrouter", "gemini", "groq")})
    with pytest.raises(GatewayError, match="FREE_PROVIDER_NOT_VERIFIED"):
        asyncio.run(registry.discover("openrouter"))
