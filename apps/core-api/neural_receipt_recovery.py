"""Import signed local release evidence without repeating any computation."""
import asyncio
import json
import os
import stat
from uuid import UUID


SPOOL_LIMIT = 16384
PAGE_SIZE = 12
SPEECH_SOCKET = "/run/thinkframe/speech/recognizer.sock"
SPEECH_SEAL = b"SEAL-DELEGATED".ljust(64, b"\0")


def read_release_envelope(dispatch_id: str, *, speech: bool):
    # The binding chooses the file name. Neither the caller nor the receipt
    # can choose a directory or use a symbolic link to escape the spool.
    directory = "speech" if speech else "neural"
    try:
        if str(UUID(dispatch_id)) != dispatch_id:
            return None
        path = f"/run/thinkframe/{directory}/receipts/{dispatch_id}.receipt"
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
                return None
            raw = stream.read(SPOOL_LIMIT + 1)
        if len(raw) > SPOOL_LIMIT:
            return None
        envelope = json.loads(raw)
        if not isinstance(envelope, dict) or set(envelope) != {"body", "signature"}:
            return None
        if json.loads(envelope["body"])["binding"]["dispatch_id"] != dispatch_id:
            return None
        return {"p_body": envelope["body"], "p_signature": envelope["signature"]}
    except (OSError, ValueError, TypeError, KeyError, RecursionError):
        return None


async def seal_unused_speech(dispatch_id: str, binding):
    # Only the speech supervisor can convert this into a no-start receipt.
    # The DB provides a binding after accepting the primary stop receipt.
    if not isinstance(binding, dict) or binding.get("dispatch_id") != dispatch_id:
        return
    raw = json.dumps(binding, ensure_ascii=True, allow_nan=False).encode("ascii")
    if not 1 <= len(raw) <= 8192:
        return
    try:
        async with asyncio.timeout(2):
            reader, writer = await asyncio.open_unix_connection(SPEECH_SOCKET)
            try:
                writer.write(SPEECH_SEAL + len(raw).to_bytes(4, "big") + raw)
                await writer.drain()
                await reader.readexactly(4)
            finally:
                writer.close()
    except (OSError, TimeoutError, asyncio.IncompleteReadError):
        return


async def import_neural_receipt_page(rpc, after: str | None = None):
    pending = await rpc("pending_neural_receipt_import", {"p_after": after})
    if not isinstance(pending, list) or len(pending) > PAGE_SIZE:
        raise ValueError("Invalid neural receipt recovery page")
    last = after
    for item in pending:
        if not isinstance(item, dict):
            raise ValueError("Invalid neural receipt recovery entry")
        dispatch_id = item.get("dispatch_id")
        if (not isinstance(dispatch_id, str) or str(UUID(dispatch_id)) != dispatch_id
                or last is not None and dispatch_id <= last
                or type(item.get("primary")) is not bool or type(item.get("speech")) is not bool):
            raise ValueError("Invalid neural receipt recovery binding")
        last = dispatch_id
        for speech, key, operation in (
            (False, "primary", "record_neural_supervisor_release"),
            (True, "speech", "record_neural_speech_release"),
        ):
            if not item[key]:
                continue
            envelope = await asyncio.to_thread(read_release_envelope, dispatch_id, speech=speech)
            if envelope is None and speech and item.get("seal_binding") is not None:
                await seal_unused_speech(dispatch_id, item["seal_binding"])
                envelope = await asyncio.to_thread(read_release_envelope, dispatch_id, speech=True)
            if envelope is not None:
                await rpc(operation, envelope)
    return last if len(pending) == PAGE_SIZE else None
