import {confirmedTraining,type TrainingRow as Row} from './training-contracts';

function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function details(parent:HTMLElement,label:string,value:unknown){const node=document.createElement('details');parent.append(node);text(node,label,'summary');text(node,JSON.stringify(value,null,2),'pre');}
function profile(parent:HTMLElement,value:Row){
  text(parent,value.model_id+' · '+value.mode,'h4');text(parent,'Operator profile '+value.id+' · '+value.review_reference);
  text(parent,'Registered model revision '+value.model_revision+' · Device '+value.device);
  text(parent,`${value.epochs} epochs · Batch ${value.batch_size} · Maximum ${value.max_steps} steps · ${value.labels} labels`);
  text(parent,`Ceilings: ${value.max_seconds} seconds, ${value.memory_mib} MiB memory, ${value.storage_bytes} storage bytes`);
  text(parent,`Retention ${value.retention_hours} hours · Profile expires ${value.expires_at}`);
  details(parent,'Complete fixed model/data manifests, resume source, runtime and operator profile',value);
}
function jobEvidence(parent:HTMLElement,job:Row){
  text(parent,job.state.replaceAll('_',' ')+' · '+job.id,'h4');
  text(parent,'Created '+job.created_at+' · Deadline '+job.deadline+' · Retained until '+job.retained_until);
  text(parent,`Attempt ${job.attempt} · Worker fence ${job.fence} · Dispatch fence ${job.dispatch_fence??'not dispatched'} · Cancellation ${job.cancel_requested?'requested':'not requested'}`);
  if(job.error_code)text(parent,'Reported error '+job.error_code);
  if(job.platform_review)text(parent,'Platform review · '+job.platform_review.replaceAll('_',' '));
  text(parent,job.release_unconfirmed?'Process release unconfirmed: occupied capacity and unresolved holds remain.':'No unconfirmed process release reported.');
  text(parent,'Erasure '+(job.erased_at?'completed at '+job.erased_at:job.erase_requested_at?'requested at '+job.erase_requested_at+'; physical cleanup pending':'not requested'));
  const receipt=job.receipt;
  if(receipt){
    text(parent,`Authenticated outcome ${receipt.outcome} · Supervised wall ${receipt.elapsed_ms} ms · Child-process CPU ${receipt.child_cpu_ms} ms`);
    text(parent,'Storage '+(receipt.storage_bytes===null?'unavailable; unresolved storage remains held conservatively':receipt.storage_bytes+' bytes'));
    text(parent,'Training manifest '+(receipt.training_manifest_sha256??'no successful training manifest'));
    for(const checkpoint of receipt.checkpoints)text(parent,`Epoch ${checkpoint.epoch} · ${checkpoint.steps} steps · Manifest ${checkpoint.manifest_sha256} · Resume state ${checkpoint.resumable?'retained':'not retained'}`);
  }else text(parent,'No retained authenticated completion receipt is available. A reservation does not establish training success.');
  text(parent,'No physical GPU utilization is reported. Compute intervals represent reserved device time. Model activation remains disabled.');
  details(parent,'Exact retained profile, receipts, checkpoints and allocation intervals',job);
}

export async function workspaceTraining(parent:HTMLElement,workspace:string,actor:string,role:string,
  bridge:(payload:Row)=>Promise<Row>,isCurrent:()=>boolean){
  let report:Row|undefined,review:Row|undefined,recovery:string|undefined,change:{action:'cancel'|'erase';job:Row}|undefined,busy=false,knownJob='';
  const canStart=['owner','admin'].includes(role),current=()=>parent.isConnected&&isCurrent();
  const unreleased=()=>!!report?.jobs.some((job:Row)=>job.release_unconfirmed||job.state==='reconciliation_required');
  const notice=text(parent,'');notice.setAttribute('role','status');
  const controls=document.createElement('fieldset');parent.append(controls);
  function button(node:HTMLElement,label:string,action:()=>Promise<void>|void){const element=document.createElement('button');element.type='button';element.textContent=label;element.onclick=()=>{if(!busy&&current())void action();};node.append(element);return element;}
  function confirm(node:HTMLElement,label:string){const element=document.createElement('input');element.type='checkbox';text(node,label,'label').prepend(element);return element;}
  async function send(command:Row,exact?:Row){
    if(busy||!current())return;
    if(['review','submit'].includes(command.action)&&(!canStart||recovery||unreleased()))return;
    if(['cancel','erase'].includes(command.action)&&recovery)return;
    if(command.action!=='list'&&(typeof command.id!=='string'||!/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(command.id))){notice.textContent='Use an exact valid job UUID.';return;}
    const mutation=['submit','cancel','erase'].includes(command.action),oldRecovery=recovery;
    busy=true;controls.disabled=true;notice.textContent='Reading the authoritative training ledger…';
    if(command.action!=='submit')review=undefined;
    if(mutation){recovery=command.id;knownJob=command.id;}
    try{
      const result=await bridge(command);
      if(!current())return;
      const value=await confirmedTraining(result,workspace,actor,command);
      if(command.action==='submit'&&exact&&value.jobs[0].registry_sha256!==exact.registry_sha256)throw Error();
      if(command.action==='erase'&&value.jobs[0].erase_requested_at===null)throw Error();
      if(!current())return;
      report=value;review=command.action==='submit'?undefined:value.review??undefined;change=undefined;
      if(mutation||command.action==='read'&&command.id===oldRecovery||command.action==='list'&&value.jobs.some((job:Row)=>job.id===oldRecovery))recovery=undefined;
      render();notice.textContent=command.action==='review'?'Exact profile and route verified. Review alone does not authorize training.':
        command.action==='submit'?'Training request received. Platform approval is required for execution. Read the job for progress; its output remains inactive.':
        command.action==='cancel'?'Cancellation returned the current durable state. Unconfirmed process release continues to hold capacity.':
        command.action==='erase'?'Erasure request confirmed. Physical cleanup and unresolved holds remain visible until settled.':'Current caller-scoped profiles and retained job evidence loaded.';
    }catch{
      if(current()){report=undefined;review=undefined;change=undefined;render();notice.textContent=mutation?
        'Mutation outcome unconfirmed. Read the same job before another submission. No mutation was retried.':
        'Training data is unavailable or the session changed. Read the same job or current list before continuing.';}
    }finally{if(current()){busy=false;controls.disabled=false;}}
  }
  function render(){
    controls.replaceChildren();text(controls,'My training requests','h3');
    text(controls,'Review a fixed operator-registered model and dataset profile before submitting a training request. Execution requires platform approval. Activation, promotion, rollback and retirement remain separate operator decisions.');
    text(controls,'Actor '+actor+' · Workspace '+workspace);
    if(!canStart)text(controls,'New training requires an authorized owner or administrator. Current authorized job reads, cancellation and erasure remain available.');
    if(unreleased())text(controls,'A returned job still has unconfirmed process release or requires reconciliation. Read its existing attempt before reviewing another training job.');
    button(controls,'Read registered profiles and retained jobs',()=>send({action:'list',consent:false}));
    const identifier=document.createElement('input');identifier.value=knownJob;identifier.maxLength=36;identifier.autocomplete='off';
    text(controls,'Existing training job UUID','label').append(identifier);identifier.oninput=()=>{knownJob=identifier.value;};
    button(controls,'Read this exact job',()=>send({action:'read',id:identifier.value,consent:false}));
    if(recovery){const id=recovery;text(controls,'Unconfirmed job '+id+'. Read it before another submission or lifecycle mutation. No mutation is automatically retried.');button(controls,'Read unconfirmed job',()=>send({action:'read',id,consent:false}));}
    if(report){
      text(controls,'Registered profiles','h3');
      if(!report.profiles.length)text(controls,'No currently eligible profile is reported for this actor and workspace. Retained job management remains available when new training is disabled.');
      for(const offer of report.profiles){
        const card=document.createElement('article');controls.append(card);profile(card,offer.profile);
        text(card,'Profile SHA-256 '+offer.profile_sha256+' · Registry SHA-256 '+offer.registry_sha256);
        text(card,'Worker observation '+offer.observed_at+' · Cooperative process slot '+(offer.capacity_available?'reported available':'unavailable at that observation')+'. This is not physical CPU/GPU utilization and does not authorize execution.');
        const reviewButton=button(card,'Review training request',()=>send({action:'review',id:crypto.randomUUID(),profile_sha256:offer.profile_sha256,consent:false}));
        reviewButton.disabled=!canStart||!!recovery||unreleased()||Date.parse(offer.profile.expires_at)<=Date.now();
      }
      text(controls,'My training results','h3');text(controls,'Up to 30 caller-owned retained jobs are listed. Older known jobs can be read by exact ID.');
      if(!report.jobs.length)text(controls,'No retained jobs returned.');
      for(const job of report.jobs){
        const card=document.createElement('article');controls.append(card);jobEvidence(card,job);
        button(card,'Read current job',()=>send({action:'read',id:job.id,consent:false}));
        if(!recovery&&['queued','running'].includes(job.state)&&!job.cancel_requested)button(card,'Review cancellation',()=>{change={action:'cancel',job};review=undefined;render();});
        if(!recovery&&!['queued','running'].includes(job.state)&&job.erase_requested_at===null)button(card,'Review private artifact erasure',()=>{change={action:'erase',job};review=undefined;render();});
      }
    }
    if(review){
      const exact=review,section=document.createElement('section');controls.append(section);text(section,'Exact training review','h3');profile(section,exact.profile);
      text(section,'Job '+exact.job_id+' · Actor '+exact.actor_id+' · Workspace '+exact.workspace_id+' · Decision digest '+exact.decision_digest);
      details(section,'Complete immutable review and resource route',exact);
      const approval=confirm(section,'Authorize this exact model, dataset, runtime, device, resource ceilings and retention for the displayed job. Do not activate or promote its output.');
      const submit=button(section,'Submit training request',async()=>{
        if(!approval.checked||Date.parse(exact.profile.expires_at)<=Date.now()){notice.textContent='A current exact review and explicit training confirmation are required.';return;}
        approval.checked=false;await send({action:'submit',id:exact.job_id,profile_sha256:exact.profile_sha256,decision_digest:exact.decision_digest,consent:true},exact);
      });submit.disabled=!canStart||!!recovery||unreleased();
      button(section,'Discard training review',()=>{review=undefined;render();});
    }
    if(change){
      const exact=change,section=document.createElement('section');controls.append(section);text(section,exact.action==='cancel'?'Confirm training cancellation':'Confirm private artifact erasure','h3');
      text(section,'Actor '+actor+' · Workspace '+workspace+' · Job '+exact.job.id+' · Profile '+exact.job.profile_sha256+' · Last observed fence '+exact.job.fence);
      text(section,exact.action==='cancel'?'Request cancellation of this exact job. Process occupancy remains held until release is confirmed.':
        'Permanently erase this job’s private outputs and profile content. Audit digests and unresolved resource holds remain. No registered model is activated or retired.');
      const approval=confirm(section,'Confirm this exact lifecycle request');
      button(section,'Confirm '+exact.action,async()=>{if(!approval.checked)return;approval.checked=false;await send({action:exact.action,id:exact.job.id,consent:exact.action==='erase'});});
      button(section,'Keep current job',()=>{change=undefined;render();});
    }
  }
  render();await send({action:'list',consent:false});
}
