"""Exact media review over caller-owned, current private Storage versions.

The database resolves object identity. This module hashes the bounded bytes
using the caller's authenticated Storage connection and then rechecks that
identity. Neither a source token nor a digest supplied by a client is treated
as a measurement of the source bytes.
"""
import asyncio
from hashlib import sha256
import re
from uuid import UUID

from fastapi import HTTPException
import httpx

from media_storage import BUCKET, TYPES
from neural_media import Deployment, NeuralCommand, SOURCES, SUBTITLES, media_execution_contract
from offline_api import rpc


def source_snapshot(value, workspace, actor, token, *, caption=False, streaming=False):
    """Reject unscoped paths before any authenticated Storage request."""
    if token is None:
        if value is not None:
            raise ValueError("Unexpected private source")
        return None
    if (not isinstance(token, str) or not re.fullmatch(r"[a-f0-9]{64}", token)
            or not isinstance(value, dict)
            or set(value) != {"path", "title", "mime", "size", "object", "version", "token"}
            or value["token"] != token or type(value["size"]) is not int
            or not isinstance(value["title"], str) or len(value["title"].encode()) > 2048
            or not isinstance(value["version"], str) or not 1 <= len(value["version"]) <= 256
            or not value["version"].isascii() or not value["version"].isprintable()
            or not isinstance(value["object"], str) or str(UUID(value["object"])) != value["object"]
            or not isinstance(value["mime"], str) or value["mime"] not in TYPES):
        raise ValueError("Invalid private source version")
    maximum = 65536 if caption else 33554432 if streaming else 4194304
    minimum = 1 if caption else 44
    if (not minimum <= value["size"] <= maximum
            or caption != (value["mime"] in SUBTITLES)
            or streaming and (caption or value["mime"] not in {"audio/wav", "audio/aiff"})):
        raise ValueError("Invalid private source size or format")
    path = value["path"]
    prefix = str(workspace) + "/" + str(actor) + "/"
    extension = TYPES[value["mime"]]
    if (not isinstance(path, str) or not path.startswith(prefix)
            or not re.fullmatch(re.escape(prefix) +
                r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\." + extension, path)):
        raise ValueError("Private source belongs to another scope")
    return dict(value)


async def _source_measurement(upstream, headers, source, *, retain=False):
    if source is None:
        return None, None
    expected = source["size"]
    measured = 0
    digest = sha256()
    content = bytearray() if retain else None
    # The URL path comes solely from the scoped database result above. No
    # signed/public URLs, redirects, shared service keys or user endpoints.
    try:
        async with asyncio.timeout(8), upstream.stream(
            "GET", "/storage/v1/object/authenticated/" + BUCKET + "/" + source["path"],
            headers={**headers, "Accept-Encoding": "identity", "Cache-Control": "no-cache"},
            follow_redirects=False,
        ) as response:
            if response.status_code == 401:
                raise HTTPException(401, "Unauthorized")
            if response.status_code == 403:
                raise HTTPException(403, "Private source is no longer authorized")
            if (response.status_code != 200
                    or response.headers.get("content-type", "").split(";", 1)[0].strip().lower() != source["mime"]
                    or response.headers.get("content-encoding", "identity").lower() != "identity"):
                raise HTTPException(409, "Private source is no longer available for exact review")
            declared = response.headers.get("content-length")
            if declared is not None and (not declared.isdecimal() or int(declared) != expected):
                raise HTTPException(409, "Private source length changed")
            async for chunk in response.aiter_raw(chunk_size=65536):
                measured += len(chunk)
                if measured > expected:
                    raise HTTPException(409, "Private source length changed")
                digest.update(chunk)
                if content is not None:
                    content.extend(chunk)
    except (TimeoutError, httpx.HTTPError):
        raise HTTPException(503, "Exact private source review is temporarily unavailable") from None
    if measured != expected:
        raise HTTPException(409, "Private source length changed")
    return digest.hexdigest(), bytes(content) if content is not None else None


async def _source_sha256(upstream, headers, source):
    digest, _ = await _source_measurement(upstream, headers, source)
    return digest


async def reviewed_media_selection(body, actor, node, upstream, headers):
    """Return the exact selected operation, byte digests and execution ceiling.

    The caller must still verify registered deployment readiness and compute
    the full graph-operation decision over this returned selection. This is a
    read-only preview and never creates a grant, reservation or media job.
    """
    try:
        route = Deployment.model_validate(body.media_route)
        command = NeuralCommand(
            operation="neural_media", action="submit", workspace_id=body.workspace_id,
            id=body.id, route=route, source=body.media_source_token,
            caption_source=body.media_caption_source_token,
            prompt=node.get("prompt"), seed=node.get("seed"), consent=True,
        )
        if route.workspace != str(body.workspace_id) or route.family != node.get("family"):
            raise ValueError("Changed media operation")
    except (ValueError, TypeError):
        raise HTTPException(400, "Invalid exact media selection") from None
    parameters = {
        "p_workspace": str(body.workspace_id), "p_root": str(body.graph_root),
        "p_node": body.graph_node, "p_graph_digest": body.graph_digest,
        "p_source": command.source, "p_caption_source": command.caption_source,
    }

    async def resolve():
        report = await rpc(upstream, headers, "review_graph_media_sources", parameters, dict)
        if tuple(report.get(key) for key in ("workspace_id", "actor_id", "root_id", "node", "graph_digest")) != (
                str(body.workspace_id), str(actor), str(body.graph_root), body.graph_node, body.graph_digest):
            raise HTTPException(502, "Private media review scope mismatch")
        try:
            source = source_snapshot(report.get("source"), body.workspace_id, actor, command.source,
                                     streaming=command.prompt == "captions-stream")
            captions = source_snapshot(report.get("caption_source"), body.workspace_id, actor,
                                       command.caption_source, caption=True)
            if source is not None and source["mime"] not in SOURCES.get(route.family, []):
                raise ValueError("Unsupported source format")
            if route.family == "audio-filter" and source is not None and (
                    (command.prompt == "extract-soundtrack") != source["mime"].startswith("video/")):
                raise ValueError("Changed audio operation")
        except (ValueError, TypeError):
            raise HTTPException(502, "Invalid private media review binding") from None
        return source, captions

    before = await resolve()
    if command.prompt == "captions-stream" and route.family in {"speech-caption-srt", "speech-caption-vtt"}:
        from streaming_pcm import execution_contract, manifest as streaming_manifest, source_spool, SpoolUnavailable
        if before[0] is None or before[1] is not None:
            raise HTTPException(409, "Streaming captions require one exact private PCM source")
        async def require_source():
            if await resolve() != before:
                raise HTTPException(409, "Private source version changed during review; review again")
        try:
            async with source_spool(upstream, headers, before[0], authorize=require_source) as (stream, digest):
                measured = streaming_manifest(stream, before[0]["size"], before[0]["mime"], digest)
                execution = execution_contract(route, measured, body.seconds, body.delay, body.media_completion_seconds)
        except (TimeoutError, httpx.HTTPError, OSError):
            raise HTTPException(503, "Exact streaming PCM source review is temporarily unavailable") from None
        except SpoolUnavailable as error:
            raise HTTPException(error.status, str(error)) from None
        except ValueError as error:
            raise HTTPException(422, str(error)) from None
        hashes = [digest, None]
    elif command.prompt == "video-intervals" and route.family == "video-understanding":
        from video_interval_contracts import video_execution_contract, video_manifest
        if before[0] is None or before[1] is not None:
            raise HTTPException(409, "Bounded video intervals require one exact private source and no sidecar")
        digest = await _source_sha256(upstream, headers, before[0])
        try:
            manifest = video_manifest(before[0], digest)
            execution = video_execution_contract(route, manifest, body.seconds, body.delay)
        except ValueError as error:
            raise HTTPException(422, str(error)) from None
        hashes = [digest, None]
    elif command.prompt == "captions-long" and route.family in {"speech-caption-srt", "speech-caption-vtt"}:
        from longform_pcm import longform_execution_contract, pcm_manifest
        if before[0] is None or before[0]["mime"] not in {"audio/wav", "audio/aiff"} or before[1] is not None:
            raise HTTPException(409, "Long-form captions require a private PCM WAV or AIFF source")
        digest, raw = await _source_measurement(upstream, headers, before[0], retain=True)
        try:
            manifest = pcm_manifest(raw, before[0]["mime"])
            execution = longform_execution_contract(route, manifest, body.seconds, body.delay)
        except ValueError as error:
            raise HTTPException(422, str(error)) from None
        hashes = [digest, None]
    else:
        hashes = await asyncio.gather(*(_source_sha256(upstream, headers, item) for item in before))
        execution = media_execution_contract(route, command.prompt)
    if before != await resolve():
        raise HTTPException(409, "Private source version changed during review; review again")
    return {
        "route": route.model_dump(mode="json", exclude_none=True),
        "source": before[0], "caption": before[1], "prompt": command.prompt, "seed": command.seed,
        "source_sha256": hashes[0], "caption_sha256": hashes[1],
        "execution_contract": execution,
    }
