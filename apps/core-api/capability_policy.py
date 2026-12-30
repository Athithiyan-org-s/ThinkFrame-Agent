"""Validate authoritative discovery restrictions without granting execution."""
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from workspace_entitlements import Features


class DiscoveryPolicy(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    schema_version: Literal["thinkframe.execution-discovery-policy.v1"] = Field(alias="schema")
    state: Literal["unmanaged", "active", "renewal_due", "suspended", "cancelled", "expired"]
    revision: int | None = Field(ge=1, le=2147483647)
    features: Features
    execution_granted: Literal[False]
    scope: Literal["additional_workspace_restrictions"]


JOB_KINDS = {"chat_response", "comparison", "agent_run", "team_run", "knowledge_ingest",
             "workflow_run", "local_chat", "gemini_chat", "local_speech", "neural_media", "model_training"}
POLICY_REASONS = {"WORKSPACE_SUBSCRIPTION_INACTIVE", "WORKSPACE_EXECUTION_RESTRICTED"}


def capacity_policy(report, workspace: UUID, actor: UUID):
    if (not isinstance(report, dict) or report.get("workspace_id") != str(workspace)
            or report.get("actor_id") != str(actor)):
        raise ValueError("Compute discovery scope changed")
    policy = DiscoveryPolicy.model_validate(report.get("execution_policy"))
    if (policy.state == "unmanaged") != (policy.revision is None):
        raise ValueError("Workspace restriction revision changed")
    denied = report.get("denied")
    listeners = report.get("listeners")
    if (not isinstance(denied, list) or len(denied) > len(JOB_KINDS)
            or any(not isinstance(kind, str) or kind not in JOB_KINDS for kind in denied)
            or len(set(denied)) != len(denied)
            or not isinstance(listeners, list) or len(listeners) > 64):
        raise ValueError("Invalid bounded compute discovery")
    for listener in listeners:
        if (not isinstance(listener, dict) or not isinstance(listener.get("route"), dict)
                or type(listener.get("available")) is not bool
                or type(listener.get("policy_allowed")) is not bool
                or listener.get("policy_allowed") and listener.get("policy_reason") is not None
                or not listener.get("policy_allowed") and listener.get("policy_reason") not in POLICY_REASONS):
            raise ValueError("Invalid independent listener policy")
    return report


def restriction_reason(capacity, *features):
    policy = capacity["execution_policy"]
    if any(name not in Features.model_fields for name in features):
        raise ValueError("Unknown capability requirement")
    if policy["state"] not in ("unmanaged", "active", "renewal_due"):
        return "Workspace execution subscription is " + policy["state"]
    if any(policy["features"][name] is not True for name in features):
        return "Workspace execution policy restricts this capability"
    return None
