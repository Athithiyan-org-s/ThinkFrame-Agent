"""Caller-scoped durable training review over registered offline profiles."""
import asyncio
from datetime import datetime, timezone
import hashlib
import os
from uuid import UUID

from fastapi import HTTPException
from fastapi.responses import JSONResponse
import httpx

from offline_api import Bearer, rpc
from training_contracts import (TrainingCommand, TrainingReport, RegisteredTraining, canonical)
from knowledge_context import authorize_workspace


def checked_report(value, body, actor):
    report = TrainingReport.model_validate(value)
    if ((report.workspace_id, report.actor_id, report.action, report.command_id) != (body.workspace_id, actor, body.action, body.id)
            or report.profile_sha256 != body.profile_sha256 or report.decision_digest != body.decision_digest
            or report.policy_mapping != ["local_inference", "cpu_compute_or_gpu_compute", "workspace_job_and_time_limits"]):
        raise ValueError("Training response scope changed")
    if (len({row.profile_sha256 for row in report.profiles}) != len(report.profiles)
            or len({row.profile.id for row in report.profiles}) != len(report.profiles)
            or len({row.id for row in report.jobs}) != len(report.jobs)
            or report.reused and body.action != "submit"):
        raise ValueError("Duplicate or unexpected training response")
    now = datetime.now(timezone.utc)
    for entry in report.profiles:
        profile = entry.profile
        RegisteredTraining(sha256=entry.profile_sha256, profile=profile)
        if (profile.workspace_id != body.workspace_id or profile.actor_id != actor
                or entry.observed_at > now or datetime.fromisoformat(profile.expires_at) <= entry.observed_at):
            raise ValueError("Training profile belongs to another caller")
    for job in report.jobs:
        if job.workspace_id != body.workspace_id or job.actor_id != actor:
            raise ValueError("Training job belongs to another caller")
        if (job.created_at > now or job.deadline < job.created_at or job.retained_until < job.deadline
                or job.dispatch_fence is not None and job.dispatch_fence != job.fence
                or job.release_unconfirmed and (job.dispatch_fence is None or job.receipt is not None)
                or job.state == "queued" and job.dispatch_fence is not None
                or job.erased_at is not None and (job.erase_requested_at is None or job.profile is not None or job.receipt is not None)
                or len({interval.fence for interval in job.compute_intervals}) != len(job.compute_intervals)):
            raise ValueError("Training lifecycle evidence changed")
        if job.profile is not None:
            RegisteredTraining(sha256=job.profile_sha256, profile=job.profile)
            if (job.profile.workspace_id, job.profile.actor_id) != (body.workspace_id, actor):
                raise ValueError("Training source scope changed")
        for interval in job.compute_intervals:
            if (interval.fence > job.fence or interval.started < job.created_at or interval.reserved_until < interval.started
                    or interval.closed is not None and not interval.started <= interval.closed <= interval.reserved_until
                    or job.profile is not None and interval.device_class != ("cpu" if job.profile.device == "cpu" else "cuda")):
                raise ValueError("Training resource interval changed")
        if job.receipt is not None:
            receipt = job.receipt
            raw_receipt = next(row["receipt"] for row in value["jobs"] if row["id"] == str(job.id))
            if (job.profile is None or job.release_unconfirmed or job.state in ("queued", "running", "reconciliation_required")
                    or (receipt.job_id, receipt.fence, receipt.workspace_id, receipt.actor_id, receipt.profile_sha256,
                        receipt.registry_sha256, receipt.device) != (job.id, job.dispatch_fence, body.workspace_id, actor,
                            job.profile_sha256, job.registry_sha256, job.profile.device)
                    or hashlib.sha256(canonical(raw_receipt)).hexdigest() != job.receipt_digest
                    or job.state == "succeeded" and receipt.outcome != "succeeded"
                    or receipt.outcome == "succeeded" and (receipt.storage_bytes is None or receipt.storage_bytes > job.profile.storage_bytes)
                    or receipt.outcome == "succeeded" and receipt.finished_at > job.deadline
                    or any(checkpoint.epoch > job.profile.epochs or checkpoint.steps > job.profile.max_steps
                           for checkpoint in receipt.checkpoints)):
                raise ValueError("Training receipt fence changed")
    if report.review is not None:
        review = report.review
        RegisteredTraining(sha256=review.profile_sha256, profile=review.profile)
        raw_review = {key: item for key, item in value["review"].items() if key != "decision_digest"}
        expected_route = {"mode": "training", "profile_sha256": review.profile_sha256,
            "registry_sha256": review.registry_sha256, "artifact_digest": review.profile.model_manifest_sha256,
            "device": review.profile.device, "workspace_id": str(body.workspace_id), "actor_id": str(actor)}
        if (body.action not in ("review", "submit") or (review.job_id, review.workspace_id, review.actor_id,
                review.profile.workspace_id, review.profile.actor_id) != (body.id, body.workspace_id, actor, body.workspace_id, actor)
                or review.profile_sha256 != body.profile_sha256 or review.route.model_dump(mode="json") != expected_route
                or hashlib.sha256(canonical(raw_review)).hexdigest() != review.decision_digest
                or body.action == "submit" and review.decision_digest != body.decision_digest):
            raise ValueError("Training review binding changed")
    elif body.action == "review":
        raise ValueError("Missing exact training review")
    if body.action in ("submit", "read", "cancel", "erase") and (len(report.jobs) != 1 or report.jobs[0].id != body.id):
        raise ValueError("Training command returned another job")
    if body.action == "submit" and (report.jobs[0].profile_sha256 != body.profile_sha256
            or report.review is not None and report.jobs[0].registry_sha256 != report.review.registry_sha256):
        raise ValueError("Training admission receipt changed")
    return value


def install_training_routes(app, credentials, authenticated_user, client):
    @app.post("/v1/training")
    async def training(body: TrainingCommand, authorization: Bearer):
        if body.action in ("review", "submit") and os.getenv("THINKFRAME_TRAINING_ENABLED") != "true":
            raise HTTPException(503, "Managed training is not enabled")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                result = await rpc(upstream, headers, "training_jobs", {
                    "p_workspace": str(body.workspace_id), "p_action": body.action,
                    "p_id": str(body.id) if body.id else None, "p_profile": body.profile_sha256,
                    "p_decision": body.decision_digest, "p_consent": body.consent,
                }, dict)
                result = checked_report(result, body, actor)
        except (ValueError, KeyError, TypeError):
            raise HTTPException(502, "Training response could not be bound to this request") from None
        except TimeoutError:
            raise HTTPException(504, "Training request outcome is unknown; read the same job before continuing") from None
        except httpx.HTTPError:
            raise HTTPException(503, "Training service unavailable; read the same job before retrying a mutation") from None
        if body.action in ("submit", "cancel", "erase"):
            from redis_coordination import signal_job
            await signal_job()
        return JSONResponse(result, headers={"Cache-Control": "no-store"})
