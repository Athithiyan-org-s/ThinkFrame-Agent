type Row=Record<string,any>;
const names:Record<string,string>={github:'GitHub',orcid:'ORCID',crossref:'Crossref',datacite:'DataCite',gemini:'Gemini'};
const ids=Object.keys(names);
const label=(value:string)=>value.replaceAll('_',' ');
const uuid=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(value);
const digest=(value:unknown)=>typeof value==='string' && /^[a-f0-9]{64}$/.test(value);
function text(parent:HTMLElement,value:string,tag='p'){const node=document.createElement(tag);node.textContent=value;parent.append(node);return node;}
function detail(parent:HTMLElement,title:string,value:unknown){const node=document.createElement('details');parent.append(node);text(node,title,'summary');text(node,JSON.stringify(value,null,2),'pre');}
function integer(value:unknown,min=0,max=2147483647){if(!Number.isSafeInteger(value) || Number(value)<min || Number(value)>max)throw Error();return value as number;}
function boolean(value:unknown){if(typeof value!=='boolean')throw Error();return value;}
function string(value:unknown,max:number,min=0){if(typeof value!=='string'||value.length<min||value.length>max)throw Error();return value;}
function time(value:unknown,nullable=true){if(value===null&&nullable)return;if(typeof value!=='string'||!/(Z|[+-]\d\d:\d\d)$/.test(value)||!Number.isFinite(Date.parse(value)))throw Error();}
function optionalRevision(value:unknown){if(value!==null)integer(value);}
function rows(value:unknown,max:number):Row[]{if(!Array.isArray(value)||value.length>max||value.some(item=>!item||typeof item!=='object'||Array.isArray(item)))throw Error();return value;}
function allows(entry:Row,operation:string){return entry.definition.management_actions.some((action:Row)=>action.operation===operation&&action.operator_enabled);}

export function registry(value:Row,workspace:string,actor:string,selection:string){
  if(value?.schema!=='thinkframe.connectors.v1'||value.workspace_id!==workspace||value.actor_id!==actor||
      value.remote_probe_performed!==false||value.execution_authorized!==false||
      value.history_retention!=='server_audit_and_bounded_caller_journal')throw Error();
  time(value.observed_at,false);boolean(value.history_complete);
  const entries=rows(value.entries,5),expected=selection?[selection]:ids;
  if(entries.map(entry=>entry.id).join(',')!==expected.join(','))throw Error();
  for(const entry of entries){
    const {id,connection:c,health:h,synchronization:s,policy:p,definition:d}=entry;
    if(!ids.includes(id)||!c||!h||!s||!p||!d||entry.execution_authorized!==false||p.execution_authorized!==false||
        p.new_exact_authorization_required!==true||d.operator_configuration_verified!==false||d.runtime_availability_asserted!==false||d.name!==names[id])throw Error();
    integer(c.revision);optionalRevision(c.credential_revision);if(c.identity_label!==null)string(c.identity_label,200);
    if(!['disconnected','connected','reauthorization_required','pending_authorization','pending_verification','credential_verified','verification_expired','public_lookup'].includes(c.state)||
        !['oauth_token','api_key','none'].includes(c.credential_kind)||!Array.isArray(c.granted_scopes)||c.granted_scopes.length>1)throw Error();
    c.granted_scopes.forEach((scope:unknown)=>string(scope,80));boolean(c.credential_stored);boolean(c.rotation_pending);time(c.verification_expires_at);
    if(![null,'verified','credential_rejected','model_unavailable','rate_limited','provider_unavailable'].includes(c.verification_outcome)||
        id==='github'&&c.granted_scopes.length||id==='orcid'&&c.granted_scopes.length&&c.granted_scopes[0]!=='/authenticate'||
        ['orcid','crossref','datacite'].includes(id)&&c.credential_stored)throw Error();
    if(!['unobserved','observed_success','credential_rejected','rate_limited','review_required','unavailable','unverified_report'].includes(h.status)||
        !['server_profile_observation','server_public_works_observation','provider_health_ledger','caller_activity_journal','none'].includes(h.evidence_source)||
        ![null,'success','verified','credential_rejected','rate_limited','provider_unavailable','invalid_response','unknown_failure','review_credential','review_cost','requested','returned','rejected'].includes(h.last_outcome))throw Error();
    time(h.observed_at);time(h.last_success_at);integer(h.freshness_window_seconds,1,300);boolean(h.observation_within_window);
    boolean(s.supported);boolean(s.enabled);optionalRevision(s.credential_revision);integer(s.failures,0,3);time(s.next_due_at);time(s.lease_until);
    boolean(p.strict_free_required);boolean(p.context_transfer_consent_required);if(p.workspace_feature_allowed!==null)boolean(p.workspace_feature_allowed);
    if(p.credential_verification_authorizes_inference!==null&&p.credential_verification_authorizes_inference!==false||
        id!=='gemini'&&p.strict_free_required||id!=='github'&&s.supported||
        !Array.isArray(p.models_with_current_route_evidence)||p.models_with_current_route_evidence.length>16)throw Error();
    p.models_with_current_route_evidence.forEach((model:unknown)=>string(model,200));
    string(d.credential_scope,320,1);boolean(d.operator_enabled);
    if(!['public_profile_oauth','authenticate_only_oauth','anonymous_exact_doi','user_owned_api_key'].includes(d.authorization)||
        !['explicit_same_account_reauthorization','not_applicable_token_discarded','not_applicable_anonymous','explicit_api_key_replacement'].includes(d.credential_refresh))throw Error();
    const capabilities=rows(d.capabilities,5),actions=rows(d.management_actions,8);
    if(!capabilities.length||new Set(capabilities.map(cap=>cap.id)).size!==capabilities.length||new Set(actions.map(action=>action.operation)).size!==actions.length)throw Error();
    for(const capability of capabilities){
      if(!/^[a-z_]{1,80}$/.test(string(capability.id,80,1))||capability.external_effect!==false)throw Error();
      string(capability.label,100,1);string(capability.boundary,320,1);boolean(capability.operator_enabled);boolean(capability.automatic);
    }
    const accepted:Record<string,string[]>={github:['status','start','reauthorize','sync','repositories','enable_sync','disable_sync','disconnect'],
      orcid:['status','start','works','disconnect'],gemini:['status','save','verify','disconnect'],crossref:[],datacite:[]};
    const path=id==='gemini'?`/v1/workspaces/${workspace}/gemini-connection`:`/v1/${id}-profile`;
    for(const action of actions){
      const method=id==='gemini'?({status:'GET',save:'PUT',verify:'POST',disconnect:'DELETE'} as Record<string,string>)[action.operation]:'POST';
      if(!accepted[id].includes(action.operation)||action.path!==path||action.method!==method||
          action.revision_required!==(action.operation!=='status')||action.credential_revision_required!==(action.operation==='reauthorize')||
          action.explicit_consent_required!==(action.operation==='reauthorize'))throw Error();
      boolean(action.remote_request);boolean(action.operator_enabled);
    }
  }
  const history=rows(value.history,50);
  if(new Set(history.map(event=>event.id)).size!==history.length)throw Error();
  for(const event of history){
    if(!uuid(event.id)||!ids.includes(event.connector_id)||selection&&event.connector_id!==selection||event.execution_authorized!==false||
        !/^[a-z_]{1,80}$/.test(string(event.event,80,1))||
        !['server_connection_audit','server_profile_observation','server_public_works_observation','models_list_verification','caller_activity_journal'].includes(event.evidence_source)||
        ![null,'answer','analyze','compose','outline','critique'].includes(event.agent)||event.lease_id!==null&&!uuid(event.lease_id))throw Error();
    if(event.outcome!==null&&!/^[a-z_]{1,40}$/.test(string(event.outcome,40,1)))throw Error();
    optionalRevision(event.connection_revision);optionalRevision(event.credential_revision);time(event.created_at,false);
  }
  return value;
}

function profile(value:Row,workspace:string,actor:string,id:string,operation:string){
  if(value?.workspace_id!==workspace||value.actor_id!==actor||value.authorize_url!==null||
      (value.repositories!=null)!==(id==='github'&&operation==='repositories')||
      (value.works!=null)!==(id==='orcid'&&operation==='works'))throw Error();
  integer(value.revision);
  if(id==='github'){
    integer(value.credential_revision);integer(value.failures,0,3);boolean(value.auto_sync);boolean(value.rotation_pending);
    if(!['disconnected','present','rejected'].includes(value.credential_state)||
        ![null,'success','credential_rejected','rate_limited','provider_unavailable','invalid_response','unknown_failure'].includes(value.last_outcome))throw Error();
    if(value.login!==null&&!/^[a-zA-Z0-9-]{1,39}$/.test(string(value.login,39,1)))throw Error();
    if(value.public_repos!==null)integer(value.public_repos,0,Number.MAX_SAFE_INTEGER);
    for(const key of ['synced_at','health_observed_at','last_success_at'])time(value[key]);
    if(operation==='repositories'){
      if(!digest(value.snapshot))throw Error();
      for(const repo of rows(value.repositories,5)){
        if(!/^[A-Za-z0-9._-]{1,100}$/.test(string(repo.name,100,1)))throw Error();
        if(repo.language!==null)string(repo.language,80);integer(repo.stars,0,Number.MAX_SAFE_INTEGER);integer(repo.open_items,0,Number.MAX_SAFE_INTEGER);boolean(repo.archived);time(repo.updated_at,false);
      }
    }else if(value.snapshot!==null)throw Error();
  }else{
    if(id!=='orcid'||value.researcher!==null&&!/^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$/.test(string(value.researcher,19)))throw Error();
    time(value.linked_at);
    if(value.next_cursor!==null&&(operation!=='works'||!/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$/.test(string(value.next_cursor,2048))))throw Error();
    if(operation==='works')for(const work of rows(value.works,10)){string(work.title,240);string(work.doi,173,1);}
  }
  return value;
}

export function workspaceConnectors(parent:HTMLElement,workspace:string,actor:string,role:string,
  bridge:(resource:string,payload:Row)=>Promise<Row>,isCurrent:()=>boolean,
  openBrowser:(fields:{connector:string;intent:string;revision:number;credentialRevision?:number})=>Promise<void>,navigate:(surface:'Hosted chat'|'Studios')=>void){
  let busy=false,offset=0,view:Row|undefined,identity:Row|undefined,identityConnector='';
  const current=()=>parent.isConnected&&isCurrent();
  const fieldset=document.createElement('fieldset');parent.append(fieldset);
  text(fieldset,'Supported connectors','legend');
  text(fieldset,'Read saved connector state without contacting providers. Operator configuration, observed health and execution authorization are separate.');
  const select=document.createElement('select');select.add(new Option('All supported connectors',''));
  for(const id of ids)select.add(new Option(names[id],id));text(fieldset,'Connector','label').append(select);
  const notice=text(fieldset,'');notice.setAttribute('role','status');
  const listing=document.createElement('section'),review=document.createElement('section');fieldset.append(listing,review);
  function button(node:HTMLElement,title:string,perform:()=>void){const button=document.createElement('button');button.type='button';button.textContent=title;button.onclick=perform;node.append(button);return button;}
  function discard(){review.replaceChildren();}
  async function request(perform:()=>Promise<void>){
    if(busy||!current())return;busy=true;fieldset.disabled=true;
    try{await perform();}catch{
      if(current()){view=undefined;identity=undefined;listing.replaceChildren();discard();notice.textContent='Operation or current state unconfirmed. Refresh state and activity before another review. No automatic mutation retry was sent.';}
    }finally{if(current()){busy=false;fieldset.disabled=false;}}
  }
  async function refreshed(start:number){
    if(!current())throw Error();const selected=select.value;
    const value=registry(await bridge('connectors',{offset:start,...(selected?{connector_id:selected}:{})}),workspace,actor,selected);
    if(!current()||select.value!==selected)throw Error();return value;
  }
  function load(start:number){void request(async()=>{
    discard();identity=undefined;view=undefined;listing.replaceChildren();view=await refreshed(start);offset=start;render();
    notice.textContent='Saved connector state loaded. No provider request was made.';
  });}
  select.onchange=()=>{view=undefined;identity=undefined;listing.replaceChildren();discard();offset=0;};
  button(fieldset,'Refresh connector registry',()=>load(0));
  function readStatus(entry:Row){void request(async()=>{
    discard();identity=undefined;
    const value=profile(await bridge(entry.id,{operation:'status'}),workspace,actor,entry.id,'status');
    const latest=await refreshed(offset);
    if(!current()||latest.entries.find((candidate:Row)=>candidate.id===entry.id)?.connection.revision!==value.revision)throw Error();
    view=latest;identity=value;identityConnector=entry.id;render();notice.textContent='Current identity status confirmed. Public metadata requests require their own review.';
  });}
  function prepare(entry:Row,operation:string,baseline?:Row,cursor?:string,secret?:string){
    if(busy||!current()||!view||entry.connection.revision>=2147483647||!allows(entry,operation==='connect'?'start':operation))return;
    if(baseline&&(baseline.actor_id!==actor||baseline.workspace_id!==workspace||baseline.revision!==entry.connection.revision))return;
    const explanations:Record<string,string>={
      connect:'Continue to the approved browser review to link this public identity. Sign in there as the displayed actor in the displayed workspace. Opening the page does not create a connection.',
      reauthorize:'Review same-account GitHub OAuth rotation in the approved browser. Both connection and credential revisions must still match. Only the existing numeric GitHub identity may replace this token; no additional scopes are requested.',
      repositories:'Request at most five owned public repository metadata records from GitHub. This grants no agent access to the returned snapshot.',
      sync:'Use the stored GitHub credential to request this linked account’s public profile once.',
      enable_sync:'Opt in to bounded hourly public-profile reads. Signed public push hints may wake these already authorized reads. Synchronization stops after three failures. No repository writes or agent execution are authorized.',
      disable_sync:'Withdraw automatic public-profile synchronization and its active lease. Keep the identity connection.',
      works:'Request one page of up to ten public DOI records from ORCID. Continuation is bound to this researcher and consumed once.',
      save:'Send the entered replacement key to the configured authenticated server for encrypted storage. The key is hidden in this review and cleared from the input. Existing verification is invalidated; inference is not authorized.',
      verify:'Contact the Gemini Models API to verify this exact saved credential. Model-list access establishes neither strict-free eligibility nor inference consent.',
      disconnect:'Revoke this workspace connection through the authoritative backend. Pending identity handoffs and stored credentials are revoked. Audit and accounting follow existing retention.',
    };
    if(!explanations[operation]||operation==='save'&&(!secret||!/^[!-~]{16,4096}$/.test(secret)))return;
    discard();text(review,'Confirm exact connector operation','h3');text(review,explanations[operation]);
    text(review,`Actor ${actor}\nWorkspace ${workspace}\nConnector ${names[entry.id]}\nIdentity ${entry.connection.identity_label??'Not linked'}\nConnection revision ${entry.connection.revision}\nCredential revision ${entry.connection.credential_revision??'Not applicable'}`,'pre');
    text(review,entry.definition.credential_scope);
    const consent=document.createElement('input');consent.type='checkbox';text(review,'I approve this operation for the exact identity and revision','label').prepend(consent);
    const apply=button(review,['connect','reauthorize'].includes(operation)?'Continue to the approved browser review':'Submit confirmed operation',()=>{
      if(!consent.checked)return;
      const submittedSecret=secret;secret=undefined;discard();
      void request(async()=>{
        if(!current())throw Error();const revision=entry.connection.revision;
        if(['connect','reauthorize'].includes(operation)){
          await openBrowser({connector:entry.id,intent:operation,revision,...(operation==='reauthorize'?{credentialRevision:entry.connection.credential_revision}:{})});
          if(!current())return;view=undefined;identity=undefined;listing.replaceChildren();
          notice.textContent='Complete the exact browser review, then return and refresh. No connection or rotation has been confirmed.';return;
        }
        if(entry.id==='gemini'){
          const result=await bridge('geminiConnection',{operation,revision,...(operation==='save'?{api_key:submittedSecret}:{})});
          const value=result.connection;
          if(!current()||result.actor_id!==actor||result.workspace_id!==workspace||!value||value.inference_enabled!==false||
              !['disconnected','pending_verification','credential_verified','verification_expired'].includes(value.state)||
              value.revision!==revision+(operation==='verify'?0:1)||operation==='save'&&value.state!=='pending_verification'||
              operation==='disconnect'&&value.state!=='disconnected')throw Error();
          if(value.model_id!==null&&!/^models\/[a-zA-Z0-9._-]{1,193}$/.test(value.model_id))throw Error();
          time(value.updated_at);time(value.verified_until);
        }else{
          const value=profile(await bridge(entry.id,{operation,revision,...(cursor?{cursor}:{})}),workspace,actor,entry.id,operation);
          const read=['repositories','works'].includes(operation);
          if(value.revision!==revision+(read?0:1)||
              operation==='disconnect'&&(entry.id==='github'?value.credential_state!=='disconnected'||value.login!==null:value.researcher!==null)||
              operation!=='disconnect'&&(entry.id==='github'?value.login!==baseline?.login:value.researcher!==baseline?.researcher)||
              operation==='enable_sync'&&!value.auto_sync||operation==='disable_sync'&&value.auto_sync)throw Error();
          identity=value;identityConnector=entry.id;
        }
        if(!current())return;
        notice.textContent='Server response confirmed. Refreshing saved connector state…';
        try{
          view=await refreshed(offset);
          if(identity&&view.entries.find((candidate:Row)=>candidate.id===identityConnector)?.connection.revision!==identity.revision)identity=undefined;
          render();notice.textContent='Server response confirmed for the reviewed operation. Current state and retained activity refreshed. No execution grant was created.';
        }catch{
          if(current()){view=undefined;identity=undefined;listing.replaceChildren();notice.textContent='Operation response confirmed, but latest state is unavailable. Refresh before another action.';}
        }
      });
    });
    apply.disabled=true;consent.onchange=()=>{apply.disabled=!consent.checked;};
    button(review,'Discard review',()=>{secret=undefined;discard();});review.scrollIntoView({block:'nearest'});
  }
  function render(){
    if(!current()||!view)return;listing.replaceChildren();
    text(listing,`Actor ${actor} · Workspace ${workspace} · Snapshot observed ${view.observed_at}`);
    text(listing,'Reading or connecting grants no agent execution, hosted context transfer or synchronization.');
    for(const entry of view.entries){
      const node=document.createElement('article');listing.append(node);const c=entry.connection,d=entry.definition,h=entry.health,s=entry.synchronization,p=entry.policy;
      text(node,d.name,'h3');text(node,'Connection: '+label(c.state)+' · Identity: '+(c.identity_label??'Not linked'));
      text(node,`Connection revision ${c.revision} · Credential revision ${c.credential_revision??'Not applicable'}`);
      text(node,d.credential_scope);text(node,'Credential lifecycle: '+label(d.credential_refresh));
      text(node,d.operator_enabled?'Operator enabled; runtime availability has not been probed.':'New provider activity disabled by the operator.');
      text(node,'Stored credential: '+(c.credential_stored?'Yes':'No')+' · Scopes: '+(c.granted_scopes.join(', ')||'No additional scopes'));
      if(c.rotation_pending)text(node,'Credential rotation pending. Refresh after completing or cancelling the browser flow.');
      text(node,'Observed health: '+label(h.status)+' · Evidence: '+label(h.evidence_source));
      text(node,'Last observation: '+(h.observed_at??'Unobserved')+' · Last success: '+(h.last_success_at??'Not reported')+' · Outcome: '+(h.last_outcome??'Not reported'));
      text(node,(h.observation_within_window?'Within':'No observation within')+` the server’s ${h.freshness_window_seconds}-second observation window. No live availability is inferred.`);
      if(s.supported){
        text(node,`Automatic public-profile sync: ${s.enabled?'Enabled':'Disabled'} · Failures ${s.failures} · Credential revision ${s.credential_revision??'Not bound'}`);
        text(node,`Next due: ${s.next_due_at??'Not scheduled'} · Lease until: ${s.lease_until??'No active lease reported'}`);
      }else text(node,'Automatic synchronization is not supported for this connector.');
      const capabilities=document.createElement('details');node.append(capabilities);text(capabilities,'Capabilities and exact authorization boundaries','summary');
      for(const capability of d.capabilities){text(capabilities,capability.label+' · '+(capability.operator_enabled?'Operator enabled':'Operator disabled'),'h4');text(capabilities,capability.boundary);
        if(capability.automatic)text(capabilities,'Requires separately recorded opt-in and current server policy.');}
      text(capabilities,'New exact execution authorization is required. No external action grant is included.');
      if(['github','orcid'].includes(entry.id)){
        button(node,'Read current '+d.name+' status',()=>readStatus(entry));
        if(allows(entry,'start')&&!c.credential_stored&&(entry.id==='github'||c.identity_label===null))button(node,'Review browser connection',()=>prepare(entry,'connect'));
        if(entry.id==='github'&&allows(entry,'reauthorize')&&c.credential_stored&&c.credential_revision!==null)button(node,'Review same-account credential rotation',()=>prepare(entry,'reauthorize'));
        if(identityConnector===entry.id&&identity&&identity.revision===c.revision){
          const base=identity;text(node,'Current public identity: '+(base.login??base.researcher??'Not linked'));
          if(entry.id==='github'&&base.login){
            text(node,'Public repositories: '+(base.public_repos??'Not reported'));
            if(allows(entry,'repositories'))button(node,'Review public repository request',()=>prepare(entry,'repositories',base));
            if(allows(entry,'sync')&&base.credential_state==='present'&&!base.rotation_pending)button(node,'Review public-profile refresh',()=>prepare(entry,'sync',base));
            if(base.auto_sync)button(node,'Review synchronization withdrawal',()=>prepare(entry,'disable_sync',base));
            else if(allows(entry,'enable_sync')&&base.credential_state==='present'&&!base.rotation_pending)button(node,'Review hourly public-profile synchronization',()=>prepare(entry,'enable_sync',base));
          }
          if(entry.id==='orcid'&&base.researcher&&allows(entry,'works')){
            button(node,'Review first public DOI works page',()=>prepare(entry,'works',base));
            if(base.next_cursor)button(node,'Review next public DOI works page',()=>prepare(entry,'works',base,base.next_cursor));
          }
          if(c.state!=='disconnected'&&allows(entry,'disconnect'))button(node,'Review identity disconnection',()=>prepare(entry,'disconnect',base));
          if(base.repositories){
            if(!base.repositories.length)text(node,'No public repository metadata returned.');
            for(const repo of base.repositories)text(node,`${repo.name} · ${repo.language??'Language not reported'} · ${repo.stars} stars · ${repo.open_items} open items · ${repo.archived?'Archived':'Active'} · ${repo.updated_at}`);
            text(node,'Public metadata snapshot '+base.snapshot,'code');
          }
          if(base.works){
            if(!base.works.length)text(node,base.next_cursor?'No supported DOI records on this page; another page is available.':'No supported public DOI records returned.');
            for(const work of base.works)text(node,work.title+'\n'+work.doi,'pre');
          }
        }
      }
      if(entry.id==='gemini'){
        text(node,'Strict-free eligibility, hosted transfer consent, inference consent, token counting, quotas and actual usage remain independent.');
        text(node,'Workspace inference feature: '+(p.workspace_feature_allowed===null?'Not reported':p.workspace_feature_allowed?'Allowed by additional policy':'Restricted by additional policy'));
        text(node,'Models with current route evidence: '+(p.models_with_current_route_evidence.join(', ')||'None reported')+'. This evidence and model-list verification do not authorize inference.');
        if(role!=='viewer'){
          if(allows(entry,'save')){
            const key=document.createElement('input');key.type='password';key.autocomplete='new-password';key.maxLength=4096;
            text(node,'Replacement Gemini API key','label').append(key);key.oninput=discard;
            button(node,'Review encrypted key replacement',()=>{const value=key.value;if(!/^[!-~]{16,4096}$/.test(value)){notice.textContent='Enter a supported key of 16–4096 printable ASCII characters.';return;}key.value='';prepare(entry,'save',undefined,undefined,value);});
          }
          if(c.credential_stored&&allows(entry,'verify'))button(node,'Review Models API verification',()=>prepare(entry,'verify'));
          if(c.state!=='disconnected'&&allows(entry,'disconnect'))button(node,'Review key disconnection',()=>prepare(entry,'disconnect'));
        }
        button(node,'Open hosted conversations',()=>{discard();navigate('Hosted chat');});
      }
      if(['crossref','datacite'].includes(entry.id)){
        text(node,'Anonymous exact DOI lookup is requested through an explicitly reviewed local context-chat operation for an answer or analyze agent. No account connection is created.');
        button(node,'Open local Research Studio',()=>{discard();navigate('Studios');});
      }
    }
    text(listing,'Retained connector activity','h3');text(listing,'Server audit and a bounded caller journal. An empty page does not establish that no earlier activity occurred.');
    if(!view.history.length)text(listing,'No retained activity on this page.');
    for(const event of view.history)detail(listing,event.connector_id+' · '+label(event.event)+' · '+event.created_at,event);
    if(offset>0)button(listing,'Newer activity',()=>load(Math.max(0,offset-50)));
    if(!view.history_complete&&offset<=29950)button(listing,'Older retained activity',()=>load(offset+50));
    text(listing,view.history_complete?'End of the retained selection.':'Additional retained activity may be available.');
  }
}
