"""Disconnected supervisor for exact operator-approved training profiles.

The networked broker owns PostgreSQL authorization. This process owns only a
fixed Unix socket, approved read-only files and private per-attempt outputs.
It never downloads, promotes, activates or overwrites a training attempt.
"""
import asyncio
import ctypes
import fcntl
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import resource
import shutil
import signal
import stat
import subprocess
import time
from datetime import datetime, timezone
from uuid import UUID, uuid4

from provenance import HEX, approved_dataset, read_manifest, object_pairs
from checkpoint import write_manifest


SOCKET = Path("/run/thinkframe/training/trainer.sock")
INVENTORY = Path("/run/thinkframe/training.json")
INPUTS = Path("/inputs/profiles")
OUTPUTS = Path("/outputs")
MAX_WIRE = 32768


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def stamp():
    return datetime.now(timezone.utc).isoformat()


def safe_file(path, maximum):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ValueError("Regular private file required")
        data = stream.read(maximum + 1)
    if len(data) > maximum:
        raise ValueError("Private record exceeds bound")
    return data


def private_directory(path):
    if path.is_symlink() or not path.is_dir() or path.resolve() != path:
        raise ValueError("Canonical private directory required")
    return path


def inventory():
    expected = os.environ.get("THINKFRAME_TRAINING_REGISTRY_SHA256", "")
    if not HEX.fullmatch(expected):
        raise ValueError("Pinned training registry required")
    raw = safe_file(INVENTORY, 131072)
    if hashlib.sha256(raw).hexdigest() != expected:
        raise ValueError("Training registry changed")
    document = json.loads(raw, object_pairs_hook=object_pairs)
    if not isinstance(document, dict) or set(document) != {"profiles"} or not isinstance(document["profiles"], list) or not 1 <= len(document["profiles"]) <= 16:
        raise ValueError("Invalid training registry")
    profiles = {}
    profile_ids = set()
    for row in document["profiles"]:
        if not isinstance(row, dict) or set(row) != {"sha256", "profile"}:
            raise ValueError("Invalid registered profile")
        sha, profile = row["sha256"], row["profile"]
        if not isinstance(profile, dict) or hashlib.sha256(canonical(profile)).hexdigest() != sha or sha in profiles:
            raise ValueError("Training profile digest changed")
        if (profile.get("schema") != "thinkframe.training-profile.v1" or profile.get("approved_for_training") is not True
                or len(canonical(profile)) > 8192):
            raise ValueError("Explicit training approval required")
        for key in ("id", "workspace_id", "actor_id"):
            if str(UUID(profile[key])) != profile[key]:
                raise ValueError("Exact training scope required")
        if profile["id"] in profile_ids:
            raise ValueError("Duplicate training profile identity")
        profile_ids.add(profile["id"])
        for key in ("model_manifest_sha256", "dataset_manifest_sha256", "dataset_sha256"):
            if not HEX.fullmatch(profile[key]):
                raise ValueError("Approved source digest required")
        expiry = datetime.fromisoformat(profile["expires_at"])
        if expiry.tzinfo is None:
            raise ValueError("Training approval expiration required")
        limits = {"labels": (2, 32), "epochs": (1, 3), "batch_size": (1, 8), "max_steps": (1, 15000),
                  "max_seconds": (30, 7200), "memory_mib": (512, 32768),
                  "storage_bytes": (1048576, 34359738368), "retention_hours": (24, 168)}
        if any(type(profile.get(key)) is not int or not low <= profile[key] <= high for key, (low, high) in limits.items()):
            raise ValueError("Training resource ceiling required")
        if (profile.get("mode") not in ("classification", "causal-lm") or type(profile.get("save_resume_state")) is not bool
                or profile.get("last_blocks") is not None and (type(profile["last_blocks"]) is not int or not 1 <= profile["last_blocks"] <= 8)):
            raise ValueError("Unsupported training profile")
        if profile.get("resume_manifest_sha256") is not None and not HEX.fullmatch(profile["resume_manifest_sha256"]):
            raise ValueError("Exact resume source required")
        profiles[sha] = profile
    return expected, profiles


def mounted(profile):
    device = os.getenv("THINKFRAME_TRAINING_DEVICE", "cpu")
    if device != profile["device"] or (device != "cpu" and os.getenv("THINKFRAME_GPU_UUID") != device):
        return False
    host_memory = int(os.environ.get("THINKFRAME_TRAINING_HOST_MEMORY_MIB", "12288"))
    if not 512 <= host_memory <= 32768 or device == "cpu" and profile["memory_mib"] > host_memory:
        return False
    if device != "cpu":
        gpu_memory = int(os.environ.get("THINKFRAME_TRAINING_GPU_MEMORY_MIB", "0"))
        if not 512 <= gpu_memory <= 32768 or profile["memory_mib"] > gpu_memory:
            return False
    if profile["runtime"] != {name: importlib.metadata.version(name) for name in ("torch", "transformers", "safetensors")}:
        return False
    base = private_directory(INPUTS / profile["id"])
    private_directory(base / "model")
    model = read_manifest(base / "model-manifest.json", profile["model_manifest_sha256"])
    approved_dataset(base / "dataset-manifest.json", profile["dataset_manifest_sha256"], profile["dataset_sha256"])
    if model.get("model_id") != profile["model_id"] or model.get("revision") != profile["model_revision"]:
        return False
    if profile["resume_manifest_sha256"]:
        private_directory(base / "resume")
        read_manifest(base / "resume" / "checkpoint-manifest.json", profile["resume_manifest_sha256"])
    dataset = base / "dataset.jsonl"
    return not dataset.is_symlink() and dataset.is_file() and dataset.stat().st_size <= 16 * 1024 * 1024


def stored_bytes(directory, maximum_files=600):
    total = 0
    count = 0
    for parent, dirs, files in os.walk(directory, followlinks=False):
        for name in dirs + files:
            path = Path(parent) / name
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode) or not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode)):
                raise ValueError("Unexpected training output")
            if stat.S_ISREG(info.st_mode):
                total += info.st_size
            count += 1
            if count > maximum_files:
                raise ValueError("Training output file limit")
    return total


def child_limits(profile, parent):
    # A parent crash kills the exact child; the container init reaps orphans.
    libc = ctypes.CDLL(None, use_errno=True)
    if os.getppid() != parent or libc.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
        raise RuntimeError("Training parent-death protection unavailable")
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_NOFILE, (512, 512))
    resource.setrlimit(resource.RLIMIT_FSIZE, (profile["storage_bytes"], profile["storage_bytes"]))
    if profile["device"] == "cpu":
        memory = profile["memory_mib"] * 1024**2
        resource.setrlimit(resource.RLIMIT_AS, (memory, memory))
    seconds = profile["max_seconds"] * 4 + 30
    resource.setrlimit(resource.RLIMIT_CPU, (seconds, seconds))


def arguments(profile, attempt):
    base = INPUTS / profile["id"]
    command = ["python", "/app/train.py", "--model-dir", str(base / "model"),
        "--model-manifest", str(base / "model-manifest.json"), "--model-manifest-sha256", profile["model_manifest_sha256"],
        "--dataset", str(base / "dataset.jsonl"), "--dataset-sha256", profile["dataset_sha256"],
        "--dataset-manifest", str(base / "dataset-manifest.json"), "--dataset-manifest-sha256", profile["dataset_manifest_sha256"],
        "--approved-data", "--mode", profile["mode"], "--labels", str(profile["labels"]),
        "--epochs", str(profile["epochs"]), "--batch-size", str(profile["batch_size"]),
        "--max-steps", str(profile["max_steps"]), "--max-seconds", str(profile["max_seconds"]),
        "--device", "cpu" if profile["device"] == "cpu" else "cuda", "--gpu-memory-mib", "0" if profile["device"] == "cpu" else str(profile["memory_mib"]),
        "--output", str(attempt / "output"), "--checkpoints", str(attempt / "checkpoints"),
        "--managed-contract", str(attempt / "dispatch.json")]
    if profile["last_blocks"] is not None:
        command += ["--last-blocks", str(profile["last_blocks"])]
    if profile["save_resume_state"]:
        command += ["--save-resume-state"]
    if profile["resume_manifest_sha256"]:
        command += ["--resume", str(base / "resume"), "--resume-manifest-sha256", profile["resume_manifest_sha256"]]
    return command


def validate_release(receipt, dispatch):
    if (not isinstance(receipt, dict) or receipt.get("schema") != "thinkframe.training-receipt.v1"
            or receipt.get("process_reaped") is not True or receipt.get("activated") is not False
            or type(receipt.get("fence")) is not int or receipt.get("device") != dispatch["profile"]["device"]
            or any(receipt.get(key) != dispatch[key] for key in
                   ("job_id", "workspace_id", "actor_id", "fence", "profile_sha256", "registry_sha256"))):
        raise ValueError("Incomplete training receipt")


class Trainer:
    def __init__(self):
        self.lock = asyncio.Lock()
        self.unreleased = False
        self.shutting_down = False
        self.connections = set()
        self.supervisor_id = str(uuid4())
        self.prepared = {}
        mounted_root = private_directory(OUTPUTS).stat()
        self.storage_identity = (mounted_root.st_dev, mounted_root.st_ino)

    def current_storage(self):
        mounted_root = private_directory(OUTPUTS).stat()
        if (mounted_root.st_dev, mounted_root.st_ino) != self.storage_identity:
            raise ValueError("Training output storage changed")

    def request(self, value, registry, profiles):
        if not isinstance(value, dict) or set(value) != {"action", "dispatch"} or value["action"] not in ("prepare", "run", "receipt", "erase"):
            raise ValueError("Invalid training command")
        d = value["dispatch"]
        fields = {"schema", "job_id", "workspace_id", "actor_id", "fence", "profile_sha256", "registry_sha256",
                  "profile", "deadline", "retained_until", "decision_digest", "dispatch_authorized", "preparation"}
        if not isinstance(d, dict) or set(d) != fields or d["schema"] != "thinkframe.training-dispatch.v1":
            raise ValueError("Exact dispatch contract required")
        profile = profiles.get(d["profile_sha256"])
        preparing = value["action"] == "prepare"
        if (profile is None or d["registry_sha256"] != registry or canonical(profile) != canonical(d["profile"])
                or d["dispatch_authorized"] is not (not preparing)):
            raise ValueError("Unregistered training dispatch")
        if (d["workspace_id"], d["actor_id"]) != (profile["workspace_id"], profile["actor_id"]):
            raise ValueError("Training caller changed")
        if str(UUID(d["job_id"])) != d["job_id"] or type(d["fence"]) is not int or not 1 <= d["fence"] <= 9007199254740991:
            raise ValueError("Invalid attempt identity")
        if not HEX.fullmatch(d["decision_digest"]):
            raise ValueError("Missing training decision")
        if preparing:
            if d["preparation"] is not None:
                raise ValueError("Training preparation already supplied")
        else:
            proof = d["preparation"]
            keys = {"schema", "job_id", "workspace_id", "actor_id", "fence", "profile_sha256", "registry_sha256",
                    "decision_digest", "dispatch_sha256", "preparation_id", "supervisor_id", "prepared_at"}
            preview = {**d, "dispatch_authorized": False, "preparation": None}
            if (not isinstance(proof, dict) or set(proof) != keys
                    or proof["schema"] != "thinkframe.training-preparation.v1"
                    or any(proof[key] != d[key] for key in ("job_id", "workspace_id", "actor_id", "fence",
                        "profile_sha256", "registry_sha256", "decision_digest"))
                    or proof["dispatch_sha256"] != hashlib.sha256(canonical(preview)).hexdigest()
                    or any(str(UUID(proof[key])) != proof[key] for key in ("preparation_id", "supervisor_id"))
                    or datetime.fromisoformat(proof["prepared_at"]).tzinfo is None):
                raise ValueError("Training preparation binding changed")
        return d, profile

    def retained_preparation(self, attempt, d):
        private_directory(attempt)
        record = json.loads(safe_file(attempt / "prepared.json", MAX_WIRE), object_pairs_hook=object_pairs)
        if record != {"dispatch": {**d, "dispatch_authorized": False, "preparation": None},
                      "preparation": d["preparation"]}:
            raise ValueError("Retained training preparation changed")

    def expire_preparations(self):
        # This only closes tokens still held by this live supervisor. A
        # preparation found on disk after restart remains unresolved.
        for name, proof in tuple(self.prepared.items()):
            attempt = Path(name)
            try:
                saved = json.loads(safe_file(attempt / "prepared.json", MAX_WIRE), object_pairs_hook=object_pairs)
                preview = saved["dispatch"]
                if saved["preparation"] != proof:
                    raise ValueError("Training preparation changed")
                if datetime.fromisoformat(preview["deadline"]) <= datetime.now(timezone.utc):
                    self.retained(attempt, {**preview, "dispatch_authorized": True, "preparation": proof},
                                  preview["profile"], "receipt")
            except (ValueError, KeyError, TypeError, OSError):
                # Lost storage cannot be turned into a release receipt.
                self.prepared.pop(name, None)

    def prepare(self, root, attempt, d, profile):
        if (not mounted(profile) or min(datetime.fromisoformat(d["deadline"]), datetime.fromisoformat(profile["expires_at"]))
                <= datetime.now(timezone.utc)):
            raise ValueError("Training deployment or deadline changed")
        if attempt.exists():
            private_directory(attempt)
            saved = json.loads(safe_file(attempt / "prepared.json", MAX_WIRE), object_pairs_hook=object_pairs)
            if (saved.get("dispatch") == d and self.prepared.get(str(attempt)) == saved.get("preparation")
                    and not any((attempt / name).exists() for name in ("started.json", "refused.json", "erased.json", "receipt.json"))):
                return {"preparation": saved["preparation"]}
            raise ValueError("Training preparation cannot be reused")
        if len(self.prepared) >= 32:
            raise ValueError("Training preparation capacity unavailable")
        if not root.exists():
            root.mkdir(mode=0o700)
        private_directory(root)
        attempt.mkdir(mode=0o700, exist_ok=False)
        proof = {"schema": "thinkframe.training-preparation.v1", **{key: d[key] for key in (
            "job_id", "workspace_id", "actor_id", "fence", "profile_sha256", "registry_sha256", "decision_digest")},
            "dispatch_sha256": hashlib.sha256(canonical(d)).hexdigest(), "preparation_id": str(uuid4()),
            "supervisor_id": self.supervisor_id, "prepared_at": stamp()}
        write_once(attempt / "prepared.json", {"dispatch": d, "preparation": proof})
        sync_directory(root)
        sync_directory(OUTPUTS)
        # Only this live supervisor may attest that this preparation has never
        # been consumed. Restarts or restored storage do not restore the token.
        self.prepared[str(attempt)] = proof
        return {"preparation": proof}

    def retained(self, attempt, d, profile, action):
        if not attempt.exists():
            return {"status": "unresolved"}
        private_directory(attempt.parent)
        private_directory(attempt)
        tombstone = attempt / "erased.json"
        private_records = ("prepared.json", "prepared.json.pending", "dispatch.json", "dispatch.json.pending",
                           "started.json", "started.json.pending", "refused.json", "refused.json.pending",
                           "receipt.json", "receipt.json.pending")
        if tombstone.exists():
            erased = json.loads(safe_file(tombstone, 2048), object_pairs_hook=object_pairs)
            expected = {"job_id": d["job_id"], "fence": d["fence"], "erased": True,
                        "dispatch_sha256": hashlib.sha256(canonical(d)).hexdigest()}
            if (canonical(erased) != canonical(expected)
                    or any(os.path.lexists(attempt / name) for name in ("output", "checkpoints"))):
                raise ValueError("Training erasure identity changed")
            for name in private_records:
                (attempt / name).unlink(missing_ok=True)
            sync_directory(attempt)
            return {"erased": True, "job_id": d["job_id"], "fence": d["fence"]}
        self.retained_preparation(attempt, d)
        receipt_path = attempt / "receipt.json"
        pending = attempt / "receipt.json.pending"
        if not receipt_path.exists() and pending.exists():
            saved_receipt = json.loads(safe_file(pending, 8192), object_pairs_hook=object_pairs)
            validate_release(saved_receipt, d)
            descriptor = os.open(pending, os.O_RDONLY | os.O_NOFOLLOW)
            try:
                os.fsync(descriptor)
            finally:
                os.close(descriptor)
            pending.replace(receipt_path)
            sync_directory(attempt)
        if not receipt_path.exists():
            if (self.prepared.get(str(attempt)) != d["preparation"]
                    or any((attempt / name).exists() for name in ("started.json", "started.json.pending", "dispatch.json", "dispatch.json.pending"))):
                return {"status": "unresolved"}
            self.prepared.pop(str(attempt))
            # Persist refusal before a terminal receipt; every later run must
            # find the original unused token as well as the retained marker.
            write_once(attempt / "refused.json", {"preparation_id": d["preparation"]["preparation_id"],
                "dispatch_sha256": hashlib.sha256(canonical(d)).hexdigest()})
            now = stamp()
            write_once(receipt_path, {"schema": "thinkframe.training-receipt.v1", "job_id": d["job_id"], "fence": d["fence"],
                "workspace_id": d["workspace_id"], "actor_id": d["actor_id"], "profile_sha256": d["profile_sha256"],
                "registry_sha256": d["registry_sha256"], "device": profile["device"], "outcome": "not_started",
                "started_at": now, "finished_at": now, "elapsed_ms": 0, "child_cpu_ms": 0,
                "storage_bytes": stored_bytes(attempt), "process_reaped": True, "training_manifest_sha256": None,
                "checkpoints": [], "activated": False})
        receipt = json.loads(safe_file(receipt_path, 8192), object_pairs_hook=object_pairs)
        validate_release(receipt, d)
        if action == "erase":
            for name in ("output", "checkpoints"):
                target = attempt / name
                if os.path.lexists(target):
                    private_directory(target)
                    stored_bytes(target)
                    shutil.rmtree(target)
            write_once(tombstone, {"job_id": d["job_id"], "fence": d["fence"], "erased": True,
                "dispatch_sha256": hashlib.sha256(canonical(d)).hexdigest()})
            for name in private_records:
                (attempt / name).unlink(missing_ok=True)
            sync_directory(attempt)
            return {"erased": True, "job_id": d["job_id"], "fence": d["fence"]}
        return {"receipt": receipt}

    async def connection(self, reader, writer):
        task = asyncio.current_task()
        self.connections.add(task)
        try:
            async with asyncio.timeout(5):
                size = int.from_bytes(await reader.readexactly(4), "big")
                registry, profiles = inventory()
                self.current_storage()
                if size == 0:
                    if not self.lock.locked():
                        self.expire_preparations()
                    available = []
                    for sha, profile in profiles.items():
                        try:
                            if datetime.fromisoformat(profile["expires_at"]) > datetime.now(timezone.utc) and mounted(profile):
                                available.append(sha)
                        except (OSError, ValueError, KeyError, TypeError):
                            continue
                    await self.send(writer, {"registry_sha256": registry, "profiles": available,
                        "process_release_confirmed": not self.unreleased and not self.shutting_down, "activated": False})
                    return
                if not 1 <= size <= MAX_WIRE:
                    raise ValueError("Training request exceeds bound")
                value = json.loads(await reader.readexactly(size), object_pairs_hook=object_pairs)
                d, profile = self.request(value, registry, profiles)
            root = OUTPUTS / d["job_id"]
            attempt = root / str(d["fence"])
            if value["action"] in ("receipt", "erase"):
                if self.lock.locked():
                    await self.send(writer, {"status": "busy"})
                    return
                async with self.lock:
                    self.current_storage()
                    await self.send(writer, self.retained(attempt, d, profile, value["action"]))
                return
            if self.lock.locked() or self.unreleased or self.shutting_down:
                await self.send(writer, {"status": "busy"})
                return
            async with self.lock:
                self.current_storage()
                if value["action"] == "prepare":
                    await self.send(writer, self.prepare(root, attempt, d, profile))
                    return
                private_directory(root)
                self.retained_preparation(attempt, d)
                if (self.prepared.get(str(attempt)) != d["preparation"]
                        or any((attempt / name).exists() for name in ("started.json", "started.json.pending", "refused.json",
                            "refused.json.pending", "erased.json", "receipt.json", "receipt.json.pending", "dispatch.json"))):
                    raise ValueError("Training preparation already consumed or unresolved")
                self.prepared.pop(str(attempt))
                write_once(attempt / "started.json", {"preparation_id": d["preparation"]["preparation_id"],
                    "dispatch_sha256": hashlib.sha256(canonical(d)).hexdigest()})
                (attempt / "checkpoints").mkdir(mode=0o700)
                write_once(attempt / "dispatch.json", d)
                receipt = await self.run(reader, profile, d, attempt)
                if receipt is not None:
                    await self.send(writer, {"receipt": receipt})
        except (ValueError, KeyError, TypeError, OSError, TimeoutError, asyncio.IncompleteReadError):
            try:
                await self.send(writer, {"status": "unavailable"})
            except (OSError, ConnectionError):
                pass
        finally:
            writer.close()
            self.connections.discard(task)

    async def send(self, writer, value):
        raw = canonical(value)
        if len(raw) > MAX_WIRE:
            raise ValueError("Training receipt exceeds bound")
        writer.write(len(raw).to_bytes(4, "big") + raw)
        await writer.drain()

    async def run(self, reader, profile, d, attempt):
        started = time.monotonic()
        begin = stamp()
        cpu_before = resource.getrusage(resource.RUSAGE_CHILDREN)
        process = None
        disconnected = asyncio.create_task(reader.read(1))
        outcome = "failed"
        released = True
        try:
            if (not mounted(profile) or min(datetime.fromisoformat(d["deadline"]),
                    datetime.fromisoformat(profile["expires_at"])) <= datetime.now(timezone.utc)):
                raise ValueError("Training deployment or deadline changed")
            storage = int(os.environ.get("THINKFRAME_TRAINING_STORAGE_ROOT_BYTES", "34359738368"))
            current_size = stored_bytes(attempt)
            if (not 1048576 <= storage <= 137438953472
                    or stored_bytes(OUTPUTS, 20000) - current_size + profile["storage_bytes"] > storage
                    or shutil.disk_usage(OUTPUTS).free < profile["storage_bytes"] - current_size):
                raise ValueError("Training storage capacity unavailable")
            parent = os.getpid()
            process = subprocess.Popen(arguments(profile, attempt), stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True,
                start_new_session=True, preexec_fn=lambda: child_limits(profile, parent))
            end = min(started + profile["max_seconds"], started + max(0,
                (datetime.fromisoformat(d["deadline"]) - datetime.now(timezone.utc)).total_seconds() - 3))
            while process.poll() is None:
                self.current_storage()
                if self.shutting_down:
                    outcome = "interrupted"
                    break
                if disconnected.done():
                    outcome = "cancelled" if disconnected.result() == b"c" else "interrupted"
                    break
                if time.monotonic() >= end:
                    outcome = "deadline_exceeded"
                    break
                if stored_bytes(attempt) > profile["storage_bytes"]:
                    outcome = "storage_limit"
                    break
                current_registry, current_profiles = inventory()
                if current_registry != d["registry_sha256"] or current_profiles.get(d["profile_sha256"]) != profile:
                    outcome = "cancelled"
                    break
                await asyncio.sleep(0.25)
            else:
                outcome = "succeeded" if process.returncode == 0 else "failed"
        except (ValueError, OSError, KeyError, TypeError):
            outcome = "failed"
        finally:
            disconnected.cancel()
            if process is not None:
                # Kill the whole exact process group even after the leader
                # exits; a successful leader cannot leave a descendant active.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                stop = time.monotonic() + 5
                while process.poll() is None and time.monotonic() < stop:
                    await asyncio.sleep(0.05)
                released = process.poll() is not None
                if released:
                    try:
                        os.killpg(process.pid, 0)
                    except ProcessLookupError:
                        pass
                    else:
                        released = False
            if not released:
                self.unreleased = True
        if not released:
            return None
        self.current_storage()
        cpu_after = resource.getrusage(resource.RUSAGE_CHILDREN)
        checkpoints = []
        for epoch in range(1, 4):
            manifest = attempt / "checkpoints" / f"epoch-{epoch}" / "checkpoint-manifest.json"
            if manifest.exists():
                try:
                    private_directory(manifest.parent)
                    raw = safe_file(manifest, 65536)
                    record = json.loads(raw, object_pairs_hook=object_pairs)
                    if (record.get("complete") is not False or record.get("epoch") != epoch
                            or type(record.get("steps")) is not int or not 1 <= record["steps"] <= profile["max_steps"]
                            or record.get("dataset_sha256") != profile["dataset_sha256"]
                            or record.get("base_model_manifest_sha256") != profile["model_manifest_sha256"]):
                        raise ValueError("Checkpoint provenance changed")
                    checkpoints.append({"epoch": epoch, "steps": record["steps"],
                        "manifest_sha256": hashlib.sha256(raw).hexdigest(), "resumable": "resume" in record})
                except (OSError, ValueError, TypeError, KeyError):
                    outcome = "failed"
        final = None
        if outcome == "succeeded":
            try:
                private_directory(attempt / "output")
                raw = safe_file(attempt / "output" / "training-manifest.json", 65536)
                record = json.loads(raw, object_pairs_hook=object_pairs)
                if (record.get("complete") is not True or record.get("dataset_sha256") != profile["dataset_sha256"]
                        or record.get("base_model_manifest_sha256") != profile["model_manifest_sha256"]
                        or record.get("epoch") != profile["epochs"]):
                    raise ValueError("Training result provenance changed")
                final = hashlib.sha256(raw).hexdigest()
            except (OSError, ValueError, TypeError, KeyError):
                outcome = "failed"
        try:
            size = stored_bytes(attempt)
        except (ValueError, OSError):
            size, outcome, final = None, "failed", None
        if size is not None and size > profile["storage_bytes"]:
            outcome, final = "storage_limit", None
        if datetime.now(timezone.utc) > min(datetime.fromisoformat(d["deadline"]), datetime.fromisoformat(profile["expires_at"])):
            outcome, final = "deadline_exceeded", None
        receipt = {"schema": "thinkframe.training-receipt.v1", "job_id": d["job_id"], "fence": d["fence"],
            "workspace_id": d["workspace_id"], "actor_id": d["actor_id"], "profile_sha256": d["profile_sha256"],
            "registry_sha256": d["registry_sha256"], "device": profile["device"], "outcome": outcome,
            "started_at": begin, "finished_at": stamp(), "elapsed_ms": round((time.monotonic()-started)*1000),
            "child_cpu_ms": round(((cpu_after.ru_utime+cpu_after.ru_stime)-(cpu_before.ru_utime+cpu_before.ru_stime))*1000),
            "storage_bytes": size, "process_reaped": True, "training_manifest_sha256": final,
            "checkpoints": checkpoints, "activated": False}
        write_once(attempt / "receipt.json", receipt)
        return receipt


def write_once(path, value):
    if path.exists():
        if json.loads(safe_file(path, MAX_WIRE), object_pairs_hook=object_pairs) != value:
            raise ValueError("Immutable training record conflict")
        return
    write_manifest(path, value)
    sync_directory(path.parent)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


async def main():
    os.umask(0o077)
    private_directory(OUTPUTS)
    private_directory(INPUTS)
    private_directory(SOCKET.parent)
    inventory()
    lease = os.open(SOCKET.parent / "supervisor.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if SOCKET.exists():
        if not stat.S_ISSOCK(SOCKET.lstat().st_mode):
            raise ValueError("Invalid training socket")
        SOCKET.unlink()
    trainer = Trainer()
    server = await asyncio.start_unix_server(trainer.connection, path=SOCKET, limit=MAX_WIRE+4)
    os.chmod(SOCKET, 0o600)
    stop = asyncio.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    async with server:
        await stop.wait()
        trainer.shutting_down = True
        server.close()
        await server.wait_closed()
        pending = tuple(trainer.connections)
        if pending:
            done, remaining = await asyncio.wait(pending, timeout=8)
            for task in remaining:
                task.cancel()
            # Forced termination never writes a guessed release receipt.


if __name__ == "__main__":
    asyncio.run(main())
