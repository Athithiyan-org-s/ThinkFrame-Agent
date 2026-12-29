"""Private media in the Python web client. Use the caller's bearer for storage RLS."""
import asyncio
import base64
import binascii
import hmac
import json
import hashlib
import os
import re
from uuid import UUID, uuid4

from fastapi import HTTPException, Request, Response

from web_account import CallerAPI
from media_render_contracts import parse_design, RenderRow, SpeechJob
from caption_revisions import CaptionEdit, CaptionView
from longform_media import LongformView
from streaming_caption_media import StreamingCaptionView
from video_interval_media import VideoIntervalView
from pydantic import ValidationError
from web_ai import (bad_core, choice, confirm, e, enabled, exact, invalid, link,
                    rows, text, uid, TERMINAL, neural_execution_label)
from web_auth import CSRF_COOKIE, valid_id, web_origin

from media_storage import TYPES, read_file, put_file, remove_file, get_file


def install_media(app, *, invoke, access, ui, action, hidden, read_form, redirect,
                  csrf_value, workflows_enabled, transport):
    storage = CallerAPI(transport)
    transfers = asyncio.Semaphore(2)

    def available():
        return enabled("THINKFRAME_MEDIA_STORAGE_ENABLED")

    def speech(workspace):
        return enabled("THINKFRAME_LOCAL_SPEECH") and os.getenv("THINKFRAME_SPEECH_WORKSPACE") == workspace

    async def call(session, workspace, operation, **body):
        if not available():
            raise HTTPException(404, "Private media is disabled")
        result = rows(await invoke(session, "POST", "/v1/workflows",
            {"workspace_id":workspace,"operation":operation,**body},array=True),20)
        prefix = workspace + "/" + str(session.user_id) + "/"
        for item in result:
            path = item.get("path")
            if (item.get("workspace_id") != workspace or item.get("actor_id") != str(session.user_id)
                    or not isinstance(path,str) or not path.startswith(prefix)):
                bad_core()
            name, _, extension = path[len(prefix):].partition(".")
            uid(name,upstream=True)
            if extension not in TYPES.values():
                bad_core()
        if operation == "speech":
            try:
                jobs = [SpeechJob.model_validate(item) for item in result]
            except ValidationError:
                bad_core()
            if (len({job.id for job in jobs}) != len(jobs)
                    or body["action"] == "erase" and any(str(job.id) == body["id"] for job in jobs)
                    or body["action"] == "submit" and not any(
                        str(job.id) == body["id"] and job.path == body["path"] for job in jobs)):
                bad_core()
        return result

    @app.get("/app/workspaces/{workspace_id}/media")
    async def library(request: Request, workspace_id: UUID):
        session,row = await access(request,workspace_id)
        workspace = str(workspace_id)
        path = f"/app/workspaces/{workspace}/media"
        if not available() or row["role"] == "viewer":
            return ui(request,"Private media","<p>Private media requires an enabled library and write access.</p>",row=row)
        files = await call(session,workspace,"media_list")
        content = (
            '<p>Up to 20 private files of 32 MiB each. Empty upload slots expire after 15 minutes.</p>'
            '<form class="web-form" data-media-upload="true" method="post" action="'+path+'/upload">'
            + hidden("csrf",csrf_value(request)) +
            '<label>Private title (120 UTF-8 bytes)<input required name="title" maxlength="120"></label>'
            '<label>Image, audio, video or subtitle<input type="file" required name="source" accept="'+','.join((*TYPES,'audio/x-aiff','image/x-ms-bmp','.srt','.vtt'))+'"></label>'
            + confirm("Upload a new private copy to this workspace") +
            '<button disabled type="submit">Upload file</button><output role="status"></output></form>'
            '<noscript>File uploads require JavaScript.</noscript>'+link(path,"Refresh private files"))
        if not files:
            content += "<p>No private files yet.</p>"
        for item in files:
            name = item["path"].rsplit("/",1)[1]
            reference = hidden("name",name)
            content += "<article><h2>"+e(item["title"])+"</h2><p>"+e(item["created_at"])+" · "+e(name.split(".")[1])+"</p>"
            content += action(request,path+"/download",reference,"Download private copy")
            if speech(workspace) and name.endswith((".wav",".aiff",".mp3",".flac",".ogg",".m4a",".mp4",".mov",".webm",".mkv")):
                content += "<p>Uncompressed PCM WAV or AIFF, 8/16/24/32-bit, mono or stereo, 8–48 kHz, 0.25–20 seconds, up to 4 MiB.</p>"
                content += action(request,path+"/submit",reference+hidden("id",str(uuid4()))+
                    confirm("Let the local speech worker read this audio and retain its transcript for up to 24 hours"),"Transcribe")
            content += action(request,path+"/delete",reference+confirm("Permanently delete this file"),"Delete file")+"</article>"
        content += "<h2>Neural media</h2>"+link(path+"/neural","Open approved models and generation jobs")
        if workflows_enabled():
            content += "<h2>Background renders</h2>"+link(path+"/renders","Open private background renders")
        content += "<h2>Transcripts</h2>"+link(path+"/speech","Open private speech history")
        return ui(request,"Private media",content,row=row)

    async def neural_call(session, workspace, op, **params):
        result=await invoke(session,"POST","/v1/workflows",{"workspace_id":workspace,
            "operation":"neural_media","action":op,**params})
        if (not isinstance(result,dict) or result.get("actor_id")!=str(session.user_id)
                or result.get("workspace_id")!=workspace
                or any(job.get("actor_id")!=str(session.user_id) or job.get("workspace_id")!=workspace
                       for job in rows(result.get("jobs"),20))
                or any(r.get("workspace")!=workspace for r in rows(result.get("deployments"),16))):
            bad_core()
        return result

    @app.get("/app/workspaces/{workspace_id}/media/neural")
    async def models(request: Request,workspace_id: UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private media unavailable")
        workspace=str(workspace_id)
        path=f"/app/workspaces/{workspace}/media/neural"
        return await media_results(request,session,row,workspace,path,None)

    @app.post("/app/workspaces/{workspace_id}/media/neural/search")
    async def search_media(request:Request,workspace_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private media unavailable")
        values=await read_form(request)
        exact(values,"query")
        return await media_results(request,session,row,str(workspace_id),
            f"/app/workspaces/{workspace_id}/media/neural",text(values["query"],100))

    async def media_results(request,session,row,workspace,path,query):
        result=await neural_call(session,workspace,"list",query=query)
        content=link(path,"Refresh models and jobs")+"<p>Private storage for up to 24 hours.</p>"
        content+=action(request,path+"/search",'<label>Prompts, filenames or visual answers<input required maxlength="100" name="query"></label>',"Find private results")
        if query and not result["jobs"]:
            content+="<p>No retained results match.</p>"
        if not query and not result["deployments"]:
            content+="<p>No approved model is configured for this workspace.</p>"
        for route in result["deployments"]:
            content+="<h2>"+e(route["family"])+" · "+e(route["model"])+"</h2><pre>"+e(json.dumps(route,indent=2))+"</pre>"
            accepted=result["inputs"].get(route["family"],[])
            presets=result["presets"].get(route["family"],[])
            vision=bool(accepted)
            source=hidden("source","")
            caption=hidden("caption_source","")
            if vision:
                compatible=[x for x in rows(result["sources"],20) if x["mime"] in accepted]
                if not compatible:
                    content+="<p>Upload a private file up to 4 MiB ("+e(", ".join(accepted))+").</p>"
                    continue
                source='<label>Private upload<select required name="source">'+''.join(
                    '<option value="'+e(x["token"])+'">'+e(x["title"]+" · "+x["mime"]+" · "+x["object"])+'</option>'
                    for x in compatible)+'</select></label>'
                if route["family"]=="video-understanding":
                    caption_rows=[x for x in rows(result["sources"],20) if x["mime"] in ("text/vtt","application/x-subrip")]
                    caption='<label>Optional subtitle or caption file<select name="caption_source"><option value="">No sidecar captions</option>'+''.join(
                        '<option value="'+e(x["token"])+'">'+e(x["title"]+" · "+x["mime"])+'</option>'
                        for x in caption_rows)+'</select></label>'
                    source+=caption+'<p>Sampled frames, local audio transcript and optional sidecar captions share one source-bound job.</p>'
                else:
                    source+=caption
            else:
                source+=caption
            fields=('<label>Question, prompt or speech text<input name="prompt" maxlength="512" required></label>'
                    '<label>Seed<input name="seed" type="number" min="0" max="2147483647" required value="0"></label>')
            if presets:
                fields=hidden("seed","0")+'<label>Offline operation<select name="prompt" required>'+''.join(
                    '<option>'+e(x)+'</option>' for x in presets)+'</select></label>'
            candidates=[j for j in result["jobs"] if j.get("route")==route and
                (j.get("execution") or {}).get("replacement_state")=="review_required"]
            replacement='<label>Request identity<select name="replaces"><option value="">New independent request</option>'+''.join(
                '<option value="'+e(uid(j["id"],upstream=True))+'">Fresh exact review of '+e(j["id"])+" (seed "+e(j["seed"])+')</option>'
                for j in candidates)+'</select></label>'
            content+=action(request,path+"/submit",hidden("id",str(uuid4()))+hidden("route",json.dumps(route))+source
                +fields+replacement+confirm("Authorize this exact deployment and inputs; if replacing, create a new independently authorized job"),"Process private upload" if vision else "Generate locally")
        if result.get("erased_history") is None:
            content+="<p>Erased execution history unavailable.</p>"
        elif result["erased_history"]:
            content+="<h2>Recent erased execution history</h2>"
            for history in rows(result["erased_history"],20):
                content+="<p>"+e(uid(history["job_id"],upstream=True))+" · History erased · "+e(history["confirmed_attempts"])+                    " of "+e(history["attempts"])+" releases confirmed · "+e(history["primary_holds"])+                    " primary and "+e(history["delegated_holds"])+" delegated holds retained.</p>"
        for job in result["jobs"]:
            ref=hidden("id",uid(job["id"],upstream=True))
            content+="<h3>"+e(job["route"]["model"])+" · "+e(job["state"])+"</h3><pre>"+e(json.dumps(job,indent=2))+"</pre>"
            content+="<p>"+e(neural_execution_label(job.get("execution"),job["id"]))+"</p>"
            if job.get("longform") is True:
                content+=link(path+"/"+job["id"]+"/longform","Long-form chunk progress and private partial exports")
            if job.get("streaming_captions") is True:
                content+=link(path+"/"+job["id"]+"/streaming","Streaming PCM progress and private partial exports")
            if job.get("video_intervals") is True:
                content+=link(path+"/"+job["id"]+"/intervals","Sampled video interval progress and private exports")
            if job["state"] in ("queued","running"):
                if (job.get("execution") or {}).get("can_cancel") is not False:
                    content+=action(request,path+"/cancel",ref+confirm(),"Cancel generation")
                else:
                    content+="<p>Cancellation is already requested; refresh for release evidence.</p>"
            else:
                if job["state"]=="succeeded":
                    content+=action(request,path+"/preview",ref,"Preview private result")
                    content+=action(request,path+"/download",ref,"Download verified bytes")
                    if job["route"]["family"] in ("speech-caption-srt","speech-caption-vtt"):
                        content+=link(path+"/"+job["id"]+"/captions?metadata=true","Caption text revisions and SRT/WebVTT export")
                content+=action(request,path+"/erase",ref+confirm("Erase prompt and private result"),"Erase")
        return ui(request,"Private generation and processing",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{operation}")
    async def neural_action(request:Request,workspace_id:UUID,operation:str):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private media unavailable")
        op=choice(operation,("submit","cancel","erase","preview","download"))
        read=op in ("preview","download")
        values=await read_form(request)
        if not read and values.pop("confirm",None)!="yes":
            invalid()
        exact(values,"id",*(["route","prompt","seed","source","caption_source","replaces"] if op=="submit" else []))
        workspace=str(workspace_id)
        params={"id":uid(values["id"]),"consent":op in ("submit","erase")}
        if op=="submit":
            try:
                params.update(route=json.loads(values["route"]),source=values["source"] or None,
                    caption_source=values["caption_source"] or None,prompt=values["prompt"],seed=int(values["seed"]),
                    replaces=uid(values["replaces"]) if values["replaces"] else None)
            except (ValueError,RecursionError):
                invalid()
        result=await neural_call(session,workspace,"read" if read else op,**params)
        if read:
            if len(result["jobs"])!=1 or result["jobs"][0]["id"]!=params["id"]:
                bad_core()
            job=result["jobs"][0]
            if job["state"]!="succeeded" or not job.get("data"):
                raise HTTPException(409,"Generation not ready")
            receipt=job["receipt"]
            data=base64.b64decode(job["data"],validate=True)
            mime=receipt["mime"]
            if (not 44<=len(data)<=524288 or mime not in ("image/png","audio/wav","video/mp4","text/plain","application/x-subrip","text/vtt")
                or len(data)!=receipt["bytes"] or hashlib.sha256(data).hexdigest()!=receipt["sha256"]):
                bad_core()
            display="inline" if op=="preview" else "attachment"
            return Response(data,media_type=mime,headers={"X-Content-Type-Options":"nosniff",
                "Cache-Control":"private, no-store","Content-Security-Policy":"default-src 'none'; media-src 'self'; img-src 'self'; sandbox",
                "Content-Disposition":display+'; filename="'+params["id"]+"."+("txt" if mime=="text/plain" else TYPES[mime])+'"'})
        return redirect(f"/app/workspaces/{workspace}/media/neural")

    async def longform_call(session,workspace,job,operation,**params):
        result=await invoke(session,"POST","/v1/workflows",{"workspace_id":workspace,"job_id":job,
            "operation":"longform_media","action":operation,"consent":False,**params})
        try:
            view=LongformView.model_validate(result).model_dump(mode="json")
        except (ValueError,TypeError,ValidationError):
            bad_core()
        if view["workspace_id"]!=workspace or view["actor_id"]!=str(session.user_id) or view["job_id"]!=job:
            bad_core()
        return view

    @app.get("/app/workspaces/{workspace_id}/media/neural/{job_id}/longform")
    async def longform_page(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private long-form media unavailable")
        workspace,job=str(workspace_id),str(job_id)
        path=f"/app/workspaces/{workspace}/media/neural/{job}/longform"
        view=await longform_call(session,workspace,job,"read")
        if view["export"] is not None:
            bad_core()
        content=link(path,"Read durable chunk progress")+link(f"/app/workspaces/{workspace}/media/neural","Parent job controls")
        content+='<p>This independently reviewed operation processes private WAV/AIFF audio over 20 seconds and up to 120 seconds, within 4 MiB, in at most six bounded chunks. Partial publication does not establish parent success.</p>'
        content+='<p>Parent state: '+e(view["state"])+'. Published chunks '+e(view["completed_count"])+"/"+e(view["chunk_count"])+'. Expires '+e(view["expires_at"])+'.</p>'
        content+='<p>'+e(view["frame_count"])+' samples at '+e(view["sample_rate"])+' Hz; duration '+e(view["duration_ms"])+' ms. Generated CTC times use decoded source sample offsets. Subtitle alignment is not independently verified.</p>'
        if not view["source_current"]:
            content+='<p>Source access is no longer current. Retained checkpoint metadata remains visible; private exports are unavailable.</p>'
        content+='<details><summary>Exact source and graph identity</summary><pre>'+e(json.dumps({key:view[key] for key in
            ("job_id","root_id","graph_node","graph_digest","source_token","source_sha256")},indent=2))+'</pre></details>'
        for chunk in view["chunks"]:
            content+='<h2>Chunk '+e(chunk["ordinal"])+" · "+e(chunk["state"])+'</h2>'
            content+='<p>Immutable sample range ['+e(chunk["start_sample"])+', '+e(chunk["end_sample"])+'). Source interval '+e(chunk["start_sample"]*1000//view["sample_rate"])+"–"+e(chunk["end_sample"]*1000//view["sample_rate"])+" ms.</p>"
            content+='<p>Input SHA-256 '+e(chunk["input_sha256"])+'</p>'
            for attempt in chunk["attempts"]:
                if attempt["process_release"]=="unconfirmed":
                    content+='<p>Process release is unconfirmed. Processing resource holds remain unresolved.</p>'
                content+='<details><summary>Attempt '+e(attempt["attempt"])+" · "+e(attempt["state"])+" · fence "+e(attempt["fence"])+'</summary><p>Elapsed time is observed wall time, not measured CPU utilization.</p><pre>'+e(json.dumps(attempt,indent=2))+'</pre></details>'
            published=next((attempt for attempt in chunk["attempts"] if attempt["state"]=="published"),None)
            if view["source_current"] and chunk["state"]=="completed" and published:
                fields=''.join(hidden(key,view[key]) for key in ("root_id","graph_node","graph_digest","source_token","source_sha256"))
                fields+=hidden("chunk",str(chunk["ordinal"]))+hidden("input_sha256",chunk["input_sha256"])+hidden("checkpoint_sha256",published["sha256"])
                for format in ("srt","vtt"):
                    content+=action(request,path+"/export",fields+hidden("format",format),"Export private chunk "+str(chunk["ordinal"])+" "+format.upper())
        content+='<p>Use the parent job controls to cancel remaining work or erase retained outputs. The final artifact is available only when the parent reports success. Published partials remain subject to current source access and retention.</p>'
        return ui(request,"Long-form caption progress",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{job_id}/longform/export")
    async def longform_export(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private long-form media unavailable")
        values=await read_form(request)
        exact(values,"root_id","graph_node","graph_digest","source_token","source_sha256","chunk","input_sha256","checkpoint_sha256","format")
        if not re.fullmatch(r"[1-6]",values["chunk"]):
            invalid()
        ordinal=int(values["chunk"])
        format=choice(values["format"],("srt","vtt"))
        view=await longform_call(session,str(workspace_id),str(job_id),"export",chunk=ordinal,format=format)
        if any(view[key]!=values[key] for key in ("root_id","graph_node","graph_digest","source_token","source_sha256")):
            bad_core()
        artifact=view["export"]
        if (not artifact or artifact["ordinal"]!=ordinal or artifact["format"]!=format
                or artifact["checkpoint_sha256"]!=values["checkpoint_sha256"]
                or view["chunks"][ordinal-1]["input_sha256"]!=values["input_sha256"]):
            bad_core()
        data=base64.b64decode(artifact["data"],validate=True)
        if len(data)!=artifact["bytes"] or hashlib.sha256(data).hexdigest()!=artifact["sha256"]:
            bad_core()
        return Response(data,media_type=artifact["mime"],headers={"X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
            "Content-Security-Policy":"default-src 'none'; sandbox","Content-Disposition":'attachment; filename="'+artifact["filename"]+'"'})

    async def streaming_call(session,workspace,job,operation,**params):
        result=await invoke(session,"POST","/v1/workflows",{"workspace_id":workspace,"job_id":job,
            "operation":"streaming_captions","action":operation,"consent":False,**params})
        try:
            view=StreamingCaptionView.model_validate(result).model_dump(mode="json")
        except (ValueError,TypeError,ValidationError):
            bad_core()
        if view["workspace_id"]!=workspace or view["actor_id"]!=str(session.user_id) or view["job_id"]!=job:
            bad_core()
        return view

    @app.get("/app/workspaces/{workspace_id}/media/neural/{job_id}/streaming")
    async def streaming_page(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private streaming captions unavailable")
        workspace,job=str(workspace_id),str(job_id)
        path=f"/app/workspaces/{workspace}/media/neural/{job}/streaming"
        view=await streaming_call(session,workspace,job,"read")
        if view["export"] is not None:
            bad_core()
        content=link(path,"Read durable chunk progress")+link(f"/app/workspaces/{workspace}/media/neural","Parent job controls")
        content+='<p>This independently reviewed operation processes private WAV/AIFF PCM over 20 seconds and up to 10 minutes, within 32 MiB. At most 30 immutable source ranges each contain no more than 20 seconds and 4 MiB of normalized PCM. Each range has one fenced attempt. Partial publication does not establish parent success.</p>'
        content+='<p>Parent state: '+e(view["state"])+'. Published chunks '+e(view["completed_count"])+"/"+e(view["chunk_count"])+'. Expires '+e(view["expires_at"])+'.</p>'
        content+='<p>'+e(view["frame_count"])+' samples at '+e(view["sample_rate"])+' Hz; duration '+e(view["duration_ms"])+' ms. Generated CTC times use decoded source sample offsets. Subtitle alignment is not independently verified.</p>'
        content+='<p>Reviewed completion window '+e(view["completion_seconds"])+' seconds; deadline '+e(view["deadline"])+'. Private source '+e(view["source_bytes"])+' bytes, '+e(view["channels"])+' channels, '+e(view["sample_width"])+' bytes per sample.</p>'
        if not view["source_current"]:
            content+='<p>Source access is no longer current. Retained checkpoint metadata remains visible; private exports are unavailable.</p>'
        content+='<details><summary>Exact source and graph identity</summary><pre>'+e(json.dumps({key:view[key] for key in
            ("job_id","root_id","graph_node","graph_digest","grant_digest","source_token","source_sha256")},indent=2))+'</pre></details>'
        for chunk in view["chunks"]:
            content+='<h2>Chunk '+e(chunk["ordinal"])+" · "+e(chunk["state"])+'</h2>'
            content+='<p>Immutable sample range ['+e(chunk["start_sample"])+', '+e(chunk["end_sample"])+'). Source interval '+e(chunk["start_sample"]*1000//view["sample_rate"])+"–"+e(chunk["end_sample"]*1000//view["sample_rate"])+" ms.</p>"
            content+='<p>Normalized PCM '+e(chunk["input_bytes"])+' bytes. Input SHA-256 '+e(chunk["input_sha256"])+'</p>'
            for attempt in chunk["attempts"]:
                if attempt["process_release"]=="unconfirmed":
                    content+='<p>Process release is unconfirmed. Processing resource holds remain unresolved.</p>'
                content+='<details><summary>Attempt '+e(attempt["attempt"])+" · "+e(attempt["state"])+" · fence "+e(attempt["fence"])+'</summary><p>Elapsed time is observed wall time, not measured CPU utilization.</p><pre>'+e(json.dumps(attempt,indent=2))+'</pre></details>'
            published=next((attempt for attempt in chunk["attempts"] if attempt["state"]=="published"),None)
            if view["source_current"] and chunk["state"]=="completed" and published:
                fields=''.join(hidden(key,view[key]) for key in ("root_id","graph_node","graph_digest","grant_digest","source_token","source_sha256"))
                fields+=hidden("actor_id",view["actor_id"])+hidden("chunk",str(chunk["ordinal"]))+hidden("input_sha256",chunk["input_sha256"])+hidden("checkpoint_sha256",published["sha256"])
                for format in ("srt","vtt"):
                    content+=action(request,path+"/export",fields+hidden("format",format),"Export private chunk "+str(chunk["ordinal"])+" "+format.upper())
        content+='<p>Use the parent job controls to cancel remaining work or erase retained outputs. The final artifact is available only when the parent reports success. Published partials remain subject to current source access and retention.</p>'
        return ui(request,"Streaming PCM caption progress",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{job_id}/streaming/export")
    async def streaming_export(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private streaming captions unavailable")
        values=await read_form(request)
        if values.pop("actor_id",None)!=str(session.user_id):
            raise HTTPException(409,"The signed-in actor changed. Reload streaming progress.")
        exact(values,"root_id","graph_node","graph_digest","grant_digest","source_token","source_sha256","chunk","input_sha256","checkpoint_sha256","format")
        if not re.fullmatch(r"[1-9]|[12][0-9]|30",values["chunk"]):
            invalid()
        ordinal=int(values["chunk"])
        format=choice(values["format"],("srt","vtt"))
        view=await streaming_call(session,str(workspace_id),str(job_id),"export",chunk=ordinal,format=format)
        if any(view[key]!=values[key] for key in ("root_id","graph_node","graph_digest","grant_digest","source_token","source_sha256")):
            bad_core()
        artifact=view["export"]
        if (not artifact or artifact["ordinal"]!=ordinal or artifact["format"]!=format
                or artifact["checkpoint_sha256"]!=values["checkpoint_sha256"]
                or view["chunks"][ordinal-1]["input_sha256"]!=values["input_sha256"]):
            bad_core()
        data=base64.b64decode(artifact["data"],validate=True)
        if not 44<=len(data)<=16384 or len(data)!=artifact["bytes"] or hashlib.sha256(data).hexdigest()!=artifact["sha256"]:
            bad_core()
        return Response(data,media_type=artifact["mime"],headers={"X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
            "Content-Security-Policy":"default-src 'none'; sandbox","Content-Disposition":'attachment; filename="'+artifact["filename"]+'"'})

    async def interval_call(session,workspace,job,operation,**params):
        result=await invoke(session,"POST","/v1/workflows",{"workspace_id":workspace,"job_id":job,
            "operation":"video_intervals","action":operation,"consent":False,**params})
        try:
            view=VideoIntervalView.model_validate(result).model_dump(mode="json")
        except (ValueError,TypeError,ValidationError):
            bad_core()
        if view["workspace_id"]!=workspace or view["actor_id"]!=str(session.user_id) or view["job_id"]!=job:
            bad_core()
        return view

    @app.get("/app/workspaces/{workspace_id}/media/neural/{job_id}/intervals")
    async def intervals_page(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private video intervals unavailable")
        workspace,job=str(workspace_id),str(job_id)
        path=f"/app/workspaces/{workspace}/media/neural/{job}/intervals"
        view=await interval_call(session,workspace,job,"read")
        if view["export"] is not None:
            bad_core()
        content=link(path,"Read durable interval progress")+" · "+link(f"/app/workspaces/{workspace}/media/neural","Parent job controls")
        content+='<p>This independently reviewed operation covers a fixed source presentation-time window from 0–120 seconds in six adjacent intervals. It samples up to six frames per interval and retains measured extracted audio clocks with generated CTC evidence. Full-file duration is unknown. These observations do not establish continuous video comprehension.</p>'
        content+='<p>Parent state: '+e(view["state"])+'. Published intervals '+e(view["completed_count"])+"/6. Expires "+e(view["expires_at"])+'. Published partials do not establish parent success.</p>'
        if not view["source_current"]:
            content+='<p>Source access is no longer current. Retained checkpoint metadata remains visible; private exports are unavailable.</p>'
        bindings=("actor_id","root_id","graph_node","graph_digest","source_token","source_sha256","expires_at")
        content+='<details><summary>Exact source and graph identity</summary><pre>'+e(json.dumps({key:view[key] for key in ("job_id",)+bindings},indent=2))+'</pre></details>'
        for interval in view["intervals"]:
            content+='<h2>Interval '+e(interval["ordinal"])+" · "+e(interval["state"])+'</h2><p>Immutable source PTS range ['+e(interval["start_ms"])+', '+e(interval["end_ms"])+') ms.</p>'
            evidence=interval["evidence"]
            if evidence:
                content+='<p>Observed frames: '+e(evidence["frame_count"])+'. First PTS: '+e(evidence["first_pts_ms"] if evidence["first_pts_ms"] is not None else "not observed")+'; last PTS: '+e(evidence["last_pts_ms"] if evidence["last_pts_ms"] is not None else "not observed")+' (milliseconds when observed).</p>'
                content+='<p>Audio state: '+e(evidence["audio_state"])+'. Decoded samples: '+e(evidence["audio_sample_count"])+" at 16000 Hz. Source sample range: "+e("unavailable" if evidence["audio_start_sample"] is None else f'[{evidence["audio_start_sample"]}, {evidence["audio_end_sample"]})')+'. Generated cues: '+e(evidence["cue_count"])+'.</p>'
                content+='<p>'+('This interval satisfies its bounded evidence contract.' if evidence["complete"] else 'This checkpoint remains partial. Short or untranscribed audio cannot establish complete parent success.')+' CTC timing is relative to measured extracted PCM; subtitle alignment is not independently verified.</p>'
            else:
                content+='<p>No interval evidence has been published.</p>'
            if not interval["attempts"]:
                content+='<p>No interval attempt has been admitted.</p>'
            for attempt in interval["attempts"]:
                content+='<details><summary>Attempt '+e(attempt["attempt"])+" · "+e(attempt["state"])+" · fence "+e(attempt["fence"])+'</summary><p>Elapsed time is observed wall time and does not measure CPU utilization.</p>'
                if attempt["process_release"]=="unconfirmed":
                    content+='<p>Process release is unconfirmed. Processing resource holds remain unresolved.</p>'
                content+='<pre>'+e(json.dumps(attempt,indent=2))+'</pre></details>'
            checkpoint=next((attempt for attempt in interval["attempts"] if attempt["state"]=="published"),None)
            if view["source_current"] and interval["state"]=="completed" and checkpoint:
                fields=''.join(hidden(key,view[key]) for key in bindings)
                fields+=hidden("interval",str(interval["ordinal"]))+hidden("start_ms",str(interval["start_ms"]))+hidden("end_ms",str(interval["end_ms"]))+hidden("checkpoint_sha256",checkpoint["sha256"])
                content+=action(request,path+"/export",fields,"Export exact private interval "+str(interval["ordinal"])+" text")
        content+='<p>Use the parent job controls to cancel remaining work or erase retained outputs. Final private text requires parent success. Video interval evidence is not an editable caption track.</p>'
        return ui(request,"Sampled video interval progress",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{job_id}/intervals/export")
    async def interval_export(request:Request,workspace_id:UUID,job_id:UUID):
        session,row=await access(request,workspace_id)
        if not available() or row["role"]=="viewer":
            raise HTTPException(404,"Private video intervals unavailable")
        values=await read_form(request)
        bindings=("actor_id","root_id","graph_node","graph_digest","source_token","source_sha256","expires_at")
        exact(values,*bindings,"interval","start_ms","end_ms","checkpoint_sha256")
        if values["actor_id"]!=str(session.user_id) or not re.fullmatch(r"[1-6]",values["interval"]):
            invalid()
        ordinal=int(values["interval"])
        view=await interval_call(session,str(workspace_id),str(job_id),"export",interval=ordinal)
        artifact=view["export"];interval=view["intervals"][ordinal-1]
        if (any(view[key]!=values[key] for key in bindings) or str(interval["start_ms"])!=values["start_ms"]
                or str(interval["end_ms"])!=values["end_ms"] or not artifact or artifact["ordinal"]!=ordinal
                or artifact["checkpoint_sha256"]!=values["checkpoint_sha256"] or artifact["sha256"]!=artifact["checkpoint_sha256"]):
            bad_core()
        data=base64.b64decode(artifact["data"],validate=True)
        if len(data)!=artifact["bytes"] or hashlib.sha256(data).hexdigest()!=artifact["sha256"]:
            bad_core()
        return Response(data,media_type="text/plain",headers={"X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
            "Content-Security-Policy":"default-src 'none'; sandbox","Content-Disposition":'attachment; filename="'+artifact["filename"]+'"'})

    async def caption_call(session,workspace,job,op,**params):
        result=await invoke(session,"POST","/v1/workflows",{
            "workspace_id":workspace,"operation":"caption_revisions","job_id":job,"action":op,**params})
        try:
            view=CaptionView.model_validate(result).model_dump(mode="json")
        except ValidationError:
            bad_core()
        if view["workspace_id"]!=workspace or view["actor_id"]!=str(session.user_id) or view["job_id"]!=job:
            bad_core()
        return view

    def caption_limits_digest(view):
        return hashlib.sha256(json.dumps(view["limits"],sort_keys=True,separators=(",",":")).encode("utf-8")).hexdigest()

    def caption_page(request,row,workspace,job,view,notice="",extra_html="",page=0):
        if not isinstance(page,int) or isinstance(page,bool) or not 0<=page<=63:
            invalid()
        path=f"/app/workspaces/{workspace}/media/neural/{job}/captions"
        content=link(path,"Load current caption head")+link(path+"?metadata=true","Load revision metadata only")+link(f"/app/workspaces/{workspace}/media/neural","Media jobs")
        content+="<p>Text edits preserve their selected generated timing track. Independently generated tracks require exact receipt review before adoption. Neither operation verifies subtitle alignment.</p>"
        content+=link(path+"/regeneration","Review independently regenerated caption tracks")+extra_html
        if notice:
            content+='<p role="status">'+e(notice)+'</p>'
        content+="<p>History version "+str(view["version"])+" · Current revision "+str(view["head_revision"])+" · Expires "+e(view["expires_at"])+"</p>"
        limits=view["limits"]
        content+="<p>Caption profile v"+str(limits["version"])+": at most "+str(limits["max_cues"])+" cues, "+str(limits["max_bytes"])+" artifact bytes, through "+str(limits["duration_ms"])+" ms on the source clock.</p>"
        content+="<details><summary>Source and original receipt</summary><p>"+e(view["source_token"])+"</p><p>Source SHA-256 "+e(view["source_sha256"])+"</p><p>Generated SHA-256 "+e(view["generated_sha256"])+"</p><p>Head SHA-256 "+e(view["head_sha256"])+"</p></details><ul>"
        for revision in view["history"]:
            name="User-edited text" if revision["origin"]=="user_edited" else "Generated original" if revision["revision"]==0 else "Adopted generated track"
            title="Revision "+str(revision["revision"])
            content+="<li>"+(link(path+"?revision="+str(revision["revision"]),title) if revision["available"] else e(title))+" · "+name+" · Timing revision "+str(revision["timing_revision"])+" · "+e(revision["created_at"])+" · "+e(revision["language"] or "Language unspecified")+" ("+e(revision["language_origin"].replace("_"," "))+")"
            if not revision["available"]:
                content+="<p>Track bytes erased or no longer retained · "+e(revision["erased_at"])+". Only provenance metadata remains.</p>"
            if revision["generation"]:
                content+="<details><summary>Independent generation receipt and private source</summary><pre>"+e(json.dumps(revision["generation"],indent=2))+"</pre></details>"
            content+="</li>"
        content+="</ul>"
        selected=view["selected"]
        if selected:
            start=page*32
            if start>=len(selected["cues"]):
                invalid()
            shown=selected["cues"][start:start+32]
            selected_path=path+"?revision="+str(selected["revision"])+"&page="
            content+="<p>Cues "+str(start+1)+"–"+str(start+len(shown))+" of "+str(len(selected["cues"]))+". Save this page before moving to another page. Saving changes only these texts and preserves every other cue and timestamp.</p>"
            if page:
                content+=link(selected_path+str(page-1),"Previous cues")
            if start+len(shown)<len(selected["cues"]):
                content+=link(selected_path+str(page+1),"Next cues")
            name="User-edited text" if selected["origin"]=="user_edited" else "Generated original" if selected["revision"]==0 else "Adopted generated track"
            content+="<h2>Revision "+str(selected["revision"])+" · "+name+" · Timing revision "+str(selected["timing_revision"])+"</h2><table><thead><tr><th>Cue</th><th>Start ms</th><th>End ms</th><th>Retained text</th></tr></thead><tbody>"
            for cue in shown:
                content+="<tr><td>"+str(cue["ordinal"])+"</td><td>"+str(cue["start_ms"])+"</td><td>"+str(cue["end_ms"])+"</td><td>"+e(cue["text"])+"</td></tr>"
            content+="</tbody></table>"
            if selected["available"] and selected["revision"]==view["head_revision"] and selected["sha256"]==view["head_sha256"] and view["version"]<63:
                language=selected["language"] if selected["origin"]=="user_edited" else ""
                editor=(hidden("actor_id",view["actor_id"])+hidden("expected_version",str(view["version"]))+hidden("expected_sha256",view["head_sha256"])+
                    hidden("expected_timing_revision",str(selected["timing_revision"]))+hidden("cue_start",str(start+1))+
                    hidden("cue_count",str(len(shown)))+hidden("limits_digest",caption_limits_digest(view))+
                    '<p>Edit one caption per line for this page in the same order. Keep the exact displayed number of lines. Times are fixed. Each cue permits 384 UTF-8 bytes of printable text without caption markup.</p>'+
                    '<label>Caption text for this page<textarea name="caption_text" rows="12" maxlength="'+str(len(shown)*384+len(shown)-1)+'" required>'+e("\n".join(cue["text"] for cue in shown))+'</textarea></label>'+
                    '<label>Language supplied by you (optional, for example en or ta-IN)<input name="language" maxlength="35" pattern="[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}" value="'+e(language or "")+'"></label>'+
                    '<label>Revision format<select name="format"><option value="srt"'+(' selected' if selected["mime"]=="application/x-subrip" else '')+'>SRT</option><option value="vtt"'+(' selected' if selected["mime"]=="text/vtt" else '')+'>WebVTT</option></select></label>'+
                    confirm("Save these exact page texts and the supplied language as a new immutable revision, preserving all other cue texts and every timestamp"))
                content+=action(request,path+"/append",editor,"Save user-edited revision")
            else:
                content+="<p>This revision is read-only. Load the current head to prepare an edit when the retained history permits it.</p>"
            for format in ("srt","vtt"):
                content+=action(request,path+"/export",hidden("revision",str(selected["revision"]))+
                    hidden("actor_id",view["actor_id"])+hidden("sha256",selected["sha256"])+hidden("format",format),"Export private "+format.upper())
        elif page:
            invalid()
        if view["head_revision"]>0:
            content+="<h2>Erase all added caption tracks and edits</h2><p>This removes adopted generated tracks and text edits, including unavailable tracks. The original and independently executed media jobs have separate deletion controls. Bounded adoption receipt metadata remains.</p>"
            content+=action(request,path+"/erase",hidden("actor_id",view["actor_id"])+hidden("expected_version",str(view["version"]))+
                hidden("expected_sha256",view["head_sha256"])+confirm("Permanently erase all displayed added tracks and text edits"),"Erase added caption history")
        return ui(request,"Caption revisions",content,row=row)

    @app.get("/app/workspaces/{workspace_id}/media/neural/{job_id}/captions")
    async def caption_history(request:Request,workspace_id:UUID,job_id:UUID,revision:int|None=None,metadata:bool=False,page:int=0):
        session,row=await access(request,workspace_id)
        if not enabled("THINKFRAME_MEDIA_STORAGE_ENABLED") or row["role"]=="viewer":
            raise HTTPException(404,"Private media unavailable")
        if not 0<=page<=63 or metadata and page or revision is not None and (not 0<=revision<=64 or metadata):
            invalid()
        workspace,job=str(workspace_id),str(job_id)
        params={"revision":revision} if revision is not None else {}
        view=await caption_call(session,workspace,job,"history" if metadata else "read",**params)
        if ((metadata and (view["selected"] is not None or view["export"] is not None)) or
                (not metadata and (not view["selected"] or (revision is not None and view["selected"]["revision"]!=revision)))):
            bad_core()
        return caption_page(request,row,workspace,job,view,page=page)

    @app.post("/app/workspaces/{workspace_id}/media/neural/{job_id}/captions/{operation}")
    async def caption_action(request:Request,workspace_id:UUID,job_id:UUID,operation:str):
        session,row=await access(request,workspace_id)
        if not enabled("THINKFRAME_MEDIA_STORAGE_ENABLED") or row["role"]=="viewer":
            raise HTTPException(404,"Private media unavailable")
        op=choice(operation,("append","erase","export"))
        values=await read_form(request,max_bytes=256*1024)
        workspace,job=str(workspace_id),str(job_id)
        if values.pop("actor_id",None)!=str(session.user_id):
            raise HTTPException(409,"The signed-in actor changed. Reload the caption history.")
        if op=="export":
            exact(values,"revision","sha256","format")
            if not re.fullmatch(r"[0-9]{1,2}",values["revision"]) or not re.fullmatch(r"[a-f0-9]{64}",values["sha256"]):
                invalid()
            revision=int(values["revision"]);format=choice(values["format"],("srt","vtt"))
            if revision>64:
                invalid()
            view=await caption_call(session,workspace,job,"read",revision=revision,format=format)
            selected,artifact=view["selected"],view["export"]
            if (not selected or selected["revision"]!=revision or selected["sha256"]!=values["sha256"]
                    or not artifact or artifact["format"]!=format):
                bad_core()
            try:
                data=base64.b64decode(artifact["data"],validate=True)
            except (ValueError,binascii.Error):
                bad_core()
            mime="application/x-subrip" if format=="srt" else "text/vtt"
            if (not 44<=len(data)<=view["limits"]["max_bytes"] or len(data)!=artifact["bytes"] or artifact["mime"]!=mime
                    or hashlib.sha256(data).hexdigest()!=artifact["sha256"]):
                bad_core()
            return Response(data,media_type=mime,headers={"X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
                "Content-Security-Policy":"default-src 'none'; sandbox",
                "Content-Disposition":'attachment; filename="'+job+"-captions-r"+str(revision)+"."+format+'"'})
        if values.pop("confirm",None)!="yes":
            invalid()
        exact(values,"expected_version","expected_sha256",*(["caption_text","language","format","expected_timing_revision","cue_start","cue_count","limits_digest"] if op=="append" else []))
        if (not re.fullmatch(r"[0-9]{1,2}",values["expected_version"])
                or not re.fullmatch(r"[a-f0-9]{64}",values["expected_sha256"])):
            invalid()
        version=int(values["expected_version"])
        if version>63:
            invalid()
        params={"expected_version":version,"expected_sha256":values["expected_sha256"],"consent":True}
        original=None
        page=0
        if op=="append":
            if (not re.fullmatch(r"[0-9]{1,2}",values["expected_timing_revision"]) or int(values["expected_timing_revision"])>63
                    or not re.fullmatch(r"[1-9][0-9]{0,3}",values["cue_start"])
                    or not re.fullmatch(r"[1-9]|[12][0-9]|3[0-2]",values["cue_count"])
                    or not re.fullmatch(r"[a-f0-9]{64}",values["limits_digest"])):
                invalid()
            start=int(values["cue_start"])-1
            count=int(values["cue_count"])
            if start>2016 or start%32:
                invalid()
            page=start//32
            params["expected_timing_revision"]=int(values["expected_timing_revision"])
            original=await caption_call(session,workspace,job,"read")
            selected=original["selected"]
            if (original["version"]!=version or original["head_sha256"]!=values["expected_sha256"] or not selected
                    or not selected["available"] or selected["revision"]!=original["head_revision"]
                    or selected["sha256"]!=original["head_sha256"]
                    or selected["timing_revision"]!=params["expected_timing_revision"]
                    or not hmac.compare_digest(caption_limits_digest(original),values["limits_digest"])):
                raise HTTPException(409,"Caption history changed. Reload the current head before saving.")
            shown=selected["cues"][start:start+32]
            if not shown or len(shown)!=count or shown[0]["ordinal"]!=start+1:
                raise HTTPException(409,"The reviewed caption page changed. Reload it before saving.")
            lines=values["caption_text"].replace("\r\n","\n").split("\n")
            if len(lines)!=count:
                raise HTTPException(400,"Keep exactly one caption line for each displayed cue.")
            try:
                changed=[CaptionEdit(ordinal=cue["ordinal"],text=line).model_dump() for cue,line in zip(shown,lines)]
            except ValidationError:
                raise HTTPException(400,"Each cue must be a printable line of at most 384 UTF-8 bytes without caption markup.") from None
            edits=[{"ordinal":cue["ordinal"],"text":cue["text"]} for cue in selected["cues"]]
            edits[start:start+count]=changed
            if sum(len(cue["text"].encode("utf-8")) for cue in edits)>original["limits"]["max_bytes"]:
                raise HTTPException(400,"The complete caption text exceeds this source's retained byte ceiling.")
            params.update(format=choice(values["format"],("srt","vtt")),language=values["language"].strip() or None,
                edits=edits)
        view=await caption_call(session,workspace,job,op,**params)
        unchanged_erase=op=="erase" and view["version"]==version and values["expected_sha256"]==view["generated_sha256"]
        if (view["version"]!=version+1 and not unchanged_erase) or (op=="erase" and (view["head_revision"]!=0 or view["head_sha256"]!=view["generated_sha256"])):
            bad_core()
        if original:
            selected=view["selected"]
            if (not selected or selected["origin"]!="user_edited" or selected["revision"]!=view["head_revision"]
                    or selected["timing_revision"]!=original["selected"]["timing_revision"]
                    or selected["generation"]!=original["selected"]["generation"]
                    or view["limits"]!=original["limits"] or selected["language"]!=params["language"]
                    or selected["mime"]!=("application/x-subrip" if params["format"]=="srt" else "text/vtt")
                    or view["generated_sha256"]!=original["generated_sha256"] or view["source_sha256"]!=original["source_sha256"]
                    or len(selected["cues"])!=len(original["selected"]["cues"])
                    or any((new["ordinal"],new["start_ms"],new["end_ms"],new["text"])!=
                        (old["ordinal"],old["start_ms"],old["end_ms"],edit["text"])
                        for new,old,edit in zip(selected["cues"],original["selected"]["cues"],params["edits"]))):
                bad_core()
        return caption_page(request,row,workspace,job,view,
            "Immutable user-edited revision saved. Authoritative history refreshed; other cue texts and every timestamp were preserved." if op=="append" else
            "All added generated tracks and text edits erased. The original retains its existing source-access and retention controls.",page=page)

    from web_caption_regeneration import install_caption_regeneration
    install_caption_regeneration(app,invoke=invoke,access=access,ui=ui,action=action,hidden=hidden,
        read_form=read_form,caption_page=caption_page)

    async def render_call(session, workspace, operation, **body):
        if not available() or not workflows_enabled():
            raise HTTPException(404,"Private rendering is disabled")
        result = rows(await invoke(session,"POST","/v1/workflows",{
            "operation":"media_render","workspace_id":workspace,"action":operation,**body},array=True),20)
        try:
            jobs=[RenderRow.model_validate(item) for item in result]
        except ValidationError:
            bad_core()
        if (len({job.id for job in jobs})!=len(jobs)
                or any(str(job.workspace_id)!=workspace or str(job.actor_id)!=str(session.user_id)
                       or (operation!="read" and job.artifact is not None) for job in jobs)):
            bad_core()
        if operation in ("submit","read") and (len(jobs)!=1 or str(jobs[0].id)!=body["id"]):
            bad_core()
        return jobs

    @app.get("/app/workspaces/{workspace_id}/media/renders")
    async def render_history(request: Request, workspace_id: UUID):
        session,row=await access(request,workspace_id)
        workspace=str(workspace_id)
        path=f"/app/workspaces/{workspace}/media/renders"
        if not available() or not workflows_enabled() or row["role"]=="viewer":
            raise HTTPException(404,"Private rendering unavailable")
        jobs=await render_call(session,workspace,"list")
        preset='{"kind":"graphic","palette":[[20,25,40],[240,170,60]],"shapes":[{"kind":"oval","x":24,"y":24,"w":80,"h":80,"color":1}]}'
        melody='{"kind":"melody","duration_ms":1000,"notes":[{"start_ms":0,"length_ms":450,"frequency_hz":440,"gain":600}]}'
        content=link(path.rsplit("/",1)[0],"Private files")+" · "+link(path,"Refresh renders")
        content+="<p>Local procedural graphics (128 × 128 BMP) and melodies (up to two seconds of PCM WAV). Designs and results expire after 24 hours. No hosted call.</p>"
        content+="<p>Melody example:</p><pre>"+e(melody)+"</pre>"
        content+=action(request,path+"/submit",hidden("id",str(uuid4()))+
            '<label>Reviewed design JSON<textarea name="design" rows="10" maxlength="8192" required>'+e(preset)+'</textarea></label>'+
            confirm("Authorize this exact design and retain the result privately for up to 24 hours"),"Submit render")
        for job in jobs:
            content+="<article><h2>"+e(job.state)+" · "+e(job.mime)+"</h2><p>"+e(str(job.id))+" · Expires "+e(str(job.expires_at))+"</p>"
            if job.state=="succeeded":
                content+=action(request,path+"/read",hidden("id",str(job.id)),"Download verified artifact")
            operation="erase" if job.state in TERMINAL else "cancel"
            content+=action(request,path+"/"+operation,hidden("id",str(job.id))+confirm(),
                "Erase design and artifact" if operation=="erase" else "Request cancellation")+"</article>"
        return ui(request,"Private background renders",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/renders/{operation}")
    async def render_action(request: Request, workspace_id: UUID, operation: str):
        session,row=await access(request,workspace_id)
        if not available() or not workflows_enabled() or row["role"]=="viewer":
            raise HTTPException(404,"Private rendering unavailable")
        operation=choice(operation,("submit","read","cancel","erase"))
        values=await read_form(request)
        if operation!="read" and values.pop("confirm",None)!="yes":
            invalid()
        exact(values,"id",*(["design"] if operation=="submit" else []))
        workspace=str(workspace_id)
        job_id=uid(values["id"])
        body={"id":job_id}
        if operation=="submit":
            try:
                body["design"]=parse_design(text(values["design"],8192)).model_dump(mode="json")
            except ValueError:
                invalid()
        if operation in ("submit","erase"):
            body["consent"]=True
        jobs=await render_call(session,workspace,operation,**body)
        if operation=="read":
            job=jobs[0]
            if job.state!="succeeded" or job.artifact is None:
                raise HTTPException(409,"Artifact not ready")
            return Response(bytes.fromhex(job.artifact["hex"]),media_type="application/octet-stream",headers={
                "X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
                "Content-Security-Policy":"default-src 'none'; sandbox",
                "Content-Disposition":'attachment; filename="'+str(job.id)+"."+TYPES[job.mime]+'"'})
        return redirect(f"/app/workspaces/{workspace}/media/renders")

    @app.get("/app/workspaces/{workspace_id}/media/speech")
    async def history(request: Request, workspace_id: UUID):
        session,row = await access(request,workspace_id)
        workspace = str(workspace_id)
        path = f"/app/workspaces/{workspace}/media"
        jobs = await call(session,workspace,"speech",action="list")
        content = link(path,"Private files")+" · "+link(path+"/speech","Refresh history")
        if not jobs:
            content += "<p>No retained transcripts.</p>"
        for job in jobs:
            content += "<article><h2>"+e(job["state"])+"</h2><p>"+e(job["path"].rsplit("/",1)[1])+" · Expires "+e(job["expires_at"])+"</p>"
            if job["state"]=="succeeded" and job.get("text"):
                content += "<pre>"+e(job["text"])+"</pre><p>Review for recognition errors.</p>"
            operation = "erase" if job["state"] in TERMINAL else "cancel"
            content += action(request,path+"/"+operation,hidden("id",job["id"])+confirm(),
                              "Erase transcript" if operation=="erase" else "Request cancellation")+"</article>"
        return ui(request,"Local speech recognition",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/media/upload")
    async def upload(request: Request, workspace_id: UUID):
        cookie = request.cookies.get(CSRF_COOKIE)
        token = request.headers.get("x-csrf-token")
        if (request.headers.get("origin")!=web_origin() or not valid_id(cookie)
                or not valid_id(token) or not hmac.compare_digest(cookie,token)):
            raise HTTPException(403,"Invalid upload origin or token")
        if not available():
            raise HTTPException(404,"Private media is disabled")
        session,row = await access(request,workspace_id)
        if row["role"]=="viewer":
            raise HTTPException(403,"Write access required")
        workspace = str(workspace_id)
        mime = choice(request.headers.get("content-type"),TYPES)
        encoded = text(request.headers.get("x-media-title",""),160)
        try:
            title = text(base64.b64decode(encoded,validate=True).decode("utf-8").strip(),120)
        except (UnicodeError, binascii.Error, ValueError):
            invalid()
        if not title.isprintable() or request.headers.get("x-private-copy")!="yes":
            invalid()
        if transfers.locked():
            raise HTTPException(429,"Transfer capacity reached")
        async with transfers, asyncio.timeout(55):
            data = await read_file(request)
            reserved = await call(session,workspace,"media_reserve",title=title,mime=mime)
            if len(reserved)!=1 or not reserved[0]["path"].endswith("."+TYPES[mime]):
                bad_core()
            path = reserved[0]["path"]
            await put_file(storage, session, path, mime, data)
        return Response(status_code=204, headers={"Cache-Control":"no-store"})

    @app.post("/app/workspaces/{workspace_id}/media/{operation}")
    async def file_action(request: Request, workspace_id: UUID, operation: str):
        session,_ = await access(request,workspace_id)
        workspace = str(workspace_id)
        path = f"/app/workspaces/{workspace}/media"
        values = await read_form(request)
        if operation!="download" and values.pop("confirm",None)!="yes":
            invalid()
        if operation in ("cancel","erase"):
            exact(values,"id")
            await call(session,workspace,"speech",action=operation,id=uid(values["id"]),consent=operation=="erase")
            return redirect(path+"/speech")
        choice(operation,("submit","download","delete"))
        exact(values,"name",*(["id"] if operation=="submit" else []))
        key = workspace+"/"+str(session.user_id)+"/"+values["name"]
        if not any(item["path"]==key for item in await call(session,workspace,"media_list")):
            raise HTTPException(404,"Private file not found")
        if operation=="submit":
            if not speech(workspace) or not key.endswith((".wav",".aiff",".mp3",".flac",".ogg",".m4a",".mp4",".mov",".webm",".mkv")):
                invalid()
            await call(session,workspace,"speech",action="submit",id=uid(values["id"]),path=key,consent=True)
            return redirect(path+"/speech")
        if operation=="delete":
            await remove_file(storage, session, key)
            return redirect(path)
        if transfers.locked():
            raise HTTPException(429,"Transfer capacity reached")
        async with transfers, asyncio.timeout(55):
            data = await get_file(storage, session, key)
            if not any(item["path"] == key for item in await call(session, workspace, "media_list")):
                raise HTTPException(404, "Private file not found")
        return Response(data,media_type="application/octet-stream",headers={
            "X-Content-Type-Options":"nosniff","Cache-Control":"private, no-store",
            "Content-Security-Policy":"default-src 'none'; sandbox",
            "Content-Disposition":'attachment; filename="thinkframe.'+key.rsplit(".",1)[1]+'"'})
