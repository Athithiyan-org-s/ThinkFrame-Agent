"""Caller-scoped reads and receipt checks for the durable AAI artifact ledger."""
from dataclasses import dataclass
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictInt

from knowledge_context import authorize_workspace
from offline_api import rpc


class DeliverableQuery(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    objective_id: UUID
    version: StrictInt = Field(ge=1)


class Artifact(BaseModel):
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    objective_id: UUID
    plan_id: UUID
    artifact_kind: Literal["intermediate", "final"]
    title: str = Field(min_length=1, max_length=200)
    status: Literal["draft", "published", "revoked", "superseded"]
    version: StrictInt = Field(ge=1, le=100)
    content_digest: str = Field(pattern="^[a-f0-9]{64}$")
    created_at: AwareDatetime
    published_at: AwareDatetime | None = None
    publication_receipt_digest: str | None = None
    step_id: str | None = None
    deliverable_id: str | None = None
    content: dict | None = None

    @property
    def objective_version(self) -> int | None:
        content = self.content or {}
        if "objective_version" not in content:
            return None
        version = content["objective_version"]
        if type(version) is not int or not 1 <= version <= 16:
            raise HTTPException(502, "Invalid result revision")
        return version

    def expected_receipt(self):
        # Same identity binding as publish_deliverable_artifact_impl. Postgres
        # owns content canonicalization and hashing, including JSONB numbers.
        return sha256(f"{self.id}:{self.content_digest}:{self.version}".encode()).hexdigest()


def linked_steps(final: Artifact, visible: dict[UUID, Artifact]) -> dict[str, int] | None:
    """Only count successes backed by distinct visible step receipts in this plan.

    Older syntheses and truncated pages can lack references. Never treat a
    saved synthesis or publication alone as proof of a successful execution.
    """
    content = final.content or {}
    outcomes = content.get("deliverable_outcomes")
    total = content.get("steps_total")
    if (final.artifact_kind != "final" or content.get("plan_id") != str(final.plan_id)
            or content.get("objective_id") != str(final.objective_id)
            or content.get("step_artifacts_saved") is not True
            or type(total) is not int or total < 1 or not isinstance(outcomes, list)
            or len(outcomes) != total or type(content.get("steps_succeeded")) is not int):
        return None
    seen = set()
    successes = skipped = classified = 0
    required_total = required_succeeded = 0
    for outcome in outcomes:
        if not isinstance(outcome, dict) or type(outcome.get("success")) is not bool:
            return None
        try:
            step = visible[UUID(str(outcome.get("artifact_id")))]
        except (ValueError, KeyError):
            return None
        if (step.artifact_kind != "intermediate" or step.plan_id != final.plan_id
                or step.objective_version != final.objective_version
                or step.content_digest != outcome.get("digest") or not step.step_id
                or step.step_id in seen or step.step_id != outcome.get("deliverable_id")
                or step.step_id != step.deliverable_id or not step.content
                or step.content.get("step_id") != step.step_id
                or step.content.get("success") is not outcome["success"]):
            return None
        if final.objective_version is not None:
            required = outcome.get("required")
            if type(required) is not bool or step.content.get("required") is not required:
                return None
            required_total += int(required)
            required_succeeded += int(required and outcome["success"])
        if "step_status" in outcome or "step_status" in step.content:
            status = outcome.get("step_status")
            if (status not in ("completed", "failed", "skipped")
                    or step.content.get("step_status") != status
                    or (status == "completed") != outcome["success"]):
                return None
            classified += 1
            skipped += int(status == "skipped")
        seen.add(step.step_id)
        successes += int(outcome["success"])
    if content["steps_succeeded"] != successes or content.get("execution_complete") is not (successes == total):
        return None
    # Earlier syntheses recorded success only. Do not infer which of their
    # unsuccessful steps ran, or mix receipts from different formats.
    if classified not in (0, total):
        return None
    counts = {"steps_succeeded": successes, "steps_total": total}
    if final.objective_version is not None:
        if classified != total or required_total == 0:
            return None
        counts.update(required_total=required_total, required_succeeded=required_succeeded)
    if classified:
        counts.update(steps_skipped=skipped, steps_failed=total - successes - skipped)
    return counts


def project(rows: list[Artifact], *, details=False):
    visible = {row.id: row for row in rows if row.status in {"draft", "published"}}
    result = []
    for row in visible.values():
        item = row.model_dump(mode="json", exclude={"content", "step_id", "deliverable_id"})
        if row.objective_version is not None:
            item["objective_version"] = row.objective_version
        linked = linked_steps(row, visible)
        if linked is not None:
            item.update(linked)
        if details:
            item["content"] = row.content
        result.append(item)
    return result


async def read_artifacts(upstream, headers, actor, workspace, objective_id, version, limit=50):
    from objective_intake import read_objective

    await authorize_workspace(upstream, headers, workspace, actor)
    objective = await read_objective(upstream, headers, actor, workspace, objective_id)
    if (objective is None or objective.intake is None
            or objective.state not in {"ready_for_planning", "clarification_required"}
            or objective.version != version):
        raise HTTPException(409, "Refresh the retained objective")
    rows = await rpc(upstream, headers, "read_deliverable_artifacts", {
        "p_workspace": str(workspace), "p_objective_id": str(objective_id), "p_limit": limit,
    }, list[Artifact])
    if len(rows) > limit or len({row.id for row in rows}) != len(rows):
        raise HTTPException(502, "Invalid artifact page")
    for row in rows:
        if (row.workspace_id, str(row.actor_id), row.objective_id) != (workspace, str(actor), objective_id):
            raise HTTPException(502, "Invalid artifact scope")
        if row.objective_version is not None and row.objective_version > version:
            raise HTTPException(409, "Refresh the retained objective")
        if row.status == "published":
            if row.published_at is None or row.publication_receipt_digest != row.expected_receipt():
                raise HTTPException(502, "Unconfirmed artifact receipt")
        if row.status == "draft" and (row.published_at is not None or row.publication_receipt_digest is not None):
            raise HTTPException(502, "Unexpected draft receipt")
    return rows


async def publish(upstream, headers, workspace, rows, command):
    item = next((row for row in rows if row.id == command.artifact_id), None)
    if (item is None or item.status not in {"draft", "published"}
            or (item.status == "draft" and item.objective_version not in (None, command.version))
            or item.content_digest != command.content_digest or item.version != command.artifact_version):
        raise HTTPException(409, "Refresh the saved result")
    receipt = await rpc(upstream, headers, "publish_deliverable_artifact", {
        "p_workspace": str(workspace), "p_artifact_id": str(item.id),
    }, dict)
    outcome = receipt.get("outcome")
    if (outcome not in ("PUBLISHED", "ALREADY_PUBLISHED")
            or (outcome == "PUBLISHED" and "artifact_id" not in receipt)
            or receipt.get("artifact_id", str(item.id)) != str(item.id)
            or receipt.get("receipt_digest") != item.expected_receipt()):
        raise HTTPException(409, "Unconfirmed publication")
    return {"outcome": outcome, "artifact_id": str(item.id), "receipt_digest": item.expected_receipt()}


def run_summary(row, workspace, actor, objective_id, request_id):
    """Describe one execution request without exporting config, tool output or errors."""
    if row is None:
        return None
    if (not isinstance(row, dict) or
            (row.get("workspace_id"), row.get("actor_id"), row.get("objective_id"), row.get("id")) !=
            (str(workspace), str(actor), str(objective_id), str(request_id))):
        raise HTTPException(502, "Unexpected execution request scope")
    version = row.get("objective_version")
    if version is not None and (type(version) is not int or not 1 <= version <= 16):
        raise HTTPException(502, "Unexpected execution revision")
    revision = f"revision {version}" if version else "revision unconfirmed"
    status, state = row.get("status"), row.get("job_state")
    if status not in ("pending", "dispatched", "cancelled", "failed"):
        raise HTTPException(502, "Unexpected request state")
    if status != "dispatched":
        if state is not None or row.get("job_id") is not None:
            raise HTTPException(502, "Unexpected request job")
        label = status
    else:
        try:
            if str(UUID(str(row.get("job_id")))) != row["job_id"]:
                raise ValueError
        except ValueError:
            raise HTTPException(502, "Invalid execution job") from None
        if state is not None and type(row.get("cancel_requested")) is not bool:
            raise HTTPException(502, "Unconfirmed cancellation state")
        if state is None:
            label = "dispatched, outcome unknown"
        elif state not in ("queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"):
            raise HTTPException(502, "Unexpected job state")
        elif state == "succeeded":
            if row.get("execution_status") == "limited":
                label = "capability unavailable"
            elif version and row.get("execution_status") == "executed" and row.get("execution_success") is True:
                label = "execution succeeded"
            elif version and row.get("execution_status") == "executed" and row.get("execution_success") is False:
                label = "execution incomplete"
            else:
                label = "review execution outcome"
        elif state in ("queued", "running") and row.get("cancel_requested") is True:
            label = "cancellation requested"
        else:
            label = state.replace("_", " ")
    return f"Autonomous run · {revision} · {label}"


async def dashboard_run(upstream, headers, actor, command):
    # The first-party Run once button uses the objective ID as its replay key.
    row = await rpc(upstream, headers, "read_aai_execution_request", {
        "p_workspace": str(command.workspace_id), "p_id": str(command.objective_id), "p_limit": 1,
    }, dict | None)
    return run_summary(row, command.workspace_id, actor, command.objective_id, command.objective_id)


def counted_unit(value: int, plural: str, *, signed: bool = False) -> str:
    unit = plural[:-1] if abs(value) == 1 else plural
    return f"{value:+d} {unit}" if signed else f"{value} {unit}"


def result_text(tool, data, *, source=None):
    """Format only typed sandbox output. Never interpret a result as markup or instructions."""
    from tool_registry import valid_tool_result, verify_tool_result
    if tool not in {"text_stats", "line_diff", "sha256"}:
        raise ValueError("Unexpected sandbox tool")
    if source is not None:
        changes = verify_tool_result(tool, data, source)
    else:
        # Historical revisions lack their original inputs. Preserve the read-only
        # counts without deriving ranges from a later version of the objective.
        if not valid_tool_result(tool, data):
            raise ValueError("Unexpected sandbox result")
        changes = []
    if tool == "text_stats":
        return " · ".join(counted_unit(data[key], "UTF-8 bytes" if key == "bytes" else key)
                          for key in ("words", "characters", "lines", "bytes"))
    if tool == "line_diff":
        totals = (f"{counted_unit(data['added'], 'lines')} added · {data['removed']} removed · "
                  f"{data['unchanged']} unchanged")
        return "\n".join([totals, *changes])
    return "SHA-256 · " + data["sha256"]


def revision_delta(operations, parts):
    """Only compare counts for the two exact inputs of a linked line comparison."""
    from text_evidence import REVISION_SEPARATOR

    if len(operations) not in (3, 5):
        return None
    before, after, *digests, diff = operations
    counts = ["original", "revised"]
    inputs = counts + (["original_sha256", "revised_sha256"] if digests else [])
    optional_pair = bool(digests) and all(s.get("required") is False for s in digests)
    parents = counts if optional_pair else inputs
    if ([s["id"] for s in operations] != [*inputs, "line_diff"]
            or any(s["after"] for s in operations[:-1]) or diff["after"] != parents
            or not all(parts[s["id"]].content["success"] for s in (before, after, diff))
            or [(s["operation"] or {}).get("tool") for s in operations] !=
                ["text_stats", "text_stats", *(["sha256"] * len(digests)), "line_diff"]):
        return None
    versions = [s["operation"]["input"] for s in (before, after)]
    if diff["operation"]["input"].replace("\r\n", "\n").split(REVISION_SEPARATOR) != versions:
        return None
    if digests and [s["operation"]["input"] for s in digests] != versions:
        return None
    first, last, changes = (parts[s["id"]].content["result"] for s in (before, after, diff))
    if (first["lines"] != changes["removed"] + changes["unchanged"]
            or last["lines"] != changes["added"] + changes["unchanged"]):
        raise ValueError("Inconsistent line counts")
    differences = []
    for key in ("words", "characters", "lines", "bytes"):
        change = last[key] - first[key]
        differences.append(counted_unit(change, key, signed=True))
    summary = "Net change · " + " · ".join(differences)
    if digests:
        if not all(parts[s["id"]].content["success"] for s in digests):
            if not optional_pair:
                return None
            return summary + "\nSHA-256 comparison unavailable. One or both digests are missing."
        same = versions[0] == versions[1]
        summary += "\nLF-normalized UTF-8 text " + ("matches." if same else "differs.")
    return summary


@dataclass(frozen=True)
class ReviewedResults:
    outputs: list[dict]
    # Only intermediates covered by the validated final. Never serialize
    # their raw content as part of a recovery review.
    linked: dict[str, Artifact]
    final: Artifact | None = None


def tool_results(rows, activity, version, *, releasable=False, operations=()):
    """Pair each published or draft answer with the linked results from this attempt only."""
    visible = {item.id: item for item in rows if item.plan_id == activity.plan_id
               and item.objective_version == activity.version and item.status in {"draft", "published"}}
    steps = {step.id: step for step in activity.steps}
    parts = {}
    finals = []
    for item in visible.values():
        if item.artifact_kind == "final":
            if not releasable:
                continue
            finals.append(item)
            continue
        step = steps[item.step_id]
        # A running job may advance between the activity and artifact reads.
        # Wait for the matching outcome on the next read.
        if not releasable and step.status is None:
            continue
        content = item.content
        if (item.step_id in parts or item.step_id != item.deliverable_id
                or content.get("step_id") != item.step_id or content.get("required") is not step.required
                or step.status is None or content.get("step_status") != step.status
                or content.get("success") is not (step.status == "completed")):
            raise ValueError("Unconfirmed tool outcome")
        parts[step.id] = item
    if len(finals) > 1:
        raise ValueError("Ambiguous synthesis")

    def display(item, answer, allowed):
        return {"id": str(item.id), "plan": str(item.plan_id), "title": item.title, "answer": answer,
                "digest": item.content_digest, "version": item.version, "status": item.status,
                "publishable": releasable and allowed and item.status == "draft" and item.objective_version == version,
                "receipt": item.publication_receipt_digest}

    reviewed = {op["id"]: op["operation"] for op in operations} if activity.version == version else {}
    outputs, lines = [], []
    for step in activity.steps:
        item = parts.get(step.id)
        if not item:
            continue
        if step.status == "completed":
            source = None
            if activity.version == version:
                operation = reviewed.get(step.id)
                if (not operation or operation.get("tool") != step.tool
                        or not isinstance(operation.get("input"), str)):
                    raise ValueError("Missing reviewed input")
                source = operation["input"]
            answer = result_text(step.tool, item.content.get("result"), source=source)
        else:
            answer = "Skipped" if step.status == "skipped" else "Failed"
        lines.append(f"{step.id} · {answer}")
        outputs.append(display(item, answer, step.status == "completed"))
    if finals:
        counts = linked_steps(finals[0], visible)
        if not counts or counts["steps_total"] != len(steps) or len(parts) != len(steps):
            raise ValueError("Missing linked results")
        required_done = counts["required_succeeded"] == counts["required_total"]
        if counts["steps_succeeded"] == len(steps):
            heading = "All requested results are available."
        elif required_done:
            heading = "Required work is complete. Some optional results are unavailable."
        else:
            heading = "Required work is incomplete."
        if required_done and activity.version == version:
            delta = revision_delta(operations, parts)
            if delta:
                lines.insert(0, delta)
        outputs.insert(0, display(finals[0], "\n".join([heading, *lines]), required_done))
    return ReviewedResults(outputs, parts if finals else {}, finals[0] if finals else None)


def publication_blocker(snapshot):
    """An executed request can have readable history without authority to publish."""
    request = snapshot.request or {}
    if request.get("job_state") != "succeeded" or request.get("execution_status") != "executed":
        return None
    if request.get("cancel_requested") is not False:
        return "Publication unavailable because cancellation was requested."
    if snapshot.activity:
        steps = snapshot.activity.steps
        if (any(step.status is None for step in steps)
                or request.get("execution_success") is not all(step.status == "completed" for step in steps)):
            return "Publication unavailable because the execution outcome and step records could not be reconciled."
    return None


async def reviewed_results(upstream, headers, actor, command, snapshot, operations):
    if not snapshot.activity or not snapshot.request or not any(s.status for s in snapshot.activity.steps):
        return ReviewedResults([], {})
    releasable = (snapshot.request.get("job_state") == "succeeded"
                  and snapshot.request.get("execution_status") == "executed")
    rows = await read_artifacts(upstream, headers, actor, command.workspace_id, command.id, command.version)
    results = tool_results(rows, snapshot.activity, command.version, releasable=releasable, operations=operations)
    if publication_blocker(snapshot):
        for item in results.outputs:
            item["publishable"] = False
        # Keep independent read-only history but never combine disputed runs.
        return ReviewedResults(results.outputs, {})
    return results


async def publish_reviewed_result(upstream, headers, actor, command, snapshot, operations):
    request = snapshot.request or {}
    if request.get("job_state") != "succeeded" or request.get("execution_status") != "executed":
        raise HTTPException(409, "Review the completed execution before publishing")
    if reason := publication_blocker(snapshot):
        raise HTTPException(409, reason)
    items = (await reviewed_results(upstream, headers, actor, command, snapshot, operations)).outputs
    item = next((entry for entry in items if entry["id"] == str(command.artifact_id)), None)
    if (not item or not command.confirmed or not snapshot.activity or snapshot.activity.version != command.version
            or item["plan"] != str(command.plan_id) or item["version"] != command.artifact_version
            or item["digest"] != command.digest or not (item["publishable"] or item["receipt"])):
        raise HTTPException(409, "Review the current result before publishing")
    expected = sha256(f"{command.artifact_id}:{command.digest}:{command.artifact_version}".encode()).hexdigest()
    row = await rpc(upstream, headers, "publish_reviewed_tool_result", {
        "p_workspace": str(command.workspace_id), "p_id": str(command.id), "p_version": command.version,
        "p_plan": str(command.plan_id), "p_artifact": str(command.artifact_id),
        "p_artifact_version": command.artifact_version, "p_digest": command.digest, "p_confirmed": True,
    }, dict)
    if (row.get("outcome") not in {"PUBLISHED", "ALREADY_PUBLISHED"} or row.get("receipt_digest") != expected
            or row.get("plan_id") != item["plan"] or row.get("artifact_id") != item["id"]
            or type(row.get("version")) is not int or row["version"] != command.version
            or row.get("digest") != item["digest"]):
        raise HTTPException(409, "Refresh the objective to recover the publication receipt")
    return expected
