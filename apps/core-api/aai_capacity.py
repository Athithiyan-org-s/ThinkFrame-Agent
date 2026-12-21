"""Worker-local AAI capacity evidence. Sampling never grants execution rights."""
import asyncio
import os
from pathlib import Path
import shutil
import subprocess
from uuid import UUID, uuid4

from tool_registry import ToolRegistry, ToolRequest, ToolUnavailable, enabled


def _read(path: Path) -> str:
    try:
        return path.read_text(encoding="ascii").strip()
    except (OSError, UnicodeError):
        return ""


def _limits() -> tuple[int, int | None]:
    try:
        cores = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cores = os.cpu_count() or 0
    available = None
    for line in _read(Path("/proc/meminfo")).splitlines():
        if line.startswith("MemAvailable:"):
            fields = line.split()
            if len(fields) == 3 and fields[1].isdigit() and fields[2] == "kB":
                available = int(fields[1]) * 1024

    # Account for ancestor quotas as well as namespaced container roots.
    root = Path("/sys/fs/cgroup")
    directories = {root}
    for line in _read(Path("/proc/self/cgroup")).splitlines():
        if line.startswith("0::/"):
            relative = Path(line[3:].lstrip("/"))
            if ".." not in relative.parts:
                directories.update(root / parent for parent in (relative, *relative.parents))
    for directory in directories:
        quota = _read(directory / "cpu.max").split()
        if len(quota) == 2 and all(part.isdigit() for part in quota) and int(quota[1]):
            cores = min(cores, int(quota[0]) // int(quota[1]))
        ceiling = _read(directory / "memory.max")
        if ceiling.isdigit() and available is not None:
            current = _read(directory / "memory.current")
            if not current.isdigit():
                available = None
            else:
                available = min(available, max(0, int(ceiling) - int(current)))
    return cores, None if available is None else available // (1024 * 1024)


def _gpu_free() -> int | None:
    # Only report unambiguous single-device measurements. Never aggregate VRAM.
    executable = shutil.which("nvidia-smi")
    if not executable or os.getenv("CUDA_VISIBLE_DEVICES", "0") != "0":
        return None
    try:
        result = subprocess.run(
            [executable, "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=1.5, check=True,
        )
        raw = result.stdout.strip()
        return int(raw) if raw.isdigit() and len(raw) <= 9 else None
    except (OSError, subprocess.SubprocessError):
        return None


async def _sandbox_ready() -> bool:
    if not enabled() or not hasattr(asyncio, "open_unix_connection"):
        return False
    # No actor or workspace data. Only this fixed diagnostic input is allowed.
    scope = UUID(int=0)
    request = ToolRequest(invocation_id=uuid4(), workspace_id=scope, name="text_stats", input="ready")

    async def authorize(workspace):
        if workspace != scope or not enabled() or request.input != "ready" or request.name != "text_stats":
            raise ToolUnavailable("PROBE_DENIED")

    try:
        async with asyncio.timeout(1.5):
            result = await ToolRegistry().execute(request, authorize=authorize)
        return result.error is None and result.data == {
            "bytes": 5, "characters": 5, "lines": 1, "words": 1,
        }
    except (ToolUnavailable, TimeoutError, OSError, ValueError, NotImplementedError):
        return False


async def sample_capacity() -> dict:
    """Measure fresh whole CPU slots and free MiB. Unknown memory stays null."""
    (cores, ram), gpu, sandbox = await asyncio.gather(
        asyncio.to_thread(_limits), asyncio.to_thread(_gpu_free), _sandbox_ready()
    )
    return {"cpu_count": cores, "ram_free_mb": ram, "gpu_free_mb": gpu, "sandbox_ready": sandbox}
