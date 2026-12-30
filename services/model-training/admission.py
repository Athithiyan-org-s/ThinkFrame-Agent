"""Optional shared Linux device lease, held until process exit."""
import fcntl
import os
import stat
from uuid import UUID

_descriptor = None


def reserve_gpu():
    global _descriptor
    path = os.getenv("THINKFRAME_GPU_LOCK_FILE")
    if not path or _descriptor is not None:
        return
    fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError("Expected a GPU lock file")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except Exception:
        os.close(fd)
        raise RuntimeError("GPU slot unavailable") from None
    _descriptor = fd


def admit_cuda(torch, memory_mib, *, maximum_mib, headroom_mib=0, require_lock=False):
    """Admit one visible device and cap PyTorch allocations before loading weights."""
    if require_lock and not os.getenv("THINKFRAME_GPU_LOCK_FILE"):
        raise RuntimeError("A shared device lease is required")
    reserve_gpu()
    if (type(memory_mib) is not int or not 512 <= memory_mib <= maximum_mib
            or not torch.cuda.is_available() or torch.cuda.device_count() != 1):
        raise RuntimeError("One approved CUDA device and a memory budget are required")
    free, total = device_memory(torch)
    allowance = memory_mib * 1024**2
    if allowance + headroom_mib * 1024**2 > free or allowance > total:
        raise RuntimeError("CUDA memory budget unavailable")
    # Driver allocations outside PyTorch remain the host operator's responsibility.
    torch.cuda.set_per_process_memory_fraction(allowance / total, 0)


def device_memory(torch):
    expected = os.getenv("THINKFRAME_GPU_UUID")
    if expected:
        # A device index can change across host reboots. Fail closed when the
        # CUDA runtime cannot expose a comparable full device identity.
        try:
            device_id = torch.cuda.get_device_properties(0).uuid
            if isinstance(device_id, bytes):
                actual = UUID(bytes=device_id)
            else:
                actual = UUID(str(device_id).removeprefix("GPU-"))
        except (AttributeError, ValueError, TypeError):
            raise RuntimeError("CUDA device identity unavailable") from None
        if actual.int == 0 or expected != "GPU-" + str(actual):
            raise RuntimeError("CUDA device identity mismatch")
    free, total = torch.cuda.mem_get_info(0)
    return free, total


if __name__ == "__main__":
    # A short-lived process keeps CUDA initialization out of the supervisor.
    if not os.getenv("THINKFRAME_GPU_LOCK_FILE") or not os.getenv("THINKFRAME_GPU_UUID"):
        raise SystemExit(2)
    reserve_gpu()
    import torch
    if not torch.cuda.is_available() or torch.cuda.device_count() != 1:
        raise SystemExit(3)
    print(device_memory(torch)[0])
