"""Compare explicitly selected models through the policy-enforcing offline gateway."""

import asyncio
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from provider_contracts import (
    ExecutionRequest, ExecutionResponse, ModelCapabilities, ModelReference, SafeTokenCount,
    supports_text_request,
)
from provider_gateway import GatewayError, OfflineGateway


class ComparisonLane(BaseModel):
    """Trusted model-specific bounds computed for this exact request and model."""

    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    request: ExecutionRequest
    capabilities: ModelCapabilities
    context_window: SafeTokenCount
    input_tokens_upper_bound: SafeTokenCount


class ComparisonBudget(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    concurrency: int = Field(ge=1, le=4)
    total_tokens: SafeTokenCount
    timeout_seconds: int = Field(ge=1, le=30)


@dataclass(frozen=True, slots=True)
class ComparisonResult:
    request_id: UUID
    model: ModelReference
    response: ExecutionResponse | None
    error: str | None


class ComparisonRun:
    def __init__(self, lanes: tuple[ComparisonLane, ...], tasks: tuple[asyncio.Task, ...]):
        self._lanes = lanes
        self._tasks = tasks

    def cancel(self, request_id: UUID) -> bool:
        for lane, task in zip(self._lanes, self._tasks, strict=True):
            if lane.request.request_id == request_id:
                return task.cancel()
        return False

    async def results(self) -> tuple[ComparisonResult, ...]:
        # wait() preserves independent cancellations and propagates caller cancellation.
        await asyncio.wait(self._tasks)
        return tuple(
            ComparisonResult(lane.request.request_id, lane.request.model, None, "PROVIDER_STREAM_CANCELLED")
            if task.cancelled() else task.result()
            for lane, task in zip(self._lanes, self._tasks, strict=True)
        )


@asynccontextmanager
async def compare_models(
    gateway: OfflineGateway, lanes: tuple[ComparisonLane, ...], budget: ComparisonBudget,
) -> AsyncIterator[ComparisonRun]:
    if not 2 <= len(lanes) <= 4:
        raise GatewayError("INVALID_COMPARISON")
    first = lanes[0].request
    identities = set()
    models = set()
    total = 0
    for lane in lanes:
        request = lane.request
        model = (request.model.provider_id, request.model.model_id)
        if (
            request.workspace_id != first.workspace_id or request.user_id != first.user_id
            or request.messages != first.messages or request.request_id in identities or model in models
        ):
            raise GatewayError("INVALID_COMPARISON")
        if request.model.provider_id != "synthetic" or request.credential is not None:
            raise GatewayError("LIVE_EXECUTION_DISABLED")
        if not supports_text_request(lane.capabilities, lane.context_window, lane.input_tokens_upper_bound,
                                     request.max_output_tokens):
            raise GatewayError("NO_COMPATIBLE_MODEL")
        identities.add(request.request_id)
        models.add(model)
        total += lane.input_tokens_upper_bound + request.max_output_tokens
    if total > budget.total_tokens:
        raise GatewayError("FREE_CAPACITY_EXHAUSTED")

    slots = asyncio.Semaphore(budget.concurrency)
    deadline = asyncio.get_running_loop().time() + budget.timeout_seconds

    async def execute(lane: ComparisonLane) -> ComparisonResult:
        request = lane.request
        try:
            async with asyncio.timeout_at(deadline), slots:
                response = await gateway.execute(request)
                return ComparisonResult(request.request_id, request.model, response, None)
        except TimeoutError:
            error = "PROVIDER_STREAM_TIMEOUT"
        except GatewayError as failure:
            error = failure.code
        return ComparisonResult(request.request_id, request.model, None, error)

    async with asyncio.TaskGroup() as group:
        tasks = tuple(group.create_task(execute(lane)) for lane in lanes)
        try:
            yield ComparisonRun(lanes, tasks)
        finally:
            for task in tasks:
                if not task.done():
                    task.cancel()
