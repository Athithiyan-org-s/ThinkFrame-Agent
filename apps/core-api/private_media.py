"""Caller-scoped media reservations and private Storage transfers."""
import asyncio
import base64
import binascii
import os
from datetime import datetime
from typing import Literal
from uuid import UUID

import httpx
from fastapi import HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from account_data import AccountData, Caller
from knowledge_context import authorize_workspace
from offline_api import Bearer, rpc

from media_storage import TYPES, read_file, put_file, remove_file, get_file


class MediaList(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["media_list"]
    workspace_id: UUID


class MediaReserve(BaseModel):
    model_config = ConfigDict(extra="forbid")
    operation: Literal["media_reserve"]
    workspace_id: UUID
    title: str = Field(min_length=1, max_length=120)
    mime: Literal["image/png","image/jpeg","image/webp","image/bmp","audio/wav","audio/mpeg","audio/aiff","audio/flac","audio/ogg","audio/mp4","video/mp4","video/webm","video/quicktime","video/x-matroska","text/vtt","application/x-subrip"]


class MediaItem(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    actor_id: UUID
    title: str = Field(min_length=1, max_length=120)
    created_at: datetime
    path: str = Field(pattern=r"^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}[.](png|jpg|webp|bmp|mp4|webm|mov|mkv|wav|mp3|aiff|flac|ogg|m4a|srt|vtt)$")


async def media_library(body, upstream, headers, actor):
    if os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED") != "true":
        raise HTTPException(404, "Media storage disabled")
    await authorize_workspace(upstream, headers, body.workspace_id, actor)
    title = extension = None
    if isinstance(body, MediaReserve):
        title = body.title.strip()
        extension = TYPES[body.mime]
    items = await rpc(upstream, headers, "media_library",
                      {"p_workspace": str(body.workspace_id), "p_title":title, "p_extension":extension}, list[MediaItem])
    if (len(items)>20 or (extension and len(items)!=1) or any(
            item.actor_id!=actor or item.workspace_id!=body.workspace_id or
            not item.path.startswith(f"{body.workspace_id}/{actor}/") or
            (extension and not item.path.endswith("."+extension)) for item in items)):
        raise HTTPException(502, "Invalid media scope")
    return items


def install_private_media(app, credentials, authenticated_user, client, transport):
    transfers = asyncio.Semaphore(2)

    @app.api_route("/internal/workspaces/{workspace_id}/media-file", methods=["POST", "GET", "DELETE"],
                   include_in_schema=False)
    async def transfer(workspace_id: UUID, request: Request, authorization: Bearer):
        if os.getenv("THINKFRAME_MEDIA_STORAGE_ENABLED") != "true":
            raise HTTPException(404, "Media storage disabled")
        if transfers.locked():
            raise HTTPException(429, "Transfer capacity reached")
        origin, headers = credentials(authorization)
        try:
            async with transfers, asyncio.timeout(55), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                caller = Caller(actor, headers["Authorization"].split(" ", 1)[1])
                storage = AccountData(lambda: (origin, headers["apikey"]), transport)
                if request.method == "POST":
                    if request.query_params:
                        raise HTTPException(400, "Unexpected media parameters")
                    title = base64.b64decode(request.headers.get("x-media-title", ""), validate=True).decode()
                    mime = request.headers.get("content-type", "")
                    reserve = MediaReserve(operation="media_reserve", workspace_id=workspace_id, title=title, mime=mime)
                    if not title.strip() or not title.isprintable():
                        raise HTTPException(400, "Invalid media title")
                    # Validate membership before buffering and reserve only a complete file.
                    await authorize_workspace(upstream, headers, workspace_id, actor)
                    data = await read_file(request)
                    items = await media_library(reserve, upstream, headers, actor)
                    await put_file(storage, caller, items[0].path, mime, data)
                    return Response(status_code=204)
                names = request.query_params.getlist("name")
                if len(names) != 1 or set(request.query_params) != {"name"}:
                    raise HTTPException(400, "Expected one file name")
                path = f"{workspace_id}/{actor}/{names[0]}"
                items = await media_library(MediaList(operation="media_list", workspace_id=workspace_id), upstream, headers, actor)
                if not any(item.path == path for item in items):
                    raise HTTPException(404, "File unavailable")
                if request.method == "DELETE":
                    await remove_file(storage, caller, path)
                    return Response(status_code=204)
                data = await get_file(storage, caller, path)
                # Recheck membership and retention after the potentially long transfer.
                current = await media_library(MediaList(operation="media_list", workspace_id=workspace_id), upstream, headers, actor)
                if not any(item.path == path for item in current):
                    raise HTTPException(404, "File unavailable")
                extension = path.rsplit(".", 1)[1]
                mime = next(mime for mime, ext in TYPES.items() if ext == extension)
                return Response(data, media_type=mime, headers={"Content-Disposition": "attachment", "Cache-Control": "private, no-store",
                                "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'; sandbox"})
        except (binascii.Error, UnicodeError, ValidationError):
            raise HTTPException(400, "Invalid media request") from None
        except (TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Media operation could not be confirmed") from None
