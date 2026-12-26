type Row = Record<string, any>;
type CaptionLimits={version:1|2;max_cues:number;max_bytes:number;duration_ms:number};
const sameLimits=(left:CaptionLimits,right:CaptionLimits)=>left.version===right.version&&left.max_cues===right.max_cues&&left.max_bytes===right.max_bytes&&left.duration_ms===right.duration_ms;
function requireLimits(value:Row,streaming:boolean):CaptionLimits{
  if(!value||Object.keys(value).sort().join(',')!=='duration_ms,max_bytes,max_cues,version'||
    value.version!==(streaming?2:1)||value.max_cues!==(streaming?2048:128)||value.max_bytes!==(streaming?262144:16384)||
    !Number.isSafeInteger(value.duration_ms)||value.duration_ms<(streaming?20000:1)||value.duration_ms>(streaming?600000:120000))throw Error();
  return value as CaptionLimits;
}
function base64(bytes:Uint8Array){let result='';for(let index=0;index<bytes.length;index+=8192)result+=String.fromCharCode(...bytes.subarray(index,index+8192));return btoa(result);}

const generationFields=['job_id','source_object','source_version','source_token','source_sha256','sha256','receipt_digest','model','model_revision','model_digest','device','format','bytes','language','created_at','expires_at'];
const summaryFields=['revision','sha256','mime','bytes','origin','language','language_origin','created_at','timing_revision','available','erased_at'];
const digest=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(value);
const timestamp=(value:unknown)=>typeof value==='string'&&Number.isFinite(Date.parse(value))&&/(Z|[+-]\d{2}:\d{2})$/.test(value);
const integer=(value:unknown,min:number,max:number)=>typeof value==='number'&&Number.isSafeInteger(value)&&value>=min&&value<=max;
const language=(value:unknown)=>value===null||typeof value==='string'&&value.length<=35&&/^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$/.test(value);
const cueText=(value:unknown)=>typeof value==='string'&&!!value.trim()&&new TextEncoder().encode(value).length<=384&&!/[\p{C}\p{Zl}\p{Zp}<>&]/u.test(value)&&!value.includes('-->');
const origin=(value:Row)=>value.origin==='user_edited'?'User-edited text':value.revision===0?'Generated original':'Adopted generated track';
const sameGeneration=(left:Row|null,right:Row|null)=>left===null||right===null?left===right:generationFields.every(key=>left[key]===right[key]);
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown){const node=document.createElement('details');parent.append(node);text(node,title,'summary');text(node,JSON.stringify(value,null,2),'pre');}
function requireGeneration(value:Row,limits:CaptionLimits){
  if(!value||!uuid(value.job_id)||!uuid(value.source_object)||typeof value.source_version!=='string'||
    !/^[\x20-\x7e]{1,256}$/.test(value.source_version)||!['source_token','source_sha256','sha256','receipt_digest','model_digest'].every(key=>digest(value[key]))||
    typeof value.model!=='string'||!/^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$/.test(value.model)||
    typeof value.model_revision!=='string'||!/^[A-Za-z0-9._-]{1,80}$/.test(value.model_revision)||
    typeof value.device!=='string'||!/^(cpu|GPU-[a-f0-9-]{36})$/.test(value.device)||!['srt','vtt'].includes(value.format)||
    !integer(value.bytes,44,limits.max_bytes)||!language(value.language)||!timestamp(value.created_at)||!timestamp(value.expires_at)||
    Date.parse(value.expires_at)<=Date.parse(value.created_at))throw Error();
}
function requireCues(cues:Row[],limits:CaptionLimits){
  if(!Array.isArray(cues)||cues.length<1||cues.length>limits.max_cues||!cues.every((cue,index)=>cue.ordinal===index+1&&
    integer(cue.start_ms,0,limits.duration_ms-1)&&integer(cue.end_ms,1,limits.duration_ms)&&cue.end_ms>cue.start_ms&&
    (index===0||cue.start_ms>=cues[index-1].end_ms)&&cueText(cue.text)))throw Error();
}
function requireSummary(value:Row,limits:CaptionLimits){
  if(!value||!integer(value.revision,0,64)||!integer(value.timing_revision,0,63)||!digest(value.sha256)||
    !['application/x-subrip','text/vtt'].includes(value.mime)||!['generated','user_edited'].includes(value.origin)||
    !language(value.language)||value.language_origin!==(value.language===null?'unspecified':value.origin==='generated'?'model_reported':'user_supplied')||
    !timestamp(value.created_at)||typeof value.available!=='boolean'||value.available!==(value.erased_at===null)||
    (value.erased_at!==null&&!timestamp(value.erased_at))||(value.available?!integer(value.bytes,44,limits.max_bytes):value.bytes!==0))throw Error();
  if(value.generation!==null)requireGeneration(value.generation,limits);
  if(value.revision===0){
    if(value.origin!=='generated'||value.timing_revision!==0||value.generation!==null||!value.available)throw Error();
  }else if(value.origin==='generated'){
    const generated=value.generation;
    if(!generated||value.timing_revision!==value.revision||value.sha256!==generated.sha256||value.language!==generated.language||
      value.mime!==(generated.format==='srt'?'application/x-subrip':'text/vtt')||(value.available&&value.bytes!==generated.bytes))throw Error();
  }else if(value.timing_revision===0?value.generation!==null:!value.generation||value.timing_revision>=value.revision)throw Error();
}
async function artifactBytes(artifact:Row,job:string,revision:number,limits:CaptionLimits){
  if(!artifact||!['srt','vtt'].includes(artifact.format)||artifact.mime!==(artifact.format==='srt'?'application/x-subrip':'text/vtt')||
    artifact.filename!==`thinkframe-captions-${job}-r${revision}.${artifact.format}`||!integer(artifact.bytes,44,limits.max_bytes)||
    !digest(artifact.sha256)||typeof artifact.data!=='string'||artifact.data.length>Math.ceil(limits.max_bytes/3)*4)throw Error();
  const bytes=Uint8Array.from(atob(artifact.data),value=>value.charCodeAt(0));
  const hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),value=>value.toString(16).padStart(2,'0')).join('');
  if(bytes.length!==artifact.bytes||hash!==artifact.sha256||base64(bytes)!==artifact.data)throw Error();
  return bytes;
}

export async function captionMedia(parent:HTMLElement,workspace:string,actor:string,job:Row,
  bridge:(payload:Row)=>Promise<Row>,isCurrent:()=>boolean){
  let view:Row|undefined,candidates:Row|undefined,review:Row|undefined,busy=false;
  const source=job.receipt,streaming=job.streaming_captions===true;
  let boundLimits:CaptionLimits|undefined;
  if(!source||!uuid(job.id)||!['sha256','source_token','source_sha256'].every(key=>digest(source[key])))throw Error();
  const notice=text(parent,'');notice.setAttribute('role','status');
  const controls=document.createElement('fieldset');parent.append(controls);
  const current=()=>isCurrent()&&parent.isConnected;
  function button(node:HTMLElement,label:string,callback:()=>Promise<void>){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=()=>void run(callback);node.append(element);return element;}
  function consent(node:HTMLElement,label:string){const input=document.createElement('input');input.type='checkbox';text(node,label,'label').prepend(input);return input;}
  function pagedCues(node:HTMLElement,cues:Row[],entry:(parent:HTMLElement,cue:Row,index:number)=>void){
    const panel=document.createElement('section');node.append(panel);let page=0;
    function renderPage(){
      panel.replaceChildren();
      text(panel,`Cues ${page*32+1}–${Math.min((page+1)*32,cues.length)} of ${cues.length}. Confirmation binds the complete ordered track.`);
      button(panel,'Previous cues',async()=>{page--;renderPage();}).disabled=page===0;
      button(panel,'Next cues',async()=>{page++;renderPage();}).disabled=(page+1)*32>=cues.length;
      cues.slice(page*32,(page+1)*32).forEach((cue,index)=>entry(panel,cue,page*32+index));
    }
    renderPage();
  }
  async function run(callback:()=>Promise<void>){
    if(busy||!current())return;
    busy=true;controls.disabled=true;
    try{await callback();}
    catch{if(current()){view=undefined;candidates=undefined;review=undefined;render();notice.textContent='Caption request unconfirmed. Reload current metadata before preparing another mutation. No action was automatically retried.';}}
    finally{if(current()){busy=false;controls.disabled=false;}}
  }
  function requireScope(value:Row){
    if(!value||value.workspace_id!==workspace||value.actor_id!==actor||value.job_id!==job.id)throw Error();
  }
  function requireSource(value:Row){
    if(value.generated_sha256!==source.sha256||value.source_token!==source.source_token||value.source_sha256!==source.source_sha256)throw Error();
  }
  async function requireHistory(value:Row){
    requireScope(value);requireSource(value);
    const limits=requireLimits(value.limits,streaming);
    if(boundLimits&&!sameLimits(boundLimits,limits))throw Error();
    const rows=value.history,selected=value.selected;
    if(!integer(value.version,0,64)||!integer(value.head_revision,0,64)||value.head_revision>value.version||!digest(value.head_sha256)||
      !timestamp(value.expires_at)||!Array.isArray(rows)||rows.length<1||rows.length>65||rows[0].revision!==0||rows[0].sha256!==source.sha256||
      rows[rows.length-1].revision!==value.head_revision||rows[rows.length-1].sha256!==value.head_sha256)throw Error();
    rows.forEach((item:Row,index:number)=>{
      requireSummary(item,limits);
      if(item.revision>value.version||(index>0&&item.revision<=rows[index-1].revision)||item.generation&&
        (item.generation.job_id===job.id||item.generation.source_token!==source.source_token||item.generation.source_sha256!==source.source_sha256))throw Error();
    });
    if(selected!==null){
      requireSummary(selected,limits);requireCues(selected.cues,limits);
      if(!selected.available||!rows.some((row:Row)=>summaryFields.every(key=>row[key]===selected[key])&&sameGeneration(row.generation,selected.generation)))throw Error();
      await artifactBytes(value.export,job.id,selected.revision,limits);
    }else if(value.export!==null)throw Error();
    if(!current())throw Error();
    boundLimits=limits;
  }
  async function captionRequest(action:string,settings:Row={},expected?:Row){
    if(!current())throw Error();
    const value=await bridge({operation:'caption_revisions',job_id:job.id,action,consent:action==='append'||action==='erase',...settings});
    await requireHistory(value);
    if(action==='history'&&(value.selected!==null||value.export!==null)||
      action==='read'&&(!value.selected||value.selected.revision!==(settings.revision??value.head_revision))||
      expected&&(!value.selected||!summaryFields.every(key=>expected[key]===value.selected[key])||!sameGeneration(expected.generation,value.selected.generation))||
      settings.format&&value.export?.format!==settings.format)throw Error();
    return value;
  }
  async function regenerationRequest(action:string,settings:Row={}){
    if(!current())throw Error();
    const value=await bridge({operation:'caption_regeneration',job_id:job.id,action,consent:action==='adopt',...settings});
    if(!current())throw Error();requireScope(value);return value;
  }
  function save(artifact:Row,bytes:Uint8Array<ArrayBuffer>){
    if(!current())return;
    const link=document.createElement('a'),url=URL.createObjectURL(new Blob([bytes],{type:artifact.mime}));
    link.download=artifact.filename;link.href=url;parent.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),30000);
  }
  async function loadCandidates(){
    const value=await regenerationRequest('candidates');requireSource(value);
    const limits=requireLimits(value.limits,streaming);
    if(!uuid(value.source_object)||typeof value.source_version!=='string'||!/^[\x20-\x7e]{1,256}$/.test(value.source_version)||
      !integer(value.version,0,64)||!integer(value.head_revision,0,63)||value.head_revision>value.version||!digest(value.head_sha256)||
      !timestamp(value.expires_at)||!Array.isArray(value.candidates)||value.candidates.length>20||new Set(value.candidates.map((row:Row)=>row.job_id)).size!==value.candidates.length)throw Error();
    for(const row of value.candidates){
      requireGeneration(row,limits);
      if(row.job_id===job.id||!['source_object','source_version','source_token','source_sha256'].every(key=>row[key]===value[key]))throw Error();
    }
    const head=await captionRequest('history');
    if(head.version!==value.version||head.head_revision!==value.head_revision||head.head_sha256!==value.head_sha256||!sameLimits(requireLimits(head.limits,streaming),limits))throw Error();
    view=head;candidates=value;review=undefined;render();notice.textContent='Retained same-source generation receipts loaded. Each adoption needs a new exact review and confirmation.';
  }
  async function prepare(candidate:Row){
    const snapshot=candidates;
    if(!snapshot||snapshot.version>=63)return;
    const requestID=crypto.randomUUID();
    const value=await regenerationRequest('review',{candidate_job_id:candidate.job_id,request_id:requestID,expected_version:snapshot.version,expected_sha256:snapshot.head_sha256});
    const limits=requireLimits(value.limits,streaming);
    if(!sameLimits(limits,requireLimits(snapshot.limits,streaming)))throw Error();
    requireGeneration(value.candidate,limits);requireCues(value.cues,limits);
    if(value.request_id!==requestID||value.generated_sha256!==source.sha256||value.expected_version!==snapshot.version||
      value.expected_head_revision!==snapshot.head_revision||value.expected_sha256!==snapshot.head_sha256||!digest(value.decision_digest)||
      !timestamp(value.expires_at)||Date.parse(value.expires_at)>Date.parse(candidate.expires_at)||!sameGeneration(value.candidate,candidate)||
      value.preview?.format!==candidate.format||value.preview?.bytes!==candidate.bytes||value.preview?.sha256!==candidate.sha256)throw Error();
    await artifactBytes(value.preview,candidate.job_id,0,limits);
    if(!current())return;
    review=value;render();notice.textContent='Exact generated content and source timing are ready for review. No inference or adoption has been authorized.';
  }
  function render(){
    controls.replaceChildren();
    text(controls,'Caption tracks, text revisions and private export','h4');
    text(controls,'Text edits preserve their measured timing track. Regenerated timing can be adopted only from an independently completed, same-source caption job. Timing is generated evidence, not independently verified subtitle alignment.');
    button(controls,'Load current caption head',async()=>{view=await captionRequest('read');candidates=undefined;review=undefined;render();notice.textContent='Current retained caption head loaded.';});
    button(controls,'Load revision metadata only',async()=>{view=await captionRequest('history');candidates=undefined;review=undefined;render();notice.textContent='Current caption history metadata loaded.';});
    const snapshot=view;
    if(snapshot){
      const limits=requireLimits(snapshot.limits,streaming);
      text(controls,`Caption profile v${limits.version}: at most ${limits.max_cues} cues, ${limits.max_bytes} artifact bytes and ${limits.duration_ms} ms on the source clock.`);
      text(controls,`History version ${snapshot.version} · Current revision ${snapshot.head_revision} · Expires ${snapshot.expires_at}`);
      detail(controls,'Source and original receipt',{source_token:snapshot.source_token,source_sha256:snapshot.source_sha256,generated_sha256:snapshot.generated_sha256,head_sha256:snapshot.head_sha256});
      for(const item of snapshot.history){
        text(controls,`Revision ${item.revision} · ${origin(item)} · Timing track ${item.timing_revision} · ${item.created_at} · ${item.language??'Language unspecified'} · ${item.language_origin.replaceAll('_',' ')}`);
        if(item.generation)detail(controls,'Independent generation receipt',item.generation);
        if(item.available)button(controls,'Read revision '+item.revision,async()=>{view=await captionRequest('read',{revision:item.revision},item);candidates=undefined;review=undefined;render();});
        else text(controls,'Content erased or expired at '+item.erased_at+'. Its immutable identity remains; reading, editing and export are unavailable.');
      }
      const selected=snapshot.selected;
      if(selected){
        const editable=selected.revision===snapshot.head_revision&&selected.sha256===snapshot.head_sha256&&snapshot.version<63;
        text(controls,`Selected revision ${selected.revision} · ${origin(selected)} · Fixed timing track ${selected.timing_revision}`,'h5');
        const drafts:string[]=selected.cues.map((cue:Row)=>cue.text);
        let editApproval:HTMLInputElement|undefined;
        pagedCues(controls,selected.cues,(parent,cue,index)=>{
          const input=document.createElement('input');input.value=drafts[index];input.maxLength=384;input.disabled=!editable;
          input.oninput=()=>{drafts[index]=input.value;if(editApproval)editApproval.checked=false;};
          text(parent,`Cue ${cue.ordinal} · ${cue.start_ms}–${cue.end_ms} ms (fixed)`,'label').append(input);
        });
        if(editable){
          text(controls,'Each cue permits one printable line up to 384 UTF-8 bytes, without caption markup.');
          const suppliedLanguage=document.createElement('input');suppliedLanguage.maxLength=35;suppliedLanguage.value=selected.origin==='user_edited'?selected.language??'':'';
          text(controls,'Language supplied by you (optional, e.g. en or ta-IN)','label').append(suppliedLanguage);
          const format=document.createElement('select');format.add(new Option('SRT','srt'));format.add(new Option('WebVTT','vtt'));format.value=selected.mime==='text/vtt'?'vtt':'srt';text(controls,'Revision format','label').append(format);
          const approval=consent(controls,'Save this exact text and language as a new immutable revision with the displayed timing track');
          editApproval=approval;
          for(const input of [suppliedLanguage,format])input.addEventListener('input',()=>{approval.checked=false;});
          button(controls,'Save user-edited revision',async()=>{
            const edits=drafts.map((text,index)=>({ordinal:index+1,text})),chosenLanguage=suppliedLanguage.value.trim()||null;
            if(!approval.checked||!edits.every((edit:{text:string})=>cueText(edit.text))||!language(chosenLanguage)||
              drafts.reduce((bytes,value)=>bytes+new TextEncoder().encode(value).length,0)>limits.max_bytes){notice.textContent='Review the complete text, byte ceiling, optional language and explicit save consent.';return;}
            approval.checked=false;review=undefined;candidates=undefined;
            const result=await captionRequest('append',{expected_version:snapshot.version,expected_sha256:snapshot.head_sha256,
              expected_timing_revision:selected.timing_revision,edits,language:chosenLanguage,format:format.value});
            const saved=result.selected;
            if(result.version!==snapshot.version+1||result.head_revision!==result.version||!saved||saved.revision!==result.head_revision||
              saved.sha256!==result.head_sha256||saved.origin!=='user_edited'||saved.language!==chosenLanguage||saved.timing_revision!==selected.timing_revision||
              !sameGeneration(saved.generation,selected.generation)||saved.cues.length!==selected.cues.length||!saved.cues.every((cue:Row,index:number)=>
                cue.ordinal===selected.cues[index].ordinal&&cue.start_ms===selected.cues[index].start_ms&&cue.end_ms===selected.cues[index].end_ms&&cue.text===edits[index]?.text))throw Error();
            view=result;render();notice.textContent='Immutable user-edited revision confirmed. Current history is from the server.';
          });
        }else text(controls,'This revision is read-only. Load the retained current head to prepare an edit when the history limit permits it.');
        for(const format of ['srt','vtt'])button(controls,'Export private '+format.toUpperCase(),async()=>{
          const result=await captionRequest('read',{revision:selected.revision,format},selected),bytes=await artifactBytes(result.export,job.id,selected.revision,limits);
          if(!current())return;view=result;review=undefined;candidates=undefined;render();save(result.export,bytes);notice.textContent='Private caption export verified against its exact receipt.';
        });
      }
      if(snapshot.head_revision>0){
        text(controls,'Erase all added caption tracks and edits','h5');
        text(controls,'This permanently removes every adopted generated track and every text edit in this history. Original and independent generation jobs have separate deletion controls.');
        const approval=consent(controls,'Permanently erase all added tracks and edits from this caption history');
        button(controls,'Erase added caption history',async()=>{
          if(!approval.checked){notice.textContent='Explicit full-history erasure consent is required.';return;}
          approval.checked=false;review=undefined;candidates=undefined;
          const result=await captionRequest('erase',{expected_version:snapshot.version,expected_sha256:snapshot.head_sha256});
          if(result.version!==snapshot.version+1||result.head_revision!==0||result.head_sha256!==result.generated_sha256||result.history.length!==1||result.selected&&result.selected.revision!==0)throw Error();
          view=result;render();notice.textContent='All added tracks and edits were erased. The generated original retains its own source-access and retention controls.';
        });
      }
      if(snapshot.version>=63)text(controls,'The lifetime addition limit has been reached. Remaining added history can still be erased.');
    }
    const adoption=document.createElement('section');controls.append(adoption);text(adoption,'Adopt a separately generated caption track','h5');
    text(adoption,'First complete an independently reviewed caption generation job for this exact private source. This action copies its released timing and text; it does not submit inference or reuse another execution grant.');
    button(adoption,'Find retained same-source generations',loadCandidates);
    if(candidates){
      text(adoption,`Reviewed target head ${candidates.head_revision} · History version ${candidates.version} · Head SHA-256 ${candidates.head_sha256}`);
      if(!candidates.candidates.length)text(adoption,'No independently completed, retained caption generation is eligible for this exact source.');
      for(const candidate of candidates.candidates){
        text(adoption,`Generation ${candidate.job_id} · ${candidate.model} · ${candidate.device} · Expires ${candidate.expires_at}`);
        detail(adoption,'Exact source, model artifact and generation receipt',candidate);
        if(candidates.version<63)button(adoption,'Review generation '+candidate.job_id,()=>prepare(candidate));
      }
    }
    const pending=review;
    if(pending){
      text(adoption,'Exact generated track review','h5');detail(adoption,'Retained review and source bindings',{request_id:pending.request_id,decision_digest:pending.decision_digest,
        expected_version:pending.expected_version,expected_head_revision:pending.expected_head_revision,expected_sha256:pending.expected_sha256,expires_at:pending.expires_at,candidate:pending.candidate});
      detail(adoption,'Destination parent caption limits',pending.limits);
      pagedCues(adoption,pending.cues,(parent,cue)=>{text(parent,`Cue ${cue.ordinal} · ${cue.start_ms}–${cue.end_ms} ms · ${cue.text}`);});
      button(adoption,'Save verified private generation preview',async()=>{const bytes=await artifactBytes(pending.preview,pending.candidate.job_id,0,requireLimits(pending.limits,streaming));save(pending.preview,bytes);});
      const approval=consent(adoption,'Adopt this exact released text and measured timing as a new immutable generated track for this caption history');
      button(adoption,'Confirm exact caption adoption',async()=>{
        if(!approval.checked||Date.parse(pending.expires_at)<=Date.now()){notice.textContent='A current exact review and explicit adoption confirmation are required.';return;}
        approval.checked=false;review=undefined;
        const result=await regenerationRequest('adopt',{candidate_job_id:pending.candidate.job_id,request_id:pending.request_id,
          expected_version:pending.expected_version,expected_sha256:pending.expected_sha256,decision_digest:pending.decision_digest});
        const accepted=result.adoption;
        if(!accepted||accepted.request_id!==pending.request_id||accepted.decision_digest!==pending.decision_digest||accepted.candidate_job_id!==pending.candidate.job_id||
          accepted.sha256!==pending.candidate.sha256||accepted.revision!==pending.expected_version+1||!timestamp(accepted.created_at)||typeof accepted.available!=='boolean')throw Error();
        await requireHistory(result.captions);
        if(!sameLimits(requireLimits(result.captions.limits,streaming),requireLimits(pending.limits,streaming)))throw Error();
        const retained=result.captions.history.find((item:Row)=>item.revision===accepted.revision);
        if(accepted.available!==Boolean(retained?.available)||retained&&(retained.origin!=='generated'||retained.sha256!==accepted.sha256||retained.generation?.job_id!==accepted.candidate_job_id))throw Error();
        if(!current())return;
        view=result.captions;candidates=undefined;render();
        notice.textContent=`Adoption receipt confirmed for revision ${accepted.revision}. ${accepted.available?'The accepted track remains available.':'The accepted track has since been erased or is unavailable.'} The displayed history is the current server head and may have advanced.`;
        detail(controls,'Immutable adoption receipt',accepted);
      });
    }
    button(controls,'Close caption editor',async()=>{parent.remove();});
  }
  render();await run(async()=>{view=await captionRequest('history');render();notice.textContent='Current caption history metadata loaded.';});
}
