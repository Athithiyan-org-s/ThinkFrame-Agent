"""Prepare one reviewed inventory change without modifying the live registry."""
import argparse
import hashlib
import json
from pathlib import Path

from provenance import HEX, bounded_text, digest, read_manifest
from select_bundle import registered_profiles, safe_path, verify_bundle, write_handoff


def register(row, bundle, approval):
    safe_path(bundle)
    if row["engine"]=="transformers":
        model=verify_bundle(bundle,row["digest"])
        if model["revision"]!=row["revision"] or model["license_review"]!=approval["license_review"]:
            raise ValueError("Provenance mismatch")
        return model["model_id"]
    weights=bundle/"model.gguf"
    safe_path(weights)
    actual,size=digest(weights,32*1024**3)
    if actual!=row["digest"] or size<16:
        raise ValueError("GGUF digest mismatch")
    with weights.open("rb") as f:
        if f.read(4)!=b"GGUF":
            raise ValueError("Invalid GGUF artifact")
    return row["name"]


def change(args):
    for path in (args.inventory,args.review,args.output):
        safe_path(path)
    current=registered_profiles(read_manifest(args.inventory,args.inventory_sha256))
    approval=read_manifest(args.review,args.review_sha256)
    keys={"operation","inventory_sha256","artifact_sha256","approved_for_inventory","review_reference","profile"}
    if args.operation=="register":
        keys.add("license_review")
    if (set(approval)!=keys or approval["operation"]!=args.operation
            or approval["approved_for_inventory"] is not True
            or approval["inventory_sha256"]!=args.inventory_sha256
            or not bounded_text(approval["review_reference"])
            or not HEX.fullmatch(approval["artifact_sha256"])):
        raise ValueError("Exact inventory approval required")
    target=approval["artifact_sha256"]
    old=current.get(target)
    new=approval["profile"]
    if new is not None:
        registered_profiles({"profiles":[new]})
        if new["digest"]!=target:
            raise ValueError("Artifact mismatch")
    receipt={"operation":args.operation,"previous_sha256":args.inventory_sha256,
             "review_sha256":args.review_sha256,"artifact_sha256":target,
             "review_reference":approval["review_reference"],"activated":False}
    if args.operation=="register":
        if old or new is None or not args.bundle or not bounded_text(approval["license_review"]):
            raise ValueError("New reviewed bundle required")
        receipt["model_id"]=register(new,args.bundle,approval)
        receipt["license_review"]=approval["license_review"]
    elif not old or args.bundle:
        raise ValueError("Existing model required")
    elif args.operation=="restrict":
        if (not new or any(new[k]!=old[k] for k in ("name","revision","engine"))
                or new["max_output"]>old["max_output"]
                or any(not set(new[k])<=set(old[k]) for k in ("devices","workspaces"))
                or (new["max_output"]==old["max_output"] and
                    all(set(new[k])==set(old[k]) for k in ("devices","workspaces")))):
            raise ValueError("Expected a strict reduction in scope")
    elif new is not None:
        raise ValueError("Retirement must remove the grant")
    if new is None:
        del current[target]
    else:
        current[target]=new
    result={"profiles":list(current.values())}
    registered_profiles(result)
    data=json.dumps(result,sort_keys=True,separators=(",",":"),allow_nan=False).encode()+b"\n"
    if len(data)>65536:
        raise ValueError("Registry limit exceeded")
    receipt.update(inventory_sha256=hashlib.sha256(data).hexdigest(),previous=old,profile=new)
    write_handoff(args.output,"inventory.json",data,"inventory-receipt.json",receipt)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--operation",choices=("register","restrict","retire"),required=True)
    for item in ("inventory","review","output","bundle"):
        parser.add_argument("--"+item,type=Path,required=item!="bundle")
    for item in ("inventory","review"):
        parser.add_argument("--"+item+"-sha256",required=True)
    try:
        change(parser.parse_args())
    except (OSError,TypeError,ValueError,OverflowError,RecursionError,KeyError):
        raise SystemExit("Registry change refused or incomplete. Retain the existing inventory.") from None
