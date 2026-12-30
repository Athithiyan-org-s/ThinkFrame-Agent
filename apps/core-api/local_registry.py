"""Operator-pinned local model inventory. No dynamic origins or model paths."""
import hashlib
import json
import os
import re
from pathlib import Path
from typing import Annotated, Literal
from uuid import UUID

from execution_json import decode_execution_json
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, model_validator


class Profile(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    name: str = Field(pattern=r"^[A-Za-z0-9][A-Za-z0-9._ /-]{0,95}$")
    revision: str = Field(pattern=r"^[a-zA-Z0-9._-]{1,80}$")
    engine: Literal["llama.cpp", "transformers"]
    digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    devices: list[Literal["cpu","cuda"]] = Field(min_length=1, max_length=2)
    max_output: int = Field(ge=1,le=512)


class Grant(Profile):
    workspaces: list[str] = Field(min_length=1, max_length=100, repr=False)

    @model_validator(mode="after")
    def unique(self):
        if (len(set(self.devices)) != len(self.devices)
                or len(set(self.workspaces)) != len(self.workspaces)
                or any(str(UUID(w)) != w for w in self.workspaces)):
            raise ValueError("Invalid local model scope")
        return self


class Inventory(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    profiles: list[Grant] = Field(max_length=32)  # Empty pinned inventory retires all deployments.

    @model_validator(mode="after")
    def distinct(self):
        if len(set(p.digest for p in self.profiles)) != len(self.profiles):
            raise ValueError("Duplicate artifact")
        return self


def unique(items):
    record = {}
    for key, value in items:
        if key in record:
            raise ValueError("Duplicate inventory key")
        record[key] = value
    return record


def configured():
    return "THINKFRAME_LOCAL_REGISTRY_FILE" in os.environ or "THINKFRAME_LOCAL_REGISTRY_SHA256" in os.environ


def approved_inventory() -> Inventory:
    if not configured():
        raise ValueError("No registered inventory")
    path = Path(os.environ.get("THINKFRAME_LOCAL_REGISTRY_FILE",""))
    if not path.is_absolute() or path.is_symlink() or not path.is_file():
        raise ValueError("Missing model inventory")
    with path.open("rb") as stream:
        raw = stream.read(65537)
    if len(raw)>65536 or hashlib.sha256(raw).hexdigest()!=os.getenv("THINKFRAME_LOCAL_REGISTRY_SHA256"):
        raise ValueError("Local inventory changed")
    return Inventory.model_validate(decode_execution_json(raw))


def inventory(workspace: UUID) -> list[Profile]:
    if not configured():
        return []
    rows=approved_inventory()
    return [Profile.model_validate(row.model_dump(exclude={"workspaces"}))
            for row in rows.profiles if str(workspace) in row.workspaces]


def configured_pool():
    engine = os.getenv("THINKFRAME_LOCAL_ENGINE")
    torch = os.getenv("THINKFRAME_TORCH_POOL")
    gguf = os.getenv("THINKFRAME_GGUF_POOL")
    if (torch and engine != "transformers") or (gguf and engine != "llama.cpp"):
        raise ValueError("Invalid pool engine")
    return torch or gguf


def read_residency_record(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing residency record")
    with path.open("rb") as stream:
        raw = stream.read(1025)
    if len(raw) > 1024:
        raise ValueError("Oversized residency record")
    row = decode_execution_json(raw)
    if not isinstance(row, dict):
        raise ValueError("Invalid residency record")
    return row


def read_selection(target):
    if target.is_symlink() or not target.is_file():
        raise ValueError("Operator target required")
    with target.open("rb") as source:
        raw = source.read(66)
        stamp = os.fstat(source.fileno()).st_mtime_ns
    if not re.fullmatch(rb"[0-9a-f]{64}\n?", raw):
        raise ValueError("Invalid operator selection")
    return raw[:64].decode("ascii"), stamp


def resident_digest():
    pool = configured_pool()
    if not pool:
        return os.environ["THINKFRAME_LOCAL_ARTIFACT_SHA256"]
    allowed = pool.split(",")
    if (not configured()
            or os.environ["THINKFRAME_LOCAL_ARTIFACT_SHA256"] not in allowed
            or len(allowed) > 32 or not all(re.fullmatch("[0-9a-f]{64}", d) for d in allowed)):
        raise ValueError("Invalid model pool")
    path = Path("/run/thinkframe/residency/current.json")
    row = read_residency_record(path)
    if (not isinstance(row, dict) or row.get("engine", "transformers") != os.getenv("THINKFRAME_LOCAL_ENGINE")
            or row.get("phase") != "ready" or row.get("digest") not in allowed):
        raise ValueError("Listener transitioning")
    return row["digest"]


def permitted(profile: Profile) -> bool:
    return (profile.engine == os.getenv("THINKFRAME_LOCAL_ENGINE")
            and profile.digest == resident_digest()
            and os.getenv("THINKFRAME_LOCAL_DEVICE","cpu") in profile.devices)


class LegacyRoute(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    mode: Literal["legacy"] = "legacy"
    alias: Literal["thinkframe-local"] = "thinkframe-local"


class RegisteredRoute(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, frozen=True)
    mode: Literal["registered"] = "registered"
    alias: str
    engine: Literal["llama.cpp","transformers"]
    artifact_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    inventory_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    revision: str = Field(pattern=r"^[a-zA-Z0-9._-]{1,80}$")
    device: Literal["cpu","cuda"]
    device_identity: str
    max_output: int = Field(ge=1,le=512)

    @model_validator(mode="after")
    def bound(self):
        if self.alias != route_alias(self.engine,self.artifact_digest,self.device,self.device_identity):
            raise ValueError("Local model route identity mismatch")
        return self


ModelRoute = Annotated[LegacyRoute | RegisteredRoute, Field(discriminator="mode")]
ROUTE = TypeAdapter(ModelRoute)
GPU_ID = re.compile(r"GPU-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")


def route_alias(engine, digest, device, identity):
    if engine not in {"llama.cpp","transformers"} or not re.fullmatch(r"[0-9a-f]{64}",digest):
        raise ValueError("Invalid artifact identity")
    if not ((device=="cpu" and identity=="cpu") or
            (device=="cuda" and GPU_ID.fullmatch(identity) and identity!="GPU-00000000-0000-0000-0000-000000000000")):
        raise ValueError("Explicit local device identity required")
    return "thinkframe-local-"+digest+"-"+("llama" if engine=="llama.cpp" else "transformers")+"-"+identity


def deployment_identity():
    engine=os.environ["THINKFRAME_LOCAL_ENGINE"]
    digest=resident_digest()
    device=os.getenv("THINKFRAME_LOCAL_DEVICE","cpu")
    identity="cpu" if device=="cpu" else os.environ["THINKFRAME_GPU_UUID"]
    return engine,digest,device,identity


def active_route(workspace: UUID, maximum: int = 1) -> ModelRoute:
    if not configured():
        return LegacyRoute()
    profiles=[p for p in inventory(workspace) if permitted(p) and maximum<=p.max_output]
    if len(profiles)!=1:
        raise ValueError("Local model unavailable for this workspace or output limit")
    engine,digest,device,identity=deployment_identity()
    if profiles[0].digest != digest:
        raise ValueError("Resident model changed")
    return RegisteredRoute(alias=route_alias(engine,digest,device,identity),engine=engine,
        artifact_digest=digest,inventory_digest=os.environ["THINKFRAME_LOCAL_REGISTRY_SHA256"],
        revision=profiles[0].revision,device=device,device_identity=identity,max_output=profiles[0].max_output)


def wire_model(workspace: UUID | None = None, maximum: int = 1) -> str:
    if workspace is not None:
        return active_route(workspace,maximum).alias
    if not configured():
        return "thinkframe-local"
    return route_alias(*deployment_identity())


def specialist_identity():
    return {"alias":wire_model(),"inventory_digest":os.environ["THINKFRAME_LOCAL_REGISTRY_SHA256"] if configured() else None}



def eligible_deployment_routes():
    """Only advertise the approved workspaces of the one deployed listener.
    The worker never supplies a new artifact, device or endpoint from a job.
    """
    rows=approved_inventory()
    profiles=[p for p in rows.profiles if permitted(p)]
    if len(profiles)!=1:
        raise ValueError("No approved active deployment")
    profile=profiles[0]
    engine,digest,device,identity=deployment_identity()
    if profile.digest != digest:
        raise ValueError("Resident model changed")
    route=RegisteredRoute(alias=route_alias(engine,digest,device,identity),engine=engine,
        artifact_digest=digest,inventory_digest=os.environ["THINKFRAME_LOCAL_REGISTRY_SHA256"],
        revision=profile.revision,device=device,device_identity=identity,max_output=profile.max_output)
    return route,profile.workspaces


def objective_candidate(workspace, actor, instructions):
    """Operator-approved text specialties only. Never accept a user path or digest."""
    pool = configured_pool()
    if not pool:
        return None
    for key in ("THINKFRAME_MODEL_CATALOG_ACTORS", "THINKFRAME_SWITCH_ACTORS"):
        if str(actor) not in {x.strip() for x in os.getenv(key, "").split(",")}:
            return None
    from objective_assessment import assess_objective
    assessment = assess_objective(instructions)
    intents = {item.intent for item in assessment.deliverables if item.required}
    role = "INSTRUCTION"
    if intents & {"coding", "debugging"} or re.search(r"\b(debug|refactor|programming|python|typescript|compiler|code|sql)\b", instructions, re.I):
        role = "CODING"
    elif assessment.strategy == "assess_team" or intents & {"reasoning", "mathematics"} or re.search(r"\b(prove|proof|reasoning|derive|solve|math|equation|calculate)\b", instructions, re.I):
        role = "REASONING"
    digest = os.getenv("THINKFRAME_POOL_" + role)
    if not digest or digest not in pool.split(","):
        return None
    return next((profile for profile in inventory(workspace)
                 if profile.digest == digest and profile.engine == os.getenv("THINKFRAME_LOCAL_ENGINE")
                 and os.getenv("THINKFRAME_LOCAL_DEVICE", "cpu") in profile.devices), None)


def request_residency(workspace, actor, instructions, expected, objective, version, previous):
    import fcntl

    directory = Path("/run/thinkframe/selection")
    with (directory / ".guard").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        profile = objective_candidate(workspace, actor, instructions)
        if not profile or profile.digest != expected:
            raise PermissionError
        if resident_digest() != previous:
            raise ValueError("Source residency changed")
        issued = publish_target(directory, expected)
        stamp = (directory / "target").stat().st_mtime_ns
        ticket = transition_id(actor, workspace, objective, version, expected, stamp)
        owner = directory / "transition.json"
        if issued:
            atomic_selection(owner, json.dumps({"ticket": ticket, "previous": previous,
                                                 "stamp": stamp, "shared": False}).encode(), 0o600)
        elif owner.is_file() and not owner.is_symlink():
            binding = read_residency_record(owner)
            if binding.get("stamp") == stamp and binding.get("ticket") != ticket:
                atomic_selection(owner, json.dumps({**binding, "shared": True}).encode(), 0o600)
        return ticket


def publish_target(directory, expected):
    """Caller holds the exclusive selection lock."""
    import time

    target = directory / "target"
    current = resident_digest()
    selected, stamp = read_selection(target)
    age = time.time() - stamp / 1e9
    if selected == expected and age < 210:
        return
    if (selected != current and age < 210) or age < 30:
        raise ValueError("Transition pending")
    atomic_selection(target, expected.encode("ascii"))
    return True


def atomic_selection(target, data, mode=0o644):
    import tempfile

    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
            temporary.chmod(mode)
            temporary.replace(target)
            directory = os.open(target.parent, os.O_DIRECTORY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
        finally:
            temporary.unlink(missing_ok=True)


def transition_id(actor, workspace, objective, version, digest, stamp):
    return hashlib.sha256(f"{actor}:{workspace}:{objective}:{version}:{digest}:{stamp}".encode()).hexdigest()


def routing_subject(objective):
    """Only user-authored tasks influence switching. Never feed source snippets into routing."""
    outcomes = [item["outcome"] for item in (objective.intake or {}).get("deliverables", [])
                if item.get("required", True)]
    return "\n".join([objective.objective_text, *outcomes])


def cancel_transition(command, candidate):
    import fcntl

    directory = Path("/run/thinkframe/selection")
    target = directory / "target"
    owner = directory / "transition.json"
    with (directory / ".guard").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if owner.is_symlink() or target.is_symlink():
            raise PermissionError
        binding = read_residency_record(owner)
        selected, stamp = read_selection(target)
        if (binding.get("ticket") != command.transition_id or binding.get("shared") is not False
                or selected != candidate.digest or stamp != binding.get("stamp")):
            raise PermissionError
        previous = binding["previous"]
        if previous not in configured_pool().split(",") or not any(
                item.digest == previous and item.engine == candidate.engine
                and os.getenv("THINKFRAME_LOCAL_DEVICE", "cpu") in item.devices
                for item in inventory(command.workspace_id)):
            raise PermissionError
        state = read_residency_record(Path("/run/thinkframe/residency/current.json"))
        if state.get("phase") == "ready" and state.get("digest") == selected:
            raise ValueError("Switch already completed")
        atomic_selection(target, previous.encode("ascii"))
        return "cancellation_requested"


async def transition_status(command, actor, objective):
    from local_inference import LocalInference
    import hmac

    workspace = command.workspace_id
    candidate = objective_candidate(workspace, actor, routing_subject(objective))
    if not candidate:
        raise PermissionError
    target = Path("/run/thinkframe/selection/target")
    selected, stamp = read_selection(target)
    if selected != candidate.digest:
        return "superseded"
    expected = transition_id(actor, workspace, command.objective_id, objective.version, candidate.digest, stamp)
    if not hmac.compare_digest(command.transition_id, expected):
        return "superseded"
    if command.cancel:
        return cancel_transition(command, candidate)
    path = Path("/run/thinkframe/residency/current.json")
    row = read_residency_record(path)
    if not isinstance(row, dict) or row.get("engine") != candidate.engine:
        raise ValueError("Supervisor changed")
    if row.get("selection_ns") != stamp:
        return "requested"
    phase = row.get("phase")
    if phase == "ready":
        if row.get("digest") != candidate.digest:
            return "restored"
        route = active_route(workspace)
        if route.artifact_digest != candidate.digest:
            return "superseded"
        profile = await LocalInference().listener_profile(route.alias)
        if target.stat().st_mtime_ns != stamp:
            return "superseded"
        return "ready" if profile and active_route(workspace) == route else "loading"
    if phase in ("loading", "draining", "exited", "starting"):
        return "draining" if phase == "draining" else "loading"
    return "failed"
