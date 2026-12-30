"""Authenticated views of the existing library. Imported templates are inert."""
import base64
import json
import re
from hashlib import sha256
from datetime import date
from uuid import UUID, uuid4

from fastapi import HTTPException, Request, Response
from pydantic import TypeAdapter, ValidationError
from project_dependency_contracts import BoardTask, DependencyReceipt

from web_ai import (area, bad_core, bound, choice, confirm, e, enabled, exact, input_box,
                    integer, invalid, link, listing, query, record, rows, select, text, uid)

DOCUMENT_FORMATS = ("docx", "pdf", "xlsx", "pptx")
KINDS = {"artifact":"Studio artifacts","agent":"Agent presets","workflow":"Workflow templates"}
STUDIOS = ("research","coding","data","documents","creative")
STATES = ("planned","active","done")
ACTION_PATHS = {"create_work_item_v1":"/thinkframe/work-items",
                "publish_review_notice_v1":"/thinkframe/review-notices"}


def delivery_path(effect):
    if effect is None:
        return "/thinkframe/artifacts"
    if effect not in ACTION_PATHS:
        bad_core()
    return ACTION_PATHS[effect]


def encode(value):
    return json.dumps(value,ensure_ascii=False,separators=(",",":"),allow_nan=False)


def decode(value):
    def distinct(pairs):
        if len(dict(pairs))!=len(pairs):
            invalid()
        return dict(pairs)
    try:
        result = json.loads(text(value,32000),object_pairs_hook=distinct)
        if not isinstance(result,dict):
            invalid()
        encode(result).encode()
        return result
    except (ValueError,RecursionError,UnicodeError):
        invalid()


def root(workspace):
    return f"/app/workspaces/{workspace}/library"


def template_dependencies(publication):
    content=publication.get("content",{})
    result='<h3>Declared template requirements</h3><p>Installation copies a definition. It does not establish worker readiness, source access or execution permission.</p>'
    if "plan" in content:
        result+='<table><thead><tr><th>Node</th><th>Tool</th><th>Input source</th><th>Condition</th></tr></thead><tbody>'
        for node in rows(content["plan"],8):
            source='Result of '+str(node["from_node"]) if node.get("from_node") else node.get("input","")
            condition=node.get("when")
            rule=(str(condition["node"])+'.'+str(condition["field"])+(' must be present' if condition.get("matches") is None else
                  ' equals '+encode(condition["matches"]))) if condition else 'No condition'
            result+='<tr><th>'+e(node["id"])+'</th><td>'+e(node["tool"])+'</td><td><pre>'+e(source)+'</pre></td><td>'+e(rule)+'</td></tr>'
        result+='</tbody></table>'
    elif "objective" in content:
        result+='<p>Objective: '+e(content["objective"])+'</p><p>Requested output ceiling '+e(content["max_output"])+' tokens. Execution requires a separately authorized registered local model.</p>'
        if content.get("policy"):
            result+='<p>Declared agent policy</p><pre>'+e(encode(content["policy"]))+'</pre>'
    return result


def install_library(app, *, invoke, access, ui, action, hidden, read_form, redirect, workflows_enabled):
    async def scope(request,workspace_id,kind):
        choice(kind,KINDS)
        session,row = await access(request,workspace_id)
        if row["role"]=="viewer":
            raise HTTPException(403,"Write access required")
        return session,row

    from web_marketplace import install_marketplace
    install_marketplace(app,scope=scope,invoke=invoke,ui=ui,action=action,hidden=hidden,read_form=read_form)

    async def versions(session,workspace,kind,operation,**params):
        result = rows(await invoke(session,"POST","/v1/library",{
            "workspace_id":workspace,"operation":operation,"kind":kind,**params},array=True),30)
        for item in result:
            bound(item,workspace,params.get("id"))
            uid(item.get("actor_id"),upstream=True)
            if (item.get("kind")!=kind or type(item.get("revision")) is not int
                    or not 1<=item["revision"]<=100 or not isinstance(item.get("content"),dict)
                    or (item.get("published") is not True if operation=="market" else
                        item["actor_id"]!=str(session.user_id))):
                bad_core()
        return result

    def editor(request,workspace,kind,*,item=None,copy=False,studio="documents",draft=""):
        item = item or {}
        path = root(workspace)+"/"+kind
        key = str(uuid4()) if copy else item.get("id",str(uuid4()))
        revision = 0 if copy else item.get("revision",0)
        fields = hidden("id",key)+hidden("revision",str(revision))
        fields += input_box("Project","project",item.get("project","Personal"),limit=80)
        fields += input_box("Title","title",item.get("title",""),limit=100)
        content = item.get("content",{})
        if kind=="artifact":
            fields += select("Studio","studio",STUDIOS,content.get("studio",studio))
            fields += area("Editable text","text",12000,content.get("text",draft))
        else:
            if not content:
                content = ({"objective":"","max_output":256,"policy":{"roles":["analyze","compose","outline","critique"],
                           "support_tokens":768,"parallelism":2}} if kind=="agent" else
                           {"plan":[{"id":"measure","tool":"text_stats","input":""}]})
            fields += area("Template JSON","content",32000,encode(content))
        return action(request,path+"/save",fields,"Save private revision" if revision else "Save private copy")

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/installations")
    async def installations(request:Request,workspace_id:UUID,kind:str):
        session,row=await scope(request,workspace_id,kind)
        choice(kind,("agent","workflow"))
        values=await read_form(request)
        workspace=str(workspace_id)
        path=root(workspace)+"/"+kind+"/installations"
        command={"operation":"installations","kind":kind,"workspace_id":workspace,
            "query":values.get("search",""),"action":choice(values.get("view"),("catalog","installed")),
            "offset":integer(values.get("offset","0"),0,30000)}
        if "change" in values:
            if values.get("confirm")!="yes" or values.get("actor_id")!=str(session.user_id):
                invalid()
            cmd=decode(values["change"])
            cmd["consent"]=True
            command["change"]=cmd
        result=record(await invoke(session,"POST","/v1/library",command))
        if (result.get("workspace_id"),result.get("actor_id"),result.get("kind"))!=(workspace,str(session.user_id),kind):
            bad_core()
        if result.get("review_before_install") is not True or result.get("execution_authorized") is not False:
            bad_core()
        events=rows(result.get("history"),50)
        changed=command.get("change")
        if changed:
            receipt=record(result.get("receipt"))
            expected_copy_revision=changed.get("copy_revision",-1)+(1 if changed.get("operation") in ("install","upgrade") else 0)
            if (result.get("command_id")!=changed.get("id") or type(result.get("reused")) is not bool or
                    (receipt.get("id"),receipt.get("action"),receipt.get("copy_id"),receipt.get("copy_revision"),receipt.get("publisher"),
                     receipt.get("source_id"),receipt.get("source_revision"),receipt.get("fingerprint"),receipt.get("review_digest"))!=
                    (changed.get("id"),changed.get("operation"),changed.get("copy_id"),expected_copy_revision,changed.get("publisher"),
                     changed.get("source_id"),changed.get("source_revision"),changed.get("fingerprint"),changed.get("review_digest"))):
                bad_core()
        fields=hidden("search",command["query"])+hidden("view",command["action"])
        content=market_search(request,path)+"<p>Private copies inherit no credentials, permissions or execution grants. Detach keeps all copies. Uninstall removes unchanged copies.</p>"
        if changed:
            content+='<p>Exact command '+e(changed['id'])+' confirmed in durable installation history. The refreshed catalog is authoritative.</p>'
        for item in rows(result["entries"],10):
            if item.get("grants_inherited") is not False or item.get("compatibility") not in ("requires_review","withdrawn","unsupported"):
                bad_core()
            pub=item.get("publication") or {}
            if pub and (pub.get("workspace_id")!=workspace or pub.get("kind")!=kind or pub.get("published") is not True):
                bad_core()
            content+="<details><summary>"+e(pub.get("title","Installation"))+" · "+e(item["compatibility"])+"</summary>"
            content+='<p>Installations require an exact schema, dependency and permission review. Current capability availability and execution authorization remain separate.</p>'
            if pub:
                content+=template_dependencies(pub)
            content+="<pre>"+e(json.dumps({k:v for k,v in item.items() if k!="actions"},indent=2))+"</pre>"
            for offer in rows(item["actions"],2):
                offer={**offer,"id":str(uuid4()),"copy_id":offer.get("copy_id") or str(uuid4())}
                content+='<p>Exact '+e(offer['operation'])+' decision for actor '+e(session.user_id)+' in workspace '+e(workspace)+'</p><pre>'+e(encode(offer))+'</pre>'
                exact_fields=fields+hidden("offset",str(command["offset"]))+hidden("change",encode(offer))+hidden("actor_id",str(session.user_id))
                if offer["operation"] in ("install","upgrade"):
                    content+=action(request,path+"/review",exact_fields,"Review compatibility and exact "+e(offer["operation"]))
                else:
                    content+=action(request,path,exact_fields+confirm("Approve this exact source fingerprint, publisher, copy identity and revision"),e(offer["operation"]))
            content+="</details>"
        for delta,title in ((-10,"Previous"),(10,"Next")):
            start=command["offset"]+delta
            if 0<=start<=30000 and (delta<0 or len(result["entries"])==10):
                content+=action(request,path,fields+hidden("offset",str(start)),title)
        content+="<details><summary>Most recent 50 installation decisions</summary><pre>"+e(json.dumps(events,indent=2))+"</pre></details>"
        return ui(request,"Template manager",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/installations/review")
    async def review_installation(request:Request,workspace_id:UUID,kind:str):
        session,row=await scope(request,workspace_id,kind)
        choice(kind,("agent","workflow"))
        values=await read_form(request)
        if values.get("actor_id")!=str(session.user_id):
            invalid()
        workspace=str(workspace_id)
        change=decode(values.get("change",""))
        operation=choice(change.get("operation"),("install","upgrade"))
        uid(change.get("id"))
        if set(change)!={"id","operation","copy_id","copy_revision","publisher","source_id","source_revision","fingerprint"}:
            invalid()
        request_body={"operation":"template_review","workspace_id":workspace,"kind":kind,"action":operation,
            **{key:change[key] for key in ("copy_id","copy_revision","publisher","source_id","source_revision","fingerprint")}}
        review=record(await invoke(session,"POST","/v1/library",request_body))
        if (review.get("schema")!="thinkframe.template-review.v1" or review.get("actor_id")!=str(session.user_id)
                or any(review.get(key)!=request_body[key] for key in request_body if key!="operation")
                or review.get("grants_inherited") is not False or review.get("execution_authorized") is not False
                or not isinstance(review.get("review_digest"),str) or not re.fullmatch(r"[a-f0-9]{64}",review["review_digest"])):
            bad_core()
        manifest=record(review.get("manifest"));policy=record(review.get("policy"))
        if (manifest.get("kind")!=kind or manifest.get("schema")!="thinkframe.template-manifest.v1"
                or manifest.get("execution_authorized") is not False or manifest.get("content_is_untrusted") is not True
                or policy.get("installation_copies_data_only") is not True):
            bad_core()
        change["review_digest"]=review["review_digest"]
        content='<p>Review the full template shown in the catalog together with this exact compatibility manifest. Installation copies a definition; worker readiness, measured prompts and invocation permissions are checked separately at execution.</p>'
        content+='<p>Actor '+e(session.user_id)+' · Workspace '+e(workspace)+'</p><pre>'+e(json.dumps(review,indent=2))+'</pre>'
        if manifest.get("declared_support_ceiling") is None:
            content+='<p>No specialist support ceiling is declared in this definition. Runtime execution requires a separate reviewed resource ceiling.</p>'
        content+='<h2>Exact command</h2><pre>'+e(encode(change))+'</pre>'
        fields=hidden("actor_id",str(session.user_id))+hidden("change",encode(change))
        fields+=hidden("view",choice(values.get("view"),("catalog","installed")))+hidden("search",text(values["search"],80) if values.get("search") else "")
        fields+=hidden("offset",str(integer(values.get("offset","0"),0,30000)))
        if manifest.get("supported") is True:
            content+=action(request,root(workspace)+"/"+kind+"/installations",fields+confirm("Approve this exact reviewed source, copy, listing and policy digest. No credentials, private context or execution grants transfer."),"Confirm "+operation)
        else:
            content+='<p>This definition is unsupported. No installation command was sent.</p>'
        return ui(request,"Review template installation",content,row=row)

    def market_search(request,path):
        fields=select("View","view",["catalog","installed"])+'<label>Title, project or copy ID<input name="search" maxlength="80"></label>'
        return action(request,path,fields,"Search templates and installations")

    @app.get("/app/workspaces/{workspace_id}/marketplace")
    async def marketplace_home(request:Request,workspace_id:UUID):
        session,row=await scope(request,workspace_id,"agent")
        workspace=str(workspace_id)
        content='<p>Workspace template definitions and installations are inert. Reading or saving them does not require an active inference or tool worker. Execution and schedules retain their separate availability and authorization checks.</p>'
        for kind,label in (("agent","Agent definitions"),("workflow","Workflow definitions")):
            path=root(workspace)+"/"+kind
            content+='<h2>'+label+'</h2>'+market_search(request,path+"/installations")
            content+=link(path,"Private editor and immutable versions")+" · "+link(path+"/governance","Publication, private sharing and governance")
        return ui(request,"Templates and marketplace",content,row=row)

    @app.get("/app/workspaces/{workspace_id}/library/{kind}")
    async def library(request:Request,workspace_id:UUID,kind:str,view:str="browse",item:UUID|None=None,offset:int=0):
        session,row = await scope(request,workspace_id,kind)
        choice(view,("browse","history","market"))
        maximum = 300 if view=="history" else 30000
        if offset<0 or offset>maximum or (item is not None)!=(view=="history") or (view=="market" and kind=="artifact"):
            invalid()
        workspace = str(workspace_id)
        path = root(workspace)+"/"+kind
        params = {"id":str(item)} if item else {}
        page = await versions(session,workspace,kind,view,offset=offset,**params)
        nav = [link(root(workspace)+"/"+key,label) for key,label in KINDS.items()]
        nav.append(link(root(workspace)+"/artifact/boards","Project boards"))
        if kind=="artifact" and delivery_enabled():
            nav.append(link(path+"/delivery","Artifact delivery approvals"))
        content = " · ".join(nav)+"<p>Saving and installing only copy data. Inspect the contents before running or sharing.</p>"
        if kind!="artifact":
            content += market_search(request,path+"/installations")
            content += link(query(path,view="market"),"Workspace marketplace")
            content += " · "+link(path+"/governance","Publication, private sharing and governance")
        if view=="browse":
            content += "<details><summary>Create or import</summary>"+editor(request,workspace,kind)+"</details>"
        else:
            content += "<h2>"+("Version history" if view=="history" else "Published templates")+"</h2>"
        if not page:
            content += "<p>No matching items.</p>"
        for asset in page:
            key = asset["id"]
            revision = str(asset["revision"])
            binding = hidden("id",key)+hidden("revision",revision)
            content += "<article><h2>"+e(asset["title"])+"</h2><p>"+e(asset["project"])+" · v"+revision+" · "+e(asset["created_at"])+"</p>"
            if view=="market":
                content += "<p>Publisher "+e(asset["actor_id"])+"</p>"
            content += "<pre>"+e(asset["content"]["text"] if kind=="artifact" else encode(asset["content"]))+"</pre>"
            content += "<details><summary>"+("Edit" if view=="browse" else "Save a detached private copy")+"</summary>"
            content += editor(request,workspace,kind,item=asset,copy=view!="browse")+"</details>"
            if view=="history" and kind=="artifact" and asset.get("restore"):
                review = record(asset["restore"])
                head = review.get("revision")
                if (type(head) is not int or not asset["revision"] < head < 100
                        or not re.fullmatch("[0-9a-f]{64}", str(review.get("digest")))):
                    bad_core()
                fields = (hidden("id",key)+hidden("revision",str(head))+hidden("digest",review["digest"])
                          +hidden("source_revision",revision)+hidden("actor_id",str(session.user_id))
                          +confirm("Keep all versions and restore the displayed project, title and text after v"+str(head)))
                content += action(request,path+"/restore_document",fields,"Restore v"+revision+" as v"+str(head+1))
            if view!="browse":
                content += "</article>"
                continue
            content += link(query(path,view="history",item=key),"Show all versions")
            content += action(request,path+"/export",binding,"Download text" if kind=="artifact" else "Download JSON")
            if kind=="artifact":
                content += "<p>PDF uses local fonts for multilingual text. Choose DOCX if a character is unavailable.</p>"
                content += action(request,path+"/export",binding+select("Document format","format",DOCUMENT_FORMATS),
                                  "Download saved version")
            if kind!="artifact":
                if asset.get("published"):
                    content += "<p>This revision is published.</p>"
                content += link(query(path+"/governance",publisher=asset["actor_id"],source=key),"Review publication, private sharing and withdrawal")
                if (kind=="workflow" and workflows_enabled()) or (kind=="agent" and enabled("THINKFRAME_LOCAL_INFERENCE_ENABLED") and enabled("THINKFRAME_LOCAL_DURABLE_ENABLED")):
                    content += action(request,path+"/run",binding+hidden("run",str(uuid4()))+
                        confirm("Queue this private version once. Local results are stored on the configured database."),"Queue run")
            else:
                if delivery_enabled():
                    content += " "+link(query(path+"/delivery",artifact=key,version=revision),"Review external delivery request")
                content += "<p>Artifact ID "+e(key)+"</p>"
                content += action(request,path+"/boards/share",binding+hidden("actor",str(session.user_id))+
                    input_box("Board ID","board",limit=36)+input_box("Current board revision","board_revision",kind="number",min_value=1,max_value=2147483647)
                    +confirm("Share this exact text revision with the board"),"Share revision")
            content += action(request,path+"/delete",binding+confirm("Delete all private versions and remove their shared links"),"Delete permanently")+"</article>"
        for delta,label in ((-30,"Previous page"),(30,"Next page")):
            if 0<=offset+delta<=maximum and (delta<0 or len(page)==30):
                content += " "+link(query(path,view=view,offset=offset+delta,**({"item":item} if item else {})),label)
        return ui(request,KINDS[kind],content,row=row)

    @app.post("/app/workspaces/{workspace_id}/library/{kind}/{operation}")
    async def change(request:Request,workspace_id:UUID,kind:str,operation:str):
        session,row = await scope(request,workspace_id,kind)
        workspace = str(workspace_id)
        choice(operation,("save","export","publish","withdraw","run","delete","restore_document"))
        values = await read_form(request,max_bytes=110000)
        identifier = uid(values.pop("id",None))
        revision = integer(values.pop("revision",""),0,100)
        target = {"id":identifier,"revision":revision}
        if operation=="restore_document":
            exact(values,"actor_id","digest","source_revision","confirm")
            if (kind!="artifact" or values["actor_id"]!=str(session.user_id) or values["confirm"]!="yes"
                    or not 2<=revision<100 or not re.fullmatch("[a-f0-9]{64}",values["digest"])):
                invalid()
            changed = await versions(session,workspace,kind,operation,**target,actor_id=str(session.user_id),
                                     source_revision=integer(values["source_revision"],1,revision-1),
                                     digest=values["digest"],confirmed=True)
            if len(changed)!=1 or changed[0]["revision"]!=revision+1 or changed[0].get("published") is not False:
                bad_core()
            return redirect(query(root(workspace)+"/"+kind,view="history",item=identifier))
        if operation=="export" and kind=="artifact" and "format" in values:
            exact(values,"format")
            suffix = choice(values["format"],DOCUMENT_FORMATS)
            command = {**target,"workspace_id":workspace,"kind":kind,"operation":"export_document","format":suffix}
            receipt = record(await invoke(session,"POST","/v1/library",command))
            if (receipt.get("actor_id") != str(session.user_id)
                    or any(receipt.get(key) != value for key,value in command.items())
                    or not isinstance(receipt.get("data"),str) or not 1 <= len(receipt["data"]) <= 524288):
                bad_core()
            try:
                payload = base64.b64decode(receipt["data"], validate=True)
            except ValueError:
                bad_core()
            if (not payload.startswith(b"%PDF-" if suffix=="pdf" else b"PK\x03\x04")
                    or sha256(payload).hexdigest() != receipt.get("sha256")):
                bad_core()
            return Response(payload,media_type="application/octet-stream",headers={
                "Cache-Control":"no-store","X-Content-Type-Options":"nosniff",
                "Content-Disposition":f'attachment; filename="thinkframe-v{revision}.{suffix}"'})
        if operation=="save":
            if kind=="artifact":
                exact(values,"title","project","studio","text")
                content = {"studio":choice(values["studio"],STUDIOS),"text":text(values["text"],32000)}
            else:
                exact(values,"title","project","content")
                content = decode(values["content"])
            if revision>=100:
                invalid()
            target.update(title=text(values["title"],400),project=text(values["project"],320),content=content)
        elif operation!="export" and values.pop("confirm",None)!="yes":
            invalid()
        if operation in ("export","run"):
            exact(values,*(["run"] if operation=="run" else []))
            history = await versions(session,workspace,kind,"history",id=identifier)
            if not history or history[0]["revision"]!=revision:
                raise HTTPException(409,"Version changed. Reload and review before continuing.")
            content = history[0]["content"]
            if operation=="export":
                plain = kind=="artifact"
                return Response(content["text"] if plain else encode(content),
                    media_type="text/plain" if plain else "application/json",
                    headers={"Content-Disposition":'attachment; filename="thinkframe.'+("txt" if plain else "json")+'"'})
            run = uid(values["run"])
            body = {"workspace_id":workspace,"operation":"submit","id":run}
            if kind=="workflow" and workflows_enabled():
                endpoint,destination,expected = "/v1/workflows","workflows","workflow_run"
                body["plan"] = content["plan"]
            elif kind=="agent" and enabled("THINKFRAME_LOCAL_INFERENCE_ENABLED") and enabled("THINKFRAME_LOCAL_DURABLE_ENABLED"):
                endpoint,destination,expected = "/v1/local/runs","local-runs","local_chat"
                body.update(mode="team",prompt=content["objective"],max_output=content["max_output"])
                if "policy" in content:
                    body["policy"]=content["policy"]
            else:
                invalid()
            result = bound(await invoke(session,"POST",endpoint,body),workspace,run)
            if result.get("kind")!=expected or result.get("resource_id")!=run or result.get("actor_id")!=str(session.user_id):
                bad_core()
            return redirect(f"/app/workspaces/{workspace}/{destination}/{run}")
        if operation!="save":
            exact(values)
        if operation=="publish" and row["role"] not in ("owner","admin"):
            raise HTTPException(403,"Workspace administrator required")
        changed = await versions(session,workspace,kind,operation,**target)
        if operation=="delete":
            if changed:
                bad_core()
        elif len(changed)!=1 or changed[0]["revision"]!=revision+int(operation=="save"):
            bad_core()
        return redirect(root(workspace)+"/"+kind)

    def dependency_snapshot(view,op,params):
        if view.get("dependency_limit") != 16 or view.get("execution_authorized") is not False:
            bad_core()
        try:
            tasks = TypeAdapter(list[BoardTask]).validate_python(rows(view.get("tasks",[]),100))
            task_ids = {task.id for task in tasks}
            if len(task_ids) != len(tasks):
                bad_core()
            for task in tasks:
                if (set(task.missing_dependencies) != set(task.dependencies)-task_ids
                        or not set(task.dependents) <= task_ids or not set(task.reopen_blocked_by) <= task_ids):
                    bad_core()
            if op == "set_dependencies":
                receipt = DependencyReceipt.model_validate(view.get("dependency_receipt"))
                expected = params["dependencies"]
                if (view.get("command_id") != params["command_id"] or type(view.get("reused")) is not bool
                        or (str(receipt.id),str(receipt.board),str(receipt.task),receipt.previous_revision,
                            [str(value) for value in receipt.dependencies]) !=
                           (params["command_id"],params["board"],params["item"],params["revision"],expected)
                        or view["boards"][0]["revision"] < receipt.revision):
                    bad_core()
                if not view["reused"]:
                    target = next((task for task in tasks if str(task.id)==params["item"]),None)
                    if (target is None or [str(value) for value in target.dependencies] != expected
                            or view["boards"][0]["revision"] != receipt.revision):
                        bad_core()
                view["dependency_receipt"] = receipt.model_dump(mode="json")
            elif any(view.get(key) is not None for key in ("command_id","dependency_receipt","reused")):
                bad_core()
            if "tasks" in view:
                view["tasks"] = [task.model_dump(mode="json",exclude_none=True) for task in tasks]
        except (ValidationError,KeyError,TypeError,ValueError):
            bad_core()
        return view

    async def board(session,workspace,op,**params):
        view = record(await invoke(session,"POST","/v1/library",{
            "workspace_id":workspace,"operation":"board","kind":"artifact","action":op,**params}))
        if view.get("actor_id")!=str(session.user_id) or view.get("workspace_id")!=workspace:
            bad_core()
        boards = rows(view.get("boards"),100)
        if op not in ("list","delete") and (len(boards)!=1 or boards[0].get("id")!=params["board"]
                or str(session.user_id) not in (view.get("members") or [])):
            bad_core()
        return dependency_snapshot(view,op,params)

    @app.get("/app/workspaces/{workspace_id}/library/artifact/boards")
    async def projects(request:Request,workspace_id:UUID,board_id:UUID|None=None):
        session,row = await scope(request,workspace_id,"artifact")
        workspace = str(workspace_id)
        path = root(workspace)+"/artifact/boards"
        content = link(root(workspace)+"/artifact","Private artifacts")
        if not board_id:
            view = await board(session,workspace,"list")
            content += listing([link(query(path,board_id=uid(b["id"],upstream=True)),b["name"]) for b in view["boards"]])
            content += action(request,path+"/create",hidden("board",str(uuid4()))+hidden("actor",str(session.user_id))+
                input_box("New board","title",limit=80),"Create project board")
            return ui(request,"Project boards",content,row=row)
        view = await board(session,workspace,"read",board=str(board_id))
        current = view["boards"][0]
        actor = str(session.user_id)
        owner = current["owner_id"]==actor
        members = [uid(member,upstream=True) for member in view["members"]]
        revision = str(current["revision"])
        control = hidden("board",str(board_id))+hidden("board_revision",revision)+hidden("actor",actor)
        def submit(op,fields,label):
            return action(request,path+"/"+op,control+fields,label)
        content += " · "+link(path,"All boards")+"<p>Board "+str(board_id)+" · revision "+e(revision)+"</p>"
        content += "<h2>Members</h2>"+listing([e(member)+(" · owner" if member==current["owner_id"] else "") for member in members])
        if owner:
            content += submit("rename",input_box("Name","title",current["name"],limit=80),"Rename")
            content += submit("add",input_box("Workspace member ID","person",limit=36)+confirm("Grant board access including shared artifacts"),"Add member")
            if len(members)>1:
                content += submit("remove",select("Member","person",[m for m in members if m!=actor])+
                    confirm("Remove this member, unlink their artifacts and take over their tasks"),"Remove member")
        content += "<h2>Tasks</h2>"
        content += submit("task",input_box("Task","title",limit=200)+select("Assigned to","person",members,actor)
                          +'<label>Optional due date<input type="date" name="due"></label>',"Assign task")
        tasks = rows(view.get("tasks"),100)
        by_id = {task["id"]:task for task in tasks}
        def task_label(identity):
            target = by_id.get(identity)
            return (target["title"]+" · "+target["state"]+" · "+identity) if target else "Unavailable task · "+identity
        for task in tasks:
            content += "<article><h3>"+e(task["title"])+"</h3><p>"+e(task["assigned"])+" · "+e(task["state"])+" · "+e(task.get("due","No due date"))+"</p>"
            content += "<p>Prerequisites: "+e(task["readiness"])+" · "+e(task.get("dependency_reason","All current prerequisites are complete").replace("_"," "))+"</p>"
            content += listing([e(task_label(identity))+(" · blocking this task" if identity in task["blocked_by"] else "") for identity in task["dependencies"]])
            if task["dependents"]:
                content += "<details><summary>Dependent tasks</summary>"+listing([e(task_label(identity)) for identity in task["dependents"]])+"</details>"
            if task["reopen_blocked_by"]:
                content += "<p>Reopening is blocked by active or completed descendant work.</p>"+listing([e(task_label(identity)) for identity in task["reopen_blocked_by"]])
            key = hidden("item",uid(task["id"],upstream=True))
            if task["can_edit_dependencies"]:
                content += "<details><summary>Edit exact prerequisites</summary><p>Task IDs available in this board:</p>"
                content += listing([e(task_label(other["id"])) for other in tasks if other["id"]!=task["id"]])
                fields = key+hidden("command_id",str(uuid4()))+'<label>Prerequisite task IDs, one per line; at most 16. Leave empty to remove all prerequisites.<textarea name="dependencies" maxlength="1024" rows="5">'+e("\n".join(task["dependencies"]))+'</textarea></label>'
                fields += confirm("Save exactly these prerequisites for this task at board revision "+revision+". This does not authorize AI execution.")
                content += submit("set_dependencies",fields,"Save reviewed prerequisites")+"</details>"
            if task["allowed_states"]:
                content += submit("move",key+select("Allowed next state","state",task["allowed_states"]),"Change state")
            if task["can_discard"]:
                content += submit("discard",key+confirm("Permanently remove this task"),"Discard")
            content += "</article>"
        content += "<h2>Shared revisions</h2><p>Use the board ID and revision above in your private library to share an artifact.</p>"
        for item in rows(view.get("artifacts"),20):
            bound(item,workspace)
            if item.get("actor_id") not in members or item.get("kind")!="artifact":
                bad_core()
            source = record(item.get("content"))
            key = hidden("item",item["id"])+hidden("person",item["actor_id"])
            content += "<article><h3>"+e(item["title"])+" · v"+e(item["revision"])+"</h3><p>"+e(item["actor_id"])+" · "+e(item["id"])+"</p><pre>"+e(source["text"])+"</pre>"
            if actor!=item["actor_id"]:
                content += submit("propose",key+hidden("version",str(item["revision"]))+area("Suggested revision","replacement",12000,source["text"])+
                                  confirm("Send this suggestion to the author"),"Suggest edit")
            if owner or actor==item["actor_id"]:
                content += submit("withdraw",key+confirm("Remove this board link"),"Withdraw")
            content += "</article>"
        content += "<h2>Suggestions</h2>"
        for edit in rows(view.get("edits"),12):
            key = hidden("item",uid(edit["id"],upstream=True))
            if actor not in (edit["author"],edit["proposer"]):
                bad_core()
            content += "<article><p>"+e(edit["artifact"])+" · v"+e(edit["version"])+" · from "+e(edit["proposer"])+"</p><pre>"+e(edit["replacement"])+"</pre>"
            if actor==edit["author"]:
                content += submit("accept",key+confirm("Create a new revision with this suggestion and share it on the board"),"Accept")
            content += submit("dismiss",key+confirm(),"Dismiss")+"</article>"
        if owner:
            content += submit("delete",confirm("Permanently delete the board, tasks, links and suggestions"),"Delete board")
        return ui(request,current["name"],content,row=row)

    @app.post("/app/workspaces/{workspace_id}/library/artifact/boards/{operation}")
    async def mutate_board(request:Request,workspace_id:UUID,operation:str):
        session,row = await scope(request,workspace_id,"artifact")
        workspace = str(workspace_id)
        path = root(workspace)+"/artifact/boards"
        fields = await read_form(request,max_bytes=110000)
        if uid(fields.pop("actor",None)) != str(session.user_id):
            raise HTTPException(403,"Project session changed; review this board again")
        command = {"board":uid(fields.pop("board",None))}
        if operation!="create":
            command["revision"]=integer(fields.pop("board_revision",""),1,2147483647)
        if operation in ("share","add","remove","delete","discard","withdraw","propose","accept","dismiss","set_dependencies"):
            if fields.pop("confirm",None)!="yes":
                invalid()
            command["consent"]=True
        if operation in ("create","rename","task"):
            command["title"] = text(fields.pop("title",None),800)
        if operation in ("add","remove","task","withdraw","propose"):
            command["person"] = uid(fields.pop("person",None))
        if operation in ("move","discard","withdraw","propose","accept","dismiss","set_dependencies"):
            command["item"] = uid(fields.pop("item",None))
        if operation=="set_dependencies":
            raw = fields.pop("dependencies","")
            if not isinstance(raw,str) or len(raw.encode("utf-8"))>1024:
                invalid()
            values = [uid(value.strip()) for value in raw.splitlines() if value.strip()]
            if len(values)>16 or len(set(values))!=len(values) or command["item"] in values:
                invalid()
            command["dependencies"] = sorted(values)
            command["command_id"] = uid(fields.pop("command_id",None))
        if operation=="task":
            due = fields.pop("due","")
            if due:
                try:
                    command["due"]=date.fromisoformat(due).isoformat()
                except ValueError:
                    invalid()
        if operation=="move":
            command["state"]=choice(fields.pop("state",None),STATES)
        if operation=="propose":
            command["version"]=integer(fields.pop("version",""),1,100)
            command["replacement"]=text(fields.pop("replacement",None),32000)
        if operation=="share":
            command["version"]=integer(fields.pop("revision",""),1,100)
            command["item"]=uid(fields.pop("id",None))
        choice(operation,("create","rename","task","add","remove","delete","discard","move","withdraw","propose","accept","dismiss","share","set_dependencies"))
        exact(fields)
        result = await board(session,workspace,operation,**command)
        if operation=="set_dependencies":
            receipt = result["dependency_receipt"]
            content = "<p>The exact prerequisite command is confirmed. The returned board snapshot is revision "+e(result["boards"][0]["revision"])+".</p>"
            content += "<p>Confirmed command "+e(receipt["id"])+" · Task "+e(receipt["task"])+" · Receipt revision "+e(receipt["revision"])+"</p>"
            content += listing([e(identity) for identity in receipt["dependencies"]]) if receipt["dependencies"] else "<p>No prerequisites.</p>"
            if result["reused"]:
                content += "<p>This is the retained receipt for the same exact command. The current board may have changed since that receipt.</p>"
            content += link(query(path,board_id=command["board"]),"Review current board")
            return ui(request,"Prerequisite change confirmed",content,row=row)
        return redirect(path if operation=="delete" else query(path,board_id=command["board"]))

    def delivery_enabled():
        return enabled("THINKFRAME_ARTIFACT_DELIVERY") and enabled("THINKFRAME_APPROVALS_ENABLED")

    async def delivery(session,workspace,op,**params):
        if not delivery_enabled():
            raise HTTPException(404,"Artifact delivery is disabled")
        result=record(await invoke(session,"POST","/v1/library",{
            "workspace_id":workspace,"operation":"delivery","kind":"artifact","action":op,**params}))
        entries=rows(result.get("entries"),50)
        if (result.get("actor_id")!=str(session.user_id) or result.get("workspace_id")!=workspace
                or type(result.get("admin")) is not bool or (op!="list" and len(entries)!=1)):
            bad_core()
        actions=result.get("enabled_actions") or []
        if not isinstance(actions,list) or len(actions)>2 or any(a not in ACTION_PATHS for a in actions):
            bad_core()
        for entry in entries:
            bound(entry,workspace,params.get("id"))
            delivery_path(entry.get("external_action"))
            if op in ("request","approve","reject","queue","revoke") and entry.get("external_action")!=params.get("external_action"):
                bad_core()
            if entry["author"]!=str(session.user_id) and not result["admin"]:
                bad_core()
            if not re.fullmatch(r"[a-z0-9.-]{1,253}",entry.get("host","")) or not re.fullmatch(
                    r"[0-9a-f]{64}",entry.get("digest","")):
                bad_core()
        if result.get("body") is not None and (op!="review" or
                sha256(result["body"].encode()).hexdigest()!=entries[0]["digest"]):
            bad_core()
        return result

    @app.get("/app/workspaces/{workspace_id}/library/artifact/delivery")
    async def inbox(request:Request,workspace_id:UUID,review:UUID|None=None,artifact:UUID|None=None,version:int=0):
        session,row=await scope(request,workspace_id,"artifact")
        workspace=str(workspace_id)
        path=root(workspace)+"/artifact/delivery"
        if (review and artifact) or (not artifact and version):
            invalid()
        data=await delivery(session,workspace,"review",id=str(review)) if review else await delivery(session,workspace,"list")
        content=link(root(workspace)+"/artifact","My artifacts")+" · "+link(path,"All requests")
        content+="<p>A different administrator must review the saved version before the author can authorize delivery. Revocation is possible until the worker claims it.</p>"
        if artifact:
            history=await versions(session,workspace,"artifact","history",id=str(artifact))
            if not history or history[0]["revision"]!=version:
                raise HTTPException(409,"Artifact changed. Review the latest revision.")
            host=data.get("destination")
            if not host:
                return ui(request,"Delivery","<p>No destination is enabled.</p>"+content,row=row)
            item=history[0]
            payload=encode(item["content"])
            content+="<h2>"+e(item["title"])+" · v"+str(version)+"</h2><pre>"+e(payload)+"</pre>"
            content+="<p>Configured host https://"+e(host)+". Select an action to review its fixed endpoint.</p>"
            fields=hidden("id",str(uuid4()))+hidden("artifact",str(artifact))+hidden("revision",str(version))
            fields+=hidden("host",host)+hidden("content",payload)
            fields+=select("External action","external_action",("deliver_artifact_v1",*(data.get("enabled_actions") or [])))
            content+="<p>Artifact delivery: /thinkframe/artifacts</p>" + "".join("<p>"+e(a)+" — "+e(ACTION_PATHS[a])+"</p>" for a in data.get("enabled_actions") or [])
            fields+='<label>Released local objective ID (required for additional actions)<input name="objective_id" maxlength="36"></label>'
            fields+='<label>Task ID (answer for final output)<input name="agent_id" value="answer" maxlength="24"></label>'
            fields+='<p>For objective-bound delivery, the saved text must match the retained output exactly.</p>'
            content+=action(request,path+"/request",fields+confirm("Show this exact version to administrators for delivery review"),"Request approval")
            return ui(request,"Request artifact review",content,row=row)
        if not data["entries"]:
            content+="<p>No retained requests.</p>"
        for item in data["entries"]:
            state=item["state"]
            mine=item["author"]==str(session.user_id)
            content+="<article><h2>"+e(state)+" · version "+e(item["revision"])+"</h2>"
            content+="<p>Artifact "+e(item["artifact"])+" · author "+e(item["author"])+" · expires "+e(item["expires_at"])+"</p>"
            content+="<p>Action "+e(item.get("external_action") or "deliver_artifact_v1")+" · https://"+e(item["host"])+e(delivery_path(item.get("external_action")))+"</p>"
            if item.get("objective_id"):
                content+="<p>Objective "+e(item["objective_id"])+" · task "+e(item["agent_id"])+"</p><p>Action binding "+e(item["binding_digest"])+"</p>"
            if item.get("receipt_outcome"):
                content+="<p>Authenticated receiver receipt: "+e(item["receipt_outcome"])+" · "+e(item["receipt_observed_at"])+". No replay authorized.</p>"
                if item.get("receipt_id") and item.get("receipt_digest"):
                    content+="<p>Receipt "+e(item["receipt_id"])+" · SHA-256 "+e(item["receipt_digest"])+"</p>"
            timeline=[f"{label} {item[key]}" for key,label in (("created_at","Created"),("decided_at","Decided"),("queued_at","Queued"),("sent_at","Sent"),("closed_at","Closed")) if item.get(key)]
            if timeline:
                content+="<p>"+e(" · ".join(timeline))+"</p>"
            if state=="accepted" and not item.get("receipt_outcome"):
                content+="<p>The endpoint returned HTTP success. Downstream processing is unconfirmed.</p>"
            if state=="unknown":
                content+="<p>Outcome unknown. The worker will not resend this delivery.</p>"
            if state in ("pending","approved","queued"):
                if not review:
                    content+=link(query(path,review=item["id"]),"Review payload and permissions")
                else:
                    fields=hidden("id",item["id"])+hidden("host",item["host"])+hidden("digest",item["digest"])
                    if item.get("binding_digest"):
                        fields+=hidden("binding_digest",item["binding_digest"])
                    if item.get("external_action"):
                        fields+=hidden("external_action",item["external_action"])
                    def decide(op,label):
                        return action(request,path+"/"+op,fields+confirm(label),label)
                    if data.get("body"):
                        content+="<pre>"+e(data["body"])+"</pre><p>SHA-256 "+e(item["digest"])+"</p>"
                        if not mine and data["admin"] and state=="pending":
                            content+=decide("approve","Approve this exact payload and destination")
                        if mine and state=="approved":
                            content+=decide("queue","Authorize one external delivery to this destination")
                    else:
                        content+="<p>The original payload is unavailable.</p>"
                    if not mine and data["admin"] and state=="pending":
                        content+=decide("reject","Reject delivery")
                    content+=decide("revoke","Revoke this request")
            content+="</article>"
        return ui(request,"Artifact delivery",content,row=row)

    @app.post("/app/workspaces/{workspace_id}/library/artifact/delivery/{operation}")
    async def delivery_action(request:Request,workspace_id:UUID,operation:str):
        session,_=await scope(request,workspace_id,"artifact")
        workspace=str(workspace_id)
        choice(operation,("request","approve","reject","queue","revoke"))
        fields=await read_form(request,max_bytes=110000)
        if fields.pop("confirm",None)!="yes":
            invalid()
        key=uid(fields.pop("id",None))
        params={"id":key,"host":text(fields.pop("host",None),253),"consent":True}
        effect=fields.pop("external_action",None)
        if effect is not None and effect!="deliver_artifact_v1":
            params["external_action"]=choice(effect,ACTION_PATHS)
        if operation=="request":
            objective=fields.pop("objective_id","").strip()
            if params.get("external_action") and not objective:
                invalid()
            agent=fields.pop("agent_id","").strip()
            if objective:
                if not re.fullmatch(r"[a-z][a-z0-9_-]{0,23}",agent): invalid()
                params.update(objective_id=uid(objective),agent_id=agent)
            exact(fields,"artifact","revision","content")
            params.update(artifact=uid(fields["artifact"]),revision=integer(fields["revision"],1,100),
                          content=decode(fields["content"]))
        else:
            binding=fields.pop("binding_digest",None)
            if binding is not None:
                if not re.fullmatch(r"[0-9a-f]{64}",binding): invalid()
                params["binding_digest"]=binding
            exact(fields,"digest")
            params["digest"]=text(fields["digest"],64)
        await delivery(session,workspace,operation,**params)
        return redirect(query(root(workspace)+"/artifact/delivery",review=key))

    return editor
