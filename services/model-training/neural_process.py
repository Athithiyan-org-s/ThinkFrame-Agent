"""Process containment for the offline neural generator's single execution slot."""
import asyncio
import ctypes
import os
import signal
import sys
from time import monotonic

SPAWN_SECONDS = 5
REAP_SECONDS = 5
TERM_SECONDS = 0.5


def enable_subreaper():
    if sys.platform != "linux" or ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0) != 0:
        raise RuntimeError("Neural process reaping is unavailable")


def parent_death(parent):
    libc = ctypes.CDLL(None, use_errno=True)
    if parent <= 1 or os.getppid() != parent or libc.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
        raise RuntimeError("Neural supervisor identity unavailable")


async def _drain(stream):
    while await stream.read(8192):
        pass


def _signal_group(pid, number):
    try:
        os.killpg(pid, number)
    except ProcessLookupError:
        return False
    return True


async def _collect(process):
    await process.wait()
    while True:
        try:
            while os.waitpid(-process.pid, os.WNOHANG)[0]:
                pass
        except ChildProcessError:
            pass
        if not _signal_group(process.pid, 0):
            return
        await asyncio.sleep(0.02)


async def release(process):
    process.stdin.transport.abort()
    drain = asyncio.create_task(_drain(process.stdout))
    collection = asyncio.create_task(_collect(process))
    try:
        async with asyncio.timeout(REAP_SECONDS):
            if _signal_group(process.pid, signal.SIGTERM):
                done, _ = await asyncio.wait({collection}, timeout=TERM_SECONDS)
                if not done:
                    _signal_group(process.pid, signal.SIGKILL)
            await asyncio.gather(drain, collection)
        return True
    except (OSError, RuntimeError, TimeoutError):
        return False
    finally:
        for task in (drain, collection):
            task.cancel()
        await asyncio.gather(drain, collection, return_exceptions=True)


async def _transfer(process, payload, output_limit):
    for offset in range(0, len(payload), 65536):
        process.stdin.write(payload[offset:offset + 65536])
        await process.stdin.drain()
    process.stdin.close()
    await process.stdin.wait_closed()
    output = bytearray()
    while block := await process.stdout.read(8192):
        if len(output) + len(block) > output_limit:
            raise ValueError("Neural process exceeded its output ceiling")
        output.extend(block)
    return await process.wait(), bytes(output)


class NeuralProcess:
    def __init__(self):
        self.poisoned = False
        self.pending_cleanup = set()

    def _track(self, task):
        self.pending_cleanup.add(task)
        task.add_done_callback(self.pending_cleanup.discard)
        return task

    def _collect_pending_spawn(self, spawning, on_release, reason):
        self.poisoned = True

        async def collect():
            try:
                process = await asyncio.shield(spawning)
            except (OSError, ValueError, RuntimeError, asyncio.CancelledError):
                return
            if await release(process) and on_release is not None:
                on_release(None, reason, True)

        self._track(asyncio.create_task(collect()))

    async def run(self, payload, reader, entrypoint, *, pcm, deadline, output_limit, on_release=None, speech_binding=None):
        if self.poisoned:
            raise RuntimeError("Neural process release requires reconciliation")
        process = exchange = result = None
        reason = "process_error"
        closed = asyncio.create_task(reader.read(1))
        # These are the only two fixed child entrypoints. Neither request text
        # nor a model result can select a command or executable.
        mode = "compute-pcm" if pcm else "compute"
        try:
            remaining = deadline - monotonic()
            if remaining <= 0:
                if on_release is not None:
                    on_release(None, "deadline_before_start", False)
                raise TimeoutError("Neural execution deadline elapsed")
            env = dict(os.environ)
            env.pop("THINKFRAME_NEURAL_SUPERVISOR_RECEIPT_KEY_FILE", None)
            if speech_binding is not None:
                env["THINKFRAME_DELEGATED_SPEECH_BINDING"] = speech_binding
            else:
                env.pop("THINKFRAME_DELEGATED_SPEECH_BINDING", None)
            spawning = asyncio.create_task(asyncio.create_subprocess_exec(
                sys.executable, entrypoint, mode, str(os.getpid()), start_new_session=True, env=env,
                stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL, limit=8192,
            ))
            try:
                done, _ = await asyncio.wait({spawning, closed}, timeout=min(SPAWN_SECONDS, remaining),
                                             return_when=asyncio.FIRST_COMPLETED)
                reason = "peer_disconnected" if closed in done else "launch_timeout"
                if spawning in done:
                    process = spawning.result()
            except asyncio.CancelledError:
                reason = "supervisor_shutdown"
                raise
            finally:
                if not spawning.done() or spawning.cancelled():
                    self._collect_pending_spawn(spawning, on_release, reason)
                elif process is None and spawning.exception() is None:
                    # A request cancellation may land just as exec succeeds.
                    self._collect_pending_spawn(spawning, on_release, reason)
            if closed in done or process is None:
                raise TimeoutError("Neural process launch interrupted")
            exchange = asyncio.create_task(_transfer(process, payload, output_limit))
            done, _ = await asyncio.wait({exchange, closed}, timeout=max(0, deadline - monotonic()),
                                         return_when=asyncio.FIRST_COMPLETED)
            if closed in done or exchange not in done:
                reason = "peer_disconnected" if closed in done else "execution_deadline"
                raise TimeoutError("Neural execution interrupted")
            reason = "process_error"
            result = exchange.result()
            return result
        except asyncio.CancelledError:
            reason = "supervisor_shutdown"
            raise
        finally:
            async def finish():
                tasks = (closed,) if exchange is None else (closed, exchange)
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
                if process is None:
                    return True
                released = await release(process)
                if released and on_release is not None:
                    on_release(result, reason, True)
                return released

            cleanup = self._track(asyncio.create_task(finish()))
            try:
                released = await asyncio.shield(cleanup)
            except BaseException:
                self.poisoned = True
                raise
            if not released:
                self.poisoned = True
                raise RuntimeError("Neural process release is unresolved")
