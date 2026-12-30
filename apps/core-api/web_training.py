"""Authenticated compatibility forms for exact operator-registered training."""
import hashlib
import json
from uuid import UUID, uuid4

from fastapi import HTTPException, Request
from pydantic import ValidationError

from training_contracts import RegisteredTraining, TrainingCommand, TrainingReport, canonical
from web_ai import bad_core, choice, confirm, e, enabled, exact, invalid, link, uid


def install_training_forms(app, *, invoke, access, ui, action, hidden, read_form):
    def base(workspace):
        return f"/app/workspaces/{workspace}/training"

    def fields(values):
        return "".join(hidden(key, str(value)) for key, value in values.items())

    def checked(value, command, actor):
        try:
            body = TrainingCommand.model_validate(command)
            view = TrainingReport.model_validate(value)
            if ((view.workspace_id, view.actor_id, view.action, view.command_id)
                    != (body.workspace_id, actor, body.action, body.id)
                    or view.profile_sha256 != body.profile_sha256 or view.decision_digest != body.decision_digest
                    or view.reused and body.action != "submit"
                    or view.policy_mapping != ["local_inference", "cpu_compute_or_gpu_compute", "workspace_job_and_time_limits"]):
                raise ValueError()
            if (len({row.profile_sha256 for row in view.profiles}) != len(view.profiles)
                    or len({row.profile.id for row in view.profiles}) != len(view.profiles)
                    or len({row.id for row in view.jobs}) != len(view.jobs)):
                raise ValueError()
            profiles = [(row.profile_sha256, row.profile) for row in view.profiles]
            profiles += [(row.profile_sha256, row.profile) for row in view.jobs if row.profile]
            if view.review:
                profiles.append((view.review.profile_sha256, view.review.profile))
            for digest, profile in profiles:
                RegisteredTraining(sha256=digest, profile=profile)
                if (profile.workspace_id, profile.actor_id) != (body.workspace_id, actor):
                    raise ValueError()
            for job in view.jobs:
                if (job.workspace_id, job.actor_id) != (body.workspace_id, actor):
                    raise ValueError()
                if job.receipt:
                    receipt = job.receipt
                    raw_receipt = next(row["receipt"] for row in value["jobs"] if row["id"] == str(job.id))
                    if (job.profile is None or job.release_unconfirmed
                            or (receipt.job_id, receipt.fence, receipt.workspace_id, receipt.actor_id,
                                receipt.profile_sha256, receipt.registry_sha256, receipt.device)
                            != (job.id, job.dispatch_fence, body.workspace_id, actor,
                                job.profile_sha256, job.registry_sha256, job.profile.device)
                            or hashlib.sha256(canonical(raw_receipt)).hexdigest() != job.receipt_digest):
                        raise ValueError()
            if view.review:
                review = view.review
                raw_review = {key: item for key, item in value["review"].items() if key != "decision_digest"}
                if (body.action not in ("review", "submit")
                        or (review.job_id, review.workspace_id, review.actor_id, review.profile_sha256)
                        != (body.id, body.workspace_id, actor, body.profile_sha256)
                        or review.route.model_dump(mode="json") != {"mode": "training", "profile_sha256": review.profile_sha256,
                            "registry_sha256": review.registry_sha256, "artifact_digest": review.profile.model_manifest_sha256,
                            "device": review.profile.device, "workspace_id": str(body.workspace_id), "actor_id": str(actor)}
                        or hashlib.sha256(canonical(raw_review)).hexdigest() != review.decision_digest
                        or body.action == "submit" and review.decision_digest != body.decision_digest):
                    raise ValueError()
            elif body.action == "review":
                raise ValueError()
            if body.action in ("submit", "read", "cancel", "erase") and (len(view.jobs) != 1 or view.jobs[0].id != body.id):
                raise ValueError()
            if body.action == "submit" and view.jobs[0].profile_sha256 != body.profile_sha256:
                raise ValueError()
            return view.model_dump(mode="json")
        except (ValidationError, ValueError, KeyError, TypeError, StopIteration):
            bad_core()

    async def call(session, workspace, operation, **values):
        command = {"workspace_id": workspace, "action": operation, "consent": operation in ("submit", "erase"), **values}
        return checked(await invoke(session, "POST", "/v1/training", command), command, session.user_id)

    def evidence(profile):
        return ("<dl><dt>Registered model</dt><dd>" + e(profile["model_id"]) + " · " + e(profile["model_revision"]) + "</dd>"
            "<dt>Exact device and runtime</dt><dd>" + e(profile["device"]) + " · PyTorch " + e(profile["runtime"]["torch"]) + "</dd>"
            "<dt>Training configuration</dt><dd>" + e(profile["mode"]) + " · " + str(profile["epochs"]) + " epochs · batch " + str(profile["batch_size"]) + " · maximum " + str(profile["max_steps"]) + " steps</dd>"
            "<dt>Resource ceilings</dt><dd>" + str(profile["max_seconds"]) + " seconds · " + str(profile["memory_mib"]) + " MiB · " + str(profile["storage_bytes"]) + " bytes</dd>"
            "<dt>Retention</dt><dd>" + str(profile["retention_hours"]) + " hours · Profile expiry " + e(profile["expires_at"]) + "</dd></dl>"
            "<details><summary>Complete immutable profile, dataset and model manifests, resume source and operator review</summary><pre>" + e(json.dumps(profile, indent=2)) + "</pre></details>")

    def render_report(request, row, result, notice=""):
        workspace, actor = result["workspace_id"], result["actor_id"]
        target = base(workspace)
        content = link(target, "Read current profiles and retained jobs") + link("/app/models", "Model catalog")
        content += "<p>Training uses a fixed, operator-registered profile for this actor and workspace. Model activation, promotion, rollback and retirement remain separate operator decisions.</p>"
        if notice:
            content += '<p role="status">' + e(notice) + "</p>"
        content += "<p>Actor " + e(actor) + " · Workspace " + e(workspace) + " · No model activation occurred.</p>"
        content += '<form class="web-form" method="get" action="' + target + '/job"><label>Existing training job ID<input name="id" required pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}"></label><button>Read this exact job</button></form>'
        configured = row["role"] in ("owner", "admin") and enabled("THINKFRAME_TRAINING_ENABLED")
        unreleased = any(job["release_unconfirmed"] or job["state"] == "reconciliation_required" for job in result["jobs"])
        can_start = configured and not unreleased
        if not configured:
            content += "<p>New review and submission are unavailable for this role or deployment setting. Current authorized job reads, cancellation and erasure remain available.</p>"
        if unreleased:
            content += "<p>A returned job still has unconfirmed process release or requires reconciliation. Read its existing attempt before reviewing another training job.</p>"
        if configured: content += "<h2>Registered training profiles</h2>"
        if configured and not result["profiles"]:
            content += "<p>No currently eligible registered profile is reported for this actor and workspace.</p>"
        for offer in (result["profiles"] if configured else []):
            content += "<article>" + evidence(offer["profile"]) + "<p>Profile SHA-256 " + e(offer["profile_sha256"]) + " · Registry SHA-256 " + e(offer["registry_sha256"]) + "</p>"
            content += "<p>Worker observation " + e(offer["observed_at"]) + " · Cooperative process slot " + ("reported available" if offer["capacity_available"] else "unavailable at that observation") + ". This does not measure hardware utilization or authorize training.</p>"
            if can_start:
                content += action(request, target + "/review", fields({"actor_id": actor, "id": uuid4(), "profile_sha256": offer["profile_sha256"]}), "Review training request")
            content += "</article>"
        content += "<h2>My training results</h2><p>At most 30 caller-owned retained jobs are listed. Older known jobs can be read by their exact ID.</p>"
        if not result["jobs"]:
            content += "<p>No retained jobs returned.</p>"
        for job in result["jobs"]:
            job_path = target + "/jobs/" + job["id"]
            content += "<article><h3>" + e(job["state"].replace("_", " ")) + " · " + e(job["id"]) + "</h3>" + link(job_path, "Read current durable job")
            if job.get("platform_review"):
                content += "<p>Platform review · " + e(job["platform_review"].replace("_"," ")) + "</p>"
            content += "<p>Attempt " + str(job["attempt"]) + " · Worker fence " + str(job["fence"]) + " · Dispatch fence " + e(job["dispatch_fence"] if job["dispatch_fence"] is not None else "not dispatched") + "</p>"
            content += "<p>Deadline " + e(job["deadline"]) + " · Retained until " + e(job["retained_until"]) + "</p>"
            content += "<p>Process release " + ("unconfirmed; process occupancy and resource holds remain" if job["release_unconfirmed"] else "has no unconfirmed release reported") + ".</p>"
            content += "<p>Erasure " + ("completed at " + e(job["erased_at"]) if job["erased_at"] else "requested at " + e(job["erase_requested_at"]) + "; physical cleanup pending" if job["erase_requested_at"] else "not requested") + "</p>"
            receipt = job["receipt"]
            if receipt:
                storage = str(receipt["storage_bytes"]) + " bytes" if receipt["storage_bytes"] is not None else "unavailable; unresolved storage remains held conservatively"
                content += "<p>Authenticated outcome " + e(receipt["outcome"]) + " · Supervised wall time " + str(receipt["elapsed_ms"]) + " ms · Child-process CPU time " + str(receipt["child_cpu_ms"]) + " ms · Storage " + e(storage) + ". No physical GPU utilization measurement is reported.</p>"
            else:
                content += "<p>No retained authenticated completion receipt is available. Reservations do not establish training success.</p>"
            content += "<details><summary>Exact job, checkpoint manifests, receipt and allocation intervals</summary><pre>" + e(json.dumps(job, indent=2)) + "</pre></details>"
            common = fields({"actor_id": actor, "profile_sha256": job["profile_sha256"]})
            if job["state"] in ("queued", "running") and not job["cancel_requested"]:
                content += action(request, job_path + "/cancel", common + confirm("Request cancellation of this exact job. Capacity remains held until the process is confirmed released"), "Confirm training cancellation")
            elif job["state"] not in ("queued", "running") and job["erase_requested_at"] is None:
                content += action(request, job_path + "/erase", common + confirm("Permanently erase this job's retained private outputs and profile content. Audit digests and unresolved resource holds remain"), "Confirm private training erasure")
            content += "</article>"
        return ui(request, "My training requests", content, row=row)

    @app.get("/app/workspaces/{workspace_id}/training")
    async def listing(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id)
        return render_report(request, row, await call(session, str(workspace_id), "list"))

    @app.get("/app/workspaces/{workspace_id}/training/job")
    async def known_job(request: Request, workspace_id: UUID, id: UUID):
        session, row = await access(request, workspace_id)
        return render_report(request, row, await call(session, str(workspace_id), "read", id=str(id)))

    @app.get("/app/workspaces/{workspace_id}/training/jobs/{job_id}")
    async def job_read(request: Request, workspace_id: UUID, job_id: UUID):
        session, row = await access(request, workspace_id)
        return render_report(request, row, await call(session, str(workspace_id), "read", id=str(job_id)))

    @app.post("/app/workspaces/{workspace_id}/training/{operation}")
    async def prepare(request: Request, workspace_id: UUID, operation: str):
        operation = choice(operation, ("review", "submit"))
        session, row = await access(request, workspace_id, admin=True)
        if not enabled("THINKFRAME_TRAINING_ENABLED"):
            raise HTTPException(503, "New training is disabled; retained jobs remain readable")
        values = await read_form(request)
        if operation == "submit" and values.pop("confirm", None) != "yes":
            invalid()
        exact(values, "actor_id", "id", "profile_sha256", *(["decision_digest", "registry_sha256"] if operation == "submit" else []))
        if values["actor_id"] != str(session.user_id):
            raise HTTPException(409, "The signed-in actor changed; read the current training ledger")
        identifier = uid(values["id"]); workspace = str(workspace_id)
        command = {"id": identifier, "profile_sha256": values["profile_sha256"]}
        if operation == "submit":
            command["decision_digest"] = values["decision_digest"]
        try:
            TrainingCommand.model_validate({"workspace_id": workspace, "action": operation, "consent": operation == "submit", **command})
        except ValidationError:
            invalid()
        try:
            result = await call(session, workspace, operation, **command)
        except HTTPException:
            if operation == "review":
                raise
            return ui(request, "Training admission unconfirmed", "<p>No retry was sent. Read this same job before reviewing another submission: " + e(identifier) + "</p>" + link(base(workspace) + "/jobs/" + identifier, "Read the unconfirmed job"), row=row)
        if operation == "submit":
            if result["jobs"][0]["registry_sha256"] != values["registry_sha256"]:
                bad_core()
            return render_report(request, row, result, "Training request received. Platform approval is required for execution. The model remains inactive; current job state is shown below.")
        review = result["review"]
        payload = {"actor_id": str(session.user_id), "id": identifier, "profile_sha256": review["profile_sha256"],
                   "registry_sha256": review["registry_sha256"], "decision_digest": review["decision_digest"]}
        content = "<p>Execution requires separate platform approval. The confirmation below binds the exact actor, workspace, job, model and data manifests, runtime, device and resource ceilings. Model activation and promotion remain separate.</p>"
        content += evidence(review["profile"]) + "<pre>" + e(json.dumps(review, indent=2)) + "</pre>"
        content += action(request, base(workspace) + "/submit", fields(payload) + confirm("Authorize this exact local training profile and resource contract for the displayed job. Do not activate or promote its output"), "Submit training request")
        return ui(request, "Review training request", content + link(base(workspace), "Discard review and read current jobs"), row=row)

    @app.post("/app/workspaces/{workspace_id}/training/jobs/{job_id}/{operation}")
    async def lifecycle(request: Request, workspace_id: UUID, job_id: UUID, operation: str):
        operation = choice(operation, ("cancel", "erase"))
        session, row = await access(request, workspace_id)
        values = await read_form(request)
        exact(values, "actor_id", "profile_sha256", "confirm")
        if values["actor_id"] != str(session.user_id) or values["confirm"] != "yes":
            raise HTTPException(409, "Exact actor and job confirmation are required")
        workspace, identifier = str(workspace_id), str(job_id)
        current = await call(session, workspace, "read", id=identifier)
        if current["jobs"][0]["profile_sha256"] != values["profile_sha256"]:
            raise HTTPException(409, "The reviewed training job changed")
        try:
            result = await call(session, workspace, operation, id=identifier)
        except HTTPException:
            return ui(request, "Training request unconfirmed", "<p>No mutation was retried. Read the same job before another lifecycle request.</p>" + link(base(workspace) + "/jobs/" + identifier, "Read the unconfirmed job"), row=row)
        if operation == "erase" and result["jobs"][0]["erase_requested_at"] is None:
            bad_core()
        return render_report(request, row, result, "Lifecycle request confirmed. The server state below distinguishes cancellation, physical erasure and unresolved process or storage holds.")
