"""Hugging Face-compatible local model discovery and registration.

Discovers models from HF_HOME, HF_HUB_CACHE, TRANSFORMERS_CACHE,
SENTENCE_TRANSFORMERS_HOME and external SSD directories. Supports safetensors,
GGUF, ONNX and quantized checkpoints. Never downloads models without explicit
approval. No Ollama dependency.
"""
import asyncio
import json
import os
import re
import struct
from dataclasses import dataclass, replace

import httpx
from fastapi import HTTPException
from enum import StrEnum
from hashlib import sha256
from pathlib import Path
from typing import Literal
from uuid import UUID, uuid4


HF_HOME = os.getenv("HF_HOME", os.path.expanduser("~/.cache/huggingface"))
HF_HUB_CACHE = os.getenv("HF_HUB_CACHE", os.path.join(HF_HOME, "hub"))
TRANSFORMERS_CACHE = os.getenv("TRANSFORMERS_CACHE", os.path.join(HF_HOME, "transformers"))
SENTENCE_TRANSFORMERS_HOME = os.getenv("SENTENCE_TRANSFORMERS_HOME", os.path.join(HF_HOME, "sentence-transformers"))


class ModelEngine(StrEnum):
    transformers = "transformers"
    llamacpp = "llama.cpp"
    onnx = "onnx"
    diffusers = "diffusers"


class ModelType(StrEnum):
    text_generation = "text_generation"
    embeddings = "embeddings"
    image_generation = "image_generation"
    audio = "audio"
    multimodal = "multimodal"


class ModelFormat(StrEnum):
    safetensors = "safetensors"
    gguf = "gguf"
    onnx = "onnx"
    pytorch_bin = "pytorch_bin"
    quantized = "quantized"


@dataclass(frozen=True)
class ModelDiscovery:
    model_id: str
    alias: str
    engine: ModelEngine
    model_type: ModelType
    format: ModelFormat
    path: str
    size_bytes: int
    config_hash: str
    context_length: int | None = None
    quantization: str | None = None
    capabilities: list[str] = None  # type: ignore[assignment]
    gpu_required: bool = False
    cpu_compatible: bool = True
    adapter_type: str | None = None  # lora, qlora, peft


    architecture: str | None = None
    embedding_width: int | None = None
    projector_candidates: tuple[str, ...] = ()


def _gguf(file: Path, root: Path) -> ModelDiscovery | None:
    """Read bounded v2/v3 metadata only. Never load tensor weights."""
    target = file.resolve(strict=True)
    if not target.is_relative_to(root) or not target.is_file():
        return None
    with target.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        limit = min(size, 64 << 20)
        digest = sha256()

        def read(n):
            if n < 0 or stream.tell() + n > limit:
                raise ValueError("GGUF metadata limit")
            raw = stream.read(n)
            if len(raw) != n:
                raise ValueError("Truncated GGUF")
            digest.update(raw)
            return raw

        def integer(n):
            return int.from_bytes(read(n), "little")

        def string(maximum):
            n = integer(8)
            if n > maximum:
                raise ValueError("GGUF string limit")
            return read(n)

        magic, version, tensors, count = struct.unpack("<4sIQQ", read(24))
        if magic != b"GGUF" or version not in (2, 3) or not 0 < tensors <= 100000 or not 0 < count <= 4096:
            return None
        widths = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
        fields = {}
        for _ in range(count):
            key = string(1024).decode("utf-8")
            if key in fields:
                return None
            kind = integer(4)
            value = None
            if kind == 8:
                raw = string(8 << 20)
                if key == "general.architecture":
                    value = raw.decode("ascii")
            elif kind == 9:
                element, length = integer(4), integer(8)
                if length > 2000000:
                    return None
                if element == 8:
                    for _ in range(length):
                        string(1 << 20)
                elif element in widths:
                    remaining = widths[element] * length
                    while remaining:
                        chunk = min(remaining, 65536)
                        read(chunk)
                        remaining -= chunk
                else:
                    return None
            elif kind in widths:
                raw = read(widths[kind])
                if kind in (0, 2, 4, 7, 10):
                    value = int.from_bytes(raw, "little")
            else:
                return None
            fields[key] = value
        if stream.tell() + tensors * 32 >= size:
            return None

    arch = fields.get("general.architecture")
    if not isinstance(arch, str) or not re.fullmatch(r"[a-z0-9_-]{1,64}", arch):
        return None
    projector = arch == "clip" and fields.get("clip.has_vision_encoder") == 1
    if (file.stem.lower().startswith("mmproj") or arch == "clip") and not projector:
        return None
    width = fields.get("clip.vision.projection_dim" if projector else arch + ".embedding_length")
    context = fields.get(arch + ".context_length")
    if not projector and (not context or not width):
        return None
    embedding = arch in {"bert", "nomic-bert", "jina-bert-v2"} or fields.get(arch + ".pooling_type") in (1, 2, 3)
    kind = ModelType.multimodal if projector else ModelType.embeddings if embedding else ModelType.text_generation
    quant = {0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 7: "Q8_0", 15: "Q4_K_M", 17: "Q5_K_M", 18: "Q6_K"}
    return ModelDiscovery(
        model_id=sha256(str(file).encode()).hexdigest()[:16], alias=file.stem,
        engine=ModelEngine.llamacpp, model_type=kind, format=ModelFormat.gguf,
        path=str(target), size_bytes=size, config_hash=digest.hexdigest()[:16],
        architecture=arch, embedding_width=width, context_length=context,
        quantization=quant.get(fields.get("general.file_type")),
        capabilities=["vision_projector"] if projector else [kind.value],
    )


class ModelRegistry:
    """Operator-scoped, in-memory catalog of local model files."""

    def __init__(self):
        self._models: dict[str, ModelDiscovery] = {}
        self._lock = asyncio.Lock()

    async def discover_models(self, workspace_id: str, actor_id: str) -> list[ModelDiscovery]:
        """Discover all Hugging Face models from configured directories."""
        async with self._lock:
            scan = asyncio.create_task(asyncio.to_thread(self._scan))
            try:
                models = await asyncio.shield(scan)
            except asyncio.CancelledError:
                await asyncio.gather(scan, return_exceptions=True)
                raise
            # Matching projection dimensions alone cannot prove vision support.
            # Report candidates only; runtime pairing still requires validation.
            projectors = [m for m in models.values() if "vision_projector" in m.capabilities]
            for key, model in models.items():
                if model.engine == ModelEngine.llamacpp and model.model_type == ModelType.text_generation:
                    candidates = tuple(p.model_id for p in projectors if p.embedding_width
                                       and p.embedding_width == model.embedding_width
                                       and Path(p.path).parent == Path(model.path).parent)
                    models[key] = replace(model, projector_candidates=candidates)
            self._models = models
            return list(models.values())

    def _scan(self) -> dict[str, ModelDiscovery]:
        roots = [HF_HOME, HF_HUB_CACHE, TRANSFORMERS_CACHE, SENTENCE_TRANSFORMERS_HOME]
        roots.extend(os.getenv("THINKFRAME_MODEL_DIRS", "").split(os.pathsep))
        models = {}
        seen = set()
        for directory in filter(None, roots):
            try:
                root = Path(directory).expanduser().resolve(strict=True)
                if not root.is_dir() or root == root.parent:
                    continue
                for folder, children, files in os.walk(root, followlinks=False):
                    base = Path(folder)
                    depth = len(base.relative_to(root).parts)
                    children[:] = sorted(d for d in children if d not in
                        {"blobs", "refs", ".git", ".locks"} and depth < 5)
                    if base in seen:
                        continue
                    seen.add(base)
                    if len(seen) > 4096:
                        return models
                    try:
                        for name in sorted(files):
                            file = base / name
                            if not name.lower().endswith(".gguf"):
                                continue
                            try:
                                model = _gguf(file, root)
                            except (OSError, ValueError, RuntimeError):
                                continue
                            if model:
                                models[model.model_id] = model
                        if "config.json" not in files or not any(
                            f.endswith((".safetensors", ".bin", ".onnx")) for f in files
                        ):
                            continue
                        if any(not (base / f).resolve().is_relative_to(root) for f in files):
                            continue
                        if not (base / "config.json").is_file() or (base / "config.json").stat().st_size > 1048576:
                            continue
                        model = self._discover_model(str(base))
                        if model:
                            key = model.model_id
                            if key in models:
                                key += "-" + sha256(str(base).encode()).hexdigest()[:12]
                            models[key] = replace(model, model_id=key)
                    except (OSError, RuntimeError, TypeError, ValueError, AttributeError, OverflowError):
                        continue
            except (OSError, RuntimeError):
                continue
        return models

    def _discover_model(self, path: str) -> ModelDiscovery | None:
        """Discover a single model from a directory."""
        try:
            config_path = os.path.join(path, "config.json")
            if not os.path.isfile(config_path):
                return None

            with open(config_path, "r") as f:
                config = json.load(f)

            model_id = Path(path).name
            alias = model_id.replace("_", "-").lower()

            # Determine engine
            architectures = config.get("architectures", [])
            model_type = config.get("model_type", "")
            if "ForCausalLM" in str(architectures) or "LlamaForCausalLM" in str(architectures):
                engine = ModelEngine.transformers
                model_type_enum = ModelType.text_generation
            elif "ForSequenceClassification" in str(architectures):
                engine = ModelEngine.transformers
                model_type_enum = ModelType.text_generation
            elif "ForMaskedLM" in str(architectures) or "BertModel" in str(architectures):
                engine = ModelEngine.transformers
                model_type_enum = ModelType.embeddings
            elif "StableDiffusion" in str(architectures):
                engine = ModelEngine.diffusers
                model_type_enum = ModelType.image_generation
            elif "Whisper" in str(architectures):
                engine = ModelEngine.transformers
                model_type_enum = ModelType.audio
            else:
                engine = ModelEngine.transformers
                model_type_enum = ModelType.text_generation

            # Determine format
            format_enum = ModelFormat.pytorch_bin
            files = os.listdir(path)
            if any(f.endswith(".safetensors") for f in files):
                format_enum = ModelFormat.safetensors
            elif any(f.endswith(".onnx") for f in files):
                format_enum = ModelFormat.onnx
                engine = ModelEngine.onnx

            # Compute size
            size_bytes = sum(
                os.path.getsize(os.path.join(path, f))
                for f in files
                if os.path.isfile(os.path.join(path, f))
            )

            # Config hash for change detection
            config_hash = sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()[:16]

            # Context length
            context_length = (
                config.get("max_position_embeddings")
                or config.get("n_ctx")
                or config.get("max_sequence_length")
            )
            if context_length:
                context_length = int(context_length)

            # Quantization
            quantization = config.get("quantization_config", {}).get("quant_method")

            # Capabilities
            capabilities = [model_type_enum.value]
            if model_type_enum == ModelType.text_generation:
                capabilities.append("chat_completion")

            # LoRA/PEFT detection
            adapter_type = None
            if "adapter_config.json" in files:
                adapter_type = "lora"
                capabilities.append("peft_adapter")

            return ModelDiscovery(
                model_id=model_id,
                alias=alias,
                engine=engine,
                model_type=model_type_enum,
                format=format_enum,
                path=path,
                size_bytes=size_bytes,
                config_hash=config_hash,
                context_length=context_length,
                quantization=quantization,
                capabilities=capabilities,
                gpu_required=format_enum == ModelFormat.gguf,
                cpu_compatible=True,
                adapter_type=adapter_type,
            )
        except (json.JSONDecodeError, OSError, ValueError):
            return None

    def get_model(self, model_id: str) -> ModelDiscovery | None:
        return self._models.get(model_id)

    def list_models(self) -> list[ModelDiscovery]:
        return list(self._models.values())

    def get_compatible_models(self, model_type: ModelType | None = None,
                              engine: ModelEngine | None = None,
                              cpu_only: bool = False) -> list[ModelDiscovery]:
        """Get models compatible with given constraints."""
        results = []
        for model in self._models.values():
            if model_type and model.model_type != model_type:
                continue
            if engine and model.engine != engine:
                continue
            if cpu_only and model.gpu_required:
                continue
            if model.adapter_type or "vision_projector" in model.capabilities:
                continue
            results.append(model)
        return results


_model_registry = ModelRegistry()


def install_hf_model_routes(app, credentials, authenticated_user, client):
    from offline_api import Bearer

    def authorize_catalog(actor):
        allowed = os.getenv("THINKFRAME_MODEL_CATALOG_ACTORS", "").split(",")
        if str(actor) not in {value.strip() for value in allowed}:
            raise HTTPException(403, "Local model catalog access required")

    registry = _model_registry

    @app.post("/v1/models/discover", response_model=list[dict])
    async def discover_models(authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(30), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                authorize_catalog(actor)
                # Discovery is local to this server and explicitly operator-scoped.
                models = await registry.discover_models(str(actor), str(actor))
                return [
                    {
                        "model_id": m.model_id,
                        "alias": m.alias,
                        "engine": m.engine.value,
                        "model_type": m.model_type.value,
                        "format": m.format.value,
                        "path": "catalog:" + m.model_id,
                        "size_bytes": m.size_bytes,
                        "config_hash": m.config_hash,
                        "context_length": m.context_length,
                        "architecture": m.architecture,
                        "embedding_width": m.embedding_width,
                        "projector_candidates": m.projector_candidates,
                        "quantization": m.quantization,
                        "capabilities": m.capabilities,
                        "gpu_required": m.gpu_required,
                        "cpu_compatible": m.cpu_compatible,
                        "adapter_type": m.adapter_type,
                    }
                    for m in models
                ]
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Model discovery unavailable") from None

    @app.get("/v1/models/{model_id}", response_model=dict)
    async def get_model(model_id: str, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                authorize_catalog(actor)
                model = registry.get_model(model_id)
                if model is None or not os.path.exists(model.path):
                    raise HTTPException(404, "Model not found")
                return {
                    "model_id": model.model_id,
                    "alias": model.alias,
                    "engine": model.engine.value,
                    "model_type": model.model_type.value,
                    "format": model.format.value,
                    "path": "catalog:" + model.model_id,
                    "size_bytes": model.size_bytes,
                    "config_hash": model.config_hash,
                    "context_length": model.context_length,
                    "architecture": model.architecture,
                    "embedding_width": model.embedding_width,
                    "projector_candidates": model.projector_candidates,
                    "quantization": model.quantization,
                    "capabilities": model.capabilities,
                    "gpu_required": model.gpu_required,
                    "cpu_compatible": model.cpu_compatible,
                    "adapter_type": model.adapter_type,
                }
        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Model lookup unavailable") from None
