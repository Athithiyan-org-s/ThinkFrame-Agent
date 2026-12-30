export type TrainingRow=Record<string,any>;
const sha=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{64}$/.test(value);
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
const integer=(value:unknown,min=0,max=Number.MAX_SAFE_INTEGER)=>typeof value==='number'&&Number.isSafeInteger(value)&&value>=min&&value<=max;
const timestamp=(value:unknown)=>typeof value==='string'&&Number.isFinite(Date.parse(value))&&/(Z|[+-]\d{2}:\d{2})$/.test(value);
const device=(value:unknown)=>typeof value==='string'&&/^(cpu|GPU-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$/.test(value)&&value!=='GPU-00000000-0000-0000-0000-000000000000';
const maybe=(value:unknown,valid:(value:any)=>boolean)=>value===null||valid(value);
function canonical(value:unknown):string {
  if(value===null||typeof value==='string'||typeof value==='boolean'||typeof value==='number')return JSON.stringify(value);
  if(Array.isArray(value))return '['+value.map(canonical).join(',')+']';
  if(typeof value!=='object')throw Error();
  return '{'+Object.entries(value).sort(([left],[right])=>left<right?-1:left>right?1:0).map(([key,item])=>JSON.stringify(key)+':'+canonical(item)).join(',')+'}';
}
async function fingerprint(value:unknown){return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(canonical(value)))),value=>value.toString(16).padStart(2,'0')).join('');}

export async function confirmedTraining(value:TrainingRow,workspace:string,actor:string,command:TrainingRow){
  const scoped=(row:TrainingRow)=>row&&row.workspace_id===workspace&&row.actor_id===actor;
  if(!scoped(value)||value.schema!=='thinkframe.training.v1'||value.action!==command.action||value.command_id!==(command.id??null)||
    value.profile_sha256!==(command.profile_sha256??null)||value.decision_digest!==(command.decision_digest??null)||
    value.activated!==false||typeof value.reused!=='boolean'||value.reused&&command.action!=='submit'||
    JSON.stringify(value.policy_mapping)!==JSON.stringify(['local_inference','cpu_compute_or_gpu_compute','workspace_job_and_time_limits'])||
    !Array.isArray(value.profiles)||value.profiles.length>16||!Array.isArray(value.jobs)||value.jobs.length>30||
    new Set(value.profiles.map((row:TrainingRow)=>row.profile_sha256)).size!==value.profiles.length||
    new Set(value.profiles.map((row:TrainingRow)=>row.profile?.id)).size!==value.profiles.length||
    new Set(value.jobs.map((row:TrainingRow)=>row.id)).size!==value.jobs.length)throw Error();
  async function profile(row:TrainingRow,digest:string){
    if(!scoped(row)||row.schema!=='thinkframe.training-profile.v1'||!uuid(row.id)||row.approved_for_training!==true||!sha(digest)||
      typeof row.model_id!=='string'||!/^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$/.test(row.model_id)||
      typeof row.model_revision!=='string'||!/^[A-Za-z0-9._-]{1,80}$/.test(row.model_revision)||
      !['model_manifest_sha256','dataset_sha256','dataset_manifest_sha256'].every(key=>sha(row[key]))||!maybe(row.resume_manifest_sha256,sha)||
      !['classification','causal-lm'].includes(row.mode)||!integer(row.labels,2,32)||!integer(row.epochs,1,3)||!integer(row.batch_size,1,8)||
      !integer(row.max_steps,1,15000)||!integer(row.max_seconds,30,7200)||!maybe(row.last_blocks,value=>integer(value,1,8))||
      typeof row.save_resume_state!=='boolean'||!device(row.device)||!integer(row.memory_mib,512,32768)||
      !integer(row.storage_bytes,1048576,34359738368)||!integer(row.retention_hours,24,168)||
      !row.runtime||!['2.9.1','2.9.1+cpu','2.9.1+cu128'].includes(row.runtime.torch)||row.runtime.transformers!=='4.57.1'||row.runtime.safetensors!=='0.6.2'||
      !timestamp(row.expires_at)||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(row.expires_at)||
      typeof row.review_reference!=='string'||[...row.review_reference].length<1||[...row.review_reference].length>200||/[\x00-\x1f\x7f]/.test(row.review_reference)||
      await fingerprint(row)!==digest)throw Error();
  }
  for(const offer of value.profiles){
    await profile(offer.profile,offer.profile_sha256);
    if(!sha(offer.registry_sha256)||offer.execution_authorized!==false||typeof offer.capacity_available!=='boolean'||
      !timestamp(offer.observed_at)||Date.parse(offer.profile.expires_at)<=Date.parse(offer.observed_at))throw Error();
  }
  for(const job of value.jobs){
    if(!scoped(job)||!uuid(job.id)||!['queued','running','succeeded','failed','cancelled','reconciliation_required'].includes(job.state)||
      job.platform_review!==undefined&&!['awaiting_review','approved','paused','expired','dispatched','closed'].includes(job.platform_review)||
      !integer(job.attempt,0,2)||!integer(job.fence)||!maybe(job.dispatch_fence,value=>integer(value,1)&&value===job.fence)||
      !timestamp(job.created_at)||!timestamp(job.deadline)||!timestamp(job.retained_until)||Date.parse(job.deadline)<Date.parse(job.created_at)||Date.parse(job.retained_until)<Date.parse(job.deadline)||
      typeof job.cancel_requested!=='boolean'||!maybe(job.error_code,value=>typeof value==='string'&&/^[A-Z][A-Z0-9_]{0,63}$/.test(value))||
      !sha(job.profile_sha256)||!sha(job.registry_sha256)||!maybe(job.receipt_digest,sha)||!maybe(job.erase_requested_at,timestamp)||!maybe(job.erased_at,timestamp)||
      typeof job.release_unconfirmed!=='boolean'||job.activated!==false||job.release_unconfirmed&&(job.dispatch_fence===null||job.receipt!==null)||
      job.state==='queued'&&job.dispatch_fence!==null||job.erased_at!==null&&(job.erase_requested_at===null||job.profile!==null||job.receipt!==null)||
      !Array.isArray(job.compute_intervals)||job.compute_intervals.length>2||new Set(job.compute_intervals.map((row:TrainingRow)=>row.fence)).size!==job.compute_intervals.length)throw Error();
    if(job.profile!==null)await profile(job.profile,job.profile_sha256);
    for(const interval of job.compute_intervals){
      if(!integer(interval.fence,1,job.fence)||!['cpu','cuda'].includes(interval.device_class)||!timestamp(interval.started)||!timestamp(interval.reserved_until)||
        Date.parse(interval.started)<Date.parse(job.created_at)||Date.parse(interval.reserved_until)<Date.parse(interval.started)||
        !maybe(interval.closed,value=>timestamp(value)&&Date.parse(value)>=Date.parse(interval.started)&&Date.parse(value)<=Date.parse(interval.reserved_until))||
        !maybe(interval.outcome,value=>['interrupted','succeeded','failed','cancelled','reconciliation_required'].includes(value))||!maybe(interval.reserved_time_ms,integer)||
        job.profile&&interval.device_class!==(job.profile.device==='cpu'?'cpu':'cuda'))throw Error();
    }
    if(job.receipt!==null){
      const receipt=job.receipt;
      if(!job.profile||!scoped(receipt)||receipt.schema!=='thinkframe.training-receipt.v1'||receipt.job_id!==job.id||receipt.fence!==job.dispatch_fence||
        receipt.profile_sha256!==job.profile_sha256||receipt.registry_sha256!==job.registry_sha256||receipt.device!==job.profile.device||
        receipt.process_reaped!==true||receipt.activated!==false||job.release_unconfirmed||['queued','running','reconciliation_required'].includes(job.state)||
        !['succeeded','failed','interrupted','cancelled','storage_limit','deadline_exceeded','not_started'].includes(receipt.outcome)||
        !timestamp(receipt.started_at)||!timestamp(receipt.finished_at)||Date.parse(receipt.finished_at)<Date.parse(receipt.started_at)||
        !integer(receipt.elapsed_ms,0,7260000)||!integer(receipt.child_cpu_ms,0,58080000)||!maybe(receipt.storage_bytes,value=>integer(value,0,34376515584))||
        !maybe(receipt.training_manifest_sha256,sha)||(receipt.outcome==='succeeded')!==(receipt.training_manifest_sha256!==null)||
        job.state==='succeeded'&&receipt.outcome!=='succeeded'||receipt.outcome==='succeeded'&&(receipt.storage_bytes===null||receipt.storage_bytes>job.profile.storage_bytes||Date.parse(receipt.finished_at)>Date.parse(job.deadline))||
        !Array.isArray(receipt.checkpoints)||receipt.checkpoints.length>3||new Set(receipt.checkpoints.map((row:TrainingRow)=>row.epoch)).size!==receipt.checkpoints.length||
        !receipt.checkpoints.every((row:TrainingRow)=>integer(row.epoch,1,job.profile.epochs)&&integer(row.steps,1,job.profile.max_steps)&&sha(row.manifest_sha256)&&typeof row.resumable==='boolean')||
        await fingerprint(receipt)!==job.receipt_digest)throw Error();
    }
  }
  const review=value.review;
  if(review!==null){
    await profile(review.profile,review.profile_sha256);
    const {decision_digest,...contract}=review;
    if(!scoped(review)||review.schema!=='thinkframe.training-review.v1'||!['review','submit'].includes(command.action)||
      review.job_id!==command.id||review.profile_sha256!==command.profile_sha256||!sha(review.registry_sha256)||review.execution_authorized!==false||
      !maybe(review.policy_revision,value=>integer(value,1,2147483647))||!scoped(review.route)||review.route.mode!=='training'||
      review.route.profile_sha256!==review.profile_sha256||review.route.registry_sha256!==review.registry_sha256||
      review.route.artifact_digest!==review.profile.model_manifest_sha256||review.route.device!==review.profile.device||
      await fingerprint(contract)!==decision_digest||command.action==='submit'&&decision_digest!==command.decision_digest)throw Error();
  }else if(command.action==='review')throw Error();
  if(['submit','read','cancel','erase'].includes(command.action)&&(value.jobs.length!==1||value.jobs[0].id!==command.id))throw Error();
  if(command.action==='submit'&&(value.jobs[0].profile_sha256!==command.profile_sha256||review&&value.jobs[0].registry_sha256!==review.registry_sha256))throw Error();
  return value;
}
