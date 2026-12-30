"""One independently admitted execution per source interval in the existing media job."""
import asyncio
import base64
from datetime import datetime, timezone
from hashlib import sha256
import json
from time import monotonic

from durable_worker import JobFailure, JobOutcomeUnknown, WorkerUnavailable, WorkerStore
from longform_media import ChunkAttempt
from longform_worker import publish_media_checkpoint
from video_interval_contracts import (
    ARTIFACT_BYTES, VIDEO_OPERATION, WINDOW_SCHEMA, canonical, evidence_bytes,
    interval_execution_contract, video_manifest,
)
from video_interval_media import evidence_summary, parse_evidence


async def generate_video_intervals(job, worker, rpc, generate, current, expected, payload):
    command, source, caption_source, authorization = expected
    contract = authorization["execution_contract"]
    manifest = contract["manifest"]
    try:
        raw = base64.b64decode(payload["vision"]["data"], validate=True)
        if (source is None or caption_source is not None or command.prompt != VIDEO_OPERATION
                or command.seed != 0 or command.route.family != "video-understanding"
                or sha256(raw).hexdigest() != authorization["source_sha256"] or len(raw) != source["size"]
                or video_manifest(source, sha256(raw).hexdigest()) != manifest):
            raise ValueError("Exact private interval source changed")
    except (KeyError, TypeError, ValueError):
        raise JobFailure("VIDEO_INTERVAL_SOURCE_CHANGED") from None
    binding = {**WorkerStore.binding(job, worker), "p_grant_digest": authorization["grant_digest"]}
    contract_digest = sha256(canonical(contract).encode()).hexdigest()

    def retained_document(raw_part, spec):
        document = parse_evidence(raw_part)
        if (document.interval.model_dump() != spec
                or (document.source_token, document.source_sha256, document.model_digest,
                    document.speech_digest, document.device)
                != (source["token"], authorization["source_sha256"], command.route.digest,
                    command.route.speech_digest, command.route.device)):
            raise ValueError("Released interval receipt changed")
        return document

    async def checkpoint(ordinal=None):
        try:
            report = json.loads(await rpc("read_neural_video_checkpoint", {**binding, "p_ordinal": ordinal}))
            if (not isinstance(report, dict) or report.get("schema") != "thinkframe.neural-video-checkpoint.v1"
                    or tuple(report.get(key) for key in ("workspace_id", "actor_id", "id", "grant_digest", "contract_digest"))
                    != (str(job.workspace_id), str(job.actor_id), str(job.id), authorization["grant_digest"], contract_digest)
                    or not isinstance(report.get("parts"), list) or len(report["parts"]) != 6):
                raise ValueError("Interval checkpoint scope changed")
            for spec, part in zip(manifest["chunks"], report["parts"], strict=True):
                if (not isinstance(part, dict) or set(part) != set(spec) | {"attempts", "complete"}
                        or any(part[key] != value for key, value in spec.items())
                        or not isinstance(part["attempts"], list) or len(part["attempts"]) > 1
                        or type(part["complete"]) is not bool):
                    raise ValueError("Interval range changed")
                attempts = [ChunkAttempt.model_validate(value) for value in part["attempts"]]
                if (any(attempt.attempt != 1 for attempt in attempts)
                        or part["complete"] != bool(attempts and attempts[0].state == "published")):
                    raise ValueError("Interval attempt identity changed")
            selected = report.get("selected")
            if selected is not None:
                if (not isinstance(selected, dict)
                        or set(selected) != {"ordinal", "id", "fence", "sha256", "bytes", "data"}
                        or ordinal is None or selected.get("ordinal") != ordinal or not 1 <= ordinal <= 6):
                    raise ValueError("Unexpected interval bytes")
                published = [row for row in report["parts"][ordinal-1]["attempts"] if row["state"] == "published"]
                if (len(published) != 1 or any(selected.get(key) != published[0].get(key)
                        for key in ("id", "fence", "sha256", "bytes"))):
                    raise ValueError("Interval publication receipt changed")
                data = base64.b64decode(selected["data"], validate=True)
                if len(data) != selected["bytes"] or sha256(data).hexdigest() != selected["sha256"]:
                    raise ValueError("Interval artifact integrity changed")
                retained_document(data, manifest["chunks"][ordinal-1])
            return report
        except WorkerUnavailable:
            raise JobOutcomeUnknown() from None
        except (KeyError, TypeError, ValueError):
            raise JobFailure("VIDEO_INTERVAL_CHECKPOINT_CHANGED") from None

    progress = await checkpoint()
    for spec, part in zip(manifest["chunks"], progress["parts"], strict=True):
        # The single invocation budget is consumed before dispatch. A started
        # or interrupted interval is never repeated after an ambiguous result.
        if part["attempts"]:
            continue
        if await current() != expected:
            raise JobFailure("MEDIA_SCOPE_CHANGED")
        try:
            admitted = json.loads(await rpc("begin_neural_video_interval", {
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
            if receipt.state != "started" or receipt.fence != job.fence or receipt.attempt != 1:
                raise ValueError("Interval fence changed")
        except (KeyError, ValueError, TypeError):
            raise JobOutcomeUnknown from None
        interval_payload = {
            "route": command.route.model_dump(exclude_none=True), "seed": 0, "prompt": VIDEO_OPERATION,
            "vision": payload["vision"], "execution_contract": interval_execution_contract(contract, spec["ordinal"]),
        }
        started = monotonic()
        deadline = min(job.deadline, datetime.fromisoformat(authorization["expires_at"]))
        seconds = min(230, (deadline-datetime.now(timezone.utc)).total_seconds())
        if seconds <= 0:
            raise JobFailure("DEADLINE_EXCEEDED")
        try:
            output = await generate(canonical(interval_payload).encode(), dispatch_id=receipt.id, seconds=seconds, maximum_bytes=ARTIFACT_BYTES)
            elapsed_ms = round((monotonic()-started)*1000)
            retained_document(output, spec)
        except (OSError, TimeoutError, asyncio.IncompleteReadError):
            # A closed socket does not establish that either generator or
            # delegated speech processing stopped. Retain the admitted ceiling.
            raise JobOutcomeUnknown() from None
        except (JobFailure, ValueError) as failure:
            try:
                await rpc("interrupt_neural_video_interval", {**binding, "p_attempt": str(receipt.id),
                    "p_elapsed_ms": round((monotonic()-started)*1000)})
            except WorkerUnavailable:
                raise JobOutcomeUnknown() from None
            if isinstance(failure, JobFailure) and failure.retryable:
                raise JobFailure("VIDEO_INTERVAL_GENERATOR_UNAVAILABLE", retryable=True) from None
            continue
        if await current() != expected:
            raise JobFailure("MEDIA_SCOPE_CHANGED")
        await publish_media_checkpoint(rpc, "publish_neural_video_interval", checkpoint, binding,
                                       spec=spec, attempt=receipt, output=output, elapsed_ms=elapsed_ms)
    progress = await checkpoint()
    if not all(part["complete"] for part in progress["parts"]):
        retryable = any(not part["attempts"] for part in progress["parts"])
        raise JobFailure("VIDEO_INTERVAL_PARTIAL_OUTPUT", retryable=retryable and job.attempt < job.max_attempts)
    intervals = []
    frame_count = 0
    for spec in manifest["chunks"]:
        report = await checkpoint(spec["ordinal"])
        selected = report["selected"]
        if selected is None:
            raise JobFailure("VIDEO_INTERVAL_CHECKPOINT_CHANGED")
        document = retained_document(base64.b64decode(selected["data"], validate=True), spec)
        if not document.complete:
            raise JobFailure("VIDEO_INTERVAL_PARTIAL_OUTPUT")
        frame_count += len(document.frames)
        frame = document.frames[0].answer if document.frames else None
        audio = document.audio.cues[0].text if document.audio.cues else None
        intervals.append({"ordinal": spec["ordinal"], "checkpoint_sha256": selected["sha256"],
            "evidence": evidence_summary(document).model_dump(),
            "frame_excerpt": frame[:80] if frame is not None else None,
            "frame_excerpt_limited": len(frame) > 80 if frame is not None else False,
            "audio_excerpt": audio[:80] if audio is not None else None,
            "audio_excerpt_limited": len(audio) > 80 if audio is not None else False})
    if not frame_count:
        raise JobFailure("VIDEO_INTERVAL_NO_VISUAL_EVIDENCE")
    try:
        return evidence_bytes({"schema": WINDOW_SCHEMA, "source_token": source["token"],
            "source_sha256": authorization["source_sha256"], "model_digest": command.route.digest,
            "speech_digest": command.route.speech_digest, "device": command.route.device,
            "coverage": "bounded_source_pts_window", "continuous_comprehension": False,
            "full_source_duration_known": False, "window_start_ms": 0, "window_end_ms": 120000,
            "interval_count": 6, "intervals": intervals})
    except ValueError:
        raise JobFailure("VIDEO_INTERVAL_AGGREGATION_LIMIT") from None
