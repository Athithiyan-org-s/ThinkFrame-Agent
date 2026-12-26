"""Independent child-side checks of a fixed offline training dispatch."""
import hashlib
import importlib.metadata
import json
import os
from datetime import datetime, timezone

from provenance import HEX, object_pairs


def bind_training(args):
    path = args.managed_contract
    if path.is_symlink() or not path.is_file() or path.resolve() != path or path.stat().st_size > 32768:
        raise ValueError("Private managed training contract required")
    raw = path.read_bytes()
    data = json.loads(raw, object_pairs_hook=object_pairs)
    profile = data["profile"]
    canonical = json.dumps(profile, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()
    if (data["schema"] != "thinkframe.training-dispatch.v1" or data["dispatch_authorized"] is not True
            or profile["approved_for_training"] is not True or hashlib.sha256(canonical).hexdigest() != data["profile_sha256"]
            or not HEX.fullmatch(data["registry_sha256"]) or not HEX.fullmatch(data["decision_digest"])):
        raise ValueError("Managed training contract changed")
    def local_record(name):
        record_path = path.parent / name
        if record_path.is_symlink() or not record_path.is_file() or record_path.stat().st_size > 32768:
            raise ValueError("Durable training preparation unavailable")
        return json.loads(record_path.read_bytes(), object_pairs_hook=object_pairs)

    proof = data["preparation"]
    preview = {**data, "dispatch_authorized": False, "preparation": None}
    serialize = lambda value: json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()
    if (not isinstance(proof, dict) or proof.get("schema") != "thinkframe.training-preparation.v1"
            or proof.get("dispatch_sha256") != hashlib.sha256(serialize(preview)).hexdigest()
            or local_record("prepared.json") != {"dispatch": preview, "preparation": proof}
            or local_record("started.json") != {"preparation_id": proof.get("preparation_id"),
                "dispatch_sha256": hashlib.sha256(serialize(data)).hexdigest()}):
        raise ValueError("Prepared training attempt changed")
    expected = {"mode": args.mode, "labels": args.labels, "epochs": args.epochs, "batch_size": args.batch_size,
        "max_steps": args.max_steps, "max_seconds": args.max_seconds, "last_blocks": args.last_blocks,
        "save_resume_state": args.save_resume_state, "model_manifest_sha256": args.model_manifest_sha256,
        "dataset_manifest_sha256": args.dataset_manifest_sha256, "dataset_sha256": args.dataset_sha256,
        "resume_manifest_sha256": args.resume_manifest_sha256}
    if any(profile.get(key) != value for key, value in expected.items()):
        raise ValueError("Training arguments differ from the reviewed profile")
    base = args.model_dir.parent
    if (str(base) != "/inputs/profiles/" + profile["id"] or base.resolve() != base
            or args.dataset != base / "dataset.jsonl" or args.model_manifest != base / "model-manifest.json"
            or args.dataset_manifest != base / "dataset-manifest.json"
            or args.resume is not None and args.resume != base / "resume"
            or str(path.parent) != "/outputs/" + data["job_id"] + "/" + str(data["fence"])
            or args.output != path.parent / "output" or args.checkpoints != path.parent / "checkpoints"):
        raise ValueError("Training file destination changed")
    device = "cpu" if args.device == "cpu" else os.getenv("THINKFRAME_GPU_UUID")
    if device != profile["device"] or args.device == "cuda" and args.gpu_memory_mib != profile["memory_mib"]:
        raise ValueError("Training device contract changed")
    if args.device == "cuda":
        ceiling = int(os.environ.get("THINKFRAME_TRAINING_GPU_MEMORY_MIB", "0"))
        if not 512 <= ceiling <= 32768 or profile["memory_mib"] > ceiling:
            raise ValueError("Training profile exceeds the reviewed accelerator ceiling")
    data["contract_sha256"] = hashlib.sha256(raw).hexdigest()
    current_training(args, data)
    return data


def current_training(args, managed):
    # This local recheck is independent from the broker heartbeat. The
    # supervisor kills the child when its authorizing socket disappears.
    now = datetime.now(timezone.utc)
    if now >= min(datetime.fromisoformat(managed["deadline"]), datetime.fromisoformat(managed["profile"]["expires_at"])):
        raise RuntimeError("Training authorization expired")
    path = args.managed_contract
    if path.is_symlink() or path.stat().st_size > 32768 or hashlib.sha256(path.read_bytes()).hexdigest() != managed["contract_sha256"]:
        raise RuntimeError("Training authorization changed")


def approved_runtime(managed, model, runtime):
    profile = managed["profile"]
    versions = {name: importlib.metadata.version(name) for name in ("torch", "transformers", "safetensors")}
    if (versions != profile["runtime"] or runtime["torch"] != profile["runtime"]["torch"]
            or runtime["transformers"] != profile["runtime"]["transformers"]
            or model["model_id"] != profile["model_id"] or model["revision"] != profile["model_revision"]):
        raise ValueError("Training source or runtime identity changed")


def storage_admission(args, managed, model):
    # Reserve complete weights at each retained epoch and final publication,
    # tokenizer/config output, bounded serialization headers, and fixed AdamW
    # accumulator snapshots. This complements the supervisor's live disk bound
    # and deployment filesystem quota; a file-size rlimit alone is not a quota.
    weights = sum(t.numel() * t.element_size() for t in model.state_dict().values())
    metadata = sum(p.stat().st_size for p in args.model_dir.iterdir() if not p.name.endswith(".safetensors"))
    per_copy = weights + metadata * 2 + 32 * 1024 * 1024
    state = min(1024**3, sum(p.numel() * 8 for p in model.parameters() if p.requires_grad) + 16 * 1024 * 1024)
    required = per_copy * (args.epochs + 1) + (state * args.epochs if args.save_resume_state else 0) + 1048576
    if required > managed["profile"]["storage_bytes"]:
        raise ValueError("Training artifacts exceed the approved storage ceiling")
