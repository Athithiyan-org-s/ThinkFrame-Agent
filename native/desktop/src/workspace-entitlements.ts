type RecordValue = Record<string, any>;
const features = ['chat','comparisons','agents','knowledge','workflows','tools','local_inference','gemini_inference','speech','media','cpu_compute','gpu_compute'];
const limits = [
  ['daily_jobs','Workspace jobs per UTC day',100000], ['monthly_jobs','Workspace jobs per UTC month',3100000],
  ['member_daily_jobs','Jobs per member per UTC day',100000], ['concurrent_jobs','Queued and running jobs',128],
  ['local_input_tokens_monthly','Local input token reservations per UTC month',Number.MAX_SAFE_INTEGER],
  ['local_output_tokens_monthly','Local output token reservations per UTC month',Number.MAX_SAFE_INTEGER],
  ['gemini_tokens_monthly','Gemini token reservations per UTC month',Number.MAX_SAFE_INTEGER],
  ['media_jobs_monthly','Media job reservations per UTC month',3100000],
  ['cpu_time_reserved_ms_monthly','CPU reserved milliseconds per UTC month',Number.MAX_SAFE_INTEGER],
  ['gpu_time_reserved_ms_monthly','GPU reserved milliseconds per UTC month',Number.MAX_SAFE_INTEGER],
] as const;
const label=(value:string)=>value.replaceAll('_',' ');
function text(parent:HTMLElement,value:string,tag='p') {const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown) {const node=document.createElement('details');parent.append(node);text(node,title,'summary');text(node,JSON.stringify(value,null,2),'pre');}

export async function workspaceEntitlements(parent:HTMLElement,workspace:string,actor:string,
  bridge:(payload:RecordValue)=>Promise<RecordValue>,isCurrent:()=>boolean) {
  let view:RecordValue|undefined,active=false,uncertain=false;
  const title=text(parent,'Workspace feature entitlements and subscription lifecycle','h3');
  text(parent,'Additional backend restrictions. Active subscriptions do not authorize execution or private context transfer. Real payments remain disabled.');
  const notice=text(parent,'','p');notice.setAttribute('role','status');
  const refresh=document.createElement('button');refresh.type='button';refresh.textContent='Refresh entitlements';parent.append(refresh);
  const content=document.createElement('section');parent.append(content);
  const current=()=>isCurrent() && parent.isConnected && title.isConnected;
  function validate(value:RecordValue,change?:RecordValue) {
    if(value.workspace_id!==workspace || value.actor_id!==actor || value.payments_enabled!==false || value.execution_granted!==false ||
      value.kind!=='internal_execution_policy' || value.scope!=='additional_workspace_restrictions' || value.restriction_only!==true ||
      !Number.isSafeInteger(value.revision) || value.revision<0 || typeof value.can_edit!=='boolean' ||
      !['unmanaged','active','renewal_due','suspended','cancelled','expired'].includes(value.state) ||
      !Array.isArray(value.plans) || value.plans.length>64 || !Array.isArray(value.history) || value.history.length>100 ||
      value.definition_limit!==64 || value.history_limit!==100 || typeof value.history_complete!=='boolean')throw Error();
    const usage=value.usage;
    if(usage.resource_basis!=='conservative_reserved_capacity' || usage.refunds_applied!==false ||
      usage.hardware_utilization_inferred!==false || usage.provider_usage_inferred!==false || usage.deleted_reservations_reconstructed!==false ||
      Object.values(usage.resources).some(item=>typeof item!=='string' || !/^[0-9]{1,40}$/.test(item)))throw Error();
    if(change && (value.command_id!==change.id || typeof value.reused!=='boolean' || value.revision<=change.revision))throw Error();
    const seen=new Set<string>();
    for(const plan of value.plans) {
      if(seen.has(plan.plan_id) || plan.plan_id!==plan.record.plan_id || plan.plan_id!==plan.record.definition.plan_id ||
        !Number.isSafeInteger(plan.revision) || plan.revision<1)throw Error();
      seen.add(plan.plan_id);
    }
  }
  async function read(change?:RecordValue) {
    if(active || !current())return;
    if(change && (!view?.can_edit || uncertain || change.revision!==view.revision))return;
    active=true;refresh.disabled=true;
    content.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(item=>item.disabled=true);
    try{
      const result=await bridge({change:change??null});
      if(!current())return;
      validate(result,change);view=result;uncertain=false;render();
      notice.textContent=change?'Exact entitlement command confirmed. Current shared billing revision is refreshed.':'Current workspace restrictions and retained usage loaded.';
    }catch{
      if(!current())return;
      if(change)uncertain=true;else view=undefined;
      render();notice.textContent=change?'Change unconfirmed. Refresh the ledger before another decision; no retry was sent.':'Entitlements unavailable for this session or workspace.';
    }finally{if(current()){active=false;refresh.disabled=false;content.querySelectorAll<HTMLFieldSetElement>('fieldset').forEach(item=>item.disabled=uncertain);}}
  }
  function render() {
    content.replaceChildren();if(!view)return;
    const snapshot=view;
    text(content,'State: '+label(snapshot.state)+' · Shared billing revision '+snapshot.revision);
    const members=snapshot.members;
    text(content,'Members '+members.members+', pending invitations '+members.pending_members+'; seats '+members.seats+', pending seats '+members.pending_seats+'.');
    if(snapshot.subscription) {
      const subscription=snapshot.subscription,definition=subscription.definition;
      text(content,definition.name,'h4');
      text(content,'Plan '+subscription.plan_id+' · Definition revision '+subscription.definition_revision+' · Subscription revision '+subscription.revision);
      text(content,'Member limit '+definition.member_limit+' · Seat limit '+definition.seat_limit+' · Expires '+subscription.expires_at);
      text(content,'Renewal '+subscription.renewal_mode+' · Period '+subscription.period_days+' days · Authorized end '+(subscription.renewal_until??'No automatic renewal'));
      text(content,'Configured feature restrictions. Lifecycle state and backend policy govern admission. Updating a plan definition does not replace the immutable subscription snapshot.');
      for(const key of features)text(content,label(key)+': '+(snapshot.features[key]===true?'Enabled in definition':'Restricted in definition'));
      for(const [key,title] of limits)text(content,title+': '+definition.limits[key]);
    }else text(content,'No entitlement subscription configured. Existing execution policies still apply.');
    const usage=snapshot.usage;
    text(content,'UTC day '+usage.utc_day+' · UTC month '+usage.utc_month+' · Daily admissions '+usage.daily_jobs+' · Monthly admissions '+usage.monthly_jobs+' · Peak member daily admissions '+usage.peak_member_daily_jobs);
    text(content,'Queued jobs '+usage.queued_jobs+' · Running jobs '+usage.running_jobs+' · Occupied operation slots '+usage.occupied_operation_slots+' (internal graph coordinators excluded).');
    text(content,'Conservative reserved capacity. Refunds, measured hardware utilization and actual provider usage are not inferred. History: '+usage.resource_history+'. Deleted reservations are not reconstructed. Compute scope: '+usage.compute_scope+'.');
    for(const [key,value] of Object.entries(usage.resources))text(content,label(key)+': '+value+(key.endsWith('_ms')?' milliseconds':key.includes('tokens')?' tokens':' jobs'));
    if(snapshot.remaining) {
      text(content,'Backend-reported remaining capacity does not establish execution authorization or provider readiness.');
      detail(content,'Remaining seats, members, operation slots and resource units',snapshot.remaining);
    }
    if(!snapshot.history_complete)text(content,'Most recent 100 entitlement records are displayed. Earlier immutable records remain in the ledger.');
    detail(content,'Plan definitions and immutable administrative history',{plans:snapshot.plans,history:snapshot.history});
    if(!snapshot.can_edit){text(content,'Read-only. Owner authority and the entitlement write switch are required.');return;}
    const form=document.createElement('form');content.append(form);
    const group=document.createElement('fieldset');group.disabled=uncertain;form.append(group);text(group,'Prepare an owner decision','legend');
    const operation=document.createElement('select');
    for(const value of ['define_plan','subscribe','withdraw_plan','configure_renewal','renew','restore','suspend','cancel','expire'])operation.add(new Option(label(value),value));
    text(group,'Action','label').append(operation);
    const plans=document.createElement('select');plans.add(new Option('Create new definition / no selection',''));
    for(const item of snapshot.plans)plans.add(new Option(item.record.definition.name+' · revision '+item.revision+' · '+item.record.state,item.plan_id));
    const planLabel=text(group,'Plan definition','label');planLabel.append(plans);
    const fields=document.createElement('section');group.append(fields);
    const prepare=document.createElement('button');prepare.type='submit';prepare.textContent='Review exact owner decision';group.append(prepare);
    const review=document.createElement('section');content.append(review);
    let entries:Record<string,HTMLInputElement>={},flags:Record<string,HTMLInputElement>={},renewal:HTMLSelectElement|undefined;
    const selected=()=>snapshot.plans.find((item:RecordValue)=>item.plan_id===plans.value);
    function input(key:string,title:string,value:unknown,minimum?:number,maximum?:number) {
      const entry=document.createElement('input');entry.name=key;entry.required=true;entry.value=String(value);entry.autocomplete='off';
      if(minimum!==undefined){entry.type='number';entry.min=String(minimum);entry.max=String(maximum);entry.step='1';}
      else entry.maxLength=key==='name'?80:35;
      text(fields,title,'label').append(entry);entries[key]=entry;return entry;
    }
    function draft() {
      review.replaceChildren();fields.replaceChildren();entries={};flags={};renewal=undefined;
      planLabel.hidden=!['define_plan','subscribe','withdraw_plan'].includes(operation.value);
      if(operation.value==='define_plan') {
        const definition=selected()?.record.definition;
        input('name','Name',definition?.name??'');input('seat_limit','Seat limit',definition?.seat_limit??1,1,100000);
        input('member_limit','Member limit',definition?.member_limit??1,1,100000);
        input('max_period_days','Maximum subscription period (days)',definition?.max_period_days??30,1,366);
        text(fields,'A new draft starts with restricted features and zero ceilings. Choose every permitted feature and ceiling explicitly.');
        for(const key of features){const checkbox=document.createElement('input');checkbox.type='checkbox';checkbox.checked=definition?.features[key]??false;const field=text(fields,label(key),'label');field.prepend(checkbox);flags[key]=checkbox;}
        for(const [key,title,maximum] of limits)input(key,title,definition?.limits[key]??0,0,maximum);
      }
      if(['subscribe','restore','renew','configure_renewal'].includes(operation.value)) {
        input('period_days','Subscription period (days)',snapshot.subscription?.period_days??30,1,366);
        renewal=document.createElement('select');renewal.add(new Option('Manual','manual'));renewal.add(new Option('Automatic with bounded end date','automatic'));
        text(fields,'Renewal mode','label').append(renewal);
        const expiry=input('renewal_until','Exact automatic renewal end (UTC ISO timestamp)','');expiry.placeholder='YYYY-MM-DDTHH:mm:ssZ';expiry.required=false;expiry.disabled=true;
        renewal.onchange=()=>{expiry.disabled=renewal?.value!=='automatic';expiry.required=!expiry.disabled;review.replaceChildren();};
        text(fields,'The backend enforces the selected definition and bounded renewal end. Renewal does not grant execution permission.');
      }
    }
    operation.onchange=draft;plans.onchange=draft;form.oninput=()=>review.replaceChildren();draft();
    form.onsubmit=(event)=>{
      event.preventDefault();if(active || uncertain || !current())return;
      try{
        const whole=(key:string,minimum:number,maximum:number)=>{const raw=entries[key]?.value??'';const value=Number(raw);if(!/^[0-9]{1,16}$/.test(raw)||!Number.isSafeInteger(value)||value<minimum||value>maximum)throw Error();return value;};
        const change:RecordValue={id:crypto.randomUUID(),revision:snapshot.revision,consent:true,action:operation.value};
        const chosen=selected();
        if(operation.value==='define_plan') {
          const name=entries.name.value.trim();if(!name || name.length>80 || /[\x00-\x1f\x7f]/.test(name))throw Error();
          const seats=whole('seat_limit',1,100000);
          change.definition={plan_id:chosen?.plan_id??crypto.randomUUID(),name,seat_limit:seats,member_limit:whole('member_limit',seats,100000),max_period_days:whole('max_period_days',1,366),
            features:Object.fromEntries(features.map(key=>[key,flags[key].checked])),limits:Object.fromEntries(limits.map(([key,,maximum])=>[key,whole(key,0,maximum)]))};
        }else {
          if(['subscribe','withdraw_plan'].includes(operation.value)){if(!chosen)throw Error();change.plan_id=chosen.plan_id;change.plan_revision=chosen.revision;}
          if(['subscribe','restore','renew','configure_renewal'].includes(operation.value)){
            change.period_days=whole('period_days',1,366);change.renewal_mode=renewal!.value;change.renewal_until=renewal!.value==='automatic'?entries.renewal_until.value:null;
            if(change.renewal_until && (!/[Zz]$|[+-]\d{2}:\d{2}$/.test(change.renewal_until)||!Number.isFinite(Date.parse(change.renewal_until))))throw Error();
          }
        }
        const frozen=JSON.parse(JSON.stringify(change));review.replaceChildren();
        text(review,'Exact owner decision','h4');text(review,'Actor '+actor+' · Workspace '+workspace+' · Shared billing revision '+frozen.revision);
        text(review,JSON.stringify(frozen,null,2),'pre');
        const confirmation=document.createElement('input');confirmation.type='checkbox';
        const consent=text(review,'Approve this exact change, including any displayed automatic renewal end','label');consent.prepend(confirmation);
        const save=document.createElement('button');save.type='button';save.disabled=true;save.textContent='Record confirmed entitlement decision';review.append(save);
        confirmation.onchange=()=>{save.disabled=!confirmation.checked;};
        save.onclick=()=>{if(!confirmation.checked || active || uncertain || !current())return;save.disabled=true;confirmation.checked=false;void read(frozen);};
      }catch{review.replaceChildren();notice.textContent='Complete all fields using whole resource units and a valid UTC renewal expiry.';}
    };
  }
  refresh.onclick=()=>void read();
  await read();
}
