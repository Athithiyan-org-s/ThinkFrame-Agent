"""Fail-closed loading of an operator-reviewed local EmbeddingGemma snapshot.

The manifest is separate from the immutable model directory. Approval is the
operator-pinned digest of its exact bytes, not a repository name or a model's
own claim. No file here downloads, promotes or activates an artifact.
"""
from dataclasses import dataclass
from hashlib import sha256
from importlib.metadata import version as installed_version
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import struct
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator

from semantic_embeddings import embedding_identity

MAX_MANIFEST = 128 * 1024
MAX_ARTIFACT_BYTES = 2 * 1024 * 1024 * 1024
MAX_FILES = 128
MODEL_DIRECTORIES = {"1_Pooling", "2_Dense", "3_Dense", "4_Normalize"}
ROOT_FILES = {
    "modules.json", "config.json", "config_sentence_transformers.json",
    "sentence_bert_config.json", "generation_config.json", "tokenizer_config.json",
    "special_tokens_map.json", "added_tokens.json", "tokenizer.json",
    "tokenizer.model", "model.safetensors", "README.md", "LICENSE", "LICENSE.txt",
    "NOTICE", "NOTICE.md", ".gitattributes",
}
REQUIRED_FILES = {
    "modules.json", "config.json", "config_sentence_transformers.json",
    "sentence_bert_config.json", "tokenizer_config.json", "tokenizer.json",
    "model.safetensors", "1_Pooling/config.json",
    "2_Dense/config.json", "2_Dense/model.safetensors",
    "3_Dense/config.json", "3_Dense/model.safetensors",
}
RUNTIME = {
    "sentence_transformers": "5.1.2", "transformers": "4.57.1",
    "torch": "2.9.1", "safetensors": "0.6.2",
}
Digest = Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
Label = Annotated[str, Field(min_length=1, max_length=160)]


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


class Runtime(Record):
    sentence_transformers: Literal["5.1.2"]
    transformers: Literal["4.57.1"]
    torch: Literal["2.9.1"]
    safetensors: Literal["0.6.2"]


class Artifact(Record):
    path: str = Field(min_length=1, max_length=160)
    sha256: Digest
    size_bytes: int = Field(strict=True, ge=1, le=MAX_ARTIFACT_BYTES)

    @model_validator(mode="after")
    def safe_path(self):
        parts = PurePosixPath(self.path).parts
        if (not parts or len(parts) > 2 or self.path != "/".join(parts)
                or any(part in (".", "..") for part in parts)):
            raise ValueError("Invalid semantic artifact path")
        if len(parts) == 1:
            allowed = parts[0] in ROOT_FILES
        else:
            allowed = parts[0] in MODEL_DIRECTORIES and parts[1] in {"config.json", "model.safetensors"}
        if not allowed:
            raise ValueError("Unsupported semantic artifact file")
        if (self.path.endswith(".json") and self.size_bytes > (64 * 1024 * 1024 if self.path == "tokenizer.json" else 4 * 1024 * 1024)
                or self.path.endswith(".model") and self.size_bytes > 16 * 1024 * 1024
                or self.path in {"README.md", "LICENSE", "LICENSE.txt", "NOTICE", "NOTICE.md", ".gitattributes"}
                and self.size_bytes > 1024 * 1024):
            raise ValueError("Semantic artifact exceeds its format bound")
        return self


class Manifest(Record):
    schema_id: Literal["thinkframe.semantic-artifact.v1"] = Field(alias="schema")
    model_id: Literal["google/embeddinggemma-300m"]
    revision: str = Field(pattern=r"^[0-9a-f]{40}$")
    dimensions: Literal[256]
    max_sequence_tokens: Literal[2048]
    approved_for_embeddings: bool = Field(strict=True)
    review_reference: Label
    license: Label
    license_review: str = Field(min_length=1, max_length=2000)
    runtime: Runtime
    files: list[Artifact] = Field(min_length=1, max_length=MAX_FILES)

    @model_validator(mode="after")
    def review(self):
        paths = [item.path for item in self.files]
        if (not self.approved_for_embeddings or len(paths) != len(set(paths))
                or not REQUIRED_FILES.issubset(paths)
                or sum(item.size_bytes for item in self.files) > MAX_ARTIFACT_BYTES):
            raise ValueError("Invalid reviewed semantic artifact set")
        for value in (self.review_reference, self.license, self.license_review):
            if not value.strip() or any(ord(c) < 32 and c not in "\n\t" or ord(c) == 127 for c in value):
                raise ValueError("Invalid artifact review metadata")
        return self


def _object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError("Duplicate semantic JSON key")
        value[key] = item
    return value


def _json(raw: bytes):
    return json.loads(raw.decode("utf-8"), object_pairs_hook=_object,
                      parse_constant=lambda _: (_ for _ in ()).throw(ValueError("Invalid JSON number")))


def _fingerprint(value: os.stat_result):
    return (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns, value.st_ctime_ns, value.st_mode)


def _canonical(raw: str, *, directory: bool) -> Path:
    path = Path(raw)
    if not raw or not path.is_absolute() or path.resolve(strict=True) != path:
        raise ValueError("Semantic artifacts require an absolute path without symlinks")
    current = Path(path.anchor)
    for part in path.parts[1:]:
        current = current / part
        if current.is_symlink():
            raise ValueError("Semantic artifact symlink is forbidden")
    value = path.lstat()
    if not (stat.S_ISDIR(value.st_mode) if directory else stat.S_ISREG(value.st_mode)):
        raise ValueError("Semantic artifact path has the wrong type")
    return path


def _open(path: Path):
    fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    value = os.fstat(fd)
    if not stat.S_ISREG(value.st_mode) or value.st_nlink != 1:
        os.close(fd)
        raise ValueError("Semantic artifact must be a single-link regular file")
    return os.fdopen(fd, "rb")


def _read(path: Path, maximum: int) -> bytes:
    with _open(path) as handle:
        before = os.fstat(handle.fileno())
        if not 1 <= before.st_size <= maximum:
            raise ValueError("Semantic file exceeds its read bound")
        data = handle.read(maximum + 1)
        if len(data) != before.st_size or _fingerprint(before) != _fingerprint(os.fstat(handle.fileno())):
            raise ValueError("Semantic file changed during read")
    return data


def _tree(root: Path):
    files, directories = {}, {"": _fingerprint(root.lstat())}
    for entry in os.scandir(root):
        relative = entry.name
        value = entry.stat(follow_symlinks=False)
        if stat.S_ISDIR(value.st_mode) and relative in MODEL_DIRECTORIES:
            directories[relative] = _fingerprint(value)
            for nested in os.scandir(entry.path):
                if len(files) >= MAX_FILES:
                    raise ValueError("Semantic artifact file count exceeded")
                nested_value = nested.stat(follow_symlinks=False)
                if not stat.S_ISREG(nested_value.st_mode) or nested_value.st_nlink != 1:
                    raise ValueError("Non-regular semantic artifact")
                files[relative + "/" + nested.name] = _fingerprint(nested_value)
        elif stat.S_ISREG(value.st_mode) and value.st_nlink == 1:
            files[relative] = _fingerprint(value)
        else:
            raise ValueError("Unsupported semantic artifact directory entry")
        if len(files) > MAX_FILES:
            raise ValueError("Semantic artifact file count exceeded")
    return files, directories


def _no_custom_configuration(value, *, depth=0):
    if depth > 16:
        raise ValueError("Semantic configuration nesting exceeds bound")
    if isinstance(value, dict):
        forbidden = {"auto_map", "_auto_class", "custom_pipelines", "quantization_config",
                     "adapter_config", "code_revision", "model_kwargs", "tokenizer_kwargs"}
        if forbidden.intersection(value):
            raise ValueError("Custom semantic model code or loader arguments are forbidden")
        for item in value.values():
            _no_custom_configuration(item, depth=depth + 1)
    elif isinstance(value, list):
        for item in value:
            _no_custom_configuration(item, depth=depth + 1)


def _configuration(root: Path, relative: str):
    value = _json(_read(root / relative, 4 * 1024 * 1024))
    if not isinstance(value, dict):
        raise ValueError("Invalid semantic module configuration")
    _no_custom_configuration(value)
    return value


def _safetensors(path: Path, expected_size: int):
    # Inspect the bounded, non-executable tensor header before a library loads
    # it. Pickle/bin fallbacks are never present in the approved file set.
    with _open(path) as handle:
        prefix = handle.read(8)
        if len(prefix) != 8:
            raise ValueError("Missing safetensors header")
        header_size = struct.unpack("<Q", prefix)[0]
        if not 1 <= header_size <= 8 * 1024 * 1024 or header_size + 8 >= expected_size:
            raise ValueError("Invalid safetensors header bound")
        raw = handle.read(header_size)
        if len(raw) != header_size:
            raise ValueError("Incomplete safetensors header")
        tensors = _json(raw)
    if not isinstance(tensors, dict) or not 1 <= len(tensors) <= 4096:
        raise ValueError("Invalid safetensors tensor inventory")
    intervals = []
    for name, tensor in tensors.items():
        if name == "__metadata__":
            if not isinstance(tensor, dict) or any(not isinstance(k, str) or not isinstance(v, str) for k, v in tensor.items()):
                raise ValueError("Invalid safetensors metadata")
            continue
        if not re.fullmatch(r"[A-Za-z0-9_.]{1,256}", name) or not isinstance(tensor, dict) or set(tensor) != {"dtype", "shape", "data_offsets"}:
            raise ValueError("Invalid semantic tensor")
        dtype = tensor["dtype"]
        shape, offsets = tensor["shape"], tensor["data_offsets"]
        if (dtype not in {"F32", "F16", "BF16"} or not isinstance(shape, list) or not 1 <= len(shape) <= 4
                or any(type(x) is not int or not 1 <= x <= 262144 for x in shape)
                or not isinstance(offsets, list) or len(offsets) != 2 or any(type(x) is not int for x in offsets)):
            raise ValueError("Unsupported semantic tensor shape")
        elements = 1
        for dimension in shape:
            elements *= dimension
        start, end = offsets
        if start < 0 or end - start != elements * (4 if dtype == "F32" else 2) or end > expected_size - header_size - 8:
            raise ValueError("Invalid semantic tensor byte range")
        intervals.append((start, end))
    cursor = 0
    for start, end in sorted(intervals):
        if start != cursor:
            raise ValueError("Semantic tensor ranges are not contiguous")
        cursor = end
    if cursor != expected_size - header_size - 8:
        raise ValueError("Semantic tensor size mismatch")


def _module_contract(root: Path):
    modules = _json(_read(root / "modules.json", 16384))
    expected = [
        ("Transformer", ""), ("Pooling", "1_Pooling"), ("Dense", "2_Dense"),
        ("Dense", "3_Dense"), ("Normalize", "4_Normalize"),
    ]
    if not isinstance(modules, list) or len(modules) != len(expected):
        raise ValueError("Unsupported semantic module graph")
    for index, ((kind, directory), module) in enumerate(zip(expected, modules, strict=True)):
        if module != {"idx": index, "name": str(index), "path": directory,
                      "type": "sentence_transformers.models." + kind}:
            raise ValueError("Custom semantic modules are forbidden")
    config = _configuration(root, "config.json")
    if (config.get("model_type") != "gemma3_text" or config.get("architectures") != ["Gemma3TextModel"]
            or config.get("hidden_size") != 768):
        raise ValueError("Unsupported semantic transformer architecture")
    for key, maximum in (("vocab_size", 262144), ("num_hidden_layers", 64), ("num_attention_heads", 64),
                         ("num_key_value_heads", 64), ("intermediate_size", 16384)):
        if type(config.get(key)) is not int or not 1 <= config[key] <= maximum:
            raise ValueError("Semantic transformer dimensions exceed their bounds")
    sentence = _configuration(root, "sentence_bert_config.json")
    if sentence != {"max_seq_length": 2048, "do_lower_case": False}:
        raise ValueError("Unsupported semantic tokenizer preprocessing")
    pooling = _configuration(root, "1_Pooling/config.json")
    if pooling.get("word_embedding_dimension") != 768 or pooling.get("pooling_mode_mean_tokens") is not True:
        raise ValueError("Unsupported semantic pooling")
    for index, dimensions in ((2, (768, 3072)), (3, (3072, 768))):
        dense = _configuration(root, f"{index}_Dense/config.json")
        if dense != {"in_features": dimensions[0], "out_features": dimensions[1], "bias": False,
                     "activation_function": "torch.nn.modules.linear.Identity"}:
            raise ValueError("Custom semantic dense activations are forbidden")
    tokenizer = _configuration(root, "tokenizer_config.json")
    if tokenizer.get("tokenizer_class") not in {"GemmaTokenizer", "GemmaTokenizerFast", "PreTrainedTokenizerFast"}:
        raise ValueError("Unsupported semantic tokenizer")
    for key in ("tokenizer_file", "vocab_file", "merges_file"):
        name = tokenizer.get(key)
        if name is not None and (not isinstance(name, str) or name not in ROOT_FILES or not (root / name).is_file()):
            raise ValueError("External semantic tokenizer file is forbidden")
    sentence = _configuration(root, "config_sentence_transformers.json")
    prompts = sentence.get("prompts")
    if not isinstance(prompts, dict) or not 2 <= len(prompts) <= 32:
        raise ValueError("Missing reviewed semantic prompts")
    if any(not isinstance(k, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,64}", k)
           or not isinstance(v, str) or len(v) > 2048 or "\x00" in v for k, v in prompts.items()):
        raise ValueError("Invalid reviewed semantic prompts")
    if any(not isinstance(prompts.get(kind), str) or not 1 <= len(prompts[kind]) <= 256 for kind in ("query", "document")):
        raise ValueError("Missing exact retrieval prompts")
    return {kind: prompts[kind] for kind in ("query", "document")}


@dataclass(frozen=True)
class Attestation:
    root: Path
    manifest_path: Path
    manifest: Manifest
    manifest_sha256: str
    files: dict
    directories: dict
    manifest_stat: tuple
    prompts: dict[str, str]

    def assert_unchanged(self):
        # The deployment mounts these files read-only. Metadata and manifest
        # byte fences reject operator replacement; reloading requires restart.
        if _canonical(str(self.root), directory=True) != self.root:
            raise ValueError("Semantic artifact root changed")
        if _canonical(str(self.manifest_path), directory=False) != self.manifest_path:
            raise ValueError("Semantic manifest changed")
        files, directories = _tree(self.root)
        if (files != self.files or directories != self.directories
                or _fingerprint(self.manifest_path.lstat()) != self.manifest_stat
                or sha256(_read(self.manifest_path, MAX_MANIFEST)).hexdigest() != self.manifest_sha256):
            raise ValueError("Reviewed semantic artifact changed")


def load_attestation() -> Attestation:
    _, manifest_sha, revision = embedding_identity()
    root = _canonical(os.environ.get("AI_EMBEDDING_MODEL_DIR", ""), directory=True)
    manifest_path = _canonical(os.environ.get("AI_EMBEDDING_MODEL_MANIFEST_FILE", ""), directory=False)
    if root.name != revision or manifest_path == root or root in manifest_path.parents:
        raise ValueError("Mount the exact revision and a separate reviewed manifest")
    raw = _read(manifest_path, MAX_MANIFEST)
    if sha256(raw).hexdigest() != manifest_sha:
        raise ValueError("Semantic manifest has not been approved")
    manifest = Manifest.model_validate(_json(raw))
    if manifest.revision != revision:
        raise ValueError("Semantic model revision differs from the manifest")
    for package, expected in RUNTIME.items():
        installed = installed_version(package.replace("_", "-"))
        if installed != expected and not (package == "torch" and installed == expected + "+cpu"):
            raise ValueError("Semantic runtime differs from the approved version")
    files, directories = _tree(root)
    if set(files) != {item.path for item in manifest.files}:
        raise ValueError("Semantic snapshot differs from the exact approved file set")
    for item in manifest.files:
        with _open(root / item.path) as handle:
            before = os.fstat(handle.fileno())
            if before.st_size != item.size_bytes or _fingerprint(before) != files[item.path]:
                raise ValueError("Semantic artifact size changed")
            digest = sha256()
            remaining = item.size_bytes
            while remaining:
                chunk = handle.read(min(1024 * 1024, remaining))
                if not chunk:
                    raise ValueError("Incomplete semantic artifact")
                digest.update(chunk)
                remaining -= len(chunk)
            if handle.read(1) or _fingerprint(before) != _fingerprint(os.fstat(handle.fileno())) or digest.hexdigest() != item.sha256:
                raise ValueError("Semantic artifact digest changed")
        if item.path.endswith(".safetensors"):
            _safetensors(root / item.path, item.size_bytes)
    prompts = _module_contract(root)
    attestation = Attestation(root, manifest_path, manifest, manifest_sha, files, directories,
                              _fingerprint(manifest_path.lstat()), prompts)
    attestation.assert_unchanged()
    return attestation

