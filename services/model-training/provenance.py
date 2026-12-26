"""Local, explicit approval manifests. No remote resolution or pickle artifacts."""
import hashlib
import json
import re

HEX=re.compile(r"[0-9a-f]{64}")
NAME=re.compile(r"[a-zA-Z0-9._-]{1,160}")
MAX_MODEL=8*1024**3

def digest(path,limit):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Regular immutable input required")
    h=hashlib.sha256()
    total=0
    with path.open("rb") as stream:
        while chunk:=stream.read(1024*1024):
            total+=len(chunk)
            if total>limit:
                raise ValueError("Artifact exceeds bound")
            h.update(chunk)
    return h.hexdigest(),total

def object_pairs(items):
    result={}
    for key,value in items:
        if key in result:
            raise ValueError("Duplicate manifest key")
        result[key]=value
    return result

def read_manifest(path,expected):
    if not HEX.fullmatch(expected):
        raise ValueError("Invalid approved digest")
    if path.is_symlink() or not path.is_file():
        raise ValueError("Invalid manifest file")
    with path.open("rb") as stream:
        raw=stream.read(65537)
    if len(raw)>65536 or hashlib.sha256(raw).hexdigest()!=expected:
        raise ValueError("Manifest digest mismatch")
    value=json.loads(raw,object_pairs_hook=object_pairs)
    if not isinstance(value,dict):
        raise ValueError("Invalid manifest")
    return value

def bounded_text(value,maximum=200):
    return isinstance(value,str) and 1<=len(value)<=maximum and all(ch.isprintable() for ch in value)

def check_files(directory,entries):
    if directory.is_symlink() or not directory.is_dir() or not isinstance(entries,dict) or not 1<=len(entries)<=128:
        raise ValueError("Invalid model directory")
    children=list(directory.iterdir())
    if set(entries)!={p.name for p in children}:
        raise ValueError("Unexpected model artifacts")
    total=0
    for child in children:
        if (not NAME.fullmatch(child.name) or child.suffix.lower() not in
                {".json",".safetensors",".model",".txt",".jinja",".tiktoken",".md"}
                or not isinstance(entries[child.name],str) or not HEX.fullmatch(entries[child.name])):
            raise ValueError("Unsupported model artifact")
        actual,size=digest(child,MAX_MODEL-total)
        total+=size
        if actual!=entries[child.name]:
            raise ValueError("Model artifact digest mismatch")
    if total>MAX_MODEL or "config.json" not in entries or not any(k.endswith(".safetensors") for k in entries):
        raise ValueError("Incomplete approved model")
    return total

def approved_model(directory,path,expected):
    manifest=read_manifest(path,expected)
    if (set(manifest)!={"model_id","revision","license","license_review","artifacts"}
            or not all(bounded_text(manifest[key]) for key in ("model_id","revision","license","license_review"))):
        raise ValueError("Model provenance required")
    check_files(directory,manifest["artifacts"])
    return manifest

def approved_dataset(path,expected,dataset_digest):
    manifest=read_manifest(path,expected)
    if (set(manifest)!={"dataset_sha256","license","consent_reference","purpose","approved_for_training"}
            or manifest["dataset_sha256"]!=dataset_digest or manifest["approved_for_training"] is not True
            or not all(bounded_text(manifest[key]) for key in ("license","consent_reference","purpose"))):
        raise ValueError("Dataset consent and purpose required")
    return manifest

def artifacts(directory):
    entries={}
    total=0
    for artifact in sorted(directory.iterdir()):
        if len(entries)>=128:
            raise ValueError("Too many artifacts")
        value,size=digest(artifact,MAX_MODEL-total)
        entries[artifact.name]=value
        total+=size
    return entries
