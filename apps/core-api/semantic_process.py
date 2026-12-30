"""One bounded CPU child at a time for the existing private embedding service.

No ML library is imported into the HTTP parent. A request result is released
only after its exact process group has exited and been reaped. Uncertain spawn
or release makes this supervisor unavailable until an operator restarts it.
"""
import asyncio
import ctypes
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import signal
import sys
import threading

MAX_REQUEST_BYTES = 512 * 1024
MAX_RESPONSE_BYTES = 512 * 1024
MAX_READY_BYTES = 1024
SPAWN_SECONDS = 5
REAP_SECONDS = 5
BODY_SECONDS = 5
CPU_THREADS = 2


class SemanticUnavailable(RuntimeError):
    pass


def _integer(name, default, low, high):
    raw = os.environ.get(name, str(default))
    if not re.fullmatch(r"[0-9]{1,5}", raw) or not low <= int(raw) <= high:
        raise SemanticUnavailable("Invalid embedding process ceiling")
    return int(raw)


@dataclass(frozen=True)
class ProcessLimits:
    startup_seconds: int
    request_seconds: int
    cpu_seconds: int
    memory_mib: int

    @classmethod
    def configured(cls):
        result = cls(
            _integer("THINKFRAME_EMBEDDING_STARTUP_SECONDS", 20, 5, 30),
            _integer("THINKFRAME_EMBEDDING_REQUEST_SECONDS", 25, 5, 30),
            _integer("THINKFRAME_EMBEDDING_CPU_SECONDS", 120, 10, 180),
            _integer("THINKFRAME_EMBEDDING_MEMORY_MIB", 3584, 1024, 4096),
        )
        if result.startup_seconds + result.request_seconds > 50:
            raise SemanticUnavailable("Embedding wall-time ceilings exceed the private request bound")
        return result


def process_environment(limits: ProcessLimits):
    # Forward no service credentials, Python paths, preload libraries, proxy
    # settings or hub credentials to a model process.
    values = {
        "PATH": "/usr/local/bin:/usr/bin:/bin", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8",
        "HOME": "/tmp", "TMPDIR": "/tmp", "PYTHONDONTWRITEBYTECODE": "1",
        "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
        "TOKENIZERS_PARALLELISM": "false", "CUDA_VISIBLE_DEVICES": "",
        "THINKFRAME_EMBEDDING_STARTUP_SECONDS": str(limits.startup_seconds),
        "THINKFRAME_EMBEDDING_REQUEST_SECONDS": str(limits.request_seconds),
        "THINKFRAME_EMBEDDING_CPU_SECONDS": str(limits.cpu_seconds),
        "THINKFRAME_EMBEDDING_MEMORY_MIB": str(limits.memory_mib),
    }
    for key in ("AI_EMBEDDING_MODEL_REVISION", "AI_EMBEDDING_MODEL_MANIFEST_SHA256",
                "AI_EMBEDDING_MODEL_MANIFEST_FILE", "AI_EMBEDDING_MODEL_DIR"):
        value = os.environ.get(key, "")
        if not value or len(value) > 4096 or "\x00" in value:
            raise SemanticUnavailable("Approved embedding artifact configuration unavailable")
        values[key] = value
    for key in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
        values[key] = str(CPU_THREADS)
    return values


def enable_subreaper():
    if sys.platform != "linux":
        raise SemanticUnavailable("Supervised semantic execution requires the Linux service profile")
    library = ctypes.CDLL(None, use_errno=True)
    if library.prctl(36, 1, 0, 0, 0) != 0:  # PR_SET_CHILD_SUBREAPER
        raise SemanticUnavailable("Embedding process containment unavailable")


def shutdown_signals(supervisor):
    """Notify the child supervisor immediately, then preserve Uvicorn's handler."""
    if threading.current_thread() is not threading.main_thread():
        return lambda: None
    loop = asyncio.get_running_loop()
    previous = {sig: signal.getsignal(sig) for sig in (signal.SIGTERM, signal.SIGINT)}
    installed = {}
    for sig, prior in previous.items():
        if not callable(prior):
            # Default process termination is already contained by PDEATHSIG;
            # an embedding app cannot change a host's deliberate SIG_IGN.
            continue

        def interrupted(number, frame, handler=prior):
            loop.call_soon_threadsafe(supervisor.stopping.set)
            handler(number, frame)

        signal.signal(sig, interrupted)
        installed[sig] = interrupted

    def restore():
        for sig, installed_handler in installed.items():
            if signal.getsignal(sig) is installed_handler:
                signal.signal(sig, previous[sig])

    return restore


def ready_identity(identity):
    version, manifest, revision = identity
    return {"schema": "thinkframe.semantic-child-ready.v1", "version": version,
            "manifest_sha256": manifest, "model_revision": revision, "device": "cpu",
            "dimensions": 256, "max_sequence_tokens": 2048}


def _pairs(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError("Duplicate private embedding protocol key")
        value[key] = item
    return value


async def _frame(stream, maximum):
    length = int.from_bytes(await stream.readexactly(4), "big")
    if not 1 <= length <= maximum:
        raise SemanticUnavailable("Embedding process exceeded its IPC bound")
    return await stream.readexactly(length)


async def _discard(stream):
    # A rejected/partial frame must not leave a full pipe blocking wait().
    while await stream.read(8192):
        pass


async def release_process(process):
    if process.stdin is not None:
        process.stdin.close()
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except OSError:
        return False
    drain = asyncio.create_task(_discard(process.stdout))
    try:
        async with asyncio.timeout(REAP_SECONDS):
            await process.wait()
            await drain
            while True:
                try:
                    while os.waitpid(-process.pid, os.WNOHANG)[0]:
                        pass
                except ChildProcessError:
                    pass
                try:
                    os.killpg(process.pid, 0)
                except ProcessLookupError:
                    return True
                await asyncio.sleep(0.02)
    except (TimeoutError, OSError, RuntimeError):
        return False
    finally:
        drain.cancel()
        await asyncio.gather(drain, return_exceptions=True)


class SemanticSupervisor:
    def __init__(self, identity):
        self.identity = identity
        self.limits = ProcessLimits.configured()
        self.environment = process_environment(self.limits)
        self.slot = asyncio.Lock()
        self.stopping = asyncio.Event()
        self.poisoned = False
        self.ready = False
        self.active = set()
        self.pending_cleanup = set()
        self.process = None
        self.spawn = None

    def available(self):
        return self.ready and not self.poisoned and not self.stopping.is_set() and not self.slot.locked()

    def _track_cleanup(self, task):
        self.pending_cleanup.add(task)

        def finished(done):
            self.pending_cleanup.discard(done)
            if done.cancelled():
                self.poisoned = True
                return
            try:
                if done.result() is not True:
                    self.poisoned = True
            except BaseException:
                self.poisoned = True

        task.add_done_callback(finished)
        return task

    def _uncertain_spawn(self, spawning):
        self.poisoned = True

        async def collect():
            try:
                process = await asyncio.shield(spawning)
            except BaseException:
                return False
            self.process = process
            released = await release_process(process)
            if released:
                self.process = None
            return released

        self._track_cleanup(asyncio.create_task(collect()))

    async def _stage(self, task, seconds, *, closed, stopped, extra=()):
        watched = {task, stopped, *extra}
        if closed is not None:
            watched.add(closed)
        done, _ = await asyncio.wait(watched, timeout=seconds, return_when=asyncio.FIRST_COMPLETED)
        if stopped in done or closed is not None and closed in done:
            raise SemanticUnavailable("Embedding request interrupted")
        if task in done:
            return task.result()
        for other in extra:
            if other in done:
                # A failed exchange must not wait out the startup ceiling. A
                # complete exchange already passed its ready-frame check.
                other.result()
                return None
        raise TimeoutError("Embedding process deadline exceeded")

    async def _child(self, mode, payload, closed):
        process = None
        exchange = None
        ready_wait = None
        spawning = None
        uncertain_spawn = False
        stopped = asyncio.create_task(self.stopping.wait())
        try:
            command = Path(__file__).resolve().with_name("semantic_compute.py")
            spawning = asyncio.create_task(asyncio.create_subprocess_exec(
                sys.executable, "-I", "-B", str(command), mode, str(os.getpid()),
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL, start_new_session=True,
                close_fds=True, limit=4096, env=self.environment,
            ))
            self.spawn = spawning
            try:
                process = await self._stage(spawning, SPAWN_SECONDS, closed=closed, stopped=stopped)
            except BaseException:
                self._uncertain_spawn(spawning)
                uncertain_spawn = True
                raise
            self.process = process
            self.spawn = None
            ready = asyncio.Event()

            async def communicate():
                process.stdin.write(len(payload).to_bytes(4, "big") + payload)
                await process.stdin.drain()
                process.stdin.close()
                await process.stdin.wait_closed()
                header = json.loads(await _frame(process.stdout, MAX_READY_BYTES), object_pairs_hook=_pairs)
                if header != ready_identity(self.identity):
                    raise SemanticUnavailable("Embedding child artifact identity changed")
                ready.set()
                output = await _frame(process.stdout, MAX_RESPONSE_BYTES) if mode == "embed" else b""
                if await process.stdout.read(1):
                    raise SemanticUnavailable("Unexpected trailing embedding child output")
                await process.wait()
                if process.returncode != 0:
                    raise SemanticUnavailable("Embedding process did not finish successfully")
                return output

            exchange = asyncio.create_task(communicate())
            ready_wait = asyncio.create_task(ready.wait())
            await self._stage(ready_wait, self.limits.startup_seconds,
                              closed=closed, stopped=stopped, extra=(exchange,))
            return await self._stage(exchange, self.limits.request_seconds if mode == "embed" else REAP_SECONDS,
                                     closed=closed, stopped=stopped)
        finally:
            # Stop readers before the bounded cleanup drains the pipe. Cleanup
            # remains shielded and strongly referenced if the HTTP task itself
            # is cancelled again while the child is being reaped.
            if process is None and spawning is not None and not uncertain_spawn:
                self._uncertain_spawn(spawning)

            async def finish():
                tasks = [task for task in (exchange, ready_wait, stopped) if task is not None]
                for task in tasks:
                    task.cancel()
                if tasks:
                    await asyncio.gather(*tasks, return_exceptions=True)
                released = await release_process(process) if process is not None else True
                if released and process is not None:
                    self.process = None
                return released

            cleanup = self._track_cleanup(asyncio.create_task(finish()))
            try:
                released = await asyncio.shield(cleanup)
            except asyncio.CancelledError:
                self.poisoned = True
                raise
            except BaseException:
                self.poisoned = True
                raise SemanticUnavailable("Embedding process cleanup is unresolved") from None
            if not released:
                self.poisoned = True
                raise SemanticUnavailable("Embedding process release is unresolved")

    async def _run(self, mode, payload, closed=None):
        if (self.poisoned or self.stopping.is_set() or self.slot.locked()
                or mode == "embed" and not self.ready or len(payload) > MAX_REQUEST_BYTES):
            raise SemanticUnavailable("Embedding capacity unavailable")
        await self.slot.acquire()
        current = asyncio.current_task()
        self.active.add(current)
        try:
            return await self._child(mode, payload, closed)
        finally:
            self.active.discard(current)
            if self.process is not None or self.spawn is not None:
                self.poisoned = True
            if not self.poisoned:
                self.slot.release()

    async def start(self):
        enable_subreaper()
        await self._run("probe", b"")
        if self.poisoned or self.process is not None:
            raise SemanticUnavailable("Embedding startup process was not released")
        self.ready = True

    async def embed(self, body, closed):
        from datetime import datetime, timezone
        from semantic_embeddings import EmbeddingBatch, confirmed_batch

        if (body.version, body.manifest_sha256, body.model_revision) != self.identity:
            raise SemanticUnavailable("Embedding request artifact differs from the supervisor")
        started_at = datetime.now(timezone.utc)
        payload = body.model_dump_json(by_alias=True).encode("utf-8")
        raw = await self._run("embed", payload, closed)
        if self.poisoned or self.process is not None or closed.done():
            raise SemanticUnavailable("Embedding result is unavailable")
        # A child receipt alone is not enough: _run returns only after confirmed
        # release. Existing025 request, source and vector evidence stays exact.
        return confirmed_batch(body, EmbeddingBatch.model_validate_json(raw), started_at=started_at)

    async def close(self):
        self.ready = False
        self.stopping.set()
        pending = {task for task in self.active | self.pending_cleanup if task is not asyncio.current_task()}
        if pending:
            _, unresolved = await asyncio.wait(pending, timeout=SPAWN_SECONDS + REAP_SECONDS + 2)
            if unresolved:
                self.poisoned = True
                for task in self.active:
                    task.cancel()
        if self.process is not None and not self.pending_cleanup:
            cleanup = self._track_cleanup(asyncio.create_task(release_process(self.process)))
            released = await asyncio.shield(cleanup)
            if released:
                self.process = None
            else:
                self.poisoned = True
        if self.process is not None or self.pending_cleanup:
            self.poisoned = True


class SemanticHTTPBoundary:
    """Bound private JSON input before parsing and consume disconnect once."""
    def __init__(self, app):
        self.app = app
        self.connections = 0

    async def reject(self, send, status):
        body = b'{"detail":"Embedding request unavailable"}'
        await send({"type": "http.response.start", "status": status, "headers": [
            (b"content-type", b"application/json"), (b"cache-control", b"no-store"),
            (b"content-length", str(len(body)).encode("ascii")),
        ]})
        await send({"type": "http.response.body", "body": body})

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope.get("path") != "/embed":
            await self.app(scope, receive, send)
            return
        if self.connections >= 3:
            await self.reject(send, 503)
            return
        self.connections += 1
        disconnected = None
        try:
            raw = bytearray()
            async with asyncio.timeout(BODY_SECONDS):
                while True:
                    message = await receive()
                    if message["type"] == "http.disconnect":
                        return
                    if message["type"] != "http.request":
                        await self.reject(send, 400)
                        return
                    chunk = message.get("body", b"")
                    if len(raw) + len(chunk) > MAX_REQUEST_BYTES:
                        await self.reject(send, 413)
                        return
                    raw.extend(chunk)
                    if not message.get("more_body", False):
                        break

            async def closed():
                while True:
                    message = await receive()
                    if message["type"] == "http.disconnect":
                        return
                    # The complete request body was consumed above. Additional
                    # input is not part of this one exact embedding operation.
                    if message.get("body") or message.get("more_body"):
                        return

            disconnected = asyncio.create_task(closed())
            scope.setdefault("state", {})["semantic_disconnect"] = disconnected
            delivered = False

            async def replay():
                nonlocal delivered
                if not delivered:
                    delivered = True
                    return {"type": "http.request", "body": bytes(raw), "more_body": False}
                await asyncio.shield(disconnected)
                return {"type": "http.disconnect"}

            await self.app(scope, replay, send)
        except TimeoutError:
            await self.reject(send, 408)
        finally:
            self.connections -= 1
            if disconnected is not None:
                disconnected.cancel()
                await asyncio.gather(disconnected, return_exceptions=True)

