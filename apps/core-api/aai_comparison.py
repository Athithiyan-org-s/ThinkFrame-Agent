"""Operator-only AAI scheduler comparison using fixed inputs and the real Rust socket.

No tenant data, model, network provider, database writes or release decisions.
The quality measure is exact tool output agreement, not generative answer quality.
"""
import argparse
import asyncio
from graphlib import TopologicalSorter
from hashlib import sha256
import json
from statistics import median
from time import monotonic_ns
from types import SimpleNamespace
from uuid import uuid4

from aai_execution import TeamAllocator
from aai_pipeline import AAIOrchestrator, StructuredPlan
from tool_registry import ToolRegistry, ToolRequest, enabled


def _cases(tool):
    for index in range(4):
        source = f"local {index}\n" * (32 + index)
        if tool == "text_stats":
            yield source, dict(bytes=len(source), characters=len(source), words=2*(32+index), lines=32+index)
        elif tool == "line_diff":
            yield (source + "--- revised ---\n" + source + "added\n",
                   dict(unchanged=32+index, removed=0, added=1))
        else:
            raise ValueError("Unknown fixture")


async def _measure(tool, width, fork):
    cases = dict(zip("abcd", _cases(tool), strict=True))
    deps = {"a": [], "b": [] if fork else ["a"], "c": ["a", "b"] if fork else ["b"], "d": ["c"]}
    workspace = uuid4()
    steps = [dict(id=k, source="rust", capability=tool, executable=True, depends_on=parents,
                  arguments={"required": True}, estimated_tokens=0, estimated_vram_mb=0)
             for k, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(workspace), str(uuid4()), steps, deps, 0, 0)
    registry = ToolRegistry()
    confirmed = set()
    dispatched = set()
    joined = set()
    active = peak = 0

    async def run(step):
        nonlocal active, peak
        key = step["id"]
        if key in dispatched or step["capability"] != tool or not confirmed.issuperset(deps[key]):
            raise PermissionError
        source, _ = cases[key]

        async def authorize(target):
            if target != workspace or not confirmed.issuperset(deps[key]):
                raise PermissionError

        def dispatch():
            nonlocal active, peak
            dispatched.add(key)
            active += 1
            peak = max(peak, active)

        try:
            reply = await registry.execute(ToolRequest(
                invocation_id=uuid4(), workspace_id=workspace, name=tool, input=source,
                payload_digest=sha256(source.encode()).hexdigest(),
            ), authorize=authorize, on_dispatch=dispatch)
            return SimpleNamespace(success=reply.error is None, result=reply.data, error=reply.error)
        finally:
            if key in dispatched:
                active -= 1

    async def record(result):
        if result.success and result.result == cases[result.step_id][1]:
            confirmed.add(result.step_id)

    async def join(key):
        if confirmed.issuperset(deps[key]):
            joined.add(key)

    scope = SimpleNamespace(parallel_limit=width, run_sandbox=run)
    start = monotonic_ns()
    _, _, agents = AAIOrchestrator(scope)._build_execution_objects(plan)
    allocator = TeamAllocator(scope)
    assignment = await allocator.allocate_team(plan, agents)
    pending = TopologicalSorter(deps)
    pending.prepare()
    results = await allocator.execute_ready(pending, plan, assignment, record, join)
    elapsed = monotonic_ns() - start
    complete = (confirmed == dispatched == set(cases) and len(results) == len(cases)
                and joined == ({"c"} if fork else set()) and len(agents) == (2 if fork and width > 1 else 1)
                and all(r.success for r in results))
    return dict(agents=len(agents), peak_inflight=peak, tool_calls=len(dispatched),
                tokens=sum(r.tokens_used for r in results), correct=len(confirmed), total=len(cases),
                failures=sum(not r.success for r in results), complete=complete, elapsed_us=elapsed//1000)


async def compare(rounds):
    if not enabled() or type(rounds) is not int or not 1 <= rounds <= 10:
        raise ValueError("Enable the isolated tool service and choose 1 to 10 rounds")
    report = {"scope": "local_rust_scheduler", "model_calls": 0, "rounds": rounds, "cases": []}
    async with asyncio.timeout(120):
        for tool in ("text_stats", "line_diff"):
            for fork in (False, True):
                samples = {"single": [], "adaptive": []}
                for i in range(rounds):
                    # Alternate first runner to reduce systematic warm-up bias.
                    for width in ((1, 2) if i % 2 == 0 else (2, 1)):
                        result = await _measure(tool, width, fork)
                        samples["single" if width == 1 else "adaptive"].append(result)
                        if not result["complete"]:
                            return {**report, "complete": False, "failed_case": {
                                "tool": tool, "fork": fork, "width": width, "result": result}}
                latency = {name: median(r["elapsed_us"] for r in runs) for name, runs in samples.items()}
                report["cases"].append(dict(tool=tool, graph="fork_join" if fork else "chain",
                    median_us=latency, samples=samples))
    return {**report, "complete": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--approve-local-tools", action="store_true", required=True,
                        help="Run 32 fixed local tool calls per round. No user inputs are accepted.")
    parser.add_argument("--rounds", type=int, default=3, choices=range(1, 11))
    try:
        report = asyncio.run(compare(parser.parse_args().rounds))
    except (TimeoutError, ValueError, OSError):
        raise SystemExit("Local comparison unavailable. Check the tool service.") from None
    print(json.dumps(report, allow_nan=False))
    raise SystemExit(0 if report["complete"] else 1)
