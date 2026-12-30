import {useState} from 'react';
import {adminApi,AdminApiError} from './api';

const workloads = {
  chat_copies_enabled:'Encrypted workspace chat copies',workloads_enabled:'All workloads',provider_chat_enabled:'Provider requests',aai_enabled:'Autonomous execution',
  chat_response_enabled:'Chat responses',comparison_enabled:'Comparisons',agent_run_enabled:'Agent runs',
  knowledge_ingest_enabled:'Knowledge ingestion',workflow_run_enabled:'Workflow runs',local_chat_enabled:'Local chat jobs',
  gemini_chat_enabled:'Gemini chat jobs',local_speech_enabled:'Local speech',neural_media_enabled:'Neural media',
  model_training_enabled:'Training',
  tools_enabled:'Direct tools and approvals',sandbox_enabled:'Objective sandbox grants and dispatch',
  knowledge_enabled:'Knowledge context access',
  cpu_compute_enabled:'CPU table analysis, workbook import and data workbook export',
  marketplace_publish_enabled:'Template publishing and sharing',marketplace_install_enabled:'Template installation and upgrades',
  github_profile_enabled:'GitHub connections and sync',knowledge_sharing_enabled:'Knowledge sharing approvals and execution',
  artifact_delivery_enabled:'External artifact approvals and delivery',
};
const roles=['owner','admin','manager','member','viewer'];

export function WorkloadControls({base,token,rows,refresh,initial}:{
  initial?:{scope:'user'|'workspace'|'organization';id:string};
  base:string;token:string;rows:Record<string,unknown>[];refresh:()=>Promise<void>;
}){
  const [client,setClient]=useState('web');
  const [key,setKey]=useState('');
  const [feature,setFeature]=useState('workloads_enabled');
  const [scope,setScope]=useState<string>(initial?.scope??'global');
  const [target,setTarget]=useState(initial?.id??'');
  const [role,setRole]=useState('owner');
  const [pending,setPending]=useState(false);
  const [error,setError]=useState('');
  const id=scope==='global'?'global':scope==='role'?role:target.trim().toLowerCase();
  const valid=['global','role'].includes(scope)||/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id);
  const row=rows.find(r=>r.config_key===feature&&r.scope_type===scope&&r.scope_id===id&&r.client_type==='all'&&r.role_key==='all');
  const version=Number(row?.version??0);
  const copies=feature==='chat_copies_enabled';
  const paused=copies?row?.enabled!==true:row?.enabled===false;
  async function apply(){
    if(pending||!valid||!window.confirm((paused?(copies?'Enable new saves for ':'Remove the pause on '):'Pause new requests for ')+
      workloads[feature as keyof typeof workloads]+' · '+scope+' '+id+' across all clients?'))return;
    setPending(true);setError('');
    try{
      await adminApi.upsertFeature(base,token,{expected_version:version,scope_type:scope,scope_id:id,
        config_key:feature,role_key:'all',client_type:'all',enabled:paused,config_value:{enabled:paused}});
      await refresh();
    }catch(e){
      setError(e instanceof AdminApiError?e.message:'Change unconfirmed. Refresh before trying again.');
    }finally{setPending(false);}
  }
  const setting=rows.find(r=>r.config_key===key&&r.scope_type==='global'&&r.scope_id==='global'&&
    r.client_type===client&&r.role_key==='all');
  async function configure(){
    const enabled=setting?.enabled!==true;
    if(pending||!window.confirm('Set '+key+' to '+String(enabled)+' for '+client+'?'))return;
    setPending(true);setError('');
    try{
      await adminApi.upsertFeature(base,token,{expected_version:Number(setting?.version??0),
        scope_type:'global',scope_id:'global',client_type:client,role_key:'all',config_key:key,
        enabled,config_value:{enabled}});
      await refresh();
    }catch(e){setError(e instanceof AdminApiError?e.message:'Change unconfirmed. Refresh before trying again.');}
    finally{setPending(false);}
  }
  return <>
    {initial&&initial.scope===scope&&initial.id===id&&<p>Reviewing the selected {initial.scope} · {initial.id}. Changes require confirmation.</p>}
    <p>Pauses apply to new requests across all clients. Removing a pause preserves other restrictions, approvals and release gates.</p>
    <fieldset className="resource-inputs" disabled={pending}>
      <legend>Admission rule</legend>
      <label>Workload<select value={feature} onChange={e=>{setFeature(e.target.value);
          if(e.target.value==='chat_copies_enabled'&&!['workspace','global'].includes(scope)){
            setScope('workspace');setTarget('');
          }}}>
        {Object.entries(workloads).map(([key,title])=><option key={key} value={key}>{title}</option>)}
      </select></label>
      <label>Scope<select value={scope} onChange={e=>{setScope(e.target.value);setTarget('');}}>
        {(copies?['global','workspace']:['global','workspace','organization','user','role']).map(name=><option key={name}>{name}</option>)}
      </select></label>
      {scope==='role'?<label>Workspace role<select value={role} onChange={e=>setRole(e.target.value)}>
        {roles.map(name=><option key={name}>{name}</option>)}
      </select></label>:scope!=='global'&&<label>Target UUID<input value={target} onChange={e=>setTarget(e.target.value)}/></label>}
      <button disabled={!valid} onClick={()=>void apply()}>{paused?(copies?'Enable saves':'Remove pause'):'Pause new requests'}</button>
    </fieldset>
    {copies&&<p>Saves require an explicit global or workspace enablement. A pause at either scope takes precedence. Reading and deletion remain available to active owners of copies.</p>}
    <p>{valid?(row?'Version '+version+(paused?' · Paused':' · No pause at this scope'):'No existing rule at this scope'):'Enter a complete target UUID.'}</p>
    <details>
      <summary>Client feature configuration</summary>
      <p>Stored flags affect only clients that consume them. Use the admission rule above for server restrictions.</p>
      <fieldset disabled={pending} className="resource-inputs">
        <label>Client<select value={client} onChange={e=>setClient(e.target.value)}>
          {['web','desktop','android','ios','admin','all'].map(c=><option key={c}>{c}</option>)}
        </select></label>
        <label>Feature key<input maxLength={128} value={key} onChange={e=>setKey(e.target.value.trim())}/></label>
        <button disabled={!key || (client==='all' && Object.hasOwn(workloads,key))}
          onClick={()=>void configure()}>{setting?.enabled===true?'Disable':'Enable'} feature</button>
      </fieldset>
    </details>
    {error&&<p role="alert">{error}</p>}
  </>;
}

type PriorState={version:number;enabled:boolean;created_at:string};

export function FeatureHistory({base,token,row,manage,refresh}:{
  base:string;token:string;row:Record<string,unknown>;manage:boolean;refresh:()=>Promise<void>;
}){
  const [versions,setVersions]=useState<PriorState[]>([]);
  const [more,setMore]=useState(true);
  const [pending,setPending]=useState(false);
  const [error,setError]=useState('');
  const version=Number(row.version);
  async function load(){
    if(pending)return;
    setPending(true);setError('');
    try{
      const result=await adminApi.featureHistory(base,token,String(row.id),versions.at(-1)?.version??version);
      setVersions(old=>old.concat(result.versions));
      setMore(result.more);
    }catch{setError('History unavailable. Try again.');}
    finally{setPending(false);}
  }
  async function restore(state:PriorState){
    const scope=[row.scope_type,row.scope_id,row.client_type,row.role_key].join(' · ');
    if(pending||!window.confirm('Restore '+row.config_key+' to '+(state.enabled?'enabled':'disabled')+
      ' from version '+state.version+' for '+scope+'? Other configuration stays unchanged.'))return;
    setError('');setPending(true);
    try{
      const result=await adminApi.upsertFeature(base,token,{
        scope_type:String(row.scope_type),scope_id:String(row.scope_id),client_type:String(row.client_type),
        role_key:String(row.role_key),config_key:String(row.config_key),config_value:{enabled:state.enabled},
        enabled:state.enabled,expected_version:version,restore_version:state.version,
      });
      if(result.feature.id!==row.id||result.feature.version!==version+1||result.feature.enabled!==state.enabled)throw Error();
      await refresh();
    }catch(e){setError(e instanceof AdminApiError?e.message:'Restore unconfirmed. Refresh before retrying.');}
    finally{setPending(false);}
  }
  if(version===1)return <>Initial version</>;
  return <details>
    <summary>Prior states</summary>
    {versions.map(state=><p key={state.version}>
      v{state.version} · {state.enabled?'Enabled':'Disabled'} · {new Date(state.created_at).toLocaleString()}
      {manage&&state.enabled!==row.enabled&&<button disabled={pending} onClick={()=>void restore(state)}>Restore state</button>}
    </p>)}
    {more&&<button disabled={pending} onClick={()=>void load()}>{versions.length?'Older states':'Load history'}</button>}
    {!more&&!versions.length&&<p>No earlier states retained.</p>}
    {pending&&<span role="status">Updating…</span>}
    {error&&<p role="alert">{error}</p>}
  </details>;
}
