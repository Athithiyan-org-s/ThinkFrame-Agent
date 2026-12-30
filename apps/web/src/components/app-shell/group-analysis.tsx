import { useEffect, useRef, useState } from 'react';
import { groupedTable } from '@/lib/local-ai';

type Table = ReturnType<typeof groupedTable.parse>;
type Props = {workspace:string; csv:string; columns:{name:string; numeric:number}[]; rows:number};

export function GroupAnalysis({workspace,csv,columns,rows}:Props) {
  const [by,setBy] = useState(columns[0]!.name);
  const [measure,setMeasure] = useState((columns.find(c=>c.numeric && c.name!==by) ?? columns[0]!).name);
  const [table,setTable] = useState<Table>();
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState('');
  const [sort,setSort] = useState('label');
  const active = useRef<AbortController|null>(null);
  useEffect(()=>()=>active.current?.abort(),[]);
  async function compute() {
    if (active.current) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true);
    setTable(undefined);
    setError('');
    try {
      const response = await fetch('/api/ai/library',{
        method:'POST',cache:'no-store',redirect:'error',
        headers:{'Content-Type':'application/json'},
        signal:AbortSignal.any([controller.signal,AbortSignal.timeout(16000)]),
        body:JSON.stringify({workspace_id:workspace,operation:'group_csv',csv,group_by:by,measure}),
      });
      if (!response.ok) throw Error();
      const result = groupedTable.parse(await response.json());
      if (result.rows!==rows || result.group_by!==by || result.measure!==measure) throw Error();
      if (!controller.signal.aborted) setTable(result);
    } catch {
      if (!controller.signal.aborted) setError('Could not group this table. Check workspace access and refresh the profile.');
    } finally {
      active.current=null;
      setBusy(false);
    }
  }
  const choices = columns.map(({name})=><option key={name}>{name}</option>);
  const groups = table?.groups.slice().sort((a,b)=>sort==='label' ? a.label.localeCompare(b.label)
    : sort==='count' ? b.numeric-a.numeric : Number(b.mean??-Infinity)-Number(a.mean??-Infinity));
  return <section>
    <h3>Compare groups</h3>
    <p>Calculated from this table without sending rows to a model. Only numeric values contribute to statistics.</p>
    <label>Group by <select disabled={busy} value={by} onChange={e=>{setBy(e.target.value);setTable(undefined)}}>{choices}</select></label>
    <label>Measure <select disabled={busy} value={measure} onChange={e=>{setMeasure(e.target.value);setTable(undefined)}}>{choices}</select></label>
    {busy ? <button type="button" onClick={()=>active.current?.abort()}>Cancel calculation</button>
      : <button type="button" onClick={()=>void compute()}>Calculate groups</button>}
    {error && <p role="alert">{error}</p>}
    {groups && <>
      <label>Order by <select value={sort} onChange={e=>setSort(e.target.value)}>
        <option value="label">Group name</option><option value="count">Most numeric values</option><option value="mean">Highest mean</option>
      </select></label>
      <div style={{overflowX:'auto'}}><table>
        <caption>{measure} by {by} · {groups.length} groups</caption>
        <thead><tr>{[by,'Numeric','Missing','Other','Sum','Mean','Median','Min','Max'].map((s,i)=><th key={i}>{s}</th>)}</tr></thead>
        <tbody>{groups.map(g=><tr key={g.label}>
          <th scope="row">{g.label || <em>Missing</em>}</th>
          <td>{g.numeric} <meter aria-label="Numeric share of all rows" value={g.numeric} max={rows}/></td>
          {[g.missing,g.other,g.total,g.mean,g.median,g.minimum,g.maximum].map((v,i)=><td key={i}>{v??'—'}</td>)}
        </tr>)}</tbody>
      </table></div>
    </>}
  </section>;
}
