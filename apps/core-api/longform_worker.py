"""Fenced PCM checkpoints within one existing neural-media durable job."""
import asyncio
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
from time import monotonic
from uuid import UUID

from caption_revisions import CaptionCue, serialize_caption
from durable_worker import JobFailure, JobOutcomeUnknown, WorkerUnavailable, WorkerStore
from longform_media import ChunkAttempt, source_cues
from longform_pcm import pcm_manifest, pcm_source


def _canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


async def publish_media_checkpoint(rpc, operation, checkpoint, binding, *, spec, attempt, output, elapsed_ms):
    ordinal = spec["ordinal"]
    digest = sha256(output).hexdigest()
    receipt_type = type(attempt)

    def matches(receipt):
        saved = receipt_type.model_validate(receipt)
        return (saved.id == attempt.id and saved.fence == attempt.fence and saved.attempt == attempt.attempt
                and saved.started_at == attempt.started_at and saved.state == "published"
                and saved.sha256 == digest and saved.bytes == len(output) and saved.elapsed_ms == elapsed_ms)

    try:
        saved = json.loads(await rpc(operation, {
            **binding, "p_attempt": str(attempt.id), "p_ordinal": ordinal,
            "p_input_sha256": spec["input_sha256"], "p_bytes": base64.b64encode(output).decode("ascii"),
            "p_sha256": digest, "p_elapsed_ms": elapsed_ms,
        }))
        if (isinstance(saved, dict) and type(saved.get("ordinal")) is int and saved["ordinal"] == ordinal
                and matches({key: value for key, value in saved.items() if key != "ordinal"})):
            return
    except (WorkerUnavailable, ValueError, TypeError, RecursionError):
        pass

    # The publication RPC may have already charged the bytes and
    # marked release. Read the exact existing receipt under the same fence.
    try:
        async with asyncio.timeout(2):
            report = await checkpoint()
        part = report["parts"][ordinal-1]
        if part["complete"] and any(matches(saved) for saved in part["attempts"]):
            return
    except (JobFailure, JobOutcomeUnknown, WorkerUnavailable, TimeoutError, ValueError, TypeError, RecursionError):
        pass
    raise JobOutcomeUnknown


async def generate_longform(job, worker, rpc, generate, current, expected, payload):
    command, source, caption_source, authorization = expected
    contract = authorization["execution_contract"]
    manifest = contract["manifest"]
    if source is None or caption_source is not None or command.prompt != "captions-long":
        raise JobFailure("LONGFORM_SOURCE_CHANGED")
    try:
        raw = base64.b64decode(payload["vision"]["data"], validate=True)
        if pcm_manifest(raw, source["mime"]) != manifest or sha256(raw).hexdigest() != authorization["source_sha256"]:
            raise ValueError("Source samples changed")
        pcm = pcm_source(raw, source["mime"])
    except (KeyError, TypeError, ValueError):
        raise JobFailure("LONGFORM_SOURCE_CHANGED") from None
    binding = {**WorkerStore.binding(job, worker), "p_grant_digest": authorization["grant_digest"]}
    contract_digest = sha256(_canonical(contract).encode()).hexdigest()
    format = "srt" if command.route.family == "speech-caption-srt" else "vtt"

    async def checkpoint(ordinal=None):
        try:
            report = json.loads(await rpc("read_neural_longform_checkpoint", {**binding, "p_ordinal": ordinal}))
            if (not isinstance(report, dict) or report.get("schema") != "thinkframe.neural-longform-checkpoint.v1"
                    or tuple(report.get(key) for key in ("workspace_id", "actor_id", "id", "grant_digest", "contract_digest"))
                    != (str(job.workspace_id), str(job.actor_id), str(job.id), authorization["grant_digest"], contract_digest)
                    or not isinstance(report.get("parts"), list) or len(report["parts"]) != manifest["chunk_count"]):
                raise ValueError("Checkpoint scope changed")
            for spec, part in zip(manifest["chunks"], report["parts"], strict=True):
                if (not isinstance(part, dict) or set(part) != set(spec) | {"attempts", "complete"}
                        or any(part[key] != value for key, value in spec.items())
                        or not isinstance(part["attempts"], list) or len(part["attempts"]) > 2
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
            raise JobFailure("LONGFORM_CHECKPOINT_CHANGED") from None

    progress = await checkpoint()
    for spec, part in zip(manifest["chunks"], progress["parts"], strict=True):
        if part["complete"] or len(part["attempts"]) >= contract["chunk_attempt_limit"]:
            continue
        if await current() != expected:
            raise JobFailure("MEDIA_SCOPE_CHANGED")
        chunk_raw = pcm.chunk_bytes(raw, spec["start_sample"], spec["end_sample"])
        if len(chunk_raw) != spec["input_bytes"] or sha256(chunk_raw).hexdigest() != spec["input_sha256"]:
            raise JobFailure("LONGFORM_CHUNK_CHANGED")
        try:
            admitted = json.loads(await rpc("begin_neural_longform_chunk", {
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
            "route": command.route.model_dump(exclude_none=True), "seed": 0, "prompt": "captions",
            "vision": {"token": source["token"], "mime": "audio/wav", "sha256": spec["input_sha256"],
                       "data": base64.b64encode(chunk_raw).decode("ascii")},
            "execution_contract": contract["chunk_execution_contract"],
        }
        started = monotonic()
        seconds = min(contract["chunk_execution_contract"]["wall_seconds"],
            (job.deadline-datetime.now(timezone.utc)).total_seconds())
        if seconds <= 0:
            raise JobFailure("DEADLINE_EXCEEDED")
        try:
            output = await generate(_canonical(chunk_payload).encode(), dispatch_id=receipt.id, seconds=seconds, maximum_bytes=16384)
            # This path receives bytes only after the generator's child exits.
            # A closed socket or timeout is not proof that processing released.
            elapsed_ms = round((monotonic()-started)*1000)
            source_cues(output, format, spec, pcm.rate)
        except (OSError, TimeoutError, asyncio.IncompleteReadError):
            raise JobOutcomeUnknown() from None
        except (JobFailure, ValueError) as failure:
            try:
                await rpc("interrupt_neural_longform_chunk", {**binding, "p_attempt": str(receipt.id),
                    "p_elapsed_ms": round((monotonic()-started)*1000)})
            except WorkerUnavailable:
                raise JobOutcomeUnknown() from None
            if isinstance(failure, JobFailure) and failure.retryable:
                raise JobFailure("LONGFORM_GENERATOR_UNAVAILABLE", retryable=True) from None
            # Continue independent ranges. Failed/silent/unusable transcription
            # is not converted into fabricated cues or a successful parent.
            continue
        if await current() != expected:
            raise JobFailure("MEDIA_SCOPE_CHANGED")
        await publish_media_checkpoint(rpc, "publish_neural_longform_chunk", checkpoint, binding,
                                       spec=spec, attempt=receipt, output=output, elapsed_ms=elapsed_ms)
    progress = await checkpoint()
    if not all(part["complete"] for part in progress["parts"]):
        retryable = any(not part["complete"] and len(part["attempts"]) < 2 for part in progress["parts"])
        raise JobFailure("LONGFORM_PARTIAL_OUTPUT", retryable=retryable and job.attempt < job.max_attempts)
    cues = []
    languages = []
    for spec in manifest["chunks"]:
        report = await checkpoint(spec["ordinal"])
        selected = report["selected"]
        if selected is None:
            raise JobFailure("LONGFORM_CHECKPOINT_CHANGED")
        raw_caption = base64.b64decode(selected["data"], validate=True)
        part_cues, language = source_cues(raw_caption, format, spec, pcm.rate)
        languages.append(language)
        for cue in part_cues:
            if len(cues) >= contract["aggregate_cues"]:
                raise JobFailure("LONGFORM_AGGREGATION_LIMIT")
            cues.append(CaptionCue(ordinal=len(cues)+1, start_ms=cue.start_ms, end_ms=cue.end_ms, text=cue.text))
    language = languages[0] if languages and all(item == languages[0] for item in languages) else None
    try:
        return serialize_caption(cues, format, language, "generated")
    except ValueError:
        raise JobFailure("LONGFORM_AGGREGATION_LIMIT") from None
