"""Prepare a reviewed, offline activation or rollback handoff for an approved model.

No activation, model execution, network access, deployment, secret changes or
modification of the immutable training and promotion directories.
"""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
from uuid import UUID

from provenance import HEX, approved_model, bounded_text, read_manifest
from promote import serving_metadata

GPU_ID = re.compile(r"GPU-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
SAFE_PATH = re.compile(r"/[a-zA-Z0-9_./-]+")


def safe_path(path):
    # The handoff is a Compose dotenv file, not shell code. Reject quoting,
    # interpolation, control characters, relative paths and symlink aliases.
    raw = str(path)
    if not SAFE_PATH.fullmatch(raw) or not path.is_absolute() or path.resolve() != path:
        raise ValueError("Canonical safe absolute path required")
    return raw


def registered_profiles(inventory):
    if set(inventory) != {"profiles"} or not isinstance(inventory["profiles"], list) or len(inventory["profiles"]) > 32:
        raise ValueError("Invalid approved inventory")
    seen = {}
    for row in inventory["profiles"]:
        if not isinstance(row, dict) or set(row) != {"name","revision","engine","digest","devices","max_output","workspaces"}:
            raise ValueError("Invalid inventory profile")
        if (not isinstance(row["name"], str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._ /-]{0,95}", row["name"])
                or not isinstance(row["revision"], str) or not re.fullmatch(r"[a-zA-Z0-9._-]{1,80}", row["revision"])
                or not isinstance(row["digest"], str) or not HEX.fullmatch(row["digest"]) or row["digest"] in seen
                or row["engine"] not in ("llama.cpp","transformers")
                or not isinstance(row["devices"],list) or not 1<=len(row["devices"])<=2
                or not all(d in ("cpu","cuda") for d in row["devices"]) or len(set(row["devices"]))!=len(row["devices"])
                or type(row["max_output"]) is not int or not 1<=row["max_output"]<=512
                or not isinstance(row["workspaces"],list) or not 1<=len(row["workspaces"])<=100
                or not all(isinstance(w,str) and str(UUID(w))==w for w in row["workspaces"])
                or len(set(row["workspaces"]))!=len(row["workspaces"])):
            raise ValueError("Invalid inventory scope")
        seen[row["digest"]]=row
    return seen


def profile(inventory, digest, model, device):
    selected=registered_profiles(inventory).get(digest)
    if (selected is None or selected["engine"]!="transformers" or selected["revision"]!=model["revision"]
            or device not in selected["devices"]):
        raise ValueError("Bundle not registered for this device")
    return selected


def verify_bundle(bundle, digest):
    safe_path(bundle)
    if bundle.is_symlink() or not bundle.is_dir():
        raise ValueError("Private approved bundle required")
    model_dir=bundle/"model"
    manifest=bundle/"model-manifest.json"
    safe_path(model_dir)
    safe_path(manifest)
    model=approved_model(model_dir,manifest,digest)
    serving_metadata(model_dir,model["artifacts"])
    return model


def write_handoff(output, filename, document, receipt_name, receipt):
    # No overwrites, no partial valid handoff, no copied secrets.
    safe_path(output)
    if output.exists() or output.is_symlink() or not output.parent.is_dir():
        raise ValueError("New private handoff directory required")
    output.mkdir(mode=0o700,exist_ok=False)
    receipt_bytes=json.dumps(receipt,sort_keys=True,indent=2,allow_nan=False).encode("utf-8")+b"\n"
    for name,data in ((filename,document),(".receipt.pending",receipt_bytes)):
        fd=os.open(output/name,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,"wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    (output/".receipt.pending").rename(output/receipt_name)
    directory=os.open(output,os.O_RDONLY|os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)

def select(args):
    if args.current_sha256==args.target_sha256 or args.current_bundle==args.target_bundle:
        raise ValueError("Distinct current and target bundles required")
    identity="cpu" if args.device=="cpu" else args.gpu_uuid
    if ((args.device=="cpu" and args.gpu_uuid is not None) or
            (args.device=="cuda" and (not isinstance(identity,str) or not GPU_ID.fullmatch(identity)
             or identity=="GPU-00000000-0000-0000-0000-000000000000"))):
        raise ValueError("Exact approved physical device required")
    safe_path(args.inventory)
    current=verify_bundle(args.current_bundle,args.current_sha256)
    target=verify_bundle(args.target_bundle,args.target_sha256)
    inventory=read_manifest(args.inventory,args.inventory_sha256)
    old=profile(inventory,args.current_sha256,current,args.device)
    new=profile(inventory,args.target_sha256,target,args.device)
    # This handoff must not expand scope or output capacity on its own.
    # A different grant requires a new independent inventory rollout.
    if not set(new["workspaces"])<=set(old["workspaces"]) or new["max_output"]>old["max_output"]:
        raise ValueError("Selection would expand registered permissions")
    approval=read_manifest(args.approval,args.approval_sha256)
    expected={"operation":args.operation,"current_manifest_sha256":args.current_sha256,
        "target_manifest_sha256":args.target_sha256,"inventory_sha256":args.inventory_sha256,
        "device":args.device,"device_identity":identity,"approved_for_selection":True}
    if (set(approval)!=set(expected)|{"review_reference"}
            or any(approval[k]!=v for k,v in expected.items())
            or approval["approved_for_selection"] is not True
            or not bounded_text(approval["review_reference"])):
        raise ValueError("Selection approval does not match exact transition")
    environment={
        "THINKFRAME_TORCH_MODEL_DIR":safe_path(args.target_bundle/"model"),
        "THINKFRAME_TORCH_MODEL_MANIFEST_PATH":safe_path(args.target_bundle/"model-manifest.json"),
        "THINKFRAME_TORCH_MODEL_MANIFEST_SHA256":args.target_sha256,
        "THINKFRAME_LOCAL_REGISTRY_PATH":safe_path(args.inventory),
        "THINKFRAME_LOCAL_REGISTRY_SHA256":args.inventory_sha256,
        "THINKFRAME_REGISTRY_ENGINE":"transformers",
        "THINKFRAME_REGISTRY_ARTIFACT":args.target_sha256,
        "THINKFRAME_REGISTRY_DEVICE":args.device,
    }
    if args.device=="cuda":
        environment["THINKFRAME_LOCAL_GPU_UUID"]=identity
        environment["THINKFRAME_LOCAL_GPU_ID"]=identity
    env_bytes="".join(k+"="+v+"\n" for k,v in sorted(environment.items())).encode("ascii")
    receipt={**expected,"approval_sha256":args.approval_sha256,
        "environment_sha256":hashlib.sha256(env_bytes).hexdigest(),
        "target_revision":target["revision"],"target_workspaces":sorted(new["workspaces"]),
        "target_max_output":new["max_output"],"activated":False}
    write_handoff(args.output,"selection.env",env_bytes,"selection-receipt.json",receipt)
    print("Reviewed selection handoff created; no model activated.")


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--operation",choices=("promote","rollback"),required=True)
    parser.add_argument("--current-bundle",type=Path,required=True)
    parser.add_argument("--current-sha256",required=True)
    parser.add_argument("--target-bundle",type=Path,required=True)
    parser.add_argument("--target-sha256",required=True)
    parser.add_argument("--inventory",type=Path,required=True)
    parser.add_argument("--inventory-sha256",required=True)
    parser.add_argument("--approval",type=Path,required=True)
    parser.add_argument("--approval-sha256",required=True)
    parser.add_argument("--device",choices=("cpu","cuda"),required=True)
    parser.add_argument("--gpu-uuid")
    parser.add_argument("--output",type=Path,required=True)
    try:
        select(parser.parse_args())
    except (OSError,ValueError,TypeError,KeyError,OverflowError,RecursionError):
        raise SystemExit("Selection refused or incomplete. Do not activate an incomplete handoff.") from None


if __name__=="__main__":
    main()
