"""Explicit deterministic offline handlers on the shared durable worker."""
import asyncio
import json
from contextlib import aclosing, suppress
from uuid import UUID, uuid4, uuid5, NAMESPACE_URL

from pydantic import BaseModel, ConfigDict, Field

from durable_worker import DurableJob, DurableWorker, JobFailure, WorkerRPC, WorkerStore, WorkerUnavailable
from knowledge_worker import make_knowledge_handler
from agent_runtime import make_agent_handler
from model_comparison import ComparisonBudget, ComparisonLane, compare_models
from offline_contracts import FIXTURE_MODELS, FixtureModel, FixtureUsage, Lane, Result, offline_enabled
from provider_contracts import ExecutionDecision, ExecutionRequest, Finish, Message, ModelCapabilities, ModelReference, TextDelta
from provider_gateway import OfflineGateway


class Context(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    models: list[FixtureModel] = Field(min_length=1, max_length=3)
    messages: tuple[Message, ...] = Field(min_length=1,max_length=9,repr=False)
    cancelled_models: list[FixtureModel] = Field(max_length=3)


class FixturePolicy:
    async def authorize(self, request):
        if offline_enabled() and request.model.provider_id == "synthetic" and request.model.model_id in FIXTURE_MODELS and request.credential is None:
            return ExecutionDecision(True,"AUTHORIZED")
        return ExecutionDecision(False,"LIVE_EXECUTION_DISABLED")


class FixtureAdapter:
    provider_id = "synthetic"

    async def stream(self, request):
        model = request.model.model_id
        label = model.split("/")[-1]
        if model == "fixture/slow":
            await asyncio.sleep(5)
        for piece in (f"Synthetic {label}: ", request.messages[-1].content[:120], f" ({len(request.messages)} context messages)."):
            await asyncio.sleep(0.2)
            yield TextDelta(piece)
        yield Finish("stop", None)


class OfflineRPC(WorkerRPC):
    _names = WorkerRPC._names | {"read_offline_job_context", "append_offline_delta", "read_knowledge_ingest", "publish_knowledge_batch", "confirm_knowledge_batch", "finish_knowledge_ingest", "read_offline_agent_context", "append_offline_agent_step"}


def fixture_units(context, text):
    input_units = sum(len(m.content.encode()) for m in context.messages)
    output_units = len(text.encode())
    return FixtureUsage(input_units=input_units, output_units=output_units, total_units=input_units+output_units,
                        cost_status="not_applicable_synthetic")


def create_offline_worker(rpc, *, worker_id=None):
    if not offline_enabled():
        raise RuntimeError("Synthetic execution is restricted to disposable CI")
    worker_id = worker_id or uuid4()
    store = WorkerStore(rpc)
    gateway = OfflineGateway(FixtureAdapter(), FixturePolicy())

    async def read_context(job: DurableJob):
        context = Context.model_validate_json(await rpc("read_offline_job_context", store.binding(job,worker_id)))
        if (context.id,context.workspace_id,context.actor_id)!=(job.id,job.workspace_id,job.actor_id):
            raise WorkerUnavailable("Context binding mismatch")
        if len(set(context.models))!=len(context.models) or not set(context.cancelled_models)<=set(context.models):
            raise WorkerUnavailable("Invalid model selection")
        return context

    def request(context, model):
        return ExecutionRequest(request_id=uuid5(NAMESPACE_URL,str(context.id)+":"+model), workspace_id=context.workspace_id,
            user_id=context.actor_id, model=ModelReference(provider_id="synthetic",model_id=model),
            messages=context.messages,max_output_tokens=1024,timeout_seconds=20)

    async def chat(job):
        context = await read_context(job)
        if len(context.models)!=1:
            raise JobFailure("INVALID_MODEL_SELECTION")
        model = context.models[0]
        pieces = []
        async with aclosing(gateway.stream(request(context,model))) as stream:
            async for event in stream:
                if isinstance(event, TextDelta):
                    pieces.append(event.text)
                    code = json.loads(await rpc("append_offline_delta",{**store.binding(job,worker_id),
                        "p_sequence":len(pieces),"p_text":event.text}))
                    if code!="RECORDED":
                        raise WorkerUnavailable("Delta fence lost")
        text = "".join(pieces)
        return Result(lanes=[Lane(model_id=model,text=text,error_code=None,usage=fixture_units(context,text))]).model_dump(mode="json")

    async def comparison(job):
        context = await read_context(job)
        if len(context.models)<2:
            raise JobFailure("INVALID_MODEL_SELECTION")
        upper = sum(len(m.content.encode()) for m in context.messages)
        lanes = tuple(ComparisonLane(request=request(context,m),
                      capabilities=ModelCapabilities(text_input=True,text_output=True,streaming=True,output_token_limit=1024),
                      context_window=32768,input_tokens_upper_bound=max(1,upper)) for m in context.models)
        ids = {x.request.model.model_id:x.request.request_id for x in lanes}
        cancelled = set()
        async with compare_models(gateway,lanes,ComparisonBudget(concurrency=2,total_tokens=98304,timeout_seconds=25)) as run:
            task = asyncio.create_task(run.results())
            try:
                while not task.done():
                    latest = await read_context(job)
                    for model in set(latest.cancelled_models)-cancelled:
                        run.cancel(ids[model])
                        cancelled.add(model)
                    try:
                        await asyncio.wait_for(asyncio.shield(task),timeout=0.25)
                    except TimeoutError:
                        pass
                results = task.result()
                latest = await read_context(job)
                cancelled.update(latest.cancelled_models)
                output = []
                for item in results:
                    model = item.model.model_id
                    if model in cancelled or item.response is None:
                        output.append(Lane(model_id=model,text=None,error_code="PROVIDER_STREAM_CANCELLED" if model in cancelled else item.error or "PROVIDER_STREAM_FAILED",usage=None))
                    else:
                        output.append(Lane(model_id=model,text=item.response.text,error_code=None,usage=fixture_units(context,item.response.text)))
                return Result(lanes=output).model_dump(mode="json")
            finally:
                if not task.done():
                    task.cancel()
                    with suppress(asyncio.CancelledError):
                        await task

    return DurableWorker(store,{"chat_response":chat,"comparison":comparison,"knowledge_ingest":make_knowledge_handler(rpc,store,worker_id),
        "agent_run":make_agent_handler(rpc,store,worker_id,gateway)},lease_seconds=6,worker_id=worker_id)
