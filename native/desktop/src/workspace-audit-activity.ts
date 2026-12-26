import {confirmedAuditPage,sameAuditPage,validAuditCommand,type AuditCommand,type AuditCursor,type NativeAuditPage} from './audit-activity-contracts';

function text(parent:HTMLElement,value:string,tag='p'){const element=document.createElement(tag);element.textContent=value;parent.append(element);return element;}
export function workspaceAuditActivity(parent:HTMLElement,workspace:string,actor:string,organization:string|null,
  bridge:(command:AuditCommand)=>Promise<unknown>,isCurrent:()=>boolean){
  const now=new Date();let scope:'workspace'|'organization'='workspace',currentOnly=true,start=new Date(now.getTime()-7*86400000).toISOString(),end=now.toISOString(),category='',limit=25;
  let page:NativeAuditPage|undefined,active:AuditCommand|undefined,before:AuditCursor|undefined,stack:(AuditCursor|undefined)[]=[],busy=false,requestEpoch=0;
  const current=()=>parent.isConnected&&isCurrent();const notice=text(parent,'');notice.setAttribute('role','status');
  const controls=document.createElement('fieldset');parent.append(controls);
  function button(node:HTMLElement,label:string,fn:()=>void|Promise<void>){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=()=>{if(current()&&!busy)void fn();};node.append(element);return element;}
  function field(label:string,value:string,set:(value:string)=>void){const element=document.createElement('input');element.value=value;element.autocomplete='off';element.spellcheck=false;element.oninput=()=>{set(element.value);invalidate();};text(controls,label,'label').append(element);return element;}
  function invalidate(){page=undefined;active=undefined;before=undefined;stack=[];events.replaceChildren();notice.textContent='Filters changed. Read a new first page before paging or exporting.';}
  const events=document.createElement('section');parent.append(events);
  function command(cursor?:AuditCursor):AuditCommand{return {scope,organization_id:scope==='organization'?organization:null,
    selected_workspace_id:scope==='organization'&&currentOnly?workspace:null,from_created_at:scope==='organization'?start:null,
    to_created_at:scope==='organization'?end:null,category:category||null,limit,
    before_created_at:cursor?.created_at??null,before_id:cursor?.id??null};}
  async function read(cursor?:AuditCursor,history:(AuditCursor|undefined)[]=[],exporting=false){
    if(busy||!current()||document.visibilityState!=='visible')return;const query=exporting?active:command(cursor),oldPage=page;
    if(!query||!validAuditCommand(query,workspace)){notice.textContent='Use an exact time range of at most 31 days with timezones and a valid optional category prefix.';return;}
    const token=++requestEpoch;
    const stillCurrent=()=>current()&&token===requestEpoch&&document.visibilityState==='visible';
    const hidden=()=>{if(document.visibilityState!=='visible'&&current()&&token===requestEpoch){
      requestEpoch++;busy=false;page=undefined;active=undefined;events.replaceChildren();controls.disabled=false;
      notice.textContent='Audit read paused while this view was hidden. Read current activity after returning.';
    }};
    document.addEventListener('visibilitychange',hidden);
    busy=true;controls.disabled=true;events.querySelectorAll('button').forEach(button=>button.disabled=true);
    notice.textContent=exporting?'Rechecking current actor, authorized scope and the displayed page before local export…':'Reading authorized audit activity…';
    try{
      const raw=await bridge(query);if(!stillCurrent())return;const value=confirmedAuditPage(raw,workspace,actor,query);
      page=value;active=query;if(!exporting){before=cursor;stack=history;}
      renderPage();
      if(exporting){
        if(!oldPage||!sameAuditPage(oldPage,value)){notice.textContent='The current scope or page changed. Review the refreshed page, then explicitly export it again.';return;}
        const data={schema:'thinkframe.native-audit-export.v1',actor_id:actor,workspace_id:workspace,organization_id:value.organization_id,
          scope_workspaces:value.scope_workspaces,query:value.command,page:value.page,exported_at:new Date().toISOString(),history_complete:false,
          content:'content_free_event_metadata',provenance:'authenticated_activity_read'};
        const href=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'}));
        const link=document.createElement('a');link.download='thinkframe-audit-page.json';link.href=href;parent.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(href),30000);
        notice.textContent='The authorized page was handed to the local download flow. It contains private event identities and is not a complete audit archive.';
      }else notice.textContent='Authorized content-free audit page loaded. Event timestamps and workspace IDs remain separate from model execution progress.';
    }catch{if(stillCurrent()){page=undefined;active=undefined;events.replaceChildren();notice.textContent='Audit activity is unavailable, disabled or no longer authorized for this session. Read a new first page after checking access.';}}
    finally{document.removeEventListener('visibilitychange',hidden);if(current()&&token===requestEpoch){busy=false;controls.disabled=false;events.querySelectorAll('button').forEach(button=>button.disabled=false);}}
  }
  function renderPage(){
    events.replaceChildren();if(!page)return;
    text(events,'Authorized event page','h4');text(events,'Actor '+actor+' · Anchor workspace '+workspace);
    text(events,'Visible scope: '+page.scope_workspaces.join(', '));text(events,'This page contains at most '+page.command.limit+' events. No audit payloads, invitation addresses, prompts or credentials are requested.');
    if(!page.page.events.length)text(events,'No visible events match this query. An empty page does not establish that no historical activity exists.');
    const list=document.createElement('ol');events.append(list);
    for(const row of page.page.events){const item=document.createElement('li');list.append(item);text(item,row.event_type+' · '+row.created_at);
      text(item,'Event '+row.id+' · Workspace '+row.workspace_id+' · Actor '+(row.actor_user_id??'not recorded'));}
    if(stack.length)button(events,'Newer page',()=>read(stack[stack.length-1],stack.slice(0,-1)));
    if(page.page.next_cursor){const next=page.page.next_cursor;button(events,'Older page',()=>read(next,[...stack,before]));}
    button(events,'Refresh this exact page',()=>read(before,stack));
    const consent=document.createElement('input');consent.type='checkbox';text(events,'I want to save this private, content-free event page locally. It contains actor and workspace identifiers.','label').prepend(consent);
    button(events,'Recheck scope and export displayed JSON',async()=>{if(!consent.checked)return;consent.checked=false;await read(before,stack,true);});
  }
  text(controls,'Workspace and organization audit activity','h3');text(controls,'Current owner or administrator access is checked by the existing backend for every page. This view never changes access or authorizes execution.');
  const mode=document.createElement('select');mode.add(new Option('This workspace','workspace'));if(organization)mode.add(new Option('Organization activity','organization'));
  mode.onchange=()=>{scope=mode.value as typeof scope;invalidate();scopeFields.hidden=scope!=='organization';};text(controls,'Audit scope','label').append(mode);
  const scopeFields=document.createElement('fieldset');scopeFields.hidden=true;controls.append(scopeFields);text(scopeFields,'Organization filters','legend');
  const selection=document.createElement('input');selection.type='checkbox';selection.checked=true;selection.onchange=()=>{currentOnly=selection.checked;invalidate();};text(scopeFields,'Restrict organization activity to this workspace','label').prepend(selection);
  text(scopeFields,'Clearing this choice includes only current owner/admin workspaces in this organization, up to 100. Other workspaces remain outside the returned scope.');
  function orgField(label:string,value:string,set:(value:string)=>void){const element=field(label,value,set);scopeFields.append(element.parentElement!);return element;}
  orgField('From timestamp (inclusive, with timezone)',start,value=>{start=value;});orgField('To timestamp (exclusive, with timezone)',end,value=>{end=value;});
  field('Optional exact event category prefix, such as workspace or graph',category,value=>{category=value;}).maxLength=32;
  const sizes=document.createElement('select');for(const size of [25,50,100])sizes.add(new Option(String(size),String(size)));sizes.onchange=()=>{limit=Number(sizes.value);invalidate();};text(controls,'Events per page','label').append(sizes);
  button(controls,'Read new first page',()=>read());void read();
}
