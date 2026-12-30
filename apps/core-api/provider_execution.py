"""Multi-provider AI execution engine: local llama.cpp, free cloud, and explicitly authorized paid BYOK."""

from __future__ import annotations

import asyncio
import base64
import hashlib
from urllib.parse import urlsplit
from execution_json import decode_execution_json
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

from admin_control_api import _db_conn, local_endpoint
from admin_ssrf import resolve_and_pin_url


import re
from decimal import Decimal
from provider_budget import (discovery_limits, local_provider_available, require_local_provider,
                             reserve, settle, tariff, read_tariffs, provider_admission, require_paid_release)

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


_COMPATIBLE_BASE = os.getenv("THINKFRAME_COMPATIBLE_BASE_URL","").rstrip("/")


def compatible_destination():
    # Show only the origin. Bind the full operator-configured route without disclosing its path.
    base = _COMPATIBLE_BASE
    if not re.fullmatch(r"https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:/[A-Za-z0-9._~-]+)*",base):
        return None
    parsed = urlsplit(base)
    try:
        if parsed.port==0 or any(segment in (".","..") for segment in parsed.path.split("/")):
            return None
    except ValueError:
        return None
    return {"origin":"https://"+parsed.netloc,"revision":hashlib.sha256(base.encode()).hexdigest()}


def credential_prefix(provider:str):
    if provider!="compatible":
        return "v1."
    target=compatible_destination()
    return "v2."+target["revision"]+"." if target else None


def _context(owner: UUID, provider: str, credential: UUID, paid: bool) -> bytes:
    context = f"thinkframe:byok:v1:user:{owner}:{provider}:{credential}:{int(paid)}"
    if provider=="compatible":
        context += ":" + (credential_prefix(provider) or "unavailable")
    return context.encode()


def seal_secret(raw: str, owner: UUID, provider: str, credential: UUID, paid: bool) -> str:
    if not raw.isascii() or not raw.isprintable() or raw.strip() != raw:
        raise HTTPException(422, "Invalid provider credential")
    prefix = credential_prefix(provider)
    if not prefix:
        raise HTTPException(409,"Provider destination unavailable")
    nonce = os.urandom(12)
    sealed = _cipher().encrypt(nonce, raw.encode(), _context(owner, provider, credential, paid))
    return prefix + base64.urlsafe_b64encode(nonce + sealed).decode()


def unseal_secret(ciphertext: str, owner: UUID, provider: str, credential: UUID, paid: bool) -> str:
    prefix = credential_prefix(provider)
    if not prefix or not ciphertext.startswith(prefix):
        raise HTTPException(409, "Re-enter the provider credential to enable secure storage")
    try:
        data = base64.b64decode(ciphertext[len(prefix):], altchars=b"-_", validate=True)
        return _cipher().decrypt(data[:12], data[12:], _context(owner, provider, credential, paid)).decode()
    except (ValueError, InvalidTag):
        raise HTTPException(503, "Provider credential unavailable") from None


async def _load_user_byok_key(user_id: UUID, provider_key: str) -> tuple[str | None, UUID | None]:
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
    if not row or not row["is_paid"]:
        return None, None
    return unseal_secret(row["secret_ciphertext"], user_id, provider_key, row["id"], row["is_paid"]), row["id"]


async def _record_local_usage(*, user_id:UUID, workspace_id:UUID, model_id:str,
                              input_tokens:int, output_tokens:int, request_id:UUID | None) -> UUID:
    conn = await _db_conn()
    try:
        receipt = await conn.fetchval("""
            insert into private.provider_usage_receipts
              (user_id,workspace_id,organization_id,provider_key,model_id,is_paid_execution,
               input_tokens,output_tokens,estimated_cost_usd,request_id)
            select $1,w.id,w.organization_id,'local_llama_cpp',$3,false,$4,$5,0,$6
              from public.workspaces w where w.id=$2
            on conflict (user_id,request_id) do nothing returning id
        """, user_id,workspace_id,model_id,input_tokens,output_tokens,request_id)
        if not receipt:
            raise HTTPException(409, "Local usage receipt unconfirmed")
        return receipt
    finally:
        await conn.close()


async def discover_available_models(user_id: UUID, workspace_id: UUID | None = None) -> list[dict[str, Any]]:
    conn = await _db_conn()
    try:
        async with conn.transaction():
            await conn.execute("set local time zone 'UTC'")
            try:
                org = await provider_admission(conn, user_id, workspace_id)
            except HTTPException as exc:
                if exc.status_code == 503:
                    return []
                raise
            local = await local_endpoint(conn,user_id) if await local_provider_available(conn,user_id,workspace_id) else None
            byok = await conn.fetch(
                "select distinct on (provider_key) provider_key, is_paid, case when provider_key='compatible' then starts_with(secret_ciphertext,$2::text) else starts_with(secret_ciphertext,'v1.') end as sealed "
                "from private.provider_byok_credentials where scope_type = 'user' and owner_user_id = $1 and revoked_at is null "
                "order by provider_key,created_at desc,id desc",
                user_id,credential_prefix("compatible"),
            )
            limits = await discovery_limits(conn, user_id, workspace_id, org,
                [r["provider_key"] for r in byok if r["is_paid"] and r["sealed"]])
    finally:
        await conn.close()

    models = []
    if local:
        try:
            async with httpx.AsyncClient(timeout=2, trust_env=False) as client:
                response = await client.get(f"http://127.0.0.1:{local.port}/health",headers=local.headers)
                if response.status_code == 200:
                    models.append({"provider_key": "local_llama_cpp", "model_id": local.model_id, "display_name":local.display_name,
                                   "tier": "free_local", "capabilities": ["chat"]})
        except (httpx.HTTPError, ValueError):
            pass
    try:
        catalog = read_tariffs()
    except HTTPException:
        return models
    for row in byok:
        pk = row["provider_key"]
        if pk not in limits:
            continue
        for model in catalog.get(pk,{}):
            try:
                price = tariff(pk,model,catalog)
            except HTTPException:
                continue
            maximum = price.cost(price.max_input_tokens, price.max_output_tokens)
            if 0 < maximum < 10000 and limits[pk].allows(maximum,price.max_input_tokens+price.max_output_tokens):
                models.append({"provider_key": pk, "model_id": model, "tier": "paid_authorized",
                               "capabilities": ["chat"], "maximum_cost_usd": float(maximum),
                               "max_output_tokens": price.max_output_tokens})
    return models


async def _paid_target(url):
    try:
        parsed = urlsplit(url)
        if (parsed.query or parsed.fragment or parsed.username is not None or parsed.password is not None
                or parsed.scheme!="https" or not url.isascii() or any(ord(c)<=32 for c in url)
                or "\\" in url or parsed.port==0):
            raise ValueError
        async with asyncio.timeout(5):
            return await asyncio.to_thread(resolve_and_pin_url,url)
    except (ValueError,TimeoutError,OSError):
        raise HTTPException(503,"Provider destination unavailable") from None


async def _paid_response(client, target, provider, headers, payload):
    # Connect to the reviewed address, preserving the authenticated TLS name.
    literal = f"[{target.pinned_ip}]" if ":" in target.pinned_ip else target.pinned_ip
    host = f"[{target.hostname}]" if ":" in target.hostname else target.hostname
    if target.port!=443:
        host += f":{target.port}"
    url = f"https://{literal}:{target.port}{target.path_and_query}"
    try:
        async with asyncio.timeout(60), client.stream(
            "POST",url,headers={**headers,"Host":host,"Accept-Encoding":"identity"},
            extensions={"sni_hostname":target.hostname},json=payload
        ) as response:
            if response.status_code==429:
                mark_provider_cooldown(provider)
                raise HTTPException(429,"Provider rate limited. Review the retained reservation.")
            if (response.status_code!=200 or response.headers.get("content-encoding","identity").lower()!="identity"
                    or response.headers.get("content-type","").split(";")[0].strip().lower()!="application/json"):
                raise ValueError
            data=bytearray()
            async for chunk in response.aiter_raw():
                if len(data)+len(chunk)>524288:
                    raise ValueError
                data.extend(chunk)
            result=decode_execution_json(data)
            if not isinstance(result,dict):
                raise ValueError
            return result
    except (ValueError,TypeError,TimeoutError,httpx.HTTPError,OSError):
        raise HTTPException(502,"Provider response unconfirmed. Review the retained reservation.") from None


async def _current_local(user_id, workspace_id, model_id, expected=None, *, comparison=False):
    conn = await _db_conn()
    try:
        endpoint = await require_local_provider(conn, user_id, workspace_id, model_id,comparison=comparison)
        if expected is not None and endpoint != expected:
            raise HTTPException(409, "Local publication changed")
        return endpoint
    finally:
        await conn.close()


async def _local_response(local, payload):
    url = f"http://127.0.0.1:{local.port}/v1/chat/completions"
    try:
        async with asyncio.timeout(60), httpx.AsyncClient(timeout=60, trust_env=False) as client:
            async with client.stream("POST", url, headers={**local.headers,"Accept-Encoding":"identity"},
                                     json=payload) as response:
                if (response.status_code != 200 or response.headers.get("content-encoding","identity") != "identity"
                        or response.headers.get("content-type","").split(";")[0].strip().lower() != "application/json"):
                    raise ValueError
                raw=bytearray()
                async for chunk in response.aiter_raw():
                    if len(raw)+len(chunk)>524288:
                        raise ValueError
                    raw.extend(chunk)
        data=decode_execution_json(raw)
        choice, = data["choices"]
        message=choice["message"]
        finish=choice["finish_reason"]
        if (finish not in ("stop","length") or message["role"]!="assistant"
                or message.get("tool_calls") or message.get("function_call") or message.get("refusal")
                or "error" in data or (local.catalog_id and data["model"]!=local.alias)):
            raise ValueError
        text=message["content"]
        incoming=data["usage"]["prompt_tokens"]
        outgoing=data["usage"]["completion_tokens"]
        if (not isinstance(text,str) or not text.strip() or len(text.encode())>131072
                or any(type(v) is not int or not 0<=v<=100000000 for v in (incoming,outgoing))):
            raise ValueError
        if not 1<=outgoing<=payload["max_tokens"] or data["usage"]["total_tokens"]!=incoming+outgoing:
            raise ValueError
        return text,incoming,outgoing,finish
    except (ValueError,TypeError,KeyError,IndexError,TimeoutError,httpx.HTTPError):
        raise HTTPException(502,"Local response unavailable") from None


def _bound_local_messages(messages):
    if (not 1 <= len(messages) <= 64 or not any(m["role"]=="user" and m["content"].strip() for m in messages)
            or sum(len(m["content"].encode("utf-8")) for m in messages)>8192):
        raise HTTPException(422,"Local conversation exceeds limits or lacks a user message")


async def execute_provider_chat(
    *,
    comparison: bool = False,
    user_id: UUID,
    workspace_id: UUID | None,
    provider_key: str,
    model_id: str | None,
    messages: list[dict[str, Any]],
    max_tokens: int = 256,
    temperature: float = 0.2,
    custom_base_url: str | None = None,
    tools: list[dict[str, Any]] | None = None,
    attachments: list[dict[str, str]] | None = None,
    paid_consent: bool = False,
    maximum_cost_usd: Decimal | None = None,
    request_id: UUID | None = None,
) -> dict[str, Any]:
    if custom_base_url:
        raise HTTPException(400, "Credential destinations cannot be overridden")
    if is_provider_in_cooldown(provider_key):
        raise HTTPException(429, f"Provider {provider_key} is in cooldown")
    if provider_key == "gemini_free":
        raise HTTPException(403, "Use the verified free Gemini workflow")
    if provider_key not in {"local_llama_cpp", "anthropic", "openai", "openrouter", "compatible", "gemini"}:
        raise HTTPException(400, "Unsupported provider")
    if attachments and provider_key != "gemini" or tools and provider_key not in {"openai", "openrouter", "compatible"}:
        raise HTTPException(422, "Unsupported provider input")
    if tools and any(tool.get("type") != "function" for tool in tools):
        raise HTTPException(422, "Only function definitions are allowed")
    if any(not isinstance(m.get("content"), str) or set(m) != {"role", "content"}
           or m.get("role") not in ("user", "assistant", "system") for m in messages):
        raise HTTPException(422, "Expected text messages")

    if provider_key == "local_llama_cpp":
        _bound_local_messages(messages)
        local = await _current_local(user_id, workspace_id, model_id,comparison=comparison)
        model_id = local.model_id
        text,in_tok,out_tok,finish = await _local_response(local, {
            "model":local.alias,"messages":messages,"max_tokens":max_tokens,"temperature":temperature})
        receipt = await _record_local_usage(
            user_id=user_id,
            workspace_id=workspace_id,
            request_id=request_id,
            model_id=model_id,
            input_tokens=in_tok,
            output_tokens=out_tok,
        )
        await _current_local(user_id, workspace_id, model_id, local,comparison=comparison)
        return {"finish_reason":finish,"receipt_id":str(receipt), "provider_key": "local_llama_cpp", "model_id": model_id, "content": text, "input_tokens": in_tok, "output_tokens": out_tok, "cost_usd": 0.0}

    if workspace_id is None:
        raise HTTPException(403, "Paid execution requires a workspace")
    if paid_consent is not True or request_id is None:
        raise HTTPException(403, "Explicit paid consent and a unique request ID are required")
    if not model_id or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._:/-]{0,159}", model_id) or ".." in model_id:
        raise HTTPException(422, "Invalid model")
    api_key, credential_id = await _load_user_byok_key(user_id, provider_key)
    if not api_key or not credential_id:
        raise HTTPException(403, "Active paid personal credential required")
    price = tariff(provider_key, model_id)
    # Reserve the entire model ceiling. Reject oversized user-controlled
    # input before any provider call, including function schemas and inline data.
    encoded = json.dumps([messages, tools, attachments], ensure_ascii=False, separators=(",", ":")).encode()
    if len(encoded) > price.max_input_tokens:
        raise HTTPException(422, "Provider input exceeds conservative byte allowance")
    if max_tokens > price.max_output_tokens:
        raise HTTPException(422, "Output exceeds model limit")
    ceiling = price.cost(price.max_input_tokens, price.max_output_tokens)
    if maximum_cost_usd is None or ceiling > maximum_cost_usd:
        raise HTTPException(409, "Confirm the current maximum cost before dispatch")

    if provider_key in {"openai", "openrouter", "compatible"}:
        base = {"openrouter": "https://openrouter.ai/api/v1", "openai": "https://api.openai.com/v1",
                "compatible": _COMPATIBLE_BASE}[provider_key].rstrip("/")
        target = await _paid_target(f"{base}/chat/completions")
        headers = {"Authorization":f"Bearer {api_key}"}
        payload = {"model":model_id,"messages":messages,"max_tokens":max_tokens,"temperature":temperature}
        if tools:
            payload["tools"] = tools
    elif provider_key == "anthropic":
        target = await _paid_target("https://api.anthropic.com/v1/messages")
        headers = {"x-api-key":api_key,"anthropic-version":"2023-06-01"}
        payload = {"model":model_id,"messages":messages,"max_tokens":max_tokens,"temperature":temperature}
    else:
        contents = []
        for idx, message in enumerate(messages):
            parts = [{"text":message["content"]}]
            if idx == len(messages)-1 and attachments:
                for attachment in attachments:
                    if not attachment.get("mime_type") or not attachment.get("data_base64"):
                        raise HTTPException(422,"Attachment data and media type required")
                    parts.append({"inlineData":{"mimeType":attachment["mime_type"],"data":attachment["data_base64"]}})
            contents.append({"role":"model" if message["role"]=="assistant" else "user","parts":parts})
        target = await _paid_target(f"https://generativelanguage.googleapis.com/v1beta/models/{model_id}:generateContent")
        headers = {"x-goog-api-key":api_key}
        payload = {"contents":contents,"generationConfig":{"maxOutputTokens":max_tokens,"temperature":temperature}}

    async with httpx.AsyncClient(timeout=60,follow_redirects=False,trust_env=False) as client:
        receipt = await reserve(user_id,workspace_id,provider_key,model_id,ceiling,request_id,credential_id=credential_id,expected_price=price,comparison=comparison)
        data = await _paid_response(client,target,provider_key,headers,payload)

    # A blocked answer may still incur usage. Account for a valid report
    # independently of whether a response can be released to the caller.
    usage = data.get("usageMetadata" if provider_key=="gemini" else "usage")
    if not isinstance(usage,dict):
        raise HTTPException(502,"Usage unavailable, reservation retained")
    if provider_key=="gemini":
        in_tok,total = usage.get("promptTokenCount"),usage.get("totalTokenCount")
        out_tok = total-in_tok if type(total) is int and type(in_tok) is int else None
    elif provider_key=="anthropic":
        in_tok,out_tok = usage.get("input_tokens"),usage.get("output_tokens")
    else:
        in_tok,out_tok = usage.get("prompt_tokens"),usage.get("completion_tokens")
    actual_cost = await settle(receipt,price,in_tok,out_tok)
    await require_paid_release(user_id, workspace_id, provider_key, credential_id, receipt,comparison=comparison)
    try:
        if provider_key=="gemini":
            candidate, = data["candidates"]
            finish = {"STOP":"stop","MAX_TOKENS":"length"}[candidate["finishReason"]]
            parts = candidate["content"]["parts"]
            text = "".join(p.get("text","") for p in parts if not p.get("thought"))
            tool_calls = [p["functionCall"] for p in parts if "functionCall" in p and not p.get("thought")]
        elif provider_key=="anthropic":
            finish = {"end_turn":"stop","stop_sequence":"stop","max_tokens":"length",
                      "tool_use":"tool_calls"}[data["stop_reason"]]
            text = "".join(p["text"] for p in data["content"] if p["type"]=="text")
            tool_calls = [p for p in data["content"] if p["type"]=="tool_use"]
        else:
            choice, = data["choices"]
            finish = choice["finish_reason"]
            message = choice["message"]
            if message.get("refusal") or message.get("function_call"):
                raise ValueError
            text = message.get("content") or ""
            tool_calls = message.get("tool_calls") or []
        if (finish not in ("stop","length","tool_calls") or bool(tool_calls)!=(finish=="tool_calls")
                or not isinstance(text,str) or not isinstance(tool_calls,list)
                or any(not isinstance(t,dict) for t in tool_calls)
                or (tool_calls and not tools) or (not text.strip() and not tool_calls)):
            raise ValueError
    except (ValueError,TypeError,AttributeError,KeyError,IndexError):
        raise HTTPException(502,"No usable answer. Usage was recorded.") from None
    return {
        "finish_reason": finish,
        "receipt_id": str(receipt),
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
    paid_consent: bool = False,
    maximum_cost_usd: Decimal | None = None,
    request_id: UUID | None = None,
) -> dict[str, Any]:
    if preferred_provider and preferred_provider != "local_llama_cpp" and not preferred_model:
        raise HTTPException(422, "Select an explicit provider model")
    return await execute_provider_chat(
        user_id=user_id, workspace_id=workspace_id, messages=messages,
        provider_key=preferred_provider or "local_llama_cpp", model_id=preferred_model,
        max_tokens=max_tokens, temperature=temperature, tools=tools, attachments=attachments,
        paid_consent=paid_consent, request_id=request_id,
        maximum_cost_usd=maximum_cost_usd,
    )


async def stream_provider_chat(
    *,
    comparison: bool = False,
    user_id: UUID,
    workspace_id: UUID | None,
    provider_key: str,
    model_id: str,
    messages: list[dict[str, str]],
    max_tokens: int = 256,
    temperature: float = 0.2,
    request_id: UUID | None = None,
) -> AsyncIterator[str]:
    if provider_key != "local_llama_cpp" or is_provider_in_cooldown(provider_key):
        raise HTTPException(403, "Local stream unavailable")
    if not workspace_id or not messages or any(
        set(m) != {"content", "role"} or not isinstance(m["content"], str)
        or m["role"] not in ("user", "assistant", "system") for m in messages
    ):
        raise HTTPException(422, "Invalid local conversation")
    _bound_local_messages(messages)
    local = await _current_local(user_id, workspace_id, model_id,comparison=comparison)
    return _local_events(user_id, workspace_id, local.model_id, messages, max_tokens, temperature,local,request_id,comparison)


async def _local_events(user_id, workspace_id, model_id, messages, max_tokens, temperature,local,request_id,comparison) -> AsyncIterator[str]:
    url = f"http://127.0.0.1:{local.port}/v1/chat/completions"
    payload = {"model": local.alias, "messages": messages, "max_tokens": max_tokens,
               "temperature": temperature, "stream": True, "stream_options": {"include_usage": True}}
    from local_token_stream import completion_frames
    terminal = None
    checked = 0.0
    try:
        async with asyncio.timeout(65), httpx.AsyncClient(timeout=60, trust_env=False) as client:
            async with client.stream("POST", url, json=payload,headers={**local.headers,"Accept-Encoding":"identity"}) as response:
                if (response.status_code!=200 or response.headers.get("content-encoding","identity")!="identity"
                        or response.headers.get("content-type","").split(";")[0].strip().lower()!="text/event-stream"):
                    raise ValueError
                async for item in completion_frames(response, local.alias if local.catalog_id else None,
                                                    max_tokens, max_frames=8192, max_bytes=4*1024*1024,
                                                    max_text=131072):
                    if isinstance(item,str):
                        if not checked or time.monotonic()-checked>=2:
                            await _current_local(user_id,workspace_id,model_id,local,comparison=comparison)
                            checked=time.monotonic()
                        yield "data: " + json.dumps({"delta": item}, ensure_ascii=False) + "\n\n"
                    else:
                        terminal=item
        if terminal is None:
            raise ValueError
        _,finish,incoming,outgoing=terminal
        receipt = await _record_local_usage(user_id=user_id,workspace_id=workspace_id,model_id=model_id,
                                            request_id=request_id,input_tokens=incoming,output_tokens=outgoing)
        await _current_local(user_id,workspace_id,model_id,local,comparison=comparison)
        yield "data: " + json.dumps({"provider_key":"local_llama_cpp","model_id":model_id,"finish_reason":finish,"receipt_id":str(receipt),"output_tokens": outgoing, "input_tokens": incoming, "cost_usd": 0}) + "\n\n"
        yield "data: [DONE]\n\n"
    except (httpx.HTTPError, HTTPException, TimeoutError, ValueError, TypeError, AttributeError, IndexError, KeyError):
        yield 'data: {"error":"Local generation interrupted"}\n\n'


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
                reason=result["finish_reason"],
                usage=TokenUsage(input_tokens=in_tok, output_tokens=out_tok, total_tokens=total, cost_status=cost_status),
            ),
        )
