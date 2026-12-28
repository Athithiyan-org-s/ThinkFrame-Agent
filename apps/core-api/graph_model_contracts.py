"""Worker-facing exact graph grants; decoding never creates execution authority.

Only read_graph_model_authorization may provide this contract to a worker.
PostgreSQL checks its active lease, graph revision, receipts, authorization and
revocation before returning it. A null result identifies a legacy operation,
never a revoked or missing authorization for an operation already bound to one.
"""
from datetime import UTC, datetime
from hashlib import sha256
import json
from typing import Annotated, Literal
from uuid import UUID

from explicit_consent import ExplicitConsent
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, model_validator

from local_inference import LocalChatRequest, PromptMeasurement, build_prompt_measurement
from provider_contracts import ExecutionRequest
from provider_runtime import prepare_gemini_payload

Digest = Annotated[str, Field(pattern=r"^[a-f0-9]{64}$")]


class GraphModelAuthorization(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    schema_version: Literal["thinkframe.graph-model-authorization.v1"] = Field(alias="schema")
    request_id: UUID
    root_id: UUID
    workspace_id: UUID
    actor_id: UUID
    node: str = Field(pattern=r"^[a-z][a-z0-9_-]{0,15}$")
    graph_digest: Digest
    definition_digest: Digest
    review_digest: Digest
    grant_digest: Digest
    expires_at: datetime

    @model_validator(mode="after")
    def scoped_identity(self):
        if self.request_id == self.root_id or self.expires_at.utcoffset() is None:
            raise ValueError("Invalid graph model scope")
        return self

    def require_scope(self, request_id: UUID, workspace_id: UUID, actor_id: UUID) -> None:
        if ((self.request_id, self.workspace_id, self.actor_id)
                != (request_id, workspace_id, actor_id)
                or self.expires_at <= datetime.now(UTC)):
            raise ValueError("Graph model authorization is unavailable")


class LocalGraphAuthorization(GraphModelAuthorization):
    action: Literal["local"]
    request: LocalChatRequest = Field(repr=False)
    prompt_measurement: PromptMeasurement = Field(repr=False)
    prior_output_digests: list[Digest] | None = Field(default=None, min_length=1, max_length=7)

    @model_validator(mode="after")
    def exact_prompt(self):
        measurement = self.prompt_measurement
        if (self.request.workspace_id != self.workspace_id
                or len(self.request.messages) != 1 or self.request.messages[0].role != "user"
                or len(self.request.messages[0].content.encode("utf-8")) > 2000
                or measurement.route.mode != "registered"
                or build_prompt_measurement(measurement.route, measurement.profile,
                                            self.request, measurement.input_tokens) != measurement):
            raise ValueError("Invalid exact local graph request")
        payload = json.loads(self.request.messages[0].content)
        if not isinstance(payload, dict):
            raise ValueError("Invalid graph payload")
        if "prior_parts" in payload or self.prior_output_digests is not None:
            parts = payload.get("prior_parts")
            if (not isinstance(parts, list) or not 1 <= len(parts) <= 7
                    or any(not isinstance(part, str) or not part.strip() for part in parts)
                    or [sha256(part.encode("utf-8")).hexdigest() for part in parts] != self.prior_output_digests):
                raise ValueError("Prior synthesis releases changed")
        return self


class GeminiGraphAuthorization(GraphModelAuthorization):
    action: Literal["gemini"]
    context_transfer_consent: ExplicitConsent
    inference_consent: ExplicitConsent
    model_id: str = Field(pattern=r"^models/[a-zA-Z0-9._-]+$", max_length=200)
    account_id: UUID
    credential_id: UUID
    credential_binding: Digest
    provider_url: str = Field(max_length=400)
    provider_body: dict[str, object] = Field(repr=False)
    payload_digest: Digest
    token_ceiling: int = Field(ge=2, le=1000000)

    @model_validator(mode="after")
    def exact_payload(self):
        serialized = json.dumps(self.provider_body, sort_keys=True, separators=(",", ":"),
                                ensure_ascii=False, allow_nan=False).encode("utf-8")
        if (len(serialized) > 16 * 1024
                or self.provider_url != "https://generativelanguage.googleapis.com/v1beta/"
                    + self.model_id + ":streamGenerateContent?alt=sse"
                or sha256(serialized).hexdigest() != self.payload_digest):
            raise ValueError("Invalid exact Gemini graph request")
        return self

    def require_request(self, request: ExecutionRequest, token_ceiling: int) -> None:
        self.require_scope(request.request_id, request.workspace_id, request.user_id)
        credential = request.credential
        payload = prepare_gemini_payload(request.model.model_id, request.messages, request.max_output_tokens)
        if (request.model.provider_id != "gemini" or credential is None
                or credential.provider_id != "gemini"
                or (credential.account_id, credential.credential_id) != (self.account_id, self.credential_id)
                or request.model.model_id != self.model_id or token_ceiling != self.token_ceiling
                or payload.url != self.provider_url or payload.body != self.provider_body
                or payload.payload_digest != self.payload_digest):
            raise ValueError("Gemini graph request changed")


_AUTHORIZATION = TypeAdapter(
    Annotated[LocalGraphAuthorization | GeminiGraphAuthorization, Field(discriminator="action")] | None)


def read_graph_model_contract(raw: str | bytes) -> LocalGraphAuthorization | GeminiGraphAuthorization | None:
    # WorkerRPC returns bounded raw JSON bytes. Preserve those exact bytes for
    # Pydantic's JSON decoder; do not treat them as a Python-mode UUID payload.
    if (not isinstance(raw, (str, bytes))
            or len(raw.encode("utf-8") if isinstance(raw, str) else raw) > 32 * 1024):
        raise ValueError("Invalid graph model authorization response")
    return _AUTHORIZATION.validate_json(raw)
