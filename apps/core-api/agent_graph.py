"""LangGraph scheduler over the same custom engine step and durable record boundary."""
import os
from typing import TypedDict
from collections.abc import Awaitable, Callable

from durable_worker import JobFailure


class GraphState(TypedDict):
    completed: int


async def drive_steps(count: int, execute_step: Callable[[], Awaitable[None]]):
    if type(count) is not int or count < 1:
        raise JobFailure("INVALID_AGENT_PLAN")

    async def batch():
        await execute_step()
        return 1

    await drive_batches(count, batch)


async def drive_batches(count: int, execute_batch: Callable[[], Awaitable[int]]):
    """No provider, tools, prompt, token or credentials in graph state.

    The existing step callback reauthorizes, reserves policy budget, executes,
    and commits a fenced durable step before advancing. An error never falls
    back to another driver or retries an uncertain side effect.
    """
    if type(count) is not int or not 0 <= count <= 25:
        raise JobFailure("INVALID_AGENT_PLAN")
    if count == 0:
        return

    async def advance(completed: int) -> int:
        delta = await execute_batch()
        if type(delta) is not int or not 1 <= delta <= count - completed:
            raise JobFailure("INVALID_AGENT_GRAPH_STATE")
        return completed + delta

    if os.getenv("THINKFRAME_LANGGRAPH_ENABLED") != "true":
        completed = 0
        while completed < count:
            completed = await advance(completed)
        return
    # Do not allow optional cloud tracing to receive agent content.
    if any(os.getenv(name, "").strip().lower() in {"1", "true", "yes"}
           for name in ("LANGSMITH_TRACING", "LANGSMITH_TRACING_V2", "LANGCHAIN_TRACING_V2", "LANGCHAIN_TRACING")):
        raise JobFailure("EXTERNAL_AGENT_TRACING_DENIED")
    try:
        from langgraph.graph import StateGraph, START, END
        from langsmith.run_helpers import tracing_context
        from langsmith.utils import tracing_is_enabled
    except ImportError:
        raise JobFailure("LANGGRAPH_UNAVAILABLE") from None

    async def step(state: GraphState) -> GraphState:
        if type(state["completed"]) is not int or not 0 <= state["completed"] < count:
            raise JobFailure("INVALID_AGENT_GRAPH_STATE")
        return {"completed": await advance(state["completed"])}

    def route(state: GraphState):
        return END if state["completed"] == count else "step"

    graph = StateGraph(GraphState)
    graph.add_node("step", step)
    graph.add_edge(START, "step")
    graph.add_conditional_edges("step", route, {"step": "step", END: END})
    # Context-local and global SDK settings can enable traces independently
    # of the environment. Never inherit them across the execution boundary.
    if tracing_is_enabled():
        raise JobFailure("EXTERNAL_AGENT_TRACING_DENIED")
    with tracing_context(enabled=False):
        result = await graph.compile().ainvoke(
            {"completed": 0}, config={"recursion_limit": count * 2 + 8}
        )
    if type(result.get("completed")) is not int or result["completed"] != count:
        raise JobFailure("INVALID_AGENT_GRAPH_STATE")
