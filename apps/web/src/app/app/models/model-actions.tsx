'use client';

import Link from 'next/link';
import {useEffect,useState} from 'react';
import {discoverModels,key,type Model} from '@/lib/chat-models';

export default function ModelActions({stream,actor,workspace}:{stream:boolean;actor:string;workspace:string}) {
  const [models,setModels]=useState<Model[]>([]);
  const [chosen,setChosen]=useState<string[]>([]);
  const [revision,setRevision]=useState(0);
  const [status,setStatus]=useState('Discovering chat models…');
  useEffect(()=>{
    const controller=new AbortController();
    setModels([]);
    setStatus('Discovering chat models…');
    discoverModels(controller.signal,{actor,workspace},stream).then(({models:options,warning})=>{
      if(controller.signal.aborted)return;
      setChosen(previous=>previous.filter(id=>options.some(model=>key(model)===id)));
      setModels(options);
      setStatus([warning,options.length?'Choose one model for chat or two for comparison.':'No chat models returned. Review your personal provider settings.'].filter(Boolean).join(' '));
    }).catch(()=>{
      if(controller.signal.aborted)return;
      setChosen([]);
      setStatus('Provider discovery unavailable. Refresh to retry.');
    });
    return ()=>controller.abort();
  },[stream,revision,actor,workspace]);
  const params=new URLSearchParams();
  for(const id of chosen)params.append('model',id);
  return <section className="dashboard-welcome">
    <h2>Choose chat models</h2>
    <p role="status">{status}</p>
    {models.map(model=>{
      const id=key(model);
      const checked=chosen.includes(id);
      return <label key={id} style={{display:'block',overflowWrap:'anywhere'}}>
        <input type="checkbox" checked={checked} disabled={!checked&&chosen.length>=2}
          onChange={()=>setChosen(previous=>checked?previous.filter(v=>v!==id):[...previous,id])}/>
        {' '}{model.display_name||id}{model.vision?' · Vision':''}{model.knowledge?' · Private context':''} · {model.maximum_cost_usd===undefined?'Local':'Paid · up to $'+model.maximum_cost_usd+' per request · confirmation required'}
      </label>;
    })}
    <nav className="dashboard-actions" aria-label="Model actions">
      {models.length>0&&chosen.length>0&&<Link className="button-primary" href={'/app/'+(chosen.length===2?'compare':'chat')+'#'+params.toString()}>
        {chosen.length===2?'Compare selected models':'Chat with selected model'}
      </Link>}
      <button className="button-secondary" onClick={()=>setRevision(v=>v+1)}>Refresh models</button>
      <Link className="button-secondary" href="/app/chat">Chat</Link>
      <Link className="button-secondary" href="/app/compare">Compare</Link>
      <Link className="button-secondary" href="/app/ai-settings">Personal providers</Link>
    </nav>
  </section>;
}
