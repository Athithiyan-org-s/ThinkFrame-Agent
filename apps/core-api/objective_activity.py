"""Redacted progress derived from scoped execution records."""
from datetime import timedelta
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, Field, StrictBool, StrictInt

StepId = Annotated[str, Field(pattern=r"^[a-z][a-z0-9_-]{0,31}$")]
Measure = Annotated[StrictInt, Field(ge=0, le=2147483647)]
Capability = Literal["text_stats", "sha256", "line_diff"]


class Step(BaseModel, extra="forbid"):
    id: StepId
    after: list[StepId] = Field(max_length=8)
    agent: str | None = Field(default=None, pattern=r"^agent_[a-f0-9]{8}_[0-9]{1,2}$")
    tool: Capability | None
    required: StrictBool
    retry: StrictBool
    marked: StrictBool
    status: Literal["completed", "failed", "skipped"] | None
    duration_ms: Measure | None
    tokens: Measure | None
    vram_mb: Measure | None


def dependency_impact(steps: list[Step]) -> list[str]:
    """Trace unresolved paths in validated plan order. Never infer a failed dispatch."""
    roots: dict[str, set[str]] = {}
    reasons: dict[str, str] = {}
    for step in steps:
        upstream = {root for parent in step.after for root in roots[parent]}
        if step.status == "completed":
            roots[step.id] = set()
        elif upstream:
            # A skipped descendant does not create a second failure. Multiple
            # paths through the same prerequisite count only once.
            roots[step.id] = upstream
        elif step.status or step.marked:
            reasons[step.id] = {"failed": "failed", "skipped": "was skipped",
                                None: "has an unconfirmed dispatch"}[step.status]
            roots[step.id] = {step.id}
        else:
            roots[step.id] = set()

    messages = []
    for root, reason in reasons.items():
        affected = [s for s in steps if s.id != root and root in roots[s.id]]
        if not affected:
            continue
        parts = [f"{root} {reason}."]
        for required, label in ((True, "Required"), (False, "Optional")):
            names = [s.id for s in affected if s.required == required]
            if names:
                parts.append(label + " · " + ", ".join(names) + ".")
        messages.append(" ".join(parts))
    return messages


def pending_permissions(steps: list[Step], active) -> list[str]:
    """Trace current grant gaps only through work still waiting for dispatch."""
    pending = {}
    affected = {}
    for step in steps:
        if step.status == "completed" or step.marked and step.status is None:
            # A marker is not a success. Its outcome is covered separately
            # and the current grant cannot explain an earlier dispatch.
            pending[step.id] = set()
        elif step.status is None and step.tool and all(parent in pending for parent in step.after):
            missing = set().union(*(pending[parent] for parent in step.after))
            if step.tool not in active:
                missing.add(step.tool)
            pending[step.id] = missing
            for tool in sorted(missing):
                affected.setdefault(tool, []).append(step.id)
    return [f"{tool} permission currently missing. Pending steps affected · " + ", ".join(keys)
            for tool, keys in affected.items()]


def performance(steps: list[Step], started_at: AwareDatetime, finished_at: AwareDatetime | None) -> list[str]:
    """Summarize a validated attempt without inferring overlap from summed durations."""
    lines = []
    if finished_at is not None and finished_at >= started_at:
        elapsed = (finished_at - started_at) // timedelta(milliseconds=1)
        lines.append(f"Elapsed from assignment to job finish · {elapsed} ms")

    required = [step for step in steps if step.required]
    if all(step.status == "completed" for step in required):
        # Required work cannot depend on optional work. In a diamond only
        # the longest incoming path contributes, including the shared root once.
        paths = {}
        for step in required:
            if any(parent not in paths for parent in step.after):
                raise ValueError("Invalid required dependency")
            cost, chain = max((paths[p] for p in step.after), key=lambda pair: (pair[0], len(pair[1])), default=(0, []))
            paths[step.id] = (cost + step.duration_ms, [*chain, step.id])
        cost, chain = max(paths.values(), key=lambda pair: (pair[0], len(pair[1])))
        lines.append(f"Longest required path by summed step time · {cost} ms · " + " → ".join(chain))

    assignments = {}
    for step in steps:
        if step.agent:
            assignments.setdefault(step.agent, []).append(step)
    for agent, assigned in assignments.items():
        outcomes = [step for step in assigned if step.status]
        line = (f"{agent} · {assigned[0].tool} · {len(outcomes)} of {len(assigned)} outcomes recorded"
                f" · {sum(s.status == 'completed' for s in outcomes)} completed")
        if outcomes:
            line += (f" · {sum(s.duration_ms for s in outcomes)} ms summed"
                     f" · {sum(s.tokens for s in outcomes)} tokens"
                     f" · {max(s.vram_mb for s in outcomes)} MiB peak reported step VRAM")
        lines.append(line)
    return lines


class Transition(BaseModel, extra="forbid"):
    state: Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
    attempt: StrictInt = Field(ge=0, le=5)
    at: AwareDatetime


class Activity(BaseModel, extra="forbid"):
    job_id: UUID
    plan_id: UUID
    attempt: StrictInt = Field(ge=1, le=5)
    version: StrictInt = Field(ge=1, le=16)
    width: StrictInt = Field(ge=1, le=4)
    started_at: AwareDatetime
    deadline: AwareDatetime
    finished_at: AwareDatetime | None
    steps: list[Step] = Field(min_length=1, max_length=12)
    events: list[Transition] = Field(max_length=20)

    def queue_timing(self):
        # A claim increments the attempt. Other running events can be
        # cancellation or effect barriers, so never use them as claims.
        pairs = [(a, b) for a, b in zip(self.events, self.events[1:])
                 if a.state == "queued" and b.state == "running"
                 and a.attempt == self.attempt - 1 and b.attempt == self.attempt]
        if len(pairs) != 1:
            return []
        queued, claimed = pairs[0]
        if not queued.at <= claimed.at <= self.started_at:
            return []
        unit = timedelta(milliseconds=1)
        return [f"Attempt {self.attempt} · queued to claim {(claimed.at - queued.at) // unit} ms"
                f" · claim to assignment {(self.started_at - claimed.at) // unit} ms"]

    def dispatch_capacity(self, request):
        """Report reservations at dispatch, independently of execution durations."""
        samples = request.get("dispatch_slots")
        marked = {step.id for step in self.steps if step.marked}
        if not marked or not isinstance(samples, dict) or samples.keys() != marked:
            return []
        agents = {step.agent for step in self.steps if step.marked}
        occupancy = set()
        limits = []
        for sample in samples.values():
            if not isinstance(sample, dict) or sample.keys() != {"occupied", "limit"}:
                return []
            occupied, limit = sample["occupied"], sample["limit"]
            if (type(occupied) is not int or type(limit) is not int
                    or not 1 <= occupied <= min(len(agents), limit) or limit > self.width):
                return []
            occupancy.add(occupied)
            limits.append(limit)
        # A dispatch adds one reservation. Every level up to the peak
        # must have been observed, even if some outcomes arrived early.
        peak = max(occupancy)
        if len(occupancy) != peak:
            return []
        low, high = min(limits), max(limits)
        ceiling = str(low) if low == high else f"{low}–{high}"
        label = "dispatch" if len(marked) == 1 else "dispatches"
        return [f"Peak reserved slots at dispatch · {peak} · observed limit {ceiling} · {len(marked)} {label}"]

    def describe(self, request, current_version, operations, *, active=None):
        if (not request or (str(self.job_id), self.version, self.attempt) !=
                (request.get("job_id"), request.get("objective_version"), request.get("attempt"))
                or self.started_at >= self.deadline
                or self.version > current_version):
            raise ValueError("Attempt scope changed")
        if self.version == current_version and [s.id for s in self.steps] != [s["id"] for s in operations]:
            raise ValueError("Attempt steps changed")
        live = request.get("job_state") == "running" and not request.get("cancel_requested")
        previous = {}
        agents = {}
        lines = []
        for index, step in enumerate(self.steps):
            measures = (step.duration_ms, step.tokens, step.vram_mb)
            if (step.id in previous or len(step.after) != len(set(step.after))
                    or not previous.keys() >= set(step.after)
                    or (step.agent is None) != (step.tool is None)
                    or (step.required or step.marked or step.retry) and step.tool is None
                    or step.status == "completed" and not step.marked
                    or step.status == "skipped" and step.marked
                    or any((m is None) != (step.status is None) for m in measures)):
                raise ValueError("Inconsistent step evidence")
            if self.version == current_version:
                original = operations[index]
                if (step.after != original["after"] or step.required is not original["required"]
                        or step.tool and step.tool != (original["operation"] or {}).get("tool")):
                    raise ValueError("Task contract changed")
            if step.agent:
                if not step.agent.startswith(f"agent_{str(self.plan_id)[:8]}_"):
                    raise ValueError("Foreign assignment")
                if agents.setdefault(step.agent, step.tool) != step.tool:
                    raise ValueError("Changed assignment")
            missing = [key for key in step.after if previous[key] != "completed"]
            if step.marked and missing:
                raise ValueError("Unconfirmed dependency")
            previous[step.id] = step.status
            label = step.id + (" · required" if step.required else " · optional")
            if step.agent:
                label += f" · {step.tool} · {step.agent}"
            if step.status:
                label += f" · {step.status} · {step.duration_ms} ms"
            elif step.marked:
                label += " · dispatch recorded, outcome unconfirmed"
            elif not live:
                label += " · no recorded outcome"
            elif missing:
                label += " · waiting for prerequisites"
            elif step.agent:
                label += " · awaiting dispatch"
            else:
                label += " · unavailable"
            if step.after:
                label += " · after " + ", ".join(step.after)
            if step.retry:
                label += " · preflight retry reserved"
            lines.append(label)
        if any(event.attempt > self.attempt for event in self.events):
            raise ValueError("Future attempt")
        recorded = [step for step in self.steps if step.status]
        required = [step for step in self.steps if step.required]
        if not required:
            raise ValueError("Missing required work")
        if request.get("execution_success") is True and any(s.status != "completed" for s in self.steps):
            raise ValueError("Missing successful receipt")
        impact = dependency_impact(self.steps)
        if live and active is not None:
            impact.extend(pending_permissions(self.steps, active))
        return {
            "plan": str(self.plan_id),
            "summary": (f"Attempt {self.attempt} · {len(agents)} assigned agents · up to {self.width} concurrent · "
                        f"{len(recorded)} of {len(self.steps)} outcomes recorded · "
                        f"{sum(s.status == 'completed' for s in required)} of {len(required)} required steps complete"),
            "usage": (f"{sum(s.duration_ms for s in recorded)} ms summed step time · "
                      f"{sum(s.tokens for s in recorded)} reported tokens · "
                      f"{max((s.vram_mb for s in recorded), default=0)} MiB highest reported step VRAM"
                      if recorded else "No recorded step usage yet."),
            "timing": f"Started {self.started_at.isoformat()} · " + (
                f"finished {self.finished_at.isoformat()}" if self.finished_at else f"deadline {self.deadline.isoformat()}"),
            "steps": lines,
            "impact": impact,
            "performance": (self.queue_timing() + self.dispatch_capacity(request)
                            + performance(self.steps, self.started_at, self.finished_at)),
            "events": [f"{e.at.isoformat()} · attempt {e.attempt} · {e.state.replace('_', ' ')}" for e in self.events],
        }
