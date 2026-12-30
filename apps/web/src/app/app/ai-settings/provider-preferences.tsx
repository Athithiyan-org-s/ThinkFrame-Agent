'use client';

import { useCallback, useEffect, useState } from 'react';

interface ProviderPreferencesProps {
  actorId: string;
  workspaceId: string;
}

const apiBase = '/api/ai/providers';

const paidProviders = ['openai','anthropic','gemini','openrouter','compatible'];

interface ProviderModel {
  provider_key: string;
  model_id: string;
  maximum_cost_usd?: number;
  max_output_tokens?: number;
}

interface ByokCredential {
  requires_reentry?: boolean;
  id: string;
  provider_key: string;
  label: string;
  secret_last4: string;
  is_paid: boolean;
}

interface UsageReceipt {
  workspace_id: string|null;
  request_id: string|null;
  created_at: string;
  reservation_usd: number|null;
  reservation_tokens:number|null;
  settlement_status: string;
  id: string;
  provider_key: string;
  model_id: string;
  is_paid_execution: boolean;
  input_tokens: number;
  output_tokens: number;
  estimated_cost_usd: number;
}

export default function ProviderPreferences({ actorId,workspaceId }: ProviderPreferencesProps) {
  const [defaultMode, setDefaultMode] = useState<'free_local' | 'free_cloud' | 'hybrid' | 'paid_authorized'>('free_local');
  const [paidEnabled, setPaidEnabled] = useState(false);
  const [explicitConsent, setExplicitConsent] = useState(false);
  const [dailyTokens,setDailyTokens]=useState('');
  const [monthlyTokens,setMonthlyTokens]=useState('');
  const [dailyLimit, setDailyLimit] = useState('0');
  const [monthlyLimit, setMonthlyLimit] = useState('0');
  const [destination,setDestination]=useState<{origin:string;revision:string}|null>(null);
  const [providerKey, setProviderKey] = useState('openai');
  const [label, setLabel] = useState('');
  const [apiKey, setApiKey] = useState('');
  const [credentials, setCredentials] = useState<ByokCredential[]>([]);
  useEffect(()=>{
    if (location.hash==='#receipts') document.querySelector('details#receipts')?.setAttribute('open','');
  },[]);
  const [nextReceipt,setNextReceipt]=useState<string|null>(null);
  const [pages,setPages]=useState<string[]>([]);
  const [receiptQuery,setReceiptQuery]=useState('');
  const [here,setHere]=useState(false);
  const [receipts, setReceipts] = useState<UsageReceipt[]>([]);
  const shown=receipts.filter(r=>(!here||r.workspace_id===workspaceId) &&
    [r.id,r.request_id,r.provider_key,r.model_id,r.settlement_status,r.workspace_id].join(' ')
      .toLowerCase().includes(receiptQuery.trim().toLowerCase()));
  const [models, setModels] = useState<ProviderModel[]>([]);
  const [prompt, setPrompt] = useState('');
  const [answer, setAnswer] = useState('');
  const [busy, setBusy] = useState(true);
  const [allowed,setAllowed] = useState<string[]>([]);
  const [revision,setRevision]=useState<string|null>(null);
  const [policyReady,setPolicyReady] = useState(false);
  const [status, setStatus] = useState<string | null>(null);

  const scopedFetch=useCallback((path:string,options?:RequestInit)=>{
    const headers=new Headers(options?.headers);
    headers.set('X-ThinkFrame-Actor',actorId);
    headers.set('X-ThinkFrame-Workspace',workspaceId);
    return fetch(path,{...options,headers,cache:'no-store'});
  },[actorId,workspaceId]);

  const loadState = useCallback(async () => {
    setPolicyReady(false);
    setDestination(null);
    setExplicitConsent(false);
    setModels([]);setCredentials([]);setReceipts([]);setPages([]);setNextReceipt(null);
    try {
      const [polRes, byokRes, usageRes, modelsRes] = await Promise.all([
        scopedFetch(`${apiBase}/policy`),
        scopedFetch(`${apiBase}/byok`),
        scopedFetch(`${apiBase}/usage`),
        scopedFetch(apiBase + '/models'),
      ]);
      if (modelsRes.ok) setModels((await modelsRes.json()).models ?? []);
      if (!polRes.ok || !byokRes.ok || !usageRes.ok || !modelsRes.ok)
        setStatus('Some personal provider settings are unavailable.');
      if (polRes.ok) {
        const polData = (await polRes.json()) as {
          policy?: {
            default_mode?: typeof defaultMode;
            paid_enabled?: boolean;
            updated_at?:string;
            compatible_destination?:typeof destination;
            allowed_providers?: string[];
            daily_token_limit?:number|null;monthly_token_limit?:number|null;
            daily_spend_limit_usd?: number;
            monthly_spend_limit_usd?: number;
          };
        };
        if (polData.policy) {
          if (polData.policy.default_mode) setDefaultMode(polData.policy.default_mode);
          setDestination(polData.policy.compatible_destination??null);
          setRevision(polData.policy.updated_at??null);
          setPaidEnabled(Boolean(polData.policy.paid_enabled));
          setAllowed(paidProviders.filter(provider=>polData.policy?.allowed_providers?.includes(provider)));
          setPolicyReady(true);
          setDailyTokens(String(polData.policy.daily_token_limit??''));
          setMonthlyTokens(String(polData.policy.monthly_token_limit??''));
          setDailyLimit(String(polData.policy.daily_spend_limit_usd ?? 0));
          setMonthlyLimit(String(polData.policy.monthly_spend_limit_usd ?? 0));
        }
      }
      if (byokRes.ok) {
        const byokData = (await byokRes.json()) as { credentials?: ByokCredential[] };
        setCredentials(byokData.credentials ?? []);
      }
      if (usageRes.ok) {
        const usageData = (await usageRes.json()) as { receipts?: UsageReceipt[];next?:string|null };
        setNextReceipt(usageData.next??null);
        setReceipts(usageData.receipts ?? []);
      }
    } catch {
      setStatus('Provider settings unavailable.');
    }
  }, [scopedFetch]);

  useEffect(() => {
    void loadState().finally(()=>setBusy(false));
  }, [loadState]);

  async function change(operation:()=>Promise<void>){
    if(busy)return;
    setBusy(true);
    try {await operation();}
    catch {setStatus('Change unconfirmed. Refresh settings before trying again.');}
    finally {setBusy(false);}
  }

  async function receiptPage(history:string[]){
    if(busy)return;
    setBusy(true);
    try{
      const before=history.at(-1);
      const response=before?await scopedFetch(apiBase+'/usage/page',{
        method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({before}),
      }):await scopedFetch(apiBase+'/usage');
      if(!response.ok)throw Error();
      const data=await response.json();
      if(!Array.isArray(data.receipts))throw Error();
      setReceipts(data.receipts);
      setPages(history);
      setNextReceipt(data.next??null);
      setStatus(null);
    }catch{setStatus('Could not load receipts. The previous page is still displayed.');}
    finally{setBusy(false);}
  }

  const savePolicy = async () => {
    if(!policyReady)return;
    if(![dailyTokens,monthlyTokens].every(v=>!v||(/^[1-9][0-9]{0,12}$/.test(v)&&Number(v)<=1e12))){
      setStatus('Token limits must be positive whole numbers up to one trillion or blank.');return;
    }
    if(paidEnabled && (!explicitConsent || !allowed.length ||
      ![dailyLimit,monthlyLimit].every(value=>/^\d+(?:\.\d{1,4})?$/.test(value)&&Number(value)>0))){
      setStatus('Choose paid providers, enter positive USD limits and confirm consent.');
      return;
    }
    setStatus(null);
    const res = await scopedFetch(`${apiBase}/policy`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        expected_updated_at:revision,
        default_mode: !paidEnabled && defaultMode==='paid_authorized'?'free_local':defaultMode,
        paid_enabled: paidEnabled,
        explicit_consent: explicitConsent,
        allow_fallback_to_paid: false,
        daily_token_limit:dailyTokens?Number(dailyTokens):null,
        monthly_token_limit:monthlyTokens?Number(monthlyTokens):null,
        daily_spend_limit_usd: Number(dailyLimit) || 0,
        monthly_spend_limit_usd: Number(monthlyLimit) || 0,
        allowed_providers: paidEnabled
          ? ['local_llama_cpp', 'gemini_free', ...allowed]
          : ['local_llama_cpp', 'gemini_free'],
      }),
    });
    const body = (await res.json().catch(() => ({}))) as { detail?: string };
    setStatus(res.ok ? 'Personal provider policy saved.' : (typeof body.detail==='string'?body.detail:'Provider request rejected ('+res.status+')'));
    if (res.ok || res.status===409) await loadState();
  };

  const saveByok = async () => {
    setStatus(null);
    const secret=apiKey.trim();
    setApiKey('');
    const res = await scopedFetch(`${apiBase}/byok`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        provider_key: providerKey,
        destination_revision:providerKey==="compatible"?destination?.revision:undefined,
        label: label.trim() || `${providerKey} key`,
        api_key: secret,
        is_paid: true,
      }),
    });
    const body = (await res.json().catch(() => ({}))) as { detail?: string };
    if (res.ok) {
      setApiKey('');
      setLabel('');
      setStatus('Personal BYOK key saved.');
      await loadState();
    } else {
      setStatus((typeof body.detail==='string'?body.detail:'Provider request rejected ('+res.status+')'));
    }
  };

  const revokeByok = async (id: string) => {
    setStatus(null);
    const res = await scopedFetch(`${apiBase}/byok/${encodeURIComponent(id)}`, { method: 'DELETE' });
    setStatus(res.ok ? 'BYOK key revoked.' : `Error ${res.status}`);
    if (res.ok) await loadState();
  };

  async function send(model: ProviderModel) {
    const paid = model.provider_key !== 'local_llama_cpp';
    if (busy || !prompt.trim()) return;
    if (paid && (!paidEnabled || !model.maximum_cost_usd || !window.confirm(
      'Send this message to ' + model.provider_key + ' using ' + model.model_id +
      ' with your personal key? Reserve up to $' + model.maximum_cost_usd + ' for this request.'
    ))) return;
    setBusy(true);
    setAnswer('');
    setStatus(null);
    try {
      const response = await scopedFetch(apiBase + '/chat', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ provider_key: model.provider_key, model_id: model.model_id,
          workspace_id: workspaceId, max_tokens:Math.min(256,model.max_output_tokens??256), messages: [{ role: 'user', content: prompt }],
          paid_consent: paid, request_id: crypto.randomUUID(),
          maximum_cost_usd: model.maximum_cost_usd }),
      });
      const result = await response.json();
      if (!response.ok) throw new Error();
      if(result.model_id!==model.model_id || result.provider_key!==model.provider_key ||
         !['stop','length'].includes(result.finish_reason)) throw new Error();
      setAnswer(result.content);
      if(result.finish_reason==='length') setStatus('Output limit reached. The response is incomplete.');
    } catch {
      setStatus('Response unavailable. Review receipts before sending again.');
    } finally {
      await loadState();
      setBusy(false);
    }
  }

  return (
    <section aria-label="Personal AI provider preferences" style={{ marginTop: '1.5rem', display: 'grid', gap: '0.75rem' }}>
      <h2>Personal AI Providers &amp; Optional Paid Policy</h2>
      <p>Free and local execution is enabled by default. Paid providers require explicit consent and hard USD limits.</p>
      <button type="button" disabled={busy} onClick={()=>void change(loadState)}>{busy?'Working…':'Refresh provider settings'}</button>
      <fieldset disabled={busy} style={{minWidth:0}}>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '0.5rem', alignItems: 'center' }}>
        <select aria-label="Default routing mode" value={defaultMode} onChange={(e) => setDefaultMode(e.target.value as typeof defaultMode)}>
          <option value="free_local">Free &amp; Local (Default)</option>
          <option value="free_cloud">Free Cloud</option>
          <option value="hybrid">Hybrid (Local + Authorized Cloud)</option>
          <option value="paid_authorized">Paid Authorized</option>
        </select>
        <label>
          <input type="checkbox" checked={paidEnabled} onChange={(e) => {setPaidEnabled(e.target.checked);setExplicitConsent(false);}} /> Enable Paid Providers
        </label>
        {paidEnabled && paidProviders.map(provider=><label key={provider}>
          <input type="checkbox" checked={allowed.includes(provider)} onChange={e=>{
            setAllowed(e.target.checked?[...allowed,provider]:allowed.filter(value=>value!==provider));
            setExplicitConsent(false);
          }}/>{provider}
        </label>)}
        <label>
          <input type="checkbox" disabled={!paidEnabled} checked={explicitConsent} onChange={(e) => setExplicitConsent(e.target.checked)} /> Explicit Consent
        </label>
        <label>Daily paid tokens<input inputMode="numeric" value={dailyTokens} placeholder="Optional"
          onChange={e=>{setDailyTokens(e.target.value);setExplicitConsent(false);}}/></label>
        <label>Monthly paid tokens<input inputMode="numeric" value={monthlyTokens} placeholder="Optional"
          onChange={e=>{setMonthlyTokens(e.target.value);setExplicitConsent(false);}}/></label>
        <p>Limits reset on UTC boundaries. Each paid request holds the full model token ceiling until reported. Leave blank to remove your personal token cap.</p>
        <input aria-label="Daily USD limit" value={dailyLimit} onChange={(e) => {setDailyLimit(e.target.value);setExplicitConsent(false);}} placeholder="Daily USD" />
        <input aria-label="Monthly USD limit" value={monthlyLimit} onChange={(e) => {setMonthlyLimit(e.target.value);setExplicitConsent(false);}} placeholder="Monthly USD" />
        <button type="button" disabled={!policyReady} onClick={() => void change(savePolicy)}>Save Policy</button>
      </div>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: '0.5rem', alignItems: 'center' }}>
        <select aria-label="BYOK provider" value={providerKey} onChange={(e) => {setApiKey('');setProviderKey(e.target.value);}}>
          <option value="openai">OpenAI</option>
          <option value="anthropic">Anthropic</option>
          <option value="gemini">Gemini</option>
          <option value="openrouter">OpenRouter</option>
          <option value="compatible" disabled={!destination}>Compatible · {destination?.origin??"Unavailable"}</option>
        </select>
        <input aria-label="Key label" value={label} onChange={(e) => setLabel(e.target.value)} placeholder="Key label" />
        <input autoComplete="off" maxLength={512} aria-label="API key" type="password" value={apiKey} onChange={(e) => setApiKey(e.target.value)} placeholder="sk-..." />
        <button type="button" onClick={() => void change(saveByok)} disabled={(providerKey==="compatible"&&!destination)||apiKey.trim().length<8 || apiKey.trim().length>512}>Save Personal BYOK</button>
      </div>
      {credentials.length > 0 && (
        <ul>
          {credentials.map((c) => (
            <li key={c.id}>
              {c.requires_reentry && "Re-enter key · "}{c.provider_key} · {c.label} (****{c.secret_last4}){' '}
              <button type="button" onClick={() => void change(()=>revokeByok(c.id))}>Revoke</button>
            </li>
          ))}
        </ul>
      )}
      <h3>One-message chat</h3>
      <textarea aria-label="Message" maxLength={8000} value={prompt} onChange={e => setPrompt(e.target.value)} />
      {models.map(model => (
        <button key={model.provider_key + '/' + model.model_id} type="button"
          disabled={busy || !prompt.trim() || (model.provider_key !== 'local_llama_cpp' && !paidEnabled)}
          onClick={() => void send(model)}>
          Send to {model.provider_key} · {model.model_id} {model.maximum_cost_usd ? '· up to $' + model.maximum_cost_usd : '· free'}
        </button>
      ))}
      {answer && <p style={{whiteSpace: 'pre-wrap'}}>{answer}</p>}
      <details id="receipts">
        <summary>Personal usage receipts ({receipts.length})</summary>
        <p>Filters apply to this page of up to 100 requests. Held amounts count against budgets while usage is unconfirmed.</p>
        <button type="button" disabled={!pages.length} onClick={()=>void receiptPage(pages.slice(0,-1))}>Newer</button>
        <span role="status"> Page {pages.length+1} </span>
        <button type="button" disabled={!nextReceipt} onClick={()=>nextReceipt&&void receiptPage([...pages,nextReceipt])}>Older</button>
        <label>Find a receipt <input type="search" value={receiptQuery} placeholder="Request, receipt, model or status"
          onChange={e=>setReceiptQuery(e.target.value)}/></label>
        <label><input type="checkbox" checked={here} onChange={e=>setHere(e.target.checked)}/>Current workspace only</label>
        {!shown.length&&<p>No matching receipts.</p>}
        <ul>{shown.map(r => <li key={r.id} style={{overflowWrap:'anywhere'}}>
          <strong>{r.provider_key} · {r.model_id}</strong> · {new Date(r.created_at).toLocaleString()}
          <p>{r.settlement_status} · ${r.estimated_cost_usd}
            {r.settlement_status==='reserved' ? ' held' : ' · '+r.input_tokens+' in / '+r.output_tokens+' out'}
            {r.reservation_usd!=null && r.settlement_status!=='reserved' && ' · originally reserved $'+r.reservation_usd}</p>
          {r.reservation_tokens!=null && <p>Original token reservation · {r.reservation_tokens.toLocaleString()}</p>}
          <p>Workspace {r.workspace_id===workspaceId?'· Current':r.workspace_id??'unavailable'}</p>
          {r.request_id&&<p>Request <code>{r.request_id}</code></p>}
          <p>Receipt <code>{r.id}</code></p>
        </li>)}</ul>
      </details>
      </fieldset>
      {status && <p role="status">{status}</p>}
    </section>
  );
}
