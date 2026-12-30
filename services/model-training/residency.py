"""Single-owner Linux supervisor for an operator-pinned local model pool."""
import fcntl
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import time
from uuid import uuid4



STATE = Path("/run/thinkframe/residency")
TARGET = Path("/run/thinkframe/selection/target")
POOL = Path("/models/pool")


def supervise(gguf=False):
    if gguf:
        from llama_pool import validate
    else:
        from provenance import approved_model
    engine = "llama.cpp" if gguf else "transformers"
    pool_key = "THINKFRAME_GGUF_POOL" if gguf else "THINKFRAME_TORCH_POOL"
    primary_key = "THINKFRAME_LOCAL_MODEL_SHA256" if gguf else "THINKFRAME_TORCH_MODEL_MANIFEST_SHA256"
    primary = os.environ[primary_key]
    allowed = set(os.environ[pool_key].split(","))
    if (os.getenv("THINKFRAME_BIND_ARTIFACT") != "true"
            or os.environ["THINKFRAME_REGISTRY_ARTIFACT"] != primary
            or os.environ["THINKFRAME_REGISTRY_ENGINE"] != engine
            or primary not in allowed or len(allowed) > 32
            or not all(re.fullmatch("[0-9a-f]{64}", d) for d in allowed)):
        raise ValueError("Invalid approved pool")
    owner = STATE / "owner"
    lock = owner.open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    instance = uuid4().hex
    stopping = False
    control = None
    child = None
    current = None
    stamp = None
    checkpoint = STATE / "previous.json"
    ready_capacity = None

    def remember(previous, desired):
        temp = STATE / (instance + ".previous")
        with temp.open("w") as output:
            json.dump(dict(engine=engine, previous=previous, desired=desired, selection_ns=stamp), output)
            output.flush()
            os.fsync(output.fileno())
        temp.replace(checkpoint)

    def prior(desired):
        if not checkpoint.is_file() or checkpoint.is_symlink():
            return None
        try:
            with checkpoint.open("rb") as source:
                raw = source.read(1025)
            if len(raw) > 1024:
                return None
            row = json.loads(raw)
            if (isinstance(row, dict) and row.get("engine") == engine and row.get("desired") == desired
                    and row.get("selection_ns") == stamp and row.get("previous") in allowed):
                return row["previous"]
        except (OSError, ValueError, TypeError):
            pass
        return None

    def stop(*_):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    def record(phase, digest, capacity=None):
        row = dict(selection_ns=stamp, engine=engine, capacity=capacity, instance=instance, phase=phase, digest=digest, at=time.time(),
                   pid=child.pid if child else None, physical_memory_reclaimed=None)
        temp = STATE / (instance + ".tmp")
        with temp.open("w") as output:
            json.dump(row, output)
            output.flush()
            os.fsync(output.fileno())
        temp.replace(STATE / "current.json")
        with (STATE / "transitions.jsonl").open("a") as history:
            history.write(json.dumps(row) + "\n")
            history.flush()
            os.fsync(history.fileno())

    def selection():
        try:
            if not TARGET.is_file() or TARGET.is_symlink():
                return None, None
            with TARGET.open("rb") as stream:
                raw = stream.read(66)
                changed = os.fstat(stream.fileno()).st_mtime_ns
            value = raw.decode("ascii").removesuffix("\n")
            return (value if value in allowed else None), changed
        except (OSError, UnicodeError):
            return None, None

    def unchanged(requested):
        return selection() == (requested, stamp)

    def sample_exit():
        if gguf or os.environ["THINKFRAME_REGISTRY_DEVICE"] != "cuda":
            return
        available = None
        try:
            sample = subprocess.run(
                [sys.executable, str(Path(__file__).with_name("admission.py"))],
                timeout=12, check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            value = int(sample.stdout)
            if value >= 0:
                available = value
        except (subprocess.SubprocessError, OSError, ValueError):
            pass
        readings = ready_capacity or {}
        event = dict(engine=engine, instance=instance, digest=current, pid=child.pid,
                     device=os.environ.get("THINKFRAME_GPU_UUID"), at=time.time(),
                     exit_code=child.returncode, before_load=readings.get("before_load"),
                     after_load=readings.get("device_free_bytes"), after_exit=available,
                     physical_memory_reclaimed=None)
        with (STATE / "gpu-exits.jsonl").open("a") as history:
            history.write(json.dumps(event) + "\n")
            history.flush()
            os.fsync(history.fileno())

    def drain():
        nonlocal child, current
        if child is None:
            return True
        record("draining", current)
        child.send_signal(signal.SIGUSR1)
        try:
            child.wait(timeout=75)
        except subprocess.TimeoutExpired:
            record("drain_timeout", current)
            return False
        sample_exit()
        record("exited", current)
        child = current = None
        return True

    def start(digest, requested):
        nonlocal child, current, control, ready_capacity
        record("loading", digest)
        if control is not None:
            os.close(control)
        gate, control = os.pipe()
        read, write = os.pipe()
        try:
            env = dict(os.environ, THINKFRAME_REGISTRY_ARTIFACT=digest,
                       **{primary_key: digest})
            child = subprocess.Popen([sys.executable, str(Path(__file__).with_name("llama_pool.py" if gguf else "serve.py")),
                                      "--owned-listener", str(write), str(gate)], env=env,
                                     pass_fds=(write, gate, lock.fileno()))
            os.close(write)
            write = None
            deadline = time.monotonic() + 120
            while not stopping and time.monotonic() < deadline and unchanged(requested):
                if select.select([read], [], [], .25)[0]:
                    payload = os.read(read, 512)
                    if payload and child.poll() is None and not stopping and unchanged(requested):
                        ready_capacity = json.loads(payload)
                        try:
                            os.write(control, b"1")
                        except BrokenPipeError:
                            break
                        current = digest
                        record("ready", digest, ready_capacity)
                        return True
                    break
            if gguf:
                child.terminate()
                try:
                    child.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    child.kill()
            else:
                child.kill()
            child.wait(timeout=15)
            child = None
            record("load_failed", digest)
            return False
        finally:
            os.close(gate)
            os.close(read)
            if write is not None:
                os.close(write)

    retry_at = 0
    last = None
    failures = 0
    blocked = None
    try:
        record("starting", None)
        while not stopping:
            desired, stamp = selection()
            if child and child.poll() is not None:
                failures += 1
                blocked = None
                if failures >= 3:
                    blocked = last
                sample_exit()
                record("lost", current)
                child = current = None
                retry_at = time.monotonic() + 15
            revision = (desired, stamp)
            if revision != last:
                last, retry_at, failures, blocked = revision, 0, 0, None
                if current and current == desired:
                    record("ready", current, ready_capacity)
            if blocked == revision:
                time.sleep(.5)
                continue
            if desired != current and time.monotonic() >= retry_at:
                retry_at = time.monotonic() + 30
                if desired:
                    directory = POOL / desired
                    try:
                        if gguf:
                            validate(desired)
                        elif directory.is_symlink() or (directory / "approved").is_symlink():
                            raise ValueError
                        else:
                            approved_model(directory / "approved", directory / "manifest.json", desired)
                    except (ValueError, OSError, TypeError, KeyError, RuntimeError, subprocess.SubprocessError):
                        blocked = revision
                        record("rejected", desired)
                        if current:
                            record("ready", current, ready_capacity)
                        elif not stopping and unchanged(desired):
                            fallback = prior(desired)
                            if fallback:
                                start(fallback, desired)
                        continue
                previous = current or prior(desired)
                if current and desired and unchanged(desired):
                    remember(current, desired)
                if stopping or not unchanged(desired) or not drain():
                    continue
                if desired and unchanged(desired) and not stopping and not start(desired, desired):
                    failures += 1
                    if previous and not stopping and unchanged(desired):
                        if start(previous, desired):
                            blocked = revision
                    if failures >= 3:
                        blocked = revision
                    retry_at = time.monotonic() + 30
            time.sleep(.5)
    finally:
        if child and not drain():
            child.wait()
        record("stopped", None)
