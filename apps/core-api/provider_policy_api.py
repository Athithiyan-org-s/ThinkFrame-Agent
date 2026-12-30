"""User-scoped provider routing policy, BYOK credentials, and paid execution gate (/v1/providers/*)."""

from __future__ import annotations

import json
from datetime import datetime
import os
from typing import Any
from uuid import UUID, uuid4

import asyncpg
from fastapi import APIRouter, FastAPI, Depends, HTTPException
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field, StrictBool
from provider_budget import reserve
from decimal import Decimal

from admin_control_api import _db_conn, validate_provider_policy
from provider_execution import compatible_destination, credential_prefix, seal_secret, discover_available_models, execute_provider_chat, execute_with_policy_routing, stream_provider_chat


class UserProviderPolicyRequest(BaseModel, extra="forbid"):
    expected_updated_at: datetime | None = None
    default_mode: str = Field(default="free_local", pattern="^(free_local|free_cloud|hybrid|paid_authorized)$")
    paid_enabled: StrictBool = False
    explicit_consent: StrictBool = False
    allow_fallback_to_paid: bool = False
    daily_token_limit: int | None = Field(default=None,strict=True,ge=1,le=1000000000000)
    monthly_token_limit: int | None = Field(default=None,strict=True,ge=1,le=1000000000000)
    daily_spend_limit_usd: Decimal = Field(default=Decimal(0), ge=0, le=10000, decimal_places=4)
    monthly_spend_limit_usd: Decimal = Field(default=Decimal(0), ge=0, le=100000, decimal_places=4)
    allowed_providers: list[str] = Field(default_factory=lambda: ["local_llama_cpp", "gemini_free"])


class UserByokCreateRequest(BaseModel, extra="forbid"):
    destination_revision: str | None = Field(default=None,pattern="^[0-9a-f]{64}$")
    provider_key: str = Field(pattern="^(openai|anthropic|gemini|openrouter|huggingface|compatible)$")
    label: str = Field(min_length=1, max_length=120)
    api_key: str = Field(min_length=8, max_length=512)
    is_paid: bool = False


class AuthorizePaidRequest(BaseModel):
    provider_key: str = Field(min_length=1, max_length=64)
    estimated_cost_usd: float = Field(ge=0.0, le=1000.0)


class ReceiptPage(BaseModel, extra="forbid"):
    before: UUID


class ProviderChatRequest(BaseModel):
    comparison: StrictBool = False
    provider_key: str = Field(default="local_llama_cpp", min_length=1, max_length=64)
    model_id: str = Field(min_length=1, max_length=160)
    workspace_id: UUID
    paid_consent: StrictBool = False
    maximum_cost_usd: Decimal | None = Field(default=None, gt=0, lt=10000)
    request_id: UUID | None = None
    messages: list[dict[str, Any]] = Field(min_length=1)
    max_tokens: int = Field(default=256, ge=1, le=4096)
    temperature: float = Field(default=0.2, ge=0.0, le=2.0)
    stream: bool = False
    custom_base_url: str | None = None
    tools: list[dict[str, Any]] | None = None
    attachments: list[dict[str, str]] | None = None


class RouteChatRequest(BaseModel):
    workspace_id: UUID
    paid_consent: StrictBool = False
    maximum_cost_usd: Decimal | None = Field(default=None, gt=0, lt=10000)
    request_id: UUID | None = None
    preferred_provider: str | None = None
    preferred_model: str | None = None
    messages: list[dict[str, Any]] = Field(min_length=1)
    max_tokens: int = Field(default=256, ge=1, le=4096)
    temperature: float = Field(default=0.2, ge=0.0, le=2.0)
    tools: list[dict[str, Any]] | None = None
    attachments: list[dict[str, str]] | None = None


def install_provider_policy_routes(app: FastAPI, identity) -> None:
    router = APIRouter(prefix="/v1/providers", tags=["providers"], route_class=app.router.route_class)

    @router.get("/policy")
    async def get_user_provider_policy(uid: UUID = Depends(identity)):
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                "select * from private.provider_routing_policies where scope_type = 'user' and scope_id = $1",
                str(uid),
            )
        finally:
            await conn.close()
        policy = dict(row) if row else {"default_mode":"free_local","paid_enabled":False}
        policy["compatible_destination"] = compatible_destination()
        return {"policy":policy}

    @router.put("/policy")
    async def update_user_provider_policy(body: UserProviderPolicyRequest, uid: UUID = Depends(identity)):
        validate_provider_policy(body)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                insert into private.provider_routing_policies
                  (scope_type, scope_id, default_mode, paid_enabled, explicit_consent_at, explicit_consent_by,
                   allow_fallback_to_paid, daily_spend_limit_usd, monthly_spend_limit_usd, allowed_providers, updated_by,daily_token_limit,monthly_token_limit)
                values ('user', $1, $2, $3, case when $3 and $4 then now() else null end, case when $3 and $4 then $5::uuid else null::uuid end,
                        $6, $7, $8, $9, $5::uuid,$11,$12)
                on conflict (scope_type, scope_id)
                do update set
                  default_mode = excluded.default_mode,
                  paid_enabled = excluded.paid_enabled,
                  explicit_consent_at = case when excluded.paid_enabled and $4 then clock_timestamp() else null end,
                  explicit_consent_by = case when excluded.paid_enabled and $4 then $5::uuid else null::uuid end,
                  allow_fallback_to_paid = excluded.allow_fallback_to_paid,
                  daily_spend_limit_usd = excluded.daily_spend_limit_usd,
                  monthly_spend_limit_usd = excluded.monthly_spend_limit_usd,
                  daily_token_limit=case when $13::boolean and private.provider_routing_policies.updated_at=$10::timestamptz then excluded.daily_token_limit else private.provider_routing_policies.daily_token_limit end,
                  monthly_token_limit=case when $14::boolean and private.provider_routing_policies.updated_at=$10::timestamptz then excluded.monthly_token_limit else private.provider_routing_policies.monthly_token_limit end,
                  allowed_providers = excluded.allowed_providers,
                  updated_by = $5::uuid,
                  updated_at = clock_timestamp()
                where not excluded.paid_enabled
                   or private.provider_routing_policies.updated_at = $10::timestamptz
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
                body.expected_updated_at,
                body.daily_token_limit,body.monthly_token_limit,
                "daily_token_limit" in body.model_fields_set,"monthly_token_limit" in body.model_fields_set,
            )
            if not row:
                raise HTTPException(409,"Policy changed. Refresh and review the latest limits and providers.")
        finally:
            await conn.close()
        return {"policy": dict(row)}

    @router.get("/byok")
    async def list_user_byok(uid: UUID = Depends(identity)):
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """
                select id, provider_key, label, secret_last4, is_paid, revoked_at, created_at,
                       case when provider_key='compatible' then starts_with(secret_ciphertext,$2::text) is not true
                            else not starts_with(secret_ciphertext,'v1.') end as requires_reentry
                from private.provider_byok_credentials
                where scope_type = 'user' and owner_user_id = $1 and revoked_at is null
                order by created_at desc
                """,
                uid,credential_prefix("compatible"),
            )
        finally:
            await conn.close()
        return {"credentials": [dict(r) for r in rows]}

    @router.post("/byok")
    async def create_user_byok(body: UserByokCreateRequest, uid: UUID = Depends(identity)):
        if body.provider_key=="compatible":
            target=compatible_destination()
            if not target or target["revision"]!=body.destination_revision:
                raise HTTPException(409,"Review the configured provider destination before saving")
        credential_id = uuid4()
        ciphertext = seal_secret(body.api_key, uid, body.provider_key, credential_id, body.is_paid)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                insert into private.provider_byok_credentials
                  (scope_type, owner_user_id, provider_key, label, secret_ciphertext, secret_last4, is_paid, id)
                values ('user', $1, $2, $3, $4, $5, $6, $7)
                returning id, provider_key, label, secret_last4, is_paid, created_at
                """,
                uid,
                body.provider_key,
                body.label,
                ciphertext,
                body.api_key[-4:],
                body.is_paid,
                credential_id,
            )
        finally:
            await conn.close()
        return {"credential": dict(row)}

    @router.delete("/byok/{credential_id}")
    async def revoke_user_byok(credential_id: UUID, uid: UUID = Depends(identity)):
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
    async def authorize_paid(body: AuthorizePaidRequest, uid: UUID = Depends(identity)):
        await reserve(uid, None, body.provider_key, "", Decimal(str(body.estimated_cost_usd)), None)
        return {"authorized": True, "preview_only": True}

    @router.get("/models")
    async def list_available_models(workspace_id: UUID | None = None, uid: UUID = Depends(identity)):
        if workspace_id is None:
            return {"models": []}
        return {"models": await discover_available_models(uid, workspace_id)}

    @router.get("/usage")
    async def get_user_usage(uid: UUID = Depends(identity)):
        return await usage_page(uid,None)

    @router.post("/usage/page")
    async def older_usage(body:ReceiptPage,uid:UUID=Depends(identity)):
        return await usage_page(uid,body.before)

    async def usage_page(uid,before):
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """
                select r.id,r.provider_key,r.model_id,r.is_paid_execution,r.input_tokens,r.output_tokens,
                       r.estimated_cost_usd,r.created_at,r.request_id,r.reservation_usd,r.reservation_tokens,r.settlement_status,
                       case when exists(select 1 from public.workspace_members m
                           where m.workspace_id=r.workspace_id and m.user_id=$1 and m.status='active')
                            then r.workspace_id end as workspace_id
                from private.provider_usage_receipts r
                where r.user_id = $1 and ($2::uuid is null or (r.created_at,r.id)<(
                    select anchor.created_at,anchor.id from private.provider_usage_receipts anchor
                     where anchor.id=$2 and anchor.user_id=$1))
                order by r.created_at desc,r.id desc
                limit 101
                """,
                uid,before,
            )
        finally:
            await conn.close()
        return {"receipts":[dict(r) for r in rows[:100]],"next":rows[99]["id"] if len(rows)>100 else None}

    @router.post("/chat")
    async def chat_with_provider(body: ProviderChatRequest, uid: UUID = Depends(identity)):
        if body.stream and body.provider_key == "local_llama_cpp":
            if body.custom_base_url or body.tools or body.attachments:
                raise HTTPException(422, "Only local text streaming is supported")
            events = await stream_provider_chat(
                comparison=body.comparison,
                user_id=uid, workspace_id=body.workspace_id, provider_key=body.provider_key,
                model_id=body.model_id, messages=body.messages, max_tokens=body.max_tokens,
                temperature=body.temperature,request_id=body.request_id)
            return StreamingResponse(events, media_type="text/event-stream",
                                     headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
        result = await execute_provider_chat(
            comparison=body.comparison,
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
            paid_consent=body.paid_consent,
            maximum_cost_usd=body.maximum_cost_usd,
            request_id=body.request_id,
        )

        if body.stream:
            return StreamingResponse(iter([f"data: {json.dumps(result)}\n\n", "data: [DONE]\n\n"]),
                                     media_type="text/event-stream")
        return result

    @router.post("/route-chat")
    async def route_chat_with_policy(body: RouteChatRequest, uid: UUID = Depends(identity)):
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
            paid_consent=body.paid_consent,
            maximum_cost_usd=body.maximum_cost_usd,
            request_id=body.request_id,
        )

    app.include_router(router)
