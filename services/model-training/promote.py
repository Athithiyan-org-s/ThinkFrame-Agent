"""Copy explicitly approved completed training output to a local inference bundle.

This tool does not load a model, execute training, activate inference, download
anything, or grant licensing/consent approval. The operator supplies an
independently reviewed, digest-pinned promotion record.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path

from provenance import HEX, NAME, MAX_MODEL, bounded_text, check_files, object_pairs, read_manifest

TRAINING_MANIFEST = "training-manifest.json"
MAX_CONFIG = 1024 * 1024
ALLOWED = {".json", ".safetensors", ".model", ".txt", ".jinja", ".tiktoken", ".md"}


def checked_json(path, limit):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Regular artifact required")
    with path.open("rb") as stream:
        raw = stream.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("JSON artifact exceeds bound")
    value = json.loads(raw, object_pairs_hook=object_pairs)
    if not isinstance(value, dict):
        raise ValueError("Expected JSON object")
    return value


def training_record(directory, digest):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError("Completed private training directory required")
    record = read_manifest(directory / TRAINING_MANIFEST, digest)
    required = {
        "mode", "dataset_sha256", "dataset_manifest_sha256",
        "base_model_manifest_sha256", "base_model_id", "base_revision", "license",
        "examples", "epoch", "steps", "device", "complete", "artifacts",
        "mean_holdout_loss", "elapsed_seconds",
    }
    optional = {"resumed_from_sha256", "resumed_epoch", "last_blocks"}
    if "last_blocks" in record and (type(record["last_blocks"]) is not int or not 1<=record["last_blocks"]<=8):
        raise ValueError("Invalid fine-tuning profile")
    if not required <= record.keys() or record.keys() - required - optional:
        raise ValueError("Unknown or incomplete training record")
    if record["complete"] is not True or record["mode"] != "causal-lm":
        raise ValueError("Only completed causal language models can enter chat inference")
    if record["device"] not in {"cpu", "cuda"}:
        raise ValueError("Invalid training device")
    for name in ("dataset_sha256", "dataset_manifest_sha256", "base_model_manifest_sha256"):
        if not isinstance(record[name], str) or not HEX.fullmatch(record[name]):
            raise ValueError("Training provenance digest required")
    for name in ("base_model_id", "base_revision", "license"):
        if not bounded_text(record[name]):
            raise ValueError("Training provenance required")
    for name, low, high in (("examples", 10, 5000), ("epoch", 1, 3), ("steps", 1, 15000)):
        if type(record[name]) is not int or not low <= record[name] <= high:
            raise ValueError("Training record bounds")
    for name in ("mean_holdout_loss", "elapsed_seconds"):
        if type(record[name]) not in (int, float) or not math.isfinite(record[name]) or record[name] < 0:
            raise ValueError("Invalid training measurement")
    if ("resumed_from_sha256" in record) != ("resumed_epoch" in record):
        raise ValueError("Incomplete checkpoint lineage")
    if "resumed_epoch" in record and (
        type(record["resumed_epoch"]) is not int or not 1 <= record["resumed_epoch"] < record["epoch"]
        or not isinstance(record["resumed_from_sha256"], str) or not HEX.fullmatch(record["resumed_from_sha256"])
    ):
        raise ValueError("Invalid checkpoint lineage")
    entries = record["artifacts"]
    if (not isinstance(entries, dict) or not 2 <= len(entries) <= 128
            or TRAINING_MANIFEST in entries or "resume-state.safetensors" in entries
            or "checkpoint-manifest.json" in entries or "config.json" not in entries
            or set(entries) | {TRAINING_MANIFEST} != {child.name for child in directory.iterdir()}):
        raise ValueError("Unexpected training artifacts")
    for name, value in entries.items():
        if (not NAME.fullmatch(name) or Path(name).suffix.lower() not in ALLOWED
                or not isinstance(value, str) or not HEX.fullmatch(value)):
            raise ValueError("Unsupported training artifact")
    if not ("model.safetensors" in entries or "model.safetensors.index.json" in entries):
        raise ValueError("Safe model weights required")
    return record


def approval_record(path, digest, training_digest, training):
    review = read_manifest(path, digest)
    if set(review) != {
        "training_manifest_sha256", "dataset_manifest_sha256", "model_id",
        "revision", "license", "license_review", "approved_for_local_inference",
    }:
        raise ValueError("Explicit promotion approval required")
    if (review["approved_for_local_inference"] is not True
            or review["training_manifest_sha256"] != training_digest
            or review["dataset_manifest_sha256"] != training["dataset_manifest_sha256"]
            or review["license"] != training["license"]
            or not all(bounded_text(review[key]) for key in ("model_id", "revision", "license", "license_review"))):
        raise ValueError("Promotion approval does not match training provenance")
    return review


def copy_verified(source, target, expected, remaining):
    if source.is_symlink() or not source.is_file():
        raise ValueError("Regular source artifact required")
    total = 0
    sha = hashlib.sha256()
    with source.open("rb") as incoming, target.open("xb") as outgoing:
        while chunk := incoming.read(1024 * 1024):
            total += len(chunk)
            if total > remaining:
                raise ValueError("Model exceeds cumulative artifact budget")
            sha.update(chunk)
            outgoing.write(chunk)
        if sha.hexdigest() != expected:
            raise ValueError("Training artifact digest mismatch")
        outgoing.flush()
        os.fsync(outgoing.fileno())
    return total


def serving_metadata(directory, entries):
    config = checked_json(directory / "config.json", MAX_CONFIG)
    if config.get("auto_map") or config.get("is_encoder_decoder") is True:
        raise ValueError("Local causal model without remote code required")
    context = config.get("max_position_embeddings")
    if type(context) is not int or context < 128:
        raise ValueError("Supported context metadata required")
    if "tokenizer_config.json" not in entries:
        raise ValueError("Tokenizer configuration required")
    tokenizer = checked_json(directory / "tokenizer_config.json", MAX_CONFIG)
    if tokenizer.get("auto_map"):
        raise ValueError("Remote tokenizer code is not allowed")
    if not tokenizer.get("chat_template") and "chat_template.jinja" not in entries:
        raise ValueError("Approved chat template required")
    if "model.safetensors.index.json" in entries:
        index = checked_json(directory / "model.safetensors.index.json", MAX_CONFIG)
        weights = index.get("weight_map")
        if (not isinstance(weights, dict) or not weights
                or any(not isinstance(value, str) or not NAME.fullmatch(value)
                       or not value.endswith(".safetensors") or value not in entries
                       for value in weights.values())):
            raise ValueError("Weight index refers outside the approved bundle")


def promote(args):
    training = training_record(args.training_dir, args.training_manifest_sha256)
    approval = approval_record(args.approval, args.approval_sha256, args.training_manifest_sha256, training)
    # The operator must provision a private output parent. Never overwrite
    # or remove a previous bundle. Incomplete copies have no approval manifest.
    if args.output.is_symlink() or args.output.exists() or not args.output.parent.is_dir():
        raise ValueError("New private promotion directory required")
    source = args.training_dir.resolve()
    target = args.output.resolve()
    if source == target or source in target.parents:
        raise ValueError("Output must be outside the training input")
    args.output.mkdir(mode=0o700, exist_ok=False)
    model = args.output / "model"
    model.mkdir(mode=0o700)
    entries = training["artifacts"]
    remaining = MAX_MODEL
    for name in sorted(entries):
        remaining -= copy_verified(args.training_dir / name, model / name, entries[name], remaining)
    check_files(model, entries)
    serving_metadata(model, entries)
    manifest = {
        key: approval[key] for key in ("model_id", "revision", "license", "license_review")
    }
    manifest["artifacts"] = entries
    raw = json.dumps(manifest, indent=2, sort_keys=True, allow_nan=False).encode("utf-8") + b"\n"
    if len(raw) > 65536:
        raise ValueError("Serving manifest exceeds approval bound")
    receipt = {
        "training_manifest_sha256": args.training_manifest_sha256,
        "promotion_approval_sha256": args.approval_sha256,
        "dataset_manifest_sha256": training["dataset_manifest_sha256"],
        "base_model_manifest_sha256": training["base_model_manifest_sha256"],
        "model_manifest_sha256": hashlib.sha256(raw).hexdigest(),
    }
    with (args.output / "promotion-receipt.json").open("x", encoding="utf-8") as stream:
        json.dump(receipt, stream, indent=2, sort_keys=True)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    pending = args.output / ".manifest.pending"
    with pending.open("xb") as stream:
        stream.write(raw)
        stream.flush()
        os.fsync(stream.fileno())
    pending.rename(args.output / "model-manifest.json")
    print("Approved inference bundle created; model not activated.")
    print("Model manifest SHA-256:", receipt["model_manifest_sha256"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--training-dir", type=Path, required=True)
    parser.add_argument("--training-manifest-sha256", required=True)
    parser.add_argument("--approval", type=Path, required=True)
    parser.add_argument("--approval-sha256", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        promote(args)
    except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
        raise SystemExit("Promotion refused or incomplete; do not use an incomplete output directory.") from None


if __name__ == "__main__":
    main()
