"""Multi-provider AI execution engine: local llama.cpp, free cloud, and explicitly authorized paid BYOK."""

from __future__ import annotations

import base64
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from worker_secret import worker_secret
import json
import os
import time
from typing import Any, AsyncIterator
from uuid import UUID

import httpx
from fastapi import HTTPException

from admin_control_api import _db_conn, _scan_gguf_files
from admin_ssrf import SSRFBlockedError, resolve_and_pin_url


_COST_PER_1K_TOKENS_USD: dict[str, tuple[float, float]] = {
    "local_llama_cpp": (0.0, 0.0),
    "gemini_free": (0.0, 0.0),
    "openai": (0.0015, 0.0060),
    "anthropic": (0.0030, 0.0150),
    "gemini": (0.00035, 0.00105),
    "openrouter": (0.0010, 0.0030),
    "compatible": (0.0010, 0.0030),
}
_PROVIDER_COOLDOWNS: dict[str, float] = {}


def is_provider_in_cooldown(provider_key: str) -> bool:
    until = _PROVIDER_COOLDOWNS.get(provider_key, 0.0)
    if until <= time.monotonic():
        _PROVIDER_COOLDOWNS.pop(provider_key, None)
        return False
    return True


def mark_provider_cooldown(provider_key: str, seconds: float = 30.0) -> None:
    _PROVIDER_COOLDOWNS[provider_key] = time.monotonic() + max(1.0, seconds)


def _cipher() -> AESGCM:
    try:
        value = worker_secret("THINKFRAME_BYOK_MASTER_KEY")
        key = (bytes.fromhex(value) if len(value) == 64 else
               base64.b64decode(value + "=" * (-len(value) % 4), altchars=b"-_", validate=True))
        if len(key) != 32:
            raise ValueError
        return AESGCM(key)
    except ValueError:
        raise HTTPException(503, "BYOK encryption unavailable") from None


def _context(owner: UUID, provider: str, credential: UUID, paid: bool) -> bytes:
    return f"thinkframe:byok:v1:user:{owner}:{provider}:{credential}:{int(paid)}".encode()


def seal_secret(raw: str, owner: UUID, provider: str, credential: UUID, paid: bool) -> str:
    if not raw.isascii() or not raw.isprintable() or raw.strip() != raw:
        raise HTTPException(422, "Invalid provider credential")
    nonce = os.urandom(12)
    sealed = _cipher().encrypt(nonce, raw.encode(), _context(owner, provider, credential, paid))
    return "v1." + base64.urlsafe_b64encode(nonce + sealed).decode()


def unseal_secret(ciphertext: str, owner: UUID, provider: str, credential: UUID, paid: bool) -> str:
    if not ciphertext.startswith("v1."):
        raise HTTPException(409, "Re-enter the provider credential to enable secure storage")
    try:
        data = base64.b64decode(ciphertext[3:], altchars=b"-_", validate=True)
        return _cipher().decrypt(data[:12], data[12:], _context(owner, provider, credential, paid)).decode()
    except (ValueError, InvalidTag):
        raise HTTPException(503, "Provider credential unavailable") from None


def estimate_request_cost_usd(provider_key: str, prompt_chars: int, max_tokens: int) -> float:
    in_rate, out_rate = _COST_PER_1K_TOKENS_USD.get(provider_key, (0.002, 0.006))
    est_in_tokens = max(1, prompt_chars // 4)
    return round((est_in_tokens / 1000.0) * in_rate + (max_tokens / 1000.0) * out_rate, 6)


def compute_actual_cost_usd(provider_key: str, input_tokens: int, output_tokens: int) -> float:
    in_rate, out_rate = _COST_PER_1K_TOKENS_USD.get(provider_key, (0.002, 0.006))
    return round((input_tokens / 1000.0) * in_rate + (output_tokens / 1000.0) * out_rate, 6)


async def _load_user_byok_key(user_id: UUID, provider_key: str) -> tuple[str | None, bool]:
    conn = await _db_conn()
    try:
        row = await conn.fetchrow(
            """
            select id, secret_ciphertext, is_paid
            from private.provider_byok_credentials
            where scope_type = 'user' and owner_user_id = $1
              and provider_key = $2
              and revoked_at is null
            order by created_at desc, id desc
            limit 1
            """,
            user_id,
            provider_key,
        )
    finally:
        await conn.close()
    if not row:
        return None, False
    return unseal_secret(row["secret_ciphertext"], user_id, provider_key, row["id"], row["is_paid"]), bool(row["is_paid"])


async def _authorize_if_paid(user_id: UUID, provider_key: str, is_paid: bool, est_cost: float) -> None:
    if not is_paid and provider_key in {"local_llama_cpp", "gemini_free"}:
        return
    conn = await _db_conn()
    try:
        raw = await conn.fetchval(
            "select public.authorize_paid_provider_execution($1, $2, $3)",
            user_id,
            provider_key,
            est_cost,
        )
    finally:
        await conn.close()
    result = json.loads(raw) if isinstance(raw, str) else (raw or {})
    if not result.get("authorized"):
        raise HTTPException(402, result.get("reason") or "Paid provider execution not authorized")


async def _record_usage_receipt(
    *,
    user_id: UUID,
    workspace_id: UUID | None,
    provider_key: str,
    model_id: str,
    is_paid: bool,
    input_tokens: int,
    output_tokens: int,
) -> float:
    actual_cost = compute_actual_cost_usd(provider_key, input_tokens, output_tokens) if is_paid else 0.0
    conn = await _db_conn()
    try:
        await conn.execute(
            """
            insert into private.provider_usage_receipts
              (user_id, workspace_id, provider_key, model_id, is_paid_execution, input_tokens, output_tokens, estimated_cost_usd)
            values ($1, $2, $3, $4, $5, $6, $7, $8)
            """,
            user_id,
            workspace_id,
            provider_key,
            model_id,
            is_paid,
            input_tokens,
            output_tokens,
            actual_cost,
        )
    finally:
        await conn.close()
    return actual_cost


async def discover_available_models(user_id: UUID) -> list[dict[str, Any]]:
    models: list[dict[str, Any]] = []
    for f in _scan_gguf_files():
        if not f["is_mmproj"]:
            models.append(
                {
                    "provider_key": "local_llama_cpp",
                    "model_id": f["filename"],
                    "tier": "free_local",
                    "capabilities": ["chat", "reasoning", "streaming"],
                    "size_gb": f["size_gb"],
                }
            )
    models.append(
        {
            "provider_key": "gemini_free",
            "model_id": "gemini-2.5-flash",
            "tier": "free_cloud",
            "capabilities": ["chat", "reasoning", "multimodal", "tools"],
        }
    )
    conn = await _db_conn()
    try:
        byok = await conn.fetch(
            "select distinct provider_key, is_paid from private.provider_byok_credentials where scope_type = 'user' and owner_user_id = $1 and revoked_at is null",
            user_id,
        )
    finally:
        await conn.close()

    catalog = {
        "openai": ("gpt-4o-mini", ["chat", "tools", "streaming", "multimodal"]),
        "anthropic": ("claude-3-5-haiku-latest", ["chat", "reasoning", "tools", "streaming"]),
        "gemini": ("gemini-2.5-pro", ["chat", "reasoning", "multimodal", "tools"]),
        "openrouter": ("mistralai/mistral-small-3.1-24b-instruct:free", ["chat", "tools"]),
    }
    for row in byok:
        pk = str(row["provider_key"])
        if pk in catalog:
            mid, caps = catalog[pk]
            models.append(
                {
                    "provider_key": pk,
                    "model_id": mid,
                    "tier": "paid_authorized" if row["is_paid"] else "free_cloud",
                    "capabilities": caps,
                }
            )
    return models


async def execute_provider_chat(
    *,
    user_id: UUID,
    workspace_id: UUID | None,
    provider_key: str,
    model_id: str,
    messages: list[dict[str, Any]],
    max_tokens: int = 256,
    temperature: float = 0.2,
    custom_base_url: str | None = None,
    tools: list[dict[str, Any]] | None = None,
    attachments: list[dict[str, str]] | None = None,
) -> dict[str, Any]:
    if custom_base_url:
        raise HTTPException(400, "Credential destinations cannot be overridden")
    if is_provider_in_cooldown(provider_key):
        raise HTTPException(429, f"Provider {provider_key} is in cooldown")
    prompt_chars = sum(len(str(m.get("content", ""))) for m in messages)

    if provider_key == "local_llama_cpp":
        port = int(os.getenv("LLAMA_SERVER_PORT", "18088"))
        url = f"http://127.0.0.1:{port}/v1/chat/completions"
        async with httpx.AsyncClient(timeout=httpx.Timeout(60.0), trust_env=False) as client:
            resp = await client.post(
                url,
                json={"model": model_id, "messages": messages, "max_tokens": max_tokens, "temperature": temperature},
            )
        if resp.status_code != 200:
            raise HTTPException(502, f"Local llama-server error {resp.status_code}: {resp.text[:300]}")
        data = resp.json()
        text = data["choices"][0]["message"]["content"]
        usage = data.get("usage", {})
        in_tok = int(usage.get("prompt_tokens", max(1, prompt_chars // 4)))
        out_tok = int(usage.get("completion_tokens", max(1, len(text) // 4)))
        await _record_usage_receipt(
            user_id=user_id,
            workspace_id=workspace_id,
            provider_key="local_llama_cpp",
            model_id=model_id,
            is_paid=False,
            input_tokens=in_tok,
            output_tokens=out_tok,
        )
        return {"provider_key": "local_llama_cpp", "model_id": model_id, "content": text, "input_tokens": in_tok, "output_tokens": out_tok, "cost_usd": 0.0}

    api_key, key_is_paid = await _load_user_byok_key(user_id, provider_key)
    if not api_key and provider_key == "gemini_free":
        api_key = os.getenv("GEMINI_FREE_API_KEY", "").strip() or None
    if not api_key:
        raise HTTPException(400, f"No active credential configured for provider: {provider_key}")

    is_paid = key_is_paid or provider_key not in {"local_llama_cpp", "gemini_free"}
    est_cost = estimate_request_cost_usd(provider_key, prompt_chars, max_tokens) if is_paid else 0.0
    await _authorize_if_paid(user_id, provider_key, is_paid, est_cost)

    async with httpx.AsyncClient(timeout=httpx.Timeout(60.0), follow_redirects=False, trust_env=False) as client:
        if provider_key in {"openai", "openrouter", "compatible"}:
            base = {"openrouter": "https://openrouter.ai/api/v1", "openai": "https://api.openai.com/v1",
                    "compatible": os.getenv("THINKFRAME_COMPATIBLE_BASE_URL", "")}[provider_key].rstrip("/")
            if not base.startswith("https://"):
                raise HTTPException(503, "Provider destination unavailable")
            try:
                resolve_and_pin_url(base)
            except SSRFBlockedError as exc:
                raise HTTPException(400, f"Blocked provider URL: {exc}") from exc
            payload: dict[str, Any] = {"model": model_id, "messages": messages, "max_tokens": max_tokens, "temperature": temperature}
            if tools:
                payload["tools"] = tools
            resp = await client.post(
                f"{base}/chat/completions",
                headers={"Authorization": f"Bearer {api_key}"},
                json=payload,
            )
            if resp.status_code == 429:
                mark_provider_cooldown(provider_key)
                raise HTTPException(429, f"Provider rate limited ({provider_key}); retry after cooldown")
            if resp.status_code >= 400:
                raise HTTPException(502, f"Provider {provider_key} error {resp.status_code}")
            data = resp.json()
            msg = data["choices"][0]["message"]
            text = msg.get("content") or ""
            tool_calls = msg.get("tool_calls") or []
            usage = data.get("usage", {})
            in_tok = int(usage.get("prompt_tokens", max(1, prompt_chars // 4)))
            out_tok = int(usage.get("completion_tokens", max(1, len(text) // 4)))
        elif provider_key == "anthropic":
            resp = await client.post(
                "https://api.anthropic.com/v1/messages",
                headers={"x-api-key": api_key, "anthropic-version": "2023-06-01"},
                json={"model": model_id, "messages": messages, "max_tokens": max_tokens, "temperature": temperature},
            )
            if resp.status_code == 429:
                mark_provider_cooldown("anthropic")
                raise HTTPException(429, "Anthropic rate limited; retry after cooldown")
            if resp.status_code >= 400:
                raise HTTPException(502, f"Anthropic error {resp.status_code}")
            data = resp.json()
            text = "".join(b.get("text", "") for b in data.get("content", []) if b.get("type") == "text")
            tool_calls = [b for b in data.get("content", []) if b.get("type") == "tool_use"]
            usage = data.get("usage", {})
            in_tok = int(usage.get("input_tokens", max(1, prompt_chars // 4)))
            out_tok = int(usage.get("output_tokens", max(1, len(text) // 4)))
        elif provider_key in {"gemini_free", "gemini"}:
            contents: list[dict[str, Any]] = []
            for idx, m in enumerate(messages):
                parts: list[dict[str, Any]] = [{"text": str(m.get("content", ""))}]
                if idx == len(messages) - 1 and attachments:
                    for att in attachments:
                        if att.get("mime_type") and att.get("data_base64"):
                            parts.append({"inlineData": {"mimeType": att["mime_type"], "data": att["data_base64"]}})
                contents.append({"role": "user" if m.get("role") != "assistant" else "model", "parts": parts})
            resp = await client.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/{model_id}:generateContent",
                headers={"x-goog-api-key": api_key},
                json={"contents": contents, "generationConfig": {"maxOutputTokens": max_tokens, "temperature": temperature}},
            )
            if resp.status_code == 429:
                mark_provider_cooldown(provider_key)
                raise HTTPException(429, "Gemini rate limited; retry after cooldown")
            if resp.status_code >= 400:
                raise HTTPException(502, f"Gemini error {resp.status_code}")
            data = resp.json()
            parts = data["candidates"][0]["content"]["parts"]
            text = "".join(p.get("text", "") for p in parts)
            tool_calls = [p["functionCall"] for p in parts if "functionCall" in p]
            meta = data.get("usageMetadata", {})
            in_tok = int(meta.get("promptTokenCount", max(1, prompt_chars // 4)))
            out_tok = int(meta.get("candidatesTokenCount", max(1, len(text) // 4)))
        else:
            raise HTTPException(400, f"Unsupported provider: {provider_key}")

    actual_cost = await _record_usage_receipt(
        user_id=user_id,
        workspace_id=workspace_id,
        provider_key=provider_key,
        model_id=model_id,
        is_paid=is_paid,
        input_tokens=in_tok,
        output_tokens=out_tok,
    )
    return {
        "provider_key": provider_key,
        "model_id": model_id,
        "content": text,
        "tool_calls": tool_calls,
        "input_tokens": in_tok,
        "output_tokens": out_tok,
        "cost_usd": actual_cost,
    }


async def execute_with_policy_routing(
    *,
    user_id: UUID,
    workspace_id: UUID | None,
    messages: list[dict[str, Any]],
    preferred_provider: str | None = None,
    preferred_model: str | None = None,
    max_tokens: int = 256,
    temperature: float = 0.2,
    tools: list[dict[str, Any]] | None = None,
    attachments: list[dict[str, str]] | None = None,
) -> dict[str, Any]:
    if preferred_provider and preferred_provider != "local_llama_cpp" and not preferred_model:
        raise HTTPException(422, "Select an explicit provider model")
    return await execute_provider_chat(
        user_id=user_id, workspace_id=workspace_id, messages=messages,
        provider_key=preferred_provider or "local_llama_cpp", model_id=preferred_model or "local",
        max_tokens=max_tokens, temperature=temperature, tools=tools, attachments=attachments,
    )


async def stream_provider_chat(
    *,
    user_id: UUID,
    workspace_id: UUID | None,
    provider_key: str,
    model_id: str,
    messages: list[dict[str, str]],
    max_tokens: int = 256,
    temperature: float = 0.2,
) -> AsyncIterator[str]:
    result = await execute_provider_chat(
        user_id=user_id,
        workspace_id=workspace_id,
        provider_key=provider_key,
        model_id=model_id,
        messages=messages,
        max_tokens=max_tokens,
        temperature=temperature,
    )
    yield f"data: {json.dumps(result)}\n\n"
    yield "data: [DONE]\n\n"


class PolicyRoutedTextGateway:
    """TextGateway implementation backed by policy-routed free/local and optional paid providers."""

    async def execute(self, request) -> Any:
        from provider_contracts import ExecutionResponse, Finish, TokenUsage

        messages = [{"role": m.role, "content": m.content} for m in request.messages]
        result = await execute_with_policy_routing(
            user_id=request.user_id,
            workspace_id=request.workspace_id,
            messages=messages,
            preferred_provider=request.model.provider_id,
            preferred_model=request.model.model_id,
            max_tokens=request.max_output_tokens,
        )
        in_tok = result.get("input_tokens")
        out_tok = result.get("output_tokens")
        total = (in_tok + out_tok) if (in_tok is not None and out_tok is not None) else None
        cost_status = "zero_reported" if float(result.get("cost_usd", 0.0)) == 0.0 else "unknown"
        return ExecutionResponse(
            text=str(result.get("content", "")),
            finish=Finish(
                reason="stop",
                usage=TokenUsage(input_tokens=in_tok, output_tokens=out_tok, total_tokens=total, cost_status=cost_status),
            ),
        )
