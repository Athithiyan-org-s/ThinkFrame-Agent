"""Explicitly approved, safe epoch-resume state. No pickle or remote code."""
import hashlib
import json
import re
from pathlib import Path

from provenance import HEX, NAME, MAX_MODEL, digest, read_manifest

STATE_FILE = "resume-state.safetensors"
MANIFEST = "checkpoint-manifest.json"
MAX_STATE_BYTES = 1024**3
MAX_RESUME_PARAMETERS = 100_000_000
MAX_TENSORS = 15000
PARAM_KEY = re.compile(r"p([0-9]{1,6})\.(step|exp_avg|exp_avg_sq)\Z")
ARTIFACT_TYPES = {".json", ".safetensors", ".model", ".txt", ".jinja", ".tiktoken", ".md"}


def runtime_identity(torch, transformers, device):
    result = {"torch": str(torch.__version__), "transformers": str(transformers.__version__),
              "device": device, "cuda": str(torch.version.cuda or "")}
    if device == "cuda":
        props = torch.cuda.get_device_properties(0)
        result.update(gpu_name=props.name, capability=[props.major,props.minor],
                      total_memory=props.total_memory)
    return result


def optimizer_layout(model, optimizer):
    saved = optimizer.state_dict()
    groups = saved["param_groups"]
    if len(groups)!=1 or len(optimizer.param_groups)!=1:
        raise ValueError("One fixed AdamW parameter group required")
    params = groups[0]["params"]
    live = optimizer.param_groups[0]["params"]
    names = {id(p): name for name,p in model.named_parameters()}
    if (len(params)!=len(live) or len(params)>MAX_TENSORS//3
            or sum(p.numel() for p in live)>MAX_RESUME_PARAMETERS
            or any(type(i) is not int or not 0<=i<1000000 for i in params)
            or len(set(params))!=len(params)):
        raise ValueError("Optimizer checkpoint parameter bound")
    parameters = dict(zip(params,live))
    signature = {
        "groups":groups,
        "parameters":[[index,names[id(p)],list(p.shape),str(p.dtype)] for index,p in parameters.items()],
    }
    fingerprint = hashlib.sha256(json.dumps(signature,sort_keys=True,separators=(",",":"),
                                         allow_nan=False).encode()).hexdigest()
    return saved,parameters,fingerprint


def validate_tensor(torch, tensor, parameter, name, total_steps):
    if not isinstance(tensor,torch.Tensor) or tensor.layout!=torch.strided:
        raise ValueError("Unsupported optimizer state")
    if name=="step":
        if tensor.ndim!=0 or not tensor.is_floating_point() or not bool(torch.isfinite(tensor)):
            raise ValueError("Invalid optimizer step tensor")
        step=float(tensor)
        if not step.is_integer() or not 1<=step<=total_steps:
            raise ValueError("Invalid optimizer step")
    elif (tensor.shape!=parameter.shape or tensor.dtype!=parameter.dtype
          or not bool(torch.isfinite(tensor).all())
          or (name=="exp_avg_sq" and bool((tensor<0).any()))):
        raise ValueError("Invalid optimizer accumulator")


def write_state(target, model, optimizer, torch, total_steps, runtime, *, batch_size, labels, examples):
    from safetensors.torch import save_file

    saved,parameters,fingerprint=optimizer_layout(model,optimizer)
    states=saved["state"]
    if not states or not set(states)<=set(parameters):
        raise ValueError("Invalid optimizer state mapping")
    tensors={"rng.cpu":torch.get_rng_state().contiguous().clone()}
    if runtime["device"]=="cuda":
        tensors["rng.cuda"]=torch.cuda.get_rng_state(0).contiguous().clone()
    used=sum(t.numel()*t.element_size() for t in tensors.values())
    for index,values in states.items():
        if set(values)!={"step","exp_avg","exp_avg_sq"}:
            raise ValueError("Only fixed AdamW accumulators are supported")
        for name,value in values.items():
            validate_tensor(torch,value,parameters[index],name,total_steps)
            used+=value.numel()*value.element_size()
            if used>MAX_STATE_BYTES-4*1024**2 or len(tensors)>=MAX_TENSORS:
                raise ValueError("Optimizer checkpoint byte bound")
            tensors[f"p{index}.{name}"]=value.detach().to("cpu").contiguous().clone()
    save_file(tensors,str(target/STATE_FILE))
    if (target/STATE_FILE).stat().st_size>MAX_STATE_BYTES:
        raise ValueError("Optimizer checkpoint file bound")
    return {"format":"thinkframe-adamw-epoch-v1","runtime":runtime,"layout":fingerprint,
            "batch_size":batch_size,"labels":labels,"training_examples":examples}


def approved_checkpoint(directory: Path, expected_digest: str, expected: dict,
                        *, batch_size: int, labels: int, training_examples: int,
                        epochs: int, max_steps: int, runtime: dict):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError("Approved immutable checkpoint directory required")
    record=read_manifest(directory/MANIFEST,expected_digest)
    required={"mode","dataset_sha256","dataset_manifest_sha256","base_model_manifest_sha256",
              "base_model_id","base_revision","license","examples","epoch","steps","device",
              "complete","artifacts","resume"}
    if "last_blocks" in expected:
        required.add("last_blocks")
        if type(record.get("last_blocks")) is not int or not 1<=record["last_blocks"]<=8:
            raise ValueError("Invalid transformer block selection")
    if set(record)!=required or record["complete"] is not False or any(record.get(k)!=v for k,v in expected.items()):
        raise ValueError("Checkpoint provenance mismatch")
    epoch,steps=record["epoch"],record["steps"]
    if (type(epoch) is not int or not 1<=epoch<epochs or type(steps) is not int
            or steps!=epoch*((training_examples+batch_size-1)//batch_size) or steps>=max_steps):
        raise ValueError("Checkpoint exceeds remaining epoch or step budget")
    resume=record["resume"]
    if (not isinstance(resume,dict) or set(resume)!={"format","runtime","layout","batch_size","labels","training_examples"}
            or resume["format"]!="thinkframe-adamw-epoch-v1" or resume["runtime"]!=runtime
            or type(resume["batch_size"]) is not int or resume["batch_size"]!=batch_size
            or type(resume["labels"]) is not int or resume["labels"]!=labels
            or type(resume["training_examples"]) is not int or resume["training_examples"]!=training_examples
            or not isinstance(resume["layout"],str) or not HEX.fullmatch(resume["layout"])):
        raise ValueError("Checkpoint runtime or optimizer configuration mismatch")
    entries=record["artifacts"]
    children=list(directory.iterdir())
    if (not isinstance(entries,dict) or not 3<=len(entries)<=128
            or set(entries)|{MANIFEST}!={p.name for p in children}
            or MANIFEST in entries or "config.json" not in entries or STATE_FILE not in entries
            or not ("model.safetensors" in entries or "model.safetensors.index.json" in entries)):
        raise ValueError("Unexpected checkpoint files")
    remaining=MAX_MODEL
    for name,sha in entries.items():
        if (not NAME.fullmatch(name) or Path(name).suffix.lower() not in ARTIFACT_TYPES
                or not isinstance(sha,str) or not HEX.fullmatch(sha)):
            raise ValueError("Invalid checkpoint artifact")
        actual,size=digest(directory/name,min(remaining,MAX_STATE_BYTES) if name==STATE_FILE else remaining)
        remaining-=size
        if actual!=sha:
            raise ValueError("Checkpoint digest mismatch")
    return record


def restore_state(directory, record, model, optimizer, torch):
    from safetensors import safe_open

    saved,parameters,fingerprint=optimizer_layout(model,optimizer)
    if fingerprint!=record["resume"]["layout"] or saved["state"]:
        raise ValueError("Optimizer layout changed")
    device=record["device"]
    state={}
    with safe_open(str(directory/STATE_FILE),framework="pt",device="cpu") as source:
        keys=source.keys()
        rng_keys={"rng.cpu","rng.cuda"} if device=="cuda" else {"rng.cpu"}
        if not rng_keys<=set(keys) or len(keys)>MAX_TENSORS:
            raise ValueError("Invalid checkpoint tensor set")
        for key in keys:
            if key in rng_keys:
                continue
            match=PARAM_KEY.fullmatch(key)
            if match is None:
                raise ValueError("Unexpected optimizer tensor")
            index,name=int(match[1]),match[2]
            parameter=parameters.get(index)
            if parameter is None or name in state.get(index,{}):
                raise ValueError("Invalid optimizer parameter identity")
            value=source.get_tensor(key)
            validate_tensor(torch,value,parameter,name,record["steps"])
            state.setdefault(index,{})[name]=value
        if not state or any(set(values)!={"step","exp_avg","exp_avg_sq"} for values in state.values()):
            raise ValueError("Incomplete optimizer state")
        rng_cpu=source.get_tensor("rng.cpu")
        if rng_cpu.dtype!=torch.uint8 or rng_cpu.shape!=torch.get_rng_state().shape:
            raise ValueError("Invalid CPU RNG state")
        rng_gpu=source.get_tensor("rng.cuda") if device=="cuda" else None
        if rng_gpu is not None and (rng_gpu.dtype!=torch.uint8 or rng_gpu.shape!=torch.cuda.get_rng_state(0).shape):
            raise ValueError("Invalid CUDA RNG state")
        # Only the freshly constructed fixed optimizer's groups are used.
        # Tensor values, validated above, replace its accumulators.
        optimizer.load_state_dict({"state":state,"param_groups":saved["param_groups"]})
        torch.set_rng_state(rng_cpu)
        if rng_gpu is not None:
            torch.cuda.set_rng_state(rng_gpu,0)


def write_manifest(path, record):
    raw=json.dumps(record,indent=2,allow_nan=False).encode("utf-8")
    if len(raw)>65536:
        raise ValueError("Checkpoint manifest exceeds approval bound")
    temp=path.with_name(path.name+".pending")
    with temp.open("xb") as stream:
        stream.write(raw)
        stream.flush()
        import os
        os.fsync(stream.fileno())
    # The manifest appears only after every weight/state digest is recorded.
    temp.replace(path)
