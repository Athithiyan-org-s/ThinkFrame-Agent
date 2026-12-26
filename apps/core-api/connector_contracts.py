"""Shared presentation contracts for concrete connector state; no broker or provider imports."""
from typing import Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool


ConnectorId = Literal["github", "orcid", "crossref", "datacite", "gemini"]
CONNECTORS = ("github", "orcid", "crossref", "datacite", "gemini")


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)


class RegistryCommand(Record):
    workspace_id: UUID
    connector_id: ConnectorId | None = None
    offset: int = Field(default=0, strict=True, ge=0, le=30000)


class Connection(Record):
    state: Literal["disconnected", "connected", "reauthorization_required", "pending_authorization",
                   "pending_verification", "credential_verified", "verification_expired", "public_lookup"]
    revision: int = Field(strict=True, ge=0, le=2147483647)
    credential_revision: int | None = Field(ge=0, le=2147483647)
    identity_label: str | None = Field(max_length=200)
    credential_stored: StrictBool
    credential_kind: Literal["oauth_token", "api_key", "none"]
    granted_scopes: list[str] = Field(max_length=1)
    rotation_pending: StrictBool
    verification_expires_at: AwareDatetime | None
    verification_outcome: Literal["verified", "credential_rejected", "model_unavailable", "rate_limited", "provider_unavailable"] | None


class Health(Record):
    status: Literal["unobserved", "observed_success", "credential_rejected", "rate_limited", "review_required", "unavailable", "unverified_report"]
    observed_at: AwareDatetime | None
    last_success_at: AwareDatetime | None
    last_outcome: Literal["success", "verified", "credential_rejected", "rate_limited", "provider_unavailable",
                          "invalid_response", "unknown_failure", "review_credential", "review_cost", "requested", "returned", "rejected"] | None
    evidence_source: Literal["server_profile_observation", "server_public_works_observation", "provider_health_ledger", "caller_activity_journal", "none"]
    freshness_window_seconds: int = Field(strict=True, ge=1, le=300)
    observation_within_window: StrictBool


class Synchronization(Record):
    supported: StrictBool
    enabled: StrictBool
    credential_revision: int | None = Field(ge=0, le=2147483647)
    next_due_at: AwareDatetime | None
    lease_until: AwareDatetime | None
    failures: int = Field(strict=True, ge=0, le=3)


class ConnectorPolicy(Record):
    strict_free_required: StrictBool
    context_transfer_consent_required: StrictBool
    execution_authorized: Literal[False]
    new_exact_authorization_required: Literal[True]
    models_with_current_route_evidence: list[str] = Field(max_length=16)
    credential_verification_authorizes_inference: Literal[False] | None = None
    workspace_feature_allowed: StrictBool | None = None


class SnapshotEntry(Record):
    id: ConnectorId
    connection: Connection
    health: Health
    synchronization: Synchronization
    policy: ConnectorPolicy
    execution_authorized: Literal[False]


class Activity(Record):
    id: UUID
    connector_id: ConnectorId
    event: str = Field(min_length=1, max_length=80, pattern=r"^[a-z_]+$")
    created_at: AwareDatetime
    evidence_source: Literal["server_connection_audit", "server_profile_observation", "server_public_works_observation",
                             "models_list_verification", "caller_activity_journal"]
    connection_revision: int | None = Field(ge=0, le=2147483647)
    credential_revision: int | None = Field(ge=0, le=2147483647)
    outcome: str | None = Field(max_length=40, pattern=r"^[a-z_]+$")
    lease_id: UUID | None
    agent: Literal["answer", "analyze", "compose", "outline", "critique"] | None
    execution_authorized: Literal[False]


class RegistrySnapshot(Record):
    schema_name: Literal["thinkframe.connectors.v1"] = Field(alias="schema")
    workspace_id: UUID
    actor_id: UUID
    observed_at: AwareDatetime
    entries: list[SnapshotEntry] = Field(min_length=1, max_length=5)
    history: list[Activity] = Field(max_length=50)
    history_complete: StrictBool
    history_retention: Literal["server_audit_and_bounded_caller_journal"]
    remote_probe_performed: Literal[False]
    execution_authorized: Literal[False]


class Capability(Record):
    id: str = Field(min_length=1, max_length=80, pattern=r"^[a-z_]+$")
    label: str = Field(min_length=1, max_length=100)
    boundary: str = Field(min_length=1, max_length=320)
    operator_enabled: StrictBool
    automatic: StrictBool
    external_effect: Literal[False]


class ManagementAction(Record):
    operation: str = Field(min_length=1, max_length=40, pattern=r"^[a-z_]+$")
    method: Literal["GET", "POST", "PUT", "DELETE"]
    path: str = Field(min_length=1, max_length=200, pattern=r"^/v1/[a-zA-Z0-9/{}_-]+$")
    revision_required: StrictBool
    credential_revision_required: StrictBool
    explicit_consent_required: StrictBool
    remote_request: StrictBool
    operator_enabled: StrictBool


class ConnectorDefinition(Record):
    name: Literal["GitHub", "ORCID", "Crossref", "DataCite", "Gemini"]
    authorization: Literal["public_profile_oauth", "authenticate_only_oauth", "anonymous_exact_doi", "user_owned_api_key"]
    credential_refresh: Literal["explicit_same_account_reauthorization", "not_applicable_token_discarded",
                               "not_applicable_anonymous", "explicit_api_key_replacement"]
    credential_scope: str = Field(min_length=1, max_length=320)
    capabilities: list[Capability] = Field(min_length=1, max_length=5)
    management_actions: list[ManagementAction] = Field(max_length=8)
    operator_enabled: StrictBool
    operator_configuration_verified: Literal[False]
    runtime_availability_asserted: Literal[False]


class ConnectorEntry(SnapshotEntry):
    definition: ConnectorDefinition


class ConnectorRegistry(RegistrySnapshot):
    entries: list[ConnectorEntry] = Field(min_length=1, max_length=5)


