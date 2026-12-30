import { useState, type ReactNode } from 'react';

function display(value:unknown):string {
  if(value==null) return '—';
  if(typeof value==='object') return JSON.stringify(value);
  return String(value);
}

export function Records({rows,loading,action}:{rows:Record<string,unknown>[];loading:boolean;action?:(row:Record<string,unknown>)=>ReactNode}){
  const [query,setQuery]=useState('');
  const [field,setField]=useState('');
  const [sort,setSort]=useState('');
  const [descending,setDescending]=useState(false);
  const [page,setPage]=useState(0);
  const fields=Array.from(new Set(rows.flatMap(row=>Object.keys(row))));
  const filtered=rows.filter(row=>(field?[field]:fields).some(name=>
    display(row[name]).toLowerCase().includes(query.trim().toLowerCase())));
  if(sort) filtered.sort((a,b)=>display(a[sort]).localeCompare(display(b[sort]),undefined,{numeric:true})*(descending?-1:1));
  const start=Math.min(page*20,Math.max(0,Math.floor((filtered.length-1)/20)*20));
  if(!rows.length) return <p role="status">{loading?'Loading records…':'No records returned.'}</p>;
  return <>
    <div className="record-controls">
      <input type="search" aria-label="Search records" placeholder="Search records" value={query} onChange={e=>{setQuery(e.target.value);setPage(0);}}/>
      <select aria-label="Search column" value={field} onChange={e=>{setField(e.target.value);setPage(0);}}>
        <option value="">All columns</option>{fields.map(f=><option key={f} value={f}>{f.replaceAll('_',' ')}</option>)}
      </select>
      <span role="status">{filtered.length?start+1:0}–{Math.min(start+20,filtered.length)} of {filtered.length}</span>
      <button disabled={!start} onClick={()=>setPage(start/20-1)}>Previous</button>
      <button disabled={start+20>=filtered.length} onClick={()=>setPage(start/20+1)}>Next</button>
    </div>
    {!filtered.length?<p>No matching records. Try another column or search term.</p>:
      <div className="table-wrap" tabIndex={0}><table><thead><tr>
        {action&&<th scope="col">Action</th>}
        {fields.map(f=><th key={f} scope="col" aria-sort={sort!==f?'none':descending?'descending':'ascending'}>
          <button onClick={()=>{setDescending(sort===f&&!descending);setSort(f);setPage(0);}}>{f.replaceAll('_',' ')} {sort===f?(descending?'↓':'↑'):''}</button>
        </th>)}
      </tr></thead><tbody>{filtered.slice(start,start+20).map((row,i)=><tr key={i}>
        {action&&<td>{action(row)}</td>}
        {fields.map(f=><td key={f}>{display(row[f])}</td>)}
      </tr>)}</tbody></table></div>}
  </>;
}
