"""Opt-in public Hugging Face GGUF transfers from operator-pinned sources."""
import asyncio
import hashlib
import os
import shutil
import tempfile
from pathlib import Path
from urllib.parse import urljoin

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, Field, TypeAdapter

from admin_ssrf import resolve_and_pin_url
from gguf_metadata import read_gguf


class Source(BaseModel, extra="forbid", frozen=True):
    repository: str = Field(pattern=r"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$", max_length=192)
    revision: str = Field(pattern="^[a-f0-9]{40}$")
    filename: str = Field(pattern=r"^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.gguf$", max_length=150)
    size_bytes: int = Field(strict=True, gt=0, le=256 << 30)
    sha256: str = Field(pattern="^[a-f0-9]{64}$")

    def destination(self, root: Path):
        return root / f"tf-{self.sha256}-{self.filename}"


class Transfer(BaseModel, extra="forbid"):
    source: Source
    action: str = Field(pattern="^(install|delete)$")


def sources(roots):
    try:
        entries = TypeAdapter(list[Source]).validate_json(os.getenv("THINKFRAME_HF_SOURCES", "[]"))
        if entries and (len(entries)>128 or len({s.sha256 for s in entries}) != len(entries)
                        or not roots or roots[0].parent == roots[0] or not os.getenv("THINKFRAME_MODEL_DIRS")
                        or roots[0] != Path(os.environ["THINKFRAME_MODEL_DIRS"].split(os.pathsep)[0].strip()).resolve()):
            raise ValueError()
        return entries
    except ValueError:
        raise HTTPException(503, "Check the approved Hugging Face sources and model directory") from None


async def download(source, stream):
    url = f"https://huggingface.co/{source.repository}/resolve/{source.revision}/{source.filename}"
    digest = hashlib.sha256()
    size = 0
    for _ in range(4):
        target = await asyncio.to_thread(resolve_and_pin_url, url)
        if target.port != 443 or target.hostname not in {
            "huggingface.co", "cdn-lfs.huggingface.co", "cdn-lfs.hf.co",
            "cdn-lfs-us-1.hf.co", "cas-bridge.xethub.hf.co",
        }:
            raise ValueError()
        ip = target.pinned_ip
        address = f"[{ip}]" if ":" in ip else ip
        async with httpx.AsyncClient(trust_env=False, timeout=45) as client:
            async with client.stream("GET", f"https://{address}{target.path_and_query}",
                    headers={"Host":target.hostname, "Accept-Encoding":"identity"},
                    extensions={"sni_hostname":target.hostname}) as response:
                if response.is_redirect and response.headers.get("location"):
                    url = urljoin(url, response.headers["location"])
                    continue
                if response.status_code != 200:
                    raise ValueError()
                async for block in response.aiter_raw(1 << 20):
                    size += len(block)
                    if size > source.size_bytes:
                        raise ValueError()
                    digest.update(block)
                    await asyncio.to_thread(stream.write, block)
                if size != source.size_bytes or digest.hexdigest() != source.sha256:
                    raise ValueError()
                return
    raise ValueError()


async def stage(root, source):
    if shutil.disk_usage(root).free < source.size_bytes + (1 << 30):
        raise HTTPException(507, "Insufficient free model storage")
    with tempfile.NamedTemporaryFile(dir=root, suffix=".part", delete=False) as stream:
        path = Path(stream.name)
        try:
            await asyncio.wait_for(download(source, stream), timeout=3600)
            stream.close()
            if not await asyncio.to_thread(read_gguf, path, root):
                raise ValueError()
            return path
        except BaseException:
            stream.close()
            path.unlink(missing_ok=True)
            raise


def checked_identity(path, source):
    if path.is_symlink() or not path.is_file() or path.stat().st_size != source.size_bytes:
        raise HTTPException(409, "Managed file missing or changed")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        identity = os.fstat(stream.fileno())
        while block := stream.read(1 << 20):
            digest.update(block)
    if digest.hexdigest() != source.sha256:
        raise HTTPException(409, "Managed file digest changed")
    return identity
