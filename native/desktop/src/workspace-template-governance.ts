type Row=Record<string,any>;
const uuid=(value:unknown)=>typeof value==='string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value);
const sha=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown){const panel=document.createElement('details');parent.append(panel);text(panel,title,'summary');text(panel,JSON.stringify(value,null,2),'pre');}
function button(parent:HTMLElement,label:string,run:()=>void){const node=document.createElement('button');node.type='button';node.textContent=label;node.onclick=run;parent.append(node);return node;}

export async function workspaceTemplateGovernance(parent:HTMLElement,workspace:string,actor:string,kind:'agent'|'workflow',
  bridge:(payload:Row)=>Promise<any>,isCurrent:()=>boolean,target?:{publisher:string;source_id:string}){
  const current=()=>parent.isConnected && isCurrent();
  let busy=false,view:Row|undefined,page:Row|undefined;
  text(parent,'Publication, private sharing and governance','h3');
  text(parent,'Authors review their latest definition and exact audience. Administrators can restrict listings; restoring a restriction leaves the listing withdrawn until the author publishes or shares it again. Private copies inherit no credentials, private context access or execution grants.');
  const status=text(parent,'');status.setAttribute('role','status');
  const controls=document.createElement('fieldset');parent.append(controls);text(controls,'Current governance scope','legend');
  const query=document.createElement('input');query.maxLength=80;text(controls,'Title or project','label').append(query);
  const listing=document.createElement('section'),decision=document.createElement('section');parent.append(listing,decision);
  function bound(raw:Row,command:Row){
    if(raw.workspace_id!==workspace || raw.actor_id!==actor || raw.kind!==kind || raw.execution_authorized!==false || typeof raw.can_admin!=='boolean' ||
      !Array.isArray(raw.entries) || raw.entries.length>30 || !Array.isArray(raw.groups) || raw.groups.length>100 ||
      !Array.isArray(raw.recipients) || raw.recipients.length>100 || !Array.isArray(raw.history) || raw.history.length>50 ||
      typeof raw.history_complete!=='boolean' || typeof raw.recipients_complete!=='boolean')throw Error();
    for(const row of raw.entries){
      const head=row.listing;
      if(!uuid(row.publisher) || !uuid(row.source_id) || !sha(row.fingerprint) || !Number.isInteger(row.source_revision) || row.source_revision<1 || row.source_revision>100 ||
        row.own!==(row.publisher===actor) || row.can_manage!==row.own || typeof row.can_moderate!=='boolean' || (row.can_moderate && !raw.can_admin) ||
        row.manifest?.schema!=='thinkframe.template-manifest.v1' || row.manifest.kind!==kind || row.manifest.execution_authorized!==false ||
        !head || head.publisher!==row.publisher || head.source_id!==row.source_id || !sha(head.fingerprint) || !Number.isInteger(head.revision) ||
        typeof head.blocked!=='boolean' || (command.source_id && (row.source_id!==command.source_id || row.publisher!==command.publisher)))throw Error();
    }
    for(const group of raw.groups)if(!uuid(group.id) || !sha(group.members_digest) || !Number.isInteger(group.revision) ||
      !Array.isArray(group.members) || group.members.length>25 || !group.members.includes(actor) || !group.members.every(uuid))throw Error();
    for(const person of raw.recipients)if(!uuid(person.id) || !Array.isArray(person.groups) || !person.groups.every(uuid))throw Error();
    for(const event of raw.history)if(!uuid(event.id) || (event.publisher!==null && !uuid(event.publisher)) || !uuid(event.source_id) || (!raw.can_admin && event.publisher!==actor) ||
      (command.source_id && (event.source_id!==command.source_id || event.publisher!==command.publisher)))throw Error();
    if(command.change){
      const change=command.change,receipt=raw.receipt;
      if(raw.command_id!==change.id || typeof raw.reused!=='boolean' || !receipt || receipt.id!==change.id || receipt.action!==change.action ||
        receipt.publisher!==change.publisher || receipt.source_id!==change.source_id || receipt.source_revision!==change.source_revision ||
        receipt.fingerprint!==change.fingerprint || receipt.listing_revision!==change.listing_revision+1)throw Error();
    }
    return raw;
  }
  async function request(command:Row,apply:(raw:any)=>void){
    if(busy || !current())return;
    busy=true;parent.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(field=>field.disabled=true);
    try{const raw=await bridge({...command,kind});if(current())apply(raw);}
    catch{if(current()){view=undefined;listing.replaceChildren();decision.replaceChildren();status.textContent='Listing or decision unconfirmed. Read governance history before another decision; no mutation retry was sent.';}}
    finally{if(current()){busy=false;parent.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(field=>field.disabled=false);}}
  }
  function browse(offset=0):Row{return {operation:'marketplace_governance',action:'list',offset,query:query.value};}
  async function load(command:Row){
    await request(command,raw=>{
      view=bound(raw,command);page={...command};delete page.change;
      decision.replaceChildren();render();status.textContent=command.change?'Exact command receipt confirmed; current listing refreshed. Existing installed copies retain their private versions.':'Current author and administrator scope loaded.';
    });
  }
  function prepare(entry:Row,action:string){
    if(!view || busy || !current())return;
    const snapshot=view;
    decision.replaceChildren();const edit=document.createElement('fieldset');decision.append(edit);text(edit,action+' · '+entry.title,'legend');
    const reason=document.createElement('input');reason.maxLength=200;text(edit,'Reason','label').append(reason);
    const selected=new Set<string>();let group:Row|undefined;
    const expires=document.createElement('input');expires.type='datetime-local';
    if(action==='share_users'){
      text(edit,'Select 1–25 authorized contacts. Only member IDs and existing shared project names are shown. '+(snapshot.recipients_complete?'':'This contact page is bounded; read further records for additional contacts.'));
      for(const person of snapshot.recipients){
        const input=document.createElement('input');input.type='checkbox';
        const names=person.groups.map((id:string)=>snapshot.groups.find((row:Row)=>row.id===id)?.name??id).join(', ');
        text(edit,person.id+' · '+(names||'workspace contact'),'label').prepend(input);
        input.onchange=()=>{if(input.checked && selected.size<25)selected.add(person.id);else{selected.delete(person.id);input.checked=false;}};
      }
    }
    if(action==='share_group'){
      const picker=document.createElement('select');text(edit,'Existing private project group','label').append(picker);
      const empty=document.createElement('option');empty.value='';empty.textContent='Choose a group';picker.append(empty);
      for(const row of snapshot.groups){const option=document.createElement('option');option.value=row.id;option.textContent=row.name+' · v'+row.revision+' · '+row.members.length+' members';picker.append(option);}
      const membership=document.createElement('pre');edit.append(membership);
      picker.onchange=()=>{group=snapshot.groups.find((row:Row)=>row.id===picker.value);membership.textContent=group?JSON.stringify(group,null,2):'';};
    }
    if(['share_users','share_group'].includes(action))text(edit,'Private sharing expiry in local time, within 30 days','label').append(expires);
    const preview=document.createElement('section');decision.append(preview);
    edit.oninput=()=>preview.replaceChildren();edit.onchange=()=>preview.replaceChildren();
    button(edit,'Prepare exact decision',()=>{
      if(busy || !current())return;
      try{
        if(!reason.value.trim() || reason.value.trim().length>200)throw Error();
        const reviewed=['restrict','restore'].includes(action)?entry.listing:entry;
        const change:Row={id:crypto.randomUUID(),action,publisher:entry.publisher,source_id:entry.source_id,
          source_revision:reviewed.source_revision,fingerprint:reviewed.fingerprint,listing_revision:entry.listing.revision,reason:reason.value.trim(),consent:true};
        if(['publish','share_users','share_group'].includes(action)){
          if(action==='share_users' && !selected.size || action==='share_group' && !group)throw Error();
          Object.assign(change,{recipients:action==='share_users'?[...selected]:[],group_id:action==='share_group'?group!.id:null,
            group_revision:action==='share_group'?group!.revision:null,members_digest:action==='share_group'?group!.members_digest:null,
            expires_at:action==='publish'?null:new Date(expires.value).toISOString()});
        }
        const command={...browse(),change};
        const present=(version?:Row)=>{
          if(!current())return;
          preview.replaceChildren();text(preview,'Exact confirmed audience and version','h4');text(preview,'Actor '+actor+' · Workspace '+workspace);
          if(version)detail(preview,'Complete owned source version',version);
          detail(preview,'Exact command, current listing and requirements',{command,listing:entry.listing,manifest:entry.manifest});
          text(preview,'Private group membership changes require renewed sharing. Withdrawal retains existing installed copies. Administrative restoration does not republish a template.');
          const confirmed=document.createElement('input');confirmed.type='checkbox';text(preview,'I confirm this exact source, fingerprint, listing revision, audience, expiry and reason.','label').prepend(confirmed);
          const send=button(preview,'Submit confirmed '+action,()=>{if(confirmed.checked && !busy && current()){confirmed.checked=false;send.disabled=true;void load(command);}});
          send.disabled=true;confirmed.onchange=()=>send.disabled=!confirmed.checked;
        };
        if(!entry.own || ['restrict','restore'].includes(action)){present();return;}
        void request({operation:'history',id:entry.source_id,offset:0},raw=>{
          if(!Array.isArray(raw) || !raw.length || raw.length>30 || raw.some((row:Row)=>row.workspace_id!==workspace || row.actor_id!==actor || row.kind!==kind || row.id!==entry.source_id) || raw[0].revision!==entry.source_revision)throw Error();
          present(raw[0]);status.textContent='Exact current owned version loaded. Review its contents and audience before confirmation.';
        });
      }catch{status.textContent='Choose an authorized audience, an explicit private expiry and a reason of 1–200 characters.';}
    });
  }
  function render(){
    if(!view || !page)return;
    const snapshot=view;listing.replaceChildren();
    text(listing,'Actor '+actor+' · Administrator controls '+(snapshot.can_admin?'available':'unavailable'));
    if(!snapshot.entries.length)text(listing,'No matching retained definitions.');
    for(const entry of snapshot.entries){
      const panel=document.createElement('details');listing.append(panel);text(panel,entry.project+' / '+entry.title+' · source v'+entry.source_revision+' · '+entry.listing.status,'summary');
      text(panel,'Author '+entry.publisher+' · listing v'+entry.listing.revision+' · '+entry.listing.visibility+' · expiry '+(entry.listing.expires_at??'none'));
      detail(panel,'Current listing and compatibility requirements',{listing:entry.listing,manifest:entry.manifest});
      if(entry.can_manage){
        if(!entry.listing.blocked && entry.manifest.supported){
          if(snapshot.can_admin)button(panel,'Review workspace publication',()=>prepare(entry,'publish'));
          button(panel,'Review selected private recipients',()=>prepare(entry,'share_users'));
          if(snapshot.groups.length)button(panel,'Review private project group',()=>prepare(entry,'share_group'));
        }
        button(panel,'Review withdrawal',()=>prepare(entry,'withdraw'));
      }
      if(entry.can_moderate)button(panel,'Review '+(entry.listing.blocked?'restoration':'restriction'),()=>prepare(entry,entry.listing.blocked?'restore':'restrict'));
      button(panel,'Read immutable governance history',()=>void load({...browse(),action:'history',query:'',publisher:entry.publisher,source_id:entry.source_id,offset:0}));
    }
    const step=page.action==='history'?50:30;
    if(page.offset>0)button(listing,'Previous records',()=>void load({...page,offset:Math.max(0,page!.offset-step)}));
    if((page.action==='history'?!snapshot.history_complete:snapshot.entries.length===30 || !snapshot.recipients_complete) && page.offset+step<=30000)
      button(listing,'Next records and authorized contacts',()=>void load({...page,offset:page!.offset+step}));
    detail(listing,'Governance history · '+(snapshot.history_complete?'complete for this page range':'more retained records available'),snapshot.history);
  }
  query.oninput=()=>{view=undefined;listing.replaceChildren();decision.replaceChildren();};
  button(controls,'Read publication and sharing records',()=>void load(browse()));
  await load({...browse(),...target});
}
