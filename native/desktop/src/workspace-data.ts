type DataRequest={request_id:string;prompt:string;data_csv:string;max_output_tokens:number;consent:true};
type Column={name:string;missing:number;numeric:number;other:number;minimum:string|null;maximum:string|null;mean:string|null};
type Step={role:string;text:string;prompt_tokens:number;completion_tokens:number;task_id:string|null;after:string[]|null};
type DataReply={profile:{rows:number;columns:Column[]};text:string;finish:'stop'|'length';input:number;output:number;steps:Step[];incomplete:string[];planning:{prompt_tokens:number;completion_tokens:number}|null};
const encoder=new TextEncoder();
const uuid=(value:unknown):value is string=>typeof value==='string'&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
const task=(value:unknown):value is string=>typeof value==='string'&&/^[a-z][a-z0-9_-]{0,23}$/.test(value);
const integer=(value:unknown,maximum:number,minimum=0):value is number=>Number.isSafeInteger(value)&&Number(value)>=minimum&&Number(value)<=maximum;
function record(value:unknown,required:string[],optional:string[]=[]):Record<string,unknown>{
  if(!value||typeof value!=='object'||Array.isArray(value))throw Error('Invalid data response');
  const row=value as Record<string,unknown>;
  if(required.some(key=>!Object.hasOwn(row,key))||Object.keys(row).some(key=>!required.includes(key)&&!optional.includes(key)))throw Error('Invalid data response fields');
  return row;
}
function content(value:unknown,characters:number,bytes:number,minimum=1):value is string{
  return typeof value==='string'&&Array.from(value).length>=minimum&&Array.from(value).length<=characters&&encoder.encode(value).length<=bytes&&!value.includes('\0');
}
function decimal(value:unknown):value is string{return typeof value==='string'&&/^-?\d{1,12}(?:\.\d{1,8})?$/.test(value);}
function clipped(value:string){
  const bytes=encoder.encode(value);let end=Math.min(bytes.length,1800);
  if(end<bytes.length)while(end>0&&(bytes[end]&0xc0)===0x80)--end;
  return new TextDecoder('utf-8',{fatal:true}).decode(bytes.subarray(0,end));
}

type ProfileRequest=({operation:'profile_csv'}|{operation:'group_csv';group_by:string;measure:string})&{data_csv:string;request_id:string;consent:true};
function confirmedProfile(value:unknown):DataReply['profile']{
  const profile=record(value,['rows','columns']);
  if(!integer(profile.rows,250,1)||!Array.isArray(profile.columns)||profile.columns.length<1||profile.columns.length>12)throw Error('Invalid CSV profile');
  const count=profile.rows;
  const columns:Column[]=profile.columns.map(value=>{
    const row=record(value,['name','missing','numeric','other'],['minimum','maximum','mean']);
    if(!content(row.name,40,40)||row.name.trim()!==row.name||/[\u0000-\u001f\u007f-\u009f]/.test(row.name)||
      !integer(row.missing,count)||!integer(row.numeric,count)||!integer(row.other,count)||row.missing+row.numeric+row.other!==count)throw Error('Invalid column counts');
    const minimum=row.minimum??null,maximum=row.maximum??null,mean=row.mean??null;
    if(row.numeric===0?(minimum!==null||maximum!==null||mean!==null):(!decimal(minimum)||!decimal(maximum)||!decimal(mean)))throw Error('Invalid numeric profile evidence');
    return {name:row.name,missing:row.missing,numeric:row.numeric,other:row.other,minimum:minimum as string|null,maximum:maximum as string|null,mean:mean as string|null};
  });
  if(new Set(columns.map(row=>row.name)).size!==columns.length)throw Error('Duplicate CSV column');
  return {rows:count,columns};
}

function confirmedData(raw:unknown,workspace:string,actor:string,request:DataRequest):DataReply{
  const envelope=record(raw,['schema','workspace_id','actor_id','request_id','response']);
  if(envelope.schema!=='thinkframe.native-data-response.v1'||envelope.workspace_id!==workspace||envelope.actor_id!==actor||envelope.request_id!==request.request_id)throw Error('Data request scope changed');
  const response=record(envelope.response,['result','documents','memory_ids','data_profile'],['tool_activity']);
  if(!Array.isArray(response.documents)||response.documents.length||!Array.isArray(response.memory_ids)||response.memory_ids.length||response.tool_activity!=null)throw Error('Unexpected data context');
  const {rows:count,columns}=confirmedProfile(response.data_profile);
  const result=record(response.result,['model','text','finish_reason','prompt_tokens','completion_tokens','cost_status'],
    ['steps','total_prompt_tokens','total_completion_tokens','structured','explicit','planning','incomplete_tasks']);
  if(result.model!=='thinkframe-local'||result.cost_status!=='local_no_provider_charge'||!content(result.text,32768,131072)||
    !['stop','length'].includes(String(result.finish_reason))||!integer(result.prompt_tokens,4096)||!integer(result.completion_tokens,request.max_output_tokens,1))throw Error('Invalid local data interpretation');
  const incomplete=result.incomplete_tasks==null?[]:result.incomplete_tasks;
  if(!Array.isArray(incomplete)||incomplete.length>3||incomplete.some(value=>!task(value))||new Set(incomplete).size!==incomplete.length)throw Error('Invalid incomplete task evidence');
  let planning:DataReply['planning']=null;
  if(result.planning!=null){
    const row=record(result.planning,['prompt_tokens','completion_tokens']);
    if(!integer(row.prompt_tokens,4096)||!integer(row.completion_tokens,256,1))throw Error('Invalid planning usage');
    planning={prompt_tokens:row.prompt_tokens,completion_tokens:row.completion_tokens};
  }
  let steps:Step[]=[],input=result.prompt_tokens,output=result.completion_tokens;
  if(result.steps!==undefined){
    if(!Array.isArray(result.steps)||result.steps.length<1||result.steps.length>4||!integer(result.total_prompt_tokens,16384)||
      !integer(result.total_completion_tokens,1280,1)||result.structured!=null&&typeof result.structured!=='boolean'||result.explicit!=null)throw Error('Invalid local task summary');
    steps=result.steps.map(value=>{
      const row=record(value,['role','text','prompt_tokens','completion_tokens'],['task_id','after','tool','invocation_id']);
      if(!['chat','draft','review','finalize','analyze','outline','critique','compose'].includes(String(row.role))||
        !content(row.text,1800,1800,0)||!integer(row.prompt_tokens,4096)||!integer(row.completion_tokens,512,1)||row.tool!=null||row.invocation_id!=null||
        (row.task_id==null)!==(row.after==null)||row.task_id!=null&&!task(row.task_id)||
        row.after!=null&&(!Array.isArray(row.after)||row.after.length>3||row.after.some(value=>!task(value))||new Set(row.after).size!==row.after.length))throw Error('Invalid local task evidence');
      return {role:row.role as string,text:row.text,prompt_tokens:row.prompt_tokens,completion_tokens:row.completion_tokens,
        task_id:row.task_id==null?null:row.task_id as string,after:row.after==null?null:row.after as string[]};
    });
    const last=steps[steps.length-1];
    if(last.prompt_tokens!==result.prompt_tokens||last.completion_tokens!==result.completion_tokens||last.text!==clipped(result.text)||
      result.total_prompt_tokens!==steps.reduce((sum,row)=>sum+row.prompt_tokens,planning?.prompt_tokens??0)||
      result.total_completion_tokens!==steps.reduce((sum,row)=>sum+row.completion_tokens,planning?.completion_tokens??0))throw Error('Local usage binding changed');
    const identified=steps.filter(row=>row.task_id!==null);
    if(identified.length&&identified.length!==steps.length||new Set(identified.map(row=>row.task_id)).size!==identified.length||
      identified.some(row=>incomplete.includes(row.task_id!)))throw Error('Invalid local task identity');
    input=result.total_prompt_tokens;output=result.total_completion_tokens;
  }else if(result.total_prompt_tokens!==undefined||result.total_completion_tokens!==undefined||planning||incomplete.length||result.structured!=null||result.explicit!=null)throw Error('Unexpected local planning metadata');
  return {profile:{rows:count,columns},text:result.text,finish:result.finish_reason as 'stop'|'length',input,output,steps,incomplete:incomplete as string[],planning};
}

function text(parent:HTMLElement,value:string,tag='p'){const element=document.createElement(tag);element.textContent=value;parent.append(element);return element;}
export function workspaceData(parent:HTMLElement,workspace:string,actor:string,bridge:(command:DataRequest|ProfileRequest)=>Promise<unknown>,
  isCurrent:()=>boolean,localDraft:()=>string,onDraft:(answer:string)=>boolean,previewWorkbook:(content:string)=>Promise<unknown>){
  let busy=false,disposed=false,epoch=0,review:DataRequest|undefined,flight:number|undefined;
  const controls=document.createElement('fieldset');parent.append(controls);text(controls,'Data Studio · bounded CSV interpretation','legend');
  text(controls,'Send a reviewed CSV to the private backend for a deterministic profile and local interpretation. The local model receives the computed column profile and your question. No raw CSV cells, document retrieval or hosted-provider request are added to its prompt.');
  text(controls,'Supported CSV: 1–250 data rows, 1–12 unique printable column names, 40 UTF-8 bytes per name, 256 bytes per cell and 16 KiB in total. Formulas and text stay inert. The backend validates structure and computes statistics.');
  const prompt=document.createElement('textarea');prompt.rows=4;prompt.maxLength=4000;prompt.autocomplete='off';prompt.spellcheck=false;
  text(controls,'Question for local interpretation · at most 4,000 UTF-8 bytes','label').append(prompt);
  const csv=document.createElement('textarea');csv.rows=8;csv.maxLength=16384;csv.autocomplete='off';csv.spellcheck=false;
  text(controls,'CSV with one header row · at most 16,384 UTF-8 bytes','label').append(csv);
  const capacity=text(controls,'0 CSV bytes');
  const limit=document.createElement('input');limit.type='number';limit.min='1';limit.max='512';limit.step='1';limit.value='256';
  text(controls,'Final response output limit in tokens · 1–512','label').append(limit);
  const notice=text(parent,'Review the complete CSV and question before sending them.');notice.setAttribute('role','status');notice.setAttribute('aria-live','polite');
  const reviewPanel=document.createElement('section'),resultPanel=document.createElement('section');parent.append(reviewPanel,resultPanel);
  const inScope=()=>!disposed&&controls.isConnected&&isCurrent();
  const current=()=>inScope()&&document.visibilityState==='visible';
  function button(node:HTMLElement,label:string,action:()=>void){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=()=>{if(current()&&!busy)action();};node.append(element);return element;}
  function discard(){review=undefined;reviewPanel.replaceChildren();}
  function changed(){discard();resultPanel.replaceChildren();capacity.textContent=encoder.encode(csv.value).length+' of 16,384 CSV bytes';}
  for(const field of [prompt,csv,limit])field.addEventListener('input',changed);
  const picker=document.createElement('input');
  picker.type='file';picker.accept='.csv,.xlsx';
  text(controls,'Choose a CSV up to 16 KiB or XLSX up to 32 KiB','label').append(picker);
  text(controls,'CSV is read locally. Workbook preview sends the entire file to the private parser. Only the first visible sheet is imported. Use headers in row 1 and no formulas, merged cells or hidden rows or columns. Dates may appear as stored numbers.');
  const importButton=button(controls,'Preview and replace CSV draft',async()=>{
    const file=picker.files?.[0],workbook=file?.name.toLowerCase().endsWith('.xlsx');
    if(!file||!file.size||(!workbook&&!/\.csv$/i.test(file.name))||file.size>(workbook?32768:16384)){
      notice.textContent='Choose a CSV or XLSX within the file limits.';return;
    }
    const version=++epoch;
    busy=true;controls.disabled=true;discard();
    try{
      const bytes=new Uint8Array(await file.arrayBuffer());
      if(!current()||version!==epoch)return;
      if(bytes.length!==file.size)throw Error();
      let value:unknown;
      if(workbook){
        const row=record(await previewWorkbook(btoa(String.fromCharCode(...bytes))),['operation','data']);
        if(row.operation!=='office_preview')throw Error();
        value=row.data;
      }else value=new TextDecoder('utf-8',{fatal:true}).decode(bytes);
      if(!current()||version!==epoch)return;
      if(typeof value!=='string'||!value.trim()||value.includes('\0')||encoder.encode(value).length>16384)throw Error();
      csv.value=value;changed();notice.textContent='Review the imported table before submission. No model has run.';
    }catch{
      if(current()&&version===epoch)notice.textContent='Table import failed. Check the size, format and private parser availability.';
    }finally{
      picker.value='';importButton.disabled=true;busy=false;
      if(inScope())controls.disabled=document.visibilityState!=='visible';
    }
  });
  importButton.disabled=true;
  picker.onchange=()=>{discard();importButton.disabled=!picker.files?.length;};
  button(controls,'Replace CSV with my local file draft',()=>{
    const value=localDraft();if(!value||encoder.encode(value).length>16384||value.includes('\0')){notice.textContent='The existing local draft must contain 1–16,384 UTF-8 bytes without NUL characters. The CSV editor was kept unchanged.';return;}
    csv.value=value;changed();notice.textContent='Local draft copied into the CSV editor. No data has been submitted.';
  });
  function grouping(profile:DataReply['profile'],source:string){
    const panel=document.createElement('fieldset'),output=document.createElement('div');
    output.style.overflowX='auto';resultPanel.append(panel,output);
    function picker(title:string){
      const field=document.createElement('select');
      for(const col of profile.columns)field.add(new Option(col.name,col.name));
      field.onchange=()=>output.replaceChildren();
      text(panel,title,'label').append(field);return field;
    }
    const by=picker('Group by'),measure=picker('Measure');
    measure.selectedIndex=profile.columns.length-1;
    button(panel,'Send CSV again for private group statistics',async()=>{
      if(source!==csv.value||!panel.isConnected)return;
      const request_id=crypto.randomUUID(),group_by=by.value,column=measure.value;
      const version=++epoch;flight=version;busy=true;controls.disabled=panel.disabled=true;
      notice.textContent='Computing groups…';output.replaceChildren();
      try{
        const raw=await bridge({operation:'group_csv',request_id,consent:true,data_csv:source,group_by,measure:column});
        if(!current()||epoch!==version||source!==csv.value)return;
        const row=record(raw,['schema','actor_id','workspace_id','request_id','profile']);
        if(row.schema!=='thinkframe.native-profile.v1'||row.actor_id!==actor||row.workspace_id!==workspace||row.request_id!==request_id)throw Error();
        const data=record(row.profile,['group_by','measure','rows','groups']);
        if(data.rows!==profile.rows||data.group_by!==group_by||data.measure!==column||!Array.isArray(data.groups)||data.groups.length>profile.rows)throw Error();
        const table=document.createElement('table'),header=table.insertRow();
        for(const name of [group_by,'Numeric','Missing','Other','Total','Mean','Median','Min','Max'])text(header,name,'th');
        const labels=new Set<string>(),stats=['total','mean','median','minimum','maximum'];
        let count=0;
        for(const item of data.groups){
          const g=record(item,['label','numeric','missing','other'],stats);
          if(!content(g.label,256,256,0)||labels.has(g.label)||!integer(g.numeric,250)||!integer(g.missing,250)||!integer(g.other,250))throw Error();
          labels.add(g.label);
          const size=g.numeric+g.missing+g.other;
          if(!size)throw Error();
          count+=size;
          const tr=table.insertRow();text(tr,g.label||'(Missing)','th');
          for(const n of [g.numeric,g.missing,g.other])text(tr,String(n),'td');
          for(const key of stats){
            const v=g[key];
            if(g.numeric ? typeof v!=='string'||!/^-?\d{1,15}(?:\.\d{1,9})?$/.test(v) : v!==undefined)throw Error();
            text(tr,String(v??'—'),'td');
          }
        }
        if(count!==profile.rows)throw Error();
        output.append(table);notice.textContent='Computed numeric statistics without inference.';
      }catch{
        if(current()&&epoch===version)notice.textContent='Group statistics unavailable. Check workspace access.';
      }finally{
        if(flight===version){busy=false;flight=undefined;panel.disabled=false;if(inScope())controls.disabled=!current();}
      }
    });
  }
  function profileTable(value:Pick<DataReply,"profile">){
    const container=document.createElement('div');container.style.overflowX='auto';resultPanel.append(container);
    const table=document.createElement('table');container.append(table);text(table,'Backend-computed profile · '+value.profile.rows+' data rows','caption');
    const head=document.createElement('thead'),header=document.createElement('tr');head.append(header);table.append(head);
    for(const label of ['Column','Numeric','Other','Missing','Minimum','Maximum','Mean']){const cell=document.createElement('th');cell.scope='col';cell.textContent=label;header.append(cell);}
    const body=document.createElement('tbody');table.append(body);
    for(const row of value.profile.columns){const line=document.createElement('tr'),label=document.createElement('th');body.append(line);label.scope='row';label.textContent=row.name;line.append(label);
      text(line,String(row.numeric),'td');text(line,String(row.other),'td');
      const missing=text(line,String(row.missing),'td');
      const bar=document.createElement('meter');bar.max=value.profile.rows;bar.value=row.missing;
      bar.setAttribute('aria-label','Missing cells in '+row.name);missing.append(bar);
      for(const item of [row.minimum??'No numeric values',row.maximum??'No numeric values',row.mean??'No numeric values'])text(line,item,'td');}
    text(resultPanel,'Minimum, maximum and mean describe parsed finite numeric cells only. Decimal strings are shown as returned, without converting them to browser floating-point values. Missing or text cells are counted separately.');
  }
  async function submit(exact:DataRequest){
    if(!current()||busy||review!==exact)return;
    busy=true;controls.disabled=true;const version=++epoch;flight=version;discard();resultPanel.replaceChildren();
    notice.textContent='Submitting this reviewed CSV and question once. Waiting for local processing…';
    try{
      const raw=await bridge(exact);if(!current()||version!==epoch)return;
      const response=confirmedData(raw,workspace,actor,exact);if(!current()||version!==epoch)return;
      profileTable(response);text(resultPanel,response.incomplete.length?'Local interpretation with incomplete tasks':response.finish==='length'?'Local interpretation reached its response limit':'Local interpretation','h4');
      text(resultPanel,response.text,'pre');text(resultPanel,'Backend-reported input tokens: '+response.input+' · Output tokens: '+response.output+' · Local processing, with no model-provider charge reported.');
      if(response.planning)text(resultPanel,'Reported coordinator usage is included: '+response.planning.prompt_tokens+' input and '+response.planning.completion_tokens+' output tokens.');
      if(response.incomplete.length)text(resultPanel,'Incomplete task identities: '+response.incomplete.join(', '));
      if(response.steps.length){const activity=document.createElement('details');resultPanel.append(activity);text(activity,'Returned specialist activity','summary');
        for(const step of response.steps){text(activity,step.role+(step.task_id?' · '+step.task_id:'')+' · Input '+step.prompt_tokens+' · Output '+step.completion_tokens,'h5');text(activity,step.text,'pre');}}
      const append=button(resultPanel,'Append this interpretation to the artifact draft',()=>{
        if(onDraft(response.text)){append.disabled=true;notice.textContent='Interpretation appended to the existing Data Studio artifact draft. Save a private version explicitly to retain it.';}
        else notice.textContent='The existing draft plus this answer exceeds the private artifact bound. Edit or shorten the draft before appending; no text was truncated.';
      });
      text(resultPanel,'Request correlation '+exact.request_id+'. This native response identifies the submitted request; it is not a durable job, billing receipt or reusable permission.');
      notice.textContent='Profile and local response confirmed for this request. The interpretation may be incomplete; the computed profile remains separately displayed.';
    }catch{
      if(inScope()&&version===epoch){resultPanel.replaceChildren();discard();notice.textContent='Request '+exact.request_id+' has an unconfirmed outcome. No retry was sent. This direct context operation has no resumable job identity; a new confirmation would start a new request.';}
    }finally{
      if(flight===version){flight=undefined;busy=false;if(inScope()){
        controls.disabled=document.visibilityState!=='visible';
        if(version!==epoch&&document.visibilityState==='visible')notice.textContent='The earlier response was not displayed because the view became inactive. Its outcome is not confirmed here; enter data and review any new request.';
      }}
    }
  }
  button(controls,'Review statistics without inference',()=>{
    if(!current()||busy)return;
    discard();resultPanel.replaceChildren();
    if(!csv.value||encoder.encode(csv.value).length>16384||csv.value.includes('\0')){
      notice.textContent='Enter a CSV table up to 16 KiB.';return;
    }
    const source=csv.value,reviewEpoch=epoch;
    text(reviewPanel,'Send only this CSV to the private service for column statistics. No model will run.');
    text(reviewPanel,source,'pre');
    button(reviewPanel,'Confirm private analysis',async()=>{
      if(!current()||busy||epoch!==reviewEpoch||source!==csv.value)return;
      busy=true;controls.disabled=true;const version=++epoch;flight=version;discard();
      const request_id=crypto.randomUUID();
      notice.textContent='Computing statistics…';
      try{
        const raw=await bridge({operation:'profile_csv',data_csv:source,request_id,consent:true});
        if(!current()||epoch!==version)return;
        const row=record(raw,['schema','actor_id','workspace_id','request_id','profile']);
        if(row.schema!=='thinkframe.native-profile.v1'||row.actor_id!==actor||row.workspace_id!==workspace||row.request_id!==request_id)throw Error();
        const profile=confirmedProfile(row.profile);
        profileTable({profile});grouping(profile,source);
        notice.textContent='Column statistics received. No inference requested.';
      }catch{
        if(current()&&epoch===version)notice.textContent='Statistics unavailable. Check CSV limits and workspace permissions.';
      }finally{
        if(flight===version){busy=false;flight=undefined;if(inScope())controls.disabled=document.visibilityState!=='visible';}
      }
    });
    button(reviewPanel,'Discard this review',discard);
  });
  button(controls,'Review exact CSV and question',()=>{
    discard();resultPanel.replaceChildren();const maximum=Number(limit.value);
    if(!prompt.value.trim()||encoder.encode(prompt.value).length>4000||prompt.value.includes('\0')||!csv.value||encoder.encode(csv.value).length>16384||csv.value.includes('\0')||!integer(maximum,512,1)){
      notice.textContent='Enter a question of at most 4,000 UTF-8 bytes, CSV of 1–16,384 bytes, and a final response limit of 1–512 tokens.';return;
    }
    const exact:DataRequest=Object.freeze({request_id:crypto.randomUUID(),prompt:prompt.value,data_csv:csv.value,max_output_tokens:maximum,consent:true});review=exact;
    const heading=text(reviewPanel,'Confirm this data interpretation','h4');heading.tabIndex=-1;text(reviewPanel,'Actor '+actor+' · Workspace '+workspace);
    text(reviewPanel,'Private backend CSV bytes: '+encoder.encode(exact.data_csv).length+' · Final response output limit: '+maximum+' tokens');
    text(reviewPanel,'Question','h5');text(reviewPanel,exact.prompt,'pre');text(reviewPanel,'Complete submitted CSV','h5');text(reviewPanel,exact.data_csv,'pre');
    text(reviewPanel,'The private backend receives this CSV. It validates and computes the aggregate profile before local model processing. Any specialist work uses the existing backend limits; no additional documents, memories, connector grants or hosted transfer are selected.');
    const consent=document.createElement('input');consent.type='checkbox';text(reviewPanel,'I approve this exact CSV and question for local processing','label').prepend(consent);
    const apply=button(reviewPanel,'Send this reviewed request',()=>{if(review===exact&&consent.checked){consent.checked=false;apply.disabled=true;void submit(exact);}});
    apply.disabled=true;consent.onchange=()=>{apply.disabled=!consent.checked;};button(reviewPanel,'Discard this review',discard);heading.focus();notice.textContent='Nothing has been submitted. Review both inputs and explicitly confirm.';
  });
  button(controls,'Clear this data draft and result',()=>{picker.value='';importButton.disabled=true;prompt.value='';csv.value='';changed();notice.textContent='This Data Studio draft and its result were cleared from the view. No backend deletion or cancellation is implied.';});
  function visibility(){
    if(!inScope())return;
    if(document.visibilityState!=='visible'){
      ++epoch;picker.value='';importButton.disabled=true;prompt.value='';csv.value='';changed();controls.disabled=true;
      notice.textContent=busy?'Private inputs and result were cleared while the window was inactive. Any submitted processing may still finish; no retry or cancellation was sent.':'Private Data Studio inputs, result and pending confirmation were cleared while the window was inactive.';
    }else{controls.disabled=busy;notice.textContent=busy?'Waiting for the earlier request to finish. Its inactive result will not be restored.':'Copy or enter the CSV and question again before a new review.';}
  }
  function dispose(){if(disposed)return;disposed=true;++epoch;document.removeEventListener('visibilitychange',visibility);window.removeEventListener('pagehide',dispose);observer.disconnect();
    prompt.value='';csv.value='';discard();resultPanel.replaceChildren();controls.replaceChildren();notice.textContent='';}
  const observer=new MutationObserver(()=>{if(!controls.isConnected||!isCurrent())dispose();});
  document.addEventListener('visibilitychange',visibility);window.addEventListener('pagehide',dispose);observer.observe(document.body,{childList:true,subtree:true});
  if(!uuid(workspace)||!uuid(actor)){dispose();return;}
  controls.disabled=document.visibilityState!=='visible';
}
