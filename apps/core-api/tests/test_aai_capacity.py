"""Worker admission against simulated Linux resource hierarchies and service RPCs."""
import asyncio
import json
from pathlib import Path
from uuid import uuid4

import httpx
import pytest

import aai_capacity
from aai_worker import AAIRPC
from durable_worker import WorkerStore


@pytest.fixture
def host(monkeypatch):
    files = {
        "/proc/meminfo": "MemAvailable: 8388608 kB",
        "/proc/self/cgroup": "0::/tenant/job",
        "/proc/self/mountinfo": "1 0 0:30 / /cg rw - cgroup2 cgroup rw",
        "/cg/cgroup.controllers": "cpu memory",
        "/cg/tenant/cpu.max": "250000 100000",
        "/cg/tenant/memory.max": str(1024 << 20),
        "/cg/tenant/memory.current": str(700 << 20),
        "/cg/tenant/job/cpu.max": "max 100000",
        "/cg/tenant/job/memory.max": str(512 << 20),
        "/cg/tenant/job/memory.current": str(40 << 20),
    }

    def read(path, **kwargs):
        key = path.as_posix() if hasattr(path, "as_posix") else str(path)
        if key not in files:
            raise FileNotFoundError
        value = files[key]
        if isinstance(value, Exception):
            raise value
        return value

    monkeypatch.setattr(Path, "read_text", read)
    monkeypatch.setattr(aai_capacity.os, "sched_getaffinity", lambda _: set(range(8)), raising=False)
    return files


def test_nested_v2_takes_smallest_live_headroom(host):
    assert aai_capacity._limits() == (2, 324)
    host["/cg/tenant/job/cpu.max"] = "90000 100000"
    host["/cg/tenant/job/memory.current"] = str(520 << 20)
    assert aai_capacity._limits() == (0, 0)


def test_namespaced_root_with_escaped_mount(host):
    host["/proc/self/cgroup"] = "0::/"
    host["/proc/self/mountinfo"] = r"1 0 0:30 / /cg\040root ro - cgroup2 cgroup rw"
    host["/cg root/cpu.max"] = "400000 100000"
    host["/cg root/memory.max"] = "max"
    assert aai_capacity._limits() == (4, 8192)


def test_v1_split_controllers_and_subtree_mounts(host):
    host["/proc/self/cgroup"] = "4:cpu,cpuacct:/team/sub\n5:memory:/team"
    host["/proc/self/mountinfo"] = (
        "1 0 0:31 /team /cpus ro - cgroup cgroup rw,cpu,cpuacct\n"
        "2 0 0:32 /team /ram ro - cgroup cgroup rw,memory"
    )
    host.update({"/cpus/cpu.cfs_quota_us": "150000", "/cpus/cpu.cfs_period_us": "100000",
                 "/cpus/sub/cpu.cfs_quota_us": "-1", "/ram/memory.limit_in_bytes": str(256 << 20),
                 "/ram/memory.usage_in_bytes": str(129 << 20)})
    assert aai_capacity._limits() == (1, 127)


@pytest.mark.parametrize("path,bad", [
    ("/proc/self/cgroup", "0::/../../"),
    ("/proc/self/mountinfo", ""),
    ("/cg/tenant/cpu.max", PermissionError()),
    ("/cg/tenant/cpu.max", "max 0"),
    ("/cg/tenant/memory.max", ""),
    ("/cg/tenant/job/memory.current", "unknown"),
    ("/cg/tenant/memory.current", OSError()),
])
def test_no_host_fallback_on_unknown_limits(host, path, bad):
    host[path] = bad
    assert aai_capacity._limits() == (0, None)


def test_negative_observations_retire_slots_without_claim(monkeypatch):
    sample = dict(cpu_count=8, ram_free_mb=512, sandbox_ready=True)
    observed = []
    worker = uuid4()
    reply = {"ready": True}

    async def measure():
        return sample.copy()

    def respond(request):
        observed.append(json.loads(request.content))
        return httpx.Response(200, json=reply)

    monkeypatch.setattr(aai_capacity, "sample_capacity", measure)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            rpc = AAIRPC(client, worker)
            assert await rpc.ready() and rpc.parallel_limit == 4
            for cpu, ram, sandbox in [(0, 512, True), (4, None, True), (4, 127, True), (4, 512, False)]:
                sample.update(cpu_count=cpu, ram_free_mb=ram, sandbox_ready=sandbox)
                assert not await rpc.ready() and rpc.parallel_limit == 0
                assert await WorkerStore(rpc).claim(worker, 30, ("team_run",)) is None
                assert observed[-1]["p_sample"] == sample and observed[-1]["p_claim"] is False
            sample.update(ram_free_mb=128, sandbox_ready=True)
            assert await rpc.ready() and rpc.parallel_limit == 1
            reply["ready"] = 1
            assert not await rpc.ready() and rpc.parallel_limit == 0
            reply.clear()
            assert await rpc.capacity(claim=True) == b"{}"
            assert observed[-1]["p_claim"] is True

    asyncio.run(run())
