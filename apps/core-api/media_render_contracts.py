"""Small offline deterministic media designs and exact artifact receipts."""
from datetime import datetime
from hashlib import sha256
from typing import Annotated, Literal
from uuid import UUID
import re

from execution_json import decode_execution_json
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, model_validator

class Strict(BaseModel):
    model_config=ConfigDict(extra="forbid",strict=True)

Byte=Annotated[int,Field(ge=0,le=255)]
class Shape(Strict):
    kind:Literal["box","oval"]
    x:int=Field(ge=0,le=127)
    y:int=Field(ge=0,le=127)
    w:int=Field(ge=1,le=128)
    h:int=Field(ge=1,le=128)
    color:int=Field(ge=0,le=15)

class Graphic(Strict):
    kind:Literal["graphic"]
    palette:list[Annotated[list[Byte],Field(min_length=3,max_length=3)]]=Field(min_length=2,max_length=16)
    shapes:list[Shape]=Field(min_length=1,max_length=16)
    @model_validator(mode="after")
    def bounds(self):
        if any(s.x+s.w>128 or s.y+s.h>128 or s.color>=len(self.palette) for s in self.shapes):
            raise ValueError("Shape exceeds canvas")
        return self

class Note(Strict):
    start_ms:int=Field(ge=0,le=1999)
    length_ms:int=Field(ge=25,le=2000)
    frequency_hz:int=Field(ge=80,le=2000)
    gain:int=Field(ge=1,le=1000)

class Melody(Strict):
    kind:Literal["melody"]
    duration_ms:int=Field(ge=100,le=2000)
    notes:list[Note]=Field(min_length=1,max_length=16)
    @model_validator(mode="after")
    def bounds(self):
        if any(n.start_ms+n.length_ms>self.duration_ms for n in self.notes):
            raise ValueError("Note exceeds duration")
        return self

Design=Annotated[Graphic|Melody,Field(discriminator="kind")]
DESIGN=TypeAdapter(Design)


def parse_design(source: str) -> Design:
    if len(source.encode()) > 4096:
        raise ValueError("Design exceeds sandbox byte limit")
    return DESIGN.validate_python(decode_execution_json(source))


def validate_artifact(data):
    if (not isinstance(data,dict) or set(data)!={"mime","bytes","sha256","hex"}
            or type(data["bytes"]) is not int or not 44<=data["bytes"]<=16502
            or not isinstance(data["hex"],str) or len(data["hex"])!=2*data["bytes"]
            or not re.fullmatch("[a-f0-9]+",data["hex"])
            or not isinstance(data["sha256"],str)):
        return False
    raw=bytes.fromhex(data["hex"])
    if sha256(raw).hexdigest()!=data["sha256"]:
        return False
    if data["mime"]=="image/bmp":
        palette=int.from_bytes(raw[46:50],"little")
        offset=int.from_bytes(raw[10:14],"little")
        return (raw[:2]==b"BM" and int.from_bytes(raw[2:6],"little")==len(raw)
                and raw[14:18]==b"(\x00\x00\x00" and raw[18:26]==b"\x80\x00\x00\x00"*2
                and raw[26:34]==b"\x01\x00\x08\x00\x00\x00\x00\x00"
                and 2<=palette<=16 and offset==54+4*palette and len(raw)==offset+16384)
    if data["mime"]=="audio/wav":
        return (raw[:4]==b"RIFF" and int.from_bytes(raw[4:8],"little")+8==len(raw)
                and raw[8:36]==b"WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x40\x1f\x00\x00\x01\x00\x08\x00"
                and raw[36:40]==b"data" and int.from_bytes(raw[40:44],"little")==len(raw)-44
                and 800<=len(raw)-44<=16000)
    return False

class RenderCommand(BaseModel):
    model_config=ConfigDict(extra="forbid")
    operation:Literal["media_render"]
    workspace_id:UUID
    action:Literal["submit","list","read","cancel","erase"]
    id:UUID|None=None
    design:Design|None=None
    consent:bool=Field(default=False,strict=True)
    @model_validator(mode="after")
    def exact(self):
        if ((self.action=="list")!=(self.id is None) or (self.action=="submit")!=(self.design is not None)
                or self.consent!=(self.action in ("submit","erase"))):
            raise ValueError("Explicit media command required")
        return self

class RenderRow(BaseModel):
    model_config=ConfigDict(extra="forbid")
    id:UUID
    workspace_id:UUID
    actor_id:UUID
    state:Literal["queued","running","succeeded","failed","cancelled","reconciliation_required"]
    mime:Literal["image/bmp","audio/wav"]
    expires_at:datetime
    artifact:dict|None=Field(default=None,repr=False)
    @model_validator(mode="after")
    def result(self):
        if self.artifact is not None and (self.state!="succeeded" or
                not validate_artifact(self.artifact) or self.artifact["mime"]!=self.mime):
            raise ValueError("Invalid generated media")
        return self
