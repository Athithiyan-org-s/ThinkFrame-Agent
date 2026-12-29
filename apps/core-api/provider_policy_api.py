"""User-scoped provider routing policy, BYOK credentials, and paid execution gate (/v1/providers/*)."""

from __future__ import annotations

import base64
import hashlib
import json
import os
from typing import Any
from uuid import UUID

import asyncpg
from fastapi import APIRouter, FastAPI, Header, HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from admin_control_api import _db_conn, _decode_jwt_claims
from provider_execution import discover_available_models, execute_provider_chat, execute_with_policy_routing, stream_provider_chat


def _require_user(authorization: str | None) -> UUID:
    claims = _decode_jwt_claims(authorization)
    try:
        return UUID(str(claims["sub"]))
    except ValueError as exc:
        raise HTTPException(401, "Invalid user subject UUID") from exc


def _seal_secret(raw: str) -> tuple[str, str]:
    key = hashlib.sha256((os.getenv("THINKFRAME_BYOK_MASTER_KEY") or "thinkframe-local-byok-key").encode("utf-8")).digest()
    data = raw.encode("utf-8")
    xored = bytes(b ^ key[i % len(key)] for i, b in enumerate(data))
    return base64.urlsafe_b64encode(xored).decode("ascii"), raw[-4:] if len(raw) >= 4 else "****"


class UserProviderPolicyRequest(BaseModel):
    default_mode: str = Field(default="free_local", pattern="^(free_local|free_cloud|hybrid|paid_authorized)$")
    paid_enabled: bool = False
    explicit_consent: bool = False
    allow_fallback_to_paid: bool = False
    daily_spend_limit_usd: float = Field(default=0.0, ge=0.0, le=10000.0)
    monthly_spend_limit_usd: float = Field(default=0.0, ge=0.0, le=100000.0)
    allowed_providers: list[str] = Field(default_factory=lambda: ["local_llama_cpp", "gemini_free"])


class UserByokCreateRequest(BaseModel):
    provider_key: str = Field(pattern="^(openai|anthropic|gemini|openrouter|huggingface|compatible)$")
    label: str = Field(min_length=1, max_length=120)
    api_key: str = Field(min_length=8, max_length=512)
    is_paid: bool = False


class AuthorizePaidRequest(BaseModel):
    provider_key: str = Field(min_length=1, max_length=64)
    estimated_cost_usd: float = Field(ge=0.0, le=1000.0)


class ProviderChatRequest(BaseModel):
    provider_key: str = Field(default="local_llama_cpp", min_length=1, max_length=64)
    model_id: str = Field(min_length=1, max_length=160)
    workspace_id: UUID | None = None
    messages: list[dict[str, Any]] = Field(min_length=1)
    max_tokens: int = Field(default=256, ge=1, le=4096)
    temperature: float = Field(default=0.2, ge=0.0, le=2.0)
    stream: bool = False
    custom_base_url: str | None = None
    tools: list[dict[str, Any]] | None = None
    attachments: list[dict[str, str]] | None = None


class RouteChatRequest(BaseModel):
    workspace_id: UUID | None = None
    preferred_provider: str | None = None
    preferred_model: str | None = None
    messages: list[dict[str, Any]] = Field(min_length=1)
    max_tokens: int = Field(default=256, ge=1, le=4096)
    temperature: float = Field(default=0.2, ge=0.0, le=2.0)
    tools: list[dict[str, Any]] | None = None
    attachments: list[dict[str, str]] | None = None


def install_provider_policy_routes(app: FastAPI) -> None:
    router = APIRouter(prefix="/v1/providers", tags=["providers"])

    @router.get("/policy")
    async def get_user_provider_policy(authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                "select * from private.provider_routing_policies where scope_type = 'user' and scope_id = $1",
                str(uid),
            )
            if not row:
                row = await conn.fetchrow(
                    "select * from private.provider_routing_policies where scope_type = 'platform' and scope_id = 'global'"
                )
        finally:
            await conn.close()
        return {"policy": dict(row) if row else {"default_mode": "free_local", "paid_enabled": False}}

    @router.put("/policy")
    async def update_user_provider_policy(body: UserProviderPolicyRequest, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        if body.paid_enabled and not body.explicit_consent:
            raise HTTPException(400, "Explicit consent is required before enabling paid providers")
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                insert into private.provider_routing_policies
                  (scope_type, scope_id, default_mode, paid_enabled, explicit_consent_at, explicit_consent_by,
                   allow_fallback_to_paid, daily_spend_limit_usd, monthly_spend_limit_usd, allowed_providers, updated_by)
                values ('user', $1, $2, $3, case when $3 and $4 then now() else null end, case when $3 and $4 then $5::uuid else null::uuid end,
                        $6, $7, $8, $9, $5::uuid)
                on conflict (scope_type, scope_id)
                do update set
                  default_mode = excluded.default_mode,
                  paid_enabled = excluded.paid_enabled,
                  explicit_consent_at = case when excluded.paid_enabled and $4 then coalesce(private.provider_routing_policies.explicit_consent_at, now()) else null end,
                  explicit_consent_by = case when excluded.paid_enabled and $4 then $5::uuid else null::uuid end,
                  allow_fallback_to_paid = excluded.allow_fallback_to_paid,
                  daily_spend_limit_usd = excluded.daily_spend_limit_usd,
                  monthly_spend_limit_usd = excluded.monthly_spend_limit_usd,
                  allowed_providers = excluded.allowed_providers,
                  updated_by = $5::uuid,
                  updated_at = now()
                returning *
                """,
                str(uid),
                body.default_mode,
                body.paid_enabled,
                body.explicit_consent,
                uid,
                body.allow_fallback_to_paid,
                body.daily_spend_limit_usd,
                body.monthly_spend_limit_usd,
                body.allowed_providers,
            )
        finally:
            await conn.close()
        return {"policy": dict(row)}

    @router.get("/byok")
    async def list_user_byok(authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """
                select id, provider_key, label, secret_last4, is_paid, revoked_at, created_at
                from private.provider_byok_credentials
                where scope_type = 'user' and owner_user_id = $1 and revoked_at is null
                order by created_at desc
                """,
                uid,
            )
        finally:
            await conn.close()
        return {"credentials": [dict(r) for r in rows]}

    @router.post("/byok")
    async def create_user_byok(body: UserByokCreateRequest, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        ciphertext, last4 = _seal_secret(body.api_key)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                insert into private.provider_byok_credentials
                  (scope_type, owner_user_id, provider_key, label, secret_ciphertext, secret_last4, is_paid)
                values ('user', $1, $2, $3, $4, $5, $6)
                returning id, provider_key, label, secret_last4, is_paid, created_at
                """,
                uid,
                body.provider_key,
                body.label,
                ciphertext,
                last4,
                body.is_paid,
            )
        finally:
            await conn.close()
        return {"credential": dict(row)}

    @router.delete("/byok/{credential_id}")
    async def revoke_user_byok(credential_id: UUID, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                update private.provider_byok_credentials
                set revoked_at = now()
                where id = $1 and scope_type = 'user' and owner_user_id = $2 and revoked_at is null
                returning id
                """,
                credential_id,
                uid,
            )
            if not row:
                raise HTTPException(404, "Personal BYOK credential not found")
        finally:
            await conn.close()
        return {"revoked": True, "id": str(credential_id)}

    @router.post("/authorize")
    async def authorize_paid(body: AuthorizePaidRequest, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        conn = await _db_conn()
        try:
            result = await conn.fetchval(
                "select public.authorize_paid_provider_execution($1, $2, $3)",
                uid,
                body.provider_key,
                body.estimated_cost_usd,
            )
        finally:
            await conn.close()
        if isinstance(result, str):
            result = json.loads(result)
        return result if isinstance(result, dict) else {"authorized": False, "reason": "Authorization failed"}

    @router.get("/models")
    async def list_available_models(authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        return {"models": await discover_available_models(uid)}

    @router.get("/usage")
    async def get_user_usage(authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """
                select id, provider_key, model_id, is_paid_execution, input_tokens, output_tokens, estimated_cost_usd, created_at
                from private.provider_usage_receipts
                where user_id = $1
                order by created_at desc
                limit 100
                """,
                uid,
            )
        finally:
            await conn.close()
        return {"receipts": [dict(r) for r in rows]}

    @router.post("/chat")
    async def chat_with_provider(body: ProviderChatRequest, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        if body.stream:
            return StreamingResponse(
                stream_provider_chat(
                    user_id=uid,
                    workspace_id=body.workspace_id,
                    provider_key=body.provider_key,
                    model_id=body.model_id,
                    messages=body.messages,
                    max_tokens=body.max_tokens,
                    temperature=body.temperature,
                ),
                media_type="text/event-stream",
            )
        return await execute_provider_chat(
            user_id=uid,
            workspace_id=body.workspace_id,
            provider_key=body.provider_key,
            model_id=body.model_id,
            messages=body.messages,
            max_tokens=body.max_tokens,
            temperature=body.temperature,
            custom_base_url=body.custom_base_url,
            tools=body.tools,
            attachments=body.attachments,
        )

    @router.post("/route-chat")
    async def route_chat_with_policy(body: RouteChatRequest, authorization: str | None = Header(default=None)):
        uid = _require_user(authorization)
        return await execute_with_policy_routing(
            user_id=uid,
            workspace_id=body.workspace_id,
            messages=body.messages,
            preferred_provider=body.preferred_provider,
            preferred_model=body.preferred_model,
            max_tokens=body.max_tokens,
            temperature=body.temperature,
            tools=body.tools,
            attachments=body.attachments,
        )

    app.include_router(router)
