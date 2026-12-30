import {useEffect,useState} from 'react';
import type {HardwareTelemetry} from './api';

const windowMs=5*60*1000;
type Sample=Pick<HardwareTelemetry,'sampled_at'|'cpu'|'ram'|'gpu'>;

export function ResourceTrend({hardware}:{hardware:HardwareTelemetry}){
  const [samples,setSamples]=useState<Sample[]>([]);
  useEffect(()=>{
    const now=hardware.sampled_at;
    if(!Number.isFinite(now))return;
    setSamples(previous=>[
      ...previous.filter(s=>s.sampled_at<now&&s.sampled_at>=now-windowMs).slice(-99),hardware
    ]);
  },[hardware]);
  const end=hardware.sampled_at;
  function chart(name:string,read:(s:Sample)=>number|null|undefined){
    const current=read(hardware);
    const points=samples.flatMap(s=>{
      const value=read(s);
      if(value==null||!Number.isFinite(value)||value<0||value>100||s.sampled_at>end)return [];
      return [{time:s.sampled_at,value,x:300-300*(end-s.sampled_at)/windowMs,y:100-value}];
    });
    const path=points.map((p,i)=>
      (i&&p.time-points[i-1].time<28000?'L':'M')+p.x+' '+p.y).join(' ');
    return <article key={name}>
      <h3>{name}</h3>
      <strong>{current==null?'Unavailable':current+'%'}</strong>
      {points.length>0&&<svg viewBox="-3 -3 306 106" role="img"
        aria-label={name+' over five minutes. '+points.length+' samples. Peak '+Math.max(...points.map(p=>p.value))+'%.'}>
        {[0,50,100].map(y=><line key={y} x1={0} y1={y} x2={300} y2={y} stroke="currentColor" opacity=".15"/>)}
        <path d={path} stroke="currentColor" strokeWidth="2" fill="none"/>
        {points.map(p=><circle key={p.time} cx={p.x} cy={p.y} r="2.5" fill="currentColor">
          <title>{new Date(p.time).toLocaleTimeString()} · {p.value}%</title>
        </circle>)}
      </svg>}
    </article>;
  }
  if(!Number.isFinite(end))return null;
  return <section className="card">
    <h2>Recent utilization</h2>
    <p>Last five minutes · 0–100% · Last reading {new Date(end).toLocaleTimeString()}</p>
    <div className="resource-trend">
      {chart(hardware.cpu.scope==='cgroup'?'CPU allocation':'Host CPU',sample=>
        sample.cpu.scope===hardware.cpu.scope?sample.cpu.used_pct:null)}
      {chart('RAM',sample=>sample.ram.used_pct)}
      {hardware.gpu.gpus.map((gpu,index)=>chart('GPU '+(index+1)+' · '+gpu.name,
        sample=>sample.gpu.gpus.find(g=>g.uuid===gpu.uuid)?.utilization_pct))}
    </div>
  </section>;
}
