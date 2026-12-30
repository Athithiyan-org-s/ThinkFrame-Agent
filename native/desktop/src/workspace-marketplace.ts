import {workspaceTemplateGovernance} from './workspace-template-governance';
type Row = Record<string, any>;
const uuid=(value:unknown)=>typeof value==='string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value);
const digest=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown){const node=document.createElement('details');parent.append(node);text(node,title,'summary');text(node,JSON.stringify(value,null,2),'pre');}
function canonical(value:any):string{
  if(value===null || typeof value!=='object')return JSON.stringify(value);
  if(Array.isArray(value))return '['+value.map(canonical).join(',')+']';
  return '{'+Object.keys(value).filter(key=>value[key]!==null && value[key]!==undefined).sort().map(key=>JSON.stringify(key)+':'+canonical(value[key])).join(',')+'}';
}
function requirements(parent:HTMLElement,publication:Row|undefined|null){
  if(!publication)return;
  text(parent,'Declared dependencies and inputs','h5');
  text(parent,'Author '+publication.actor_id+' · Template '+publication.id+' · Revision '+publication.revision+'. These declarations do not establish worker readiness, source access or execution permission.');
  const content=publication.content;
  if(Array.isArray(content?.plan))for(const node of content.plan){
    text(parent,node.id+' · '+node.tool,'h6');
    text(parent,node.from_node?'Input from result '+node.from_node:'Fixed input: '+node.input,'pre');
    text(parent,node.when?'Condition: '+node.when.node+'.'+node.when.field+(node.when.matches==null?' must be present':' equals '+JSON.stringify(node.when.matches)):'No condition');
  }
  if(typeof content?.objective==='string'){
    text(parent,content.objective,'pre');text(parent,'Requested output ceiling '+content.max_output+' tokens. A registered local model and separately authorized execution remain required.');
    if(content.policy)detail(parent,'Declared specialist and resource policy',content.policy);
  }
}

export async function workspaceMarketplace(parent:HTMLElement,workspace:string,actor:string,kind:'agent'|'workflow',
  bridge:(payload:Row)=>Promise<any>,isCurrent:()=>boolean){
  let busy=false,mode='catalog',offset=0,historyID:string|undefined,base:Row|undefined;
  const current=()=>parent.isConnected && isCurrent();
  text(parent,'Workspace '+kind+' templates','h3');
  text(parent,'Published templates are shared within this workspace. Installation creates inert private definitions; credentials, private source access and execution grants never transfer. Detach keeps local versions; uninstall removes only an unchanged copy.');
  const notice=text(parent,'');notice.setAttribute('role','status');
  const controls=document.createElement('fieldset');parent.append(controls);text(controls,'Browse and review','legend');
  const query=document.createElement('input');query.maxLength=80;query.autocomplete='off';text(controls,'Title, project or installed copy ID','label').append(query);
  const listing=document.createElement('section'),editor=document.createElement('section'),review=document.createElement('section'),governance=document.createElement('section');
  parent.append(listing,editor,review,governance);
  async function openGovernance(target?:{publisher:string;source_id:string}){
    if(busy || !current())return;
    governance.replaceChildren();
    const instance=document.createElement('section');governance.append(instance);
    await workspaceTemplateGovernance(instance,workspace,actor,kind,bridge,current,target);
  }
  const project=document.createElement('input'),title=document.createElement('input'),source=document.createElement('textarea');
  project.maxLength=80;title.maxLength=100;source.rows=12;source.maxLength=65536;project.value='Personal';
  const versionLabel=document.createElement('p');
  function button(node:HTMLElement,label:string,action:()=>void){const button=document.createElement('button');button.type='button';button.textContent=label;button.onclick=action;node.append(button);return button;}
  async function request(payload:Row,apply:(value:any)=>void|Promise<void>){
    if(busy || !current())return;
    busy=true;parent.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(item=>item.disabled=true);
    try{
      const value=await bridge({...payload,kind});
      if(!current())return;
      await apply(value);
    }catch{
      if(current()){listing.replaceChildren();review.replaceChildren();base=undefined;versionLabel.textContent='No reviewed base version';
        notice.textContent='Operation unconfirmed. Read current private versions or installation history before another decision; no mutation retry was sent.';}
    }finally{if(current()){busy=false;parent.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(item=>item.disabled=false);}}
  }
  function version(value:Row,owned:boolean){
    if(value.workspace_id!==workspace || value.kind!==kind || !uuid(value.id) || !uuid(value.actor_id) ||
      (owned && value.actor_id!==actor) || !Number.isInteger(value.revision) || value.revision<1 || value.revision>100 ||
      typeof value.title!=='string' || typeof value.project!=='string' || typeof value.published!=='boolean' ||
      !value.content || (kind==='agent'?typeof value.content.objective!=='string':!Array.isArray(value.content.plan)))throw Error();
    return value;
  }
  function catalog(value:Row,change?:Row){
    if(value.workspace_id!==workspace || value.actor_id!==actor || value.kind!==kind || !Array.isArray(value.entries) || value.entries.length>10 ||
      !Array.isArray(value.history) || value.history.length>50 || value.review_before_install!==true || value.execution_authorized!==false)throw Error();
    for(const entry of value.entries){
      if(entry.grants_inherited!==false || !Array.isArray(entry.actions) || entry.actions.length>2 ||
        !['requires_review','withdrawn','unsupported'].includes(entry.compatibility) || !Array.isArray(entry.permissions))throw Error();
      if(entry.publication){version(entry.publication,false);if(!entry.publication.published)throw Error();}
      if(entry.installation && entry.installation.kind!==kind)throw Error();
      for(const offer of entry.actions){
        if(!['install','upgrade','uninstall','detach'].includes(offer.operation) || !uuid(offer.publisher) || !uuid(offer.source_id) ||
          !digest(offer.fingerprint) || !Number.isInteger(offer.source_revision) || offer.source_revision<1 || offer.source_revision>100 ||
          !Number.isInteger(offer.copy_revision) || offer.copy_revision<0 || offer.copy_revision>100)throw Error();
        if(offer.operation!=='install' && (!entry.installation || offer.copy_id!==entry.installation.copy_id ||
          offer.copy_revision!==entry.installation.copy_revision || offer.publisher!==entry.installation.publisher || offer.source_id!==entry.installation.source_id))throw Error();
        if(['install','upgrade'].includes(offer.operation)){
          if(!entry.publication || offer.publisher!==entry.publication.actor_id || offer.source_id!==entry.publication.id ||
            offer.source_revision!==entry.publication.revision || offer.fingerprint!==entry.digest)throw Error();
        }else if(offer.source_revision!==entry.installation.source_revision || offer.fingerprint!==entry.installation.fingerprint)throw Error();
      }
    }
    if(change){
      const receipt=value.receipt;
      if(value.command_id!==change.id || typeof value.reused!=='boolean' || !receipt || receipt.id!==change.id || receipt.action!==change.operation ||
        receipt.copy_id!==change.copy_id || receipt.publisher!==change.publisher || receipt.source_id!==change.source_id ||
        receipt.source_revision!==change.source_revision || receipt.fingerprint!==change.fingerprint || receipt.review_digest!==(change.review_digest??null) ||
        receipt.copy_revision!==change.copy_revision+(['install','upgrade'].includes(change.operation)?1:0))throw Error();
    }
    return value;
  }
  function exportContent(value:Row){
    const anchor=document.createElement('a'),url=URL.createObjectURL(new Blob([JSON.stringify(value,null,2)],{type:'application/json'}));
    anchor.download='thinkframe-'+kind+'.json';anchor.href=url;parent.append(anchor);anchor.click();anchor.remove();setTimeout(()=>URL.revokeObjectURL(url),30000);
  }
  function open(value:Row,editable:boolean){
    project.value=value.project;title.value=value.title;source.value=JSON.stringify(value.content,null,2);base=editable?value:undefined;
    versionLabel.textContent=base?'Owned template '+base.id+' at revision '+base.revision:'Detached draft; saving creates a new private identity';
    review.replaceChildren();notice.textContent='Definition copied into the editor. No operation has run.';
  }
  function approve(label:string,payload:Row,publication:Row|undefined,send:()=>void){
    if(!current())return;
    review.replaceChildren();text(review,label,'h4');text(review,'Actor '+actor+' · Workspace '+workspace);
    if(publication)requirements(review,publication);
    detail(review,'Exact reviewed command',payload);
    if(publication)detail(review,'Exact source version',publication);
    const confirmed=document.createElement('input');confirmed.type='checkbox';
    const consent=text(review,'Approve this exact identity, revision, payload and destination. No credentials or execution grants transfer.','label');consent.prepend(confirmed);
    const save=button(review,'Confirm '+label,()=>{if(confirmed.checked && !busy && current()){save.disabled=true;confirmed.checked=false;send();}});
    save.disabled=true;confirmed.onchange=()=>save.disabled=!confirmed.checked;
  }
  function installationReview(entry:Row,offer:Row){
    if(busy || !current())return;
    const change:Row={...offer,id:crypto.randomUUID(),copy_id:offer.copy_id??crypto.randomUUID(),consent:true};
    const command={operation:'installations',action:mode,offset,query:query.value,change};
    const present=(compatibility?:Row)=>{
      approve(change.operation+' source v'+change.source_revision,command,entry.publication,()=>void request(command,raw=>{
        const result=catalog(raw,change);renderCatalog(result);review.replaceChildren();notice.textContent='Exact command confirmed by its durable receipt. Current catalog refreshed; copies remain inert.';
      }));
      if(compatibility){
        text(review,'Workspace policy '+compatibility.policy.state+'; missing execution features: '+(compatibility.policy.missing_features.join(', ')||'none reported')+'. Installation copies data only. Prompt measurement, capability availability and invocation permissions are checked separately.');
        detail(review,'Exact compatibility, dependency and permission review',compatibility);
        if(compatibility.manifest.declared_support_ceiling===null)text(review,'No specialist support ceiling is declared in this definition. It must be reviewed when preparing runtime execution.');
      }
    };
    if(!['install','upgrade'].includes(change.operation)){present();return;}
    const body:Row={operation:'template_review',action:change.operation,copy_id:change.copy_id,copy_revision:change.copy_revision,
      publisher:change.publisher,source_id:change.source_id,source_revision:change.source_revision,fingerprint:change.fingerprint};
    review.replaceChildren();
    void request(body,value=>{
      if(value.workspace_id!==workspace || value.actor_id!==actor || value.kind!==kind || value.schema!=='thinkframe.template-review.v1' ||
        value.grants_inherited!==false || value.execution_authorized!==false || !digest(value.review_digest) || !digest(value.listing_digest) ||
        !Number.isInteger(value.listing_revision) || value.manifest?.schema!=='thinkframe.template-manifest.v1' || value.manifest.kind!==kind ||
        value.manifest.supported!==true || value.manifest.execution_authorized!==false || value.manifest.content_is_untrusted!==true ||
        value.policy?.installation_copies_data_only!==true || !Array.isArray(value.policy.missing_features) ||
        Object.keys(body).some(key=>key!=='operation' && value[key]!==body[key]))throw Error();
      change.review_digest=value.review_digest;present(value);
      notice.textContent='Exact source, copy and compatibility review received. Read every requirement before confirming.';
    });
  }
  function renderCatalog(value:Row){
    listing.replaceChildren();
    if(!value.entries.length)text(listing,'No matching templates.');
    for(const entry of value.entries){
      const item=document.createElement('details');listing.append(item);text(item,(entry.publication?.title??entry.installation?.copy_id??'Template')+' · '+entry.compatibility,'summary');
      text(item,'Required features: '+entry.permissions.join(', ')+'. A dedicated review checks schema and dependencies. Current worker readiness and execution permission remain separate.');
      if(entry.changed)text(item,'Local edits or publication detected. Detach preserves every private revision.');
      requirements(item,entry.publication);detail(item,'Full source, ownership and installation bindings',entry);
      for(const offer of entry.actions)button(item,offer.operation+' source v'+offer.source_revision,()=>installationReview(entry,offer));
    }
    pagination(value.entries.length,10,30000);
    detail(listing,'Most recent 50 installation decisions',value.history);
  }
  function deletePrivateVersions(row:Row){
    const command={operation:'delete',id:row.id,revision:row.revision};
    const label='Delete every private version of '+row.title;
    approve(label,command,row,()=>void request(command,raw=>{
      if(!Array.isArray(raw) || raw.length!==0)throw Error();
      if(base?.id===row.id){base=undefined;versionLabel.textContent='Template deleted; the editor contains an unsaved detached draft';}
      listing.replaceChildren();review.replaceChildren();notice.textContent='Backend confirmed the exact deletion request. Read private versions for the current publication state. Existing installed copies are retained.';
    }));
  }
  function renderVersions(raw:any){
    if(!Array.isArray(raw) || raw.length>30)throw Error();
    const values=raw.map(value=>version(value,true));
    if(mode==='history' && values.some(value=>value.id!==historyID))throw Error();
    listing.replaceChildren();
    if(!values.length)text(listing,'No private versions on this page.');
    for(const value of values){
      const item=document.createElement('details');listing.append(item);text(item,value.project+' / '+value.title+' · v'+value.revision+(value.published?' · published':''),'summary');
      requirements(item,value);detail(item,'Exact retained version',value);
      button(item,mode==='history'?'Copy historical version into a detached draft':'Open owned version for editing',()=>open(value,mode==='browse'));
      button(item,'Export reviewed JSON',()=>exportContent(value.content));
      if(mode==='browse'){
        button(item,'Read immutable version history',()=>void load('history',0,value.id));
        button(item,'Review publication, private sharing and governance',()=>void openGovernance({publisher:value.actor_id,source_id:value.id}));
        button(item,'Review deletion of all private versions',()=>deletePrivateVersions(value));
      }
    }
    pagination(values.length,30,mode==='history'?300:30000);
  }
  function pagination(count:number,size:number,maximum:number){
    if(offset>0)button(listing,'Previous page',()=>void load(mode,Math.max(0,offset-size),historyID));
    if(count===size && offset+size<=maximum)button(listing,'Next page',()=>void load(mode,offset+size,historyID));
  }
  async function load(selected:string,start=0,identifier?:string){
    if(busy)return;
    const command=['catalog','installed'].includes(selected)?{operation:'installations',action:selected,query:query.value,offset:start}:
      {operation:selected,offset:start,...(selected==='history'?{id:identifier}:{})};
    await request(command,raw=>{
      mode=selected;offset=start;historyID=identifier;review.replaceChildren();
      if(['catalog','installed'].includes(mode))renderCatalog(catalog(raw));else renderVersions(raw);
      notice.textContent='Current caller-scoped '+selected+' records loaded.';
    });
  }
  button(controls,'Search published templates',()=>void load('catalog'));
  button(controls,'My managed installations',()=>void load('installed'));
  button(controls,'My private template versions',()=>void load('browse'));
  button(controls,'Publication, private sharing and governance',()=>void openGovernance());
  query.oninput=()=>{listing.replaceChildren();review.replaceChildren();};
  const edit=document.createElement('fieldset');editor.append(edit);text(edit,'Private author editor','legend');
  text(edit,'Saving creates an inert version. Workspace publication requires the author to retain administrator or owner authority. Private sharing uses explicitly selected authorized contacts or an existing private project group and a bounded expiry. Review the complete definition and audience in governance controls.','p');
  edit.append(versionLabel);text(edit,'Project','label').append(project);text(edit,'Title','label').append(title);text(edit,'Template definition JSON','label').append(source);
  text(edit,kind==='agent'?'Provide objective, max_output (1–512) and an optional approved agent policy.':'Provide a plan of at most eight ordered pure-tool nodes with exact inputs, dependencies and conditions.');
  if(kind==='workflow'){
    const first=document.createElement('input'),fallback=document.createElement('input');
    text(edit,'Search workspace documents. The second query runs only if the first finds no matches. Review the draft before saving.');
    text(edit,'First knowledge query','label').append(first);
    text(edit,'Fallback knowledge query','label').append(fallback);
    button(edit,'Prepare search draft',()=>{
      if(busy || !current())return;
      if(source.value.trim()){notice.textContent='Save or clear the template JSON before preparing a search draft.';return;}
      const plan=[first.value,fallback.value].map((query,i)=>({
        id:i?'fallback':'search',tool:'knowledge_search',input:JSON.stringify({query}),
        ...(i?{when:{node:'search',field:'count',matches:0}}:{}),
      }));
      if([first.value,fallback.value].some((q,i)=>!q.trim() || [...q].length>256 || new TextEncoder().encode(plan[i].input).length>512)){
        notice.textContent='Enter two queries of 1–256 characters and at most 512 encoded bytes each.';return;
      }
      source.value=JSON.stringify({plan},null,2);base=undefined;review.replaceChildren();
      versionLabel.textContent='Detached search draft';notice.textContent='Review both queries. Nothing has been saved or run.';
    });
  }
  edit.oninput=()=>review.replaceChildren();
  function prepareSave(revise:boolean){
    if(busy || (revise && (!base || base.revision>=100)))return;
    try{
      if(!project.value.trim() || !title.value.trim() || new TextEncoder().encode(source.value).length>65536)throw Error();
      const content=JSON.parse(canonical(JSON.parse(source.value)));
      if(!content || (kind==='agent'?typeof content.objective!=='string':!Array.isArray(content.plan)))throw Error();
      const command={operation:'save',id:revise?base!.id:crypto.randomUUID(),revision:revise?base!.revision:0,
        title:title.value.trim(),project:project.value.trim(),content};
      approve(revise?'Save a new immutable revision':'Save a new private copy',command,base,()=>void request(command,raw=>{
        if(!Array.isArray(raw) || raw.length!==1)throw Error();
        const saved=version(raw[0],true);
        if(saved.id!==command.id || saved.revision!==command.revision+1 || saved.title!==command.title || saved.project!==command.project ||
          canonical(saved.content)!==canonical(command.content))throw Error();
        open(saved,true);listing.replaceChildren();review.replaceChildren();notice.textContent='Exact private version saved and confirmed. It has no inherited credentials or execution grants.';
      }));
    }catch{notice.textContent='Enter a valid template definition, project and title. The backend validates supported policy and graph limits.';}
  }
  button(edit,'Review new private copy',()=>prepareSave(false));button(edit,'Review revision of the opened owned version',()=>prepareSave(true));
  button(edit,'Clear to a detached draft',()=>{base=undefined;versionLabel.textContent='Detached draft';review.replaceChildren();});
  const file=document.createElement('input');file.type='file';file.accept='.json,application/json';
  text(edit,'Import local JSON into a detached draft','label').append(file);
  file.onchange=async()=>{
    const selected=file.files?.[0];file.value='';if(!selected || selected.size>65536 || !current())return;
    try{const value=JSON.parse(await selected.text());if(!current())return;
      if(!value || (kind==='agent'?typeof value.objective!=='string':!Array.isArray(value.plan)))throw Error();
      source.value=JSON.stringify(value,null,2);base=undefined;versionLabel.textContent='Imported detached draft; review before saving';review.replaceChildren();
    }catch{if(current())notice.textContent='Choose valid template JSON up to64 KiB. No imported content was executed.';}
  };
  await load('catalog');
}
