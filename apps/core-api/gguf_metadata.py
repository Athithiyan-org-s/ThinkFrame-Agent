"""Bounded GGUF inspection shared by the local catalog and native runtime."""
import os
import re
import struct
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path


@dataclass(frozen=True)
class GGUFMetadata:
    path: str
    size_bytes: int
    config_hash: str
    architecture: str
    embedding_width: int | None
    context_length: int | None
    quantization: str | None
    projector: bool
    embedding: bool
    layer_bytes: tuple[int, ...]
    kv_bytes_per_token: int | None


_FILE_TYPES = {
    0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 7: "Q8_0",
    8: "Q5_0", 9: "Q5_1", 10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M",
    13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M", 16: "Q5_K_S",
    17: "Q5_K_M", 18: "Q6_K", 32: "BF16",
}


def read_gguf(file: Path, root: Path) -> GGUFMetadata | None:
    """Read bounded v2/v3 metadata only. Never load tensor weights."""
    root = root.resolve(strict=True)
    target = file.resolve(strict=True)
    if root == root.parent or not target.is_relative_to(root) or not target.is_file():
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
        string_budget = 2_000_000
        for _ in range(count):
            key = string(1024).decode("utf-8")
            if key in fields:
                return None
            kind = integer(4)
            value = None
            if kind == 8:
                raw = string(64 if key == "general.architecture" else 8 << 20)
                if key == "general.architecture":
                    value = raw.decode("ascii")
            elif kind == 9:
                element, length = integer(4), integer(8)
                if length > 2000000:
                    return None
                if element == 8:
                    string_budget -= length
                    if string_budget < 0:
                        return None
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
        # Tensor offsets are relative to the aligned data section. Inspect
        # descriptors only, leaving shape/type support to the native loader.
        metadata_hash = digest.hexdigest()[:16]
        alignment = fields.get("general.alignment", 32)
        if not alignment or alignment > 65536 or alignment & (alignment - 1):
            return None
        max_offset = 0
        names = set()
        offsets = {}
        for _ in range(tensors):
            name = string(256)
            rank = integer(4)
            if not name or name in names or not 1 <= rank <= 4:
                return None
            names.add(name)
            if any(not 0 < integer(8) <= 2**31 for _ in range(rank)):
                return None
            read(4)  # ggml_type
            offset = integer(8)
            if offset % alignment or offset in offsets:
                return None
            offsets[offset] = name
            max_offset = max(max_offset, offset)
        data_start = (stream.tell() + alignment - 1) // alignment * alignment
        if data_start + max_offset >= size:
            return None

    arch = fields.get("general.architecture")
    if not isinstance(arch, str) or not re.fullmatch(r"[a-z0-9_-]{1,64}", arch):
        return None
    projector = arch == "clip" and fields.get("clip.has_vision_encoder") == 1
    if (file.stem.lower().startswith("mmproj") or arch == "clip") and not projector:
        return None
    width = fields.get("clip.vision.projection_dim" if projector else arch + ".embedding_length")
    context = fields.get(arch + ".context_length")
    if (context or 0) > 2**31 - 1 or (width or 0) > 2**31 - 1:
        return None
    if not projector and (not context or not width):
        return None
    embedding = arch in {"bert", "nomic-bert", "jina-bert-v2"} or fields.get(arch + ".pooling_type") in (1, 2, 3)
    blocks = fields.get(arch + ".block_count")
    heads = fields.get(arch + ".attention.head_count")
    kv_heads = fields.get(arch + ".attention.head_count_kv", heads)
    sizes = []
    kv_bytes = None
    if (blocks and blocks <= 1024 and heads and heads <= 65536 and width and width % heads == 0
            and kv_heads and kv_heads <= heads):
        key_width = fields.get(arch + ".attention.key_length", width // heads)
        value_width = fields.get(arch + ".attention.value_length", width // heads)
        if key_width and value_width and max(key_width, value_width) <= 65536:
            kv_bytes = 2 * blocks * kv_heads * (key_width + value_width)
        sizes = [0] * blocks
        end = size - data_start
        for offset in sorted(offsets, reverse=True):
            match = re.match(rb"blk\.([0-9]{1,4})\.", offsets[offset])
            if match:
                index = int(match[1])
                if index >= blocks:
                    return None
                sizes[index] += end - offset
            end = offset
        if not all(sizes):
            sizes = []
    return GGUFMetadata(
        layer_bytes=tuple(sizes), kv_bytes_per_token=kv_bytes,
        path=str(target), size_bytes=size, config_hash=metadata_hash,
        architecture=arch, embedding_width=width, context_length=context,
        quantization=_FILE_TYPES.get(fields.get("general.file_type")),
        projector=projector, embedding=embedding,
    )
