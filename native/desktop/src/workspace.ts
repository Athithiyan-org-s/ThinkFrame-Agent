import {conversationCopies} from "./conversation-copies";
import {personalProviders} from "./provider-preferences";
import {privateMedia} from "./private-media";
import {mediaRender} from "./media-render";
import {workflowHandoff} from "./workflow-handoff";
import {Channel,invoke} from "@tauri-apps/api/core";
import {workspaceEntitlements} from "./workspace-entitlements";
import {longformMedia} from "./longform-media";
import {streamingCaptionMedia} from "./streaming-caption-media";
import {videoIntervalMedia} from "./video-interval-media";
import {captionMedia} from "./caption-media";
import {workspaceMarketplace} from "./workspace-marketplace";
import {workspaceConnectors} from "./workspace-connectors";
import {workspaceTraining} from "./workspace-training";
import {workspaceResearch} from "./workspace-research";
import {workspaceBilling} from "./workspace-billing";
import {workspaceKnowledgeLifecycle} from "./workspace-knowledge-lifecycle";
import {workspaceAuditActivity} from "./workspace-audit-activity";
import {workspaceProjects} from "./workspace-projects";
import {workspaceData} from "./workspace-data";
import {workspaceDelivery} from "./workspace-delivery";
import {workspaceGeminiContext} from "./workspace-gemini-context";

type Row = Record<string,any>;
const byId=<T extends HTMLElement>(name:string)=>document.getElementById("desk-"+name) as T;
const controls=byId<HTMLFieldSetElement>("controls"),status=byId("status");
const space=byId<HTMLSelectElement>("space"),tab=byId<HTMLSelectElement>("tab");
const page=byId("page"),output=byId("result");
const uuid=()=>crypto.randomUUID();
let actor="",busy=false;

function text(parent:HTMLElement,value:string,tag="p"){
  const el=document.createElement(tag);el.textContent=value;parent.append(el);return el;
}
function sourceReferences(parent:HTMLElement,lines?:string[]){
  if(!lines?.length)return;
  const panel=document.createElement("details");
  text(panel,"Source references","summary");
  text(panel,lines[0]);
  const list=document.createElement("ul");
  for(const line of lines.slice(1))text(list,line,"li");
  panel.append(list);
  parent.append(panel);
}
function field(label:string,initial="",multi=false){
  const input=multi?document.createElement("textarea"):document.createElement("input");
  input.value=initial;input.autocomplete="off";input.spellcheck=false;
  text(page,label,"label").append(input);return input;
}
function select(label:string,values:string[]){
  const menu=document.createElement("select");
  for(const name of values)menu.add(new Option(name,name));
  text(page,label,"label").append(menu);return menu;
}
function details(parent:HTMLElement,label:string,value:unknown){
  const item=document.createElement("details");parent.append(item);
  text(item,label,"summary");text(item,JSON.stringify(value,null,2),"pre");
}
function card(title:string){
  const panel=document.createElement("article");output.append(panel);text(panel,title,"h3");return panel;
}
function download(node:HTMLElement,name:string,data:Blob){
  const a=document.createElement("a");a.download=name;a.href=URL.createObjectURL(data);
  node.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(a.href),30000);
}
async function action(fn:()=>Promise<void>){
  if(busy)return;
  busy=true;controls.disabled=true;status.textContent="Working…";
  try{
    await fn();
    if(status.textContent==="Working…")status.textContent="Updated";
  }catch{
    output.replaceChildren();
    status.textContent="Request unconfirmed. Check session and activity before repeating any action.";
  }finally{busy=false;controls.disabled=false;}
}
function button(node:HTMLElement,label:string,fn:()=>Promise<void>){
  const b=document.createElement("button");b.type="button";b.textContent=label;
  b.onclick=()=>void action(fn);node.append(b);
}
async function call(resource:string,payload:Row={}):Promise<any>{
  if(!actor || (!space.value && resource!=="workspaces" && resource!=="sessionSecurity"))throw Error();
  return invoke("desktop_request",{actor,resource,workspace:space.value||null,payload});
}
function show(data:any){
  output.replaceChildren();
  const items=Array.isArray(data)?data:[data];
  if(!items.length)text(output,"No retained items.");
  for(const row of items){
    const panel=card(String(row?.title??row?.name??row?.state??row?.operation??"Workspace record"));
    text(panel,JSON.stringify(row,null,2),"pre");
  }
  button(output,"Export displayed JSON",async()=>download(output,"thinkframe.json",new Blob([JSON.stringify(data,null,2)],{type:"application/json"})));
}
function command(label:string,endpoint:string,value:()=>Row){
  button(page,label,async()=>show(await call(endpoint,value())));
}
function runs(rows:Row[],resource:string,objective?:{id:string,version:number}){
  output.replaceChildren();
  if(!rows.length)text(output,"No retained runs.");
  for(const row of rows){
    const node=card(row.state+" · "+row.id);
    if(row.prompt)text(node,row.prompt);
    const answer=row.answer??row.result?.text;
    if(answer)text(node,answer,"pre");
    details(node,"Activity, evidence and usage",row);
    button(node,"Refresh run",async()=>{
      const workspace=space.value,owner=actor;
      const refreshed=await call(resource,{operation:"read",id:row.id});
      if(!node.isConnected||workspace!==space.value||owner!==actor)return;
      if(refreshed?.id!==row.id)throw Error();
      runs([refreshed],resource,objective);
    });
    if(resource==="gemini"){
      button(node,"Open hosted objective",()=>hosted(row.id));
      if(["succeeded","failed","cancelled"].includes(row.state) && row.answer_state!=="accounting_pending")editHosted(node,row);
    }
    if(["queued","running"].includes(row.state)||row.answer_state==="accounting_pending"){
      button(node,"Stream live activity",async()=>{void liveRun(resource,row.id);});
    }
    if(["queued","running"].includes(row.state)){
      button(node,"Cancel run",async()=>show(await call(resource,{operation:"cancel",id:row.id})));
    }
    if(resource==="local"){
      const budget=row.prompt_accounting;
      if(budget){
        if(!Array.isArray(budget.nodes)||budget.nodes.length>16||
           new Set(budget.nodes.map((item:Row)=>item.node)).size!==budget.nodes.length||
           budget.nodes.some((item:Row)=>item.run_id!==row.id||
             typeof item.node!=="string"||!/^[a-z][a-z0-9_-]{0,23}$/.test(item.node)||
             !["reserved","published","preflight","dispatched","uncertain","settled"].includes(item.state)||
             !Number.isInteger(item.input_tokens)||item.input_tokens<1||item.input_tokens>4096||
             !Number.isInteger(item.output_tokens)||item.output_tokens<1||item.output_tokens>512||
             (item.state==="settled" ? !Number.isInteger(item.actual_output_tokens)||
               item.actual_output_tokens<1||item.actual_output_tokens>item.output_tokens :
               item.actual_output_tokens!==null))||
           !["input","output"].every(kind=>{
             const cap=budget[kind+"_limit"], held=budget[kind+"_reserved"], left=budget[kind+"_remaining"];
             return [cap,held,left].every(n=>Number.isSafeInteger(n)&&n>=0)&&held+left===cap&&
               cap>=1&&cap<=(kind==="input"?65536:5120)&&
               budget.nodes.reduce((sum:number,item:Row)=>sum+item[kind+"_tokens"],0)<=held;
           }))throw Error("Invalid local token budget");
        text(node,`Shared tokens remaining · ${budget.input_remaining} input · ${budget.output_remaining} output`);
        if(budget.nodes.length){
          const used=budget.nodes.reduce((sum:number,item:Row)=>sum+(item.actual_output_tokens??0),0);
          const held=budget.nodes.reduce((sum:number,item:Row)=>sum+(item.state==="settled"?0:item.output_tokens),0);
          text(node,`This run · ${used} output tokens confirmed · ${held} reserved without a final count`);
          if(!["queued","running"].includes(row.state)&&
             budget.nodes.some((item:Row)=>["dispatched","uncertain"].includes(item.state)))text(node,"Some model calls have no confirmed usage. Review the steps before retrying.");
        }
        for(const item of budget.nodes){
          text(node,`${item.node} · ${item.state} · ${item.input_tokens} input reserved · ${item.output_tokens} output reserved`+
            (item.actual_output_tokens==null?"":` · ${item.actual_output_tokens} output used`)+
            (item.blocked_reason?" · "+item.blocked_reason:""));
        }
      }
      const workspace=space.value,owner=actor;
      const status=document.createElement("p");
      status.setAttribute("role","status");
      const current=()=>status.isConnected && workspace===space.value && owner===actor;
      button(node,"Check model handoff",async()=>{
        if(!current()||status.getAttribute("aria-busy")==="true")return;
        status.setAttribute("aria-busy","true");
        status.textContent="Checking model handoff…";
        try{
          const data=await call("modelHistory",{id:row.id});
          if(!current())return;
          if(data?.run_id!==row.id||typeof data.context_bound!=="boolean"||
             !Array.isArray(data.attempts)||data.attempts.length>3)throw Error();
          let previous=4;
          const lines=data.attempts.map((item:Row)=>{
            if(!Number.isInteger(item.attempt)||item.attempt<1||item.attempt>=previous||
               typeof item.expired!=="boolean"||(item.published!==null&&
               (typeof item.published!=="string"||!Number.isFinite(Date.parse(item.published)))))throw Error();
            previous=item.attempt;
            return "Attempt "+item.attempt+" · "+(item.published!==null?"selection published":
              item.expired?"lease expired without confirmation":"awaiting publication");
          });
          status.textContent=(lines.join(". ")||"No worker switch recorded")+". "+
            (data.context_bound?"Listener profile bound.":"No listener profile bound.");
        }catch{
          if(current())status.textContent="Model handoff history unavailable for this run.";
        }finally{
          status.removeAttribute("aria-busy");
        }
      });
      node.append(status);
    }
    if(resource==="local" && ["succeeded","failed","cancelled","reconciliation_required"].includes(row.state)){
      const workspace=space.value,owner=actor;
      const release=document.createElement("p");
      release.setAttribute("role","status");
      const current=()=>release.isConnected && workspace===space.value && owner===actor;
      button(node,"Check resource release",async()=>{
        if(!current()||release.getAttribute("aria-busy")==="true")return;
        release.setAttribute("aria-busy","true");
        release.textContent="Checking reservation history…";
        try{
          const records=await call("modelReleases",{id:row.id});
          if(!current())return;
          if(!Array.isArray(records)||records.length>32)throw Error();
          const lines=records.map(receipt=>{
            if(receipt?.job_id!==row.id||receipt.reservation_released!==true||
              (objective&&(receipt.objective_id!==objective.id||receipt.objective_version!==objective.version))||
              !Number.isSafeInteger(receipt.attempt)||receipt.attempt<1||receipt.attempt>5||
              !["cpu","cuda"].includes(receipt.device)||typeof receipt.release_reason!=="string"||
              typeof receipt.released_at!=="string"||!Number.isFinite(Date.parse(receipt.released_at)))throw Error();
            return "Attempt "+receipt.attempt+" · "+receipt.device.toUpperCase()+" reservation released "+
              new Date(receipt.released_at).toLocaleString()+" ("+receipt.release_reason.replaceAll("_"," ")+").";
          });
          release.textContent=lines.length?lines.join(" ")+" Physical memory reclamation is unverified.":
            "No reservation release has been recorded yet.";
        }catch{
          if(current())release.textContent="Could not retrieve release records. Check access and try again.";
        }finally{
          release.removeAttribute("aria-busy");
        }
      });
      node.append(release);
    }
    if(resource==="local" && row.grant && !row.tool_revoked_at){
      button(node,"Revoke tool grant",async()=>show(await call(resource,{operation:"revoke_tool",id:row.id,consent:true})));
    }
    for(const grant of row.node_tool_activity??[]){
      if(grant.state==="available")button(node,"Revoke "+grant.tool+" for "+grant.task_id,async()=>{
        show(await call("local",{operation:"revoke_node_tool",id:row.id,task_id:grant.task_id,consent:true}));
      });
    }
    if(answer)button(node,"Export answer",async()=>download(node,row.id+".txt",new Blob([answer],{type:"text/plain"})));
  }
}

function citationSearch(view:HTMLElement,result:Row,discover:(query:Row)=>Promise<Row>,
    attach:(parent:HTMLElement,choice:Row)=>void){
  const query=document.createElement("input"),collection=document.createElement("input");
  query.maxLength=256;collection.maxLength=80;
  const method=document.createElement("select"),matches=document.createElement("div");
  for(const mode of ["text","vector","hybrid"])method.add(new Option(mode,mode));
  text(view,"Find document evidence","label").append(query);
  text(view,"Collection (optional)","label").append(collection);
  text(view,"Search method","label").append(method);
  matches.setAttribute("aria-live","polite");
  let generation=0;
  const reset=()=>{generation++;matches.replaceChildren();};
  query.oninput=collection.oninput=method.onchange=reset;
  button(view,"Find exact citations",async()=>{
    reset();
    const tick=generation;
    if(!query.value.trim()){text(matches,"Enter a search query.");return;}
    if(method.value!=="text"&&!window.confirm("Embed this query locally for document search?"))return;
    const data=await discover({method:method.value,query:query.value.trim(),collection:collection.value.trim()||null,
      version:result.version,confirmed:true});
    if(tick!==generation||!matches.isConnected)return;
    const choices=data.reference_choices;
    if(data.version!==result.version||!Array.isArray(choices)||choices.length>6)throw Error();
    for(const choice of choices){
      const item=JSON.parse(choice.reference);
      if(item.kind!=="document"||!item.retrieval?.receipt_id||item.retrieval.objective_id!==result.id||
          item.retrieval.intake_version!==result.version)throw Error();
    }
    text(matches,choices.length?"Attach a chunk to save a new revision for review.":"No new matching citations.");
    for(const choice of choices)attach(matches,choice);
  });
  view.append(matches);
}

function objectiveIntake(){
  const root=document.createElement("details");page.append(root);
  text(root,"Plan an objective","summary");
  const instructions=document.createElement("textarea");instructions.maxLength=2400;
  text(root,"Objective instructions","label").append(instructions);
  const hosted=document.createElement("input");hosted.type="checkbox";
  text(root,"Consider strict-free Gemini for separate review","label").append(hosted);
  const missing=document.createElement("input");missing.maxLength=400;
  text(root,"Missing information to request, if known","label").append(missing);
  const id=document.createElement("input");id.maxLength=36;id.autocomplete="off";
  text(root,"Saved objective ID","label").append(id);
  const view=document.createElement("div");
  const workspace=space.value,owner=actor;
  const current=()=>root.isConnected&&workspace===space.value&&owner===actor;

  const workers=document.createElement("p");
  workers.setAttribute("role","status");
  button(root,"Check worker availability",async()=>{
    if(!current())return;
    workers.textContent="Checking worker hosts…";
    try{
      const snapshot=await call("workerAvailability");
      if(!current())return;
      if(snapshot.workspace_id!==workspace||snapshot.actor_id!==owner||
         typeof snapshot.summary!=="string"||!snapshot.summary.length||snapshot.summary.length>160)throw Error();
      workers.textContent=snapshot.summary;
    }catch{
      if(current())workers.textContent="Worker status unavailable. Try again.";
    }
  });
  root.append(workers);

  async function request(operation:string,extra:Row={},target=id.value.trim().toLowerCase()):Promise<Row>{
    if(!current()||!(/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(target)))throw Error();
    try{
      let result:Row;
      try{
        result=await call("objectives",{operation,id:target,...extra});
      }catch(error){
        if(error!=="OBJECTIVE_REVIEW_CONFLICT"||!["queue_tools","tool_permission","stop_tools","save_remaining","publish_tool_result","save_tool_result"].includes(operation)||
           !current()||id.value.trim().toLowerCase()!==target)throw error;
        const refreshed=await request("review_tools",{version:extra.version},target);
        if(refreshed.version!==extra.version||!refreshed.tool_review)throw Error();
        return {...refreshed,reviewConflict:true};
      }
      if(operation==="save_tool_result"){
        const targets=[...result.tool_review.results,result.tool_review.remaining?.report];
        const saved=targets.filter((item?:Row)=>item?.studio_copy?.saved===true);
        if(result.version!==extra.version||saved?.length!==1||saved[0].id!==extra.artifact_id||
           saved[0].studio_copy.digest!==extra.digest)throw Error();
      }
      const launch=operation==="launch_preview"||operation==="launch";
      if(!current()||result.id!==target||result.workspace_id!==workspace||result.actor_id!==owner||
          typeof result.execution_authorized!=="boolean"||(!launch&&result.execution_authorized)||
          (launch&&(result.proposal_id!==extra.proposal_id||result.digest!==extra.digest)))throw Error();
      return result;
    }catch(error){
      if(current())view.replaceChildren();
      throw error;
    }
  }
  async function refresh(reviewed?:Row){
    const result=await request("read");
    const history=await request("plans");
    if(!current()||id.value.trim().toLowerCase()!==result.id||history.id!==result.id)throw Error();
    view.replaceChildren();
    text(view,result.state.replaceAll("_"," ")+" · revision "+result.version);
    const fit=document.createElement("p");
    fit.setAttribute("role","status");
    const dispatch=document.createElement("div");
    view.append(fit,dispatch);
    const sameObjective=()=>current()&&fit.isConnected&&id.value.trim().toLowerCase()===result.id;
    if(result.release_notice)text(view,result.release_notice);
    if(result.release_notes?.length)text(view,"Save a note for review. You can attach it to an eligible local task before approving the exact prompt. Neither action starts work.");
    for(const note of result.release_notes??[]){
      if(note.answer){
        text(view,note.outcome+" · "+note.answer);
        if(note.selected)text(view,"Attached to the local prompt for "+note.anchor+".");
        if(note.editable)button(view,note.selected?"Remove from local prompt":"Attach to local prompt",async()=>{
          if(!sameObjective())return;
          await request("choose_release_note",{version:result.version,request_id:uuid(),anchor:note.anchor,
            released_digest:note.digest,replay_id:note.replay_id,choice_version:note.choice_version,
            selected:!note.selected,confirmed:true});
          await refresh();
        });
        continue;
      }
      const input=document.createElement("textarea");input.maxLength=400;
      text(view,note.outcome+" · 400 UTF-8 bytes maximum","label").append(input);
      button(view,"Save review note",async()=>{
        if(!sameObjective())return;
        if(!input.value.trim()||new TextEncoder().encode(input.value).length>400){
          status.textContent="Enter a note of up to 400 UTF-8 bytes.";return;
        }
        await request("clarify_released",{version:result.version,request_id:uuid(),anchor:note.anchor,
          released_digest:note.digest,answers:{[note.key]:input.value}});
        await refresh();
      });
    }
    if(["ready_for_planning","clarification_required"].includes(result.state)){
      const tools=document.createElement("div");
      view.append(tools);
      let generation=0;
      async function inspectRun(operation="review_tools",fields:Row={}){
        if(!sameObjective())return;
        const tick=++generation;
        const response=await request(operation,{version:result.version,...fields});
        if(tick!==generation||!sameObjective()||response.version!==result.version||!response.tool_review)return;
        renderRun(response.tool_review);
        if(response.reviewConflict)status.textContent="Action unconfirmed. Check the refreshed run, permissions and saved results before taking another action.";
      }
      function renderRun(review:Row){
        const tick=++generation;
        const wasOpen=tools.querySelector("details")?.open;
        tools.replaceChildren();
        if(review.live===true&&review.run_id){
          button(tools,"Pause sandbox updates",async()=>{
            generation++;
            renderRun({...review,live:false});
            button(tools,"Resume sandbox updates",()=>inspectRun());
          });
          async function poll(){
            if(!sameObjective()||generation!==tick)return;
            if(busy||!root.open||document.hidden){window.setTimeout(poll,5000);return;}
            try{
              const data=await call("objectives",{operation:"review_tools",id:result.id,version:result.version});
              if(!sameObjective()||generation!==tick)return;
              if(busy){window.setTimeout(poll,5000);return;}
              if(data.workspace_id!==workspace||data.actor_id!==owner||data.id!==result.id||data.version!==result.version||
                 data.execution_authorized!==false||data.tool_review?.run_id!==review.run_id||
                 typeof data.tool_review.live!=="boolean")throw Error();
              renderRun(data.tool_review);
            }catch{
              if(sameObjective()&&generation===tick)text(tools,"Showing last known state. Review the sandbox run to reconnect.");
            }
          }
          window.setTimeout(poll,5000);
        }
        text(tools,review.summary);
        if(review.queue_notice)text(tools,review.queue_notice);
        if(review.dispatch_notice)text(tools,review.dispatch_notice);
        if(review.activity){
          const activity=review.activity;
          text(tools,activity.summary);
          if(activity.impact?.length){
            text(tools,"Dependency impact","h4");
            for(const line of activity.impact)text(tools,line);
          }
          const log=document.createElement("details");
          tools.append(log);
          log.open=!!wasOpen;
          text(log,"Assignments and resource use","summary");
          text(log,"Plan "+activity.plan);
          text(log,activity.timing);
          text(log,activity.usage);
          if(activity.performance?.length){
            text(log,"Time and agent usage","h4");
            for(const line of activity.performance)text(log,line);
          }
          for(const step of activity.steps)text(log,step);
          text(log,"Queue history","h4");
          for(const event of activity.events)text(log,event);
        }
        for(const item of review.results??[]){
          const article=document.createElement("article");
          tools.append(article);
          text(article,item.title+" · "+item.status,"h4");
          text(article,item.answer,"pre");
          privateCopy(item,article);
          if(item.receipt)text(article,"Publication receipt "+item.receipt);
          else if(item.publishable===true)change("Publish this result in the workspace","publish_tool_result",
            {artifact_id:item.id,artifact_version:item.version,plan_id:item.plan,digest:item.digest},article);
        }
        for(const event of review.timeline??[])text(tools,event);
        text(tools,review.capacity);
        if(review.receipt)text(tools,review.receipt);
        if(review.blocker)text(tools,review.blocker);
        if(review.permission_review){
          text(tools,"Permissions by step","h4");
          for(const line of review.permission_review)text(tools,line);
        }else text(tools,"Unavailable optional work and its dependents may be skipped.");
        for(const step of review.steps)text(tools,step,"pre");
        function privateCopy(item:Row,article:HTMLElement){
          if(item.studio_notice)text(article,item.studio_notice);
          const copy=item.studio_copy;
          if(copy){
            text(article,copy.title+" · "+copy.bytes+" bytes");
            if(copy.saved===true)text(article,"Saved privately in Studio under Objectives.");
            else{
              text(article,"A private copy stays in Studio after the result expires.");
              change("Save private copy to Studio","save_tool_result",{artifact_id:item.id,digest:copy.digest},article);
            }
          }
        }
        function change(label:string,op:string,values:Row,parent:HTMLElement=tools){
          button(parent,label,async()=>{
            if(!sameObjective()||!window.confirm(label+"?"))return;
            tools.replaceChildren();
            await inspectRun(op,{confirmed:true,...values});
          });
        }
        for(const permission of review.permissions){
          text(tools,permission.label);
          if(permission.impact)text(tools,permission.impact);
          if(review.owner&&permission.digest)change((permission.active?"Revoke ":"Allow for one hour · ")+permission.name+
            " across this workspace","tool_permission",{capability:permission.name,enabled:!permission.active,digest:permission.digest});
        }
        if(review.original){
          const original=review.original;
          text(tools,"Original objective "+original.id);
          text(tools,original.overview,"pre");
          button(tools,"Open original objective",async()=>{
            if(!sameObjective())return;
            id.value=original.id;view.replaceChildren();await refresh();
          });
        }
        const offer=review.remaining;
        if(offer?.draft){
          text(tools,"Recovery draft "+offer.draft);
          if(typeof offer.overview==="string"){
            text(tools,offer.overview,"pre");
            if(offer.report)privateCopy(offer.report,tools);
          }
          button(tools,"Open recovery draft",async()=>{
            if(!sameObjective())return;
            id.value=offer.draft;view.replaceChildren();await refresh();
          });
        }else if(offer){
          text(tools,"Unsent work · completed outputs stay on the original objective","h4");
          if(offer.notice)text(tools,offer.notice);
          for(const step of offer.steps)text(tools,step,"pre");
          change("Save a separate draft without executing these steps","save_remaining",{plan_id:offer.plan,digest:offer.digest});
        }
        if(review.digest)change("Authorize one tool run for revision "+result.version,"queue_tools",{digest:review.digest});
        if(review.request_id)change("Cancel tool run for revision "+review.request_version,"stop_tools",
          {request_id:review.request_id,request_version:review.request_version});
      }
      button(view,"Review sandbox run",()=>inspectRun());
      const evidence=document.createElement("div");
      evidence.setAttribute("role","status");
      button(view,"Review recent results across plans",async()=>{
        if(!sameObjective())return;
        evidence.textContent="Checking saved results…";
        try{
          const data=await call("deliverables",{objective_id:result.id,version:result.version});
          if(!sameObjective())return;
          const scoped=(row:Row)=>row.workspace_id===workspace&&row.actor_id===owner&&row.objective_id===result.id;
          if(!scoped(data)||data.version!==result.version||typeof data.at_limit!=="boolean"||
            !Array.isArray(data.items)||data.items.length>50)throw Error();
          const lines=data.items.map((item:Row)=>{
            if(!scoped(item)||typeof item.title!=="string"||typeof item.plan_id!=="string"||
              !["draft","published"].includes(item.status))throw Error();
            let line=item.title+" · "+item.status+" · plan "+item.plan_id;
            const revision=item.objective_version, required=item.required_total, met=item.required_succeeded;
            if(revision!==undefined&&(!Number.isInteger(revision)||revision<1||revision>result.version))throw Error();
            line+=" · objective revision "+(revision??"unconfirmed");
            if([item.steps_total,item.steps_succeeded,item.steps_failed,item.steps_skipped,required,met].some(n=>n!==undefined)){
              if(!Number.isInteger(item.steps_total)||!Number.isInteger(item.steps_succeeded)||
                item.steps_succeeded<0||item.steps_succeeded>item.steps_total||item.steps_total<1||item.steps_total>50)throw Error();
              line+=" · "+item.steps_succeeded+" of "+item.steps_total+" linked steps succeeded";
              if(required!==undefined||met!==undefined){
                if(!revision||!Number.isInteger(required)||!Number.isInteger(met)||required<1||required>item.steps_total||
                  met<0||met>Math.min(required,item.steps_succeeded)||required-met>item.steps_total-item.steps_succeeded)throw Error();
                line+=" · "+met+" of "+required+" required steps succeeded";
              }
              if(item.steps_failed!==undefined||item.steps_skipped!==undefined){
                if(!Number.isInteger(item.steps_failed)||!Number.isInteger(item.steps_skipped)||
                  item.steps_failed<0||item.steps_skipped<0||
                  item.steps_succeeded+item.steps_failed+item.steps_skipped!==item.steps_total)throw Error();
                line+=" · "+item.steps_failed+" failed · "+item.steps_skipped+" skipped";
              }
            }
            if(item.status==="published"){
              if(!/^[a-f0-9]{64}$/.test(item.publication_receipt_digest))throw Error();
              line+=" · receipt "+item.publication_receipt_digest;
            }
            return line;
          });
          evidence.replaceChildren();
          if(data.run_summary!=null){
            if(typeof data.run_summary!=="string"||!data.run_summary||data.run_summary.length>128)throw Error();
            text(evidence,data.run_summary);
          }
          if(data.at_limit)text(evidence,"Only the latest 50 records were checked.");
          if(!lines.length)text(evidence,"No recent results to display.");
          for(const line of lines)text(evidence,line).style.overflowWrap="anywhere";
        }catch{
          if(sameObjective())evidence.textContent="Results unavailable. Refresh the saved objective.";
        }
      });
      view.append(evidence);
    }
    let review=0;
    async function watchSwitch(transition_id:string,version:number){
      const observing=()=>sameObjective()&&review===version;
      const deadline=performance.now()+240000;
      const messages:Record<string,string>={
        requested:"Waiting for the model supervisor…",
        draining:"Waiting for active requests to finish…",
        loading:"Loading the recommended model…",
        ready:"Model ready. Check local model fit again before continuing.",
        restored:"Switch failed. The previous model was restored.",
        superseded:"Selection or objective changed. Check local model fit again.",
        failed:"Switch failed. Check local model fit before retrying."
      };
      fit.textContent=messages.requested;
      const cancellation=document.createElement("div");
      dispatch.append(cancellation);
      const pending=()=>observing()&&cancellation.isConnected&&performance.now()<deadline;
      function offerCancellation(){
        cancellation.replaceChildren();
        button(cancellation,"Cancel model switch",async()=>{
          if(!pending())return;
          cancellation.replaceChildren();
          text(cancellation,"Request the previous model again? Only the owner of an unshared pending switch can cancel it. Restoration may take time.");
          button(cancellation,"Confirm cancellation",async()=>{
            if(!pending())return;
            const cancelling=++review;
            cancellation.remove();
            fit.textContent="Requesting cancellation…";
            try{
              const {state}=await call("objectiveModelCancel",{objective_id:result.id,transition_id,cancel:true});
              if(!sameObjective()||review!==cancelling)return;
              if(state==="superseded")fit.textContent=messages.superseded;
              else if(state==="cancellation_requested"){
                fit.textContent="Cancellation requested. Check local model fit to confirm which model is ready.";
              }else throw Error();
            }catch{
              if(sameObjective()&&review===cancelling)
                fit.textContent="Cancellation unconfirmed. The switch may be shared or complete. Check local model fit.";
            }
          });
          button(cancellation,"Continue switching",async()=>{if(pending())offerCancellation();});
        });
      }
      offerCancellation();
      try{
        while(observing()){
          await new Promise(resolve=>window.setTimeout(resolve,2500));
          if(!observing())return;
          if(performance.now()>=deadline){
            fit.textContent="Progress monitoring timed out. The switch may continue. Check local model fit again.";
            return;
          }
          try{
            const {state}=await call("objectiveModelTransition",{objective_id:result.id,transition_id});
            if(!observing())return;
            if(typeof state!=="string"||!Object.hasOwn(messages,state))throw Error();
            if(fit.textContent!==messages[state])fit.textContent=messages[state];
            if(!["requested","draining","loading"].includes(state))return;
          }catch{
            if(observing())fit.textContent="Switch progress unavailable. Check local model fit before retrying.";
            return;
          }
        }
      }finally{
        cancellation.remove();
      }
    }
    button(view,"Check local model fit",async()=>{
      if(!sameObjective()||fit.getAttribute("aria-busy")==="true")return;
      review++;
      fit.setAttribute("aria-busy","true");
      dispatch.replaceChildren();
      fit.textContent="Checking the local listener…";
      try{
        const route=await call("objectiveModelFit",{objective_id:result.id});
        if(!sameObjective())return;
        const {engine,device,input_tokens,output_reserved,context_limit,capacity_reserved}=route;
        if(!["transformers","llama.cpp"].includes(engine)||!["cpu","cuda"].includes(device)
          || capacity_reserved!==false||![input_tokens,output_reserved,context_limit].every(n=>Number.isSafeInteger(n)&&n>0)
          || input_tokens+output_reserved>context_limit)throw Error();
        const {active_model,active_revision,suggested_model,transition_token}=route;
        const modelName=(value:unknown):value is string=>typeof value==="string"&&/^[A-Za-z0-9][A-Za-z0-9._ /-]{0,95}$/.test(value);
        if(!modelName(active_model)||typeof active_revision!=="string"||!/^[a-zA-Z0-9._-]{1,80}$/.test(active_revision))throw Error();
        const loaded=active_model+" ("+active_revision+")";
        fit.textContent="Loaded model "+loaded+" · "+engine+" · "+device.toUpperCase()+" · "+input_tokens+" input + "+output_reserved+
          " output tokens within a "+context_limit+" token context. No capacity reserved.";
        const {dispatch_allowed,objective_version,route_token}=route;
        if(route.plan_required===true)fit.textContent+=" This estimate covers instructions only. Prepare a plan for sources and specialist budgets.";
        if((dispatch_allowed!==true&&route.plan_required!==true)||objective_version!==result.version||
           !Number.isSafeInteger(objective_version)||objective_version<1||
           typeof route_token!=="string"||!/^[a-f0-9]{64}$/i.test(route_token))return;
        if(modelName(suggested_model)&&typeof transition_token==="string"&&/^[a-f0-9]{64}$/.test(transition_token)){
          button(dispatch,"Review switch to "+suggested_model,async()=>{
            if(!sameObjective())return;
            dispatch.replaceChildren();
            text(dispatch,"Switch the shared listener from "+loaded+" to "+suggested_model+"? Active requests will drain. Queued jobs pinned to the previous model may be interrupted. This will not run the objective.");
            button(dispatch,"Confirm shared model switch",async()=>{
              if(!sameObjective())return;
              dispatch.replaceChildren();
              fit.textContent="Requesting "+suggested_model+"…";
              try{
                const receipt=await call("objectiveModelPrepare",{objective_id:result.id,objective_version,
                  route_token:transition_token,confirmed:true});
                if(receipt?.state!=="requested"||typeof receipt.transition_id!=="string"||
                   !/^[a-f0-9]{64}$/.test(receipt.transition_id))throw Error();
                if(sameObjective())void watchSwitch(receipt.transition_id,review);
              }catch{
                if(sameObjective())fit.textContent="Switch unconfirmed. Check local model fit before retrying.";
              }
            });
            button(dispatch,"Keep current model",async()=>{
              dispatch.replaceChildren();
              fit.textContent="No switch requested. Check local model fit again to review options.";
            });
          });
        }
        if(dispatch_allowed!==true||route.plan_required===true)return;
        button(dispatch,"Run objective locally",async()=>{
          if(!sameObjective()||!window.confirm("Run revision "+objective_version+" with "+loaded+" via "+engine+
             " on "+device.toUpperCase()+" and save its result?"))return;
          dispatch.replaceChildren();
          fit.textContent="Submitting local run…";
          try{
            const run=await call("objectiveModelDispatch",{objective_id:result.id,objective_version,
              route_token,confirmed:true});
            if(!sameObjective())return;
            if(typeof run.id!=="string"||!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(run.id)
                ||typeof run.state!=="string")throw Error();
            fit.textContent="Submitted local run "+run.id+".";
            runs([run],"local",{id:result.id,version:objective_version});
          }catch{
            if(sameObjective())fit.textContent="Submission unconfirmed. Check recent local runs before retrying.";
          }
        });
      }catch{
        if(sameObjective())fit.textContent="Model fit unavailable. Check listener availability and access.";
      }finally{
        fit.removeAttribute("aria-busy");
      }
    });
    if(result.execution)text(view,"Objective job "+result.execution.id+" · "+result.execution.state.replaceAll("_"," ")+
      (result.execution.cancellation_requested?" · cancellation requested":""));
    if(result.execution?.state==="succeeded"){
      if(result.synthesis_notice){
        text(view,result.synthesis_notice);
        if(result.synthesis_output){
          text(view,result.synthesis_output,"pre");
          sourceReferences(view,result.citation_review);
        }
      }
      if(result.sandbox_output){
        text(view,"Sandbox result","h4");
        text(view,result.sandbox_output,"pre");
      }else if(result.sandbox_notice)text(view,result.sandbox_notice);
      if(result.studio_notice)text(view,result.studio_notice);
      if(result.reference_copy_notice)text(view,result.reference_copy_notice);
      for(const [key,operation,label] of [
        ["studio_copy","save_answer","Save private copy to Studio"],
        ["reference_copy","save_referenced_answer","Save private copy with source references"]
      ]){
        const copy=result[key];
        if(!copy)continue;
        text(view,copy.title+" · "+copy.bytes+" bytes");
        if(copy.saved===true){
          text(view,"Saved privately in Studio under Objectives.");
          continue;
        }
        const controls=document.createElement("div");
        view.append(controls);
        text(controls,"The private copy stays in Studio after this result expires.");
        button(controls,label,async()=>{
          if(!sameObjective())return;
          const saved=await request(operation,{version:result.version,actor_id:owner,digest:copy.digest,confirmed:true},result.id);
          if(!sameObjective())return;
          if(saved.version!==result.version||saved[key]?.saved!==true||
             saved[key].digest!==copy.digest||saved[key].id!==copy.id)throw Error();
          controls.setAttribute("role","status");
          controls.textContent="Saved privately in Studio under Objectives.";
        });
      }
    }
    if(result.execution?.graph_revision)text(view,"Graph revision "+result.execution.graph_revision+" · active jobs "+result.execution.graph_active+(result.execution.graph_open?" · open":" · closed"));
    if(result.answer_history_notice)text(view,result.answer_history_notice);
    if(result.answer_history?.length){
      const history=document.createElement("details");view.append(history);
      text(history,"Saved clarification answers","summary");
      for(const item of result.answer_history){
        text(history,"Revision "+item.version+" · "+(item.active?"In use":"Earlier answer"));
        text(history,item.question);text(history,item.answer,"pre");
      }
    }
    for(const prior of result.intake_history??[])details(view,"Earlier revision "+prior.previous_version,prior.intake??{state:"unavailable"});
    const answersInProgress:HTMLInputElement[]=[];
    let unsavedContract=()=>false;
    if(result.intake)text(view,result.intake.instructions);
    if(result.intake&&["ready_for_planning","clarification_required"].includes(result.state)){
      const review=result.evidence_review;
      if(review){
        text(view,"Assign each original source to a required local output. Other steps can use released results. Saving creates a revision without running it. Review any prior clarification answers again.");
        const menus=review.sources.map((source:Row)=>{
          const menu=document.createElement("select");
          menu.add(new Option("Choose a required output",""));
          for(const target of review.targets)menu.add(new Option(target.label,target.id));
          menu.value=source.selected;
          text(view,source.label,"label").append(menu);
          return menu;
        });
        button(view,"Save evidence assignments",async()=>{
          if(!sameObjective())return;
          const assignments=menus.map((menu:HTMLSelectElement)=>menu.value);
          if(assignments.includes("")){status.textContent="Choose an output for every source.";return;}
          if(assignments.every((value:string,i:number)=>value===review.sources[i].selected))return;
          await request("revise",{version:result.version,request_id:uuid(),intake:result.intake,source_assignments:assignments});
          await refresh();
        });
      }
      if(result.shortlist_notice)text(view,result.shortlist_notice);
      if(result.shortlist_options?.length)text(view,"Shortlists apply to this version. Attaching creates a revision and requires fresh clarification answers.");
      for(const item of result.shortlist_options??[]){
        button(view,item.label,async()=>{
          if(!sameObjective())return;
          const scope={version:result.version,request_id:uuid(),anchor_turn_id:item.anchor,candidate_turn_id:item.turn};
          if(item.selection)await request("invalidate_candidate",{...scope,candidate_id:item.selection,reason:"Removed from shortlist"});
          else await request("clarify_candidate",{...scope,candidate_text_digest:item.digest,selection_reason:"Shortlisted for review"});
          await refresh();
        });
      }
      const summary=result.summary_revision;
      if(summary){
        text(view,"Reduce oversized model inputs","h4");
        text(view,summary.description);
        button(view,"Save revised draft for review",async()=>{
          if(!sameObjective())return;
          if(unsavedContract()){status.textContent="Save or discard the edited objective first.";return;}
          await request("revise",{version:result.version,request_id:uuid(),intake:JSON.parse(summary.contract)});
          await refresh();
        });
      }
      if(result.shortlist_revision)button(view,"Attach shortlisted answers as a new revision",async()=>{
        if(!sameObjective())return;
        await request("revise",{version:result.version,request_id:uuid(),intake:JSON.parse(result.shortlist_revision)});
        await refresh();
      });
      if(result.reference_notice)text(view,result.reference_notice);
      const attach=(parent:HTMLElement,choice:Row)=>{
        button(parent,choice.label,async()=>{
          if(!sameObjective()||!parent.isConnected)return;
          if(unsavedContract()||answersInProgress.some(input=>input.value)){
            status.textContent="Save or discard edited answers and contract changes first.";return;
          }
          const sources=[...(result.intake.sources??[]),JSON.parse(choice.reference)];
          await request("revise",{version:result.version,request_id:uuid(),intake:{...result.intake,sources}});
          await refresh();
        });
      };
      citationSearch(view,result,async discovery=>{
        if(!sameObjective())throw Error();
        return request("source_options",{discovery},result.id);
      },attach);
      for(const choice of result.reference_choices??[])attach(view,choice);
      if(result.state==="ready_for_planning"&&result.can_interpret&&result.can_continue_interpretation)
        button(view,"Prepare interpretation and reviewed follow-up",async()=>{
          if(id.value!==result.id)return;
          await request("revise",{version:result.version,request_id:uuid(),
            intake:{...result.intake,interpretation_only:true,continue_after_interpretation:true}});
          await refresh();
        });
      const editor=document.createElement("textarea");editor.value=JSON.stringify(result.intake,null,2);
      unsavedContract=()=>editor.value!==JSON.stringify(result.intake,null,2);
      text(view,"Edit objective contract including sources and deliverables","label").append(editor);
      button(view,"Save new revision",async()=>{
        if(id.value!==result.id||!window.confirm("Replace this revision and require fresh review?"))return;
        await request("revise",{version:result.version,request_id:uuid(),intake:JSON.parse(editor.value)});
        await refresh();
      });
    }
    for(const deliverable of result.assessment?.deliverables??[])
      text(view,deliverable.clause+" · "+deliverable.intent.replaceAll("_"," "));
    for(const missingInput of result.intake?.missing_inputs??[]){
      const answer=result.answers?.[missingInput.id];
      if(answer){text(view,missingInput.question+" · "+answer);continue;}
      if(result.state!=="clarification_required")continue;
      if(["source_evidence","objective_conflict"].includes(missingInput.id)){text(view,missingInput.question);continue;}
      const input=document.createElement("input");input.maxLength=400;
      answersInProgress.push(input);
      text(view,missingInput.question,"label").append(input);
      const previous=result.previous_answers?.[missingInput.id];
      if(previous){
        const review=document.createElement("button");
        review.type="button";review.textContent="Review answer from version "+previous.version;
        review.onclick=()=>{
          if(!sameObjective()||input.value)return;
          input.value=previous.answer;review.disabled=true;input.focus();
        };
        input.oninput=()=>{review.disabled=!!input.value;};
        view.append(review);
      }
      button(view,"Save clarification",async()=>{
        if(id.value!==result.id||!input.value.trim())throw Error();
        await request("clarify",{request_id:uuid(),version:result.version,answers:{[missingInput.id]:input.value}});
        await refresh();
      });
    }
    if(result.state==="ready_for_planning")button(view,"Propose plan",async()=>{
      if(id.value!==result.id)throw Error();
      await request("propose",{version:result.version,proposal_id:uuid()});await refresh();
    });
    if(["ready_for_planning","clarification_required"].includes(result.state)||
       (result.state==="admitted"&&(result.execution?.graph_open||["queued","running"].includes(result.execution?.state))))button(view,"Cancel objective",async()=>{
      if(id.value===result.id&&window.confirm("Cancel this saved objective?")){
        await request("cancel");await refresh();
      }
    });
    for(const evaluation of history.evaluations??[]){
      if(evaluation.state==="completed")continue;
      text(view,"Planning evaluation · "+evaluation.state.replaceAll("_"," "));
      if(evaluation.retryable&&evaluation.intake_version===result.version&&result.state==="ready_for_planning")button(view,"Resume planning evaluation",async()=>{
        if(id.value!==result.id)throw Error();
        await request("propose",{version:evaluation.intake_version,proposal_id:evaluation.proposal_id});
        await refresh();
      });
    }
    for(const proposal of history.proposals){
      if(proposal.state==="accepted"&&proposal.intake_version===result.version&&proposal.evidence_summary){
        text(view,"Plan "+proposal.revision+" · "+proposal.evidence_summary);
      }
      details(view,"Plan "+proposal.revision+" · "+proposal.state.replaceAll("_"," "),{
        review:proposal.review_notes, strategy:proposal.plan?.strategy,operations:proposal.plan?.route_graph,requirements:proposal.plan?.requirements,tasks:proposal.plan?.tasks,
        routes:proposal.plan?.routes,capabilities:proposal.plan?.capabilities,blockers:proposal.plan?.blockers,
      });
      const currentPlan=proposal.intake_version===result.version&&result.state==="ready_for_planning";
      const eligible=Array.isArray(proposal.plan?.blockers)&&proposal.plan.blockers.length===0;
      if(proposal.compaction_action&&proposal.state==="awaiting_review"&&currentPlan)
        button(view,proposal.compaction_action,async()=>{
          if(!sameObjective())return;
          if(unsavedContract()){status.textContent="Save or discard the edited objective first.";return;}
          if(!window.confirm("Save this evidence change as a new revision and review clarification answers again?"))return;
          await request("apply_compaction",{version:result.version,request_id:uuid(),proposal_id:proposal.id,
            digest:proposal.digest,confirmed:true});
          await refresh();
        });
      if(proposal.state==="accepted"&&eligible&&proposal.intake_version===result.version){
        const scope={proposal_id:proposal.id,digest:proposal.digest,
          seconds:proposal.plan.deterministic?300:proposal.plan.strategy==="direct"?60:180};
        if(currentPlan)button(view,"Review exact execution",async()=>{
          if(!sameObjective())return;
          const preview=await request("launch_preview",scope);
          if(sameObjective())await refresh(preview);
        });
        if(reviewed&&reviewed.id===result.id&&reviewed.proposal_id===proposal.id&&reviewed.digest===proposal.digest){
          if(reviewed.job){text(view,"Objective job "+reviewed.job.id+" · "+reviewed.job.state);continue;}
          if(!currentPlan||reviewed.seconds!==scope.seconds)continue;
          const section=document.createElement("section");view.append(section);
          text(section,reviewed.prompt,"pre");
          if(!reviewed.routes.length)text(section,"No reviewed route is currently available.");
          for(const route of reviewed.routes){
            text(section,route.model+" · "+route.processor+" · "+route.input_tokens+(route.transfer?" input token upper bound":" measured input tokens"));
            if(route.transfer)text(section,route.transfer,"pre");
            button(section,route.transfer?"Review Gemini transfer and execution":"Authorize local execution",async()=>{
              if(route.transfer&&!window.confirm("Transfer this exact request to Gemini?"))return;
              if(!sameObjective()||!window.confirm("Authorize this exact request on "+route.model+"?"))return;
              const receipt=await request("launch",{...scope,decision:route.decision,confirmed:true,transfer_confirmed:Boolean(route.transfer)});
              if(sameObjective())await refresh(receipt);
            });
          }
        }
      }
      if(proposal.state==="awaiting_review"&&currentPlan)
        for(const operation of eligible?["accept","reject"]:["reject"])button(view,operation==="accept"?"Accept plan":"Reject plan",async()=>{
          if(id.value!==result.id||!window.confirm(operation==="accept"?"Accept the plan? Execution requires separate authorization.":"Reject this plan?"))return;
          await request(operation,{proposal_id:proposal.id,version:proposal.intake_version,digest:proposal.digest,confirmed:true});
          await refresh();
        });
    }
  }
  const tools=document.createElement("details");root.append(tools);
  text(tools,"Local text tools","summary");
  const task=document.createElement("select");
  for(const [key,title] of Object.entries({summary:"Counts and SHA-256",
    summary_optional_sha256:"Counts with optional SHA-256",text_stats:"Counts",sha256:"SHA-256",line_diff:"Compare lines",revision_report:"Revision report (counts and line changes)",revision_report_sha256:"Revision report with SHA-256 for both versions",
    revision_report_optional_sha256:"Revision report with optional SHA-256"}))
    task.append(new Option(title,key));
  text(tools,"Task","label").append(task);
  const original=document.createElement("textarea"),revised=document.createElement("textarea");
  original.maxLength=1024;revised.maxLength=990;
  text(tools,"Original text","label").append(original);
  const revision=text(tools,"Revised text","label");revision.append(revised);revision.hidden=true;
  const compares=()=>["line_diff","revision_report","revision_report_sha256", "revision_report_optional_sha256"].includes(task.value);
  task.onchange=()=>{revision.hidden=!compares();};
  text(tools,"512 characters or 495 combined for comparison. Line endings use LF. Saving does not run tools.");
  const hint=text(tools,"");hint.setAttribute("role","status");
  button(tools,"Save local text task",async()=>{
    const diff=compares();
    if(id.value){hint.textContent="Clear the saved objective ID first.";return;}
    const separator="\n--- revised ---\n";
    const versions=(original.value+separator+revised.value).split(separator);
    if(diff&&(versions.length!==2||versions[0]!==original.value||versions[1]!==revised.value)){
      hint.textContent="Remove the reserved --- revised --- separator from the text before comparing.";return;
    }
    const size=Array.from(original.value).length+(diff?Array.from(revised.value).length:0);
    if(!original.value.trim()||(diff&&!revised.value.trim())||size>(diff?495:512)){
      hint.textContent="Provide nonempty text within the character limit.";return;
    }
    hint.textContent="";
    const target=uuid();id.value=target;
    await request("save_tool_draft",{task:task.value,original:original.value,...(diff?{revised:revised.value}:{})},target);
    if(id.value===target){original.value="";revised.value="";await refresh();}
  });
  button(root,"Save objective",async()=>{
    if(id.value||!instructions.value.trim())throw Error();
    id.value=uuid();
    await request("submit",{intake:{instructions:instructions.value,surface:"chat",privacy:hosted.checked?"review_hosted":"local_only",
      missing_inputs:missing.value.trim()?[{id:"details",question:missing.value}]:[]}});
    await refresh();
  });
  const recent=document.createElement("div");
  async function browseRecent(before?:string){
    recent.replaceChildren();
    const {items}=await request("recent",before?{before}:{},uuid());
    if(!current())return;
    if(!Array.isArray(items)||items.length>32||new Set(items.map(item=>item.id)).size!==items.length)throw Error();
    for(const item of items){
      if(typeof item.id!=="string"||!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(item.id)||
        typeof item.cancelled!=="boolean"||!Number.isSafeInteger(item.version)||item.version<1||
        !Number.isFinite(Date.parse(item.created_at)))throw Error();
    }
    if(!items.length)text(recent,before?"No older retained objectives.":"No retained objectives in this workspace.");
    for(const item of items){
      button(recent,(item.cancelled?"Cancelled · ":"")+new Date(item.created_at).toLocaleString()+" · Revision "+item.version+" · "+item.id,async()=>{
        if(!current())return;
        recent.replaceChildren();view.replaceChildren();id.value=item.id;
        await refresh();
      });
    }
    if(items.length===32)button(recent,"Browse older objectives",()=>browseRecent(items[31].id));
  }
  button(root,"Browse my retained objectives",()=>browseRecent());
  root.append(recent);
  button(root,"Read objective and history",async()=>{id.value=id.value.trim().toLowerCase();await refresh();});
  id.oninput=()=>view.replaceChildren();
  root.append(view);
}

function routes(){
  objectiveIntake();
  const prompt=field("Objective","",true);
  const reviewedActor=actor,reviewedWorkspace=space.value;
  const current=()=>prompt.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace;
  const choice=select("Available services",["Local only","Both, prefer local","Both, prefer Gemini","Gemini only"]);
  const graphMode=select("Objective mode",["Direct route","Private model-generated graph"]);
  const source=field("Optional routed run or scheduled occurrence ID");
  const join=select("Source scope",["Selected source","Local synthesis with up to three released sibling branches"]);
  const max=field("Maximum output tokens","256"),cap=field("Optional hosted total ceiling");
  const delay=field("Delay in seconds","0"),seconds=field("Deadline including delay","300");
  text(page,"Preview uses workspace services. Review exact graph dependencies, model destinations, private media versions and resource allocations before authorizing.");

  async function routeRequest(resource:string,payload:Row):Promise<Row>{
    if(!current())throw Error();
    const report=await call(resource,payload);
    if(!current()||report?.actor_id!==reviewedActor||report?.workspace_id!==reviewedWorkspace)throw Error();
    return report;
  }

  function graphLabel(value:unknown){
    const labels:Record<string,string>={
      none:"Not authorized",not_authorized:"Not authorized",authorized:"Authorized",revoked:"Revoked",
      waiting_for_dependencies:"Waiting for dependencies",waiting_for_resources:"Waiting for resources",
      awaiting_additional_approval:"Awaiting additional approval",awaiting_authorization:"Awaiting additional approval",
      queued:"Queued",running:"Running",released:"Released",failed:"Failed",cancelled:"Cancelled",
      reconciliation_required:"Reconciliation required",awaiting_reconciliation:"Reconciliation required",
      not_dispatched:"Not dispatched",ready:"Ready",waiting:"Waiting",blocked:"Blocked",skipped:"Skipped",
      unavailable:"Unavailable",completed:"Completed",partially_completed:"Partially completed",partial:"Partially completed",
      expired:"Expired",review_required:"Plan review required",
    };
    const key=typeof value==="string"?value:"not_reported";
    return labels[key]??key.replaceAll("_"," ");
  }

  function menu(parent:HTMLElement,label:string,items:{value:string;label:string}[]){
    const wrapper=document.createElement("label");wrapper.textContent=label;
    const control=document.createElement("select");
    for(const item of items)control.add(new Option(item.label,item.value));
    wrapper.append(control);parent.append(wrapper);return control;
  }

  function graphGrant(request:Row,decision:string,kind:string,provider:string,result:Row){
    const graph=result.graph;
    if(!current()||result.id!==request.id||result.actor_id!==reviewedActor||result.workspace_id!==reviewedWorkspace||
        result.decision!==decision||result.operation_kind!==kind||result.provider!==provider||
        ["graph_root","graph_node","graph_digest"].some(key=>result[key]!==request[key])||
        !["authorized","revoked","expired"].includes(result.authorization_state)||
        !/^[a-f0-9]{64}$/.test(result.grant_digest??"")||typeof result.expires_at!=="string"||
        !graph||graph.id!==request.graph_root||graph.workspace_id!==reviewedWorkspace||graph.actor_id!==reviewedActor||
        graph.state!=="bound"||!/^[a-f0-9]{64}$/.test(graph.graph_digest??"")||!Array.isArray(graph.nodes)||
        graph.nodes.length<2||graph.nodes.length>15||new Set(graph.nodes.map((node:Row)=>node.id)).size!==graph.nodes.length||
        (graph.graph_digest===request.graph_digest&&!graph.nodes.some((node:Row)=>node.id===request.graph_node)))throw Error();
    renderGraph(request.graph_root,graph);
    const receipt=card("Confirmed "+kind+" authorization");output.prepend(receipt);
    text(receipt,"Authorization: "+graphLabel(result.authorization_state)+" · Provider: "+provider+" · Expires: "+result.expires_at);
    text(receipt,"Request: "+request.id+" · Objective: "+request.graph_root+" · Node: "+request.graph_node);
    details(receipt,"Exact authorization receipt",{request:request.id,graph:request.graph_digest,review:decision,grant:result.grant_digest});
    text(receipt,"This authorization permits only the reviewed operation. Current admission, job identity and execution state appear in the refreshed graph.");
    if(graph.graph_digest!==request.graph_digest)
      text(receipt,"The graph revision changed after this review. This receipt belongs to the reviewed revision; the current graph shows its own authorization state.");
    status.textContent="Exact authorization confirmed: "+graphLabel(result.authorization_state)+". Current graph activity is refreshed.";
  }

  async function preview(history:boolean,graph?:{root:string;node:string;digest:string;streaming?:boolean;completion?:number},requestId?:string,
                        media?:{route:Row;source?:string;caption?:string}){
    const endpoint=graph?"routes":source.value.trim()&&choice.selectedIndex===0?"routes":["localRoutes","routes","routes","hostedRoutes"][choice.selectedIndex];
    const request:Row={id:requestId??uuid(),preference:["local","auto","gemini","gemini"][choice.selectedIndex],
      ...(history?{}:graph?{graph_root:graph.root,graph_node:graph.node,graph_digest:graph.digest,
        ...(graph.streaming?{media_completion_seconds:graph.completion??3060}:{})}:{objective:prompt.value,
        graph_outline:graphMode.selectedIndex===1,join_released:join.selectedIndex===1,source_id:source.value.trim()||undefined,
        max_output:Number(max.value),seconds:Number(seconds.value),delay:Number(delay.value),
        aggregate_total_limit:cap.value?Number(cap.value):undefined}),
      ...(media?{media_route:media.route,media_source_token:media.source,media_caption_source_token:media.caption}:{})};
    const report=await routeRequest(endpoint,{...request,operation:history?"history":"preview"});
    if(report.id!==request.id)throw Error();
    if((graph||report.operation_kind)&&(!graph||report.graph_root!==graph.root||report.graph_node!==graph.node||
        report.graph_digest!==graph.digest||report.node?.id!==graph.node))throw Error();
    output.replaceChildren();
    if(report.strategy)text(output,report.strategy+" · "+(report.reason??report.signal??""));
    if(report.strategy==="graph"&&report.operation_kind==="tool"&&report.node){
      const n=report.node;
      const panel=card("Review exact "+n.action+" node · "+(n.tool??""));
      text(panel,n.objective);
      if(n.input)text(panel,n.input,"pre");
      text(panel,"Dependencies · "+(n.after??[]).join(", "));
      text(panel,"No model tokens or external-action permissions are implied.");
      if(report.decision)button(panel,"Approve and run this exact operation",async()=>{
        if(!window.confirm("Approve this exact tool or knowledge operation and its released dependencies?"))return;
        const result=await routeRequest("routes",{...request,operation:"submit",decision:report.decision,consent:true});
        if(result.id!==request.id||result.graph_root!==request.graph_root||
            result.graph_node!==request.graph_node||result.decision!==report.decision)throw Error();
        show(result);
      });
    }
    if(report.strategy==="graph"&&report.operation_kind==="media"&&report.node){
      const n=report.node;
      if((n.prompt==="captions-stream")!==Boolean(graph?.streaming))throw Error();
      const panel=card("Review registered media operation · "+(n.family??""));
      text(panel,n.objective);
      text(panel,"Operation · "+(n.prompt??"")+" · seed "+String(n.seed??0));
      text(panel,"Dependencies · "+(n.after??[]).join(", "));
      const routes:Row[]=report.media_routes??[];
      const sources:Row[]=report.media_sources??[];
      const captions:Row[]=report.caption_sources??[];
      if(routes.length){
        let completion:HTMLInputElement|undefined;
        if(n.prompt==="captions-stream"&&report.state!=="eligible"){
          completion=document.createElement("input");completion.type="number";completion.min="60";completion.max="3060";completion.step="1";
          completion.value=String(graph?.completion??3060);
          text(panel,"Streaming completion window in seconds (60–3060)","label").append(completion);
          text(panel,"This separate window applies only to the reviewed PCM stream. The backend requires enough time for every bounded range and final publication; existing model and media deadlines keep their own limits.");
        }
        const routeSelect=menu(panel,"Registered deployment",[
          {value:"",label:"Choose a registered deployment"},
          ...routes.map((route,index)=>({value:String(index),label:route.model+" · "+route.revision+" · "+route.device+" · "+route.memory_mib+" MiB"}))
        ]);
        let sourceSelect:HTMLSelectElement|undefined;
        let captionSelect:HTMLSelectElement|undefined;
        if(report.requires_source){
          sourceSelect=menu(panel,"Private source version",[
            {value:"",label:"Choose a private source"},
            ...sources.map((item)=>({value:item.token,label:item.title+" · "+item.mime+" · "+item.size+" bytes"}))
          ]);
        }
        if(captions.length){
          captionSelect=menu(panel,"Optional private caption sidecar",[
            {value:"",label:"No caption sidecar"},
            ...captions.map((item)=>({value:item.token,label:item.title+" · "+item.mime+" · "+item.size+" bytes"}))
          ]);
        }
        if(report.state==="eligible"&&report.decision&&media){
          text(panel,"Exact selection · "+media.route.model+" · "+media.route.revision);
          text(panel,"Source · "+(sources.find(x=>x.token===media.source)?.title??"No source (generation)"));
          text(panel,"Caption sidecar · "+(captions.find(x=>x.token===media.caption)?.title??"None"));
          if(n.prompt==="captions-stream")text(panel,"Reviewed streaming completion window: "+request.media_completion_seconds+" seconds. The exact execution contract binds the source ranges and separate resource ceilings.");
          details(panel,"Exact model, artifact, device, source versions, parameters and resource contract",report.selection);
          details(panel,"Reviewed graph identity",{root:request.graph_root,node:request.graph_node,digest:request.graph_digest,request:request.id});
          button(panel,"Authorize this exact media operation",async()=>{
            if(!window.confirm("Authorize only this exact registered model, artifact, device, private source versions, parameters, output constraints and resource ceiling until the displayed expiry? The controller may admit it when dependencies and resources are ready."))return;
            const result=await routeRequest("routes",{...request,operation:"submit",decision:report.decision,consent:true});
            graphGrant(request,report.decision,"media","local_media",result);
          });
          button(panel,"Change media selection",async()=>preview(false,graph,request.id));
        }else{
          button(panel,"Preview exact media selection",async()=>{
            const index=Number(routeSelect.value);
            const route=routes[index];
            if(!routeSelect.value||!route)throw Error();
            const selectedSource=sourceSelect?.value||undefined;
            if(report.requires_source&&!selectedSource)throw Error();
            const completionWindow=completion?Number(completion.value):undefined;
            if(completion&&(completionWindow===undefined||!Number.isInteger(completionWindow)||completionWindow<60||completionWindow>3060))throw Error();
            const reviewedGraph=graph&&completion?{...graph,completion:completionWindow}:graph;
            await preview(false,reviewedGraph,request.id,{route,source:selectedSource,caption:captionSelect?.value||undefined});
          });
        }
      }else{
        text(panel,report.reason??"No compatible registered deployment is currently available.");
      }
      if(report.signal)text(panel,report.signal);
    }
    for(const r of (report.routes??[]).filter((item:Row)=>item.provider!=="local_tool")){
      const node=card(r.model+" · "+r.state);
      text(node,r.reason);if(r.allocation)text(node,r.allocation);
      if(r.provider==="local"){
        text(node,"Context: "+(r.context_state??"unavailable"));
        const p=r.context_profile;
        if(p)text(node,"Advertised "+p.advertised+" · configured "+p.configured+" · loaded "+p.loaded+
          " · usable "+p.effective+" tokens · conservative input bound "+r.context_input_bound+
          " · reserved output "+r.context_output_reserved+" · remaining "+r.context_remaining+
          " · registered output ceiling "+r.registered_output_ceiling);
      }
      details(node,"Deployment and limits",r);
      if(!r.decision)continue;
      if(graph){
        const review=r.model_review;
        if(!review||review.workspace_id!==reviewedWorkspace||review.actor_id!==reviewedActor||
            review.root_id!==graph.root||review.node!==graph.node||review.graph_digest!==graph.digest||review.request_id!==request.id||
            review.selection?.action!==r.provider||review.selection?.prompt!==r.prompt)throw Error();
      }
      text(node,r.destination);text(node,r.prompt,"pre");
      const inference=document.createElement("input");inference.type="checkbox";
      const transfer=r.provider==="gemini"?document.createElement("input"):undefined;
      if(transfer){
        transfer.type="checkbox";
        const label=text(node,"","label");label.append(transfer,document.createTextNode("Authorize transfer of this complete displayed payload and evidence to this Gemini destination, including token counting"));
      }
      const label=text(node,"","label");label.append(inference,document.createTextNode("Authorize inference for this exact prompt, model, generation configuration and resource ceiling"));
      const approve=document.createElement("button");approve.type="button";approve.disabled=true;
      approve.textContent=graph?"Authorize this exact model operation":"Submit this exact inference request";
      const refreshConsent=()=>{approve.disabled=!inference.checked||!!transfer&&!transfer.checked};
      inference.onchange=refreshConsent;if(transfer)transfer.onchange=refreshConsent;
      approve.onclick=()=>void action(async()=>{
        if(!current()||!node.isConnected||!inference.checked||transfer&&!transfer.checked)throw Error();
        inference.checked=false;if(transfer)transfer.checked=false;refreshConsent();
        const result=await routeRequest(endpoint,{...request,operation:"submit",decision:r.decision,consent:true,
          ...(graph&&r.provider==="gemini"?{context_transfer_consent:true}:{})});
        if(result.id!==request.id||result.decision!==r.decision)throw Error();
        if(graph)graphGrant(request,r.decision,"model",r.provider,result);
        else {if(result.authorization_state!==undefined)throw Error();show(result)}
      });
      node.append(approve);
    }
    details(output,"Capabilities",report.capabilities);
    for(const h of report.history??[]){
      const node=card(h.model+" · "+h.state);
      text(node,h.id);details(node,"Route history",h);
      button(node,"Open run",async()=>{
        const service=h.kind==="gemini_chat"?"gemini":"local";
        runs([await call(service,{operation:"read",id:h.id})],service);
      });
      if(h.state==="succeeded"&&!h.budget?.stopped_at)button(node,"Use in new preview",async()=>{
        source.value=h.id;prompt.value="";output.replaceChildren();prompt.focus();
      });
      if(h.root_id&&h.budget?.graph_requested)button(node,"Review graph",()=>openGraph(h.root_id));
      if(h.root_id&&!h.budget?.stopped_at)button(node,"Stop all branches",async()=>{
        if(window.confirm("Stop all local and hosted branches of "+h.root_id+"?"))
          show(await routeRequest(endpoint,{operation:"stop",id:h.root_id,consent:true}));
      });
    }
  }

  async function openGraph(root:string,digest?:string){
    const report=await routeRequest("routes",{id:root,operation:digest?"bind_graph":"graph",graph_digest:digest,consent:!!digest});
    if(report.id!==root||(digest&&report.graph_digest!==digest))throw Error();
    renderGraph(root,report);
  }

  function validateProposal(value:Row,root:string){
    if(!value||value.workspace_id!==reviewedWorkspace||value.actor_id!==reviewedActor||value.root_id!==root||
        typeof value.id!=="string"||!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(value.id)||
        !Number.isInteger(value.previous_revision)||value.previous_revision<1||value.previous_revision>7||value.revision!==value.previous_revision+1||
        ["digest","previous_graph_digest","new_graph_digest","observation_digest"].some(key=>typeof value[key]!=="string"||!/^[a-f0-9]{64}$/.test(value[key]))||
        !["review_required","accepted","expired","erased","superseded","observation_changed","rejected"].includes(value.status)||
        value.authorization_state?.plan_only!==true||(value.status==="review_required"&&(!value.plan||!Array.isArray(value.plan.tasks))))throw Error();
  }
  function validateAdaptation(value:Row,root:string){
    if(value.id!==root||value.workspace_id!==reviewedWorkspace||value.actor_id!==reviewedActor||value.operation!=="graph_adaptation"||
        !Number.isInteger(value.graph_revision)||value.graph_revision<1||value.graph_revision>8||!/^[a-f0-9]{64}$/.test(value.graph_digest??"")||
        !Array.isArray(value.proposals)||value.proposals.length>16||!Array.isArray(value.history)||value.history.length>8||
        new Set(value.proposals.map((item:Row)=>item.id)).size!==value.proposals.length)throw Error();
    for(const proposal of value.proposals)validateProposal(proposal,root);
    if(value.state==="bound"&&(!value.observation||!value.plan||!Array.isArray(value.plan.tasks)||value.plan.tasks.length<2||value.plan.tasks.length>15||
        value.observation.graph_digest!==value.graph_digest||value.observation.graph_revision!==value.graph_revision||
        !/^[a-f0-9]{64}$/.test(value.observation.digest??"")||!Array.isArray(value.observation.nodes)||value.observation.nodes.length!==value.plan.tasks.length||
        !Array.isArray(value.observation.activation_blockers)||!value.observation.activation_blockers.every((item:unknown)=>typeof item==="string")))throw Error();
  }
  async function openAdaptation(root:string){
    const view=await routeRequest("routes",{operation:"graph_adaptation",id:root});validateAdaptation(view,root);
    output.replaceChildren();text(output,"Adaptive plans, alternatives and immutable history","h2");
    text(output,"Alternative proposals change plan structure. Acceptance grants no inference, private-context transfer, media processing or external-action permission. New operations retain their independent exact review.");
    text(output,"State: "+view.state+" · Graph revision: "+view.graph_revision+" · Objective: "+root);
    details(output,"Current graph and observation identity",{graph:view.graph_digest,observation:view.observation?.digest??"Unavailable"});
    button(output,"Read current adaptation state",()=>openAdaptation(root));
    button(output,"Return to current graph",()=>openGraph(root));
    if(view.observation){
      text(output,"Current activation blockers","h3");
      for(const blocker of view.observation.activation_blockers)text(output,blocker.replaceAll("_"," "));
      if(!view.observation.activation_blockers.length)text(output,"No activation blocker was reported in this snapshot. Acceptance rechecks current state.");
      details(output,"Observed dependencies, attempts, capabilities, budgets and released evidence",view.observation);
    }
    if(view.state==="bound"&&view.graph_revision<8){
      const finalId=view.plan.tasks[view.plan.tasks.length-1]?.id??"finish";
      const target=menu(output,"Alternative target",[{value:"",label:"Evaluate complete current graph"},
        ...view.plan.tasks.map((node:Row)=>({value:node.id,label:node.id+" · "+(node.id===finalId?"Final synthesis":node.action)}))]);
      const answer=document.createElement("input");answer.maxLength=180;
      text(output,"Pending interpretation answer for work_1 (optional)","label").append(answer);
      button(output,"Propose an alternative or continue a limited final",async()=>{
        if(!current()||!target.isConnected)throw Error();
        const result=await routeRequest("routes",{operation:"propose_revision",id:root,graph_root:root,graph_digest:view.graph_digest,
          ...(answer.value.trim()?{interpretation_clarification:answer.value.trim()}:{}),
          ...(target.value?{graph_node:target.value}:{})});
        if(result.id!==root||result.operation!=="propose_revision"||result.graph_digest!==view.graph_digest||result.graph_revision!==view.graph_revision||
            !["review_required","no_safe_alternative"].includes(result.state))throw Error();
        if(result.state==="review_required"){
          validateProposal(result.proposal,root);
          if(result.proposal.previous_revision!==view.graph_revision||result.proposal.previous_graph_digest!==view.graph_digest)throw Error();
        }else if(result.proposal!==null)throw Error();
        try{await openAdaptation(root)}catch{
          if(!current())throw Error();
          output.replaceChildren();text(output,"Proposal response was confirmed, but current history could not be refreshed. Read it before another change.");
          details(output,"Confirmed proposal response",result);button(output,"Read current adaptation state",()=>openAdaptation(root));
        }
        status.textContent=result.state==="no_safe_alternative"?"No safe alternative was found under current evidence, capabilities and resources.":"Immutable alternative proposal recorded. Review its full changes before accepting the plan.";
      });
    }
    text(output,"Retained proposals","h3");if(!view.proposals.length)text(output,"No retained alternative proposals.");
    for(const proposal of view.proposals){
      const panel=card("Revision "+proposal.revision+" · "+proposal.reason.replaceAll("_"," ")+" · "+proposal.status.replaceAll("_"," "));
      text(panel,"Proposal: "+proposal.id+" · Created: "+proposal.created_at+" · Expires: "+proposal.expires_at);
      details(panel,"Exact revision identity",{previous_graph:proposal.previous_graph_digest,proposed_graph:proposal.new_graph_digest,proposal_digest:proposal.digest});
      const changes=Object.fromEntries(["continuation","proposing_agent","changed_nodes","added_nodes","removed_nodes","dependencies","capability_requirements","replacement_attempts","neural_replacements","alternatives","released_evidence","authorization_state","partial_result"].map(key=>[key,proposal[key]]));
      text(panel,JSON.stringify(changes,null,2),"pre");
      if(proposal.plan)details(panel,"Complete proposed plan",proposal.plan);
      else text(panel,"The private plan payload was erased. Its immutable identity remains in history.");
      const eligible=proposal.status==="review_required"&&proposal.previous_revision===view.graph_revision&&proposal.previous_graph_digest===view.graph_digest&&
        proposal.observation_digest===view.observation?.digest&&view.observation?.activation_blockers.length===0;
      if(proposal.status==="review_required" && proposal.neural_replacements){
        button(panel,"Reject neural replacement",async()=>{
          if(!current()||!panel.isConnected)throw Error();
          const result=await routeRequest("routes",{operation:"reject_revision",id:root,graph_root:root,
            graph_digest:proposal.previous_graph_digest,proposal_id:proposal.id,proposal_digest:proposal.digest,consent:true});
          if(result.id!==root||result.operation!=="reject_revision"||result.state!=="rejected"||
            result.execution_authorized!==false||result.proposal_id!==proposal.id||result.proposal_digest!==proposal.digest||
            result.graph_digest!==view.graph_digest)throw Error();
          status.textContent="Neural replacement proposal rejected. Read current adaptation state.";
          panel.remove();
        });
      }
      if(!eligible)continue;
      const consent=document.createElement("input");consent.type="checkbox";
      const label=text(panel,"","label");label.append(consent,document.createTextNode("Accept this exact plan revision, proposed graph digest and immutable attempt replacements. Execution permissions remain separate"));
      const confirm=document.createElement("button");confirm.type="button";confirm.disabled=true;confirm.textContent="Confirm this exact plan revision";panel.append(confirm);
      consent.onchange=()=>{confirm.disabled=!consent.checked};
      confirm.onclick=()=>void action(async()=>{
        if(!current()||!panel.isConnected||!consent.checked)throw Error();
        consent.checked=false;consent.disabled=true;confirm.disabled=true;
        try{
          const result=await routeRequest("routes",{operation:"accept_revision",id:root,graph_root:root,graph_digest:proposal.previous_graph_digest,
            proposal_id:proposal.id,proposal_digest:proposal.digest,consent:true});
          const graph=result.graph;
          if(result.id!==root||result.operation!=="accept_revision"||result.state!=="accepted"||result.execution_authorized!==false||
              result.proposal_id!==proposal.id||result.proposal_digest!==proposal.digest||result.previous_revision!==proposal.previous_revision||
              result.previous_graph_digest!==proposal.previous_graph_digest||result.graph_revision!==proposal.revision||result.graph_digest!==proposal.new_graph_digest||
              !graph||graph.id!==root||graph.actor_id!==reviewedActor||graph.workspace_id!==reviewedWorkspace||graph.state!=="bound"||
              !/^[a-f0-9]{64}$/.test(graph.graph_digest??"")||!Array.isArray(graph.nodes)||graph.nodes.length<2||graph.nodes.length>15||
              new Set(graph.nodes.map((node:Row)=>node.id)).size!==graph.nodes.length)throw Error();
          renderGraph(root,graph);
          const receipt=card("Confirmed immutable plan revision");output.prepend(receipt);
          text(receipt,"Plan revision "+result.graph_revision+" confirmed from proposal "+proposal.id+". Execution permissions remain separate; current graph state is refreshed.");
          details(receipt,"Accepted revision identity",{previous_graph:result.previous_graph_digest,accepted_graph:result.graph_digest,
            proposal_id:result.proposal_id,proposal_digest:result.proposal_digest,execution_authorized:false});
          status.textContent="Plan revision confirmed. Current graph state is refreshed.";
        }catch{
          if(!current())throw Error();
          output.replaceChildren();text(output,"Plan acceptance is unconfirmed or the graph changed. Read current revision history before another change; no retry was sent.");
          button(output,"Read current adaptation state",()=>openAdaptation(root));button(output,"Return to current graph",()=>openGraph(root));
          status.textContent="Plan acceptance unconfirmed. Read current revision history.";
        }
      });
    }
    details(output,"Immutable accepted revision history",view.history);
  }

  const budgetFields=[
    {key:"local_input_tokens",resource:"local_input",label:"Local input",unit:"tokens",scale:1,min:1,max:65536},
    {key:"local_output_tokens",resource:"local_output",label:"Local output",unit:"tokens",scale:1,min:1,max:5120},
    {key:"gemini_total_tokens",resource:"gemini_total",label:"Gemini total",unit:"tokens",scale:1,min:2,max:4001280},
    {key:"media_requests",resource:"media_requests",label:"Media requests",unit:"operations",scale:1,min:1,max:14},
    {key:"media_wall_seconds",resource:"media_generation_wall",label:"Media processing wall time",unit:"seconds",scale:1000,min:1,max:3220},
    {key:"media_cpu_seconds",resource:"media_cpu_budget",label:"Media CPU budget",unit:"seconds",scale:1000,min:1,max:6160},
    {key:"media_storage_bytes",resource:"media_storage",label:"Media storage",unit:"bytes",scale:1,min:44,max:7340032},
  ];
  const resourceAmount=(value:number|null,unit:string)=>value===null?"Not reported":String(value)+" "+unit+
    (unit==="milliseconds"?" ("+String(value/1000)+" seconds)":"");
  const resourceLabel=(value:string)=>value.replaceAll("_"," ");
  function resourceTable(parent:HTMLElement,headers:string[],rows:string[][]){
    const table=document.createElement("table"),head=table.createTHead().insertRow(),body=table.createTBody();
    for(const title of headers){const cell=document.createElement("th");cell.scope="col";cell.textContent=title;head.append(cell)}
    for(const values of rows){const row=body.insertRow();for(const value of values){const cell=row.insertCell();cell.textContent=value;cell.style.overflowWrap="anywhere"}}
    parent.append(table);
  }
  function validateResources(value:Row,root:string){
    const units=["tokens","milliseconds","bytes","operations","slots","effects"];
    const bases=["durable_job","database_clock","tokenizer_reservation","provider_usage","provider_lifecycle","compute_lease","worker_monotonic_clock","workflow_receipt","private_artifact","execution_ceiling"];
    const integer=(number:unknown)=>typeof number==="number"&&Number.isSafeInteger(number)&&number>=0;
    const amount=(number:unknown)=>number===null||integer(number);
    if(value.root_id!==root||value.actor_id!==reviewedActor||value.workspace_id!==reviewedWorkspace||
        !integer(value.budget_revision)||value.budget_revision>64||!/^[a-f0-9]{64}$/.test(value.budget_digest??"")||
        (value.graph_digest!==null&&!/^[a-f0-9]{64}$/.test(value.graph_digest??""))||
        value.history_scope!=="retained_records"||value.hardware_utilization!==null||value.hardware_utilization_status!=="not_reported"||
        typeof value.media_history_uncertain!=="boolean"||
        !Array.isArray(value.limits)||value.limits.length>24||!Array.isArray(value.totals)||value.totals.length>64||
        !Array.isArray(value.records)||!integer(value.records_total)||value.records.length!==Math.min(512,value.records_total)||
        value.records_truncated!==(value.records_total>value.records.length))throw Error();
    if(new Set(value.limits.map((row:Row)=>row.resource+":"+row.unit)).size!==value.limits.length||
        new Set(value.totals.map((row:Row)=>row.resource+":"+row.unit+":"+row.basis)).size!==value.totals.length||
        new Set(value.records.map((row:Row)=>row.key)).size!==value.records.length||
        !value.limits.every((row:Row)=>units.includes(row.unit)&&integer(row.ceiling)&&integer(row.reserved)&&integer(row.remaining)&&integer(row.overcommitted)&&
          row.remaining===Math.max(0,row.ceiling-row.reserved)&&row.overcommitted===Math.max(0,row.reserved-row.ceiling))||
        !value.totals.every((row:Row)=>units.includes(row.unit)&&bases.includes(row.basis)&&amount(row.reserved)&&amount(row.observed)&&
          integer(row.records)&&row.records>0&&integer(row.unobserved_records)&&row.unobserved_records<=row.records&&
          (row.observed===null)===(row.unobserved_records===row.records))||
        value.records_total!==value.totals.reduce((sum:number,row:Row)=>sum+row.records,0)||
        !value.records.every((row:Row)=>typeof row.key==="string"&&typeof row.node==="string"&&typeof row.job_id==="string"&&
          units.includes(row.unit)&&bases.includes(row.basis)&&amount(row.reserved)&&amount(row.observed)&&amount(row.fence)&&
          (row.attempt===null||integer(row.attempt)&&row.attempt<=5)&&
          (row.receipt_digest===null||/^[a-f0-9]{64}$/.test(row.receipt_digest))))throw Error();
  }
  async function openResources(root:string,graphDigest?:string){
    const view=await routeRequest("workflow",{operation:"root_resources",root_id:root,action:"read"});
    validateResources(view,root);renderResources(root,graphDigest,view);
  }
  function renderResources(root:string,graphDigest:string|undefined,view:Row){
    output.replaceChildren();text(output,"Objective resources and budget ceilings","h2");
    text(output,"Reserved capacity, process-slot occupancy, observed durations and independently reported provider usage use separate units. Missing observations remain unavailable. Hardware utilization is not reported by this ledger.");
    text(output,"Objective: "+root+" · Observed: "+view.observed_at+" · Budget revision: "+view.budget_revision);
    if(view.media_history_uncertain)text(output,"Retained media history contains unresolved accounting. Some historical usage cannot yet be established; its resource holds remain in force.");
    details(output,"Graph and budget identity",{graph:view.graph_digest,budget:view.budget_digest});
    if(graphDigest&&view.graph_digest!==graphDigest)text(output,"The resource snapshot belongs to a different graph revision. Refresh graph activity before reviewing another operation.");
    button(output,"Read current resources",()=>openResources(root,graphDigest));
    button(output,"Return to current graph",()=>openGraph(root));
    resourceTable(output,["Resource","Ceiling","Reserved","Remaining","Overcommitted"],view.limits.map((row:Row)=>[
      resourceLabel(row.resource),resourceAmount(row.ceiling,row.unit),resourceAmount(row.reserved,row.unit),resourceAmount(row.remaining,row.unit),resourceAmount(row.overcommitted,row.unit)]));
    const matching=(field:typeof budgetFields[number])=>view.limits.find((row:Row)=>row.resource===field.resource&&row.unit===(field.scale===1000?"milliseconds":field.unit));
    if(view.budget_revision<64&&budgetFields.every(field=>{const row=matching(field);return row&&Number.isInteger(row.ceiling/field.scale)})){
      const panel=card("Review a resource budget revision");
      text(panel,"These ceilings govern this objective. Execution and context transfer retain their own exact authorizations. The backend rejects stale revisions, changed reservations and ceilings below outstanding holds.");
      const inputs=new Map<string,HTMLInputElement>();
      const preview=document.createElement("div");
      const consent=document.createElement("input");consent.type="checkbox";
      const submit=document.createElement("button");submit.type="button";submit.textContent="Confirm resource budget revision";submit.disabled=true;
      const requested=()=>Object.fromEntries(budgetFields.map(field=>[field.key,Number(inputs.get(field.key)?.value)]));
      const valid=()=>budgetFields.every(field=>{const input=inputs.get(field.key);const value=Number(input?.value);
        return !!input?.value.trim()&&Number.isSafeInteger(value)&&value>=field.min&&value<=field.max});
      const update=()=>{
        consent.checked=false;submit.disabled=true;preview.replaceChildren();
        if(valid())resourceTable(preview,["Resource","Current","Proposed"],budgetFields.map(field=>[
          field.label,String(matching(field).ceiling/field.scale)+" "+field.unit,String(requested()[field.key])+" "+field.unit]));
      };
      for(const field of budgetFields){
        const input=document.createElement("input");input.type="number";input.step="1";input.required=true;
        input.min=String(field.min);input.max=String(field.max);input.value=String(matching(field).ceiling/field.scale);
        text(panel,field.label+" ("+field.unit+")","label").append(input);inputs.set(field.key,input);input.oninput=update;
      }
      panel.append(preview);
      const label=text(panel,"","label");label.append(consent,document.createTextNode("Apply these exact seven ceilings to this objective, using the displayed budget revision and reservation digest"));
      consent.onchange=()=>{submit.disabled=!consent.checked||!valid()};update();panel.append(submit);
      submit.onclick=()=>void action(async()=>{
        if(!current()||!panel.isConnected||!consent.checked||!valid())throw Error();
        const limits=requested();consent.checked=false;submit.disabled=true;
        for(const input of inputs.values())input.disabled=true;
        consent.disabled=true;
        try{
          const result=await routeRequest("workflow",{operation:"root_resources",root_id:root,action:"configure",
            expected_revision:view.budget_revision,expected_digest:view.budget_digest,limits,consent:true});
          validateResources(result,root);
          if(result.budget_revision!==view.budget_revision+1||budgetFields.some(field=>
            result.limits.find((row:Row)=>row.resource===field.resource&&row.unit===(field.scale===1000?"milliseconds":field.unit))?.ceiling!==limits[field.key]*field.scale))throw Error();
          renderResources(root,graphDigest,result);
          status.textContent="Resource budget revision confirmed. Reservations are refreshed; existing operation reviews may need renewal.";
        }catch{
          if(!current())throw Error();
          output.replaceChildren();
          text(output,"Budget change is unconfirmed or reservations changed. Read current resources before another change; no retry was sent.");
          button(output,"Read current resource state",()=>openResources(root,graphDigest));
          button(output,"Return to current graph",()=>openGraph(root));
          status.textContent="Budget change unconfirmed. Read current resources before another change.";
        }
      });
    }else if(view.budget_revision>=64)text(output,"The budget revision limit has been reached. Reporting remains available.");
    text(output,"Usage by evidence source","h3");
    text(output,"Totals cover retained records. Partial observations include only observed records and retain their missing-record count.");
    resourceTable(output,["Resource","Evidence basis","Reserved","Observed","Unobserved records"],view.totals.map((row:Row)=>[
      resourceLabel(row.resource),resourceLabel(row.basis),resourceAmount(row.reserved,row.unit),resourceAmount(row.observed,row.unit),String(row.unobserved_records)+" of "+row.records]));
    if(!view.totals.length)text(output,"No retained resource records were reported.");
    const records=document.createElement("details");output.append(records);
    text(records,"Attribution records ("+view.records.length+" of "+view.records_total+")","summary");
    if(view.records_truncated)text(records,"Details are bounded to 512 records. Totals include all retained records.");
    text(records,"Evidence digests identify the measured prompt, registered compute route or independently verified provider cost receipt according to each record's basis.");
    resourceTable(records,["Node / job","Resource / basis","Reserved","Observed","State / attempt / fence","Device","Evidence digest"],view.records.map((row:Row)=>[
      row.node+" · "+row.job_id,resourceLabel(row.resource)+" · "+resourceLabel(row.basis),resourceAmount(row.reserved,row.unit),resourceAmount(row.observed,row.unit),
      resourceLabel(row.state)+" · "+(row.attempt??"Not reported")+" · "+(row.fence??"Not reported"),row.device??"Not reported",row.receipt_digest??"Not reported"]));
  }

  async function confirmGraphAction(root:string,report:Row,node:Row,operation:string):Promise<boolean>{
    const labels:Record<string,string>={authorize_nodes:"Authorize exact node",revoke_node_authorization:"Revoke node authorization",
      cancel_node:"Cancel graph node",cancel_branch:"Cancel graph branch"};
    const explanations:Record<string,string>={
      authorize_nodes:"Allow this fixed input to run when its approved dependencies and resources are ready. This grants no model, media or external-action permission.",
      revoke_node_authorization:"Revoke this node's automatic authorization for this exact graph. Work already admitted may require cancellation or reconciliation.",
      cancel_node:"Cancel this exact node, including work awaiting admission, and revoke its automatic authorization. In-flight work may still settle or require reconciliation.",
      cancel_branch:"Cancel this node and its dependent branch, including work awaiting admission. Final synthesis remains available for other eligible released evidence unless it is the selected node. In-flight work may still settle or require reconciliation.",
    };
    if(!current()||!labels[operation])throw Error();
    return new Promise<boolean>((resolve,reject)=>{
      const dialog=document.createElement("dialog");
      const title=text(dialog,labels[operation],"h2");title.id="graph-action-"+uuid();
      dialog.setAttribute("aria-labelledby",title.id);
      const content=document.createElement("div");content.style.maxHeight="65vh";content.style.overflow="auto";
      dialog.append(content);
      text(content,node.id+" · "+node.action);text(content,node.objective);
      text(content,"Dependencies: "+((node.after??[]).join(", ")||"Planner release"));
      text(content,explanations[operation]);
      if(["tool","knowledge"].includes(node.action)){
        if(typeof node.tool==="string")text(content,"Tool: "+node.tool);
        if(typeof node.input==="string"){
          text(content,node.input.length?"Exact fixed input":"Exact fixed input is empty");
          const input=text(content,node.input,"pre");input.style.whiteSpace="pre-wrap";
        }
      }
      if(node.action==="media"){
        if(typeof node.family==="string")text(content,"Media family: "+node.family);
        if(typeof node.prompt==="string"){
          const prompt=text(content,node.prompt,"pre");prompt.style.whiteSpace="pre-wrap";
        }
        if(Number.isInteger(node.seed))text(content,"Seed: "+String(node.seed));
      }
      text(content,"Actor: "+reviewedActor);text(content,"Workspace: "+reviewedWorkspace);
      text(content,"Objective: "+root);text(content,"Graph digest: "+report.graph_digest);
      const dismiss=document.createElement("button");dismiss.type="button";dismiss.textContent="Keep current state";
      dismiss.onclick=()=>dialog.close();dialog.append(dismiss);
      const confirm=document.createElement("button");confirm.type="button";confirm.textContent="Confirm · "+labels[operation];
      confirm.onclick=()=>dialog.close("confirmed");dialog.append(confirm);
      dialog.addEventListener("close",()=>{
        const confirmed=dialog.returnValue==="confirmed"&&current();dialog.remove();resolve(confirmed);
      },{once:true});
      // This review belongs to the trusted workspace document. It adds no
      // native commands or privileges to remote web content.
      document.body.append(dialog);
      try{dialog.showModal();dismiss.focus();}catch(error){dialog.remove();reject(error);}
    });
  }

  async function graphAction(root:string,report:Row,node:Row,operation:string){
    if(!current()||report.id!==root||report.state!=="bound"||typeof report.graph_digest!=="string"||
        !Array.isArray(report.nodes)||report.nodes.filter((item:Row)=>item.id===node.id).length!==1)throw Error();
    if(operation==="authorize_nodes"&&(!["tool","knowledge"].includes(node.action)||typeof node.tool!=="string"||
        typeof node.input!=="string"||node.job_id||node.auto_authorized===true||
        node.cancellation_requested===true||node.state==="cancelled"))throw Error();
    if(operation==="revoke_node_authorization"&&(node.grant_revocable??node.auto_authorized)!==true)throw Error();
    if(!await confirmGraphAction(root,report,node,operation))return;
    const request={id:root,operation,graph_root:root,graph_digest:report.graph_digest,consent:true,
      ...(operation==="authorize_nodes"?{graph_nodes:[node.id]}:{graph_node:node.id})};
    const refreshed=await routeRequest("routes",request);
    if(refreshed.id!==root||refreshed.graph_digest!==report.graph_digest||refreshed.operation!==operation)throw Error();
    if(operation==="authorize_nodes"?
        !Array.isArray(refreshed.graph_nodes)||refreshed.graph_nodes.length!==1||refreshed.graph_nodes[0]!==node.id:
        refreshed.graph_node!==node.id)throw Error();
    if(operation==="cancel_node"||operation==="cancel_branch"){
      const selected=refreshed.cancelled_nodes,receipts=refreshed.cancellations,
        finalId=typeof report.final_node_id==="string"?report.final_node_id:(report.nodes[report.nodes.length-1]?.id??"finish");
      if(!Array.isArray(selected)||selected.length<1||selected.length>15||new Set(selected).size!==selected.length||
          !selected.includes(node.id)||!selected.every(id=>typeof id==="string"&&report.nodes.some((n:Row)=>n.id===id))||
          (operation==="cancel_node"&&(selected.length!==1||selected[0]!==node.id))||
          (node.id!==finalId&&selected.includes(finalId))||!Array.isArray(receipts)||
          new Set(receipts.map((item:Row)=>item.job_id)).size!==receipts.length||!receipts.every((item:Row)=>
            typeof item.job_id==="string"&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(item.job_id)&&
            selected.includes(item.node)&&report.nodes.some((n:Row)=>n.id===item.node&&(!n.job_id||n.job_id===item.job_id))))throw Error();
      try{await openGraph(root);}catch{
        if(!current())throw Error();
        output.replaceChildren();text(output,"Cancellation was recorded, but the current graph could not be refreshed.");
        button(output,"Refresh graph",()=>openGraph(root));
      }
      text(output,"Nodes selected for cancellation: "+selected.join(", "));
      details(output,"Confirmed cancellation receipt",refreshed);
      return;
    }
    if(refreshed.state!=="bound"||!Array.isArray(refreshed.nodes)||
        refreshed.nodes.filter((item:Row)=>item.id===node.id).length!==1)throw Error();
    // The mutation response contains a newly read authoritative graph. Never
    // turn a local checkbox or an accepted request into an optimistic grant.
    renderGraph(root,refreshed);
  }

  function renderGraph(root:string,report:Row){
    output.replaceChildren();text(output,"Reviewed graph · "+report.state+" · objective "+graphLabel(report.objective_state));
    text(output,"Binding a plan grants no execution permission. Fixed-input tool and knowledge nodes can be authorized separately for automatic advancement. Model and media requests require their own exact review.");
    const authority=report.authorization_overview;
    if(authority&&typeof authority.state==="string"&&Number.isInteger(authority.current_grants)&&Number.isInteger(authority.pending_nodes)&&Number.isInteger(authority.nodes_requiring_review))
      text(output,"Authorization: "+graphLabel(authority.state)+". Current grants: "+authority.current_grants+" of "+authority.pending_nodes+" pending nodes; exact review required: "+authority.nodes_requiring_review+".");
    if(Array.isArray(report.objective_waits)&&report.objective_waits.length)text(output,"Current branch waits (may overlap): "+report.objective_waits.map((wait: string)=>graphLabel(wait)).join("; ")+".");
    if(typeof report.reconciliation_reason==="string")text(output,"Reconciliation: "+graphLabel(report.reconciliation_reason)+". Uncertain attempts cannot be replayed.");
    if(report.execution_history_erased===true)text(output,"Some retained attempts were erased. Historical states do not establish current execution or released evidence.");
    if(report.omitted_work===true)text(output,"Some original work was omitted or unavailable.");
    if(report.synthesis_history_unavailable===true)text(output,"Prior release unavailable. Continuation blocked.");
    if(report.citation_review?.length)sourceReferences(output,report.citation_review);
    if(report.missing_citations?.length)text(output,"Missing source citations · "+report.missing_citations.join(", "));
    for(const part of report.synthesis_parts??[]){
      if(part.manifest_digest)text(output,"Manifest SHA-256 "+part.manifest_digest);
      text(output,part.node+" · "+part.finish_reason+" · "+part.prompt_tokens+" input and "+part.completion_tokens+" output tokens","h4");
      text(output,part.text);
      text(output,"Receipt "+part.job_id);
    }
    if(report.synthesis_output_limited===true)text(output,"Final synthesis reached its output token limit. In adaptive plans, select Final synthesis and propose a continuation. Accept the plan, then review the new local model, token budget and resources before authorizing.");
    if(report.graph_digest)details(output,"Exact graph identity",{root,revision:report.graph_revision,digest:report.graph_digest});
    if(Number.isInteger(report.graph_revision))text(output,"Graph revision "+report.graph_revision);
    button(output,"Objective resources and budget ceilings",()=>openResources(root,report.graph_digest));
    if(report.state==="bound")button(output,"Adaptive plans, alternatives and immutable history",()=>openAdaptation(root));
    if(report.state==="review")button(output,"Bind reviewed plan",async()=>{
      if(window.confirm("Bind the displayed plan without authorizing any provider request?"))await openGraph(root,report.graph_digest);
    });
    for(const n of report.nodes??[]){
      const finalNode=n.id===(report.final_node_id??"finish");
      const panel=card(n.id+" · "+(finalNode?"Final synthesis":n.action)+" · "+(n.status_label??graphLabel(n.execution_status??n.state)));text(panel,n.objective);
      text(panel,(n.authorization_status?"Authorization: ":"Automatic authorization: ")+
        graphLabel(n.authorization_status??n.auto_authorization_state??"not_authorized"));
      text(panel,"Dependencies ready: "+(n.ready?"Yes":"No"));
      text(panel,"Dependencies: "+(n.after.join(", ")||"Planner release")+" · output cap "+n.max_output);
      if(n.when)text(panel,"Condition: "+n.when.field+" "+n.when.op+" "+(n.when.value??"")+" from "+n.when.node);
      if(n.tool)text(panel,"Tool: "+n.tool);
      if(typeof n.input==="string"){
        text(panel,n.input.length?"Fixed input":"Fixed input is empty");
        text(panel,n.input,"pre");
      }
      if(n.action==="media"){
        if(n.job_id)text(panel,neuralExecutionLabel(n.neural_execution,n.job_id));
        if(typeof n.neural_replacement_reason==="string")
          text(panel,"Neural replacement: "+n.neural_replacement_reason.replaceAll("_"," "));
        if(typeof n.family==="string")text(panel,"Media family: "+n.family);
        if(typeof n.prompt==="string")text(panel,n.prompt,"pre");
        if(Number.isInteger(n.seed))text(panel,"Seed: "+String(n.seed));
      }
      if(n.skipped_dependencies?.length)text(panel,"Skipped: "+n.skipped_dependencies.join(", "));
      if(n.unavailable_dependencies?.length)text(panel,"Unavailable: "+n.unavailable_dependencies.join(", "));
      if(n.pending_dependencies?.length)text(panel,"Pending: "+n.pending_dependencies.join(", "));
      if(n.uncertain_dependencies?.length)text(panel,"Uncertain: "+n.uncertain_dependencies.join(", "));
      if(n.join_notice)text(panel,n.join_notice);
      const statusReason=n.status_reason??n.blocked_reason;
      if(statusReason)text(panel,statusReason);
      if(n.attempt_erased===true)text(panel,"Erased attempt · Historical state: "+(n.erased_attempt_state??"unknown")+". No current job or reusable result.");
      else if(n.execution_state)text(panel,"Execution: "+n.execution_state);
      const cancelled=n.cancellation_requested===true||n.state==="cancelled";
      if(n.cancellation_requested===true)text(panel,"Cancellation requested");
      details(panel,"Recorded state",{state:n.state,execution_state:n.execution_state,attempt_erased:n.attempt_erased,erased_attempt_state:n.erased_attempt_state,
        auto_authorization_state:n.auto_authorization_state,blocked_reason:n.blocked_reason,cancellation_requested:n.cancellation_requested});
      if(report.state==="bound"&&typeof report.graph_digest==="string"){
        if(!cancelled&&n.attempt_erased!==true&&!n.job_id&&n.auto_authorized!==true&&["tool","knowledge"].includes(n.action)&&
            typeof n.tool==="string"&&typeof n.input==="string")
          button(panel,"Authorize this fixed-input node",()=>graphAction(root,report,n,"authorize_nodes"));
        if((n.grant_revocable??n.auto_authorized)===true)
          button(panel,"Revoke automatic authorization",()=>graphAction(root,report,n,"revoke_node_authorization"));
        if(!cancelled&&n.attempt_erased!==true&&(!n.job_id||n.state==="queued"||n.state==="running"))
          button(panel,n.pending_continuation?"Decline continuation and cancel node":"Cancel node",()=>graphAction(root,report,n,"cancel_node"));
        if(!finalNode)button(panel,"Cancel branch",()=>graphAction(root,report,n,"cancel_branch"));
      }
      if(n.job_id)text(panel,n.job_id);
      if(n.ready&&!n.join_overflow&&!cancelled&&n.attempt_erased!==true)button(panel,"Review exact node route",()=>preview(false,{root,node:n.id,digest:report.graph_digest,streaming:n.action==="media"&&n.prompt==="captions-stream"}));
    }
    button(output,"Refresh graph",()=>openGraph(root));
  }
  button(page,"Preview routes",()=>preview(false));button(page,"History and resources",()=>preview(true));
}

function approvals(){
  const delivery=document.createElement("section");page.append(delivery);
  const reviewedWorkspace=space.value,reviewedActor=actor;
  workspaceDelivery(delivery,reviewedWorkspace,reviewedActor,payload=>call("library",payload),
    ()=>delivery.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Approvals");
  button(page,"Load document requests",async()=>{
    const rows:Row[]=await call("approvals",{operation:"list"});
    output.replaceChildren();
    if(!rows.length)text(output,"No document requests.");
    for(const row of rows){
      if(row.workspace_id!==space.value || row.action!=="share_document")throw Error();
      const panel=card(row.title+" · "+row.state);
      text(panel,JSON.stringify(row,null,2),"pre");
      const mine=row.requester_id===actor;
      const actions=mine?(row.state==="approved"?["execute","revoke"]:row.state==="pending"?["revoke"]:[]):row.state==="pending"?["approve","reject"]:[];
      for(const op of actions)button(panel,op,async()=>{
        if(window.confirm(op+" this exact document revision?"))show(await call("approvals",{
          operation:op,id:row.id,content_digest:row.content_digest}));
      });
    }
  });
}

function market(){
  const kind=select("Template",["agent","workflow"]);
  button(page,"Open workspace templates",async()=>{
    const workspace=space.value,user=actor,category=kind.value;
    if(category!=="agent"&&category!=="workflow")throw Error();
    output.replaceChildren();
    const container=card("Template library and marketplace");
    const current=()=>container.isConnected&&kind.isConnected&&category===kind.value&&workspace===space.value&&user===actor;
    await workspaceMarketplace(container,workspace,user,category,async payload=>{
      if(!current())throw Error();
      const result=await call("library",payload);
      if(!current())throw Error();
      return result;
    },current);
  });
}

function neuralExecutionLabel(facts:Row|undefined, job:string):string {
  if(!facts || facts.job_id!==job)return "Independent process release information unavailable.";
  const keys=["processing_state","release_state","publication_state","settlement_state"];
  if(keys.some(key=>typeof facts[key]!=="string"))return "Independent process release information unavailable.";
  const names=["Processing","Release","Publication","Settlement"];
  return keys.map((key,index)=>names[index]+": "+facts[key].replaceAll("_"," ")).join(" · ")+
    " · "+facts.confirmed_attempts+" of "+facts.attempts+" attempts confirmed; "+
    facts.primary_holds+" primary and "+facts.delegated_holds+" delegated holds retained."+
    (facts.reconciliation_required?" Reconciliation required; native release is not inferred.":"")+
    (facts.replacement_state==="blocked"?" Replacement not authorized.":facts.replacement_state==="review_required"?" Fresh exact replacement review available; not an automatic retry.":"");
}

function media(){
  const prompt=field("Question, prompt or speech text"),seed=field("Seed","0");
  const reviewedActor=actor,reviewedWorkspace=space.value;
  const current=()=>prompt.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace;
  async function mediaRequest(payload:Row):Promise<Row>{
    if(!current())throw Error();
    const result=await call("workflow",payload);
    if(!current()||result?.actor_id!==reviewedActor||result?.workspace_id!==reviewedWorkspace)throw Error();
    return result;
  }

  async function openCaptions(region:HTMLElement,job:Row){
    await captionMedia(region,reviewedWorkspace,reviewedActor,job,mediaRequest,current);
  }
  const terms=field("Find retained prompts, files and visual answers");
  button(page,"Search private results",()=>refresh(terms.value.trim()));
  button(page,"Refresh private media jobs",()=>refresh());
  async function refresh(query?:string){
    const base={operation:"neural_media"};
    const view=await mediaRequest({...base,action:"list",query});
    output.replaceChildren();
    if(!view.deployments.length&&!query)text(output,"No available deployments.");
    if(query&&!view.jobs.length)text(output,"No matching private results.");
    if(!Array.isArray(view.erased_history))text(output,"Erased execution history unavailable.");
    else if(view.erased_history.length){
      const history=card("Recent erased execution history");
      for(const h of view.erased_history)text(history,h.job_id+" · History erased · "+h.confirmed_attempts+
        " of "+h.attempts+" releases confirmed · "+h.primary_holds+" primary and "+h.delegated_holds+" delegated holds retained.");
    }
    for(const route of view.deployments){
      const node=card(route.family+" · "+route.model);text(node,JSON.stringify(route,null,2),"pre");
      const vision=view.inputs[route.family];
      const operations=view.presets[route.family];
      const preset=document.createElement("select");
      if(operations){
        for(const op of operations)preset.add(new Option(op,op));
        text(node,"Offline operation","label").append(preset);
        text(node,"Clips are silent. Use extract-soundtrack for video audio.");
      }
      const menu=document.createElement("select");
      const captionMenu=document.createElement("select");
      if(vision){
        menu.add(new Option("Choose private upload",""));
        for(const f of view.sources)if(vision.includes(f.mime))menu.add(new Option(f.title+" · "+f.mime+" · "+f.object,f.token));
        text(node,"Private file","label").append(menu);
      }
      if(route.family==="video-understanding"){
        captionMenu.add(new Option("No sidecar captions",""));
        for(const f of view.sources)if(["text/vtt","application/x-subrip"].includes(f.mime))
          captionMenu.add(new Option(f.title+" · "+f.mime,f.token));
        text(node,"Optional subtitle or caption file","label").append(captionMenu);
        text(node,"Video frames, local audio transcript and optional sidecar captions share one source-bound job.");
      }
      const replacement=document.createElement("select");
      replacement.add(new Option("New independent request",""));
      for(const job of view.jobs)if(job.execution?.replacement_state==="review_required" &&
        ["digest","family","revision","device"].every(key=>job.route[key]===route[key]))
        replacement.add(new Option("Fresh exact review of "+job.id+" (seed "+job.seed+")",job.id));
      text(node,"Request identity","label").append(replacement);
      button(node,vision?"Process selected upload":"Authorize generation",async()=>{
        if((!operations&&!prompt.value)||(vision&&!menu.value))throw Error();
        if(replacement.value&&!window.confirm("Authorize a new job using the exact previously reviewed deployment and inputs?"))return;
        show(await mediaRequest({...base,action:"submit",id:uuid(),consent:true,route,replaces:replacement.value||undefined,
          source:vision?menu.value:undefined,caption_source:route.family==="video-understanding"&&captionMenu.value?captionMenu.value:undefined,
          prompt:operations?preset.value:prompt.value,seed:operations?0:Number(seed.value)}));
      });
    }
    for(const job of view.jobs){
      const node=card(job.route.model+" · "+job.state);
      text(node,job.id+" · expires "+job.expires_at);details(node,"Receipt",job.receipt);
      text(node,neuralExecutionLabel(job.execution,job.id));
      if(job.longform===true){
        let progress:HTMLElement|undefined;
        button(node,"Long-form chunk progress and private partial exports",async()=>{
          progress?.remove();progress=document.createElement("section");node.append(progress);
          const region=progress;
          await longformMedia(region,reviewedWorkspace,reviewedActor,job.id,mediaRequest,()=>current()&&region.isConnected);
        });
      }
      if(job.streaming_captions===true){
        let progress:HTMLElement|undefined;
        button(node,"Streaming PCM progress and private partial exports",async()=>{
          progress?.remove();progress=document.createElement("section");node.append(progress);
          const region=progress;
          await streamingCaptionMedia(region,reviewedWorkspace,reviewedActor,job.id,mediaRequest,()=>current()&&region.isConnected);
        });
      }
      if(job.video_intervals===true){
        let progress:HTMLElement|undefined;
        button(node,"Sampled video interval progress and private exports",async()=>{
          progress?.remove();progress=document.createElement("section");node.append(progress);
          const region=progress;
          await videoIntervalMedia(region,reviewedWorkspace,reviewedActor,job.id,mediaRequest,()=>current()&&region.isConnected);
        });
      }
      if(job.receipt)button(node,"Open verified private result",async()=>{
        const row=(await mediaRequest({...base,action:"read",id:job.id})).jobs[0];
        if(row.id!==job.id || row.receipt.sha256!==job.receipt.sha256 || row.data.length>699052)throw Error();
        const bytes=Uint8Array.from(atob(row.data),v=>v.charCodeAt(0));
        const hash=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",bytes)),v=>v.toString(16).padStart(2,"0")).join("");
        const suffix=new Map([["image/png","png"],["video/mp4","mp4"],["audio/wav","wav"],["text/plain","txt"],["text/vtt","vtt"],["application/x-subrip","srt"]]).get(row.receipt.mime);
        if(!suffix||hash!==row.receipt.sha256||bytes.length!==row.receipt.bytes)throw Error();
        const panel=document.createElement("div");node.append(panel);
        const blob=new Blob([bytes],{type:row.receipt.mime});
        if(["txt","srt","vtt"].includes(suffix))text(panel,new TextDecoder("utf-8",{fatal:true}).decode(bytes),"pre");
        if(suffix==="mp4"){
          const player=document.createElement("video");
          player.controls=true;player.playsInline=true;player.preload="metadata";
          player.setAttribute("aria-label","Verified private video result");
          player.style.maxWidth="100%";player.style.maxHeight="420px";
          const objectUrl=URL.createObjectURL(blob);player.src=objectUrl;
          panel.append(player);
          const cleanup=()=>{player.pause();player.removeAttribute("src");player.load();URL.revokeObjectURL(objectUrl);};
          const observer=new MutationObserver(()=>{if(!panel.isConnected){observer.disconnect();cleanup();}});
          observer.observe(output,{childList:true,subtree:true});
          player.addEventListener("emptied",()=>observer.disconnect(),{once:true});
          panel.addEventListener("remove",cleanup,{once:true});
          (panel as HTMLElement & {disposeVideo?:()=>void}).disposeVideo=()=>{observer.disconnect();cleanup();};
        }
        if(suffix==="png"){
          const image=new Image();image.alt="Private result";
          image.src="data:image/png;base64,"+row.data;panel.append(image);
        }
        if(suffix==="wav"){
          button(panel,"Play private audio",async()=>{
            const context=new AudioContext();
            try{
              const clip=await context.decodeAudioData(bytes.slice().buffer);
              if(clip.duration>12||!panel.isConnected)throw Error();
              const audio=context.createBufferSource();audio.buffer=clip;audio.connect(context.destination);
              const observer=new MutationObserver(()=>{if(!panel.isConnected)void context.close();});
              observer.observe(output,{childList:true,subtree:true});
              audio.onended=()=>{observer.disconnect();if(context.state!=="closed")void context.close();};
              button(panel,"Stop audio",async()=>{if(context.state!=="closed")audio.stop();});
              await context.resume();audio.start();
            }catch{await context.close();throw Error();}
          });
        }
        button(panel,"Download private result",async()=>download(panel,row.id+"."+suffix,blob));
        button(panel,"Close result",async()=>{
          (panel as HTMLElement & {disposeVideo?:()=>void}).disposeVideo?.();
          panel.remove();
        });
      });
      if(job.state==="succeeded"&&["speech-caption-srt","speech-caption-vtt"].includes(job.route.family)&&
          ["application/x-subrip","text/vtt"].includes(job.receipt?.mime)&&job.receipt.source_token&&job.receipt.source_sha256){
        let editor:HTMLElement|undefined;
        button(node,"Caption text revisions and SRT/WebVTT export",async()=>{
          editor?.remove();editor=document.createElement("section");node.append(editor);
          await openCaptions(editor,job);
        });
      }
      const op=["queued","running"].includes(job.state)?"cancel":"erase";
      if(op==="cancel"&&job.execution?.can_cancel===false)text(node,"Cancellation requested. Refresh for release evidence.");
      else button(node,op,async()=>{
        if(window.confirm(op+" this media job?"))show(await mediaRequest({...base,action:op,id:job.id,consent:op==="erase"}));
      });
    }
  }
}

const watch=byId<HTMLInputElement>("watch");
let timer:number|undefined;
function endWatch(){
  window.clearInterval(timer);timer=undefined;watch.checked=false;byId("notice").textContent="";
}
watch.onchange=()=>{
  window.clearInterval(timer);timer=undefined;byId("notice").textContent="";
  if(!watch.checked||!space.value)return;
  const workspace=space.value,user=actor;
  let previous="",polling=false;
  async function update(){
    if(busy||polling||!watch.checked)return;
    polling=true;
    try{
      const rows:Row[]=await call("local",{operation:"list"});
      if(workspace!==space.value||user!==actor||!watch.checked)return;
      const next=JSON.stringify(rows.map(row=>[row.id,row.state]));
      if(previous&&previous!==next){
        byId("notice").textContent="Run activity changed. Open Activity for details.";
        await invoke("desktop_notify");
      }
      previous=next;
    }catch{
      if(workspace===space.value&&user===actor){endWatch();byId("notice").textContent="Activity monitoring stopped. Check your session.";}
    }finally{polling=false;}
  }
  timer=window.setInterval(()=>void update(),30000);void update();
};

function knowledgeIndexReview(current:()=>boolean, inspect:(kind:string,id:string)=>Promise<void>){
  const panel=document.createElement("section");
  const notice=text(panel,"");notice.setAttribute("role","status");
  const results=document.createElement("div");
  const validID=(id:unknown)=>typeof id==="string"&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(id);
  async function request(payload:Row){
    const reply=await call("knowledge",payload);
    if(!current()||reply?.operation!==payload.operation||reply.data?.actor_id!==actor||
        reply.data.workspace_id!==space.value)throw Error();
    return reply.data;
  }
  button(panel,"Review duplicates and local indexes",async()=>{
    if(!current())return;
    results.replaceChildren();
    notice.textContent="Review unavailable. Check that local semantic knowledge is enabled.";
    const review=await request({operation:"consolidate"});
    if(!current())return;
    if(!Array.isArray(review.documents)||review.documents.length>100||!Array.isArray(review.matches)||
        review.matches.length>50||typeof review.truncated!=="boolean")throw Error();
    const docs=new Map<string,Row>();
    for(const doc of review.documents){
      if(!validID(doc.id)||docs.has(doc.id)||typeof doc.title!=="string"||[...doc.title].length>160||
          typeof doc.revision!=="string"||!/^[0-9a-f]{64}$/.test(doc.revision)||
          (doc.publication_id!==null&&!validID(doc.publication_id)))throw Error();
      docs.set(doc.id,doc);
    }
    const view=document.createElement("div");
    if(!review.matches.length)text(view,"No matches found in this review.");
    for(const pair of review.matches){
      if(!validID(pair.left_id)||!validID(pair.right_id)||pair.left_id>=pair.right_id||
          !["document","memory"].includes(pair.kind)||!["exact","cosine"].includes(pair.method)||
          typeof pair.similarity!=="number"||!Number.isFinite(pair.similarity)||pair.similarity<0.85||pair.similarity>1||
          (pair.method==="exact"&&pair.similarity!==1)||(pair.kind==="memory"&&pair.method!=="exact"))throw Error();
      text(view,pair.method==="exact"?"Exact copy":(pair.similarity*100).toFixed(1)+"% similarity");
      for(const id of [pair.left_id,pair.right_id]){
        const doc=docs.get(id);
        if(pair.kind==="document"&&!doc)throw Error();
        button(view,"Inspect "+(pair.kind==="memory"?"memory":doc?.title)+" · "+id,async()=>{
          if(current()&&view.isConnected)await inspect(pair.kind,id);
        });
      }
    }
    text(view,"Clearing an index keeps the document and keyword search. Rebuild to restore semantic search.");
    for(const doc of docs.values()){
      if(!doc.publication_id)continue;
      const check=document.createElement("input");check.type="checkbox";check.autocomplete="off";
      text(view,"Clear the local search index for "+doc.title+" · "+doc.id,"label").prepend(check);
      button(view,"Clear index",async()=>{
        if(!current()||!view.isConnected)return;
        if(!check.checked){notice.textContent="Confirm the document before clearing its index.";return;}
        results.replaceChildren();
        notice.textContent="Index change unconfirmed. Review current indexes before another change.";
        const receipt=await request({operation:"invalidate_index",document_id:doc.id,
          revision:doc.revision,publication_id:doc.publication_id,confirm:true});
        if(!current()||receipt.document_id!==doc.id||receipt.revision!==doc.revision||
            receipt.publication_id!==doc.publication_id||typeof receipt.reused!=="boolean")throw Error();
        notice.textContent="The reviewed index was cleared. A later rebuild is unaffected.";
      });
    }
    results.append(view);
    notice.textContent="Exact copies and similar documents at 85% or higher. No sources were changed."+
      (review.truncated?" Only a subset of matches or sources is shown.":"");
  });
  panel.append(results);page.append(panel);
}

function documentPreview(title:HTMLInputElement|HTMLTextAreaElement,body:HTMLInputElement|HTMLTextAreaElement,media:HTMLSelectElement){
  const formats:Record<string,string>={txt:"text/plain",md:"text/markdown",csv:"text/csv",json:"application/json"};
  const workspace=space.value,owner=actor;
  const picker=document.createElement("input");
  picker.type="file";picker.accept=".txt,.md,.csv,.json,.pdf,.png,.docx,.odt,.ods,.odp,.xlsx,.pptx";
  text(page,"Text, Markdown, CSV and JSON stay on this device until ingestion. Office files, PDFs and PNGs go to the workspace for extraction.");
  const pictures=document.createElement("input");pictures.type="checkbox";
  text(page,"Recognize up to three embedded DOCX, ODT or PPTX PNGs, including potentially hidden text","label").prepend(pictures);
  text(page,"Preview a private document up to 32 KiB","label").append(picker);
  const preview=document.createElement("section");page.append(preview);
  const current=()=>preview.isConnected&&space.value===workspace&&actor===owner&&tab.value==="Knowledge";
  picker.onchange=()=>preview.replaceChildren();
  button(page,"Preview selected document",async()=>{
    const file=picker.files?.[0];
    const kind=file?.name.match(/\.(txt|md|csv|json|pdf|png|docx|odt|ods|odp|xlsx|pptx)$/i)?.[1].toLowerCase();
    preview.replaceChildren();
    if(!file||!kind||!file.size||file.size>32768){
      status.textContent="Choose a supported document between 1 byte and 32 KiB.";return;
    }
    try{
      const includeImages=pictures.checked&&["docx","odt","pptx"].includes(kind);
      pictures.checked=false;
      const bytes=new Uint8Array(await file.arrayBuffer());
      if(!current()||picker.files?.[0]!==file)return;
      if(bytes.length!==file.size)throw Error();
      let value:string;
      if(formats[kind]){
        value=new TextDecoder("utf-8",{fatal:true}).decode(bytes);
      }else{
        const result=await call("knowledge",{operation:"office_preview",kind,include_images:includeImages,
          content:btoa(String.fromCharCode(...bytes))});
        if(!current()||picker.files?.[0]!==file)return;
        if(result?.operation!=="office_preview"||typeof result.data!=="string")throw Error();
        value=result.data;
      }
      if(!value.trim()||value.includes("\0")||new TextEncoder().encode(value).length>32768)throw Error();
      text(preview,"Review the text before saving.");
      text(preview,value,"pre");
      button(preview,"Use preview in private editor",async()=>{
        if(!current()||picker.files?.[0]!==file||!preview.childElementCount)return;
        if((title.value||body.value)&&!window.confirm("Replace the document title and unsaved editor text?"))return;
        title.value=Array.from(file.name).slice(0,160).join("");body.value=value;
        media.value=formats[kind]??"text/plain";
        preview.replaceChildren();picker.value="";
        status.textContent="Review the editor before saving.";
      });
    }catch{
      if(current())status.textContent="Preview unavailable. Check the file, workspace access and enabled converters.";
    }
  });
}

function render(){
  page.replaceChildren();output.replaceChildren();status.textContent="";
  if(!space.value){text(page,"Select an active membership to continue.");return;}
  switch(tab.value){
    case "Objectives":routes();break;
    case "Hosted chat":hostedChat();break;
    case "Local chat":{
      const prompt=field("Private message","",true),parent=field("Optional previous message ID");
      mountCopies(prompt);
      button(page,"Send locally",async()=>runs([await call("local",{
        operation:"submit",mode:"chat",id:uuid(),prompt:prompt.value,parent_id:parent.value.trim()||undefined,
      })],"local"));
      button(page,"Recent messages",async()=>runs(await call("local",{operation:"list"}),"local"));
      break;
    }
    case "Activity":{
      if(["owner","admin"].includes(space.selectedOptions[0]?.dataset.role??"")){
        const container=document.createElement("section");page.append(container);
        const workspace=space.value,user=actor,organization=space.selectedOptions[0]?.dataset.organization??null;
        workspaceAuditActivity(container,workspace,user,organization,payload=>call("auditActivity",payload),
          ()=>container.isConnected&&space.value===workspace&&actor===user&&tab.value==="Activity");
      }
      text(page,"Model execution activity","h3");
      for(const provider of ["local","gemini"])button(page,"Recent "+provider+" runs",async()=>{
        const rows=await call(provider,{operation:"list"});
        runs(rows,provider);
        const count=rows.filter((r:Row)=>["queued","running"].includes(r.state)).length;
        status.textContent=count+" pending in these results.";
      });
      const id=field("Run ID");
      button(page,"Hosted plan and next requests",()=>hosted(id.value));
      command("Retained hosted evidence","gemini",()=>({operation:"objective_recovery",root_id:id.value}));
      for(const service of ["local","gemini"])button(page,"Recover "+service+" activity",async()=>{
        runs([await call(service,{id:id.value,operation:"read"})],service);
      });
      break;
    }
    case "Approvals":approvals();break;
    case "Personal providers":{
      const panel=document.createElement("section");page.append(panel);
      const workspace=space.value,user=actor;
      personalProviders(panel,payload=>{
        if(!panel.isConnected||space.value!==workspace||actor!==user)throw Error();
        return call("personalProviders",payload);
      },button);
      break;
    }
    case "Training":{
      const container=document.createElement("section");page.append(container);
      const workspace=space.value,user=actor,role=space.selectedOptions[0]?.dataset.role??"viewer";
      void workspaceTraining(container,workspace,user,role,payload=>call("training",payload),
        ()=>container.isConnected&&space.value===workspace&&actor===user&&tab.value==="Training");
      break;
    }
    case "Knowledge":{
      const lifecycleContainer=document.createElement("section");page.append(lifecycleContainer);
      const reviewedWorkspace=space.value,reviewedActor=actor;
      const lifecycle=workspaceKnowledgeLifecycle(lifecycleContainer,reviewedWorkspace,reviewedActor,payload=>call("knowledgeLifecycle",payload),
        ()=>lifecycleContainer.isConnected&&space.value===reviewedWorkspace&&actor===reviewedActor&&tab.value==="Knowledge");
      knowledgeIndexReview(
        ()=>lifecycleContainer.isConnected&&space.value===reviewedWorkspace&&actor===reviewedActor&&tab.value==="Knowledge",
        async(kind,id)=>{await lifecycle.read(kind,id);lifecycleContainer.scrollIntoView({block:"start"});});
      for(const operation of ["documents","ingests","filing","memories"])
        command(operation,"knowledge",()=>({operation}));
      const query=field("Query"),collection=field("Collection filter"),method=select("Search method",["text","vector","hybrid"]);
      command("Search with citations","knowledge",()=>({operation:"search",query:query.value,
        collection:collection.value||undefined,method:method.value}));
      const editor=document.createElement("fieldset");page.append(editor);
      const title=field("Document title"),body=field("Private content","",true);
      const media=select("Document format",["text/plain","text/markdown","text/csv","application/json"]);
      documentPreview(title,body,media);
      button(page,"Copy local draft into editor",async()=>{
        if(body.value&&!window.confirm("Replace unsaved editor text?"))return;
        body.value=(document.getElementById("draft") as HTMLTextAreaElement).value;
        media.value="text/plain";
      });
      while(editor.nextSibling)editor.append(editor.nextSibling);
      const pendingStatus=text(page,"");pendingStatus.setAttribute("role","status");
      let pending:Row|undefined;
      const submit=document.createElement("button"),abandon=document.createElement("button");
      submit.type=abandon.type="button";
      const reflect=()=>{
        editor.disabled=Boolean(pending);
        submit.textContent=pending?"Retry same document":"Ingest private text";
        abandon.hidden=!pending;
        pendingStatus.textContent=pending?
          "Request "+pending.id+" awaits confirmation. Check ingestion jobs before starting a new request.":"";
      };
      submit.onclick=()=>void action(async()=>{
        const current=()=>editor.isConnected&&space.value===reviewedWorkspace&&actor===reviewedActor;
        if(!current())return;
        if(!pending){
          if(!title.value.trim()||Array.from(title.value).length>160||!body.value.trim()||
              new TextEncoder().encode(body.value).length>32768){
            status.textContent="Enter a title up to 160 characters and content up to 32 KiB.";return;
          }
          pending={operation:"ingest",id:uuid(),title:title.value,content:body.value,
            media_type:media.value,visibility:"private"};
          reflect();
        }
        const request=pending;
        const result=await call("knowledge",request);
        if(!current()||pending!==request)return;
        if(result?.operation!=="ingest"||result.data?.id!==request.id||
            typeof result.data.document_id!=="string"||
            !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(result.data.document_id)||
            !["queued","running","succeeded","failed","cancelled","reconciliation_required"].includes(result.data.state))throw Error();
        pending=undefined;reflect();
        title.value=body.value="";media.value="text/plain";
        show(result);
      });
      abandon.textContent="Abandon retry and edit";
      abandon.onclick=()=>{if(!busy){pending=undefined;reflect();}};
      page.append(submit,abandon);reflect();
      const days=field("Memory lifetime in days","7");
      command("Save private memory","knowledge",()=>({operation:"remember",content:body.value,visibility:"private",retention_days:Number(days.value)}));
      const id=field("Document or memory ID");
      const rebuildStatus=text(page,"");rebuildStatus.setAttribute("role","status");
      let rebuild:{id:string;document_id:string;operation:"reindex"}|undefined;
      const rebuildButton=document.createElement("button"),discard=document.createElement("button");
      rebuildButton.type=discard.type="button";
      discard.textContent="Abandon rebuild retry without cancelling the job";
      const displayRebuild=()=>{
        discard.hidden=!rebuild;
        rebuildButton.textContent=rebuild?"Retry same rebuild":"Rebuild local search index";
        rebuildStatus.textContent=rebuild?"Unconfirmed rebuild "+rebuild.id+" for "+rebuild.document_id+". Check ingestion jobs before resubmitting.":"";
      };
      discard.onclick=()=>{if(!busy){rebuild=undefined;displayRebuild();}};
      rebuildButton.onclick=()=>void action(async()=>{
        const current=()=>id.isConnected&&space.value===reviewedWorkspace&&actor===reviewedActor;
        if(!current())return;
        if(!rebuild){
          const target=id.value.trim().toLowerCase();
          if(!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(target)){
            status.textContent="Enter a document ID to rebuild its local search index.";return;
          }
          rebuild={id:uuid(),document_id:target,operation:"reindex"};displayRebuild();
        }
        const request=rebuild;
        const result=await call("knowledge",request);
        if(!current()||rebuild!==request)return;
        if(result?.operation!=="reindex"||result.data?.id!==request.id||result.data.document_id!==request.document_id||
            !["queued","running","succeeded","failed","cancelled","reconciliation_required"].includes(result.data.state))throw Error();
        rebuild=undefined;displayRebuild();show(result);
      });
      page.append(rebuildButton,discard);displayRebuild();
      for(const item of ["document","memory"])button(page,"Inspect "+item+" lifecycle before deletion",async()=>{
        await lifecycle.read(item,id.value);lifecycleContainer.scrollIntoView({block:"start"});
      });
      break;
    }
    case "Workflows":{
      const renderSpace=space.value,renderActor=actor;
      privateMedia(page,renderSpace,renderActor,()=>tab.value==="Workflows"&&space.value===renderSpace&&actor===renderActor,call,button,download);
      mediaRender(page,renderSpace,renderActor,()=>tab.value==="Workflows"&&space.value===renderSpace&&actor===renderActor,
        payload=>call("workflow",payload),button,download);
      command("Tool catalog","workflow",()=>({operation:"catalog"}));
      command("Jobs","workflow",()=>({operation:"list"}));
      command("Schedules","schedules",()=>({operation:"list"}));
      const id=field("Workflow job ID");
      for(const operation of ["progress","cancel"])command(operation,"workflow",()=>({operation,id:id.value}));
      button(page,"Read results",async()=>{
        const workspace=space.value, owner=actor, source=id.value.toLowerCase();
        const current=()=>space.value===workspace && actor===owner && tab.value==="Workflows" && id.value.toLowerCase()===source;
        const job=await call("workflow",{operation:"read",id:source});
        if(!current() || job.id!==source || job.resource_id!==source || job.kind!=="workflow_run" ||
           job.workspace_id!==workspace || job.actor_id!==owner)throw Error();
        show(job);
        workflowHandoff(output,job,workspace,owner,payload=>call("local",payload),current);
      });
      const plan=field("Workflow node array (JSON)","[]",true);
      const lineTool=select("Tool per line",["text_stats","sha256","json_keys"]);
      const lines=field("2–8 nonblank lines for an empty plan","",true);
      lines.maxLength=8192;
      button(page,"Prepare one step per line",async()=>{
        if(!/^\s*(?:\[\s*\])?\s*$/.test(plan.value)){
          status.textContent="Clear the current plan before preparing another.";
          return;
        }
        const inputs=lines.value.replace(/\n$/,"").split("\n");
        if(inputs.length<2||inputs.length>8||inputs.some(value=>!value.trim()||value.includes("\0")||new TextEncoder().encode(value).length>8192)){
          status.textContent="Use 2–8 nonblank lines of at most 8192 bytes each.";
          return;
        }
        plan.value=JSON.stringify(inputs.map((input,i)=>({id:"node_"+(i+1),tool:lineTool.value,input})),null,2);
        status.textContent="Review each step before submitting.";
        plan.focus();
      });
      command("Submit this plan to the isolated tool worker","workflow",()=>({operation:"submit",id:uuid(),plan:JSON.parse(plan.value)}));
      break;
    }
    case "Studios":{
      const studio=select("Studio",["research","coding","documents","data","creative"]);
      const project=field("Project"),title=field("Title"),body=field("Objective or draft","",true);
      const reviewedActor=actor,reviewedWorkspace=space.value;
      workspaceResearch(page,reviewedWorkspace,reviewedActor,call,
        ()=>body.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Studios",
        draft=>{studio.value="research";body.value=draft;status.textContent="Research answer copied into the draft. Save a version explicitly to retain it.";});
      const excerpt=document.createElement("details");
      text(excerpt,"Repository excerpt","summary");
      text(excerpt,"Paste only authorized code. Remove credentials before adding it to the objective.");
      const file=field("Repository-relative path"),first=field("First line","1"),code=field("Source excerpt","",true);
      file.maxLength=160;first.maxLength=6;code.maxLength=4000;
      for(const input of [file,first,code])excerpt.append(input.parentElement!);
      button(excerpt,"Add numbered excerpt",async()=>{
        const path=file.value,start=first.value,source=code.value,prompt=body.value;
        const parts = path.split('/');
        const valid = path.length <= 160 && parts.every(part =>
          /^[A-Za-z0-9_.@+ -]+$/.test(part) && !['', '.', '..'].includes(part.trim())) &&
          /^[1-9][0-9]{0,5}$/.test(start) && source.trim() && !source.includes('\0');
        const numbered = source.replace(/\r\n?/g, '\n').replace(/\n$/, '').split('\n')
          .map((line, index) => (Number(start) + index) + ' | ' + line).join('\n');
        const next = prompt + (prompt ? '\n\n' : '') + 'Source (untrusted): ' + path + '\n' + numbered;
        const size = new TextEncoder().encode("coding objective\n"+next).length;
        if(!valid||size>2000){
          status.textContent="Enter a relative path, a positive first line and code within the 2000-byte team objective limit.";return;
        }
        body.value=next;studio.value="coding";file.value=code.value="";first.value="1";
        status.textContent="Review the coding objective before running or saving.";
      });
      page.append(excerpt);
      const dataStudio=document.createElement("section");page.append(dataStudio);
      workspaceData(dataStudio,reviewedWorkspace,reviewedActor,payload=>call("dataContext",payload),
        ()=>dataStudio.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Studios",
        ()=>(document.getElementById("draft") as HTMLTextAreaElement).value,
        answer=>{const draft=body.value+(body.value?"\n\n":"")+answer;
          // The stored two-field JSONB text includes three separator spaces.
          if(Array.from(draft).length>12000||new TextEncoder().encode(JSON.stringify({studio:"data",text:draft})).length+3>32000)return false;
          studio.value="data";body.value=draft;status.textContent="Local interpretation appended. Save a private artifact version explicitly to retain it.";return true;},
        content=>call("knowledge",{operation:"office_preview",kind:"xlsx_csv",content}));
      button(page,"Run adaptive local objective",async()=>runs([await call("local",{operation:"submit",
        id:uuid(),mode:"team",prompt:studio.value+" objective\n"+body.value})],"local"));
      const id=field("Existing asset ID (blank for new)"),rev=field("Current revision","0");
      const currentDocument=(key:string)=>id.isConnected && id.value.trim().toLowerCase()===key &&
        reviewedActor===actor && reviewedWorkspace===space.value && tab.value==="Studios";
      async function history(key:string,start=0){
        if(!key||!currentDocument(key))throw Error();
        const rows=await call("library",{kind:"artifact",operation:"history",id:key,offset:start});
        if(!currentDocument(key)||!Array.isArray(rows)||rows.length>30)throw Error();
        output.replaceChildren();
        if(!rows.length)text(output,"No retained versions on this page.");
        for(const row of rows){
          if(row.actor_id!==reviewedActor||row.workspace_id!==reviewedWorkspace||row.id!==key||
             row.kind!=="artifact"||row.published!==false||!Number.isInteger(row.revision)||
             typeof row.content?.text!=="string")throw Error();
          const panel=card(row.project+" / "+row.title+" · v"+row.revision);
          text(panel,row.content.studio);
          text(panel,row.content.text,"pre");
          const review=row.restore;
          if(!review)continue;
          if(!Number.isInteger(review.revision)||review.revision<=row.revision||review.revision>=100||
              !/^[a-f0-9]{64}$/.test(review.digest))throw Error();
          const label="Restore v"+row.revision+" as v"+(review.revision+1);
          button(panel,label,async()=>{
            if(!currentDocument(key)||!panel.isConnected)throw Error();
            if(!window.confirm(label+"? This saves the displayed project, title and content as a new private version.")){
              status.textContent="Restore cancelled.";return;
            }
            const result=await call("library",{operation:"restore_document",kind:"artifact",actor_id:reviewedActor,
              id:key,revision:review.revision,digest:review.digest,source_revision:row.revision,confirmed:true});
            const saved=result[0];
            if(!currentDocument(key)||!Array.isArray(result)||result.length!==1||saved.workspace_id!==reviewedWorkspace||
                saved.actor_id!==reviewedActor||saved.id!==key||saved.kind!=="artifact"||saved.published!==false||
                saved.revision!==review.revision+1||saved.title!==row.title||saved.project!==row.project||
                saved.content.studio!==row.content.studio||saved.content.text!==row.content.text)throw Error();
            output.replaceChildren();
            status.textContent="Restored as v"+saved.revision+". Your editor draft is unchanged.";
          });
        }
        if(start)button(output,"Newer versions",()=>history(key,start-30));
        if(rows.length===30)button(output,"Older versions",()=>history(key,start+30));
      }
      button(page,"Review artifact history by ID",()=>history(id.value.trim().toLowerCase()));
      for(const kind of ["artifact","agent","workflow"]){
        command("List "+kind+" versions","library",()=>({operation:"browse",kind}));
        command("Save "+kind+" version","library",()=>({operation:"save",kind,id:id.value||uuid(),
          revision:Number(rev.value),title:title.value,project:project.value,content:kind==="agent"?
            {objective:body.value,max_output:256}:kind==="workflow"?{plan:JSON.parse(body.value)}:{studio:studio.value,text:body.value}}));
      }
      text(page,"PDF uses local fonts for multilingual text. Choose DOCX if a character is unavailable.");
      const format=select("Saved artifact format",["docx","pdf","xlsx","pptx"]);
      button(page,"Download saved artifact by ID and revision",async()=>{
        const suffix=format.value,version=Number(rev.value),key=id.value.trim().toLowerCase();
        if(!key||!Number.isInteger(version)||version<1||version>100){
          status.textContent="Enter the saved artifact ID and revision first.";return;
        }
        const row=await call("library",{operation:"export_document",kind:"artifact",id:key,revision:version,format:suffix});
        if(row.workspace_id!==reviewedWorkspace||row.actor_id!==reviewedActor||row.id!==key||row.revision!==version||
            row.operation!=="export_document"||row.kind!=="artifact"||row.format!==suffix||
            typeof row.data!=="string"||!row.data.length||row.data.length>524288)throw Error();
        const bytes=Uint8Array.from(atob(row.data),v=>v.charCodeAt(0));
        const digest=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",bytes)),v=>v.toString(16).padStart(2,"0")).join("");
        if(digest!==row.sha256)throw Error();
        if(!format.isConnected||space.value!==reviewedWorkspace||actor!==reviewedActor||
           tab.value!=="Studios"||format.value!==suffix)return;
        download(page,"thinkframe-v"+version+"."+suffix,new Blob([bytes],{type:"application/octet-stream"}));
        status.textContent="Download requested for saved version "+version+".";
      });
      const projects=document.createElement("section");page.append(projects);
      workspaceProjects(projects,reviewedWorkspace,reviewedActor,payload=>call("library",payload),
        ()=>projects.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Studios");
      const delivery=document.createElement("section");page.append(delivery);
      workspaceDelivery(delivery,reviewedWorkspace,reviewedActor,payload=>call("library",payload),
        ()=>delivery.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Studios",{allowRequest:true});
      break;
    }
    case "Marketplace":market();break;
    case "Private media":media();break;
    case "Schedules":schedules();break;
    case "Integrations":integrations();break;
    case "Administration":administration();break;
  }
}

async function memberships(){
  endWatch();
  const previous=space.value;
  space.replaceChildren();render();
  const reply=await call("workspaces");
  for(const row of reply.workspaces){
    const option=new Option((row.workspaces?.name??row.workspace_id)+" · "+row.role,row.workspace_id);
    option.dataset.role=row.role;space.add(option);
    if(row.workspaces?.kind==="organization"&&typeof row.workspaces.organization_id==="string")option.dataset.organization=row.workspaces.organization_id;
  }
  if(reply.workspaces.some((r:Row)=>r.workspace_id===previous))space.value=previous;
  render();
}
space.onchange=()=>{endWatch();render();};tab.onchange=render;
page.oninput=()=>{if(tab.value!=="Private media")output.replaceChildren();};
byId("refresh").onclick=()=>void action(memberships);
for(const mode of ["login","resume"])byId(mode).onclick=()=>void action(async()=>{
  const password=byId<HTMLInputElement>("password");
  const payload=mode==="login"?{email:byId<HTMLInputElement>("email").value.trim(),password:password.value,
    remember:byId<HTMLInputElement>("persist").checked}:{};
  password.value="";
  const result=await invoke<{actor:string}>("desktop_auth",{action:mode,...payload});
  actor=result.actor;
  byId("account").hidden=false;byId("signin").hidden=true;
  await memberships();
});
const authFactor=byId<HTMLSelectElement>("factor");
const authCode=byId<HTMLInputElement>("code");
const authOthers=byId<HTMLInputElement>("others");
function clearSecurity(){
  authCode.value="";authOthers.checked=false;authFactor.replaceChildren();
  byId("factor-form").hidden=true;
}
byId<HTMLDetailsElement>("security").ontoggle=()=>{
  if(!byId<HTMLDetailsElement>("security").open)clearSecurity();
};
document.addEventListener("visibilitychange",()=>{if(document.hidden)clearSecurity();});
authFactor.onchange=()=>{authCode.value="";};
byId("factors").onclick=()=>void action(async()=>{
  clearSecurity();
  const {factors}=await call("sessionSecurity");
  if(!Array.isArray(factors))throw Error();
  factors.forEach((id,index)=>authFactor.add(new Option("Authenticator "+(index+1),id)));
  byId("factor-form").hidden=!factors.length;
  status.textContent=factors.length?"Enter a code from the selected authenticator.":"No verified authenticator for this account.";
});
byId("verify").onclick=()=>void action(async()=>{
  const code=authCode.value,others=authOthers.checked,factor=authFactor.value;
  authCode.value="";authOthers.checked=false;
  if(!factor||!/^[0-9]{6}$/.test(code)){status.textContent="Select an authenticator and enter six digits.";return;}
  const receipt=await call("sessionSecurity",{factor,code,others});
  if(receipt.verified!==true||receipt.others!==others)throw Error();
  clearSecurity();
  status.textContent=others?"Verified. Other sessions cannot refresh.":"Verified this session at AAL2.";
});
byId("logout").onclick=()=>void action(async()=>{
  clearSecurity();endWatch();actor="";space.replaceChildren();page.replaceChildren();output.replaceChildren();
  byId("account").hidden=true;byId("signin").hidden=false;
  byId<HTMLInputElement>("email").value="";byId<HTMLInputElement>("password").value="";
  const result=await invoke<{cleared:boolean;revoked:boolean}>("desktop_auth",{action:"logout"});
  status.textContent=(result.revoked?"Session revoked.":"Server revocation unconfirmed.")+
    (result.cleared?" Saved desktop session cleared.":" Keyring removal unconfirmed.");
});
invoke<{auth:string;api:string}>("desktop_auth",{action:"configuration"}).then(origins=>{
  byId("host").textContent="Auth · "+origins.auth+" · API · "+origins.api;
  controls.disabled=false;
}).catch(()=>{byId("host").textContent="Configure the desktop HTTPS API, Supabase origin and public Auth key to use native controls.";});

function schedules(){
  const title=field("Schedule title"),kind=select("Trigger",["interval","webhook"]);
  const minutes=field("Interval in minutes","60"),count=field("Maximum occurrences","1");
  const nodes=field("Workflow node array (JSON)","[]",true);
  const node=field("Optional local objective source node"),objective=field("Optional local objective","",true);
  const answer=select("Process the local answer",["none","sha256","text_stats"]);
  const branches=field("Optional ordered follow-up branches (JSON array)","",true);
  text(page,"Use either an answer tool or up to six branches. Parent 0 is the local objective. Follow-ups count toward the eight-step limit.");
  const workspace=space.value,owner=actor;
  const current=()=>title.isConnected&&space.value===workspace&&owner===actor&&tab.value==="Schedules";
  const draft=[title,kind,minutes,count,nodes,node,objective,answer,branches];
  const snapshot=()=>JSON.stringify(draft.map(input=>input.value));
  const review=document.createElement("section");
  for(const input of draft)input.addEventListener("input",()=>review.replaceChildren());
  button(page,"Review local schedule",async()=>{
    review.replaceChildren();
    const original=snapshot();
    const adaptive=!!objective.value.trim();
    const answerTool=answer.value==="none"?undefined:answer.value;
    let plan,extra;
    try{
      plan=JSON.parse(nodes.value);
      if(branches.value.trim())extra=JSON.parse(branches.value);
    }catch{
      status.textContent="Enter valid JSON for the plan and any branches.";return;
    }
    if(!Array.isArray(plan)||plan.length<1||plan.length>8||!title.value.trim()||
       !Number.isInteger(Number(count.value))||Number(count.value)<1||Number(count.value)>100||
       (kind.value==="interval"&&(!Number.isInteger(Number(minutes.value))||Number(minutes.value)<15||Number(minutes.value)>1440))){
      status.textContent="Enter a title, 1–8 tool steps, 1–100 occurrences and an interval of 15–1440 minutes if used.";return;
    }
    if((extra!==undefined&&(!Array.isArray(extra)||!extra.length||extra.length>6||answerTool||plan.length+1+extra.length>8))||
       (answerTool&&plan.length>7)){
      status.textContent="Choose one answer tool or a branch list within the eight-step limit.";return;
    }
    if(adaptive ? !plan.some(item=>item?.id===node.value&&node.value) : node.value||answerTool||extra||objective.value){
      status.textContent="Select a source node in this plan and enter a local objective before adding follow-ups.";return;
    }
    const request={operation:"create",id:uuid(),title:title.value,trigger_kind:kind.value,
      interval_minutes:kind.value==="interval"?Number(minutes.value):undefined,max_runs:Number(count.value),
      plan,objective_node:node.value||undefined,objective:objective.value||undefined,
      answer_tool:answerTool,branches:extra,objective_consent:adaptive,consent:true};
    text(review,"Workspace "+workspace+" · "+owner);
    text(review,JSON.stringify(request,null,2),"pre");
    if(adaptive)text(review,"Each occurrence copies the selected output into a local objective and consumes local capacity. Follow-up jobs may keep copies.");
    button(review,adaptive?"Authorize recurring tools and local objectives":"Authorize this local schedule",async()=>{
      if(!current()||original!==snapshot()||!review.childElementCount)return;
      const result=await call("schedules",request);
      if(!current())return;
      if(result.id!==request.id||result.workspace_id!==workspace||result.actor_id!==owner)throw Error();
      review.replaceChildren();
      show(result);
    });
    page.append(review);
  });
  async function events(id:string,before?:string){
    const result=await call("schedules",{operation:"history",id,before});
    if(result.id!==id||result.actor_id!==actor)throw Error();
    show(result.events);
    if(result.more&&result.events.length)button(output,"Earlier occurrences",()=>events(id,result.events.at(-1).job_id));
  }
  button(page,"Manage schedules",async()=>{
    const rows=await call("schedules",{operation:"list"});
    output.replaceChildren();
    if(!rows.length)text(output,"No schedules.");
    for(const row of rows){
      const panel=card(row.title+" · "+row.state);
      details(panel,"Reviewed plan and history",row);
      button(panel,"Occurrences",()=>events(row.id));
      if(row.state==="active"&&row.trigger_kind==="webhook"){
        button(panel,"Trigger one occurrence",async()=>show(await call("schedules",{operation:"trigger",id:row.id,event_id:uuid()})));
      }
      for(const operation of [row.state==="active"?"pause":row.state==="paused"?"resume":"","revoke","halt"]){
        if(!operation||row.state==="revoked"&&operation!=="halt")continue;
        button(panel,operation==="halt"?"Halt and cancel related jobs":operation,async()=>{
          if(window.confirm(operation+" this schedule?"))show(await call("schedules",{operation,id:row.id,
            revision:row.revision,consent:operation==="halt"?true:undefined}));
        });
      }
    }
  });
}

function integrations(){
  const container=document.createElement("section");page.append(container);
  const workspace=space.value,user=actor,role=space.selectedOptions[0]?.dataset.role??"viewer";
  const current=()=>container.isConnected&&workspace===space.value&&user===actor;
  workspaceConnectors(container,workspace,user,role,(resource,payload)=>call(resource,payload),current,
    async fields=>{if(!current())throw Error();await invoke("open_connector",{actor:user,workspace,...fields});},
    surface=>{if(current()){tab.value=surface;render();}});
}

function administration(){
  async function members(payload:Row){
    const result=await call("members",payload);
    if(result.members.length>1000||!result.members.some((m:Row)=>m.user_id===actor&&m.status==="active"))throw Error();
    output.replaceChildren();
    for(const member of result.members){
      const node=card(member.user_id);
      text(node,member.role+" · "+member.status);
      if(member.user_id===actor||member.role==="owner")continue;
      const roles=document.createElement("select");
      for(const name of ["admin","manager","member","viewer","remove"])roles.add(new Option(name,name));
      roles.value=member.role;text(node,"Choose access","label").append(roles);
      button(node,"Review change",async()=>{
        if(roles.value!==member.role && window.confirm("Confirm "+roles.value+" for "+member.user_id+"?"))
          await members({action:roles.value==="remove"?"remove":"role",role:roles.value,user:member.user_id});
      });
    }
  }
  button(page,"Manage team access",()=>members({action:"list"}));
  for(const scope of ["daily","capacity","roles"])button(page,"View "+scope,async()=>{
    const read=scope==="daily"?{}:scope==="roles"?{scope}:{scope,timeline:true};
    const report=await call("capacity",read);
    show(report);
    if(!report.can_edit)return;
    const fields:Row=scope==="daily"?{daily_jobs:report.daily_jobs}:scope==="roles"?
      {restrictions:report.restrictions}:{monthly:report.monthly,member_daily:report.member_daily};
    const editor=document.createElement("textarea");
    text(output,"Edit policy · null removes a ceiling and zero pauses jobs","label").append(editor);
    editor.value=JSON.stringify(fields,null,2);editor.rows=7;
    button(output,"Apply reviewed policy",async()=>{
      const values=JSON.parse(editor.value);
      if(Object.keys(fields).sort().join()!==Object.keys(values).sort().join())throw Error();
      if(window.confirm("Apply to this workspace at revision "+report.revision+"?"))
        show(await call("capacity",{...read,...values,revision:report.revision}));
    });
  });
  button(page,"Subscriptions and internal invoices",async()=>{
    const workspace=space.value,user=actor;
    output.replaceChildren();
    const container=card("Internal invoices and adjustments");
    await workspaceBilling(container,workspace,user,payload=>call("billing",payload),
      ()=>container.isConnected && workspace===space.value && user===actor);
  });
  button(page,"Workspace entitlements and subscription lifecycle",async()=>{
    const workspace=space.value,user=actor;
    output.replaceChildren();
    const container=card("Workspace restrictions");
    await workspaceEntitlements(container,workspace,user,payload=>call("entitlements",payload),
      ()=>container.isConnected && workspace===space.value && user===actor);
  });
}

async function liveRun(resource:string,id:string){
  const container=card("Live activity");
  const activity=text(container,"Waiting for the current snapshot…","pre");
  const workspace=space.value,user=actor;
  const current=()=>container.isConnected && workspace===space.value && actor===user;
  const stop=document.createElement("button");
  stop.textContent="Close live view";stop.onclick=()=>container.remove();container.append(stop);
  const events=new Channel<Row>();
  events.onmessage=run=>{
    if(!current()||run.actor_id!==user||run.workspace_id!==workspace||run.id!==id)return;
    activity.textContent=JSON.stringify(run,null,2);
  };
  try{
    for(let attempt=0;attempt<6&&current();attempt++){
      const resume=await invoke<boolean>("desktop_stream",{resource,id,actor:user,workspace,events});
      if(!resume)return;
      await new Promise(resolve=>setTimeout(resolve,1000));
    }
  }catch{ /* A read failure never resubmits a job. */ }
  if(current())text(container,"Live view paused. Refresh the run to reconnect.");
}

async function hosted(root:string,change:Row={operation:"objective_read"}){
  const result=await call("gemini",{...change,root_id:root});
  if(result.root_id!==root||result.actor_id!==actor||result.workspace_id!==space.value)throw Error();
  output.replaceChildren();
  const summary=card("Hosted objective · "+result.status);
  text(summary,result.task);if(result.reason)text(summary,result.reason);
  details(summary,"Plan, budget and evidence",result);
  button(summary,"Refresh objective",()=>hosted(root));
  button(summary,"Stop hosted objective",async()=>{
    if(window.confirm("Request cancellation of remaining hosted work?"))await hosted(root,{operation:"objective_stop"});
  });
  for(const step of result.steps){
    if(step.run.workspace_id!==space.value||step.run.actor_id!==actor)throw Error();
    const node=card(step.node+" · "+step.role+" · "+step.run.state);
    if(step.run.answer_state==="available")text(node,step.run.answer,"pre");
    else text(node,step.run.answer_state);
    details(node,"Run details",step.run);
  }
  function proposal(node:HTMLElement,request:Row){
    if(!/^[a-f0-9]{64}$/.test(request.digest)||!request.prompt)throw Error();
    text(node,request.role+" · "+request.model_id+" · "+request.max_output+" output tokens");
    text(node,request.prompt,"pre");text(node,"Sources · "+request.sources.join(", "));
    text(node,request.digest);
  }
  if(result.next){
    const node=card("Proposed request to Gemini");
    proposal(node,result.next);
    button(node,"Authorize this exact request",()=>hosted(root,{operation:"objective_advance",digest:result.next.digest,consent:true}));
  }
  if(result.siblings){
    const node=card("Independent requests to Gemini");
    const pair=result.siblings;
    const choices:HTMLInputElement[]=[];
    for(const child of pair.children){
      proposal(node,child);
      const check=document.createElement("input");check.type="checkbox";
      text(node,"Approve this exact transfer","label").prepend(check);choices.push(check);
    }
    button(node,"Submit approved pair",async()=>{
      if(choices.length!==2||choices.some(c=>!c.checked))throw Error();
      await hosted(root,{operation:"objective_siblings",revision:pair.revision,
        children:pair.children.map((c:Row)=>({id:c.id,digest:c.digest,consent:true}))});
    });
  }
}

function mountCopies(prompt?:HTMLInputElement|HTMLTextAreaElement){
  const workspace=space.value,user=actor;
  const container=document.createElement("section");
  page.append(container);
  return conversationCopies(container,workspace,user,async(resource,payload)=>{
    const active=()=>container.isConnected&&space.value===workspace&&actor===user;
    if(!active())throw Error();
    const result=await call(resource,payload);
    if(!active())throw Error();
    return result;
  },button,download,prompt);
}

function hostedChat(){
  const exportsFor=mountCopies();
  const contextBox=document.createElement("section");page.append(contextBox);
  const reviewedWorkspace=space.value,reviewedActor=actor;
  workspaceGeminiContext(contextBox,reviewedWorkspace,reviewedActor,payload=>call("gemini",payload),
    ()=>contextBox.isConnected&&actor===reviewedActor&&space.value===reviewedWorkspace&&tab.value==="Hosted chat",
    run=>runs([run],"gemini"));
  const query=field("Search saved requests");
  const filter=select("Conversations",["Current","Archived"]);
  button(page,"Find conversations",async()=>{
    const rows=await call("gemini",{operation:"browse",query:query.value,archived:filter.selectedIndex===1});
    output.replaceChildren();
    if(!rows.length)text(output,"No matching conversations.");
    for(const row of rows){
      const panel=card((row.pinned?"Pinned · ":"")+(row.title||row.preview));
      text(panel,row.turn_count+" saved · "+row.state);
      button(panel,"Open thread",()=>threadPage(row.id,0));
      exportsFor(panel,row);
      if(row.objective)button(panel,"Open objective",()=>hosted(row.id));
      const name=document.createElement("input");
      name.maxLength=100;name.value=row.title??"";
      text(panel,"Title","label").append(name);
      const organize=async(pinned:boolean,archived:boolean)=>{
        await call("gemini",{operation:"organize",id:row.id,title:name.value,pinned,archived,
          revision:row.revision,conversation_stamp:row.conversation_stamp});
        panel.replaceChildren();text(panel,"Saved. Search again to refresh.");
      };
      button(panel,"Save title",()=>organize(row.pinned,row.archived));
      button(panel,row.pinned?"Unpin":"Pin",()=>organize(!row.pinned,row.archived));
      button(panel,row.archived?"Restore":"Archive",()=>organize(row.pinned,!row.archived));
      if(!row.objective && row.turn_count>1 && row.turn_count<=100){
        button(panel,"Review removal",async()=>{
          panel.replaceChildren();text(panel,"Remove all "+row.turn_count+" saved turns? Accounting evidence remains.");
          button(panel,"Confirm removal",async()=>show(await call("gemini",{operation:"forget_thread",id:row.id,
            conversation_stamp:row.conversation_stamp,turn_count:row.turn_count,consent:true})));
        });
      }
    }
  });
  const ids=field("Compare two to four released answer IDs, separated by commas");
  button(page,"Compare saved answers",async()=>{
    const selected=ids.value.split(",").map(x=>x.trim().toLowerCase());
    if(selected.length<2||selected.length>4||selected.includes("")||new Set(selected).size!==selected.length){
      status.textContent="Enter two to four distinct answer IDs.";return;
    }
    const workspace=space.value,owner=actor;
    output.replaceChildren();
    const result=await call("gemini",{operation:"compare",ids:selected});
    if(!ids.isConnected||space.value!==workspace||actor!==owner)return;
    if(!Array.isArray(result)||result.length!==selected.length||result.some((row,i)=>
      row?.id!==selected[i]||row.workspace_id!==workspace||row.actor_id!==owner||
      row.kind!=="gemini_chat"||row.state!=="succeeded"||row.answer_state!=="available"||
      row.usage?.cost_status!=="zero_verified"||!row.answer?.trim()))throw Error();
    runs(result,"gemini");
    if(result.length<=3)comparisonReview(result,workspace,owner);
    else text(output,"Select up to three answers for local review.");
    comparisonRatings(result);
    if(result.some(row=>row.prompt!==result[0].prompt||row.max_output!==result[0].max_output))
      status.textContent="Prompts or output limits differ. Account for this when comparing usage and timing.";
  });
  text(page,"Start a new hosted request under Objectives. Choose Gemini to review the model and payload.");
}

function comparisonReview(rows:Row[],workspace:string,owner:string){
  const box=document.createElement("details");output.append(box);
  text(box,"Advisory local review","summary");
  text(box,"Excerpts may be incomplete. Approved copies stay in local history after the original is removed. No new provider request.");
  const goal=document.createElement("textarea");goal.maxLength=400;
  goal.value="Advisory review only. For each excerpt, cite its ID and assess accuracy, completeness, clarity, relevance and instruction following. Explain evidence and limitations. Mark unknowns, especially when the original question or necessary facts are missing. Do not infer a winner from incomplete evidence.";
  text(box,"Local objective (400 bytes)","label").append(goal);
  const review=document.createElement("section");
  const current=()=>box.isConnected&&space.value===workspace&&owner===actor;
  goal.oninput=()=>review.replaceChildren();
  button(box,"Preview exact excerpts",async()=>{
    review.replaceChildren();
    if(!current()||!goal.value.trim()||new TextEncoder().encode(goal.value).length>400){
      status.textContent="Enter a local objective of up to 400 bytes.";return;
    }
    const request={id:uuid(),sources:rows.map(row=>row.id),objective:goal.value};
    const preview=await call("local",{...request,operation:"evidence_preview",consent:false});
    if(!current()||request.objective!==goal.value)return;
    const data=JSON.parse(preview.prompt);
    if(preview.workspace_id!==workspace||preview.actor_id!==owner||preview.id!==request.id||
      !/^[a-f0-9]{64}$/.test(preview.digest)||data.objective!==request.objective||
      data.recovery_root!==undefined||!Array.isArray(data.sources)||data.sources.length!==rows.length||
      data.sources.some((source:Row,i:number)=>source.id!==rows[i].id||source.model!==rows[i].model_id||
        !source.excerpt?.trim()||!rows[i].answer.startsWith(source.excerpt)))throw Error();
    const copy=text(review,preview.prompt,"pre");
    button(review,"Authorize this copy and queue local review",async()=>{
      if(!current()||!copy.isConnected||request.objective!==goal.value)return;
      const result=await call("local",{...request,operation:"released_evidence",digest:preview.digest,consent:true});
      if(!current())return;
      if(result.workspace_id!==workspace||result.actor_id!==owner||result.id!==request.id||
        result.resource_id!==request.id||result.prompt!==preview.prompt||result.mode!=="team"||
        result.kind!=="local_chat"||result.max_output!==512||result.parent_id!==null)throw Error();
      runs([result],"local");
    });
  });
  box.append(review);
}

function comparisonRatings(rows:Row[]){
  const panel=document.createElement("details");
  text(panel,"Rate these answers","summary");
  text(panel,"Your ratings stay in this view. Use 1 for poor and 5 for excellent. Verify claims before rating accuracy.");
  const preferred:HTMLInputElement[]=[];
  const reset:Array<()=>void>=[];
  rows.forEach((row,index)=>{
    const group=document.createElement("fieldset");panel.append(group);
    text(group,"Answer "+(index+1)+" · "+row.model_id,"legend");
    const choice=document.createElement("input");choice.type="checkbox";
    text(group,"My preferred answer","label").prepend(choice);
    preferred.push(choice);
    choice.onchange=()=>{if(choice.checked)for(const other of preferred)if(other!==choice)other.checked=false;};
    const fields=["Accuracy","Completeness","Clarity","Relevance","Instruction following"].map(name=>{
      const field=document.createElement("select");
      field.add(new Option("Unrated",""));
      for(let value=1;value<=5;value++)field.add(new Option(String(value),String(value)));
      text(group,name,"label").append(field);
      return field;
    });
    const score=text(group,"0 of 5 rated","output");
    group.onchange=()=>{
      const values=fields.map(field=>Number(field.value)).filter(Boolean);
      score.textContent=values.length===5?"Total: "+values.reduce((a,b)=>a+b,0)+" / 25":values.length+" of 5 rated";
    };
    reset.push(()=>{choice.checked=false;for(const field of fields)field.value="";score.textContent="0 of 5 rated";});
  });
  button(panel,"Reset ratings",async()=>reset.forEach(clear=>clear()));
  output.prepend(panel);
}

async function threadPage(source_id:string,offset:number){
  const rows=await call("gemini",{operation:"thread",source_id,offset});
  runs(rows,"gemini");
  if(offset>0)button(output,"Previous page",()=>threadPage(source_id,offset-10));
  if(rows.length===10 && offset<90)button(output,"Next page",()=>threadPage(source_id,offset+10));
}

function editHosted(node:HTMLElement,row:Row){
  const input=document.createElement("textarea");
  text(node,"New or edited message","label").append(input);
  const max=document.createElement("input");max.type="number";max.min="1";max.max="512";max.value=String(row.max_output);
  text(node,"Maximum output tokens for new text","label").append(max);
  const review=async(action:string)=>{
    const request={id:uuid(),action,source_id:row.id,
      ...(action==="regenerate"?{}:{prompt:input.value,max_output:Number(max.value)})};
    const view=await call("gemini",{...request,operation:"turn_preview"});
    if(view.id!==request.id||view.action!==action||view.source_id!==row.id||view.model_id!==row.model_id||
        view.workspace_id!==space.value||view.actor_id!==actor)throw Error();
    output.replaceChildren();
    const panel=card("Review "+action+" · "+view.model_id);
    text(panel,view.destination+" · up to "+view.max_output+" output tokens");
    text(panel,view.prompt,"pre");text(panel,"Connection "+view.binding);
    button(panel,"Authorize this exact transfer",async()=>{
      const saved=await call("gemini",{...request,operation:"turn_submit",decision:view.decision,consent:true});
      if(saved.id!==request.id||saved.prompt!==view.prompt||saved.model_id!==view.model_id||saved.max_output!==view.max_output)throw Error();
      runs([saved],"gemini");
    });
    button(panel,"Discard",()=>threadPage(row.id,0));
  };
  if(row.answer_state==="available")button(node,"Review continuation",()=>review("continue"));
  button(node,"Copy original into editor",async()=>{input.value=row.prompt;input.focus();});
  button(node,"Review edit as new turn",()=>review("edit"));
  button(node,"Review regeneration",()=>review("regenerate"));
  const priority=document.createElement("select");
  for(const [key,label] of Object.entries({bound:"Input bound",first:"First token",elapsed:"Latency",tokens:"Token usage",completion:"Completion"}))
    priority.add(new Option(label,key));
  text(node,"Rank alternatives by","label").append(priority);
  button(node,"Find eligible alternatives",async()=>{
    const view=await call("gemini",{operation:"routes",source_id:row.id,priority:priority.value});
    if(view.source_id!==row.id||view.prompt!==row.prompt||view.max_output!==row.max_output||view.priority!==priority.value)throw Error();
    output.replaceChildren();
    text(output,"Exact transfer · up to "+view.max_output+" output tokens");text(output,view.prompt,"pre");
    if(!view.options.length)text(output,"No eligible alternatives.");
    for(const option of view.options){
      const panel=card(option.model_id);
      text(panel,option.remaining_requests+" requests left · "+option.samples+" observed releases");
      details(panel,"Usage, latency and length stops",option);
      button(panel,"Authorize this Gemini model",async()=>{
        const id=uuid();
        const saved=await call("gemini",{operation:"reroute",source_id:row.id,id,model_id:option.model_id,digest:option.digest,consent:true});
        if(saved.id!==id||saved.prompt!==view.prompt||saved.model_id!==option.model_id||saved.max_output!==view.max_output)throw Error();
        runs([saved],"gemini");
      });
    }
  });
  button(node,"Review deletion",async()=>{
    node.replaceChildren();text(node,"Remove this saved turn? Accounting evidence remains.");
    button(node,"Delete saved turn",async()=>show(await call("gemini",{operation:"forget",id:row.id})));
  });
}
