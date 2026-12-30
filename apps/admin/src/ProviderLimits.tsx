import {useState} from 'react';
import {Records} from './Records';
import {adminApi,AdminApiError} from './api';

const providers=['openai','anthropic','gemini','openrouter','compatible'];
type Policy=Record<string,unknown>;

export function ProviderLimits({base,token,manage,platform}:{
  base:string;token:string;manage:boolean;platform:Policy;
}){
  const [scope,setScope]=useState('platform');
  const [target,setTarget]=useState('');
  const [row,setRow]=useState<Policy|null>(platform);
  const [pending,setPending]=useState(false);
  const [message,setMessage]=useState('');
  const id=scope==='platform'?'global':target.trim().toLowerCase();
  const valid=scope==='platform'||/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id);
  function reset(){setRow(null);setMessage('');}
  async function read(){
    if(!valid||pending)return;
    reset();setPending(true);
    try{
      const {policy}=await adminApi.providerPolicy(base,token,scope,id);
      if(Object.keys(policy).length&&(policy.scope_id!==id||policy.scope_type!==scope))throw Error();
      setRow(policy);
    }catch{setMessage('Unable to read this policy. Check the target and your access.');}
    finally{setPending(false);}
  }
  async function save(fields:FormData){
    if(!manage||!row||pending||!valid)return;
    const paid=fields.has('paid');
    const selected=providers.filter(name=>fields.has(name));
    const daily=Number(fields.get('daily')),monthly=Number(fields.get('monthly'));
    if(paid&&(!selected.length||daily<=0||monthly<=0)){
      setMessage('Select at least one provider and positive daily and monthly limits.');return;
    }
    const dailyTokens=fields.get('dailyTokens')?Number(fields.get('dailyTokens')):null;
    const monthlyTokens=fields.get('monthlyTokens')?Number(fields.get('monthlyTokens')):null;
    const summary=paid?'Allow '+selected.join(', ')+' up to $'+daily+' per day and $'+monthly+' per month. Token caps per day / month: '+
      (dailyTokens??'unset')+' / '+(monthlyTokens??'unset'):'Block paid requests';
    if(!window.confirm(summary+' for '+scope+' '+id+'?'))return;
    setPending(true);setMessage('');
    try{
      const result=await adminApi.updateProviderPolicy(base,token,{
        scope_type:scope,scope_id:id,expected_updated_at:typeof row.updated_at==='string'?row.updated_at:null,
        default_mode:paid?'hybrid':'free_local',paid_enabled:paid,explicit_consent:paid,
        allow_fallback_to_paid:false,daily_spend_limit_usd:daily,monthly_spend_limit_usd:monthly,
        daily_token_limit:dailyTokens,monthly_token_limit:monthlyTokens,
        allowed_providers:['local_llama_cpp','gemini_free',...(paid?selected:[])],
      });
      if(result.policy.scope_id!==id||result.policy.scope_type!==scope)throw Error();
      setRow(result.policy);setMessage('Policy saved.');
    }catch(error){
      setRow(null);
      setMessage(error instanceof AdminApiError?error.message:'Change unconfirmed. Read the current policy before retrying.');
    }finally{setPending(false);}
  }
  return <section className="card">
    <h2>Provider access and spending limits</h2>
    <p>Local execution remains the default. Paid requests require a personal key, explicit user consent and budget at every applicable scope.</p>
    <fieldset className="resource-inputs" disabled={pending}>
      <legend>Policy scope</legend>
      <select aria-label="Policy scope" value={scope} onChange={e=>{reset();setScope(e.target.value);setTarget('');}}>
        <option value="platform">Platform</option><option value="organization">Organization</option><option value="workspace">Workspace</option>
      </select>
      {scope!=='platform'&&<input aria-label="Scope UUID" placeholder="Scope UUID" value={target} onChange={e=>{reset();setTarget(e.target.value);}}/>}
      <button disabled={!valid} onClick={()=>void read()}>{pending?'Working…':'Read policy'}</button>
    </fieldset>
    {row&&<form key={String(row.updated_at??'new')} onSubmit={e=>{e.preventDefault();void save(new FormData(e.currentTarget));}}>
      <p>{row.updated_at?'Last updated '+new Date(String(row.updated_at)).toLocaleString():'No policy at this scope. Saving creates a new restriction.'}</p>
      <fieldset disabled={!manage||pending} className="resource-inputs">
        <legend>Paid request limits · UTC</legend>
        <p>Token caps are optional. Each request reserves the full model input and output ceilings until the provider reports usage. Blank fields remove the cap at this scope.</p>
        <label>Daily tokens<input name="dailyTokens" type="number" min={1} max={1000000000000} defaultValue={String(row.daily_token_limit??'')}/></label>
        <label>Monthly tokens<input name="monthlyTokens" type="number" min={1} max={1000000000000} defaultValue={String(row.monthly_token_limit??'')}/></label>
        <label>Daily<input name="daily" type="number" required min={0} max={100000} step="0.0001" defaultValue={String(row.daily_spend_limit_usd??0)}/></label>
        <label>Monthly<input name="monthly" type="number" required min={0} max={999999.9999} step="0.0001" defaultValue={String(row.monthly_spend_limit_usd??0)}/></label>
        <label><input type="checkbox" name="paid" defaultChecked={row.paid_enabled===true}/> Allow paid requests</label>
        {providers.map(name=><label key={name}><input name={name} type="checkbox"
          defaultChecked={Array.isArray(row.allowed_providers)&&row.allowed_providers.includes(name)}/> {name}</label>)}
        {manage&&<button>Review and save</button>}
      </fieldset>
    </form>}
    <p role="status">{message}</p>
    <ProviderRates base={base} token={token}/>
  </section>;
}

function ProviderRates({base,token}:{base:string;token:string}){
  const [report,setReport]=useState<Awaited<ReturnType<typeof adminApi.providerRates>>>();
  const [pending,setPending]=useState(false);
  const [error,setError]=useState('');
  async function load(){
    if(pending)return;
    setPending(true);setReport(undefined);setError('');
    try{setReport(await adminApi.providerRates(base,token));}
    catch{setError('Unable to read operator rates. Refresh to retry.');}
    finally{setPending(false);}
  }
  return <section>
    <h3>Model rates and token ceilings</h3>
    <p>Inspect operator-configured USD rates without contacting providers. Current rates still require every applicable policy and personal authorization.</p>
    <button disabled={pending} onClick={()=>void load()}>{pending?'Reading rates…':report?'Refresh rates':'Read rates'}</button>
    {error&&<p role="alert">{error}</p>}
    {report&&<>
      <p>Compatible destination · {report.compatible_origin??'Unavailable'}</p>
      {!report.configured?<p>No valid rate catalog. Paid dispatch is blocked.</p>:
        !report.rates.length?<p>No paid models configured.</p>:
        <Records loading={false} rows={report.rates.map(({expires_unix,...rate})=>({
          ...rate,expires:typeof expires_unix==='number'?new Date(expires_unix*1000).toLocaleString():null,
        }))}/>}
    </>}
  </section>;
}
