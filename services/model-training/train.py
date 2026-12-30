"""Operator-only, offline bounded training on an approved local dataset.

Supports supervised sequence classification and causal language-model fine-tuning.
No dataset/model download, telemetry, remote code, provider keys, or auto-publication.
"""
import argparse
import hashlib
import json
import os
import random
import signal
import time
from pathlib import Path
from provenance import approved_model, approved_dataset, artifacts, object_pairs
from checkpoint import (MAX_RESUME_PARAMETERS,approved_checkpoint,restore_state,
                        runtime_identity,write_state,write_manifest)

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

MAX_DATASET = 16 * 1024 * 1024
MAX_EXAMPLES = 5000


def read_dataset(path: Path, digest: str, mode: str, labels: int):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_DATASET:
        raise ValueError("Invalid dataset file")
    data = path.read_bytes()
    if len(data) > MAX_DATASET or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("Dataset approval digest mismatch")
    rows = []
    for line in data.splitlines():
        if not line.strip():
            continue
        row = json.loads(line.decode("utf-8"), object_pairs_hook=object_pairs)
        if not isinstance(row, dict) or set(row) != ({"text", "label"} if mode == "classification" else {"text"}):
            raise ValueError("Invalid dataset record")
        if not isinstance(row["text"], str) or not row["text"].strip() or len(row["text"].encode()) > 8192:
            raise ValueError("Invalid dataset text")
        if mode == "classification" and (type(row["label"]) is not int or not 0 <= row["label"] < labels):
            raise ValueError("Invalid label")
        rows.append(row)
        if len(rows) > MAX_EXAMPLES:
            raise ValueError("Dataset exceeds example limit")
    if len(rows) < 10:
        raise ValueError("At least ten approved examples required")
    return rows


def select_layers(model, torch, blocks, mode):
    """Restrict optimizer membership to final transformer blocks and independent heads."""
    if blocks is None:
        return
    base = model.base_model
    candidates = [
        getattr(base, "layers", None),
        getattr(base, "h", None),
        getattr(getattr(base, "encoder", None), "layer", None),
    ]
    layouts = [layers for layers in candidates if isinstance(layers, torch.nn.ModuleList)]
    if base is model or len(layouts) != 1 or not blocks < len(layouts[0]):
        raise ValueError("Unsupported partial fine-tuning layout")
    layers = layouts[0]
    prefix = {id(p) for layer in layers[:-blocks] for p in layer.parameters()}
    selected = {id(p) for layer in layers[-blocks:] for p in layer.parameters()}
    frozen = {id(p) for p in base.parameters()}
    heads = {id(p) for p in model.parameters()} - frozen
    if (not prefix or not selected or selected & prefix or
            (mode == "classification" and not heads)):
        raise ValueError("Independent transformer blocks and task head required")
    inputs = base.get_input_embeddings()
    if inputs is None or selected.intersection(id(p) for p in inputs.parameters()):
        raise ValueError("Embedding weights must remain frozen")
    for p in model.parameters():
        p.requires_grad_(id(p) in selected or id(p) in heads)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model-dir", type=Path, required=True)
    p.add_argument("--dataset", type=Path, required=True)
    p.add_argument("--dataset-sha256", required=True)
    p.add_argument("--approved-data", action="store_true", required=True)
    p.add_argument("--model-manifest", type=Path, required=True)
    p.add_argument("--model-manifest-sha256", required=True)
    p.add_argument("--dataset-manifest", type=Path, required=True)
    p.add_argument("--dataset-manifest-sha256", required=True)
    p.add_argument("--max-steps", type=int, default=5000)
    p.add_argument("--max-seconds", type=int, default=1800)
    p.add_argument("--last-blocks", type=int, choices=range(1, 9),
                   help="Train the last N independent transformer blocks and untied task heads")
    p.add_argument("--gpu-memory-mib", type=int, default=0)
    p.add_argument("--checkpoints", type=Path, help="Existing empty private checkpoint directory")
    p.add_argument("--save-resume-state",action="store_true",help="Save bounded safetensors AdamW and RNG state at epoch boundaries")
    p.add_argument("--resume",type=Path,help="Explicitly approved immutable epoch checkpoint directory")
    p.add_argument("--resume-manifest-sha256")
    p.add_argument("--managed-contract", type=Path,
                   help="Broker-bound immutable contract for the disconnected managed supervisor")
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--mode", choices=("classification", "causal-lm"), default="classification")
    p.add_argument("--labels", type=int, choices=range(2, 33), default=2)
    p.add_argument("--epochs", type=int, choices=range(1, 4), default=1)
    p.add_argument("--batch-size", type=int, choices=range(1, 9), default=1)
    p.add_argument("--device", choices=("cpu", "cuda"), default="cpu")
    args = p.parse_args()
    managed = None
    if args.managed_contract is not None:
        from managed_training import bind_training
        managed = bind_training(args)
    if args.output.exists() or args.output.is_symlink() or args.model_dir.is_symlink() or not args.model_dir.is_dir():
        raise ValueError("Use a trusted model directory and a new output path")
    if not 1<=args.max_steps<=15000 or not 30<=args.max_seconds<=7200:
        raise ValueError("Invalid execution budget")
    if args.checkpoints is not None and (args.checkpoints.is_symlink() or not args.checkpoints.is_dir() or any(args.checkpoints.iterdir())):
        raise ValueError("Use an empty private checkpoint directory")
    if (args.resume is None)!=(args.resume_manifest_sha256 is None) or (args.save_resume_state and args.checkpoints is None):
        raise ValueError("Explicit resume digest and checkpoint output configuration required")
    start=time.monotonic()
    deadline=start+args.max_seconds
    steps=0
    cancelled = False
    def request_stop(signum, frame):
        nonlocal cancelled
        cancelled = True
    if managed is not None:
        signal.signal(signal.SIGTERM, request_stop)
        signal.signal(signal.SIGINT, request_stop)
    def budget():
        if cancelled:
            raise RuntimeError("Training cancelled")
        if time.monotonic()>=deadline:
            raise RuntimeError("Training time budget exceeded")
        if managed is not None:
            from managed_training import current_training
            current_training(args, managed)
    model_source=approved_model(args.model_dir,args.model_manifest,args.model_manifest_sha256)
    approved_dataset(args.dataset_manifest,args.dataset_manifest_sha256,args.dataset_sha256)
    rows = read_dataset(args.dataset, args.dataset_sha256, args.mode, args.labels)
    budget()
    import torch
    import transformers
    from transformers import AutoTokenizer, AutoModelForSequenceClassification, AutoModelForCausalLM
    if args.device == "cuda":
        from admission import admit_cuda
        if not os.environ.get("THINKFRAME_GPU_UUID"):
            raise RuntimeError("An approved physical training device is required")
        admit_cuda(torch, args.gpu_memory_mib, maximum_mib=32768, headroom_mib=256, require_lock=True)
        torch.cuda.manual_seed_all(42)
    elif args.gpu_memory_mib:
        raise ValueError("GPU memory budget requires CUDA")
    torch.set_num_threads(4)
    torch.set_num_interop_threads(1)
    torch.manual_seed(42)
    random.Random(42).shuffle(rows)
    split = max(1, len(rows) // 10)
    val_rows, train_rows = rows[:split], rows[split:]
    runtime=runtime_identity(torch,transformers,args.device)
    if args.device=="cuda":
        runtime.update(device_uuid=os.environ["THINKFRAME_GPU_UUID"],gpu_memory_mib=args.gpu_memory_mib)
    if managed is not None:
        from managed_training import approved_runtime
        approved_runtime(managed, model_source, runtime)
    expected={"mode":args.mode,"dataset_sha256":args.dataset_sha256,
              "dataset_manifest_sha256":args.dataset_manifest_sha256,
              "base_model_manifest_sha256":args.model_manifest_sha256,
              "base_model_id":model_source["model_id"],"base_revision":model_source["revision"],
              "license":model_source["license"],"examples":len(rows),"device":args.device}
    if args.last_blocks is not None:
        expected["last_blocks"]=args.last_blocks
    resumed=None
    first_epoch=0
    load_dir=args.model_dir
    if args.resume is not None:
        resumed=approved_checkpoint(args.resume,args.resume_manifest_sha256,expected,
                    batch_size=args.batch_size,labels=args.labels,training_examples=len(train_rows),
                    epochs=args.epochs,max_steps=args.max_steps,runtime=runtime)
        first_epoch=resumed["epoch"]
        steps=resumed["steps"]
        load_dir=args.resume
        for completed in range(first_epoch):
            random.Random(42+completed).shuffle(train_rows)
    budget()
    tokenizer = AutoTokenizer.from_pretrained(str(load_dir), local_files_only=True, trust_remote_code=False)
    if tokenizer.pad_token_id is None:
        if tokenizer.eos_token_id is None:
            raise ValueError("Model requires a supported padding token")
        tokenizer.pad_token = tokenizer.eos_token
    kwargs = {"local_files_only": True, "trust_remote_code": False, "use_safetensors": True}
    if args.mode == "classification":
        model = AutoModelForSequenceClassification.from_pretrained(str(load_dir),
            num_labels=args.labels, ignore_mismatched_sizes=resumed is None, **kwargs)
    else:
        model = AutoModelForCausalLM.from_pretrained(str(load_dir), **kwargs)
    model.config.pad_token_id = tokenizer.pad_token_id
    select_layers(model, torch, args.last_blocks, args.mode)
    parameter_count=sum(parameter.numel() for parameter in model.parameters())
    if (args.save_resume_state or resumed is not None) and parameter_count>MAX_RESUME_PARAMETERS:
        raise ValueError("Exact-state checkpoint profile exceeds one-hundred-million-parameter bound")
    if parameter_count > 1_000_000_000:
        raise ValueError("Training model exceeds one-billion-parameter bound")
    if managed is not None:
        from managed_training import storage_admission
        storage_admission(args, managed, model)
    device = torch.device(args.device)
    model.to(device)
    trainable = [p for p in model.parameters() if p.requires_grad]
    optimizer = torch.optim.AdamW(trainable, lr=2e-5)
    if resumed is not None:
        restore_state(args.resume,resumed,model,optimizer,torch)
        budget()

    def batches(records):
        for offset in range(0, len(records), args.batch_size):
            batch = records[offset:offset + args.batch_size]
            inputs = tokenizer([row["text"] for row in batch], padding=True, truncation=True,
                               max_length=256, return_tensors="pt")
            inputs = {key: value.to(device) for key, value in inputs.items()}
            if args.mode == "classification":
                inputs["labels"] = torch.tensor([row["label"] for row in batch], device=device)
            else:
                labels = inputs["input_ids"].clone()
                # A target needs a real predecessor, including with left padding.
                mask = inputs["attention_mask"]
                labels[mask == 0] = -100
                labels[:, 1:].masked_fill_(mask[:, :-1] == 0, -100)
                if bool((labels[:, 1:] == -100).all(dim=1).any()):
                    raise ValueError("Causal LM record needs at least two tokens")
                inputs["labels"] = labels
            yield inputs

    def publish_weights(target,epoch,complete=False):
        target.mkdir(parents=False,exist_ok=False)
        model.save_pretrained(target,safe_serialization=True)
        tokenizer.save_pretrained(target)
        return {**expected,"epoch":epoch,
                "steps":steps,"device":args.device,"complete":complete,"artifacts":artifacts(target)}

    model.train()
    for epoch in range(first_epoch,args.epochs):
        random.Random(42 + epoch).shuffle(train_rows)
        for inputs in batches(train_rows):
            budget()
            if steps>=args.max_steps:
                raise RuntimeError("Training step budget exceeded")
            optimizer.zero_grad(set_to_none=True)
            loss = model(**inputs).loss
            if not bool(torch.isfinite(loss)):
                raise RuntimeError("Nonfinite training loss")
            loss.backward()
            torch.nn.utils.clip_grad_norm_(trainable, 1.0, error_if_nonfinite=True)
            optimizer.step()
            steps+=1
        if args.checkpoints is not None:
            budget()
            checkpoint=args.checkpoints/f"epoch-{epoch+1}"
            record=publish_weights(checkpoint,epoch+1)
            if args.save_resume_state:
                record["resume"]=write_state(checkpoint,model,optimizer,torch,steps,runtime,
                    batch_size=args.batch_size,labels=args.labels,examples=len(train_rows))
                record["artifacts"]=artifacts(checkpoint)
            budget()
            write_manifest(checkpoint/"checkpoint-manifest.json",record)
    model.eval()
    loss_sum = 0.0
    target_count = 0
    with torch.no_grad():
        for inputs in batches(val_rows):
            budget()
            loss = model(**inputs).loss
            if not bool(torch.isfinite(loss)):
                raise RuntimeError("Nonfinite validation loss")
            # Each model loss is already a mean over the batch targets.
            labels = inputs["labels"]
            count = (labels.shape[0] if args.mode == "classification"
                     else int((labels[:, 1:] != -100).sum()))
            loss_sum += float(loss) * count
            target_count += count
    budget()
    manifest=publish_weights(args.output,args.epochs,complete=True)
    budget()
    manifest["mean_holdout_loss"]=loss_sum / target_count
    manifest["elapsed_seconds"]=round(time.monotonic()-start,3)
    if resumed is not None:
        manifest["resumed_from_sha256"]=args.resume_manifest_sha256
        manifest["resumed_epoch"]=first_epoch
    # Manifest is the last publication step. Incomplete directories must not
    # be promoted. No dataset records or credentials are included.
    write_manifest(args.output/"training-manifest.json",manifest)



if __name__ == "__main__":
    main()
