"""Validate model-proposed task graphs before considering any execution."""

from dataclasses import dataclass
import re

_IDENTIFIER = re.compile(r"[a-z][a-z0-9_.-]{0,79}")
_MAX_STEPS = 25  # Shared with the historical agent definition budget.


def _bounded_int(value: object, maximum: int, name: str) -> None:
    if type(value) is not int or not 1 <= value <= maximum:
        raise ValueError(f"invalid {name}")


def _identifier(value: object) -> str:
    if not isinstance(value, str) or not _IDENTIFIER.fullmatch(value):
        raise ValueError("invalid task or action identifier")
    return value


@dataclass(frozen=True)
class Task:
    task_id: str
    action: str
    dependencies: frozenset[str]


@dataclass(frozen=True)
class Plan:
    tasks: tuple[Task, ...]

    @classmethod
    def from_proposal(cls, value: object, *, step_limit: int) -> "Plan":
        """Read a versioned, bounded graph. No model-supplied permissions are accepted."""
        _bounded_int(step_limit, _MAX_STEPS, "step budget")
        if not isinstance(value, dict) or value.keys() != {"version", "tasks"}:
            raise ValueError("invalid plan fields")
        if type(value["version"]) is not int or value["version"] != 1:
            raise ValueError("unsupported plan version")
        nodes = value["tasks"]
        if not isinstance(nodes, list) or not 1 <= len(nodes) <= step_limit:
            raise ValueError("invalid task count")
        tasks = []
        known = set()
        for node in nodes:
            if not isinstance(node, dict) or node.keys() != {"id", "action", "after"}:
                raise ValueError("invalid task fields")
            task_id = _identifier(node["id"])
            action = _identifier(node["action"])
            if task_id in known:
                raise ValueError("duplicate task identifier")
            known.add(task_id)
            after = node["after"]
            if not isinstance(after, list) or len(after) >= len(nodes):
                raise ValueError("invalid dependency count")
            dependencies = frozenset(_identifier(item) for item in after)
            if len(dependencies) != len(after) or task_id in dependencies:
                raise ValueError("duplicate or self dependency")
            tasks.append(Task(task_id, action, dependencies))
        if any(task.dependencies - known for task in tasks):
            raise ValueError("unknown dependency")
        ordered = set()
        while len(ordered) < len(tasks):
            available = {
                t.task_id for t in tasks if t.task_id not in ordered and t.dependencies <= ordered
            }
            if not available:
                raise ValueError("cyclic dependencies")
            ordered.update(available)
        return cls(tuple(tasks))

    def ready(
        self, *, completed: frozenset[str], running: frozenset[str], concurrency: int
    ) -> tuple[Task, ...]:
        """Select candidates in stable declaration order from a trusted durable snapshot.

        The worker must atomically claim, reauthorize and check cancellation and
        remaining budgets before dispatch. Candidate selection reserves nothing.
        """
        _bounded_int(concurrency, _MAX_STEPS, "concurrency")
        known = {task.task_id for task in self.tasks}
        started = completed | running
        if started - known or completed & running:
            raise ValueError("inconsistent task snapshot")
        if any(t.task_id in started and t.dependencies - completed for t in self.tasks):
            raise ValueError("started task has incomplete dependencies")
        capacity = max(0, concurrency - len(running))
        return tuple(
            t for t in self.tasks if t.task_id not in started and t.dependencies <= completed
        )[:capacity]
