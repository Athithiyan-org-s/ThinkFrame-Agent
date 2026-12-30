import {useState} from 'react';
import {adminApi, AdminApiError, type ApprovedSource, type CatalogEntry} from './api';

export function Catalog({base, token, manage}: {base: string; token: string; manage: boolean}) {
  const [models, setModels] = useState<CatalogEntry[]>([]);
  const [status, setStatus] = useState('');
  const [loading, setLoading] = useState(false);
  const [sources,setSources]=useState<Array<{source:ApprovedSource;installed:boolean}>>([]);
  async function transfer(source?:ApprovedSource,installed=false){
    const action=installed?'delete':'install';
    if(loading || !manage)return;
    if(source&&!window.confirm((installed?'Permanently delete the shared copy of ':'Download from Hugging Face and install ')+source.repository+'/'+source.filename+'?'))return;
    setLoading(true);
    setStatus(source?(installed?'Checking file before removal…':'Downloading and checking GGUF integrity…'):'Reading approved sources…');
    try{
      if(source){
        const receipt=await adminApi.transfer(base,token,source,action);
        if(receipt.action!==action||receipt.sha256!==source.sha256)throw Error();
        setModels((await adminApi.inventory(base,token)).models);
      }
      const report=await adminApi.sources(base,token);
      setSources(report.sources);
      setStatus(!report.sources.length?'No public downloads approved by the operator.':source?
        (installed?'Shared copy removed.':'Installed privately. Review the inventory before publishing.'):'Approved sources refreshed.');
    }catch(error){
      setSources([]);
      setStatus(error instanceof AdminApiError?error.message:'Transfer status unknown. Refresh sources before retrying.');
    }finally{setLoading(false);}
  }
  async function refresh(model?: CatalogEntry, publish = false) {
    if (loading) return;
    if (model && !window.confirm((publish ? 'Publish the catalog description for ' : 'Remove the catalog description for ') + model.alias + '?')) return;
    setLoading(true);
    setStatus('Reading configured model directories…');
    try {
      if (model) await adminApi.publish(base, token, model, publish);
      const report = await adminApi.inventory(base, token);
      setModels(report.models);
      setStatus(report.models.length + ' entries · ' + report.models.filter(m => m.published).length + ' published');
    } catch (error) {
      setStatus(error instanceof AdminApiError ? error.message : 'Catalog unavailable. Refresh before repeating a change.');
    } finally { setLoading(false); }
  }
  return <section className="card">
    <h2>Hugging Face and local model inventory</h2>
    <p>Publish model descriptions for authorized users. Loading weights and changing runtime assignments are separate operations.</p>
    <button disabled={loading} type="button" onClick={() => void refresh()}>Scan configured directories</button>
    {manage && <>
      <button disabled={loading} type="button" onClick={()=>void transfer()}>Approved downloads</button>
      {sources.map(({source,installed})=><details key={source.sha256}>
        <summary>{source.filename} · {(source.size_bytes/1048576).toFixed(1)} MiB · {installed?'Present':'Available'}</summary>
        <p style={{overflowWrap:'anywhere'}}>{source.repository} @ {source.revision}<br/>SHA-256 {source.sha256}</p>
        <button type="button" disabled={loading} onClick={()=>void transfer(source,installed)}>
          {installed?'Delete shared copy':'Install from Hugging Face'}
        </button>
      </details>)}
    </>}
    <p role="status">{status}</p>
    {models.length > 0 && <div className="table-wrap"><table>
      <thead><tr><th>Model</th><th>Engine</th><th>Size</th><th>Catalog</th><th>Actions</th></tr></thead>
      <tbody>{models.map(model => <tr key={model.model_id}>
        <td>{model.alias}<br/><small>{model.model_type} · {model.format}</small></td>
        <td>{model.engine}</td><td>{(model.size_bytes / 1048576).toFixed(1)} MiB</td>
        <td>{model.missing ? 'Source missing' : model.changed ? 'Source changed' : model.published ? 'Published' : 'Private'}</td>
        <td>{manage && <>
          {!model.missing && (!model.published || model.changed) && !model.adapter_type &&
            !model.capabilities.includes('vision_projector') &&
            <button type="button" disabled={loading} onClick={() => void refresh(model, true)}>Publish</button>}
          {model.published && <button type="button" disabled={loading} onClick={() => void refresh(model)}>Unpublish</button>}
        </>}</td>
      </tr>)}</tbody>
    </table></div>}
  </section>;
}
