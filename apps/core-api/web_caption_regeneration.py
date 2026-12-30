"""Authenticated forms for adopting independently released same-source captions."""
import base64
import hashlib
import json
import re
from datetime import datetime, timezone
from uuid import UUID, uuid4

from fastapi import HTTPException, Request, Response
from pydantic import ValidationError

from caption_regeneration import (CaptionRegenerationAdoption, CaptionRegenerationCandidates,
                                  CaptionRegenerationReview)
from web_ai import bad_core, choice, confirm, e, enabled, exact, invalid, link, uid


def install_caption_regeneration(app, *, invoke, access, ui, action, hidden, read_form, caption_page):
    def path(workspace, job):
        return f"/app/workspaces/{workspace}/media/neural/{job}/captions/regeneration"

    async def scope(request, workspace):
        session, row = await access(request, workspace)
        if not enabled("THINKFRAME_MEDIA_STORAGE_ENABLED") or row["role"] == "viewer":
            raise HTTPException(404, "Private caption regeneration unavailable")
        return session, row

    async def call(session, workspace, job, operation, **fields):
        result = await invoke(session, "POST", "/v1/workflows", {
            "workspace_id": workspace, "job_id": job, "operation": "caption_regeneration",
            "action": operation, "consent": operation == "adopt", **fields,
        })
        model = {"candidates": CaptionRegenerationCandidates, "review": CaptionRegenerationReview,
                 "adopt": CaptionRegenerationAdoption}[operation]
        try:
            view = model.model_validate(result).model_dump(mode="json")
        except ValidationError:
            bad_core()
        if (view["workspace_id"], view["actor_id"], view["job_id"]) != (workspace, str(session.user_id), job):
            bad_core()
        return view

    def evidence(candidate):
        return "<details><summary>Registered model, device, private source and generation receipt</summary><pre>" + e(json.dumps(candidate, indent=2)) + "</pre></details>"

    def fields(values):
        return "".join(hidden(key, str(value)) for key, value in values.items())

    def limits_digest(view):
        return hashlib.sha256(json.dumps(view["limits"],sort_keys=True,separators=(",",":")).encode("utf-8")).hexdigest()

    def limits_text(view):
        limits=view["limits"]
        return ("<p>Destination caption profile v"+str(limits["version"])+": at most "+str(limits["max_cues"])+
            " cues, "+str(limits["max_bytes"])+" artifact bytes, through "+str(limits["duration_ms"])+" ms on the source clock.</p>")

    def identity_values(view, candidate, request_id):
        return {"actor_id": view["actor_id"], "candidate_job_id": candidate["job_id"], "request_id": request_id,
            "expected_version": view["version"], "expected_sha256": view["head_sha256"],
            "source_token": view["source_token"], "source_sha256": view["source_sha256"],
            "generated_sha256": view["generated_sha256"], "candidate_sha256": candidate["sha256"],
            "candidate_receipt_digest": candidate["receipt_digest"], "limits_digest": limits_digest(view)}

    def checked_values(values, session, decision=False):
        keys=("actor_id", "candidate_job_id", "request_id", "expected_version", "expected_sha256",
              "source_token", "source_sha256", "generated_sha256", "candidate_sha256", "candidate_receipt_digest", "limits_digest")
        exact(values, *keys, *(["decision_digest"] if decision else []))
        if values["actor_id"] != str(session.user_id):
            raise HTTPException(409, "The signed-in actor changed. Reload the caption history.")
        uid(values["candidate_job_id"]); uid(values["request_id"])
        if not re.fullmatch(r"[0-9]{1,2}", values["expected_version"]) or int(values["expected_version"]) >= 63:
            invalid()
        for key in ("expected_sha256", "source_token", "source_sha256", "generated_sha256", "candidate_sha256", "candidate_receipt_digest", "limits_digest"):
            if not re.fullmatch(r"[a-f0-9]{64}", values[key]):
                invalid()
        if decision and not re.fullmatch(r"[a-f0-9]{64}", values["decision_digest"]):
            invalid()
        return {"candidate_job_id": values["candidate_job_id"], "request_id": values["request_id"],
                "expected_version": int(values["expected_version"]), "expected_sha256": values["expected_sha256"]}

    def reviewed(view, values):
        candidate=view["candidate"]
        if (view["request_id"] != values["request_id"] or candidate["job_id"] != values["candidate_job_id"]
                or view["expected_version"] != int(values["expected_version"])
                or view["expected_sha256"] != values["expected_sha256"] or view["generated_sha256"] != values["generated_sha256"]
                or candidate["source_token"] != values["source_token"] or candidate["source_sha256"] != values["source_sha256"]
                or candidate["sha256"] != values["candidate_sha256"] or candidate["receipt_digest"] != values["candidate_receipt_digest"]
                or limits_digest(view) != values["limits_digest"]):
            raise HTTPException(409, "The source, head or released candidate changed. Reload candidates and review again.")

    @app.get("/app/workspaces/{workspace_id}/media/neural/{job_id}/captions/regeneration")
    async def candidates(request: Request, workspace_id: UUID, job_id: UUID):
        session, row=await scope(request,workspace_id)
        workspace,job=str(workspace_id),str(job_id)
        view=await call(session,workspace,job,"candidates")
        base=path(workspace,job)
        content=link(base,"Refresh same-source caption candidates")+link(base.rsplit("/",1)[0]+"?metadata=true","Read current caption metadata")
        content+="<p>Regeneration requires a separately authorized media job for this exact private source version. This page only reviews and adopts an independently released caption receipt. Adoption never runs a model or verifies subtitle alignment.</p>"
        content+="<p>History version "+str(view["version"])+" · Current revision "+str(view["head_revision"])+" · Retention "+e(view["expires_at"])+"</p>"
        content+=limits_text(view)
        content+="<p>Private source "+e(view["source_object"])+" · Version "+e(view["source_version"])+" · SHA-256 "+e(view["source_sha256"])+"</p>"
        if not view["candidates"]:
            content+="<p>No eligible independently completed caption job is retained for this source. Create and review a separate caption operation through the existing media controls, then return here.</p>"
        for candidate in view["candidates"]:
            content+="<article><h2>Generated job "+e(candidate["job_id"])+"</h2>"+evidence(candidate)
            if view["version"]<63:
                content+=action(request,base+"/review",fields(identity_values(view,candidate,str(uuid4()))),"Review this exact generated track")
            content+="</article>"
        if view["version"]>=63:
            content+="<p>The shared edit and adoption limit is reached. Remaining added caption history can still be erased through its separate confirmed control.</p>"
        return ui(request,"Generated caption candidates",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{job_id}/captions/regeneration/{operation}")
    async def regenerate(request: Request,workspace_id:UUID,job_id:UUID,operation:str):
        session,row=await scope(request,workspace_id)
        operation=choice(operation,("review","page","adopt","export"))
        values=await read_form(request)
        page=0
        if operation=="page":
            raw_page=values.pop("cue_page","")
            if not re.fullmatch(r"[0-9]|[1-5][0-9]|6[0-3]",raw_page):
                invalid()
            page=int(raw_page)
        if operation=="adopt" and values.pop("confirm",None)!="yes":
            invalid()
        command=checked_values(values,session,decision=operation!="review")
        workspace,job=str(workspace_id),str(job_id)
        if command["request_id"] in (job,command["candidate_job_id"]) or command["candidate_job_id"]==job:
            invalid()
        base=path(workspace,job)
        if operation in ("review","page","export"):
            view=await call(session,workspace,job,"review",**command)
            reviewed(view,values)
            if datetime.fromisoformat(view["expires_at"])<=datetime.now(timezone.utc):
                raise HTTPException(409,"Caption review expired. Review retained candidates again.")
            if operation!="review" and view["decision_digest"]!=values["decision_digest"]:
                raise HTTPException(409,"The exact caption review changed. Review it again before continuing.")
            if operation=="export":
                artifact=view["preview"]
                data=base64.b64decode(artifact["data"],validate=True)
                if not 44<=len(data)<=view["limits"]["max_bytes"] or len(data)!=artifact["bytes"] or hashlib.sha256(data).hexdigest()!=artifact["sha256"]:
                    bad_core()
                return Response(data,media_type=artifact["mime"],headers={"Cache-Control":"private, no-store",
                    "X-Content-Type-Options":"nosniff","Content-Security-Policy":"default-src 'none'; sandbox",
                    "Content-Disposition":'attachment; filename="'+artifact["filename"]+'"'})
            content=link(base,"Discard review and reload candidates")+"<p>Review the exact independently released caption artifact. The timing is generated evidence from this source; it is not verified subtitle alignment. No inference is requested by this form.</p>"
            content+="<p>Actor "+e(view["actor_id"])+" · Workspace "+e(workspace)+" · Target job "+e(job)+"</p>"
            content+="<p>Expected version "+str(view["expected_version"])+" · Expected head revision "+str(view["expected_head_revision"])+" · Head SHA-256 "+e(view["expected_sha256"])+"</p>"
            content+=evidence(view["candidate"])+"<p>Request "+e(view["request_id"])+" · Review expires "+e(view["expires_at"])+" · Exact decision digest "+e(view["decision_digest"])+"</p>"
            content+=limits_text(view)
            start=page*32
            if start>=len(view["cues"]):
                invalid()
            shown=view["cues"][start:start+32]
            payload={**values,"decision_digest":view["decision_digest"]}
            content+="<p>Cues "+str(start+1)+"–"+str(start+len(shown))+" of "+str(len(view["cues"]))+". Confirmation binds the complete reviewed artifact and its measured timing, including every page.</p>"
            if page:
                content+=action(request,base+"/page",fields(payload)+hidden("cue_page",str(page-1)),"Previous cues in this exact review")
            if start+len(shown)<len(view["cues"]):
                content+=action(request,base+"/page",fields(payload)+hidden("cue_page",str(page+1)),"Next cues in this exact review")
            content+="<table><thead><tr><th>Cue</th><th>Measured start ms</th><th>Measured end ms</th><th>Generated text</th></tr></thead><tbody>"
            for cue in shown:
                content+="<tr><td>"+str(cue["ordinal"])+"</td><td>"+str(cue["start_ms"])+"</td><td>"+str(cue["end_ms"])+"</td><td>"+e(cue["text"])+"</td></tr>"
            content+="</tbody></table>"
            content+=action(request,base+"/export",fields(payload),"Export reviewed private "+view["preview"]["format"].upper())
            content+=action(request,base+"/adopt",fields(payload)+confirm("Adopt this exact released track, source version, timing and receipt as a new immutable revision. This does not authorize inference"),"Adopt reviewed generated track")
            return ui(request,"Review generated caption adoption",content,row=row)
        result=await call(session,workspace,job,"adopt",**command,decision_digest=values["decision_digest"])
        receipt,captions=result["adoption"],result["captions"]
        if (receipt["request_id"]!=command["request_id"] or receipt["candidate_job_id"]!=command["candidate_job_id"]
                or receipt["decision_digest"]!=values["decision_digest"] or receipt["sha256"]!=values["candidate_sha256"]
                or receipt["revision"]!=command["expected_version"]+1 or captions["source_token"]!=values["source_token"]
                or captions["source_sha256"]!=values["source_sha256"] or captions["generated_sha256"]!=values["generated_sha256"]
                or limits_digest(captions)!=values["limits_digest"]):
            bad_core()
        note=("Immutable adoption receipt confirmed. The current server head below may have advanced after this receipt." if receipt["available"] else
              "Adoption receipt confirmed; the accepted track is now erased or unavailable. Current retained caption history appears below.")
        receipt_html="<details><summary>Immutable adoption receipt</summary><pre>"+e(json.dumps(receipt,indent=2))+"</pre></details>"
        return caption_page(request,row,workspace,job,captions,note,receipt_html)
