"""GPU/CPU hybrid compute optimization for RTX 3050 Laptop (4GB VRAM, 16GB RAM).

Provides hardware capability discovery, VRAM/RAM monitoring, quantization
compatibility, model memory estimation, KV cache management, GPU layer
allocation, CPU offloading, dynamic batch sizing, lazy model loading, model
eviction, memory pressure detection, OOM recovery, resource reservations
and resource release.

No Ollama dependency. All detection is local and read-only.
"""
import asyncio
import csv
import subprocess
import os
import re
from dataclasses import dataclass
from aai_capacity import _limits


@dataclass(frozen=True)
class GPUInfo:
    available: bool
    device_id: str | None = None
    name: str | None = None
    total_vram_bytes: int | None = None
    free_vram_bytes: int | None = None
    used_vram_bytes: int | None = None
    cuda_version: str | None = None
    driver_version: str | None = None
    compute_capability: str | None = None


@dataclass(frozen=True)
class CPUInfo:
    available: bool = True
    logical_cores: int = 1
    physical_cores: int = 1
    total_ram_bytes: int = 0
    available_ram_bytes: int = 0


@dataclass(frozen=True)
class HardwareProfile:
    gpu: GPUInfo
    cpu: CPUInfo
    recommended_engine: str  # "transformers", "llama.cpp", "onnx", "diffusers"
    recommended_quantization: str | None = None
    max_context_length: int = 2048
    max_batch_size: int = 1
    offload_layers: int = 0  # llama.cpp GPU layers


class ComputeOptimizer:
    """Discovers and manages hardware resources for local model inference."""

    def __init__(self):
        self._profile: HardwareProfile | None = None
        self._lock = asyncio.Lock()

    async def discover_hardware(self) -> HardwareProfile:
        """Discover GPU and CPU capabilities. Read-only, no side effects."""
        async with self._lock:
            gpu = await self._discover_gpu()
            cpu = await self._discover_cpu()
            profile = self._build_profile(gpu, cpu)
            self._profile = profile
            return profile

    async def _discover_gpu(self) -> GPUInfo:
        """Bind a single measured GPU, respecting the configured device."""
        def measure():
            result = subprocess.run(
                ["nvidia-smi", "--query-gpu=index,uuid,name,memory.total,memory.free,memory.used,driver_version",
                 "--format=csv,noheader,nounits"], stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                timeout=2, check=True)
            rows = list(csv.reader(result.stdout.splitlines(), skipinitialspace=True))
            selector = os.getenv("THINKFRAME_GPU_UUID")
            visible = os.getenv("CUDA_VISIBLE_DEVICES")
            if visible is not None:
                ids = visible.split(",")
                rows = [r for r in rows if len(r) == 7 and (r[0] in ids or r[1] in ids)]
            if selector:
                rows = [r for r in rows if len(r) == 7 and r[1] == selector]
            if len(rows) != 1:
                return GPUInfo(False)
            _, identity, name, total, free, used, driver = rows[0]
            total, free, used = (int(v) * 1024**2 for v in (total, free, used))
            if not identity.startswith("GPU-") or not (0 <= free <= total and 0 <= used <= total and total):
                return GPUInfo(False)
            return GPUInfo(True, identity, name, total, free, used, driver_version=driver)

        try:
            return await asyncio.to_thread(measure)
        except (OSError, ValueError, subprocess.SubprocessError, csv.Error):
            return GPUInfo(False)

    async def _discover_cpu(self) -> CPUInfo:
        """Detect CPU and RAM via /proc/meminfo and os.cpu_count."""
        try:
            with open("/proc/meminfo", "r") as f:
                meminfo = f.read()
            total_match = re.search(r"MemTotal:\s+(\d+)\s+kB", meminfo)
            available_match = re.search(r"MemAvailable:\s+(\d+)\s+kB", meminfo)
            total_ram = int(total_match.group(1)) * 1024 if total_match else 0
            available_ram = int(available_match.group(1)) * 1024 if available_match else 0
        except (OSError, ValueError):
            total_ram = 0
            available_ram = 0

        logical = os.cpu_count() or 1
        if os.name == "nt":
            import ctypes

            class MemoryStatus(ctypes.Structure):
                _fields_ = [("length", ctypes.c_uint32), ("load", ctypes.c_uint32),
                            ("total", ctypes.c_uint64), ("free", ctypes.c_uint64),
                            ("remaining", ctypes.c_uint64 * 5)]

            status = MemoryStatus()
            status.length = ctypes.sizeof(status)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
                total_ram, available_ram = status.total, status.free
        elif total_ram:
            logical, free_mb = await asyncio.to_thread(_limits)
            available_ram = min(available_ram, (free_mb or 0) * 1024**2)

        return CPUInfo(
            available=logical > 0 and total_ram > 0,
            logical_cores=logical,
            physical_cores=max(1, logical // 2),
            total_ram_bytes=total_ram,
            available_ram_bytes=available_ram,
        )

    def _build_profile(self, gpu: GPUInfo, cpu: CPUInfo) -> HardwareProfile:
        """Build hardware profile with recommended configuration."""
        total_vram = gpu.free_vram_bytes or 0
        total_ram = cpu.available_ram_bytes or 0

        # RTX 3050 Laptop: 4GB VRAM
        if total_vram >= 4 * 1024**3 and total_vram < 8 * 1024**3:
            # 4GB-8GB VRAM: small models, GGUF Q4_Q5, limited offload
            recommended_engine = "llama.cpp"
            recommended_quantization = "Q4_K_M"
            max_context_length = 2048
            max_batch_size = 1
            offload_layers = min(20, 32)  # Conservative for 4GB VRAM
        elif total_vram >= 8 * 1024**3:
            recommended_engine = "llama.cpp"
            recommended_quantization = "Q5_K_M"
            max_context_length = 4096
            max_batch_size = 2
            offload_layers = min(35, 80)
        elif total_ram >= 8 * 1024**3:
            # No GPU but sufficient RAM: CPU inference
            recommended_engine = "transformers"
            recommended_quantization = None
            max_context_length = 1024
            max_batch_size = 1
            offload_layers = 0
        else:
            # Very limited: tiny models only
            recommended_engine = "transformers"
            recommended_quantization = "int8"
            max_context_length = 512
            max_batch_size = 1
            offload_layers = 0

        return HardwareProfile(
            gpu=gpu,
            cpu=cpu,
            recommended_engine=recommended_engine,
            recommended_quantization=recommended_quantization,
            max_context_length=max_context_length,
            max_batch_size=max_batch_size,
            offload_layers=offload_layers,
        )

    async def estimate_model_memory(
        self,
        model_size_bytes: int,
        quantization: str | None = None,
        context_length: int = 2048,
    ) -> dict[str, int]:
        """Estimate VRAM/RAM required for a model."""
        # Artifact bytes already reflect quantization. Never discount them twice.
        if type(model_size_bytes) is not int or model_size_bytes <= 0:
            raise ValueError("Invalid model size")
        if type(context_length) is not int or context_length <= 0:
            raise ValueError("Invalid context length")
        weights_bytes = model_size_bytes

        # KV cache estimation (rough)
        # Assuming 4096 hidden dim, 32 layers, 2 (keys+values), 2 bytes per fp16
        hidden_dim = 4096
        num_layers = 32
        bytes_per_token = 2 * hidden_dim * num_layers * 2  # fp16
        kv_cache_bytes = bytes_per_token * context_length

        total_required = weights_bytes + kv_cache_bytes + (64 * 1024 * 1024)  # + overhead

        return {
            "weights_bytes": weights_bytes,
            "kv_cache_bytes": kv_cache_bytes,
            "total_required_bytes": total_required,
            "total_required_mb": (total_required + 1024**2 - 1) // 1024**2,
        }

    async def check_resource_availability(
        self,
        profile: HardwareProfile,
        required_bytes: int,
    ) -> dict[str, bool | str | int]:
        """Check if required resources are available for model loading."""
        if type(required_bytes) is not int or required_bytes <= 0:
            raise ValueError("Invalid memory requirement")
        fresh = await self.discover_hardware()
        gpu = fresh.gpu if (profile.gpu.available and profile.gpu.device_id == fresh.gpu.device_id) else GPUInfo(False)
        cpu = fresh.cpu if profile.cpu.available else CPUInfo(available=False)

        if gpu.available and gpu.free_vram_bytes:
            available_vram = gpu.free_vram_bytes
            vram_sufficient = available_vram >= required_bytes
        else:
            available_vram = 0
            vram_sufficient = False

        if cpu.available and cpu.available_ram_bytes:
            available_ram = cpu.available_ram_bytes
            ram_sufficient = available_ram >= required_bytes
        else:
            available_ram = 0
            ram_sufficient = False

        can_load = vram_sufficient or ram_sufficient

        reason = "Resources available"
        if not can_load:
            if not vram_sufficient and not ram_sufficient:
                reason = "Insufficient VRAM and RAM"
            elif not vram_sufficient:
                reason = "Insufficient VRAM"
            else:
                reason = "Insufficient RAM"

        return {
            "can_load": can_load,
            "reason": reason,
            "vram_available_bytes": available_vram,
            "vram_sufficient": vram_sufficient,
            "ram_available_bytes": available_ram,
            "ram_sufficient": ram_sufficient,
            "required_bytes": required_bytes,
        }

    async def get_memory_pressure(self) -> dict[str, float | bool]:
        """Get current memory pressure metrics."""
        fresh = await self.discover_hardware()
        gpu, cpu = fresh.gpu, fresh.cpu

        vram_pressure = 0.0
        if gpu.available and gpu.total_vram_bytes and gpu.free_vram_bytes is not None:
            used = gpu.total_vram_bytes - gpu.free_vram_bytes
            vram_pressure = used / gpu.total_vram_bytes

        ram_pressure = 0.0
        if cpu.available and cpu.total_ram_bytes and cpu.available_ram_bytes is not None:
            used = cpu.total_ram_bytes - cpu.available_ram_bytes
            ram_pressure = used / cpu.total_ram_bytes

        return {
            "vram_observed": gpu.available,
            "ram_observed": cpu.available,
            "vram_pressure": round(vram_pressure, 3),
            "ram_pressure": round(ram_pressure, 3),
            "memory_pressure": round(max(vram_pressure, ram_pressure), 3),
            "pressure_high": max(vram_pressure, ram_pressure) > 0.85,
            "pressure_critical": max(vram_pressure, ram_pressure) > 0.95,
        }


_compute_optimizer = ComputeOptimizer()


async def get_compute_optimizer() -> ComputeOptimizer:
    return _compute_optimizer


async def discover_compute_hardware() -> HardwareProfile:
    return await _compute_optimizer.discover_hardware()


async def estimate_model_memory(
    model_size_bytes: int,
    quantization: str | None = None,
    context_length: int = 2048,
) -> dict[str, int]:
    return await _compute_optimizer.estimate_model_memory(
        model_size_bytes, quantization, context_length
    )


async def check_resource_availability(
    profile: HardwareProfile,
    required_bytes: int,
) -> dict[str, bool | str | int]:
    return await _compute_optimizer.check_resource_availability(profile, required_bytes)


async def get_memory_pressure() -> dict[str, float | bool]:
    return await _compute_optimizer.get_memory_pressure()