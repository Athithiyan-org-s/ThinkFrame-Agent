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

    def target():
        try:
            if not TARGET.is_file() or TARGET.is_symlink():
                return None
            with TARGET.open("rb") as stream:
                raw = stream.read(66)
            value = raw.decode("ascii").rstrip("\n")
            return value if value in allowed else None
        except (OSError, UnicodeError):
            return None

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
        record("exited", current)
        child = current = None
        return True

    def start(digest, requested):
        nonlocal child, current
        record("loading", digest)
        nonlocal control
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
            while not stopping and time.monotonic() < deadline and target() == requested:
                if select.select([read], [], [], .25)[0]:
                    payload = os.read(read, 512)
                    if payload and child.poll() is None and not stopping and target() == requested:
                        capacity = json.loads(payload)
                        current = digest
                        record("ready", digest, capacity)
                        os.write(control, b"1")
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
            desired = target()
            if child and child.poll() is not None:
                failures += 1
                blocked = None
                if failures >= 3:
                    blocked = last
                record("lost", current)
                child = current = None
                retry_at = time.monotonic() + 15
            try:
                stamp = TARGET.stat().st_mtime_ns
            except OSError:
                stamp = None
            revision = (desired, stamp)
            if revision != last:
                last, retry_at, failures, blocked = revision, 0, 0, None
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
                            record("ready", current)
                        continue
                previous = current
                if stopping or target() != desired or not drain():
                    continue
                if desired and target() == desired and not stopping and not start(desired, desired):
                    failures += 1
                    if previous and not stopping and target() == desired:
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
