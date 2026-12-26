import asyncio
import unittest
from uuid import uuid4

from model_comparison import ComparisonBudget, ComparisonLane, compare_models
from provider_contracts import (
    ExecutionDecision, ExecutionRequest, Finish, Message, ModelCapabilities, ModelReference, TextDelta,
)
from provider_gateway import GatewayError, OfflineGateway


class Policy:
    async def authorize(self, request):
        allowed = request.model.model_id != "denied"
        return ExecutionDecision(allowed, "AUTHORIZED" if allowed else "FORBIDDEN")


class Provider:
    provider_id = "synthetic"

    def __init__(self):
        self.started = asyncio.Event()
        self.active = 0
        self.peak = 0
        self.calls = []

    async def stream(self, request):
        model = request.model.model_id
        self.calls.append(model)
        self.active += 1
        self.peak = max(self.peak, self.active)
        try:
            self.started.set()
            if model == "stall":
                await asyncio.Event().wait()
            await asyncio.sleep(0)
            yield TextDelta(model)
            yield Finish("stop", None)
        finally:
            self.active -= 1


class ModelComparisonTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.provider = Provider()
        self.gateway = OfflineGateway(self.provider, Policy())
        self.budget = ComparisonBudget(concurrency=1, total_tokens=20, timeout_seconds=2)
        self.user, self.workspace = uuid4(), uuid4()

    def lane(self, name, provider="synthetic"):
        return ComparisonLane(
            request=ExecutionRequest(
                request_id=uuid4(), user_id=self.user, workspace_id=self.workspace,
                model=ModelReference(provider_id=provider, model_id=name),
                messages=(Message(role="user", content="fixture"),), max_output_tokens=4,
            ),
            capabilities=ModelCapabilities(text_input=True, text_output=True, streaming=True, output_token_limit=8),
            context_window=12, input_tokens_upper_bound=6,
        )

    async def test_returns_results_in_selection_order_and_preserves_unknown_usage(self):
        lanes = (self.lane("first"), self.lane("second"))
        async with compare_models(self.gateway, lanes, self.budget) as run:
            results = await run.results()
        self.assertEqual([r.response.text for r in results], ["first", "second"])
        self.assertTrue(all(r.response.finish.usage is None and r.error is None for r in results))
        self.assertEqual(self.provider.peak, 1)

    async def test_denied_lane_does_not_execute(self):
        async with compare_models(self.gateway, (self.lane("denied"), self.lane("ok")), self.budget) as run:
            results = await run.results()
        self.assertEqual(results[0].error, "FORBIDDEN")
        self.assertEqual(self.provider.calls, ["ok"])

    async def test_preflight_rejects_entire_batch_before_execution(self):
        first = self.lane("first")
        second = self.lane("second")
        wrong_scope = second.model_copy(update={"request": second.request.model_copy(update={"user_id": uuid4()})})
        for lanes, budget, code in (
            ((first,), self.budget, "INVALID_COMPARISON"),
            ((first, self.lane("first")), self.budget, "INVALID_COMPARISON"),
            ((first, wrong_scope), self.budget, "INVALID_COMPARISON"),
            ((first, self.lane("hosted", "gemini")), self.budget, "LIVE_EXECUTION_DISABLED"),
            ((first, second.model_copy(update={"context_window": 9})), self.budget, "NO_COMPATIBLE_MODEL"),
            ((first, second), self.budget.model_copy(update={"total_tokens": 19}), "FREE_CAPACITY_EXHAUSTED"),
        ):
            with self.subTest(code=code), self.assertRaisesRegex(GatewayError, "^" + code + "$"):
                async with compare_models(self.gateway, lanes, budget):
                    self.fail("Invalid batch was accepted")
        self.assertEqual(self.provider.calls, [])

    async def test_cancelling_running_lane_allows_sibling_to_finish(self):
        stall = self.lane("stall")
        async with compare_models(self.gateway, (stall, self.lane("ok")), self.budget) as run:
            await self.provider.started.wait()
            self.assertTrue(run.cancel(stall.request.request_id))
            results = await run.results()
        self.assertEqual(results[0].error, "PROVIDER_STREAM_CANCELLED")
        self.assertEqual(results[1].response.text, "ok")
        self.assertEqual(self.provider.active, 0)

    async def test_queued_lane_inherits_overall_deadline(self):
        budget = self.budget.model_copy(update={"timeout_seconds": 1})
        async with compare_models(self.gateway, (self.lane("stall"), self.lane("queued")), budget) as run:
            results = await run.results()
        self.assertEqual([r.error for r in results], ["PROVIDER_STREAM_TIMEOUT"] * 2)
        self.assertEqual(self.provider.calls, ["stall"])
