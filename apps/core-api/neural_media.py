"""Scoped offline deployment discovery and private generated media contracts."""
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
import re
from pathlib import Path
from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, model_validator

from local_registry import GPU_ID, unique
from offline_api import rpc
from redis_coordination import signal_job

IMAGES=["image/png","image/jpeg","image/bmp","image/webp"]
VIDEOS=["video/mp4","video/quicktime","video/webm","video/x-matroska"]
AUDIO=["audio/wav","audio/mpeg","audio/aiff","audio/flac","audio/ogg","audio/mp4"]
SUBTITLES=["text/vtt","application/x-subrip"]
CAPTION_FAMILIES={"speech-caption-srt","speech-caption-vtt"}
SOURCES={"blip-vqa":IMAGES+VIDEOS,"video-understanding":VIDEOS,"stable-edit":IMAGES,"image-filter":IMAGES,
         "audio-filter":AUDIO+VIDEOS,"video-frame":VIDEOS,"video-clip":VIDEOS,
         **{family:AUDIO+VIDEOS for family in CAPTION_FAMILIES}}
PRESETS={"image-filter":["resize-png","square-crop","rotate-right","mirror","grayscale","contrast"],
         "audio-filter":["mono-16khz","normalize","fade-in","denoise","speech-enhance","trim-silence","clip-0-3s","extract-soundtrack"],
         "video-clip":["clip-0-3s","clip-3-6s","clip-0-6s"],
         "video-frame":["frame-0s","frame-1s","frame-3s"],
         **{family:["captions"] for family in CAPTION_FAMILIES}}
MIME={"image-filter":"image/png","audio-filter":"audio/wav","video-clip":"video/mp4",
      "video-frame":"image/png","stable-edit":"image/png","blip-vqa":"text/plain",
      "video-understanding":"text/plain","stable-diffusion":"image/png","vits":"audio/wav",
      "musicgen":"audio/wav","text-to-video":"video/mp4",
      "speech-caption-srt":"application/x-subrip","speech-caption-vtt":"text/vtt"}

MEDIA_EXECUTION_SCHEMA = "thinkframe.neural-execution.v1"
MEDIA_DISPATCH_SCHEMA = "thinkframe.graph-media-dispatch.v1"


def media_execution_contract(route, prompt):
    """Describe the fixed disconnected processor without authorizing a run.

    The generator independently checks this wire contract before loading a
    model. Keep the parameters in step with its implemented bounded operations;
    a different contract requires a new graph-operation review.
    """
    family = route.family
    parameters = {
        "stable-diffusion": {"width": 320, "height": 320, "steps": 20, "safety_checker": True},
        "stable-edit": {"width": 320, "height": 320, "steps": 20, "strength": 0.55, "safety_checker": True},
        "text-to-video": {"width": 192, "height": 192, "steps": 16, "frames": 8, "fps": 4},
        "vits": {"input_tokens": 160, "duration_ms": 8000, "samples": 260000,
                 "minimum_sample_rate": 8000, "maximum_sample_rate": 48000, "channels": 1, "pcm_bits": 16},
        "musicgen": {"input_tokens": 160, "duration_ms": 8000, "samples": 260000,
                     "minimum_sample_rate": 8000, "maximum_sample_rate": 48000, "channels": 1,
                     "pcm_bits": 16, "new_tokens": 100, "sample": True},
        "blip-vqa": {"input_tokens": 128, "new_tokens": 40, "sample": False, "source_pixels": 4194304,
                     "frames": 6, "frame_width": 384, "frame_height": 384, "video_ms": 6000},
        "video-understanding": {"input_tokens": 128, "new_tokens": 40, "sample": False,
                                "source_pixels": 4194304, "frames": 6, "frame_width": 384,
                                "frame_height": 384, "video_ms": 6000, "audio_ms": 20000,
                                "speech_words": 512, "speech_cues": 128},
        "image-filter": {"width": 384, "height": 384, "source_pixels": 4194304},
        "audio-filter": {"sample_rate": 16000, "channels": 1, "pcm_bits": 16, "duration_ms": 10000},
        "video-frame": {"width": 192, "height": 192, "fps": 8, "duration_ms": 1000},
        "video-clip": {"width": 192, "height": 192, "fps": 8, "duration_ms": 6000},
        **{item: {"audio_ms": 20000, "words": 512, "cues": 128, "timing": "ctc-word-offsets"}
           for item in CAPTION_FAMILIES},
    }[family]
    if family in ("video-frame", "video-clip"):
        start, duration = {"frame-0s": (0, 1000), "frame-1s": (1000, 1000), "frame-3s": (3000, 1000),
                           "clip-0-3s": (0, 3000), "clip-3-6s": (3000, 3000), "clip-0-6s": (0, 6000)}[prompt]
        parameters = {**parameters, "start_ms": start, "duration_ms": duration,
                      "output_frames": 1 if family == "video-frame" else duration * 8 // 1000}
    elif family == "audio-filter" and prompt == "clip-0-3s":
        parameters = {**parameters, "duration_ms": 3000}
    return {
        "schema": MEDIA_EXECUTION_SCHEMA, "family": family,
        "operation": prompt if family in PRESETS else family,
        "memory_mib": route.memory_mib, "source_bytes": 4194304 if family in SOURCES else 0,
        "caption_bytes": 65536 if family == "video-understanding" else 0,
        "output_bytes": 16384 if family in CAPTION_FAMILIES else
                        8192 if family in ("blip-vqa", "video-understanding") else 524288,
        "output_mime": MIME[family], "wall_seconds": 230, "cpu_seconds": 440,
        "parameters": parameters,
    }


def media_dispatch_authorization(value, command, actor, source, caption_source):
    """Validate a SQL-fenced grant, never a caller-supplied execution claim."""
    if value is None:
        return None
    required = {"schema", "workspace_id", "actor_id", "root_id", "node", "graph_digest",
                "grant_digest", "request_id", "decision", "expires_at", "source_sha256",
                "caption_sha256", "execution_contract"}
    if not isinstance(value, dict) or set(value) != required or value["schema"] != MEDIA_DISPATCH_SCHEMA:
        raise ValueError("Invalid media dispatch authorization")
    if (value["workspace_id"], value["actor_id"], value["request_id"]) != (
            str(command.workspace_id), str(actor), str(command.id)):
        raise ValueError("Changed media dispatch identity")
    if (not isinstance(value["root_id"], str) or str(UUID(value["root_id"])) != value["root_id"]
            or not isinstance(value["node"], str) or not re.fullmatch(r"[a-z][a-z0-9_-]{0,15}", value["node"])):
        raise ValueError("Invalid media graph identity")
    for key in ("graph_digest", "grant_digest", "decision"):
        if not isinstance(value[key], str) or not re.fullmatch(r"[a-f0-9]{64}", value[key]):
            raise ValueError("Invalid media dispatch digest")
    for key, item in (("source_sha256", source), ("caption_sha256", caption_source)):
        digest = value[key]
        if ((item is None) != (digest is None)
                or digest is not None and (not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest))):
            raise ValueError("Incomplete media source authorization")
    if not isinstance(value["expires_at"], str):
        raise ValueError("Invalid media authorization expiry")
    expiry = datetime.fromisoformat(value["expires_at"])
    if expiry.tzinfo is None or expiry <= datetime.now(timezone.utc):
        raise ValueError("Media authorization expired")
    contract = value["execution_contract"]
    if command.prompt == "captions-stream" and command.route.family in CAPTION_FAMILIES:
        from streaming_pcm import execution_contract as streaming_contract
        if (not isinstance(contract, dict) or source is None or caption_source is not None
                or not isinstance(contract.get("manifest"), dict)
                or contract["manifest"].get("source_sha256") != value["source_sha256"]
                or contract["manifest"].get("source_bytes") != source["size"]
                or source["mime"] != {"wav": "audio/wav", "aiff": "audio/aiff"}.get(contract["manifest"].get("container"))):
            raise ValueError("Incomplete exact streaming PCM dispatch binding")
        expected_contract = streaming_contract(command.route, contract["manifest"],
            contract.get("request_seconds"), contract.get("delay_seconds"), contract.get("completion_seconds"))
    elif command.prompt == "video-intervals" and command.route.family == "video-understanding":
        from video_interval_contracts import video_execution_contract
        if (not isinstance(contract, dict) or source is None or caption_source is not None
                or not isinstance(contract.get("manifest"), dict)
                or contract["manifest"].get("source_sha256") != value["source_sha256"]
                or contract["manifest"].get("source_bytes") != source["size"]
                or contract["manifest"].get("source_mime") != source["mime"]):
            raise ValueError("Incomplete bounded video dispatch binding")
        expected_contract = video_execution_contract(command.route, contract["manifest"],
                                                      contract.get("request_seconds"), contract.get("delay_seconds"))
    elif command.prompt == "captions-long" and command.route.family in CAPTION_FAMILIES:
        from longform_pcm import longform_execution_contract
        if (not isinstance(contract, dict) or source is None or caption_source is not None
                or not isinstance(contract.get("manifest"), dict)
                or contract["manifest"].get("source_sha256") != value["source_sha256"]
                or contract["manifest"].get("source_bytes") != source["size"]):
            raise ValueError("Incomplete long-form dispatch binding")
        expected_contract = longform_execution_contract(command.route, contract["manifest"],
                                                        contract.get("request_seconds"), contract.get("delay_seconds"))
    else:
        expected_contract = media_execution_contract(command.route, command.prompt)
    received = json.dumps(contract, sort_keys=True, separators=(",", ":"), allow_nan=False)
    expected = json.dumps(expected_contract,
                          sort_keys=True, separators=(",", ":"), allow_nan=False)
    if received != expected:
        raise ValueError("Media execution contract changed")
    return value


class Deployment(BaseModel):
    model_config=ConfigDict(extra="forbid",strict=True,frozen=True)
    workspace: str
    model: str = Field(pattern=r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$")
    revision: str = Field(pattern=r"^[A-Za-z0-9._-]{1,80}$")
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    family: Literal["stable-edit","image-filter","audio-filter","video-frame","video-clip","blip-vqa","video-understanding","speech-caption-srt","speech-caption-vtt","stable-diffusion","vits","musicgen","text-to-video"]
    device: str
    memory_mib: int = Field(ge=512,le=32768)
    speech_model: str | None = Field(default=None,pattern=r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$")
    speech_revision: str | None = Field(default=None,pattern=r"^[A-Za-z0-9._-]{1,80}$")
    speech_digest: str | None = Field(default=None,pattern=r"^[0-9a-f]{64}$")
    speech_device: Literal["cpu"] | None = None

    @model_validator(mode="after")
    def identity(self):
        if self.family in PRESETS and self.family not in CAPTION_FAMILIES and (self.model!="thinkframe-codec" or self.device!="cpu"):
            raise ValueError("Disconnected codec required")
        if str(UUID(self.workspace))!=self.workspace or (self.device!="cpu" and (
                not GPU_ID.fullmatch(self.device) or UUID(self.device[4:]).int==0)):
            raise ValueError("Invalid model scope")
        if self.family in CAPTION_FAMILIES and (self.device!="cpu" or self.model=="thinkframe-codec"):
            raise ValueError("Pinned CPU speech model required")
        speech=(self.speech_model,self.speech_revision,self.speech_digest,self.speech_device)
        if self.family=="video-understanding":
            if any(value is None for value in speech) or self.speech_device!="cpu":
                raise ValueError("Video understanding requires a pinned CPU speech deployment")
        elif any(value is not None for value in speech):
            raise ValueError("Unexpected speech deployment")
        return self


def registry():
    if os.getenv("THINKFRAME_NEURAL_ENABLED")!="true":
        return []
    path=Path("/run/thinkframe/neural.json")
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing neural inventory")
    with path.open("rb") as stream:
        raw=stream.read(32769)
    if len(raw)>32768 or sha256(raw).hexdigest()!=os.getenv("THINKFRAME_NEURAL_REGISTRY_SHA256"):
        raise ValueError("Deployment changed")
    entries=TypeAdapter(list[Deployment]).validate_python(json.loads(raw,object_pairs_hook=unique))
    if not 1<=len(entries)<=16 or len({(r.workspace,r.digest,r.family) for r in entries})!=len(entries):
        raise ValueError("Ambiguous deployment")
    return entries


def deployments(workspace):
    try:
        return [r for r in registry() if r.workspace==str(workspace)]
    except (OSError,ValueError,RecursionError):
        return []


class NeuralCommand(BaseModel):
    model_config=ConfigDict(extra="forbid")
    operation: Literal["neural_media"]
    query: str | None = Field(default=None,min_length=1,max_length=100,repr=False)
    action: Literal["submit","list","read","erase","cancel"]
    workspace_id: UUID
    id: UUID | None = None
    replaces: UUID | None = None
    route: Deployment | None = None
    source: str | None = Field(default=None,pattern="^[0-9a-f]{64}$")
    caption_source: str | None = Field(default=None,pattern="^[0-9a-f]{64}$")
    prompt: str | None = Field(default=None,max_length=512,repr=False)
    seed: int | None = Field(default=None,strict=True,ge=0,le=2147483647)
    consent: bool = Field(default=False,strict=True)

    @model_validator(mode="after")
    def exact(self):
        if self.replaces is not None and (self.action!="submit" or self.replaces==self.id):
            raise ValueError("Replacement requires a distinct reviewed submission")
        if self.query is not None and (self.action!="list" or not self.query.strip() or not self.query.isprintable()):
            raise ValueError("Invalid private search")
        if ((self.action=="list")!=(self.id is None) or self.consent!=(self.action in ("submit","erase"))
            or any((x is not None)!=(self.action=="submit") for x in (self.route,self.prompt,self.seed))):
            raise ValueError("Invalid media action")
        longform = self.route and self.route.family in CAPTION_FAMILIES and self.prompt in {"captions-long", "captions-stream"}
        if self.route and self.route.family in PRESETS and ((self.prompt not in PRESETS[self.route.family] and not longform) or self.seed!=0):
            raise ValueError("Choose a fixed codec operation")
        if bool(self.route and self.route.family in SOURCES)!=(self.source is not None):
            raise ValueError("Select the exact private media version")
        if self.caption_source is not None and (
                self.action!="submit" or self.route is None or self.route.family!="video-understanding"
                or self.source is None):
            raise ValueError("Caption sidecars require a video-understanding job")
        if self.prompt is not None and (not self.prompt.strip() or len(self.prompt.encode())>512
                                        or not self.prompt.isprintable()):
            raise ValueError("Single-line prompt required")
        return self


class Receipt(BaseModel):
    model_config=ConfigDict(extra="forbid",strict=True,protected_namespaces=())
    bytes: int = Field(ge=44,le=524288)
    sha256: str = Field(pattern="^[0-9a-f]{64}$")
    mime: Literal["text/plain","image/png","audio/wav","video/mp4","application/x-subrip","text/vtt"]
    source_token: str | None = Field(default=None,pattern="^[a-f0-9]{64}$")
    source_sha256: str | None = Field(default=None,pattern="^[a-f0-9]{64}$")
    operation: str | None = Field(default=None,max_length=64)
    caption_source_token: str | None = Field(default=None,pattern="^[a-f0-9]{64}$")
    caption_sha256: str | None = Field(default=None,pattern="^[a-f0-9]{64}$")
    model_digest: str
    seed: int
    revision: str
    device: str


class NeuralExecutionFacts(BaseModel):
    model_config=ConfigDict(extra="forbid")
    job_id: UUID
    processing_state: Literal["queued","waiting_for_resources","admitted","processing","cancellation_requested","termination_requested","process_stopped","finished"]
    release_state: Literal["pending","uncertain","confirmed","not_started","unavailable"]
    publication_state: Literal["published","pending","not_published","not_yet_published"]
    settlement_state: Literal["settled","pending","reconciliation_required","reconciled_without_publication","unavailable"]
    replacement_state: Literal["blocked","review_required","not_applicable"]
    cancel_requested: bool = Field(strict=True)
    can_cancel: bool = Field(strict=True)
    reconciliation_required: bool = Field(strict=True)
    attempts: int = Field(strict=True,ge=0)
    primary_holds: int = Field(strict=True,ge=0)
    delegated_holds: int = Field(strict=True,ge=0)
    confirmed_attempts: int = Field(strict=True,ge=0)

    @model_validator(mode="after")
    def evidence(self):
        if (max(self.primary_holds,self.delegated_holds,self.confirmed_attempts)>self.attempts
                or self.release_state=="confirmed" and (self.primary_holds or self.delegated_holds
                    or self.attempts==0 or self.confirmed_attempts!=self.attempts)
                or self.cancel_requested and self.can_cancel):
            raise ValueError("Invalid neural execution facts")
        return self


async def execution_facts(upstream,headers,workspace,job_ids):
    if not job_ids:
        return {}
    try:
        ids=list(dict.fromkeys(str(UUID(str(value))) for value in job_ids))
        values=await rpc(upstream,headers,"neural_execution_statuses",{
            "p_workspace":str(workspace),"p_jobs":ids},list[NeuralExecutionFacts])
        found={str(row.job_id):row for row in values}
        if len(found)!=len(values) or set(found)-set(ids):
            raise ValueError("Changed execution facts")
        return found
    except (HTTPException,ValueError,TypeError):
        # Old schema, unavailable reader or authorization change is not zero.
        return {}


class GraphNeuralReplacementStatus(BaseModel):
    model_config = ConfigDict(extra="forbid")
    job_id: UUID
    state: Literal["blocked", "review_required", "not_applicable"]
    reason: str | None = Field(default=None, pattern=r"^[a-z_]{1,64}$")


async def graph_neural_facts(upstream, headers, workspace, graph):
    nodes = [node for node in graph.get("nodes", []) if node.get("action") == "media" and node.get("job_id")]
    jobs = list(dict.fromkeys(str(node["job_id"]) for node in nodes))
    if not jobs:
        return graph
    found = await execution_facts(upstream, headers, workspace, jobs)
    replacement = {}
    try:
        values = await rpc(upstream, headers, "graph_neural_replacement_statuses", {
            "p_workspace": str(workspace), "p_root": str(graph["id"]), "p_jobs": jobs,
        }, list[GraphNeuralReplacementStatus])
        candidate = {str(item.job_id): item for item in values}
        if len(candidate) != len(values) or set(candidate) - set(jobs):
            raise ValueError("Changed graph replacement facts")
        replacement = candidate
    except (HTTPException, ValueError, TypeError, KeyError):
        pass
    for node in nodes:
        job = str(node["job_id"])
        if job in found:
            facts = found[job].model_dump(mode="json")
            state = replacement.get(job)
            if state is not None:
                facts["replacement_state"] = state.state
            node["neural_execution"] = facts
        state = replacement.get(job)
        if state is not None and state.reason is not None:
            node["neural_replacement_reason"] = state.reason
    return graph


class NeuralJob(BaseModel):
    model_config=ConfigDict(extra="forbid")
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    route: Deployment
    seed: int
    state: Literal["queued","running","failed","cancelled","succeeded","reconciliation_required"]
    attempt: int
    expires_at: datetime
    longform: bool = Field(default=False, strict=True)
    video_intervals: bool = Field(default=False, strict=True)
    streaming_captions: bool = Field(default=False, strict=True)
    error: str | None
    receipt: Receipt | None
    execution: NeuralExecutionFacts | None = None
    data: str | None = Field(max_length=699052,repr=False)

    @model_validator(mode="after")
    def bound(self):
        r=self.receipt
        if (sum((self.longform, self.video_intervals, self.streaming_captions)) > 1
                or self.streaming_captions and self.route.family not in CAPTION_FAMILIES):
            raise ValueError("Expanded media profile changed")
        if ((self.state=="succeeded")!=(r is not None) or self.route.workspace!=str(self.workspace_id)
            or (r and (r.model_digest,r.revision,r.device,r.seed,r.mime)!=(
                self.route.digest,self.route.revision,self.route.device,self.seed,MIME[self.route.family]))):
            raise ValueError("Invalid generation receipt")
        if r and (r.caption_source_token is None)!=(r.caption_sha256 is None):
            raise ValueError("Incomplete source provenance")
        if self.data is not None:
            raw=base64.b64decode(self.data,validate=True)
            if not r or r.bytes!=len(raw) or sha256(raw).hexdigest()!=r.sha256:
                raise ValueError("Invalid generated bytes")
        return self


class VisionSource(BaseModel):
    title: str
    mime: Literal["image/png","image/jpeg","image/webp","image/bmp","video/mp4","video/quicktime","video/webm","video/x-matroska","audio/wav","audio/mpeg","audio/aiff","audio/flac","audio/ogg","audio/mp4","text/vtt","application/x-subrip"]
    size: int = Field(ge=1,le=4194304)
    token: str = Field(pattern="^[0-9a-f]{64}$")
    object: UUID

    @model_validator(mode="after")
    def media_size(self):
        if self.mime in SUBTITLES:
            if self.size>65536:
                raise ValueError("Caption source exceeds limit")
        elif self.size<44:
            raise ValueError("Media source is too small")
        return self


class StreamingPCMSource(VisionSource):
    mime: Literal["audio/wav", "audio/aiff"]
    size: int = Field(strict=True, ge=44, le=33554432)


class NeuralErasedAttempt(BaseModel):
    model_config=ConfigDict(extra="forbid")
    job_id: UUID
    state: Literal["history_erased"]
    attempts: int = Field(strict=True,ge=1)
    primary_holds: int = Field(strict=True,ge=0)
    delegated_holds: int = Field(strict=True,ge=0)
    confirmed_attempts: int = Field(strict=True,ge=0)

    @model_validator(mode="after")
    def evidence(self):
        if max(self.primary_holds,self.delegated_holds,self.confirmed_attempts)>self.attempts:
            raise ValueError("Invalid historical evidence")
        return self


class NeuralView(BaseModel):
    inputs: dict[str,list[str]] = Field(default_factory=lambda:SOURCES)
    presets: dict[str,list[str]] = Field(default_factory=lambda:PRESETS)
    sources: list[VisionSource] = Field(max_length=20)
    workspace_id: UUID
    actor_id: UUID
    deployments: list[Deployment]
    jobs: list[NeuralJob]
    erased_history: list[NeuralErasedAttempt] | None = None


async def capacity_view(upstream,headers,workspace,actor):
    status=await rpc(upstream,headers,"compute_availability",{"p_workspace":str(workspace)},dict)
    from capability_policy import capacity_policy
    try:
        return capacity_policy(status,workspace,actor)
    except (KeyError,TypeError,ValueError):
        raise HTTPException(502,"Current workspace compute policy is unavailable") from None


def ready_deployments(workspace,status,*,require_capacity=True):
    if "neural_media" in status["denied"]:
        return []
    return [r for r in deployments(workspace) if any(listener["route"]==r.model_dump(exclude_none=True)
            and listener.get("policy_allowed") is True
            and (not require_capacity or listener["available"] is True) for listener in status["listeners"])]


async def execute_neural(body,upstream,headers,actor):
    if body.action == "submit" and ((body.prompt in {"captions-long", "captions-stream"} and body.route.family in CAPTION_FAMILIES)
            or (body.prompt == "video-intervals" and body.route.family == "video-understanding")):
        raise HTTPException(409,"Expanded media requires a separately reviewed graph operation and aggregate resource consent")
    routes=[]
    sources=[]
    if body.action in ("list","submit") and not body.query:
        status=await capacity_view(upstream,headers,body.workspace_id,actor)
        routes=ready_deployments(body.workspace_id,status)
    if any(r.family in SOURCES for r in routes):
        sources=await rpc(upstream,headers,"vision_library",{"p_workspace":str(body.workspace_id)},list[VisionSource])
    if body.source and (body.route is None or not any(s.token==body.source and s.mime in SOURCES[body.route.family]
            and (body.route.family!="audio-filter" or (body.prompt=="extract-soundtrack")==s.mime.startswith("video/"))
            for s in sources)):
        raise HTTPException(409,"Select a current private upload")
    if body.caption_source and not any(s.token==body.caption_source and s.mime in SUBTITLES for s in sources):
        raise HTTPException(409,"Select a current private caption file")
    if body.route and body.route.family!="video-understanding" and body.caption_source is not None:
        raise HTTPException(422,"Caption sidecars require video understanding")
    if body.route and body.route not in routes:
        raise HTTPException(409,"Neural deployment changed")
    if body.query:
        jobs=await rpc(upstream,headers,"search_private_outputs",{
            "p_workspace":str(body.workspace_id),"p_query":body.query},list[NeuralJob])
    elif body.replaces is not None:
        jobs=await rpc(upstream,headers,"submit_neural_replacement",{
            "p_workspace":str(body.workspace_id),"p_previous":str(body.replaces),"p_id":str(body.id),
            "p_route":body.route.model_dump(exclude_none=True),"p_prompt":body.prompt,"p_seed":body.seed,
            "p_consent":body.consent,"p_source":body.source,"p_caption_source":body.caption_source},list[NeuralJob])
    else:
        jobs=await rpc(upstream,headers,"neural_jobs",{
            "p_workspace":str(body.workspace_id),"p_id":str(body.id) if body.id else None,
            "p_action":body.action,"p_source":body.source,"p_prompt":body.prompt,"p_seed":body.seed,"p_consent":body.consent,
            "p_route":body.route.model_dump(exclude_none=True) if body.route else None,
            "p_caption_source":body.caption_source},list[NeuralJob])
    if (len(jobs)>20 or any(row.workspace_id!=body.workspace_id or row.actor_id!=actor or
        (row.data is not None)!=(body.action=="read" and row.state=="succeeded") for row in jobs)
        or (body.action in ("read","submit") and (len(jobs)!=1 or jobs[0].id!=body.id))):
        raise HTTPException(502,"Invalid neural job scope")
    if body.action=="submit":
        if jobs[0].route!=body.route or jobs[0].seed!=body.seed:
            raise HTTPException(502,"Generation request changed")
        await signal_job()
    facts=await execution_facts(upstream,headers,body.workspace_id,[job.id for job in jobs])
    jobs=[job.model_copy(update={"execution":facts.get(str(job.id))}) for job in jobs]
    history=None
    if body.action!="read":
        try:
            candidate=await rpc(upstream,headers,"neural_erased_execution_history",{
                "p_workspace":str(body.workspace_id)},list[NeuralErasedAttempt])
            if len(candidate)<=20 and len({x.job_id for x in candidate})==len(candidate):
                history=candidate
        except (HTTPException,ValueError,TypeError):
            pass
    return NeuralView(sources=sources,workspace_id=body.workspace_id,actor_id=actor,
                      deployments=routes,jobs=jobs,erased_history=history)
