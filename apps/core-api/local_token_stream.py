"""Strict text-only local completion stream normalization.

The fixed loopback runtime is the only upstream. No hosted provider selection,
model-chosen tools, network fallback, or automatic generation retry.
"""
import asyncio
import hashlib
import os
import json
from collections.abc import AsyncIterator
from contextlib import aclosing
from time import monotonic
from uuid import UUID

import httpx
from execution_json import checked_command, decode_execution_json
from fastapi import HTTPException, Request
from fastapi.responses import StreamingResponse
from pydantic import ConfigDict, Field, StrictBool
from durable_worker import JobFailure
from local_agent import execute_local_plan, needs_planning

from local_registry import ModelRoute, active_route
from local_inference import check_resident_capacity, BoundLocalInference, LocalChatRequest, LocalChatResult, LocalUnavailable, ContextProfile, PromptMeasurement, build_prompt_measurement, require_listener_profile, reserve_input, completion_payload, ORIGIN, enabled, model_token
from local_run_contracts import local_database
from knowledge_context import authorize_workspace, confirm_context
from workspace_entitlements import require_execution_entitlement, require_local_chat
from offline_api import read_json_body, Bearer

MAX_UPSTREAM = 1024 * 1024
MAX_LINE = 128 * 1024
MAX_FRAMES = 2048
MAX_TEXT = 32768


class StreamRequest(LocalChatRequest):
    model_config = ConfigDict(extra="forbid", frozen=True)
    request_id: UUID
    route_id: str | None = Field(default=None, pattern=r"^[a-f0-9]{64}$")
    comparison: StrictBool = False
    adaptive: StrictBool = False
    image: str | None = Field(default=None, min_length=4, max_length=700000, repr=False)
    use_documents: StrictBool = False
    use_memories: StrictBool = False
    collection: str | None = Field(default=None, min_length=1, max_length=80)


def normalize_image(encoded):
    import base64
    from io import BytesIO
    from PIL import Image, ImageOps
    try:
        data = base64.b64decode(encoded, validate=True)
        with Image.open(BytesIO(data), formats=["JPEG", "PNG"]) as source:
            if source.width * source.height > 4000000 or getattr(source, "is_animated", False):
                raise ValueError("Unsupported image")
            image = ImageOps.exif_transpose(source).convert("RGB")
            image.thumbnail((1024, 1024))
            output = BytesIO()
            image.save(output, format="JPEG", quality=85)
            if output.tell() > 512 * 1024:
                raise ValueError("Image too large")
            return base64.b64encode(output.getvalue()).decode("ascii")
    except (ValueError, OSError, Image.DecompressionBombError, SyntaxError):
        raise HTTPException(400, "Invalid local image") from None


async def payloads(response: httpx.Response, *, max_frames: int = MAX_FRAMES, max_bytes: int = MAX_UPSTREAM) -> AsyncIterator[bytes]:
    pending = bytearray()
    data = None
    total = frames = 0
    done = False
    async for chunk in response.aiter_raw():
        total += len(chunk)
        if total > max_bytes:
            raise ValueError("Stream exceeds byte limit")
        pending.extend(chunk)
        while (index := pending.find(b"\n")) >= 0:
            if index > MAX_LINE:
                raise ValueError("Stream line exceeds bound")
            line = bytes(pending[:index]).removesuffix(b"\r")
            del pending[:index+1]
            if not line:
                if data is not None:
                    frames += 1
                    if frames > max_frames:
                        raise ValueError("Stream frame limit")
                    if done:
                        raise ValueError("Unexpected frame after completion")
                    if data == b"[DONE]":
                        done = True
                    else:
                        yield data
                    data = None
            elif line.startswith(b":") and len(line) <= 128:
                continue
            elif line.startswith(b"data:") and data is None:
                data = line[5:].removeprefix(b" ")
            else:
                raise ValueError("Invalid completion event")
        if len(pending) > MAX_LINE:
            raise ValueError("Stream line exceeds bound")
    if pending or data is not None:
        raise ValueError("Incomplete completion frame")
    # Final accounting is publishable only after a clean HTTP body end.
    if done:
        yield b"[DONE]"


async def completion_frames(response, alias: str | None, max_output: int, *, reserved=None,
                            context=100000000, max_text=MAX_TEXT, max_frames=MAX_FRAMES,
                            max_bytes=MAX_UPSTREAM) -> AsyncIterator[str | tuple[str,str,int,int]]:
    """Publish accounting only after a complete, single-model assistant stream."""
    fragments = []
    count = 0
    finish = usage = identity = None
    async for raw in payloads(response,max_frames=max_frames,max_bytes=max_bytes):
        if raw == b"[DONE]":
            if finish is None or usage is None:
                raise ValueError("Missing terminal accounting")
            text = "".join(fragments)
            if not text.strip():
                raise ValueError("Empty completion")
            yield (text,finish,*usage)
            return
        row = decode_execution_json(raw)
        if alias is None:
            alias = row.get("model")
            if not isinstance(alias,str) or not 1<=len(alias)<=512:
                raise ValueError("Invalid local model")
        if (not isinstance(row,dict) or row.get("model") != alias
                or row.get("object") != "chat.completion.chunk" or "error" in row
                or not isinstance(row.get("id"),str) or not 1<=len(row["id"])<=256):
            raise ValueError("Invalid completion binding")
        if identity is None:
            identity = row["id"]
        if row["id"] != identity or usage is not None:
            raise ValueError("Unexpected completion frame")
        choices = row.get("choices")
        if not isinstance(choices,list) or len(choices)>1:
            raise ValueError("Invalid choices")
        if choices:
            choice=choices[0]
            if finish is not None or not isinstance(choice,dict) or type(choice.get("index")) is not int or choice["index"]!=0:
                raise ValueError("Invalid completion choice")
            delta=choice.get("delta")
            if not isinstance(delta,dict) or delta.get("role") not in (None,"assistant"):
                raise ValueError("Invalid completion delta")
            # Only ordinary assistant text can leave the local model.
            if any(value not in (None,"",[],{}) for name,value in delta.items()
                   if name not in {"role","content"}):
                raise ValueError("Unsupported local output modality")
            value=delta.get("content")
            if value is not None:
                if not isinstance(value,str):
                    raise ValueError("Invalid text delta")
                count += len(value.encode("utf-8"))
                if count>max_text:
                    raise ValueError("Local text limit")
                if value:
                    fragments.append(value)
                    yield value
            reason=choice.get("finish_reason")
            if reason is not None:
                if reason not in ("stop","length"):
                    raise ValueError("Unsupported finish reason")
                finish=reason
        if row.get("usage") is not None:
            value=row["usage"]
            if finish is None or not isinstance(value,dict):
                raise ValueError("Unexpected usage")
            i,o,t=(value.get(name) for name in ("prompt_tokens","completion_tokens","total_tokens"))
            if (type(i) is not int or type(o) is not int or type(t) is not int
                    or i<0 or (reserved is not None and i!=reserved) or i+max_output>context or not 1<=o<=max_output
                    or t!=i+o or t>context):
                raise ValueError("Invalid local usage")
            usage=(i,o)
        elif not choices:
            raise ValueError("Unexpected empty completion frame")
    raise ValueError("Missing stream terminator")


async def generate(runtime, body: StreamRequest, expected_route: ModelRoute | None = None,
                   expected_profile: ContextProfile | None = None, reauthorize=None,
                   expected_measurement: PromptMeasurement | None = None) -> AsyncIterator[str | LocalChatResult]:
    if not enabled():
        raise LocalUnavailable("LOCAL_DISABLED")
    if (sum(len(m.content.encode("utf-8")) for m in body.messages) > 8192
            or not any(m.role == "user" for m in body.messages)):
        raise LocalUnavailable("LOCAL_INVALID_REQUEST")
    try:
        route = active_route(body.workspace_id,body.max_output_tokens)
        if expected_route is not None and route!=expected_route:
            raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
        alias = route.alias
    except (ValueError, OSError, KeyError, RecursionError):
        raise LocalUnavailable("LOCAL_MODEL_RESTRICTED") from None
    key = model_token()
    try:
        # This shares admission with synchronous generation on the same core.
        # The independently isolated model listener also permits one generation.
        async with asyncio.timeout(60), runtime.capacity, httpx.AsyncClient(
            base_url=ORIGIN, trust_env=False, follow_redirects=False,
            timeout=httpx.Timeout(58, connect=2)
        ) as client:
            profile=await require_listener_profile(client,alias,key)
            if expected_profile is not None and profile!=expected_profile:
                raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
            context=profile.effective
            if reauthorize is not None:
                await reauthorize()
            await check_resident_capacity(route, profile)
            reserved=await reserve_input(client,alias,key,body,profile)
            observed_measurement=build_prompt_measurement(route,profile,body,reserved)
            if expected_measurement is not None and observed_measurement!=expected_measurement:
                raise LocalUnavailable("LOCAL_PROMPT_CHANGED")
            if reauthorize is not None:
                await reauthorize()
            if (active_route(body.workspace_id,body.max_output_tokens)!=route
                    or await require_listener_profile(client,alias,key)!=profile):
                raise LocalUnavailable("LOCAL_CONTEXT_CHANGED")
            async with client.stream("POST", "/v1/chat/completions", headers={
                "Authorization": "Bearer " + key, "Accept": "text/event-stream", "Accept-Encoding": "identity",
            }, json=completion_payload(alias,body,stream=True)) as response:
                if (response.status_code != 200
                    or "content-range" in response.headers
                    or response.headers.get("content-type","").split(";",1)[0].strip() != "text/event-stream"
                    or response.headers.get("content-encoding","identity") != "identity"):
                    raise ValueError("Local stream unavailable")
                async for item in completion_frames(response, alias, body.max_output_tokens,
                                                    reserved=reserved, context=context):
                    if isinstance(item,str):
                        yield item
                    else:
                        text,finish,i,o=item
                        yield LocalChatResult(text=text,finish_reason=finish,prompt_tokens=i,completion_tokens=o)
    except (TimeoutError,httpx.HTTPError,ValueError,TypeError,KeyError,AttributeError,RecursionError):
        raise LocalUnavailable("LOCAL_STREAM_UNAVAILABLE") from None


async def objective_stream(runtime, body, reauthorize):
    """Expose only synthesis deltas. Keep specialist output in the validated terminal projection."""
    try:
        route,profile=await runtime.planning_context(body)
    except (ValueError,OSError,KeyError,RecursionError):
        raise LocalUnavailable("LOCAL_MODEL_RESTRICTED") from None
    if body.route_id and body.route_id!=route_id(route):
        raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
    if not body.adaptive or len(body.messages) != 1 or not needs_planning(body, "chat"):
        async with aclosing(generate(runtime,body,route,profile,reauthorize)) as stream:
            async for value in stream:
                yield value
        return

    queue = asyncio.Queue(maxsize=8)

    async def synthesize(prompt,measurement):
        request = StreamRequest(**prompt.model_dump(), request_id=body.request_id)
        async with aclosing(generate(runtime, request, route,profile,reauthorize,
                                     expected_measurement=measurement)) as stream:
            async for row in stream:
                if isinstance(row, str):
                    await queue.put(row)
                else:
                    return row
        raise LocalUnavailable("LOCAL_STREAM_INTERRUPTED")

    async def run():
        try:
            result = await execute_local_plan(BoundLocalInference(runtime,route,reauthorize=reauthorize,profile=profile), body, mode="chat",
                                              reauthorize=reauthorize, stream_answer=synthesize)
            await queue.put(result)
        except Exception:
            await queue.put(None)

    producer = asyncio.create_task(run())
    try:
        while True:
            value = await queue.get()
            if value is None:
                raise JobFailure("LOCAL_STREAM_INTERRUPTED")
            yield value
            if isinstance(value, LocalChatResult):
                return
    finally:
        producer.cancel()
        await asyncio.gather(producer, return_exceptions=True)


async def monitored_stream(runtime, body, reauthorize, request):
    """Keep HTTP streaming, its deadline and cleanup in a single owning task."""
    queue = asyncio.Queue(maxsize=1)

    async def pump():
        try:
            async with aclosing(objective_stream(runtime, body, reauthorize)) as rows:
                async for row in rows:
                    await queue.put(row)
                    if isinstance(row, LocalChatResult):
                        return
        except Exception:
            # The public stream emits a single bounded interruption event.
            pass
        await queue.put(None)

    producer = asyncio.create_task(pump())
    try:
        while True:
            try:
                async with asyncio.timeout(1):
                    row = await queue.get()
            except TimeoutError:
                if await request.is_disconnected():
                    return
                if producer.done() and queue.empty():
                    raise LocalUnavailable("LOCAL_STREAM_INTERRUPTED")
                await reauthorize()
                continue
            if row is None:
                raise LocalUnavailable("LOCAL_STREAM_INTERRUPTED")
            yield row
            if isinstance(row, LocalChatResult):
                return
    finally:
        producer.cancel()
        await asyncio.gather(producer, return_exceptions=True)


def frame(event, value):
    return ("event: "+event+"\ndata: "+json.dumps(value,ensure_ascii=True,
            allow_nan=False,separators=(",",":"))+"\n\n").encode("ascii")


def route_id(route):
    return hashlib.sha256(route.model_dump_json().encode()).hexdigest()


def vision_actor(actor):
    return str(actor) in {a.strip() for a in os.getenv("THINKFRAME_MODEL_CATALOG_ACTORS","").split(",")}


def install_local_stream(app, runtime, credentials, authenticated_user, client):
    images = asyncio.Semaphore(2)

    @app.get("/v1/local/chat-capabilities", include_in_schema=False)
    async def chat_capabilities(workspace_id: UUID, request: Request, authorization: Bearer):
        from local_inference import require_vision_route
        from semantic_embeddings import semantic_enabled
        from fastapi.responses import JSONResponse
        if list(request.query_params.multi_items())!=[("workspace_id",str(workspace_id))]:
            raise HTTPException(400,"Invalid workspace")
        origin,headers=credentials(authorization)
        if not enabled() or not local_database(origin):
            raise HTTPException(404,"Local stream unavailable")
        try:
            async with asyncio.timeout(9),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                await authorize_workspace(upstream,headers,workspace_id,actor)
                await require_local_chat(upstream,headers,workspace_id,actor)
                route=active_route(workspace_id)
                profile=await runtime.listener_profile(route.alias)
                if profile is None:
                    raise LocalUnavailable("LOCAL_UNAVAILABLE")
                await check_resident_capacity(route,profile)
                vision=False
                if vision_actor(actor):
                    try:
                        require_vision_route(route,route.alias)
                        vision=True
                    except (LocalUnavailable,OSError,ValueError,TypeError,KeyError,AttributeError):
                        pass
                knowledge=semantic_enabled()
                if knowledge:
                    try:
                        await require_execution_entitlement(upstream,headers,workspace_id,actor,"knowledge")
                    except HTTPException as exc:
                        if exc.status_code!=403:
                            raise
                        knowledge=False
                await authorize_workspace(upstream,headers,workspace_id,actor)
                if route!=active_route(workspace_id):
                    raise LocalUnavailable("LOCAL_ROUTE_CHANGED")
                return JSONResponse({"workspace_id":str(workspace_id),"actor_id":str(actor),
                    "route_id":route_id(route),"vision":vision,"knowledge":knowledge,
                    "max_output":getattr(route,"max_output",512)},headers={"Cache-Control":"no-store"})
        except (LocalUnavailable,TimeoutError,httpx.HTTPError,ValueError,OSError,TypeError,KeyError,AttributeError):
            raise HTTPException(503,"Local capabilities unavailable") from None

    @app.post("/v1/local/chat-stream", include_in_schema=False)
    async def local_chat_stream(request: Request, authorization: Bearer):
        if not enabled():
            raise HTTPException(404,"NOT_FOUND")
        if (request.query_params or len(request.headers.getlist("sec-fetch-site")) > 1
                or request.headers.get("sec-fetch-site") not in (None,"same-origin","none")):
            raise HTTPException(400,"Invalid local stream request")
        raw = await read_json_body(request, 735000)
        try:
            body=StreamRequest.model_validate_json(checked_command(raw))
            if not body.image and len(raw)>32768:
                raise HTTPException(413,"Request too large")
            if body.image and (len(body.messages)!=1 or body.messages[0].role!="user"
                               or body.use_documents or body.use_memories):
                raise HTTPException(400,"A single image question is required")
        except (TimeoutError,ValueError,TypeError):
            raise HTTPException(400,"Invalid local stream request") from None
        if (sum(len(m.content.encode("utf-8")) for m in body.messages)>8192
                or not any(m.role=="user" for m in body.messages)):
            raise HTTPException(400,"Invalid local context")
        origin,headers=credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404,"Local stream unavailable")
        from semantic_embeddings import semantic_enabled
        selected = body.use_documents or body.use_memories
        if selected and not semantic_enabled():
            raise HTTPException(404, "Knowledge unavailable")
        if body.collection and not body.use_documents:
            raise HTTPException(400, "Document selection required")
        refs, memories = [], []

        planning=False

        async def authorize(upstream,actor):
            if await authenticated_user(upstream,headers)!=actor:
                raise HTTPException(403,"Caller changed")
            await authorize_workspace(upstream,headers,body.workspace_id,actor)
            await require_local_chat(upstream,headers,body.workspace_id,actor,
                                     agents=planning,comparison=body.comparison)
            if selected:
                await require_execution_entitlement(upstream,headers,body.workspace_id,actor,"knowledge")
            if refs or memories:
                await confirm_context(upstream,headers,body.workspace_id,refs,memories)
        try:
            async with asyncio.timeout(8),client(origin) as upstream:
                actor=await authenticated_user(upstream,headers)
                await authorize(upstream,actor)
                if body.image:
                    if not vision_actor(actor):
                        raise HTTPException(403,"Vision access required")
                    async with images:
                        image = await asyncio.to_thread(normalize_image, body.image)
                    body = body.model_copy(update={"image": image, "adaptive": False})
        except (TimeoutError,httpx.HTTPError,ValueError,TypeError,AttributeError):
            raise HTTPException(503,"Local authorization unavailable") from None

        binding={"workspace_id":str(body.workspace_id),"request_id":str(body.request_id)}
        async def events():
            nonlocal planning
            sequence=0
            last=0.0
            try:
                async with asyncio.timeout(68),client(origin) as upstream:
                    await authorize(upstream,actor)
                    prompt = body
                    evidence = {}
                    if selected:
                        from local_api import ContextChatRequest, retrieve_context
                        context = ContextChatRequest.model_validate(body.model_dump(exclude={"route_id","comparison","adaptive", "request_id", "image"}))
                        enriched, documents, saved = await retrieve_context(upstream, headers, context, actor)
                        refs.extend(documents)
                        memories.extend(saved)
                        await authorize(upstream, actor)
                        prompt = body.model_copy(update={"messages": enriched.messages})
                        evidence = {"documents": [ref.model_dump(mode="json") for ref in refs],
                                    "memory_ids": [str(item.id) for item in memories]}
                    planning=prompt.adaptive and len(prompt.messages)==1 and needs_planning(prompt,"chat")
                    if planning:
                        await authorize(upstream,actor)
                    last=monotonic()
                    async with aclosing(monitored_stream(
                        runtime, prompt, lambda: authorize(upstream, actor), request
                    )) as stream:
                        async for value in stream:
                            if await request.is_disconnected():
                                return
                            # Already-delivered deltas cannot be recalled. Check
                            # current identity/membership periodically and before
                            # the terminal result; never continue after denial.
                            if monotonic()-last>=2 or isinstance(value,LocalChatResult):
                                await authorize(upstream,actor)
                                last=monotonic()
                            sequence+=1
                            if isinstance(value,str):
                                yield frame("delta",{**binding,"sequence":sequence,"text":value})
                            else:
                                yield frame("complete",{**binding,**evidence,"sequence":sequence,
                                    "result":value.model_dump(mode="json",exclude_none=True)})
                                return
            except (JobFailure,LocalUnavailable,HTTPException,TimeoutError,httpx.HTTPError,ValueError,TypeError,AttributeError):
                yield frame("unavailable",{**binding,"code":"LOCAL_STREAM_INTERRUPTED"})
        return StreamingResponse(events(),media_type="text/event-stream",headers={
            "Cache-Control":"no-store, no-transform","X-Accel-Buffering":"no","X-Content-Type-Options":"nosniff",
        })
