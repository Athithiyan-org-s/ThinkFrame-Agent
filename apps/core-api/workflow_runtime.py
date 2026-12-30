"""Fixed pure-tool workflow execution; SQL owns the immutable plan and lease."""
import asyncio
import json
import os
import re
from uuid import UUID, uuid5

from pydantic import BaseModel, ConfigDict, Field, model_validator, StrictInt, StrictStr
from durable_worker import JobFailure, JobOutcomeUnknown, WorkerUnavailable
from tool_registry import ToolName, ToolRegistry, ToolRequest, ToolUnavailable, enabled as tools_enabled, json_object_keys, valid_tool_result, verify_tool_result
from execution_json import decode_execution_json
from media_render_contracts import parse_design
from operation_resources import observe_operation


def enabled():
    return os.getenv("THINKFRAME_WORKFLOWS_ENABLED") == "true"


class FieldCondition(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    field: str = Field(pattern=r"^[a-z][a-z0-9_]{0,39}$")
    matches: StrictInt | StrictStr | None = None

    def satisfied(self, result):
        if result.get("skipped") is True or self.field not in result:
            return False
        if self.matches is None:
            return True
        value = result[self.field]
        return type(value) is type(self.matches) and value == self.matches

    @model_validator(mode="after")
    def bounded_literal(self):
        if isinstance(self.matches, str) and len(self.matches.encode())>256:
            raise ValueError("Invalid condition text")
        if type(self.matches) is int and not 0 <= self.matches <= 9007199254740991:
            raise ValueError("Invalid condition count")
        return self


class Node(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    id: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    tool: ToolName
    input: str | None = Field(default=None, max_length=8192, repr=False)
    from_node: str | None = Field(default=None, pattern=r"^[a-z][a-z0-9_-]{0,39}$")
    when: FieldCondition | None = None

    @model_validator(mode="after")
    def source(self):
        if (self.input is None) == (self.from_node is None):
            raise ValueError("Exactly one input source required")
        if self.input is not None and len(self.input.encode()) > 8192:
            raise ValueError("Input exceeds byte limit")
        if self.tool == "graph_advance":
            if self.id != "advance" or self.input is None or self.from_node is not None or self.when is not None:
                raise ValueError("Invalid internal graph advancement request")
            try:
                payload = decode_execution_json(self.input)
                root = payload["root"]
                if set(payload) != {"root"} or not isinstance(root, str) or str(UUID(root)) != root:
                    raise ValueError()
            except (ValueError, TypeError, KeyError):
                raise ValueError("Invalid internal graph root") from None
        if self.tool == "json_keys" and self.input is not None:
            json_object_keys(self.input)
        if self.tool == "media_info" and (
            self.input is None or not re.fullmatch(r"(?:[0-9a-f]{2}){8,4096}", self.input)
        ):
            raise ValueError("Expected a bounded media sample")
        if self.tool=="knowledge_search":
            if self.input is None or self.from_node is not None or len(self.input.encode()) > 512:
                raise ValueError("Knowledge search requires a fixed query")
            try:
                payload=decode_execution_json(self.input)
            except (ValueError,TypeError):
                raise ValueError("Invalid knowledge query") from None
            if (not isinstance(payload,dict) or set(payload)!={"query"}
                    or not isinstance(payload["query"],str)
                    or not 1<=len(payload["query"].strip())<=256):
                raise ValueError("Invalid knowledge query")
        if self.tool=="render_media":
            if self.id!="render" or self.input is None or self.when is not None:
                raise ValueError("Expected dedicated media render")
            parse_design(self.input)
        return self


class ExecutionPlan(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    plan: list[Node] = Field(min_length=1,max_length=8,repr=False)

    @model_validator(mode="after")
    def graph(self):
        if any(n.tool=="render_media" for n in self.plan) and len(self.plan)!=1:
            raise ValueError("One bounded render per job")
        if any(n.tool=="graph_advance" for n in self.plan) and len(self.plan)!=1:
            raise ValueError("Graph advancement is one internal controller step")
        seen = set()
        for node in self.plan:
            if (node.id in seen or (node.from_node is not None and node.from_node not in seen)
                    or (node.when is not None and node.when.node not in seen)):
                raise ValueError("Invalid workflow dependency")
            seen.add(node.id)
        raw = json.dumps([n.model_dump(exclude_none=True) for n in self.plan], ensure_ascii=False)
        if len(raw.encode()) > 30000:
            raise ValueError("Workflow exceeds byte limit")
        return self


class WorkflowPlan(ExecutionPlan):
    """Only caller-selectable tools may enter a draft, schedule or direct submission."""

    @model_validator(mode="after")
    def caller_tools(self):
        if any(node.tool in {"graph_advance", "render_media"} for node in self.plan):
            raise ValueError("Use the dedicated reviewed operation")
        return self


class WorkflowContext(ExecutionPlan):
    id: UUID
    workspace_id: UUID
    actor_id: UUID


def skipped(node, results):
    return bool((node.when and not node.when.satisfied(results[node.when.node]))
                or (node.from_node and results[node.from_node].get("skipped") is True))


def node_input(node, results):
    return node.input if node.input is not None else json.dumps(
        results[node.from_node], sort_keys=True, separators=(",", ":"), ensure_ascii=False
    )


def restore(context, snapshot):
    if not isinstance(snapshot, dict) or set(snapshot) - {node.id for node in context.plan}:
        raise JobFailure("INVALID_WORKFLOW_CHECKPOINT")
    accepted = {}
    for node in context.plan:
        if node.id not in snapshot:
            continue
        if ((node.from_node and node.from_node not in accepted)
                or (node.when and node.when.node not in accepted)):
            raise JobFailure("INVALID_WORKFLOW_DEPENDENCIES")
        output = snapshot[node.id]
        if skipped(node, accepted):
            if not isinstance(output,dict) or set(output)!={"skipped"} or output["skipped"] is not True:
                raise JobFailure("INVALID_WORKFLOW_SKIP")
        else:
            try:
                source = node_input(node, accepted)
                verify_tool_result(node.tool, output, source)
                if node.tool == "graph_advance":
                    root = decode_execution_json(source)["root"]
                    if any(item["job_id"] in {str(context.id), root} for item in output["admitted"]):
                        raise ValueError("Invalid restored graph admission")
            except (ValueError, TypeError):
                raise JobFailure("INVALID_WORKFLOW_OUTPUT") from None
        accepted[node.id] = output
    if len(json.dumps(accepted,ensure_ascii=True).encode())>48000:
        raise JobFailure("WORKFLOW_RESULT_LIMIT")
    return accepted


def make_workflow_handler(rpc,store,worker_id,*,allow_media_render=False):
    registry = ToolRegistry()

    async def run(job):
        if not enabled():
            raise JobFailure("WORKFLOW_DISABLED")
        binding = store.binding(job, worker_id)
        context = WorkflowContext.model_validate(decode_execution_json(await rpc("read_tool_workflow_context",binding)))
        if (context.id,context.workspace_id,context.actor_id) != (job.resource_id,job.workspace_id,job.actor_id):
            raise JobFailure("INVALID_WORKFLOW_CONTEXT")

        rendering=any(n.tool=="render_media" for n in context.plan)
        advancing=any(n.tool=="graph_advance" for n in context.plan)
        if rendering and not allow_media_render:
            raise JobFailure("MEDIA_RENDER_DISABLED")

        async def authorize(workspace_id):
            if workspace_id != job.workspace_id:
                raise JobFailure("INVALID_WORKFLOW_CONTEXT")
            # This check locks and reauthorizes the same lease, immutable plan,
            # current membership and cancellation before/after each pure tool.
            current = WorkflowContext.model_validate(decode_execution_json(await rpc("read_tool_workflow_context",binding)))
            if current != context:
                raise JobFailure("WORKFLOW_CONTEXT_CHANGED")

        durable = (rendering or advancing or any(node.tool == "knowledge_search" for node in context.plan)
                   or os.getenv("THINKFRAME_WORKFLOW_CHECKPOINTS") == "true")

        async def checkpoint(node=None, output=None):
            snapshot = decode_execution_json(await rpc("workflow_checkpoint", {
                **binding, "p_node": node, "p_output": output,
            }))
            return restore(context, snapshot)

        try:
            results = await checkpoint() if durable else {}
        except WorkerUnavailable:
            raise JobOutcomeUnknown from None
        lock = asyncio.Lock()

        async def execute(node):
            if skipped(node, results):
                return {"skipped": True}
            raw = node_input(node, results)
            if len(raw.encode())>16384:
                raise JobFailure("WORKFLOW_INPUT_LIMIT")
            if node.tool=="graph_advance":
                try:
                    payload=decode_execution_json(raw)
                    root=UUID(payload["root"])
                except (ValueError,TypeError,KeyError):
                    raise JobFailure("INVALID_GRAPH_ADVANCE_REQUEST") from None
                try:
                    await authorize(job.workspace_id)
                    result=decode_execution_json(await rpc("advance_reviewed_graph",{
                        **binding,"p_root":str(root),"p_tools_enabled":tools_enabled()}))
                    if (not valid_tool_result("graph_advance", result)
                            or any(item["job_id"] in {str(job.id), str(root)} for item in result["admitted"])):
                        raise ValueError("Invalid graph admission receipt")
                except (WorkerUnavailable, ValueError, TypeError, RecursionError):
                    # Transport loss and invalid acknowledgements can both
                    # follow a committed admission. The SQL scanner re-reads
                    # route legs before creating another controller.
                    raise JobOutcomeUnknown from None
                if result["admitted"]:
                    # This hint carries no authority or private data. The
                    # receiving worker still claims the job in PostgreSQL.
                    from redis_coordination import signal_job
                    await signal_job()
                await authorize(job.workspace_id)
                # Planning is advisory and shares this exact controller lease.
                # An observation transport failure cannot replay or roll back
                # operations already admitted by the preceding transaction.
                from graph_adaptation import observe_controller
                try:
                    await observe_controller(rpc,binding,root,job.workspace_id,job.actor_id)
                except WorkerUnavailable:
                    pass
                await authorize(job.workspace_id)
                return result
            if node.tool=="knowledge_search":
                async with observe_operation(rpc,binding,node,raw,job) as observation:
                    try:
                        await authorize(job.workspace_id)
                        payload=decode_execution_json(raw)
                        observation.mark_dispatched()
                        data=decode_execution_json(await rpc("search_bound_knowledge",{
                            **binding,"p_query":payload["query"]}))
                        if not valid_tool_result(node.tool,data):
                            raise ValueError("Invalid knowledge receipt")
                        observation.mark_response()
                        await authorize(job.workspace_id)
                        return data
                    except (WorkerUnavailable,ValueError,TypeError,KeyError,TimeoutError):
                        raise JobFailure("KNOWLEDGE_SEARCH_UNAVAILABLE",retryable=True) from None
            if not tools_enabled():
                raise JobFailure("TOOL_DISABLED")
            async with observe_operation(rpc,binding,node,raw,job) as observation:
                try:
                    result = await registry.execute(ToolRequest(
                        invocation_id=uuid5(job.id,node.id),workspace_id=job.workspace_id,
                        name=node.tool,input=raw),authorize=authorize,
                        on_dispatch=observation.mark_dispatched,on_response=observation.mark_response)
                except (ToolUnavailable,TimeoutError,WorkerUnavailable):
                    # Tools are deterministic, pure, and have no external effects.
                    raise JobFailure("WORKFLOW_TOOL_UNAVAILABLE",retryable=True) from None
                if result.error is not None:
                    raise JobFailure(result.error)
                return result.data

        async def commit_node(node):
            output = await execute(node)
            async with lock:
                expected = restore(context, {**results, node.id:output})
                if durable:
                    uncertain_receipt = (WorkerUnavailable, TimeoutError, ValueError,
                                         TypeError, RecursionError, JobFailure)
                    try:
                        saved = await checkpoint(node.id, output)
                    except uncertain_receipt:
                        saved = None
                    if saved != expected:
                        # Resolve against the same fenced workflow context.
                        # A missing or different snapshot never replays work.
                        try:
                            async with asyncio.timeout(2):
                                saved = await checkpoint()
                        except uncertain_receipt:
                            raise JobOutcomeUnknown from None
                        if saved != expected:
                            raise JobOutcomeUnknown
                results[node.id] = output

        remaining = [node for node in context.plan if node.id not in results]

        async def execute_wave():
            ready = [node for node in remaining
                     if (not node.from_node or node.from_node in results)
                     and (not node.when or node.when.node in results)][:2]
            if not ready:
                raise JobFailure("INVALID_WORKFLOW_CONTEXT")
            wave = [asyncio.create_task(commit_node(node)) for node in ready]
            try:
                replies = await asyncio.gather(*wave,return_exceptions=True)
            finally:
                for pending in wave:
                    if not pending.done():
                        pending.cancel()
                await asyncio.gather(*wave,return_exceptions=True)
            if any(isinstance(reply,JobOutcomeUnknown) for reply in replies):
                raise JobOutcomeUnknown
            for node,reply in zip(ready,replies,strict=True):
                if isinstance(reply,BaseException):
                    raise reply
                remaining.remove(node)
            return len(ready)

        # Use the same bounded driver as the agent engine. The scheduler
        # sees only a count; the SQL checkpoint, not graph memory, owns results.
        from agent_graph import drive_batches
        await drive_batches(len(remaining), execute_wave)
        if remaining:
            raise JobFailure("INVALID_WORKFLOW_CONTEXT")
        await authorize(job.workspace_id)
        return {"nodes":{node.id:results[node.id] for node in context.plan}}
    return run
