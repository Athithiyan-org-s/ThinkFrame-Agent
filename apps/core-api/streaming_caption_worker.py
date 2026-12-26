"""One exact bounded PCM range at a time in the existing neural job ledger."""
import asyncio
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
from time import monotonic
from uuid import UUID

from caption_revisions import CaptionCue, serialize_caption
from durable_worker import JobFailure, JobOutcomeUnknown, WorkerUnavailable, WorkerStore
from longform_worker import publish_media_checkpoint
from streaming_caption_media import StreamingAttempt as ChunkAttempt, source_cues
from streaming_pcm import manifest as pcm_manifest, pcm_source, source_spool, with_source_authority


def _canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


async def require_current(current, expected, *, consumed=False):
    try:
        if await current() != expected:
            raise JobFailure("MEDIA_SCOPE_CHANGED")
    except WorkerUnavailable:
        # Authority loss and transport uncertainty cannot be distinguished by
        # this RPC. In particular, do not retry a possibly consumed invocation.
        raise JobOutcomeUnknown() from None
    except JobFailure:
        if consumed:
            raise JobOutcomeUnknown() from None
        raise


async def _generate_ranges(job, worker, rpc, generate, current, expected, stream, pcm):
    command, source, caption_source, authorization = expected
    contract = authorization["execution_contract"]
    manifest = contract["manifest"]
    if source is None or caption_source is not None or command.prompt != "captions-stream":
        raise JobFailure("STREAMING_SOURCE_CHANGED")
    binding = {**WorkerStore.binding(job, worker), "p_grant_digest": authorization["grant_digest"]}
    contract_digest = sha256(_canonical(contract).encode()).hexdigest()
    format = "srt" if command.route.family == "speech-caption-srt" else "vtt"

    async def checkpoint(ordinal=None):
        try:
            report = json.loads(await rpc("read_neural_streaming_checkpoint", {**binding, "p_ordinal": ordinal}))
            if (not isinstance(report, dict) or report.get("schema") != "thinkframe.neural-streaming-checkpoint.v2"
                    or tuple(report.get(key) for key in ("workspace_id", "actor_id", "id", "grant_digest", "contract_digest"))
                    != (str(job.workspace_id), str(job.actor_id), str(job.id), authorization["grant_digest"], contract_digest)
                    or not isinstance(report.get("parts"), list) or len(report["parts"]) != manifest["chunk_count"]):
                raise ValueError("Checkpoint scope changed")
            for spec, part in zip(manifest["chunks"], report["parts"], strict=True):
                if (not isinstance(part, dict) or set(part) != set(spec) | {"attempts", "complete"}
                        or any(part[key] != value for key, value in spec.items())
                        or not isinstance(part["attempts"], list) or len(part["attempts"]) > 1
                        or type(part["complete"]) is not bool):
                    raise ValueError("Checkpoint range changed")
                attempts = [ChunkAttempt.model_validate(value) for value in part["attempts"]]
                if ([attempt.attempt for attempt in attempts] != list(range(1, len(attempts)+1))
                        or part["complete"] != (sum(attempt.state == "published" for attempt in attempts) == 1)
                        or sum(attempt.state == "published" for attempt in attempts) > 1):
                    raise ValueError("Checkpoint attempt history changed")
            selected = report.get("selected")
            if selected is not None:
                if (not isinstance(selected, dict)
                        or set(selected) != {"ordinal", "id", "fence", "sha256", "bytes", "data"}
                        or ordinal is None or selected.get("ordinal") != ordinal
                        or not 1 <= ordinal <= manifest["chunk_count"]):
                    raise ValueError("Unexpected checkpoint bytes")
                published = [row for row in report["parts"][ordinal-1]["attempts"] if row["state"] == "published"]
                if (len(published) != 1 or any(selected.get(key) != published[0].get(key)
                        for key in ("id", "fence", "sha256", "bytes"))):
                    raise ValueError("Checkpoint receipt changed")
                data = base64.b64decode(selected["data"], validate=True)
                if len(data) != selected["bytes"] or sha256(data).hexdigest() != selected["sha256"]:
                    raise ValueError("Checkpoint artifact integrity failed")
            return report
        except WorkerUnavailable:
            # The claim/checkpoint may already exist. Let the durable lease and
            # a new fence recover it instead of repeating a possibly admitted call.
            raise JobOutcomeUnknown() from None
        except (KeyError, TypeError, ValueError):
            raise JobFailure("STREAMING_CHECKPOINT_CHANGED") from None

    progress = await checkpoint()
    for spec, part in zip(manifest["chunks"], progress["parts"], strict=True):
        if part["complete"] or len(part["attempts"]) >= contract["chunk_attempt_limit"]:
            continue
        await require_current(current, expected)
        chunk_raw = pcm.chunk_bytes(stream, spec["start_sample"], spec["end_sample"])
        if len(chunk_raw) != spec["input_bytes"] or sha256(chunk_raw).hexdigest() != spec["input_sha256"]:
            raise JobFailure("STREAMING_CHUNK_CHANGED")
        if (job.deadline - datetime.now(timezone.utc)).total_seconds() < contract["chunk_execution_contract"]["wall_seconds"]:
            raise JobFailure("DEADLINE_EXCEEDED")
        try:
            admitted = json.loads(await rpc("begin_neural_streaming_chunk", {
                **binding, "p_ordinal": spec["ordinal"], "p_input_sha256": spec["input_sha256"],
            }))
        except (WorkerUnavailable, ValueError):
            raise JobOutcomeUnknown() from None
        if (not isinstance(admitted, dict) or type(admitted.get("ordinal")) is not int
                or admitted["ordinal"] != spec["ordinal"]):
            # The admission may have committed without an intact receipt.
            raise JobOutcomeUnknown
        if admitted.get("state") in ("published", "exhausted"):
            continue
        try:
            receipt = ChunkAttempt.model_validate({key: value for key, value in admitted.items() if key != "ordinal"})
            if receipt.state != "started" or receipt.fence != job.fence or str(UUID(admitted["id"])) != admitted["id"]:
                raise ValueError("Changed chunk fence")
        except (KeyError, ValueError, TypeError):
            raise JobOutcomeUnknown from None
        chunk_payload = {
            "route": command.route.model_dump(exclude_none=True), "seed": 0, "prompt": "captions-pcm",
            "vision": {"token": source["token"], "mime": "audio/wav", "sha256": spec["input_sha256"],
                       "data": base64.b64encode(chunk_raw).decode("ascii")},
            "execution_contract": contract["chunk_execution_contract"],
        }
        started = monotonic()
        expires = datetime.fromisoformat(authorization["expires_at"])
        deadline = min(job.deadline, expires)
        seconds = min(contract["chunk_execution_contract"]["wall_seconds"],
            (deadline-datetime.now(timezone.utc)).total_seconds())
        if seconds <= 0:
            # Admission is already consumed; a replacement cannot replay it.
            raise JobOutcomeUnknown()

        async def check_consumed():
            await require_current(current, expected, consumed=True)

        async def invoke():
            remaining = min(seconds, (deadline-datetime.now(timezone.utc)).total_seconds())
            if remaining <= 0:
                raise JobOutcomeUnknown()
            return await generate(_canonical(chunk_payload).encode(), dispatch_id=receipt.id, seconds=remaining, maximum_bytes=16384)

        try:
            # Interrupt the private socket on a lost fence, revoked grant or
            # source change. Socket closure is not a process-reaping receipt.
            async with asyncio.timeout(seconds):
                output = await with_source_authority(invoke, check_consumed)
            # This path receives bytes only after the generator's child exits.
            # A closed socket or timeout is not proof that processing released.
            elapsed_ms = round((monotonic()-started)*1000)
            if elapsed_ms > 100000:
                raise JobOutcomeUnknown()
            source_cues(output, format, spec, pcm.rate)
        except (OSError, TimeoutError, asyncio.IncompleteReadError):
            raise JobOutcomeUnknown() from None
        except (JobFailure, ValueError) as failure:
            interrupted_ms = round((monotonic()-started)*1000)
            try:
                await rpc("interrupt_neural_streaming_chunk", {**binding, "p_attempt": str(receipt.id),
                    "p_elapsed_ms": interrupted_ms if interrupted_ms <= 100000 else None})
            except WorkerUnavailable:
                raise JobOutcomeUnknown() from None
            if isinstance(failure, JobFailure) and failure.retryable:
                raise JobFailure("STREAMING_GENERATOR_UNAVAILABLE", retryable=True) from None
            # Continue independent ranges. Failed/silent/unusable transcription
            # is not converted into fabricated cues or a successful parent.
            continue
        await require_current(current, expected, consumed=True)
        await publish_media_checkpoint(rpc, "publish_neural_streaming_chunk", checkpoint, binding,
                                       spec=spec, attempt=receipt, output=output, elapsed_ms=elapsed_ms)
    progress = await checkpoint()
    if not all(part["complete"] for part in progress["parts"]):
        retryable = any(not part["complete"] and len(part["attempts"]) < 1 for part in progress["parts"])
        raise JobFailure("STREAMING_PARTIAL_OUTPUT", retryable=retryable and job.attempt < job.max_attempts)
    cues = []
    languages = []
    for spec in manifest["chunks"]:
        report = await checkpoint(spec["ordinal"])
        selected = report["selected"]
        if selected is None:
            raise JobFailure("STREAMING_CHECKPOINT_CHANGED")
        raw_caption = base64.b64decode(selected["data"], validate=True)
        part_cues, language = source_cues(raw_caption, format, spec, pcm.rate)
        languages.append(language)
        for cue in part_cues:
            if len(cues) >= contract["aggregate_cues"]:
                raise JobFailure("STREAMING_AGGREGATION_LIMIT")
            cues.append(CaptionCue(ordinal=len(cues)+1, start_ms=cue.start_ms, end_ms=cue.end_ms, text=cue.text))
    language = languages[0] if languages and all(item == languages[0] for item in languages) else None
    try:
        return serialize_caption(cues, format, language, "generated", max_bytes=contract["output_bytes"],
            max_cues=contract["aggregate_cues"], maximum_ms=manifest["duration_ms"])
    except ValueError:
        raise JobFailure("STREAMING_AGGREGATION_LIMIT") from None


async def generate_streaming(job, worker, rpc, generate, current, expected, client):
    command, source, caption_source, authorization = expected
    if source is None or caption_source is not None or authorization is None:
        raise JobFailure("STREAMING_SOURCE_CHANGED")
    contract = authorization["execution_contract"]
    if contract.get("schema") != "thinkframe.neural-pcm-streaming.v2":
        raise JobFailure("STREAMING_CONTRACT_CHANGED")
    try:
        # The unlinked spool stays scoped to this claimed job. HTTP headers on
        # client are the worker's approved Storage identity; the database has
        # already fenced actor, workspace, private version and current grant.
        async def check_source():
            await require_current(current, expected)

        expires = datetime.fromisoformat(authorization["expires_at"])
        seconds = min(30, (min(job.deadline, expires)-datetime.now(timezone.utc)).total_seconds())
        if seconds <= 0:
            raise JobFailure("DEADLINE_EXCEEDED")
        async with source_spool(client, {}, source, seconds=seconds, authorize=check_source) as (stream, digest):
            if digest != authorization["source_sha256"]:
                raise JobFailure("STREAMING_SOURCE_CHANGED")
            await check_source()
            measured = pcm_manifest(stream, source["size"], source["mime"], digest)
            if measured != contract["manifest"]:
                raise JobFailure("STREAMING_SOURCE_CHANGED")
            await check_source()
            pcm = pcm_source(stream, source["size"], source["mime"])
            return await _generate_ranges(job, worker, rpc, generate, current, expected, stream, pcm)
    except ValueError:
        raise JobFailure("STREAMING_SOURCE_CHANGED") from None
