"""Scoped review of saved sandbox inputs, worker capacity and durable requests."""
import asyncio
import re
from datetime import datetime, timezone
from hashlib import sha256
from typing import Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, StrictInt

from aai_deliverables import (
    counted_unit, publication_blocker, publish_reviewed_result, result_text, reviewed_results, revision_delta, run_summary,
)
from graph_routing import canonical
from offline_api import rpc


from objective_activity import Activity, Capability, StepId


class ReviewTools(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    id: UUID
    version: StrictInt = Field(ge=1, le=16)
    operation: Literal["review_tools"]


class QueueTools(ReviewTools):
    operation: Literal["queue_tools"]
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    confirmed: StrictBool


class SaveRemaining(ReviewTools):
    operation: Literal["save_remaining"]
    plan_id: UUID
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    confirmed: StrictBool


class SaveToolResult(ReviewTools):
    operation: Literal["save_tool_result"]
    artifact_id: UUID
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    confirmed: StrictBool


class PublishToolResult(ReviewTools):
    operation: Literal["publish_tool_result"]
    plan_id: UUID
    artifact_id: UUID
    artifact_version: StrictInt = Field(ge=1, le=100)
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    confirmed: StrictBool


class StopTools(ReviewTools):
    operation: Literal["stop_tools"]
    request_id: UUID
    request_version: StrictInt = Field(ge=1, le=16)
    confirmed: StrictBool


class PermitTool(ReviewTools):
    operation: Literal["tool_permission"]
    digest: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    capability: Capability
    enabled: StrictBool
    confirmed: StrictBool


class Pool(BaseModel, extra="forbid"):
    ready_workers: StrictInt = Field(ge=0, le=2147483647)
    busy_workers: StrictInt = Field(ge=0, le=2147483647)
    observed_at: AwareDatetime


Remedy = Literal["permission", "input", "budget", "availability", "review"]


class Recovery(BaseModel, extra="forbid"):
    version: StrictInt = Field(ge=1, le=16)
    retained: list[StepId] = Field(max_length=12)
    actions: dict[StepId, Remedy] = Field(min_length=1, max_length=12)
    blocked: dict[StepId, list[StepId]] = Field(max_length=12)

    def describe(self, request, version, intake):
        from graphlib import TopologicalSorter
        ids = [*self.retained, *self.actions, *self.blocked]
        if (not request or self.version != request.get("objective_version")
                or request.get("job_state") != "succeeded" or request.get("execution_status") != "executed"
                or request.get("execution_success") is not False
                or len(ids) > 12 or len(ids) != len(set(ids))
                or any(not 1 <= len(parents) <= 8 or len(set(parents)) != len(parents)
                       or set(parents) - self.actions.keys() - self.blocked.keys()
                       for parents in self.blocked.values())):
            raise ValueError("Unconfirmed recovery scope")
        if version == self.version:
            expected = {d.id: [key for key in d.after if key not in self.retained] for d in intake.deliverables}
            if set(ids) != expected.keys() or {k: v for k, v in expected.items() if v} != self.blocked:
                raise ValueError("Unconfirmed recovery edges")
        labels = {
            "permission": "review permission", "input": "correct input", "budget": "review budget",
            "availability": "check tool availability", "review": "inspect the recorded outcome",
        }
        notes = ["Recovery review for revision " + str(self.version)]
        if self.retained:
            notes.append("Completed · " + ", ".join(self.retained))
        for step in TopologicalSorter({**dict.fromkeys(self.actions, ()), **self.blocked}).static_order():
            if step in self.actions:
                notes.append(step + " · " + labels[self.actions[step]])
            else:
                notes.append(step + " waits for " + ", ".join(self.blocked[step]))
        notes.append("No automatic replay.")
        return " · ".join(notes)


class Dispatch(BaseModel, extra="forbid"):
    step: StepId
    capability: Capability
    marked_at: AwareDatetime
    outcome: Literal["completed", "failed", "unconfirmed"]
    duration_ms: StrictInt | None = Field(ge=0, le=2147483647)

    def label(self):
        status = ("outcome unconfirmed" if self.duration_ms is None
                  else f"{self.outcome} in {self.duration_ms} ms")
        return f"{self.step} · {self.capability} · {status} · marked {self.marked_at.isoformat()}"


RECOVERY_PREFIX = "Complete the remaining local tool outputs from objective "


class Remaining(BaseModel, extra="forbid"):
    plan: UUID
    digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    draft: UUID | None = None
    intake: dict | None = Field(default=None, repr=False)

    def expected_intake(self, command, snapshot, original):
        retained = set(snapshot.recovery.retained)
        residual = [item.model_copy(update={"after": [key for key in item.after if key not in retained]})
                    for item in original.deliverables if item.id not in retained]
        if (not residual or original.privacy != "local_only"
                or any(step.marked != (step.id in retained) or not step.status for step in snapshot.activity.steps)):
            raise ValueError("Unexpected recovery steps")
        if not any(item.required for item in residual):
            residual = [item.model_copy(update={"required": True}) for item in residual]
        return original.model_copy(update={
            "instructions": f"{RECOVERY_PREFIX}{command.id}.",
            "deliverables": residual,
        })

    def review(self, command, snapshot, original):
        from objective_intake import Intake, tool_run_blocker

        if (not snapshot.activity or self.plan != snapshot.activity.plan_id or not snapshot.recovery
                or snapshot.activity.version != command.version or snapshot.recovery.version != command.version):
            raise ValueError("Recovery belongs to another plan")
        scope = {"plan": str(self.plan), "digest": self.digest}
        if self.draft:
            if self.draft == command.id or self.intake is not None:
                raise ValueError("Invalid recovery link")
            return {**scope, "draft": str(self.draft)}
        proposed = Intake.model_validate(self.intake)
        if proposed != self.expected_intake(command, snapshot, original) or tool_run_blocker(proposed):
            raise ValueError("Unexpected recovery steps")
        optional = {item.id for item in original.deliverables if not item.required}
        if all(item.id in optional for item in proposed.deliverables):
            scope["notice"] = ("Required work is complete. The skipped optional outputs below will be required "
                               "only in the new draft. Running it needs separate approval.")
        return {**scope, "steps": [canonical(d.model_dump(mode="json")) for d in proposed.deliverables]}


def queue_grants(request):
    """Read the admission snapshot without treating it as current authority."""
    raw = request.get("queued_grants")
    if raw is None:
        return {}
    if not isinstance(raw, dict) or raw.keys() - {"text_stats", "sha256", "line_diff"}:
        raise ValueError("Invalid queued permissions")
    grants = {}
    for name, value in raw.items():
        if not isinstance(value, str):
            raise ValueError("Invalid queued expiry")
        expiry = datetime.fromisoformat(value)
        if expiry.tzinfo is None:
            raise ValueError("Missing queued expiry offset")
        grants[name] = expiry.astimezone(timezone.utc)
    return grants


def queue_scope(request, names, active):
    if "queued_grants" not in request:
        return active, None
    queued = queue_grants(request)
    if queued.keys() - names:
        raise ValueError("Unexpected queued permissions")
    effective = {key: value for key, value in queued.items() if active.get(key) == value}
    notes = []
    if missing := sorted(names - queued.keys()):
        notes.append("Outside this run when queued · " + ", ".join(missing) + ".")
    if lost := sorted(queued.keys() - effective.keys()):
        notes.append("Original permission expired, revoked or replaced · " + ", ".join(lost) + ".")
    if notes:
        notes.append("New grants apply only to separately reviewed work.")
    return effective, " ".join(notes) or None


class Snapshot(BaseModel, extra="forbid"):
    remaining: Remaining | None = None
    activity: Activity | None = None
    timeline: list[Dispatch] | None = Field(default=None, max_length=12)
    recovery: Recovery | None = None
    id: UUID
    actor_id: UUID
    workspace_id: UUID
    version: StrictInt
    owner: StrictBool
    workers: Pool
    permissions: dict[Capability, AwareDatetime]
    request: dict | None
    dispatch_markers: StrictInt = Field(default=0, ge=0, le=12)
    recorded_steps: StrictInt = Field(default=0, ge=0, le=12)

    def dispatch_notice(self):
        """Use only checked markers. Dispatch alone cannot establish an outcome."""
        if self.dispatch_markers == self.recorded_steps:
            return None
        pending = [item.step for item in self.timeline or [] if item.outcome == "unconfirmed"]
        subject = ("Unconfirmed tool outcomes · " + ", ".join(pending) + ". " if pending
                   else "Some tool outcomes are unconfirmed. ")
        request = self.request or {}
        if request.get("cancel_requested") or request.get("job_state") == "cancelled":
            return subject + "Cancellation cannot confirm whether these tools ran. Check the run before retrying."
        if request.get("job_state") == "running":
            return subject + "The run is active. Wait for results before starting another run."
        return subject + "These tools may have run. Verify the outcome before retrying."

    def active_permissions(self):
        # The database observes worker capacity at statement start. A grant
        # can expire while the review is in transit or while the API is busy.
        now = max(self.workers.observed_at, datetime.now(timezone.utc))
        return {tool: expiry.astimezone(timezone.utc) for tool, expiry in self.permissions.items() if expiry > now}

    def check_evidence(self, steps):
        """Validate the read before allowing a mutation based on it."""
        if (self.recorded_steps > self.dispatch_markers
                or self.recorded_steps < self.dispatch_markers
                and (self.request or {}).get("execution_success") is True):
            raise ValueError("Inconsistent sandbox receipts")
        if self.timeline is None:
            if self.activity:
                raise ValueError("Missing dispatch history")
            return  # Older snapshots predate both activity and timeline.
        marked = {item.step: item.capability for item in self.timeline}
        if (len(marked) != len(self.timeline) or len(marked) != self.dispatch_markers
                or sum(item.outcome != "unconfirmed" for item in self.timeline) != self.recorded_steps
                or any((item.outcome == "unconfirmed") != (item.duration_ms is None) for item in self.timeline)):
            raise ValueError("Inconsistent dispatch history")
        if marked:
            if not self.request or not self.request.get("job_id") or not self.request.get("objective_version"):
                raise ValueError("Missing reviewed tool run")
            if self.request["objective_version"] == self.version:
                allowed = {step["id"]: step["operation"]["tool"] for step in steps if step["operation"]}
                if not marked.items() <= allowed.items():
                    raise ValueError("Unexpected dispatch")
        if self.activity:
            # Equal totals alone cannot distinguish two uses of the same tool.
            dispatched = {item.step: (item.capability, item.outcome, item.duration_ms) for item in self.timeline}
            expected = {s.id: (s.tool, s.status or "unconfirmed", s.duration_ms)
                        for s in self.activity.steps if s.marked}
            if dispatched != expected:
                raise ValueError("Dispatch and attempt disagree")
            if self.recovery:
                retained = {s.id for s in self.activity.steps if s.status == "completed"}
                if (retained != set(self.recovery.retained)
                        or any(s.status is None or s.id in self.recovery.blocked and s.status != "skipped"
                               for s in self.activity.steps)):
                    raise ValueError("Recovery and attempt disagree")


class Permission(BaseModel, extra="forbid"):
    capability: Capability
    expires_at: AwareDatetime
    enabled: StrictBool


def review_contract(actor, command, intake):
    from objective_intake import ToolOutput
    from tool_registry import CAPABILITIES

    operations = []
    names = set()
    for d in intake.deliverables:
        tool = d.operation
        eligible = isinstance(tool, ToolOutput) and not d.when and CAPABILITIES[tool.tool].agent_grant
        if eligible:
            names.add(tool.tool)
        operations.append({
            "id": d.id, "required": d.required, "after": d.after,
            "operation": tool.model_dump() if eligible else None,
        })
    # Include the limits and intent the caller reviewed, even if a stale
    # projection repeats a version. Equivalent offsets describe one deadline.
    saved = intake.model_dump(mode="json")
    if intake.deadline:
        saved["deadline"] = intake.deadline.astimezone(timezone.utc).isoformat()
    payload = [str(command.workspace_id), str(actor), str(command.id), command.version, operations, saved]
    return sha256(canonical(payload).encode()).hexdigest(), operations, names


async def read_snapshot(upstream, headers, actor, command, steps):
    scope = {"p_workspace": str(command.workspace_id), "p_id": str(command.id), "p_version": command.version}
    snapshot = await rpc(upstream, headers, "objective_tool_review", scope, Snapshot)
    if ((snapshot.workspace_id, str(snapshot.actor_id), snapshot.id, snapshot.version)
            != (command.workspace_id, str(actor), command.id, command.version)):
        raise HTTPException(502, "Tool review scope changed")
    snapshot.check_evidence(steps)
    return snapshot


async def recovery_overview(upstream, headers, actor, command, intake, steps, snapshot, results):
    """Read one linked draft. Never follow another link or grant execution or publication."""
    from objective_intake import Intake, read_objective

    offer = snapshot.remaining
    child = ReviewTools(workspace_id=command.workspace_id, id=offer.draft, version=1, operation="review_tools")
    saved = await read_objective(upstream, headers, actor, child.workspace_id, child.id)
    if not saved or saved.version != 1 or saved.state != "ready_for_planning":
        raise ValueError("Recovery draft changed")
    expected = offer.expected_intake(command, snapshot, intake)
    if Intake.model_validate(saved.intake) != expected:
        raise ValueError("Changed recovery contract")
    _, pending, _ = review_contract(actor, child, expected)
    current = await read_snapshot(upstream, headers, actor, child, pending)
    progress = recovery_progress(snapshot, results, child, expected, pending, current)
    if progress is not None:
        return progress, None
    recovered = await reviewed_results(upstream, headers, actor, child, current, pending)
    overview = combined_outcomes(steps, pending, snapshot, results, current, recovered)
    # A partial overview is useful for review but cannot stand in for
    # a completed two-run report. Never grant publication on either run.
    return overview, recovered.final if current.request["execution_success"] is True else None


def recovery_progress(snapshot, results, child, expected, pending, current):
    """Return status until the two final artifacts can be checked together."""
    if current.remaining or not results.linked or snapshot.request.get("cancel_requested") is not False:
        raise ValueError("Unconfirmed recovery")
    retained = snapshot.recovery.retained
    counts = (f"{counted_unit(len(retained), 'original results')} retained · "
              f"{counted_unit(len(pending), 'steps')} in recovery."
              + ("\nRetained · " + ", ".join(retained) if retained else ""))
    request = current.request
    if request is None:
        if current.activity or current.recovery:
            raise ValueError("Missing recovery request")
        return "Recovery draft saved. No run requested.\n" + counts
    summary = run_summary(request, child.workspace_id, current.actor_id, child.id, UUID(request["id"]))
    if request.get("objective_version") != 1 or request.get("job_id") == str(snapshot.activity.job_id):
        raise ValueError("Wrong recovery request")
    notes = ["Recovery status · " + summary, counts]
    if notice := current.dispatch_notice():
        notes.append(notice)
    names = {s["operation"]["tool"] for s in pending if s["operation"]}
    effective, notice = queue_scope(request, names, current.active_permissions())
    if notice and (request["status"] == "pending" or request.get("job_state") in ("queued", "running")) and not request.get("cancel_requested"):
        notes.append(notice)
    if current.activity:
        if current.activity.plan_id == snapshot.activity.plan_id:
            raise ValueError("Repeated recovery plan")
        report = current.activity.describe(request, child.version, pending, active=effective)
        notes.extend([report["summary"], *report["steps"], *report["impact"], report["usage"]])
        notes.extend(current.activity.dispatch_capacity(request))
    if current.recovery:
        current.recovery.describe(request, child.version, expected)
    if request.get("job_state") != "succeeded" or request.get("execution_status") != "executed":
        notes.append("No combined result confirmed.")
        return "\n".join(notes)
    if not current.activity or request.get("cancel_requested") is not False:
        raise ValueError("Unconfirmed recovery")
    return None


async def original_review(upstream, headers, actor, child, intake, pending, current, recovered):
    """The instruction is a lookup hint only. Require the original plan's stored forward link."""
    from objective_intake import Intake, read_objective

    match = re.fullmatch(re.escape(RECOVERY_PREFIX) + r"([0-9a-f-]{36})\.", intake.instructions)
    if not match or child.version != 1 or current.remaining or intake.privacy != "local_only":
        return None
    identity = UUID(match[1])
    if identity == child.id or str(identity) != match[1]:
        return None
    saved = await read_objective(upstream, headers, actor, child.workspace_id, identity)
    if not saved or saved.state != "ready_for_planning":
        return None
    parent = ReviewTools(workspace_id=child.workspace_id, id=identity, version=saved.version, operation="review_tools")
    original = Intake.model_validate(saved.intake)
    _, steps, _ = review_contract(actor, parent, original)
    snapshot = await read_snapshot(upstream, headers, actor, parent, steps)
    offer = snapshot.remaining
    if not offer or offer.draft != child.id:
        return None
    offer.review(parent, snapshot, original)
    run_summary(snapshot.request, parent.workspace_id, actor, identity, UUID(snapshot.request["id"]))
    snapshot.activity.describe(snapshot.request, parent.version, steps)
    snapshot.recovery.describe(snapshot.request, parent.version, original)
    if offer.expected_intake(parent, snapshot, original) != intake:
        return None
    results = await reviewed_results(upstream, headers, actor, parent, snapshot, steps)
    overview = recovery_progress(snapshot, results, child, intake, pending, current)
    if overview is None:
        overview = combined_outcomes(steps, pending, snapshot, results, current, recovered)
    return {"id": str(identity), "overview": overview}


def combined_outcomes(steps, pending, snapshot, results, current, recovered):
    """Only the unsent portion can be filled by the second plan."""
    retained = set(snapshot.recovery.retained)
    parts = {key: results.linked[key] for key in retained}
    if (recovered.linked.keys() != {s["id"] for s in pending}
            or set(parts).intersection(recovered.linked)
            or {a.id for a in results.linked.values()}.intersection(a.id for a in recovered.linked.values())):
        raise ValueError("Recovery references changed")
    parts.update(recovered.linked)
    completed = {key for key, artifact in parts.items() if artifact.content["success"]}
    required = {item["id"] for item in steps if item["required"]}
    complete = len(completed) == len(steps)
    if current.request.get("execution_success") is not complete:
        raise ValueError("Recovery status disagrees with saved results")
    if complete:
        heading = "All steps confirmed across two runs."
    elif required <= completed:
        heading = "Required work complete. Some optional steps remain incomplete."
    else:
        heading = "Required work remains incomplete."
    lines = [heading + " This view is read-only.",
             f"{len(completed)} of {len(steps)} steps complete · {len(required & completed)} of {len(required)} required",
             f"Original plan · {snapshot.activity.plan_id}", f"Recovery plan · {current.activity.plan_id}"]
    # Include failed preflight work in measured usage. Only dispatch markers
    # count towards tool sends, and concurrent VRAM readings are not additive.
    attempts = [*snapshot.activity.steps, *current.activity.steps]
    sends = snapshot.dispatch_markers + current.dispatch_markers
    dispatches = "1 tool dispatch" if sends == 1 else f"{sends} tool dispatches"
    lines.extend([
        f"{counted_unit(len(retained), 'results')} retained · {dispatches} across both runs",
        f"{sum(s.duration_ms for s in attempts)} ms summed step time · "
        f"{sum(s.tokens for s in attempts)} reported tokens · "
        f"{max(s.vram_mb for s in attempts)} MiB highest reported step VRAM",
    ])
    if required <= completed:
        delta = revision_delta(steps, parts)
        if delta:
            lines.append(delta)
    for step in steps:
        key = step["id"]
        source = "original run" if key in retained else "recovery run"
        content = parts[key].content
        answer = (result_text(step["operation"]["tool"], content["result"], source=step["operation"]["input"])
                  if key in completed else content["step_status"])
        lines.append(f"{key} · {source} · {answer}")
    return "\n".join(lines)


def reviewed_grants(names, active):
    return {name: active[name].isoformat() for name in names if name in active}


def permission_digest(contract, names, active):
    """Bind the confirmation to relevant grants, including optional capability changes."""
    grants = reviewed_grants(names, active)
    return sha256(canonical([contract, grants]).encode()).hexdigest()


def change_digest(contract, names, active, capability, enabled):
    # Separate from queue confirmation and bind both the action and the
    # other grants that determine the dependency preview.
    return sha256(canonical(["tool_permission", permission_digest(contract, names, active),
                             capability, enabled]).encode()).hexdigest()


def permission_levels(steps, grants):
    levels = {}
    for step in steps:
        operation = step["operation"]
        if (operation and operation["tool"] in grants
                and all(parent in levels for parent in step["after"])):
            levels[step["id"]] = 1 + max((levels[p] for p in step["after"]), default=0)
    return levels


def permission_options(steps, names, active, contract, owner):
    before = permission_levels(steps, active)
    options = []
    for name in sorted(names):
        enabled = name not in active
        label = name + (" · permission required" if enabled else " · allowed until " + active[name].isoformat())
        option = {"name": name, "active": not enabled, "label": label}
        if owner:
            after = permission_levels(steps, active.keys() ^ {name})
            changed = before.keys() ^ after.keys()
            lines = []
            for required, group in ((True, "Required"), (False, "Optional")):
                affected = [s["id"] for s in steps if s["required"] is required and s["id"] in changed]
                if affected:
                    lines.append(group + " · " + ", ".join(affected))
            effect = ("Granting access would clear permission checks for these steps."
                      if enabled else "Revoking access would block these steps on future runs.")
            option["impact"] = (effect + " " + ". ".join(lines) + "." if lines
                                else "Other prerequisites already block these steps.")
            option["digest"] = change_digest(contract, names, active, name, enabled)
        options.append(option)
    return options


def permission_windows(steps, active, deadline):
    """Group outputs by the first limit or missing grants on their entire path."""
    needs = {}
    groups = {}
    for step in steps:
        key, parents, operation = step["id"], step["after"], step["operation"]
        # A grant cannot make a different execution path runnable.
        if not operation or any(parent not in needs for parent in parents):
            continue
        tools = {operation["tool"]}.union(*(needs[parent] for parent in parents))
        needs[key] = tools
        missing = sorted(tools - active.keys())
        if missing:
            reason = "Missing permissions · " + ", ".join(missing)
        else:
            first = min(active[tool] for tool in tools)
            if deadline and deadline <= first:
                reason = "Objective deadline comes first" if deadline < first else "Deadline and permission expiry coincide"
            else:
                limiting = ", ".join(sorted(tool for tool in tools if active[tool] == first))
                reason = f"First expiry · {limiting} at {first.isoformat()}"
        groups.setdefault(reason, []).append(key)
    return [", ".join(keys) + " · " + reason for reason, keys in groups.items()]


def permission_review(steps, active, deadline):
    """Describe the saved DAG under current grants, without predicting worker capacity."""
    levels = permission_levels(steps, active)
    groups = {}
    blocked = []
    required_expiries = []
    for step in steps:
        key, parents, operation = step["id"], step["after"], step["operation"]
        unavailable = [parent for parent in parents if parent not in levels]
        label = key + (" (required)" if step["required"] else " (optional)")
        if unavailable:
            reason = "depends on " + ", ".join(unavailable)
        elif operation is None:
            reason = "requires a different execution path"
        elif operation["tool"] not in active:
            reason = operation["tool"] + " permission missing"
        else:
            groups.setdefault(levels[key], []).append(label)
            if step["required"]:
                required_expiries.append(active[operation["tool"]])
            continue
        blocked.append(f"{label} · {reason}")

    notes = [f"Permission coverage · {len(levels)} of {counted_unit(len(steps), 'steps')}"]
    for level in sorted(groups):
        notes.append(f"Dependency level {level} · " + ", ".join(groups[level]))
    notes.extend("Unavailable · " + item for item in blocked)
    if len(required_expiries) == sum(s["required"] for s in steps) and required_expiries:
        notes.append("First required permission expires at " + min(required_expiries).isoformat())
    if deadline:
        notes.append("Objective deadline · " + deadline.astimezone(timezone.utc).isoformat())
    if any(step["after"] for step in steps):
        notes.append("Permission limits including prerequisites")
        notes.extend(permission_windows(steps, active, deadline))
    if any(not step["required"] for step in steps):
        notes.append("Optional steps without permission at queue time stay out of this run.")
    notes.append("Workers recheck permissions and capacity before dispatch.")
    return notes


def delivery_evidence(snapshot, results, version):
    """Summarize one confirmed attempt without exporting inputs or draft content."""
    activity = snapshot.activity
    request = snapshot.request or {}
    if (not activity or activity.version != version or not results or not results.final
            or not results.linked or publication_blocker(snapshot)
            or request.get("job_state") != "succeeded" or request.get("execution_status") != "executed"
            or snapshot.dispatch_markers != snapshot.recorded_steps
            or snapshot.id != results.final.objective_id or activity.plan_id != results.final.plan_id
            or results.final.objective_version != version
            or set(results.linked) != {step.id for step in activity.steps}):
        return None
    required = [step for step in activity.steps if step.required]
    complete = bool(required) and all(step.status == "completed" for step in required)
    final = results.final
    published = (complete and final.status == "published" and final.published_at is not None
                 and final.publication_receipt_digest == final.expected_receipt())
    return {"job_id": str(activity.job_id), "plan_id": str(activity.plan_id),
            "attempt": activity.attempt, "objective_version": version,
            "required_complete": complete, "all_complete": request["execution_success"],
            "recorded": len(results.linked), "required": len(required),
            "completed": sum(step.status == "completed" for step in activity.steps),
            "artifact_id": str(final.id), "digest": final.content_digest,
            "published": published, "publication_receipt": final.publication_receipt_digest if published else None}


def delivery_summary(delivery):
    """Separate optional gaps from unmet requirements and publication status."""
    if not delivery["required_complete"]:
        outcome = "required work incomplete"
    elif not delivery["all_complete"]:
        missing = delivery["recorded"] - delivery["completed"]
        outcome = f"required work complete · {missing} optional result{'s' if missing != 1 else ''} unavailable"
    else:
        outcome = "all requested work complete"
    publication = ("publication receipt verified" if delivery["published"] else
                   "review the final draft before publishing" if delivery["required_complete"] else
                   "final publication unavailable")
    return f"Autonomous run · revision {delivery['objective_version']} · {outcome} · {publication}"


async def tool_controls(upstream, headers, actor, command):
    from objective_intake import Intake, project, tool_run_blocker

    scope = {"p_workspace": str(command.workspace_id), "p_id": str(command.id), "p_version": command.version}
    row = await rpc(upstream, headers, "objective_intake", {
        **scope, "p_version": None, "p_operation": "read", "p_data": None, "p_request": None,
    }, dict)
    view = project(row, actor=actor, workspace=command.workspace_id, objective_id=command.id)
    if (view.get("state") not in ("ready_for_planning", "clarification_required") or view.get("execution")
            or type(view.get("version")) is not int or view["version"] != command.version or not view.get("intake")):
        raise HTTPException(409, "Read the current objective first")
    intake = Intake.model_validate(view["intake"])
    contract, steps, names = review_contract(actor, command, intake)

    def queue_blocker(snapshot, active, blocker):
        if blocker:
            return blocker
        if intake.deadline and intake.deadline <= snapshot.workers.observed_at:
            return "The objective deadline has passed."
        missing = {step["operation"]["tool"] for step in steps if step["required"]} - active.keys()
        if missing:
            return "Workspace owner permission needed before queuing · " + ", ".join(sorted(missing))
        return None

    async def observe():
        snapshot = await read_snapshot(upstream, headers, actor, command, steps)
        request = snapshot.request
        summary = None
        cancellable = False
        if request is not None:
            identity = UUID(request["id"])
            summary = run_summary(request, command.workspace_id, actor, command.id, identity)
            revision = request.get("objective_version")
            if revision is not None and revision > command.version:
                raise HTTPException(409, "Review the latest objective version")
            cancellable = bool(revision and (request["status"] == "pending" or
                               request.get("job_state") in ("running", "queued")
                               and request.get("cancel_requested") is False))
        effective = snapshot.active_permissions()
        if request and request.get("objective_version") == command.version:
            effective, _ = queue_scope(request, names, effective)
        activity = (snapshot.activity.describe(request, command.version, steps, active=effective)
                    if snapshot.activity else None)
        recovery = snapshot.recovery.describe(request, command.version, intake) if snapshot.recovery else None
        remaining = snapshot.remaining.review(command, snapshot, intake) if snapshot.remaining else None
        return snapshot, summary, cancellable, activity, recovery, remaining

    try:
        snapshot, summary, cancellable, activity, recovery, remaining = await observe()
        if command.operation != "review_tools" and not command.confirmed:
            raise HTTPException(400, "Confirm the reviewed operation")
        receipt = None
        if isinstance(command, QueueTools):
            active = snapshot.active_permissions()
            if (queue_blocker(snapshot, active, tool_run_blocker(intake))
                    or command.digest != permission_digest(contract, names, active)
                    or view["state"] != "ready_for_planning"
                    or snapshot.request and (snapshot.request["id"] != str(command.id)
                                             or snapshot.request.get("objective_version") != command.version)):
                raise HTTPException(409, "Review the saved operations again")
            submitted = await rpc(upstream, headers, "submit_reviewed_aai_execution", {
                **scope, "p_objective_id": str(command.id), "p_config": {},
                "p_expected_grants": reviewed_grants(names, active),
            }, dict)
            run_summary(submitted, command.workspace_id, actor, command.id, command.id)
            pinned = queue_grants(submitted)
            if (submitted.get("objective_version") != command.version
                    or pinned != {name: active[name] for name in names if name in active}):
                raise HTTPException(502, "Unconfirmed run revision")
            receipt = "Run request recorded. Check the current worker outcome below."
        elif isinstance(command, SaveRemaining):
            offer = snapshot.remaining
            if not offer or (offer.plan, offer.digest) != (command.plan_id, command.digest):
                raise HTTPException(409, "Review the remaining work again")
            if not offer.draft:
                evidence = await reviewed_results(upstream, headers, actor, command, snapshot, steps)
                if not evidence.linked:
                    raise HTTPException(409, "Review the original results before saving remaining work")
            saved = await rpc(upstream, headers, "save_remaining_tool_work", {
                **scope, "p_plan": str(offer.plan), "p_digest": offer.digest, "p_confirmed": True,
            }, Remaining)
            if not saved.draft or saved.plan != offer.plan or saved.digest != offer.digest or saved.intake is not None:
                raise HTTPException(409, "Refresh the original objective to recover the draft ID")
            receipt = "Saved remaining work for separate review. No tools have been queued."
        elif isinstance(command, PublishToolResult):
            proof = await publish_reviewed_result(upstream, headers, actor, command, snapshot, steps)
            receipt = "Published in this workspace · " + proof
        elif isinstance(command, StopTools):
            if (not cancellable or snapshot.request["id"] != str(command.request_id)
                    or snapshot.request["objective_version"] != command.request_version):
                raise HTTPException(409, "Check the current request before cancellation")
            state = await rpc(upstream, headers, "cancel_objective_tool_run", {
                **scope, "p_request": str(command.request_id), "p_version": command.request_version,
            }, str)
            if state not in {"CANCELLED", "ALREADY_CANCELLED", "ALREADY_FAILED", "CANCEL_REQUESTED",
                             "SUCCEEDED", "FAILED", "RECONCILIATION_REQUIRED"}:
                raise HTTPException(409, "Read the current cancellation state")
            receipt = "Cancellation response · " + state.lower().replace("_", " ")
        elif isinstance(command, PermitTool):
            if not snapshot.owner or command.capability not in names:
                raise HTTPException(403, "Workspace owner and saved capability required")
            active = snapshot.active_permissions()
            prior = active.get(command.capability)
            if (command.enabled != (prior is None)
                    or command.digest != change_digest(contract, names, active, command.capability, command.enabled)):
                raise HTTPException(409, "Review current workspace permissions before changing them")
            permission = await rpc(upstream, headers, "change_reviewed_aai_permission", {
                **scope, "p_capability": command.capability, "p_enabled": command.enabled,
                "p_expected_expiry": prior.isoformat() if prior else None,
                "p_expected_grants": reviewed_grants(names, active),
            }, Permission)
            if (permission.capability, permission.enabled) != (command.capability, command.enabled):
                raise HTTPException(502, "Permission change unconfirmed")
            receipt = ("Workspace permission granted until " + permission.expires_at.isoformat()
                       if command.enabled else "Workspace permission revoked for future dispatches.")
        if receipt:
            snapshot, summary, cancellable, activity, recovery, remaining = await observe()
            if isinstance(command, QueueTools) and (not snapshot.request or snapshot.request["id"] != str(command.id)
                                                    or snapshot.request.get("objective_version") != command.version
                                                    or queue_grants(snapshot.request) != pinned):
                raise HTTPException(409, "Refresh the saved run")
        if isinstance(command, PublishToolResult) and (not activity or activity["plan"] != str(command.plan_id)):
            raise HTTPException(409, "Read the original plan to recover the publication receipt")
        if isinstance(command, SaveRemaining) and snapshot.remaining != saved:
            raise HTTPException(409, "Read the original objective to recover the draft ID")
        pool = snapshot.workers
        active = snapshot.active_permissions()
        if isinstance(command, PermitTool):
            expected = permission.expires_at if command.enabled else None
            if active.get(command.capability) != expected:
                raise HTTPException(409, "Permission changed. Refresh the workspace permissions before continuing.")
        blocker = tool_run_blocker(intake)
        admission_blocker = blocker if snapshot.request else queue_blocker(snapshot, active, blocker)
        controls = {
            "summary": summary or "No saved tool run.",
            "capacity": (f"Worker hosts at {pool.observed_at.isoformat(timespec='seconds')} · "
                         f"{pool.ready_workers} ready · {pool.busy_workers} busy. No capacity reserved."),
            "steps": [canonical(step) for step in steps],
            "permissions": permission_options(steps, names, active, contract, snapshot.owner),
            "owner": snapshot.owner, "receipt": receipt, "blocker": admission_blocker,
        }
        if snapshot.request and snapshot.request.get("objective_version") == command.version:
            controls["run_id"] = snapshot.request["id"]
            controls["live"] = (snapshot.request["status"] == "pending" or
                                snapshot.request.get("job_state") in ("queued", "running"))
            if controls["live"] and not snapshot.request.get("cancel_requested"):
                _, notice = queue_scope(snapshot.request, names, active)
                if notice:
                    controls["queue_notice"] = notice
        if remaining:
            controls["remaining"] = remaining
        if snapshot.timeline:
            controls["timeline"] = [item.label() for item in snapshot.timeline]
        results = recovery_final = None
        if snapshot.activity:
            controls["activity"] = activity
            if reason := publication_blocker(snapshot):
                controls["summary"] = (f"Autonomous run · revision {snapshot.activity.version} · "
                                       f"outcome disputed · {reason}")
            try:
                results = await reviewed_results(upstream, headers, actor, command, snapshot, steps)
                controls["results"] = results.outputs
                if delivery := delivery_evidence(snapshot, results, command.version):
                    controls["delivery"] = delivery
                    controls["summary"] = delivery_summary(delivery)
                if command.operation in ("review_tools", "save_tool_result") and remaining and remaining.get("draft"):
                    try:
                        async with asyncio.timeout(4):
                            remaining["overview"], recovery_final = await recovery_overview(
                                upstream, headers, actor, command, intake, steps, snapshot, results)
                    except (TimeoutError, httpx.HTTPError, HTTPException, KeyError, ValueError, TypeError, AttributeError):
                        remaining["overview"] = "Combined results unavailable. Review the recovery draft separately."
            except (HTTPException, KeyError, ValueError, TypeError, AttributeError):
                controls["summary"] += " · saved results unavailable, refresh before publishing"
            if isinstance(command, PublishToolResult) and not any(
                item["id"] == str(command.artifact_id) and item["receipt"] == proof
                for item in controls.get("results", [])
            ):
                raise HTTPException(409, "Refresh to confirm publication")
        if snapshot.dispatch_markers:
            controls["summary"] += (f" · {snapshot.dispatch_markers} dispatch markers"
                                    f" · {snapshot.recorded_steps} recorded step outcomes")
            if snapshot.recorded_steps < snapshot.dispatch_markers:
                # Older clients still rely on the summary.
                controls["summary"] += " · missing outcomes cannot be assumed successful"
                controls["dispatch_notice"] = snapshot.dispatch_notice()
        if remaining and not remaining.get("draft") and (not results or not results.linked):
            controls.pop("remaining", None)
            controls["summary"] += " · recovery draft unavailable until the original results can be confirmed"
        if (command.operation in ("review_tools", "save_tool_result") and not remaining
                and (not snapshot.activity or results is not None) and intake.instructions.startswith(RECOVERY_PREFIX)):
            try:
                async with asyncio.timeout(4):
                    original = await original_review(upstream, headers, actor, command, intake, steps, snapshot, results)
                if original:
                    controls["original"] = original
            except (TimeoutError, httpx.HTTPError, HTTPException, KeyError, ValueError, TypeError, AttributeError):
                # A missing or inaccessible original must not hide the draft's own history.
                pass
        if recovery:
            controls["summary"] += " · " + recovery
        elif snapshot.request and snapshot.request.get("execution_success") is False:
            controls["summary"] += " · no confirmed recovery proposal"
        if not snapshot.request and view["state"] == "ready_for_planning" and not blocker:
            controls["permission_review"] = permission_review(steps, active, intake.deadline)
            if not admission_blocker:
                controls["digest"] = permission_digest(contract, names, active)
        if cancellable:
            controls.update(request_id=snapshot.request["id"], request_version=snapshot.request["objective_version"])
        if command.operation in ("review_tools", "save_tool_result"):
            from objective_studio import tool_copies

            # Keep copy errors outside the optional history read. Never
            # acknowledge an unverified write as a successful refresh.
            await tool_copies(upstream, headers, actor, view, command, snapshot, results, remaining, recovery_final)
        # This is a refreshed intake view. No graph grant is returned.
        return {**view, "tool_review": controls}
    except (KeyError, ValueError, TypeError, AttributeError):
        raise HTTPException(502, "Refresh the objective before any further action") from None
