'use client';

import { useEffect, useRef, useState } from 'react';

type Model = {
  model_id: string; alias: string; engine: string; format: string; architecture?: string;
  context_length?: number; size_bytes: number; quantization?: string; projectors: number;
};

export default function LocalCatalog() {
  const [rows, setRows] = useState<Model[]>([]);
  const [query, setQuery] = useState('');
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const current = useRef<AbortController | null>(null);
  useEffect(() => () => current.current?.abort(), []);

  async function scan() {
    if (current.current) return;
    const controller = new AbortController();
    current.current = controller;
    setBusy(true);
    setRows([]);
    setMessage('Reading the local catalog…');
    try {
      const result = await fetch('/api/ai/local-catalog', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: '{}', cache: 'no-store', signal: controller.signal,
      });
      if (result.status === 403) return setMessage('Your account needs local catalog access.');
      if (!result.ok) throw Error();
      const items: Model[] = await result.json();
      setRows(items);
      setMessage(items.length ? items.length + ' entries found' : 'No models found in the configured directories.');
    } catch {
      if (!controller.signal.aborted) setMessage('Catalog unavailable. Try again when the local service is online.');
    } finally {
      current.current = null;
      setBusy(false);
    }
  }

  const visible = rows.filter(row => [row.alias, row.format, row.architecture, row.engine]
    .join(' ').toLowerCase().includes(query.trim().toLowerCase()));
  return <section className="dashboard-welcome" aria-label="Local model catalog" aria-busy={busy}>
    <h2>Local model files</h2>
    <p>Inspect files on the inference host. Discovery does not load weights or confirm runtime compatibility.</p>
    <button type="button" className="button-secondary" disabled={busy} onClick={() => void scan()}>
      {busy ? 'Scanning…' : 'Scan configured directories'}
    </button>
    <p role="status">{message}</p>
    {rows.length > 0 && <label>Filter models <input type="search" value={query}
      onChange={event => setQuery(event.target.value)} /></label>}
    {rows.length > 0 && !visible.length && <p>No matching models.</p>}
    {visible.map(row => <details key={row.model_id}>
      <summary>{row.alias} · {row.format} · {(row.size_bytes / 1048576).toFixed(1)} MiB</summary>
      <p>{[row.engine, row.architecture, row.quantization].filter(Boolean).join(' · ')}</p>
      {row.context_length && <p>Declared context of {row.context_length.toLocaleString()} tokens</p>}
      {row.projectors > 0 && <p>{row.projectors} potential vision projectors require runtime confirmation.</p>}
    </details>)}
  </section>;
}
