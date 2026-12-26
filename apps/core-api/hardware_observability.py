"""Opt-in host measurements. Never derive device utilization from job leases."""
import asyncio
import csv
import os
import re
from pathlib import Path
from time import monotonic

from worker_observability import metrics_listener


def read_small(path,limit):
    with Path(path).open("rb") as stream:
        data=stream.read(limit+1)
    if len(data)>limit:
        raise ValueError("Hardware sample too large")
    return data.decode("ascii")


def cpu_sample():
    rows=read_small("/proc/stat",262144).splitlines()
    aggregate=rows[0].split()
    count=sum(bool(re.fullmatch(r"cpu[0-9]+",row.split()[0])) for row in rows if row.split())
    if aggregate[0]!="cpu" or not 1<=count<=4096 or len(aggregate)<9:
        raise ValueError("CPU sample unavailable")
    # guest and guest_nice are already included in user/nice.
    parts=[int(v) for v in aggregate[1:9]]
    if any(v<0 for v in parts):
        raise ValueError("Invalid CPU sample")
    return count,sum(parts),parts[3]+parts[4]


def memory_sample():
    rows={}
    for line in read_small("/proc/meminfo",65536).splitlines():
        match=re.fullmatch(r"(MemTotal|MemAvailable):\s+([0-9]+) kB",line)
        if match:
            rows[match[1]]=int(match[2])
    total,available=rows["MemTotal"],rows["MemAvailable"]
    if not 0<=available<=total<=2**43 or not total:
        raise ValueError("Memory sample unavailable")
    return {"memory_total_mib":total//1024,"memory_available_mib":available//1024}


async def gpu_sample():
    # The host operator installs the vendor binary. No caller-supplied paths,
    # arguments, device names, subprocess environment or shell interpolation.
    if not Path("/usr/bin/nvidia-smi").is_file():
        raise ValueError("NVIDIA utility unavailable")
    proc=await asyncio.create_subprocess_exec("/usr/bin/nvidia-smi",
        "--query-gpu=uuid,utilization.gpu,memory.total,memory.used",
        "--format=csv,noheader,nounits",stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.DEVNULL,
        env={"PATH":"/usr/bin:/bin","LC_ALL":"C"})
    try:
        async with asyncio.timeout(4):
            data=await proc.stdout.readexactly(8193)
            raise ValueError("GPU sample too large")
    except asyncio.IncompleteReadError as end:
        data=end.partial
        async with asyncio.timeout(1):
            if await proc.wait()!=0:
                raise ValueError("GPU measurement unavailable")
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()
    rows=list(csv.reader(data.decode("ascii").splitlines(),skipinitialspace=True))
    if not 1<=len(rows)<=32:
        raise ValueError("Unsupported GPU measurement scope")
    seen=set(); utilization=[]; totals=[]; used=[]
    for row in rows:
        if len(row)!=4:
            raise ValueError("Invalid GPU sample")
        uid,util,total,memory=(v.strip() for v in row)
        if (not re.fullmatch(r"GPU-[0-9a-fA-F-]{36}",uid) or uid in seen
            or any(not re.fullmatch(r"[0-9]{1,9}",v) for v in (util,total,memory))):
            raise ValueError("GPU measurements unavailable")
        seen.add(uid)
        u,t,m=int(util),int(total),int(memory)
        if not 0<=u<=100 or not 0<=m<=t<=1048576 or t==0:
            raise ValueError("Invalid GPU values")
        utilization.append(u);totals.append(t);used.append(m)
    # Only aggregate measured values leave the exporter; UUIDs never do.
    return {"gpu_count":len(rows),"gpu_memory_total_mib":sum(totals),
        "gpu_memory_used_mib":sum(used),"gpu_utilization_mean_percent":sum(utilization)/len(rows),
        "gpu_utilization_max_percent":max(utilization)}


class HardwareMetrics:
    kinds=("hardware",)
    def __init__(self):
        self.cpu=None
        self.memory=None
        self.gpu=None
        self.sampled={}
        self.previous=None

    async def observe(self):
        while True:
            try:
                current=cpu_sample()
                prior=self.previous
                self.previous=current
                if prior and prior[0]==current[0] and current[1]>prior[1]:
                    elapsed=current[1]-prior[1];idle=current[2]-prior[2]
                    if not 0<=idle<=elapsed:
                        raise ValueError("CPU counters reset")
                    self.cpu={"cpu_logical_count":current[0],
                              "cpu_busy_percent":100*(elapsed-idle)/elapsed}
                    self.sampled["cpu"]=monotonic()
                else:self.cpu=None
            except (OSError,ValueError,IndexError,UnicodeError):
                self.cpu=None;self.previous=None
            try:
                self.memory=memory_sample();self.sampled["memory"]=monotonic()
            except (OSError,ValueError,KeyError,UnicodeError):
                self.memory=None
            try:
                self.gpu=await gpu_sample();self.sampled["gpu"]=monotonic()
            except (OSError,ValueError,TimeoutError,UnicodeError):
                self.gpu=None
            await asyncio.sleep(15)

    def render(self):
        lines=[]
        now=monotonic()
        for name in ("cpu","memory","gpu"):
            values=getattr(self,name)
            fresh=values is not None and now-self.sampled.get(name,0)<=45
            key="thinkframe_hardware_"+name+"_available"
            lines.extend(["# TYPE "+key+" gauge",f"{key} {int(fresh)}"])
            if fresh:
                for field,value in sorted(values.items()):
                    metric="thinkframe_hardware_"+field
                    lines.extend(["# TYPE "+metric+" gauge",f"{metric} {value:.3f}"])
        return ("\n".join(lines)+"\n").encode("ascii")


async def main():
    if os.getenv("THINKFRAME_WORKER_METRICS_ENABLED")!="true":
        raise RuntimeError("Explicit hardware exporter activation required")
    metrics=HardwareMetrics()
    task=asyncio.create_task(metrics.observe())
    try:
        async with metrics_listener(metrics):
            await asyncio.Event().wait()
    finally:
        task.cancel()
        await asyncio.gather(task,return_exceptions=True)


if __name__=="__main__":
    asyncio.run(main())
