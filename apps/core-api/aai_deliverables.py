"""Caller-scoped reads and receipt checks for the durable AAI artifact ledger."""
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
