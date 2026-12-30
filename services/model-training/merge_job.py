"""One digest-pinned offline MergeKit job. Outputs always await separate review."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

from safetensors import safe_open

from promote import MAX_CONFIG, checked_json, serving_metadata
from provenance import HEX, artifacts, bounded_text, check_files, read_manifest
from select_bundle import verify_bundle

ROOT = Path("/outputs")
INPUT = Path("/inputs")
CANCELLED = False
CONTROL = Path(os.environ["THINKFRAME_MERGE_CONTROL"]) if os.getenv("THINKFRAME_MERGE_CONTROL") else None


def stopped(job):
    return CANCELLED or (job / "cancel").exists() or (
        CONTROL is not None and (CONTROL / f"{job.name}.cancel").exists())



def cancel(*_):
    global CANCELLED
    CANCELLED = True


def persist(path, value):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        out.write(json.dumps(value, sort_keys=True).encode())
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, path)
    fd = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


    if CONTROL is not None and path.name == "status.json":
        persist(CONTROL / (path.parent.name + ".status"), value)


def signature(directory, entries):
    serving_metadata(directory, entries)
    config = checked_json(directory / "config.json", MAX_CONFIG)
    if config.get("quantization_config") or config.get("architectures") not in (
            ["LlamaForCausalLM"], ["MistralForCausalLM"], ["Qwen2ForCausalLM"]):
        raise ValueError("Unsupported source architecture")
    if "tokenizer.json" not in entries or "adapter_config.json" in entries:
        raise ValueError("Full original weights and tokenizer required")
    tensors = {}
    for path in directory.glob("*.safetensors"):
        if path.name not in entries:
            raise ValueError("Unregistered weights")
        with safe_open(path, framework="pt", device="cpu") as weights:
            for key in weights.keys():
                item = weights.get_slice(key)
                if (key in tensors or item.get_dtype() not in {"F16", "BF16", "F32"}
                        or len(tensors) >= 100000):
                    raise ValueError("Unsupported weight")
                tensors[key] = item.get_shape()
    if not tensors or "model.embed_tokens.weight" not in tensors:
        raise ValueError("Missing language model tensors")
    for key in ("_name_or_path", "transformers_version", "torch_dtype", "dtype"):
        config.pop(key, None)
    return config, tensors


def execute(command, job):
    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
    deadline = time.monotonic() + 3600
    try:
        while child.poll() is None:
            if stopped(job):
                raise InterruptedError
            if time.monotonic() >= deadline:
                raise TimeoutError
            time.sleep(.5)
        if child.returncode:
            raise RuntimeError("MergeKit failed")
    finally:
        if child.poll() is None:
            os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()


def merge(job, request, receipt):
    if (set(request) != {"approved_for_merge", "sources", "method", "weight_percent", "review_reference"}
            or request["approved_for_merge"] is not True or not bounded_text(request["review_reference"])
            or request["method"] not in ("linear", "slerp")
            or type(request["weight_percent"]) is not int or not 1 <= request["weight_percent"] <= 99
            or not isinstance(request["sources"], list) or len(request["sources"]) != 2
            or not all(isinstance(d, str) and HEX.fullmatch(d) for d in request["sources"])
            or len(set(request["sources"])) != 2):
        raise ValueError("Invalid merge review")
    models = []
    size = 0
    for digest in request["sources"]:
        if stopped(job):
            raise InterruptedError
        bundle = INPUT / "bundles" / digest
        manifest = verify_bundle(bundle, digest)
        directory = bundle / "model"
        entries = manifest["artifacts"]
        token_files = {k: v for k, v in entries.items() if k.startswith(
            ("tokenizer", "special_tokens", "added_tokens", "chat_template", "vocab", "merges"))}
        shape = signature(directory, entries)
        if models and (token_files != tokenizer or shape != original or manifest["license"] != license_id):
            raise ValueError("Incompatible reviewed sources")
        original, tokenizer, license_id = shape, token_files, manifest["license"]
        models.append({"model": str(directory)})
        size = max(size, sum((directory / name).stat().st_size for name in entries))
    receipt("compatible")
    available = int(Path("/sys/fs/cgroup/memory.max").read_text())
    # Reclaimable file cache includes the just-hashed weights.
    memory = dict(line.split() for line in Path("/sys/fs/cgroup/memory.stat").read_text().splitlines())
    usage = int(memory["anon"]) + int(memory.get("kernel", "0"))
    if (shutil.disk_usage(job).free < size * 2 + 512 * 1024**2
            or available - usage < size + 1024**3):
        raise MemoryError("Insufficient merge capacity")
    fraction = request["weight_percent"] / 100
    config = dict(merge_method=request["method"], models=models, dtype="float16")
    if request["method"] == "linear":
        for model, weight in zip(models, (1 - fraction, fraction)):
            model["parameters"] = {"weight": weight}
    else:
        config.update(base_model=models[0]["model"], parameters={"t": fraction})
    persist(job / "recipe.json", config)
    receipt("admitted")
    with tempfile.TemporaryDirectory(dir=job, prefix="stage-") as temp:
        persist(job / "staging.json", {"name": Path(temp).name})
        directory = Path(temp) / "model"
        receipt("executing")
        execute(["/usr/local/bin/mergekit-yaml", str(job / "recipe.json"), str(directory),
                 "--no-copy-tokenizer", "--no-cuda"], job)
        receipt("validating")
        for name in tokenizer:
            with (directory / name).open("xb") as out, (bundle / "model" / name).open("rb") as source:
                shutil.copyfileobj(source, out)
        output = artifacts(directory)
        check_files(directory, output)
        if signature(directory, output) != original:
            raise ValueError("Output architecture changed")
        if any(output.get(k) != v for k, v in tokenizer.items()):
            raise ValueError("Output tokenizer changed")
        if stopped(job):
            raise InterruptedError
        persist(Path(temp) / "candidate.json", dict(sources=request["sources"], license=license_id,
                artifacts=output, review_reference=request["review_reference"], approved=False))
        Path(temp).rename(job / "candidate")
    receipt("awaiting_review")


def directory_for(digest):
    job = ROOT / digest
    job.mkdir(mode=0o700, exist_ok=True)
    if job.is_symlink():
        raise ValueError("Invalid job directory")
    return job


def run_job(digest, request):
    job = directory_for(digest)
    def receipt(state):
        persist(job / "status.json", dict(job=digest, state=state, at=time.time(), device="cpu"))
    if (job / "candidate").exists():
        if (job / "candidate").is_symlink():
            raise ValueError("Invalid candidate")
        record = checked_json(job / "candidate" / "candidate.json", MAX_CONFIG)
        if (record.get("approved") is not False or record.get("sources") != request.get("sources")
                or record.get("review_reference") != request.get("review_reference")):
            raise ValueError("Candidate provenance mismatch")
        check_files(job / "candidate" / "model", record["artifacts"])
        receipt("awaiting_review")
        return
    marker = job / "staging.json"
    if marker.is_file():
        name = checked_json(marker, 1024)["name"]
        if not name.startswith("stage-") or Path(name).name != name:
            raise ValueError("Invalid staging record")
        stage = job / name
        if stage.is_dir() and not stage.is_symlink():
            shutil.rmtree(stage)
    receipt("validating_sources")
    try:
        merge(job, request, receipt)
    except InterruptedError:
        receipt("cancelled")
        return 2
    except Exception as error:
        persist(job / "status.json", dict(job=digest, state="failed", at=time.time(),
                                          reason=type(error).__name__))
        return 1
    return 0


def scheduled(digest, request):
    if set(request) != {"approved_queue"}:
        return {digest: request}
    items = request["approved_queue"]
    if not isinstance(items, list) or not 1 <= len(items) <= 8:
        raise ValueError("Invalid merge queue")
    jobs = {}
    for item in items:
        if not isinstance(item, dict) or item.get("approved_for_merge") is not True:
            raise ValueError("Missing job approval")
        raw = json.dumps(item, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
        key = hashlib.sha256(raw).hexdigest()
        if key in jobs:
            raise ValueError("Duplicate merge job")
        jobs[key] = item
    return jobs


def main():
    os.umask(0o077)
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, cancel)
    digest = os.environ["THINKFRAME_MERGE_SHA256"]
    request = read_manifest(INPUT / "merge.json", digest)
    jobs = scheduled(digest, request)
    with (ROOT / ".merge.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        queue = ROOT / f"queue-{digest}.json"
        persist(queue, {"review": digest, "jobs": list(jobs)})
        for key in jobs:
            job = directory_for(key)
            status = job / "status.json"
            if not status.exists():
                persist(status, dict(job=key, state="queued", at=time.time(), device="cpu"))

        if CONTROL is not None:
            # The control volume cannot supply recipes, weights or paths.
            persist(CONTROL / (digest + ".queue"), {"jobs":[
                {"job":key, "method":item["method"], "weight_percent":item["weight_percent"],
                 "sources":item["sources"]} for key,item in jobs.items()]})
            for key in jobs:
                status = checked_json(directory_for(key) / "status.json", 4096)
                persist(CONTROL / (key + ".status"), status)
            ticket = CONTROL / (digest + ".start")
            while not CANCELLED:
                persist(CONTROL / (digest + ".ready"), {"at":time.time()})
                if ticket.is_file() and not ticket.is_symlink():
                    approval = checked_json(ticket, 4096)
                    (CONTROL / (digest + ".ready")).unlink(missing_ok=True)
                    ticket.unlink()
                    if approval.get("review") == digest and 0 <= time.time()-approval["at"] <= 30:
                        break
                time.sleep(2)
            (CONTROL / (digest + ".ready")).unlink(missing_ok=True)

        failed = 0
        for key, item in jobs.items():
            if CANCELLED:
                raise SystemExit(2)
            status = checked_json(directory_for(key) / "status.json", 4096)
            if status.get("job") != key:
                raise ValueError("Job identity mismatch")
            # A queue restart resumes interrupted stages, never a terminal denial.
            if (CONTROL is not None or "approved_queue" in request) and status.get("state") in {"cancelled", "failed"}:
                failed = 1
                continue
            try:
                result = run_job(key, item)
            except (OSError, KeyError, TypeError, ValueError):
                result = 1
                persist(directory_for(key) / "status.json",
                        dict(job=key, state="failed", reason="InvalidRecovery", at=time.time()))
            failed = max(failed, result or 0)
        raise SystemExit(failed)


if __name__ == "__main__":
    main()
