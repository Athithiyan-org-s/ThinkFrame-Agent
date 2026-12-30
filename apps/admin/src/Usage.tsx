import {useState} from 'react';
import {Records} from './Records';

type Row=Record<string,unknown>;
const amount=(rows:Row[],field:string)=>{
  const known=rows.filter(row=>row[field]!=null);
  return known.length?known.reduce((total,row)=>total+Number(row[field]),0):null;
};
const usd=(value:number|null)=>value==null?'—':new Intl.NumberFormat('en-US',{
  style:'currency',currency:'USD',maximumFractionDigits:6,
}).format(value);

export function Usage({rows,loading}:{rows:Row[];loading:boolean}){
  const [provider,setProvider]=useState('');
  const [measure,setMeasure]=useState('receipts');
  const section=(kind:string)=>rows.filter(row=>row.kind===kind).map(({kind:_,...row})=>row);
  const daily=section('receipt');
  const selection=daily.filter(r=>!provider||r.provider_key===provider);
  const days=Array.from(new Set(selection.map(r=>String(r.day)))).sort();
  const series=days.map(day=>({day,value:amount(selection.filter(r=>r.day===day),measure)}));
  const peak=Math.max(1,...series.map(item=>item.value??0));
  return <>
    <section className="card">
      <h2>Provider usage · last 30 UTC days</h2>
      <p>Recorded requests only. Unresolved reservations are separate from estimated charges. Missing token counts are excluded.</p>
      <div className="record-controls">
        <label>Provider <select value={provider} onChange={e=>setProvider(e.target.value)}>
          <option value="">All providers</option>
          {Array.from(new Set(daily.map(row=>String(row.provider_key)))).map(id=><option key={id}>{id}</option>)}
        </select></label>
        <label>Chart <select value={measure} onChange={e=>setMeasure(e.target.value)}>
          <option value="receipts">Receipts</option><option value="input_tokens">Reported input tokens</option>
          <option value="output_tokens">Reported output tokens</option>
        </select></label>
      </div>
      {!!days.length&&<>
        <div className="metrics">
          <article><span>Receipts</span><strong>{amount(selection,'receipts')?.toLocaleString()}</strong></article>
          <article><span>Estimated charges</span><strong>{usd(amount(selection,'estimated_usd'))}</strong></article>
          <article><span>Unresolved reservations</span><strong>{usd(amount(selection,'unresolved_usd'))}</strong></article>
        </div>
        <div className="usage-bars">
          {series.map(({day,value})=><div key={day}>
            <time dateTime={day}>{day}</time>
            {value===null?<span>Unavailable</span>:<progress aria-label={day+' '+measure} value={value} max={peak}/>}
            <strong>{value?.toLocaleString()}</strong>
          </div>)}
        </div>
      </>}
      <Records key={provider} rows={selection} loading={loading}/>
    </section>
    <section className="card"><h2>Free provider accounts</h2><Records rows={section('account')} loading={loading}/></section>
    <section className="card"><h2>Provider health</h2><Records rows={section('health')} loading={loading}/></section>
  </>;
}
