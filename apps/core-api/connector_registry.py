"""Concrete supported connectors, caller-owned state and bounded activity.

Reading this registry never contacts a provider, reads a credential value,
reserves resources or grants execution. Configuration, observed health and
independent Gemini route evidence remain separate facts.
"""
import asyncio
import os
from uuid import UUID

import httpx
from fastapi import HTTPException
from fastapi.responses import JSONResponse

from connector_contracts import (CONNECTORS, Capability, ConnectorDefinition, ConnectorEntry, ConnectorId,
                                 ConnectorRegistry, ManagementAction, RegistryCommand, RegistrySnapshot)
from knowledge_context import authorize_workspace
from offline_api import Bearer, rpc


def _capability(identifier, label, boundary, enabled, *, automatic=False):
    return Capability(id=identifier, label=label, boundary=boundary, operator_enabled=enabled,
                      automatic=automatic, external_effect=False)


def _action(operation, path, enabled, *, method="POST", revision=True, credential_revision=False,
            consent=False, remote=False):
    return ManagementAction(operation=operation, method=method, path=path, revision_required=revision,
                            credential_revision_required=credential_revision, explicit_consent_required=consent,
                            remote_request=remote, operator_enabled=enabled)


def definition(identifier: ConnectorId, workspace: UUID) -> ConnectorDefinition:
    if identifier == "github":
        enabled = os.getenv("THINKFRAME_GITHUB_PROFILE_ENABLED") == "true"
        sync = enabled and os.getenv("THINKFRAME_GITHUB_SYNC_ENABLED") == "true"
        path = "/v1/github-profile"
        return ConnectorDefinition(
            name="GitHub", authorization="public_profile_oauth", credential_refresh="explicit_same_account_reauthorization",
            credential_scope="The existing OAuth App requests no additional scopes. Only the account's public profile is read with its stored token; public repository metadata uses anonymous requests.",
            operator_enabled=enabled, operator_configuration_verified=False, runtime_availability_asserted=False,
            capabilities=[
                _capability("public_profile", "Public profile", "A revision-bound request reads login and public repository count; no private repositories or write access.", enabled),
                _capability("public_repositories", "Public repositories", "At most five owned public repository metadata records; an agent requires its own exact snapshot and role grant.", enabled),
                _capability("profile_synchronization", "Profile synchronization", "Explicit owner opt-in, current credential, 45-second fenced lease, bounded hourly reads and stop after three failures.", sync, automatic=True),
                _capability("signed_public_push_hint", "Signed public push hints", "Authenticated, time-bounded, replay-protected public push hints can wake only already opted-in profile reads.", sync, automatic=True),
            ], management_actions=[
                _action("status", path, True, revision=False), _action("start", path, enabled, remote=True),
                _action("reauthorize", path, enabled, credential_revision=True, consent=True, remote=True),
                _action("sync", path, enabled, remote=True), _action("repositories", path, enabled, remote=True),
                _action("enable_sync", path, sync), _action("disable_sync", path, True), _action("disconnect", path, True),
            ],
        )
    if identifier == "orcid":
        enabled = os.getenv("THINKFRAME_ORCID_ENABLED") == "true"
        path = "/v1/orcid-profile"
        return ConnectorDefinition(
            name="ORCID", authorization="authenticate_only_oauth", credential_refresh="not_applicable_token_discarded",
            credential_scope="Only /authenticate is requested. The OAuth token is discarded after binding the public researcher iD; it never grants workspace access.",
            operator_enabled=enabled, operator_configuration_verified=False, runtime_availability_asserted=False,
            capabilities=[
                _capability("researcher_attribution", "Researcher attribution", "A one-use actor/workspace-bound callback links a public researcher identifier; no private works or token retention.", enabled),
                _capability("public_doi_works", "Public DOI works", "Manual anonymous pages return at most ten DOI records, with signed one-use snapshot-bound continuation and no automatic synchronization.", enabled),
            ], management_actions=[_action("status", path, True, revision=False), _action("start", path, enabled, remote=True),
                                   _action("works", path, enabled, remote=True), _action("disconnect", path, True)],
        )
    if identifier in ("crossref", "datacite"):
        prefix = "THINKFRAME_CROSSREF" if identifier == "crossref" else "THINKFRAME_DATACITE"
        enabled = os.getenv(prefix + "_ENABLED") == "true" and os.getenv(prefix + "_WORKSPACE") == str(workspace)
        return ConnectorDefinition(
            name="Crossref" if identifier == "crossref" else "DataCite", authorization="anonymous_exact_doi",
            credential_refresh="not_applicable_anonymous",
            credential_scope="Anonymous fixed-origin public DOI lookup. No OAuth token or provider credential is created or inherited.",
            operator_enabled=enabled, operator_configuration_verified=False, runtime_availability_asserted=False,
            capabilities=[_capability("public_doi_record", "Public DOI record",
                "A supported answer/analyze agent receives one explicitly consented DOI lookup through the existing local context-chat contract. Responses and invocation activity are bounded.", enabled)],
            management_actions=[],
        )
    enabled = os.getenv("PYTHON_GEMINI_BYOK_ENABLED") == "true"
    inference = (enabled and os.getenv("THINKFRAME_GEMINI_CHAT_ENABLED") == "true"
                 and os.getenv("PYTHON_GEMINI_LIVE_EXECUTION_ENABLED") == "true"
                 and os.getenv("PYTHON_VAULT_RUNTIME_ENABLED") == "true"
                 and os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED") != "true")
    path = f"/v1/workspaces/{workspace}/gemini-connection"
    return ConnectorDefinition(
        name="Gemini", authorization="user_owned_api_key", credential_refresh="explicit_api_key_replacement",
        credential_scope="The caller owns the encrypted API key within this workspace. Credential verification, token counting, exact inference consent, strict-free evidence, quotas and usage remain independent.",
        operator_enabled=enabled, operator_configuration_verified=False, runtime_availability_asserted=False,
        capabilities=[
            _capability("credential_verification", "Credential verification", "A short revision-bound claim verifies model-list access; this establishes neither free-tier eligibility nor inference consent.", enabled),
            _capability("request_token_count", "Exact supported request token count", "The governed worker uses official countTokens for supported text shapes after independent context-transfer consent; the count does not authorize inference.", inference),
            _capability("strict_free_text_inference", "Governed text inference", "An exact request needs explicit transfer/inference consent, current independently verified strict-free evidence, quota/root-budget admission and a fenced worker.", inference),
        ], management_actions=[
            _action("status", path, True, method="GET", revision=False), _action("save", path, enabled, method="PUT"),
            _action("verify", path, enabled, remote=True), _action("disconnect", path, True, method="DELETE"),
        ],
    )


def install_connector_routes(app, credentials, authenticated_user, client):
    @app.post("/v1/connectors", response_model=ConnectorRegistry)
    async def connectors(body: RegistryCommand, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                snapshot = await rpc(upstream, headers, "read_connector_registry", {
                    "p_workspace": str(body.workspace_id), "p_connector": body.connector_id, "p_offset": body.offset,
                }, RegistrySnapshot)
                expected = [body.connector_id] if body.connector_id else list(CONNECTORS)
                if ((snapshot.workspace_id, snapshot.actor_id) != (body.workspace_id, actor)
                        or [entry.id for entry in snapshot.entries] != expected
                        or any(body.connector_id is not None and event.connector_id != body.connector_id for event in snapshot.history)):
                    raise HTTPException(502, "Connector registry scope changed")
                entries = []
                for entry in snapshot.entries:
                    if (entry.id in ("orcid", "crossref", "datacite") and entry.connection.credential_stored
                            or entry.id != "gemini" and entry.policy.strict_free_required
                            or entry.id != "github" and entry.synchronization.supported
                            or entry.id == "github" and entry.connection.granted_scopes
                            or entry.id == "orcid" and entry.connection.granted_scopes not in ([], ["/authenticate"])):
                        raise HTTPException(502, "Connector permission boundary changed")
                    entries.append(ConnectorEntry(**entry.model_dump(), definition=definition(entry.id, body.workspace_id)))
                view = ConnectorRegistry(**{**snapshot.model_dump(), "entries": entries})
                return JSONResponse(view.model_dump(mode="json", by_alias=True), headers={"Cache-Control": "no-store"})
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Connector registry unavailable") from None
