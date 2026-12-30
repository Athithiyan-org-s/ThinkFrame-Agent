"""Own a pinned llama-server behind a drainable, loopback-only listener."""
import asyncio
import hmac
import json
import os
from pathlib import Path
import signal
import re
import subprocess
import sys
import tempfile
import time

from aiohttp import ClientSession, ClientTimeout, UnixConnector, web
from gguf_metadata import read_gguf

ROOT = Path("/models/pool")
TOKEN = Path("/run/secrets/local-model-token")
GPU = "/opt/thinkframe/gpu-tools/gpu-guard"


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate field")
    return result


def canonical_request(data):
    payload = json.loads(data.decode("utf-8"), object_pairs_hook=unique_fields)
    encoded = json.dumps(payload, allow_nan=False, ensure_ascii=False, separators=(",", ":")).encode()
    return payload, encoded


def capacity(minimum=64):
    result = subprocess.run([GPU, str(minimum), "--sample"], capture_output=True, timeout=4, check=True)
    return int(result.stdout)


def approved_file(digest, timeout):
    # Operators may mount original filenames instead of renaming large weights.
    names = json.loads(os.getenv("THINKFRAME_GGUF_FILES") or "{}")
    if not isinstance(names, dict) or len(names) > 64:
        raise ValueError("Invalid file inventory")
    name = names.get(digest, digest + ".gguf")
    if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]{0,154}\.gguf", name):
        raise ValueError("Invalid GGUF filename")
    subprocess.run(["/opt/thinkframe/gguf-guard", digest, name], check=True, timeout=timeout)
    return read_gguf(ROOT / name, ROOT)


def projector_for(digest, meta):
    if digest not in os.getenv("THINKFRAME_VISION_MODELS", "").split(","):
        return None
    pin = os.environ["THINKFRAME_VISION_PROJECTOR"]
    if not re.fullmatch("[0-9a-f]{64}", pin):
        raise ValueError("Unpinned projector")
    projector = approved_file(pin, 30)
    if (not projector or not projector.projector or projector.embedding_width != meta.embedding_width
            or projector.quantization != "F16"):
        raise ValueError("Incompatible vision projector")
    return projector.path


def validate(digest):
    meta = approved_file(digest, 90)
    if not meta or meta.embedding or meta.projector or meta.context_length < 4096:
        raise ValueError("Unsupported chat model")
    return meta, projector_for(digest, meta)


def runtime_limits(meta, projector, slots, layers, budget):
    """Conservative weights, full-window KV and scratch estimates, in bytes."""
    mib = 1024**2
    threads = min(8, len(os.sched_getaffinity(0)))
    cgroup = Path("/sys/fs/cgroup")
    quota = cgroup / "cpu.max"
    if quota.is_file():
        maximum, period = quota.read_text().split()
        if maximum != "max":
            threads = min(threads, max(1, int(maximum) // int(period)))
    ram = next(int(line.split()[1]) * 1024 for line in Path("/proc/meminfo").read_text().splitlines()
               if line.startswith("MemAvailable:"))
    limit = cgroup / "memory.max"
    if limit.is_file() and (bound := limit.read_text().strip()) != "max":
        usage = dict(line.split() for line in (cgroup / "memory.stat").read_text().splitlines())
        ram = min(ram, int(bound) - int(usage["anon"]) - int(usage.get("kernel", 0)))
    if not meta.kv_bytes_per_token or not meta.layer_bytes:
        raise ValueError("Cannot bound attention cache and layer weights")
    vision = Path(projector).stat().st_size if projector else 0
    cache = meta.kv_bytes_per_token * slots * 4096
    if meta.size_bytes + vision + cache + 512 * mib > ram:
        raise MemoryError("Insufficient host headroom")
    batch = 512
    cache_type = "f16"
    if layers:
        # Honor the operator cap even when all layers would fit. Reserve the
        # entire projector and KV footprint before selecting trailing blocks.
        full = len(meta.layer_bytes)
        choices = []
        for kind, footprint in (("f16", cache), ("q8_0", (cache * 17 + 31) // 32)):
            for batch_size in (1024, 512, 256, 128):
                scratch = (256 + batch_size // 4) * mib
                remaining = budget * mib - vision - footprint - scratch
                if layers > full and remaining >= meta.size_bytes:
                    count = layers
                else:
                    count = 0
                    for size in reversed(meta.layer_bytes):
                        if count >= layers or remaining < size:
                            break
                        remaining -= size
                        count += 1
                choices.append((count, kind == "f16", batch_size, kind, footprint))
        layers, _, batch, cache_type, cache = max(choices)
        if not layers:
            raise MemoryError("No safe CUDA offload")
    return dict(threads=threads, batch=batch, layers=layers, kv_type=cache_type, kv_estimate=cache)


async def serve(write, gate):
    import fcntl

    digest = os.environ["THINKFRAME_LOCAL_MODEL_SHA256"]
    meta, projector = validate(digest)
    executable = next(p for p in (Path("/opt/llama/bin/llama-server"), Path("/usr/bin/llama-server"))
                      if p.is_file() and not p.is_symlink() and p.stat().st_uid == 0
                      and not p.stat().st_mode & 0o022 and os.access(p, os.X_OK))
    layers = int(os.getenv("THINKFRAME_LOCAL_GPU_LAYERS", "0"))
    slots = int(os.getenv("THINKFRAME_LOCAL_INFERENCE_SLOTS", "1"))
    if not 0 <= layers <= 999 or slots not in (1, 2):
        raise ValueError("Invalid runtime limits")
    if os.environ["THINKFRAME_REGISTRY_DEVICE"] != ("cuda" if layers else "cpu"):
        raise ValueError("Device mismatch")
    identity = "cpu"
    inherited = ()
    initial = loaded = None
    budget = 0
    if layers:
        identity = os.environ["THINKFRAME_GPU_UUID"]
        if not re.fullmatch(r"GPU-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", identity):
            raise ValueError("Invalid device")
        lock = Path(os.environ["THINKFRAME_GPU_LOCK_FILE"])
        if not lock.is_file() or lock.is_symlink():
            raise ValueError("Invalid lock")
        lease = lock.open("rb")
        fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
        inherited = (lease.fileno(),)
        os.environ.pop("CUDA_VISIBLE_DEVICES", None)
        os.environ.pop("CUDA_DEVICE_ORDER", None)
        budget = int(os.environ["THINKFRAME_LOCAL_GPU_MEMORY_MIB"])
        if not 512 <= budget <= 131072:
            raise ValueError("Invalid GPU budget")
        initial = capacity(budget)
    limits = runtime_limits(meta, projector, slots, layers, budget)
    alias = f"thinkframe-local-{digest}-llama-{identity}"
    with TOKEN.open("rb") as source:
        raw = source.read(259)
    if len(raw) > 258:
        raise ValueError("Invalid token length")
    key = raw.decode("ascii").strip()
    if not re.fullmatch("[A-Za-z0-9_-]{32,256}", key):
        raise ValueError("Invalid token")
    ready = False
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGUSR1, signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)
    with tempfile.TemporaryDirectory() as directory:
        socket = directory + "/server.sock"
        child = await asyncio.create_subprocess_exec(
            "/usr/bin/setpriv", "--pdeathsig", "KILL", str(executable), "--model", meta.path, "--alias", alias, "--host", socket,
            *(["--mmproj", projector] if projector else []),
            "--ctx-size", str(4096 * slots), "--no-context-shift", "--parallel", str(slots),
            "--threads", str(limits["threads"]), "--n-gpu-layers", str(limits["layers"]),
            "--batch-size", str(limits["batch"]), "--ubatch-size", str(min(512, limits["batch"])),
            "--cache-type-k", limits["kv_type"], "--cache-type-v", limits["kv_type"],
            "--flash-attn", "on" if limits["kv_type"] == "q8_0" else "auto",
            "--api-key-file", str(TOKEN), "--offline", "--no-webui", "--no-slots", "--no-cache-prompt", "--cache-ram", "0", "--log-disable",
            env={"PATH": "/usr/bin:/bin", "LD_LIBRARY_PATH": "/opt/llama/bin:/usr/local/cuda/lib64"},
            pass_fds=inherited)
        try:
            async with ClientSession(connector=UnixConnector(path=socket, limit=slots+2),
                                     headers={"Authorization": "Bearer " + key, "Accept-Encoding": "identity"},
                                     timeout=ClientTimeout(total=65)) as client:
                async def get(path):
                    async with client.get("http://localhost" + path, allow_redirects=False, timeout=3) as response:
                        response.raise_for_status()
                        return await response.json()

                sampling = asyncio.Lock()
                slots_available = asyncio.Semaphore(slots)
                admitted = 0

                async def relay(request):
                    if not ready or stop.is_set() or child.returncode is not None:
                        raise web.HTTPServiceUnavailable()
                    if len(request.headers.getall("Authorization", [])) != 1 or not hmac.compare_digest(
                                               request.headers["Authorization"].encode(),
                                               ("Bearer " + key).encode()):
                        raise web.HTTPUnauthorized()
                    nonlocal admitted
                    if request.method != "POST":
                        return await forward(request)
                    if admitted >= slots + 4:
                        raise web.HTTPTooManyRequests(headers={"Retry-After": "2"})
                    admitted += 1
                    try:
                        try:
                            await asyncio.wait_for(slots_available.acquire(), 5)
                        except asyncio.TimeoutError:
                            raise web.HTTPServiceUnavailable() from None
                        try:
                            if stop.is_set():
                                raise web.HTTPServiceUnavailable()
                            return await forward(request)
                        finally:
                            slots_available.release()
                    finally:
                        admitted -= 1

                async def forward(request):
                    data = None
                    if request.method == "POST":
                        if (len(request.headers.getall("Content-Type", [])) != 1
                                or request.content_type != "application/json"
                                or request.headers.getall("Content-Encoding", ["identity"]) != ["identity"]):
                            raise web.HTTPBadRequest()
                        try:
                            data = await asyncio.wait_for(request.read(), 5)
                            payload, data = canonical_request(data)
                        except (ValueError, RecursionError, asyncio.TimeoutError):
                            raise web.HTTPBadRequest() from None
                        if not isinstance(payload, dict) or payload.get("model") != alias:
                            raise web.HTTPConflict()
                        fields = {"model", "messages", "max_tokens", "stream", "n", "cache_prompt"}
                        streaming = payload.get("stream") is True
                        if streaming:
                            fields.add("stream_options")
                        if (set(payload) != fields or type(payload["stream"]) is not bool
                                or payload["cache_prompt"] is not False
                                or type(payload["n"]) is not int or payload["n"] != 1
                                or type(payload["max_tokens"]) is not int
                                or not 1 <= payload["max_tokens"] <= 512
                                or not isinstance(payload["messages"], list)
                                or not 1 <= len(payload["messages"]) <= 16
                                or streaming and (request.path.endswith("/input_tokens")
                                    or payload["stream_options"] != {"include_usage": True}
                                    or payload["stream_options"]["include_usage"] is not True)):
                            raise web.HTTPBadRequest()
                        for message in payload.get("messages", []):
                            if (not isinstance(message, dict) or set(message) != {"role", "content"}
                                    or message["role"] not in ("system", "user", "assistant")):
                                raise web.HTTPBadRequest()
                            parts = message.get("content")
                            if isinstance(parts, str):
                                if not 1 <= len(parts) <= 16384:
                                    raise web.HTTPBadRequest()
                                continue
                            if (not projector or len(payload["messages"]) != 1 or message["role"] != "user" or not isinstance(parts, list) or len(parts) != 2
                                    or not all(isinstance(part, dict) for part in parts)
                                    or set(parts[0]) != {"type", "text"} or not isinstance(parts[0]["text"], str)
                                    or not 1 <= len(parts[0]["text"]) <= 16384
                                    or set(parts[1]) != {"type", "image_url"}
                                    or not isinstance(parts[1]["image_url"], dict)
                                    or set(parts[1]["image_url"]) != {"url"}
                                    or not isinstance(parts[1]["image_url"]["url"], str)
                                    or parts[0].get("type") != "text" or parts[1].get("type") != "image_url"
                                    or not re.fullmatch("data:image/jpeg;base64,[A-Za-z0-9+/]+=*",
                                                        parts[1]["image_url"]["url"])):
                                raise web.HTTPBadRequest()
                        if layers:
                            try:
                                async with sampling:
                                    await asyncio.to_thread(capacity)
                            except (OSError, ValueError, subprocess.SubprocessError):
                                raise web.HTTPServiceUnavailable() from None
                    if stop.is_set():
                        raise web.HTTPServiceUnavailable()
                    async with client.request(request.method, "http://localhost" + request.path,
                                              data=data, headers={"Content-Type": "application/json"},
                                              allow_redirects=False) as response:
                        if layers and response.status == 200 and request.path.endswith("/input_tokens"):
                            body = await response.json()
                            body.update(capacity_checked=True, device_identity=identity)
                            return web.json_response(body)
                        result = web.StreamResponse(status=response.status, headers={
                            "Content-Type": response.headers.get("Content-Type", "application/json")})
                        await result.prepare(request)
                        async for chunk in response.content.iter_any():
                            await result.write(chunk)
                        return result

                from aiohttp import ClientError
                while child.returncode is None and not stop.is_set():
                    try:
                        if (await get("/health")).get("status") == "ok":
                            break
                    except (ClientError, asyncio.TimeoutError):
                        pass
                    await asyncio.sleep(.25)
                else:
                    return
                models = (await get("/v1/models"))["data"]
                props = await get("/props")
                if (len(models) != 1 or models[0]["id"] != alias or props["total_slots"] != slots
                        or props["default_generation_settings"]["n_ctx"] < 4096):
                    raise RuntimeError("Listener mismatch")
                # A healthy process that cannot measure its chat template
                # cannot serve registered runs. Reject before publishing ready.
                async with client.post("http://localhost/v1/chat/completions/input_tokens",
                        json={"model": alias, "messages": [{"role": "user", "content": "ready"}],
                              "max_tokens": 1, "stream": False, "n": 1, "cache_prompt": False},
                        allow_redirects=False, timeout=5) as response:
                    response.raise_for_status()
                    measurement = await response.json()
                    if (measurement.get("object") != "response.input_tokens"
                            or type(measurement.get("input_tokens")) is not int
                            or not 1 <= measurement["input_tokens"] < 4096):
                        raise RuntimeError("Tokenizer unavailable")
                if projector and props.get("modalities", {}).get("vision") is not True:
                    raise RuntimeError("Vision initialization failed")
                if layers:
                    loaded = capacity()
                    if initial - loaded > budget * 1024**2:
                        raise RuntimeError("Loaded footprint exceeds approved budget")
                app = web.Application(client_max_size=2**20, handler_args={"auto_decompress": False})
                for path in ("/health", "/props", "/v1/models"):
                    app.router.add_get(path, relay)
                for path in ("/v1/chat/completions", "/v1/chat/completions/input_tokens"):
                    app.router.add_post(path, relay)
                runner = web.AppRunner(app, access_log=None, shutdown_timeout=67)
                await runner.setup()
                try:
                    await web.TCPSite(runner, "127.0.0.1", 8040).start()
                    os.write(write, json.dumps(dict(**limits, context=4096, slots=slots, projector=os.getenv("THINKFRAME_VISION_PROJECTOR") if projector else None, architecture=meta.architecture,
                                                    quantization=meta.quantization, device_free_bytes=loaded)).encode())
                    os.close(write)
                    if os.read(gate, 1) != b"1":
                        return
                    ready = True
                    loop.add_reader(gate, stop.set)
                    while child.returncode is None and not stop.is_set():
                        try:
                            await asyncio.wait_for(stop.wait(), 5)
                        except asyncio.TimeoutError:
                            if (await get("/health")).get("status") != "ok":
                                break
                finally:
                    stop.set()
                    await runner.cleanup()
        finally:
            if child.returncode is None:
                child.terminate()
                try:
                    await asyncio.wait_for(child.wait(), 5)
                except asyncio.TimeoutError:
                    child.kill()
                    await child.wait()
            if layers:
                released = None
                try:
                    released = capacity()
                except (OSError, ValueError, subprocess.SubprocessError):
                    pass
                evidence = dict(digest=digest, pid=child.pid, device=identity, at=time.time(),
                                exit_code=child.returncode, before_load=initial, after_load=loaded,
                                after_exit=released, physical_memory_reclaimed=None)
                with Path("/run/thinkframe/residency/gpu-exits.jsonl").open("a") as history:
                    history.write(json.dumps(evidence) + "\n")
                    history.flush()
                    os.fsync(history.fileno())


if __name__ == "__main__":
    if len(sys.argv) == 1:
        from residency import supervise
        supervise(gguf=True)
    elif sys.argv[1] == "--owned-listener":
        asyncio.run(serve(int(sys.argv[2]), int(sys.argv[3])))
