"""Private ciphertext transport. The encryption passphrase never leaves the client."""
import asyncio
import base64
from typing import Literal
from uuid import UUID

import httpx
from fastapi import HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import AwareDatetime, BaseModel, Field, StrictBool

from execution_json import checked_command
from offline_api import Bearer, read_json_body, rpc


class Scope(BaseModel, extra="forbid"):
    workspace_id: UUID
    actor_id: UUID
    action: Literal["list", "save", "read", "delete"]
    id: UUID | None = None
    ciphertext: str | None = Field(default=None, max_length=1398104, repr=False)


class Command(Scope):
    confirm: StrictBool = False


class Entry(BaseModel, extra="forbid"):
    id: UUID
    created_at: AwareDatetime
    bytes: int = Field(strict=True, ge=80, le=1048576)


class Receipt(Scope):
    copies: list[Entry] = Field(max_length=20)
    enabled: StrictBool


def size(value):
    raw = base64.b64decode(value, validate=True)
    if not raw.startswith(b"ThinkFrame private conversation v1\n") or not 80 <= len(raw) <= 1048576:
        raise ValueError()
    return len(raw)


def install_copy_routes(app, credentials, authenticated_user, client):
    @app.post("/v1/chat/copies")
    async def copies(request: Request, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            body = Command.model_validate_json(checked_command(await read_json_body(request, 1400000)))
            if ((body.id is None) != (body.action == "list") or
                    (body.ciphertext is not None) != (body.action == "save") or
                    body.confirm != (body.action in ("save","delete"))):
                raise ValueError()
            if body.ciphertext is not None:
                size(body.ciphertext)
        except (ValueError, TypeError):
            raise HTTPException(400,"Invalid encrypted copy command") from None
        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers, confirmed=True)
                if actor != body.actor_id:
                    raise HTTPException(403,"Account changed")
                result = await rpc(upstream,headers,"personal_chat_copies",{
                    "p_workspace":str(body.workspace_id),"p_actor":str(actor),"p_action":body.action,
                    "p_id":str(body.id) if body.id else None,"p_confirm":body.confirm,
                    "p_ciphertext":body.ciphertext,
                },Receipt)
                entries = {item.id:item.bytes for item in result.copies}
                if ((result.workspace_id,result.actor_id,result.action,result.id) !=
                        (body.workspace_id,actor,body.action,body.id) or len(entries)!=len(result.copies)
                        or (result.ciphertext is not None)!=(body.action=="read")
                        or body.action=="read" and size(result.ciphertext)!=entries.get(body.id)
                        or body.action=="save" and size(body.ciphertext)!=entries.get(body.id)
                        or body.action=="delete" and body.id in entries):
                    raise ValueError()
                return JSONResponse(result.model_dump(mode="json"),headers={"Cache-Control":"private, no-store"})
        except (ValueError,TypeError,TimeoutError,httpx.HTTPError):
            raise HTTPException(503,"Copy operation unconfirmed. Refresh the index.") from None
