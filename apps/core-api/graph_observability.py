"""Convert a bounded identity-free graph observation into operator gauges."""
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator

from graph_routing import EXECUTION_LABELS, execution_projection, OBJECTIVE_WAIT_STATES, objective_waits


ROOT_STATES = frozenset({"completed", "partially_completed", "blocked", "failed", "cancelled",
                         "reconciliation_required", "expired", "running", "queued", "ready",
                         "awaiting_authorization", "review_required"})
SYNTHESIS_KEYS = ("limited_final", "missing_history", "citation_gap", "registered_parts", "continuation_pending")
GRAPH_KEYS = frozenset({"window_hours", "roots_total", "sampled", "unavailable", "truncated",
                       "recent_roots", "older_unsettled", "unsettled_total", "sampled_unsettled", "sampled_older",
                       "local_unsettled", "gemini_unsettled", "media_unsettled", "proposals_pending",
                       "media_history_uncertain", "grants_revoked", "reconciliation_required_total",
                       "older_reconciliation_required", "history_unresolved_total", "node_attempt_erased"}
                      | set(SYNTHESIS_KEYS) | {"synthesis_coverage"}
                      | {"root_" + state for state in ROOT_STATES}
                      | {"node_" + state for state in EXECUTION_LABELS}
                      | {"root_wait_" + state for state in OBJECTIVE_WAIT_STATES})


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class NodeObservation(Record):
    state: Literal["ready", "waiting", "blocked", "released", "failed", "cancelled", "skipped", "unavailable", "queued", "running"]
    execution_state: Literal["not_dispatched", "queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required", "history_erased"] | None
    attempt_erased: bool
    auto_authorization_state: Literal["none", "authorized", "revoked"]
    auto_authorized: bool
    ready: bool
    authorization_required: bool
    pending_dependencies: bool
    uncertain_dependencies: bool
    resource_wait: bool
    entitlement_blocked: bool
    uncertain_execution: bool | None
    dependencies_pending: bool | None


class RootObservation(Record):
    limited_final: bool | None = None
    missing_history: bool | None = None
    citation_gap: bool | None = None
    continuation_pending: bool | None = None
    registered_parts: int | None = Field(default=None, ge=0, le=8)
    outcome: str
    nodes: list[NodeObservation] = Field(max_length=15)
    media_history_uncertain: bool
    local_unsettled: int = Field(ge=0, le=1000)
    gemini_unsettled: int = Field(ge=0, le=1000)
    media_unsettled: int = Field(ge=0, le=1000)
    proposals_pending: int = Field(ge=0, le=16)

    @model_validator(mode="after")
    def bounded_outcome(self):
        if self.outcome not in ROOT_STATES:
            raise ValueError("Unknown root outcome")
        return self


class Observation(Record):
    schema_version: Literal["thinkframe.operator-graph-observation.v3", "thinkframe.operator-graph-observation.v4"] = Field(alias="schema")
    window_hours: Literal[24]
    roots_total: int = Field(ge=0, le=2**53 - 1)
    recent_roots: int = Field(ge=0, le=2**53 - 1)
    older_unsettled: int = Field(ge=0, le=2**53 - 1)
    unsettled_total: int = Field(ge=0, le=2**53 - 1)
    reconciliation_required_total: int = Field(ge=0, le=2**53 - 1)
    older_reconciliation_required: int = Field(ge=0, le=2**53 - 1)
    history_unresolved_total: int = Field(ge=0, le=2**53 - 1)
    sampled: int = Field(ge=0, le=16)
    sampled_unsettled: int = Field(ge=0, le=16)
    sampled_older: int = Field(ge=0, le=16)
    unavailable: int = Field(ge=0, le=16)
    truncated: bool
    observations: list[RootObservation] = Field(max_length=16)

    @model_validator(mode="after")
    def coverage(self):
        if (self.sampled != len(self.observations) + self.unavailable
                or self.roots_total != self.recent_roots + self.older_unsettled
                or not self.older_unsettled <= self.unsettled_total <= self.roots_total
                or not self.history_unresolved_total <= self.reconciliation_required_total <= self.unsettled_total
                or not self.older_reconciliation_required <= min(self.older_unsettled, self.reconciliation_required_total)
                or self.reconciliation_required_total - self.older_reconciliation_required > self.recent_roots
                or self.sampled != min(16, self.roots_total)
                or self.sampled_unsettled != min(self.sampled, self.unsettled_total)
                or self.sampled_older != min(self.sampled, self.older_unsettled)
                or self.truncated != (self.roots_total > self.sampled)):
            raise ValueError("Invalid graph observation coverage")
        return self


def graph_gauges(raw):
    if not isinstance(raw, (str, bytes)) or len(raw) > 128 * 1024:
        raise ValueError("Graph observation too large")
    observed = Observation.model_validate_json(raw)
    gauges = dict.fromkeys(GRAPH_KEYS, 0)
    for key in ("window_hours", "roots_total", "recent_roots", "older_unsettled", "unsettled_total",
                "sampled", "sampled_unsettled", "sampled_older", "unavailable",
                "reconciliation_required_total", "older_reconciliation_required", "history_unresolved_total"):
        gauges[key] = getattr(observed, key)
    gauges["truncated"] = int(observed.truncated)
    gauges["synthesis_coverage"] = int(observed.schema_version.endswith(".v4"))
    for root in observed.observations:
        if gauges["synthesis_coverage"]:
            for key in SYNTHESIS_KEYS:
                count = getattr(root, key)
                if count is None:
                    raise ValueError("Incomplete release observation")
                gauges[key] += int(count)
        gauges["root_" + root.outcome] += 1
        gauges["media_history_uncertain"] += int(root.media_history_uncertain)
        for key in ("local_unsettled", "gemini_unsettled", "media_unsettled", "proposals_pending"):
            gauges[key] += getattr(root, key)
        projected = []
        for node in root.nodes:
            facts = node.model_dump(exclude={"resource_wait", "entitlement_blocked", "uncertain_execution", "dependencies_pending"})
            facts["resource_wait_reason"] = "RESOURCE_CAPACITY" if node.resource_wait else None
            facts["entitlement_blocked_reason"] = "WORKSPACE_ENTITLEMENT" if node.entitlement_blocked else None
            facts["blocked_reason"] = ("UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION" if node.uncertain_execution
                                       else "DEPENDENCIES_PENDING" if node.dependencies_pending else None)
            if node.attempt_erased:
                gauges["node_attempt_erased"] += 1
            projection = execution_projection(facts, bound=True)
            projected.append(projection)
            gauges["node_" + projection["execution_status"]] += 1
            gauges["grants_revoked"] += int(node.auto_authorization_state == "revoked")
        for state in objective_waits(root.outcome, projected):
            gauges["root_wait_" + state] += 1
    return gauges
