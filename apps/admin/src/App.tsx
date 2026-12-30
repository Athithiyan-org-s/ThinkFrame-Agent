import { ResourceTrend } from './ResourceTrend';
import { ProviderLimits } from './ProviderLimits';
import { FeatureHistory, WorkloadControls } from './WorkloadControls';
import { Usage } from './Usage';
import { Records } from './Records';
import { Catalog } from './Catalog';
import { Roles } from './Roles';
import { AdminSession } from './AdminSession';
import { useCallback, useEffect, useRef, useState } from 'react';
import {
  adminApi,
  AdminApiError,
  type AdminCapabilities,
  type HardwareTelemetry,
  type LocalModelInspectResponse,
  type ServiceStatus, type Cursor,
} from './api';

type TabKey =
  | 'overview'
  | 'users'
  | 'workspaces'
  | 'marketplace'
  | 'models'
  | 'hardware'
  | 'providers'
  | 'training'
  | 'objectives'
  | 'agents'
  | 'workflows'
  | 'infrastructure'
  | 'usage'
  | 'features'
  | 'security'
  | 'maintenance';

const TABS: Array<{ key: TabKey; label: string }> = [
  { key: 'overview', label: 'Overview' },
  { key: 'users', label: 'Users & Roles' },
  { key: 'marketplace', label: 'Marketplace' },
  { key: 'workspaces', label: 'Workspaces' },
  { key: 'models', label: 'Model Management' },
  { key: 'hardware', label: 'GPU & Hardware' },
  { key: 'providers', label: 'AI Providers' },
  { key: 'training', label: 'Model Training' },
  { key: 'objectives', label: 'Objectives' },
  { key:'agents', label:'Agents & Teams' },
  { key: 'workflows', label: 'Workflows' },
  { key: 'infrastructure', label: 'Infrastructure' },
  { key: 'usage', label: 'Usage & Billing' },
  { key: 'features', label: 'Feature Controls' },
  { key: 'security', label: 'Security & Audit' },
  { key: 'maintenance', label: 'Maintenance' },
];

const categories: {title:string;tabs:TabKey[]}[]=[
  {title:'Platform',tabs:['overview','users','workspaces']},
  {title:'Models & compute',tabs:['models','hardware','training','providers']},
  {title:'Operations',tabs:['objectives','agents','workflows','usage','infrastructure']},
  {title:'Governance',tabs:['marketplace','features','security','maintenance']},
];

const required: Record<TabKey, string> = {
  marketplace:'marketplace.read',overview: 'dashboard.read', users: 'users.read', workspaces: 'workspaces.read',
  agents:'agents.read', objectives: 'objectives.read', models: 'models.read', training: 'training.read',
  hardware: 'telemetry.read', infrastructure: 'telemetry.read', workflows: 'workflows.read',
  usage: 'usage.read', features: 'features.read', security: 'audit.read',
  providers: 'providers.read', maintenance: 'maintenance.manage',
};

export function App() {
  return <AdminSession>{(apiBase, token, disconnect) =>
    <Console apiBase={apiBase} token={token} disconnect={disconnect} />}
  </AdminSession>;
}

function Console({apiBase, token, disconnect}: {apiBase: string; token: string; disconnect: () => void}) {
  const [collapsed,setCollapsed] = useState(false);
  const [light,setLight] = useState(()=>localStorage.getItem('thinkframe.console.theme')==='light');
  const [search,setSearch]=useState<{query:string;history:Cursor[]}>({query:'',history:[]});
  const [nextPage,setNextPage]=useState<Cursor|null>(null);
  const [admissionTarget,setAdmissionTarget]=useState<{scope:'user'|'workspace'|'organization';id:string}>();
  const [tab, setTab] = useState<TabKey>('overview');
  useEffect(() => { document.title = "ThinkFrame Admin · " + TABS.find(item => item.key === tab)?.label; }, [tab]);
  const [loading, setLoading] = useState(false);
  const [retryRead,setRetryRead] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const [delegable,setDelegable]=useState<import('./api').DelegableRole[]>([]);
  const [caps, setCaps] = useState<AdminCapabilities | null>(null);
  const [hardware, setHardware] = useState<HardwareTelemetry | null>(null);
  const [services, setServices] = useState<ServiceStatus[]>([]);
  const [overview, setOverview] = useState<{
    counts: Record<string, number>;
    maintenance: { maintenance_mode: boolean; draining: boolean; updated_at:string };
  } | null>(null);
  const [rows, setRows] = useState<Array<Record<string, unknown>>>([]);
  const [view,setView]=useState('jobs');
  const operationViews:Record<string,string>=tab==='agents'
    ? {jobs:'Active jobs',runs:'Run history',agents:'Agent identities',teams:'Teams'}
    : {jobs:'Active jobs',runs:'Run history',schedules:'Schedules',definitions:'Definitions',executions:'Executions'};
  const [activeTraining,setActiveTraining]=useState(true);
  const [trainingEnabled,setTrainingEnabled]=useState(false);
  const [modelsScan, setModelsScan] = useState<LocalModelInspectResponse | null>(null);
  const [vramCheck, setVramCheck] = useState<LocalModelInspectResponse | null>(null);
  const [serveChat,setServeChat]=useState(false);
  const [gpuId,setGpuId]=useState('');
  const [layers,setLayers]=useState('99');
  const device=modelsScan?.devices?.find(g=>g.uuid===gpuId);
  const gpuControl=caps?.permissions.includes('models.manage')&&caps.permissions.includes('gpu.manage');
  const [context,setContext]=useState('2048');
  const [threads,setThreads]=useState('');
  const [ram,setRam]=useState('0');
  const [reserve,setReserve]=useState('0');
  const resources={gpu_uuid:gpuId||undefined,n_gpu_layers:Number(layers),context_length:Number(context),threads:threads?Number(threads):undefined,
    min_free_ram_mib:Number(ram),reserve_vram_mib:Number(reserve)};
  const [modelQuery,setModelQuery]=useState('');
  const [inferPrompt, setInferPrompt] = useState('Summarize ThinkFrame autonomous execution in one sentence.');
  const [inferOutput, setInferOutput] = useState<string | null>(null);
  const [rotatedSecret, setRotatedSecret] = useState<string | null>(null);

  useEffect(()=>{
    if(!rotatedSecret)return;
    const clear=()=>setRotatedSecret(null);
    const timeout=setTimeout(clear,60000);
    document.addEventListener('visibilitychange',clear);
    return ()=>{clearTimeout(timeout);document.removeEventListener('visibilitychange',clear);};
  },[rotatedSecret]);

  const readVersion=useRef(0);
  const activeView=useRef({tab,token});
  useEffect(()=>{activeView.current={tab,token};},[tab,token]);
  function navigate(next:TabKey, target?:typeof admissionTarget) {
    if (next===tab || loading) return;
    readVersion.current++;
    setRows([]);
    setModelsScan(null);setVramCheck(null);
    setHardware(null);setServices([]);setOverview(null);
    setRotatedSecret(null);
    setSearch({query:'',history:[]});
    setView('jobs');
    setAdmissionTarget(target);
    setTab(next);
  }
  const reviewAdmission=caps?.permissions.includes('features.read') && caps.permissions.includes('features.manage')
    ? (scope:'user'|'workspace'|'organization',id:string)=>navigate('features',{scope,id})
    : undefined;

  const loadActiveTab = useCallback(async () => {
    if(activeView.current.tab!==tab||activeView.current.token!==token)return;
    const version=++readVersion.current;
    const stale=()=>version!==readVersion.current;
    if (!token.trim()) return;
    setLoading(true);
    setError(null);
    setRetryRead(false);
    setNextPage(null);
    setDelegable([]);
    setRows([]);
    if (tab !== "overview" && tab !== "hardware" && tab !== "infrastructure") setCaps(null);

    try {
      const c = await adminApi.capabilities(apiBase, token);
      if(stale())return;
      setCaps(c);
      if(!c.permissions.includes('telemetry.read')){
        setHardware(null);
        setServices([]);
      }
      if (!c.permissions.includes(required[tab])) {
        setTab('overview');
        return;
      }

      if (tab === 'overview') {
        const [hw, svc, ov] = await Promise.all([
          c.permissions.includes("telemetry.read") ? adminApi.hardware(apiBase, token) : null,
          c.permissions.includes("telemetry.read") ? adminApi.services(apiBase, token) : null,
          adminApi.overview(apiBase, token),
        ]);
        if(stale())return;
        setHardware(hw);
        setServices(svc?.services ?? []);
        setOverview(ov);
      } else if (tab === 'users') {
        const res = await adminApi.users(apiBase, token,search);
        if(stale())return;
        setNextPage(res.next);
        setDelegable(res.delegable_roles??[]);
        setRows(res.users);
      } else if (tab==='marketplace'){
        const res=await adminApi.listings(apiBase,token,search);
        if(stale())return;
        setNextPage(res.next);
        setRows(res.listings);
      } else if (tab === 'workspaces') {
        const res = await adminApi.workspaces(apiBase, token,search);
        if(stale())return;
        setNextPage(res.next);
        setRows(res.workspaces);
      } else if (tab === 'objectives') {
        const res=await adminApi.objectives(apiBase,token,search);
        if(stale())return;
        setNextPage(res.next);
        setRows(res.objectives.map(item=>({...item,kind:'objective'})));
      } else if (tab === 'hardware') {
        const hw = await adminApi.hardware(apiBase, token);
        if(stale())return;
        setHardware(hw);
      } else if (tab === 'infrastructure') {
        const svc = await adminApi.services(apiBase, token);
        if(stale())return;
        setServices(svc?.services ?? []);
      } else if (tab === 'providers') {
        const res = await adminApi.providerPolicy(apiBase, token);
        if(stale())return;
        setRows([res.policy]);
      } else if (tab === 'training') {
        const res = await adminApi.trainingRuns(apiBase, token,search,activeTraining);
        if(stale())return;
        setNextPage(res.next);
        setTrainingEnabled(res.execution_enabled);
        setRows(res.training_runs);
      } else if (tab==='workflows'||tab==='agents') {
        const res=await adminApi.operations(apiBase,token,tab,view,search);
        if(stale())return;
        setNextPage(res.next);
        setRows(res.records);
      } else if (tab === 'models') {
        const scan = await adminApi.inspectLocalModels(apiBase, token, {
          action: 'scan',
          context_length: 2048,
        });
        if(stale())return;
        setModelsScan(scan);
        setGpuId(previous=>scan.devices?.some(d=>d.uuid===previous)?previous:scan.devices?.[0]?.uuid??'');
        setVramCheck(null);
      } else if (tab === 'usage') {
        const res = await adminApi.usage(apiBase, token);
        if(stale())return;
        setRows([...res.daily.map(item=>({...item,kind:'receipt'})),
          ...res.free_accounts.map(item=>({...item,kind:'account'})),
          ...res.provider_health.map(item=>({...item,kind:'health'}))]);
      } else if (tab === 'features') {
        const res = await adminApi.features(apiBase, token);
        if(stale())return;
        setRows(res.features);
      } else if (tab === 'security') {
        const [keys, audit] = await Promise.all([
          c.permissions.includes("api_keys.read") ? adminApi.apiKeys(apiBase, token) : { api_keys: [] },
          adminApi.auditEvents(apiBase, token,search),
        ]);
        if(stale())return;
        setNextPage(audit.next);
        setRows([...keys.api_keys, ...audit.events]);
      } else if (tab === 'maintenance') {
        const ov = await adminApi.overview(apiBase, token);
        if(stale())return;
        setOverview(ov);
      }
    } catch (err) {
      if(stale())return;
      setCaps(null);
      setHardware(null);
      setOverview(null);
      setServices([]);
      setRetryRead(err instanceof TypeError || (err instanceof DOMException && err.name==="TimeoutError") || (err instanceof AdminApiError && err.status >= 500));
      if (err instanceof AdminApiError) {
        setError(`[${err.status}] ${err.message}`);
      } else {
        setError(err instanceof Error ? err.message : 'Request failed');
      }
    } finally {
      if(!stale())setLoading(false);
    }
  }, [apiBase, tab, token, search,activeTraining,view]);

  useEffect(() => {
    void loadActiveTab();
    return ()=>{readVersion.current++;};
  }, [loadActiveTab]);

  useEffect(() => {
    // Only refresh read-only views. Never replay a failed administrative change.
    if (!['overview','hardware','infrastructure'].includes(tab) || loading || (error && !retryRead)) return;
    const refresh = () => {
      if (document.visibilityState === 'visible') void loadActiveTab();
    };
    const timer = window.setInterval(refresh, retryRead ? 5000 : 15000);
    document.addEventListener('visibilitychange',refresh);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener('visibilitychange',refresh);
    };
  }, [tab, loadActiveTab, loading, error, retryRead]);

  const isActiveJob=(r:Record<string,unknown>)=>['agent_run','team_run','workflow_run'].includes(String(r.kind));
  async function pauseSchedule(row:Record<string,unknown>){
    const reason=window.prompt('Pause schedule '+row.id+' in workspace '+row.workspace_id+
      '? Existing jobs continue. The owner can resume future runs. Enter an audit reason.')?.trim();
    if(!reason||loading)return;
    setError(null);setLoading(true);
    try{
      const receipt=await adminApi.pauseSchedule(apiBase,token,row,reason);
      if(receipt.id!==row.id || receipt.workspace_id!==row.workspace_id || receipt.state!=='paused' ||
         receipt.revision!==Number(row.revision)+1 || receipt.runs_created!==row.runs_created) throw Error();
      await loadActiveTab();
    }catch(e){setError(e instanceof AdminApiError?e.message:'Pause unconfirmed. Refresh to read current status.');}
    finally{setLoading(false);}
  }

  async function cancelJob(row:Record<string,unknown>){
    const reason=window.prompt('Request cancellation of '+row.kind+' '+row.id+' in '+row.workspace_id+
      '? This does not reverse external actions. Enter an audit reason.')?.trim();
    if(!reason||loading)return;
    setError(null);setLoading(true);
    try{
      const receipt=await adminApi.cancelJob(apiBase,token,row,reason);
      if(receipt.job_id!==row.id)throw Error();
      await loadActiveTab();
    }catch(e){setError(e instanceof AdminApiError?e.message:'Cancellation unconfirmed. Refresh to read current status.');}
    finally{setLoading(false);}
  }

  async function changeMaintenance(field:'maintenance_mode'|'draining'){
    if(!overview||loading)return;
    const state=overview.maintenance;
    const reason=window.prompt((state[field]?'End ':'Start ')+(field==='draining'?'workload draining':'maintenance')+'. Enter the audit reason.')?.trim();
    if(!reason)return;
    setLoading(true);setError(null);
    try{
      const next={...state,[field]:!state[field]};
      await adminApi.updateMaintenance(apiBase,token,next.maintenance_mode,next.draining,state.updated_at,reason);
      await loadActiveTab();
    }catch(e){
      setError(e instanceof AdminApiError?e.message:'Change unconfirmed. Refresh before retrying.');
    }finally{setLoading(false);}
  }

  async function keyChange(action:'create'|'rotate'|'revoke',row?:Record<string,unknown>){
    if(loading)return;
    const name=row?String(row.name):window.prompt('Name for the read-only administrative key')?.trim();
    if(!name||name.length>128)return;
    if(!window.confirm(action==='create'?'Issue a read-only administrative key?':
      (action==='rotate'?'Replace':'Revoke')+' '+name+' ('+row?.key_prefix+')? The old key will stop working immediately.'))return;
    setRotatedSecret(null);setError(null);setLoading(true);
    try{
      if(action==='revoke'){
        await adminApi.revokeApiKey(apiBase,token,String(row?.id));
      }else{
        const issued=await adminApi.rotateApiKey(apiBase,token,name,row?String(row.id):undefined);
        setRotatedSecret(issued.secret);
      }
      await loadActiveTab();
    }catch{setError('Key change unconfirmed. Refresh the key list before retrying.');}
    finally{setLoading(false);}
  }

  return (
    <div className="shell" data-theme={light?"light":"dark"}>
      <header className="topbar">
        <div>
          <h1><img src="/brand/thinkframe.svg" width="32" height="32" alt=""/> ThinkFrame <span>Admin</span></h1>
          <span className="subtitle">Platform controls · AAL2 verified</span>
        </div>
        <div className="authbar">
          <button aria-controls="console-nav" aria-expanded={!collapsed} onClick={()=>setCollapsed(!collapsed)}>{collapsed?'Show navigation':'Hide navigation'}</button>
          <button onClick={()=>{localStorage.setItem('thinkframe.console.theme',light?'dark':'light');setLight(!light);}}>{light?'Dark theme':'Light theme'}</button>
          <button type="button" onClick={disconnect}>Disconnect</button>
          <button type="button" onClick={() => void loadActiveTab()} disabled={loading || !token.trim()}>
            {loading ? 'Loading...' : 'Refresh'}
          </button>
        </div>
      </header>

      <div className="layout">
        <nav id="console-nav" hidden={collapsed} className="sidebar" aria-label="Admin sections">
          {categories.map(group=>{
            const items=TABS.filter(t=>group.tabs.includes(t.key)&&caps?.permissions.includes(required[t.key]));
            return items.length>0 && <section key={group.title}>
              <h2>{group.title}</h2>
              {items.map(t=>(
            <button
              key={t.key}
              aria-current={tab===t.key?"page":undefined}
              type="button"
              className={tab === t.key ? 'nav-btn active' : 'nav-btn'}
              disabled={loading}
              onClick={() => navigate(t.key)}
            >
              {t.label}
            </button>
              ))}
            </section>;
          })}
        </nav>

        <main className="content" aria-busy={loading}>
          <div className="section-title"><h2>{TABS.find(t=>t.key===tab)?.label}</h2>
            {['overview','hardware','infrastructure'].includes(tab) && !error && <span role="status">{loading?'Refreshing…':'Refreshes every 15 seconds while visible'}</span>}
          </div>
          {['users','workspaces','security','marketplace','objectives','agents','workflows','training'].includes(tab)&&<form key={tab} className="card record-controls"
            onSubmit={event=>{
              event.preventDefault();
              const query=String(new FormData(event.currentTarget).get('q')??'').trim();
              setSearch({query,history:[]});
            }}>
            {(tab==='agents'||tab==='workflows')&&<label>Records
              <select value={view} disabled={loading} onChange={event=>{
                setRows([]);setNextPage(null);setView(event.target.value);
                setSearch({...search,history:[]});
              }}>
                {Object.entries(operationViews).map(([value,label])=><option key={value} value={value}>{label}</option>)}
              </select>
            </label>}
            {tab==='training'&&<label><input type="checkbox" checked={activeTraining} disabled={loading}
              onChange={e=>{setActiveTraining(e.target.checked);setSearch({...search,history:[]})}}/>Queued and running only</label>}
            <label>{tab==='agents'||tab==='workflows'?'Record, workspace ID or metadata':tab==='training'?'Model, job, device, workspace or status':tab==='objectives'?'Objective, workspace ID or status':tab==='marketplace'?'Listing, publisher, workspace ID or status':tab==='users'?'Email, name or ID':tab==='security'?'Audit event, actor or workspace ID':'Workspace name, type or ID'}
              <input type="search" name="q" maxLength={128} autoComplete="off" defaultValue={search.query}/>
            </label>
            <button disabled={loading}>Search all</button>
            <button type="button" disabled={loading||!search.history.length}
              onClick={()=>setSearch({...search,history:search.history.slice(0,-1)})}>Newer</button>
            <span role="status">{search.query?'Matches for “'+search.query+'” · ':''}Batch {search.history.length+1}</span>
            <button type="button" disabled={loading||!nextPage}
              onClick={()=>nextPage&&setSearch({...search,history:[...search.history,nextPage]})}>Older</button>
          </form>}
          {caps && tab==='overview' && overview && <div className="metrics">
            {Object.entries(overview.counts).map(([name,count])=><article key={name}>
              <span>{name.replaceAll('_',' ')}</span><strong>{count.toLocaleString()}</strong>
              <meter aria-label={name+' relative to largest record count'} min={0} max={Math.max(1,...Object.values(overview.counts))} value={count}/>
            </article>)}
          </div>}
          {caps?.permissions.includes('telemetry.read') && hardware && ['overview','hardware'].includes(tab) &&
            <section className="card gauges"><h2>Resource utilization</h2>
              {hardware.ram.used_pct!=null ? <label>RAM · {hardware.ram.used_pct}% used<meter max={100} value={hardware.ram.used_pct}/></label>:<p>RAM telemetry unavailable</p>}
              {hardware.disk.total_gb>0 && <label>Disk · {hardware.disk.free_gb} GB free<meter max={hardware.disk.total_gb} value={hardware.disk.total_gb-hardware.disk.free_gb}/></label>}
              {!hardware.gpu.gpus.length && <p>GPU and VRAM telemetry unavailable</p>}
              {hardware.gpu.gpus.map((g,i)=><label key={i}>{g.name} · {g.vram_free_mib} MiB free
                {g.vram_total_mib>0 && <meter max={g.vram_total_mib} value={g.vram_total_mib-g.vram_free_mib}/>}</label>)}
            </section>}

          {caps?.permissions.includes('telemetry.read') && hardware && ['overview','hardware'].includes(tab) &&
            <ResourceTrend key={caps.user_id} hardware={hardware}/>}
          {error && <div role="alert" className="card error">{error}
            {retryRead && ['overview','hardware','infrastructure'].includes(tab) && <p>Waiting for the administration service. This view will reconnect automatically.</p>}
          </div>}

          {caps && tab === 'overview' && (
            <div className="grid">
              <section className="card">
                <h2>Capabilities & Roles</h2>
                <p>Roles: {caps.roles.join(', ')}</p>
                {caps.permissions.includes('telemetry.read')&&<p>CUDA devices eligible for selection · {caps.capabilities.gpu_cuda ? 'Detected' : 'Unavailable'}</p>}
                {caps.permissions.includes('models.read')&&<>
                  <p>llama.cpp server executable · {caps.capabilities.llama_cpp_server ? 'Available' : 'Unavailable'}</p>
                  <p>GGUF files in approved directories · {caps.capabilities.local_models_count??'Unavailable'}</p>
                </>}
                <p>Default inference · Free and local</p>
              </section>

              {caps.permissions.includes("telemetry.read") && hardware && (
                <section className="card">
                  <h2>Hardware Telemetry</h2>
                  <p>CPU slots · {hardware.cpu_count}</p>
                  <p>
                    RAM: {hardware.ram.available_mib ?? '?'} / {hardware.ram.total_mib ?? '?'} MiB free (
                    {hardware.ram.used_pct ?? '?'}% used)
                  </p>
                  {hardware.gpu.gpus.map((g) => (
                    <p key={g.uuid}>
                      GPU: {g.name} · {g.vram_free_mib} / {g.vram_total_mib} MiB free · {g.temperature_c==null?'Temperature unavailable':g.temperature_c+'°C'} · {g.utilization_pct==null?'Utilization unavailable':g.utilization_pct+'% utilization'}
                    </p>
                  ))}
                  <p>
                    Disk: {hardware.disk.free_gb} / {hardware.disk.total_gb} GB free
                  </p>
                </section>
              )}

              {caps.permissions.includes("telemetry.read") && <section className="card">
                <h2>Infrastructure Services</h2>
                {!services.length && <p>{loading?'Loading services…':'No service telemetry available.'}</p>}
                <ul>
                  {services.map((s) => (
                    <li key={s.name}>
                      <strong>{s.name}</strong>: {s.status}
                      {s.error ? ` (${s.error})` : ''}
                    </li>
                  ))}
                </ul>
              </section>}

            </div>
          )}

          {caps && tab === 'models' && <Catalog base={apiBase} token={token} manage={caps.permissions.includes('models.manage')} />}

          {caps && tab === 'models' && modelsScan && (
            <section className="card">
              <h2>Approved GGUF models</h2>
              <p>{device ? device.vram_free_mib+' MiB VRAM free on selected device' : modelsScan.gpu_restricted?'CUDA visibility restricts device selection. A full allowed GPU UUID is required.': 'GPU unavailable. Loading and GPU inference are disabled.'}</p>
              <p>Managed server · {modelsScan.loaded_filename ?? 'No model loaded'}</p>
              <form onSubmit={event=>event.preventDefault()}>
                <fieldset className="resource-inputs" disabled={loading} onChange={()=>setVramCheck(null)}>
                  <legend>Resource checks for the next request</legend>
                  <label>CUDA device<select value={gpuId} disabled={!modelsScan.gpu_available}
                    onChange={e=>setGpuId(e.target.value)}>
                    {!modelsScan.gpu_available&&<option value="">Unavailable</option>}
                    {modelsScan.devices?.map(g=><option key={g.uuid} value={g.uuid}>{g.name} · {g.uuid.slice(-8)}</option>)}
                  </select></label>
                  <label>GPU layers<input type="number" required min={1} max={200} value={layers} onChange={e=>setLayers(e.target.value)}/></label>
                  <label>Context tokens<input type="number" required min={512} max={8192} value={context} onChange={e=>setContext(e.target.value)}/></label>
                  <label>CPU threads<input type="number" min={1} max={Math.min(256,modelsScan.cpu_slots??256)} placeholder="Automatic" value={threads} onChange={e=>setThreads(e.target.value)}/></label>
                  <label>Minimum free RAM (MiB)<input type="number" required min={0} max={1048576} value={ram} onChange={e=>setRam(e.target.value)}/></label>
                  <label>VRAM reserve (MiB)<input type="number" required min={0} max={1048576} value={reserve} onChange={e=>setReserve(e.target.value)}/></label>
                </fieldset>
                {gpuControl && !modelsScan.loaded_filename && <label>
                  <input type="checkbox" checked={serveChat} disabled={loading} onChange={e=>setServeChat(e.target.checked)}/>
                  Serve the published text model to eligible chat users on load
                </label>}
                {modelsScan.loaded_filename&&<p>{modelsScan.chat_configured?
                  'Chat requires the original catalog publication. Republishing requires another load.':'Private load · not offered to chat users'}</p>}
                <p>Memory thresholds apply at admission. Actual allocation varies by model and context.</p>
                <div className="record-controls">
                  <input type="search" placeholder="Filter models" aria-label="Filter models" value={modelQuery} onChange={e=>setModelQuery(e.target.value)}/>
                  {gpuControl && <button type="button" disabled={loading||!modelsScan.loaded_filename}
                    onClick={async()=>{
                      if(!window.confirm('Stop the managed model server? Active requests may be interrupted.'))return;
                      setLoading(true);setError(null);
                      try{
                        const res=await adminApi.unloadLocalModel(apiBase,token);
                        setInferOutput('Unloaded '+res.filename);
                        await loadActiveTab();
                      }catch{setError('Unload unconfirmed. Refresh model status before retrying.');}
                      finally{setLoading(false);}
                    }}>Unload managed model</button>}
                </div>
                {!modelsScan.files.length && <p>No GGUF files found in approved directories.</p>}
                {gpuControl &&
                  <label>Diagnostic prompt<input value={inferPrompt} maxLength={8192} onChange={e=>setInferPrompt(e.target.value)}/></label>}
                <div className="table-wrap">
                  <table><thead><tr><th>Filename</th><th>Size (GiB)</th><th>Actions</th></tr></thead>
                  <tbody>{modelsScan.files.filter(f=>f.relative_path.toLowerCase().includes(modelQuery.trim().toLowerCase())).map(f=>
                    <tr key={f.directory+'/'+f.relative_path}><td>{f.relative_path}</td><td>{f.size_gb}</td>
                    <td>{f.is_mmproj?'Vision projector':<>
                      <button type="button" disabled={loading} onClick={async event=>{
                        if(!event.currentTarget.form?.reportValidity())return;
                        setLoading(true);setError(null);setVramCheck(null);
                        try{setVramCheck(await adminApi.inspectLocalModels(apiBase,token,{action:'check_vram',filename:f.filename,...resources}));}
                        catch{setError('Resource check unavailable. Refresh the inventory.');}
                        finally{setLoading(false);}
                      }}>Check resources</button>
                      {gpuControl && <>
                        <button type="button" disabled={loading||!device||Boolean(modelsScan.loaded_filename)}
                          onClick={async event=>{
                            if(!event.currentTarget.form?.reportValidity())return;
                            setLoading(true);setError(null);setInferOutput(null);
                            try{
                              if(serveChat&&!window.confirm('Serve '+f.filename+' to authorized chat users?'))return;
                              const res=await adminApi.loadLocalModel(apiBase,token,f.filename,{...resources,serve_chat:serveChat});
                              setServeChat(false);
                              setInferOutput('Loaded '+res.filename+' on port '+res.port);
                              await loadActiveTab();
                            }catch(e){setError(e instanceof Error?e.message:'Load unconfirmed. Refresh before retrying.');}
                            finally{setLoading(false);}
                          }}>Load GPU</button>
                        <button type="button" disabled={loading||!device||!inferPrompt.trim()}
                          onClick={async event=>{
                            if(!event.currentTarget.form?.reportValidity())return;
                            setLoading(true);setError(null);setInferOutput(null);
                            try{
                              const res=await adminApi.inferLocalModel(apiBase,token,{filename:f.filename,prompt:inferPrompt,max_tokens:48,...resources});
                              setInferOutput(res.model+' ('+res.elapsed_ms+' ms) '+res.output);
                            }catch(e){setError(e instanceof Error?e.message:'Inference failed.');}
                            finally{setLoading(false);}
                          }}>Run GPU inference</button>
                      </>}
                    </>}</td></tr>
                  )}</tbody></table>
                </div>
              </form>
              {vramCheck && <p className={vramCheck.admissible?'notice':'error'} role="status">{vramCheck.files[0]?.filename} · {vramCheck.reason}</p>}
              {inferOutput && <pre className="output">{inferOutput}</pre>}
            </section>
          )}

          {caps && tab === 'users' && (
            <Roles base={apiBase} token={token} capabilities={caps} catalog={delegable} reviewAdmission={reviewAdmission} users={rows} refresh={loadActiveTab} />
          )}

          {caps&&tab==='marketplace'&&<section className="card">
            <h2>Template distribution</h2>
            <p>Restricting a source hides it from the catalog and stops new publication, sharing, installation and upgrades across revisions. Existing private copies stay intact. Removing a restriction preserves workspace rules.</p>
            <Records key={search.query+search.history.length} rows={rows} loading={loading}
              action={caps.permissions.includes('marketplace.restrict')?row=>
                <button type="button" disabled={loading} onClick={async()=>{
                  const reason=window.prompt((row.platform_blocked?'Remove the platform restriction on ':'Restrict ')+
                    row.kind+' '+row.source_id+' in workspace '+row.workspace_id+'? Enter the audit reason.')?.trim();
                  if(!reason)return;
                  setLoading(true);setError(null);
                  try{
                    const result=await adminApi.restrictListing(apiBase,token,row,reason);
                    if(result.event_id!==row.id||result.version!==Number(row.version)+1||result.blocked!==!row.platform_blocked)throw Error();
                    await loadActiveTab();
                  }catch(e){setError(e instanceof AdminApiError?e.message:'Restriction unconfirmed. Refresh before retrying.');}
                  finally{setLoading(false);}
                }}>{row.platform_blocked?'Remove restriction':'Restrict source'}</button>:undefined}/>
          </section>}
          {caps && tab==='usage' && <Usage rows={rows} loading={loading}/>}
          {caps && tab === 'features' && (
            <section className="card">
              <h2>Workload admission</h2>
              {!loading && !error && caps.permissions.includes('features.manage') && <WorkloadControls initial={admissionTarget} base={apiBase} token={token}
                rows={rows} refresh={loadActiveTab}/>}
              <Records key={tab} rows={rows} loading={loading} action={row=>
                <FeatureHistory key={String(row.id)+'-'+row.version} row={row} base={apiBase} token={token}
                  manage={caps.permissions.includes('features.manage')} refresh={loadActiveTab}/>}/>
            </section>
          )}

          {caps && tab === 'security' && (
            <section className="card">
              <h2>API Keys & Redacted Audit Events</h2>
              {caps.permissions.includes('api_keys.rotate')&&<>
                <button disabled={loading} onClick={()=>void keyChange('create')}>Issue read-only key</button>
                {rotatedSecret&&<div className="notice">
                  <p>Copy now. This value clears after one minute or when the tab is hidden.</p>
                  <button onClick={async()=>{
                    try{await navigator.clipboard.writeText(rotatedSecret);setRotatedSecret(null);}
                    catch{setError('Clipboard unavailable. Revoke the key if you cannot store it.');}
                  }}>Copy new key</button>
                  <button onClick={()=>setRotatedSecret(null)}>Dismiss</button>
                </div>}
                {rows.filter(r=>Boolean(r.key_prefix)&&!r.revoked_at).map(r=><p key={String(r.id)}>
                  {String(r.name)} · {String(r.key_prefix)}{' '}
                  <button disabled={loading||Boolean(r.expires_at&&Date.parse(String(r.expires_at))<=Date.now())}
                    onClick={()=>void keyChange('rotate',r)}>Rotate</button>
                  <button disabled={loading} onClick={()=>void keyChange('revoke',r)}>Revoke</button>
                </p>)}
              </>}
              {caps.permissions.includes('api_keys.read')&&<>
                <h3>Key inventory</h3>
                <Records rows={rows.filter(r=>Boolean(r.key_prefix))} loading={loading}/>
              </>}
              <h3>Audit results</h3>
              <Records key={tab+view+search.history.length+search.query} rows={rows.filter(r=>!r.key_prefix)} loading={loading}/>
            </section>
          )}

          {caps && tab === 'maintenance' && overview && (
            <section className="card">
              <h2>Maintenance & Workload Draining</h2>
              <p>Maintenance Mode: {String(overview.maintenance.maintenance_mode)}</p>
              <p>Queued {overview.counts.queued} · Running {overview.counts.running} · Pending AAI {overview.counts.pending_aai}</p>
              <p>Maintenance and draining pause new durable jobs and provider chat. Accepted work can finish.</p>
              <p>Last changed {new Date(overview.maintenance.updated_at).toLocaleString()}</p>
              <button type="button" disabled={loading||!!error} onClick={()=>void changeMaintenance('draining')}>
                {overview.maintenance.draining?'End drain':'Start drain'}
              </button>
              <button type="button" disabled={loading||!!error} onClick={()=>void changeMaintenance('maintenance_mode')}>
                {overview.maintenance.maintenance_mode?'End maintenance':'Start maintenance'}
              </button>
            </section>
          )}

          {caps && tab === 'providers' && rows[0] &&
            <ProviderLimits base={apiBase} token={token} manage={caps.permissions.includes('providers.manage')} platform={rows[0]}/>}

          {caps && tab === 'hardware' && hardware && (
            <section className="card">
              <h2>GPU & Hardware Telemetry</h2>
              <p>CPU slots · {hardware.cpu_count}</p>
              <p>RAM: {hardware.ram.available_mib ?? '?'} / {hardware.ram.total_mib ?? '?'} MiB free</p>
              {hardware.gpu.gpus.map((g) => (
                <p key={g.uuid}>{g.name} · {g.vram_free_mib} / {g.vram_total_mib} MiB free · {g.temperature_c==null?'Temperature unavailable':g.temperature_c+'°C'} · {g.utilization_pct==null?'Utilization unavailable':g.utilization_pct+'% utilization'}</p>
              ))}
            </section>
          )}

          {caps && tab === 'infrastructure' && (
            <section className="card">
              <h2>Infrastructure Services</h2>
                {!services.length && <p>{loading?'Loading services…':'No service telemetry available.'}</p>}
              <ul>
                {services.map((s) => (
                  <li key={s.name}><strong>{s.name}</strong>: {s.status}{s.error ? ` (${s.error})` : ''}</li>
                ))}
              </ul>
            </section>
          )}

          {caps && tab==='training' && <section className="card">
            <h2>Shared training queue</h2>
            <p>{trainingEnabled?'Approval permits the offline worker to claim the exact request while its profile and resource limits remain valid.':'New training execution is disabled.'} Outputs require separate activation.</p>
            {caps.permissions.includes('training.manage') && rows.filter(r=>['queued','running'].includes(String(r.state))&&!r.cancel_requested_at).map(r=>{
              async function decide(action:'approve'|'cancel'){
                const message=action==='approve'?'Approve execution of':'Request cancellation of';
                const reason=window.prompt(message+' training job '+r.id+' in workspace '+r.workspace_id+
                  ' at fence '+r.fence+'? Enter the audit reason.')?.trim();
                if(!reason)return;
                setLoading(true);setError(null);
                try{
                  const result=await adminApi.trainingDecision(apiBase,token,r,action,reason);
                  if(result.job_id!==r.id||result.action!==action)throw Error();
                  await loadActiveTab();
                }catch(e){setError(e instanceof AdminApiError?e.message:'Decision unconfirmed. Refresh before retrying.');}
                finally{setLoading(false);}
              }
              return <details key={String(r.id)}>
                <summary>{String(r.model_id??'Training request')} · {String(r.state)} · {String(r.id)}</summary>
                <p>Workspace {String(r.workspace_id)} · {String(r.device)} · Attempt {String(r.attempt)} · Fence {String(r.fence)}</p>
                {r.mode ? <p>{String(r.mode)} · Up to {String(r.max_steps)} steps in {String(r.max_seconds)} seconds
                  · {String(r.memory_mib)} MiB memory · {String(r.storage_bytes)} bytes storage</p>:<p>Training profile unavailable</p>}
                <p>Deadline {String(r.deadline)} · Profile {String(r.profile_sha256)}</p>
                <p>Decision {String(r.decision_digest)}</p>
                {r.approved_at && r.reviewer_active ? <p>{r.approved?'Approved':'Approval currently inactive'}</p>:
                  <button disabled={loading||!trainingEnabled||!r.reviewable} onClick={()=>void decide('approve')}>{r.approved_at?'Renew approval':'Approve execution'}</button>}
                <button disabled={loading} onClick={()=>void decide('cancel')}>Request cancellation</button>
              </details>;
            })}
          </section>}

          {caps && tab==='training' && <section className="card">
            <h2>Training records</h2>
            <Records key={search.history.length+search.query+activeTraining} rows={rows} loading={loading}/>
          </section>}
          {caps && (tab==='workflows'||tab==='agents') && view==='jobs' &&
            <section className="card">
              <h2>{tab==='workflows'?'Active workflow jobs':'Active agent and team jobs'}</h2>
              <p>Newest active jobs first. Running workers acknowledge cancellation at safe checkpoints.</p>
              <Records key={tab+'-jobs'+search.history.length+search.query} rows={rows.filter(isActiveJob)} loading={loading}
                action={caps.permissions.includes(tab==='workflows'?'workflows.manage':'agents.cancel')?
                  row=>row.cancel_requested_at?'Cancellation requested':<button disabled={loading}
                    type="button" onClick={()=>void cancelJob(row)}>Request cancellation</button>:undefined}/>
            </section>}

          {caps && tab==='objectives' && <section className="card">
            <h2>Objective activity</h2>
            <p>Stopping an intake also requests cancellation of linked execution and local model work. Running workers keep their leases until reconciliation.</p>
            <Records key={search.history.length+search.query} rows={rows.filter(r=>r.kind==='objective')} loading={loading}
              action={caps.permissions.includes('objectives.cancel')?row=>
                row.status!=='erased'&&(row.status==='active'||Number(row.active_requests)>0||['queued','running'].includes(String(row.local_run)))?
                  <button type="button" disabled={loading} onClick={async()=>{
                    const reason=window.prompt('Stop objective '+row.id+' revision '+row.version+' in workspace '+row.workspace_id+
                      '? Enter an audit reason. Completed actions cannot be reversed.')?.trim();
                    if(!reason)return;
                    setLoading(true);
                    try{
                      const result=await adminApi.cancelObjective(apiBase,token,String(row.id),row,reason);
                      if(result.objective_id!==row.id)throw Error();
                      await loadActiveTab();
                    }catch(e){setError(e instanceof AdminApiError?e.message:'Cancellation unconfirmed. Refresh before retrying.');}
                    finally{setLoading(false);}
                  }}>Request cancellation</button>:'—':undefined}/>
          </section>}

          {caps && tab!=='objectives' && (!['agents','workflows'].includes(tab)||view!=='jobs') && !['training','marketplace','usage', 'overview', 'models', 'security', 'maintenance', 'users', 'features', 'providers', 'hardware', 'infrastructure'].includes(tab) && (
            <section className="card">
              <h2>{tab==='workflows'||tab==='agents'?operationViews[view]:TABS.find((t) => t.key === tab)?.label}</h2>
              <Records key={tab+view+search.history.length+search.query} rows={rows.filter(r=>!isActiveJob(r)&&r.kind!=='objective')} loading={loading}
                action={tab==='workflows' && view==='schedules' && caps.permissions.includes('workflows.manage')
                  ? row=>row.state==='active' && Date.parse(String(row.expires_at))>Date.now()
                    ? <button type="button" disabled={loading} onClick={()=>void pauseSchedule(row)}>Pause future runs</button>
                    : '—'
                  : tab==='workspaces' && reviewAdmission ? row=><>
                  <button disabled={loading} onClick={()=>reviewAdmission('workspace',String(row.id))}>Workspace workload rules</button>
                  {typeof row.organization_id==='string' && <button disabled={loading}
                    onClick={()=>reviewAdmission('organization',String(row.organization_id))}>Organization workload rules</button>}
                </>:undefined}/>
            </section>
          )}
        </main>
      </div>
    </div>
  );
}
