"""Exec-only CPU embedding child. No server, credentials or durable writes."""
import ctypes
import json
import os
from pathlib import Path
import resource
import signal
import sys

# Isolated Python excludes the working directory. Add only this installed,
# operator-owned source directory, never a path from the model or request.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from semantic_process import (
    CPU_THREADS, MAX_READY_BYTES, MAX_REQUEST_BYTES, MAX_RESPONSE_BYTES,
    ProcessLimits, ready_identity,
)


def contain(parent, limits):
    if sys.platform != "linux" or parent < 1 or os.getppid() != parent:
        raise RuntimeError("Embedding supervisor unavailable")
    library = ctypes.CDLL(None, use_errno=True)
    if library.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
        raise RuntimeError("Embedding parent-death protection unavailable")
    if library.prctl(38, 1, 0, 0, 0) != 0:  # PR_SET_NO_NEW_PRIVS
        raise RuntimeError("Embedding child privilege containment unavailable")
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))
    resource.setrlimit(resource.RLIMIT_NOFILE, (128, 128))
    resource.setrlimit(resource.RLIMIT_CPU, (limits.cpu_seconds, limits.cpu_seconds))
    memory = limits.memory_mib * 1024**2
    resource.setrlimit(resource.RLIMIT_AS, (memory, memory))
    for name in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
        os.environ[name] = str(CPU_THREADS)
    os.environ["CUDA_VISIBLE_DEVICES"] = ""
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["TOKENIZERS_PARALLELISM"] = "false"
    os.umask(0o077)


def input_frame(mode):
    header = sys.stdin.buffer.read(4)
    if len(header) != 4:
        raise ValueError("Missing embedding input frame")
    size = int.from_bytes(header, "big")
    if size > MAX_REQUEST_BYTES or (mode == "probe" and size != 0) or (mode == "embed" and size == 0):
        raise ValueError("Embedding input exceeds its IPC bound")
    data = sys.stdin.buffer.read(size)
    if len(data) != size or sys.stdin.buffer.read(1):
        raise ValueError("Incomplete embedding input frame")
    return data


def write_frame(stream, value, maximum):
    if not 1 <= len(value) <= maximum:
        raise ValueError("Embedding output exceeds its IPC bound")
    pending = memoryview(len(value).to_bytes(4, "big") + value)
    while pending:
        written = stream.write(pending[:65536])
        if written is None or written <= 0:
            raise ValueError("Embedding output pipe closed")
        pending = pending[written:]
    stream.flush()


def compute(model, attestation, body):
    from datetime import datetime, timezone
    from hashlib import sha256
    from semantic_embeddings import EmbeddingBatch, EmbeddingEvidence, request_digest, validate_vectors, vectors_digest

    attestation.assert_unchanged()
    # Match025 exactly: an explicit approved query/document prefix, no implicit
    # default prompt, and complete loaded-tokenizer measurement before encode.
    prepared = [(attestation.prompts[body.kind] + text).strip() for text in body.texts]
    tokenized = model.tokenizer(prepared, add_special_tokens=True, truncation=False,
                                padding=False, return_attention_mask=False)
    input_tokens = [len(ids) for ids in tokenized["input_ids"]]
    if (len(input_tokens) != len(prepared)
            or any(not 1 <= count <= attestation.manifest.max_sequence_tokens for count in input_tokens)):
        raise ValueError("Embedding input exceeds the loaded tokenizer context")
    result = model.encode(prepared, prompt="", batch_size=8, normalize_embeddings=True,
                          convert_to_numpy=True, show_progress_bar=False).tolist()
    vectors = validate_vectors([[round(float(x), 8) for x in row] for row in result], len(body.texts))
    attestation.assert_unchanged()
    evidence = EmbeddingEvidence.model_validate({
        "schema": "thinkframe.semantic-evidence.v2", "version": body.version,
        "manifest_sha256": body.manifest_sha256, "model_revision": body.model_revision,
        "dimensions": 256, "kind": body.kind, "scope": body.scope,
        "request_digest": request_digest(body),
        "text_digests": [sha256(text.encode("utf-8")).hexdigest() for text in body.texts],
        "vectors_digest": vectors_digest(vectors), "input_tokens": input_tokens,
        "created_at": datetime.now(timezone.utc),
    })
    return EmbeddingBatch(evidence=evidence, vectors=vectors)


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("probe", "embed") or not sys.argv[2].isdigit():
        raise ValueError("Invalid embedding child invocation")
    mode, parent = sys.argv[1], int(sys.argv[2])
    limits = ProcessLimits.configured()
    contain(parent, limits)
    raw = input_frame(mode)
    # Keep model/library output out of the exact bounded protocol and logs.
    wire = os.fdopen(os.dup(sys.stdout.fileno()), "wb", buffering=0)
    with open(os.devnull, "wb") as discard:
        os.dup2(discard.fileno(), sys.stdout.fileno())
        os.dup2(discard.fileno(), sys.stderr.fileno())
    from semantic_artifacts import load_attestation
    from semantic_embeddings import EmbeddingRequest, embedding_identity

    identity = embedding_identity()
    body = EmbeddingRequest.model_validate_json(raw) if mode == "embed" else None
    if body is not None and (body.version, body.manifest_sha256, body.model_revision) != identity:
        raise ValueError("Embedding child request identity changed")
    attestation = load_attestation()
    import torch
    from sentence_transformers import SentenceTransformer

    torch.set_num_threads(CPU_THREADS)
    torch.set_num_interop_threads(1)
    model = SentenceTransformer(str(attestation.root), device="cpu", truncate_dim=256,
                                local_files_only=True, trust_remote_code=False,
                                model_kwargs={"use_safetensors": True})
    model.eval()
    if (model.max_seq_length != attestation.manifest.max_sequence_tokens
            or any(model.prompts.get(kind) != prefix for kind, prefix in attestation.prompts.items())):
        raise ValueError("Loaded embedding model differs from its attestation")
    attestation.assert_unchanged()
    write_frame(wire, json.dumps(ready_identity(identity), separators=(",", ":")).encode("utf-8"), MAX_READY_BYTES)
    if body is not None:
        with torch.inference_mode():
            result = compute(model, attestation, body)
        write_frame(wire, result.model_dump_json(by_alias=True).encode("utf-8"), MAX_RESPONSE_BYTES)
    wire.close()
    # No private output files or pending durable writes exist. Bypass native
    # runtime teardown hooks; the supervisor still confirms exit and reaping.
    os._exit(0)


if __name__ == "__main__":
    try:
        main()
    except BaseException:
        os._exit(1)

