import {useState} from 'react';
import {adminApi, AdminApiError, type CatalogEntry} from './api';

export function Catalog({base, token, manage}: {base: string; token: string; manage: boolean}) {
  const [models, setModels] = useState<CatalogEntry[]>([]);
  const [status, setStatus] = useState('');
  const [loading, setLoading] = useState(false);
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
