"""Bounded operator-provisioned local model adapter; never a hosted-provider fallback."""
import asyncio
import json
import os
from hashlib import sha256
from pathlib import Path
from typing import Literal
from uuid import UUID

import httpx
from pydantic import BaseModel, ConfigDict, Field, model_validator
from execution_json import decode_execution_json
from local_registry import ModelRoute, active_route, read_residency_record, wire_model
from provider_contracts import Message

ORIGIN = "http://127.0.0.1:8040"
MODEL = "thinkframe-local"


class LocalChatRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    messages: list[Message] = Field(min_length=1, max_length=16)
    max_output_tokens: int = Field(strict=True, ge=1, le=512, default=256)


class LocalChatResult(BaseModel):
    model_config = ConfigDict(extra="forbid")
    model: Literal["thinkframe-local"] = MODEL
    text: str = Field(min_length=1, max_length=32768, repr=False)
    finish_reason: Literal["stop", "length"]
    prompt_tokens: int = Field(ge=0, le=4096)
    completion_tokens: int = Field(ge=1, le=512)
    cost_status: Literal["local_no_provider_charge"] = "local_no_provider_charge"


class ContextProfile(BaseModel):
    """Local runtime facts, not catalog estimates or a caller-selected limit."""
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    engine: Literal["llama.cpp", "transformers"]
    advertised: int = Field(ge=128, le=2147483647)
    configured: int = Field(ge=128, le=4096)
    loaded: int = Field(ge=128, le=2147483647)
    effective: int = Field(ge=128, le=4096)
    slots: int = Field(ge=1, le=2)

    @model_validator(mode="after")
    def limits(self):
        if (self.effective != min(self.advertised, self.configured, self.loaded)
                or self.engine == "transformers" and self.slots != 1):
            raise ValueError("Invalid loaded context")
        return self


class PromptMeasurement(BaseModel):
    """Exact, non-generative token count bound to one immutable local route."""

    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    route: ModelRoute
    profile: ContextProfile
    prompt_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    route_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    profile_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    input_tokens: int = Field(ge=1, le=4096)
    output_reserved: int = Field(ge=1, le=512)
    context_limit: int = Field(ge=128, le=4096)
    remaining_tokens: int = Field(ge=0, le=4096)

    @model_validator(mode="after")
    def envelope(self):
        if (self.context_limit != self.profile.effective
                or self.input_tokens + self.output_reserved > self.context_limit
                or self.remaining_tokens != self.context_limit - self.input_tokens - self.output_reserved):
            raise ValueError("Invalid exact prompt envelope")
        return self


def _digest(value):
    return sha256(json.dumps(value, sort_keys=True, separators=(",", ":"),
                             ensure_ascii=False).encode("utf-8")).hexdigest()


def build_prompt_measurement(route, profile, request, input_tokens):
    route_data = route.model_dump(mode="json")
    profile_data = profile.model_dump(mode="json")
    payload = completion_payload(route.alias, request)
    return PromptMeasurement(
        route=route, profile=profile,
        prompt_digest=_digest({"route": route_data, "profile": profile_data, "payload": payload}),
        route_digest=_digest(route_data), profile_digest=_digest(profile_data),
        input_tokens=input_tokens, output_reserved=request.max_output_tokens,
        context_limit=profile.effective,
        remaining_tokens=profile.effective-input_tokens-request.max_output_tokens,
    )


class LocalUnavailable(Exception):
    pass


def enabled():
    return os.getenv("THINKFRAME_LOCAL_INFERENCE_ENABLED") == "true"


def model_token():
    # Read at most one bounded secret; never return this value to a caller.
    try:
        with Path(os.environ["THINKFRAME_LOCAL_MODEL_TOKEN_FILE"]).open("rb") as stream:
            raw=stream.read(259)
        if len(raw)>258:
            raise ValueError
        key=raw.decode("ascii").strip()
        if not 32<=len(key)<=256 or any(not c.isalnum() and c not in "-_" for c in key):
            raise ValueError
        return key
    except (OSError,KeyError,ValueError):
        raise LocalUnavailable("LOCAL_CONFIGURATION_UNAVAILABLE") from None


async def listener_json(client, method, path, key, payload=None):
    """Fixed loopback endpoint, bounded response and no redirected credentials."""
    async with client.stream(method, path, headers={
        "Authorization":"Bearer "+key,"Accept-Encoding":"identity",
    }, json=payload) as response:
        if (response.status_code!=200 or "content-range" in response.headers
                or response.headers.get("content-encoding","identity")!="identity"):
            raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
        raw=bytearray()
        async for chunk in response.aiter_raw():
            if len(raw)+len(chunk)>65536:
                raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
            raw.extend(chunk)
    value=decode_execution_json(raw)
    if not isinstance(value,dict):
        raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
    return value


async def require_listener_profile(client, alias, key):
    """Read actual loaded runtime capacity; even legacy aliases must report it."""
    engine=os.getenv("THINKFRAME_LOCAL_ENGINE")
    async with asyncio.timeout(5):
        health=await listener_json(client,"GET","/health",key)
        if health.get("status")!="ok":
            raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
        if engine is None:
            # Legacy installations may omit the engine. Identify it from the
            # authenticated local health response, never from a caller's request.
            engine="transformers" if "model" in health and "context" in health else "llama.cpp"
        if engine=="llama.cpp":
            data=await listener_json(client,"GET","/v1/models",key)
            entries=data.get("data")
            if not isinstance(entries,list) or len(entries)!=1 or entries[0].get("id")!=alias:
                raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
            props=await listener_json(client,"GET","/props",key)
            if props.get("is_sleeping") is True:
                raise LocalUnavailable("LOCAL_CONTEXT_UNAVAILABLE")
            advertised=entries[0].get("meta",{}).get("n_ctx_train")
            loaded=props.get("default_generation_settings",{}).get("n_ctx")
            slots=props.get("total_slots")
            configured=4096  # explicit per-slot ceiling in the pinned entrypoint
        elif engine=="transformers":
            if health.get("model")!=alias:
                raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
            expected_device = os.getenv("THINKFRAME_LOCAL_DEVICE")
            if (expected_device in {"cuda", "cpu"} and "device" in health
                    and health["device"] != expected_device):
                raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
            advertised=health.get("advertised_context")
            configured=health.get("configured_context")
            loaded=health.get("loaded_context")
            slots=1
        else:
            raise LocalUnavailable("LOCAL_PROFILE_UNAVAILABLE")
        if any(type(x) is not int for x in (advertised,configured,loaded,slots)):
            raise LocalUnavailable("LOCAL_CONTEXT_UNAVAILABLE")
        profile=ContextProfile(engine=engine,advertised=advertised,configured=configured,
            loaded=loaded,effective=min(advertised,configured,loaded),slots=slots)
        if engine=="transformers" and health.get("context")!=profile.effective:
            raise LocalUnavailable("LOCAL_CONTEXT_UNAVAILABLE")
        return profile


async def require_listener(client, alias, key):
    return (await require_listener_profile(client,alias,key)).effective


def require_vision_route(route, alias):
    if (route.mode != "registered" or route.engine != "llama.cpp" or alias != route.alias
            or not os.getenv("THINKFRAME_GGUF_POOL")
            or route.artifact_digest not in os.getenv("THINKFRAME_VISION_MODELS", "").split(",")):
        raise LocalUnavailable("LOCAL_VISION_UNAVAILABLE")
    path = Path("/run/thinkframe/residency/current.json")
    state = read_residency_record(path)
    pin = os.getenv("THINKFRAME_VISION_PROJECTOR")
    if (not pin or state.get("phase") != "ready" or state.get("digest") != route.artifact_digest
            or (state.get("capacity") or {}).get("projector") != pin):
        raise LocalUnavailable("LOCAL_PROJECTOR_CHANGED")


def completion_payload(alias, request, *, stream=False):
    payload={"model":alias,"messages":[m.model_dump() for m in request.messages],
             "max_tokens":request.max_output_tokens,"stream":stream,"n":1,"cache_prompt":False}
    image = getattr(request, "image", None)
    if image:
        route = active_route(request.workspace_id, request.max_output_tokens)
        require_vision_route(route,alias)
        last = payload["messages"][-1]
        last["content"] = [{"type": "text", "text": last["content"]},
                           {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + image}}]
    if stream:
        payload["stream_options"]={"include_usage":True}
    return payload


async def check_resident_capacity(route, profile, optimizer=None):
    """Check the operator-pinned listener. No caller-provided model or URL."""
    if route.mode != "registered":
        return
    if profile.engine != route.engine:
        raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
    from compute_optimizer import get_compute_optimizer
    preview = optimizer is not None
    optimizer = optimizer or await get_compute_optimizer()
    hardware = await optimizer.discover_hardware()
    cpu = hardware.cpu
    if (not cpu.available or not cpu.logical_cores
            or (cpu.available_ram_bytes or 0) < 128 * 1024**2):
        raise LocalUnavailable("LOCAL_CAPACITY_UNAVAILABLE")
    if route.device == "cuda":
        gpu = hardware.gpu
        if gpu.available:
            if gpu.device_id != route.device_identity or (gpu.free_vram_bytes or 0) < 64 * 1024**2:
                raise LocalUnavailable("LOCAL_GPU_UNAVAILABLE")
        elif preview and route.engine != "transformers" and not os.getenv("THINKFRAME_GGUF_POOL"):
            # The Transformers adapter checks its own pinned CUDA device at
            # token measurement and again under its exclusive generation slot.
            raise LocalUnavailable("LOCAL_GPU_UNKNOWN")
        # A previously pinned llama.cpp deployment can still use its fixed
        # preallocated slots when Core is isolated from the NVIDIA driver.


async def reserve_input(client, alias, key, request, profile):
    # The pinned llama-server and the Transformers adapter count the exact
    # chat template without inference. Never send an over-capacity generation.
    value=await listener_json(client,"POST","/v1/chat/completions/input_tokens",key,
                              completion_payload(alias,request))
    count=value.get("input_tokens")
    if profile.engine == "transformers" or os.getenv("THINKFRAME_GGUF_POOL"):
        current = active_route(request.workspace_id, request.max_output_tokens)
        if current.mode == "registered" and current.device == "cuda":
            if (value.get("capacity_checked") is not True
                    or value.get("device_identity") != current.device_identity):
                raise LocalUnavailable("LOCAL_GPU_UNKNOWN")
    if (value.get("object")!="response.input_tokens" or type(count) is not int
            or count<1 or count+request.max_output_tokens>profile.effective):
        raise LocalUnavailable("LOCAL_CONTEXT_EXCEEDED")
    return count


class LocalInference:
    def __init__(self):
        slots = os.getenv("THINKFRAME_LOCAL_INFERENCE_SLOTS", "1")
        self.capacity = asyncio.Semaphore(2 if slots == "2" else 1)

    async def health(self) -> Literal["disabled","ready","unavailable"]:
        if not enabled():
            return "disabled"
        return "ready" if await self.listener_context() else "unavailable"

    async def listener_profile(self, alias=None):
        if not enabled():
            return None
        try:
            alias=alias or wire_model()
            key=model_token()
            async with asyncio.timeout(6),httpx.AsyncClient(
                base_url=ORIGIN,trust_env=False,follow_redirects=False,timeout=3) as client:
                return await require_listener_profile(client,alias,key)
        except (LocalUnavailable,TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError,AttributeError,RecursionError):
            return None

    async def listener_context(self) -> int | None:
        profile=await self.listener_profile()
        return profile.effective if profile else None

    async def measure_prompt(self, request, route, profile):
        """Count the final serialized messages with the loaded runtime tokenizer."""
        if not enabled() or active_route(request.workspace_id,request.max_output_tokens)!=route:
            raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
        key=model_token()
        try:
            async with asyncio.timeout(8),httpx.AsyncClient(
                base_url=ORIGIN,trust_env=False,follow_redirects=False,timeout=4) as client:
                observed=await require_listener_profile(client,route.alias,key)
                if observed!=profile:
                    raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
                count=await reserve_input(client,route.alias,key,request,profile)
                if (active_route(request.workspace_id,request.max_output_tokens)!=route
                        or await require_listener_profile(client,route.alias,key)!=profile):
                    raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
                return build_prompt_measurement(route,profile,request,count)
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError,AttributeError,RecursionError):
            raise LocalUnavailable("LOCAL_CONTEXT_UNAVAILABLE") from None

    async def measure_input(self, request, route, profile):
        return (await self.measure_prompt(request,route,profile)).input_tokens
    async def planning_context(self, request):
        try:
            route=active_route(request.workspace_id,request.max_output_tokens)
        except (ValueError,OSError,KeyError,RecursionError):
            raise LocalUnavailable("LOCAL_MODEL_RESTRICTED") from None
        profile=await self.listener_profile(route.alias)
        if profile is None:
            raise LocalUnavailable("LOCAL_CONTEXT_UNAVAILABLE")
        return route,profile

    async def execute(self, request: LocalChatRequest, *, expected_route: ModelRoute | None = None,
                      expected_profile: ContextProfile | None = None,
                      expected_measurement: PromptMeasurement | None = None, reauthorize=None):
        if not enabled():
            raise LocalUnavailable("LOCAL_DISABLED")
        if sum(len(m.content.encode("utf-8")) for m in request.messages) > 8192:
            raise LocalUnavailable("LOCAL_CONTEXT_EXCEEDED")
        if not any(m.role == "user" for m in request.messages):
            raise LocalUnavailable("LOCAL_INVALID_REQUEST")
        try:
            route = active_route(request.workspace_id,request.max_output_tokens)
            if expected_route is not None and route != expected_route:
                raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
            alias = route.alias
        except (ValueError, OSError, KeyError, RecursionError):
            raise LocalUnavailable("LOCAL_MODEL_RESTRICTED") from None
        # Operator-provisioned secret, not a provider API key or user input.
        key=model_token()
        try:
            async with asyncio.timeout(60), self.capacity, httpx.AsyncClient(
                base_url=ORIGIN, trust_env=False, follow_redirects=False,
                timeout=httpx.Timeout(60, connect=2)) as client:
                profile=await require_listener_profile(client,alias,key)
                if expected_profile is not None and profile!=expected_profile:
                    raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
                context=profile.effective
                if reauthorize is not None:
                    await reauthorize()
                await check_resident_capacity(route, profile)
                reserved=await reserve_input(client,alias,key,request,profile)
                observed_measurement=build_prompt_measurement(route,profile,request,reserved)
                if expected_measurement is not None and observed_measurement!=expected_measurement:
                    raise LocalUnavailable("LOCAL_PROMPT_CHANGED")
                if reauthorize is not None:
                    await reauthorize()
                if (active_route(request.workspace_id,request.max_output_tokens)!=route
                        or await require_listener_profile(client,alias,key)!=profile):
                    raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
                async def read_completion():
                    async with client.stream("POST", "/v1/chat/completions", headers={
                        "Authorization": "Bearer " + key, "Accept-Encoding": "identity",
                    }, json=completion_payload(alias,request)) as response:
                        if (response.status_code != 200 or "content-range" in response.headers
                                or response.headers.get("content-encoding", "identity") != "identity"):
                            raise LocalUnavailable("LOCAL_MODEL_UNAVAILABLE")
                        raw = bytearray()
                        async for chunk in response.aiter_raw():
                            if len(raw) + len(chunk) > 256 * 1024:
                                raise LocalUnavailable("LOCAL_RESPONSE_LIMIT")
                            raw.extend(chunk)
                    return raw

                if reauthorize is None:
                    raw = await read_completion()
                else:
                    # The local listener may send nothing until generation is
                    # complete. Keep the worker fence live even during silence.
                    pending = asyncio.create_task(read_completion())
                    try:
                        while not pending.done():
                            done, _ = await asyncio.wait({pending}, timeout=5)
                            if not done:
                                await reauthorize()
                        raw = pending.result()
                        await reauthorize()
                    finally:
                        # Join the HTTP reader before giving up the capacity
                        # slot. Socket closure is not proof of GPU release.
                        if not pending.done():
                            pending.cancel()
                        await asyncio.gather(pending, return_exceptions=True)
                value = decode_execution_json(raw)
                choices = value["choices"]
                usage = value["usage"]
                if ("error" in value or value.get("model") != alias
                        or not isinstance(choices, list) or len(choices) != 1):
                    raise ValueError
                choice = choices[0]
                index = choice.get("index", 0)
                if type(index) is not int or index != 0:
                    raise ValueError
                message = choice["message"]
                if message.get("role") != "assistant" or message.get("tool_calls") or message.get("function_call"):
                    raise ValueError
                if type(usage["completion_tokens"]) is not int or not 1 <= usage["completion_tokens"] <= request.max_output_tokens:
                    raise ValueError
                if (type(usage["prompt_tokens"]) is not int or usage["prompt_tokens"]!=reserved
                        or usage["prompt_tokens"]+request.max_output_tokens>context):
                    raise ValueError
                total = usage["prompt_tokens"] + usage["completion_tokens"]
                if "total_tokens" in usage and (type(usage["total_tokens"]) is not int or usage["total_tokens"] != total):
                    raise ValueError
                return LocalChatResult(text=message["content"], finish_reason=choice["finish_reason"],
                    prompt_tokens=usage["prompt_tokens"], completion_tokens=usage["completion_tokens"])
        except (TimeoutError, httpx.HTTPError, ValueError, KeyError, TypeError, AttributeError):
            raise LocalUnavailable("LOCAL_MODEL_UNAVAILABLE") from None


class BoundLocalInference:
    """Reuse the worker's semaphore while pinning every call to the saved route."""
    def __init__(self,runtime,route,reauthorize=None,profile=None):
        self.runtime=runtime
        self.route=route
        self.reauthorize=reauthorize
        self.profile=profile

    async def planning_context(self,request):
        route,profile=await self.runtime.planning_context(request)
        if route!=self.route or (self.profile is not None and profile!=self.profile):
            raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
        self.profile=profile
        return route,profile

    async def measure_prompt(self,request):
        if self.profile is None:
            await self.planning_context(request)
        if self.reauthorize is not None:
            await self.reauthorize()
        measurement=await self.runtime.measure_prompt(request,self.route,self.profile)
        if self.reauthorize is not None:
            await self.reauthorize()
        return measurement

    async def measure_input(self,request):
        return (await self.measure_prompt(request)).input_tokens

    async def execute(self,request,expected_measurement=None):
        if self.profile is None:
            await self.planning_context(request)
        return await self.runtime.execute(request,expected_route=self.route,
            expected_profile=self.profile,expected_measurement=expected_measurement,
            reauthorize=self.reauthorize)
