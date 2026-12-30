"""Worker-local AAI capacity evidence. Sampling never grants execution rights."""
import asyncio
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
from uuid import UUID, uuid4

from tool_registry import ToolRegistry, ToolRequest, ToolUnavailable, enabled


def _read(path: Path) -> str:
    try:
        return path.read_text(encoding="ascii").strip()
    except (OSError, UnicodeError):
        return ""


def _number(raw: str) -> int:
    if not raw.isascii() or not raw.isdigit() or len(raw) > 20:
        raise ValueError("Invalid resource counter")
    return int(raw)


def _mount_path(field: str) -> PurePosixPath:
    path = PurePosixPath(re.sub(r"\\([0-7]{3})", lambda match: chr(int(match[1], 8)), field))
    if not path.is_absolute() or ".." in path.parts:
        raise ValueError("Invalid cgroup mount")
    return path


def _hierarchies(membership: str):
    """Resolve each controller against its visible mount, including hybrid hosts."""
    mounts = []
    for line in _read(Path("/proc/self/mountinfo")).splitlines():
        left, _, right = line.partition(" - ")
        fields, fs = left.split(), right.split()
        if len(fields) >= 5 and len(fs) >= 3 and fs[0] in ("cgroup", "cgroup2"):
            mounts.append((fs[0], _mount_path(fields[3]), _mount_path(fields[4]), fs[2].split(",")))

    groups = {}
    for line in membership.splitlines():
        hierarchy, controllers, name = line.split(":", 2)
        path = PurePosixPath(name)
        if not path.is_absolute() or ".." in path.parts:
            raise ValueError("Invalid cgroup membership")
        if hierarchy == "0" and not controllers:
            groups["unified"] = path
        for key in {"cpu", "memory"}.intersection(controllers.split(",")):
            groups[key] = path

    if not groups:
        raise ValueError("No visible resource hierarchy")
    for key, path in groups.items():
        unified = key == "unified"
        candidates = [(root, mount) for kind, root, mount, options in mounts
                      if path.is_relative_to(root) and
                      (kind == "cgroup2" if unified else kind == "cgroup" and key in options)]
        if not candidates:
            raise ValueError("Resource mount unavailable")
        root, mount = min(candidates, key=lambda item: len(item[0].parts))
        directory = mount / path.relative_to(root)
        while True:
            yield key, Path(directory.as_posix())
            if directory == mount:
                break
            directory = directory.parent


def _optional_limit(path: Path) -> str | None:
    # Absent controllers are normal at the global root. Permission and
    # other read failures must propagate instead of implying no limit.
    try:
        return path.read_text(encoding="ascii").strip()
    except FileNotFoundError:
        return None


def _limits() -> tuple[int, int | None]:
    try:
        cores = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cores = os.cpu_count() or 0
    try:
        available = None
        for line in _read(Path("/proc/meminfo")).splitlines():
            if line.startswith("MemAvailable:"):
                _, amount, unit = line.split()
                if unit == "kB":
                    available = _number(amount) * 1024

        membership = _read(Path("/proc/self/cgroup"))
        for controller, directory in _hierarchies(membership):
            if controller == "unified":
                # The global v2 root has no quota files. A container's
                # namespaced root can have both and must still be measured.
                cpu = _optional_limit(directory / "cpu.max")
                memory = _optional_limit(directory / "memory.max")
                if cpu is None and memory is None:
                    if _optional_limit(directory / "cgroup.controllers") is None:
                        raise ValueError("Unreadable hierarchy")
                    continue
                if cpu is not None:
                    quota, period = cpu.split()
                    interval = _number(period)
                    if not interval:
                        raise ValueError("Invalid CPU period")
                    if quota != "max":
                        cores = min(cores, _number(quota) // interval)
                if memory is None or memory == "max":
                    continue
                ceiling = _number(memory)
                used = _number(_read(directory / "memory.current"))
            elif controller == "cpu":
                quota = _read(directory / "cpu.cfs_quota_us")
                if quota != "-1":
                    period = _number(_read(directory / "cpu.cfs_period_us"))
                    cores = min(cores, _number(quota) // period)
                continue
            else:
                ceiling = _number(_read(directory / "memory.limit_in_bytes"))
                used = _number(_read(directory / "memory.usage_in_bytes"))
            if available is not None:
                available = min(available, max(0, ceiling - used))
        if _read(Path("/proc/self/cgroup")) != membership:
            raise ValueError("Worker moved during sampling")
        return cores, None if available is None else available // (1024 * 1024)
    except (ValueError, ZeroDivisionError, OSError):
        # Never substitute host totals for an unknown container budget.
        return 0, None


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
