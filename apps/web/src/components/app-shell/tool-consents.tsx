'use client';

import { useEffect, useRef, useState } from 'react';
import { toolConsent, type ToolConsent, type ToolConsentCommand } from '@/lib/approvals';

export default function ToolConsents({ workspace, actor, role }: {
  workspace: string; actor: string; role: string;
}) {
  const [rows, setRows] = useState<ToolConsent[]>([]);
  const [input, setInput] = useState('');
  const [name, setName] = useState<ToolConsent['tool_name']>('json_keys');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [output, setOutput] = useState('');
  const [refreshRequired, setRefreshRequired] = useState(true);
  const active = useRef<AbortController | null>(null);
  useEffect(() => () => active.current?.abort(), []);

  async function send(command: ToolConsentCommand) {
    if (active.current) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true);
    setNotice('');
    setOutput('');
    try {
      const response = await fetch('/api/ai/approvals/tools', {
        method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(command), signal: controller.signal,
      });
      if (!response.ok) throw Error();
      const data = await response.json();
      if (command.operation === 'list_tools') {
        setRows(toolConsent.array().max(50).parse(data));
        setNotice(data.length ? 'Requests refreshed.' : 'No recent tool requests.');
        setRefreshRequired(false);
      } else {
        setRefreshRequired(true);
        if (command.operation === 'execute_tool') setOutput(JSON.stringify(data, null, 2));
        setNotice('Action recorded. Refresh to see current permissions.');
      }
    } catch {
      if (!controller.signal.aborted) {
        setRefreshRequired(true);
        setNotice('Action unconfirmed. Refresh permissions before trying again.');
      }
    } finally {
      active.current = null;
      setBusy(false);
    }
  }

  async function submit(row?: ToolConsent) {
    const bytes = new TextEncoder().encode(input);
    const tool = row?.tool_name ?? name;
    if (!bytes.length || bytes.length > (tool === 'media_info' ? 8192 : 16384))
      return setNotice('Check the input byte limit.');
    if (!crypto.subtle) return setNotice('Input verification requires a secure connection.');
    const hash = await crypto.subtle.digest('SHA-256', bytes);
    const payload_digest = Array.from(new Uint8Array(hash), n => n.toString(16).padStart(2, '0')).join('');
    const fields = { workspace_id: workspace, tool_name: tool, tool_input: input, payload_digest };
    if (row) {
      if (row.content_digest !== payload_digest) return setNotice('Enter the exact approved input.');
      if (window.confirm('Run ' + tool + ' once on the exact approved input?'))
        await send({ ...fields, operation: 'execute_tool', id: row.id });
    } else {
      await send({ ...fields, operation: 'request_tool', id: crypto.randomUUID(), title: 'Run ' + name });
    }
  }

  return <details>
    <summary>Local tool permissions</summary>
    <p>Each request expires in 15 minutes. A different owner or admin must verify the input digest.
      Keep the original input to run the tool. Only its digest is retained for review.</p>
    <fieldset disabled={busy}>
      <label>Tool<select value={name} onChange={event =>
        setName(event.target.value === 'json_keys' ? 'json_keys' : 'media_info')}>
        <option value="json_keys">List JSON keys</option>
        <option value="media_info">Inspect media header</option>
      </select></label>
      <label>{name === 'json_keys' ? 'JSON object, up to 16 KiB' : 'Hexadecimal header, up to 8192 characters'}
        <textarea value={input} maxLength={16384} onChange={event => setInput(event.target.value)} />
      </label>
      <button type="button" disabled={!input || refreshRequired} onClick={() => void submit()}>Request permission</button>
      <button type="button" onClick={() => void send({ operation: 'list_tools', workspace_id: workspace })}>Refresh permissions</button>
    </fieldset>
    <p role="status">{notice}</p>
    {output && <pre style={{ whiteSpace: 'pre-wrap' }}>{output}</pre>}
    {rows.map(row => {
      const mine = actor === row.requester_id;
      const change = (operation: 'approve_tool' | 'reject_tool' | 'revoke_tool') => {
        if (window.confirm(operation.replace('_', ' ') + ' · ' + row.tool_name + ' · ' + row.content_digest + '?'))
          void send({ operation, workspace_id: workspace, id: row.id, payload_digest: row.content_digest });
      };
      return <fieldset key={row.id} disabled={busy || refreshRequired}>
        <legend>{row.tool_name} · {row.state}</legend>
        <p>{mine ? 'Your request' : row.requester_id} · expires {new Date(row.expires_at).toLocaleString()}</p>
        <code style={{ overflowWrap: 'anywhere' }}>{row.content_digest}</code>
        {!mine && ['owner', 'admin'].includes(role) && row.state === 'pending' && <>
          <button type="button" onClick={() => change('approve_tool')}>Approve exact digest</button>
          <button type="button" onClick={() => change('reject_tool')}>Reject</button>
        </>}
        {mine && ['approved', 'pending'].includes(row.state) &&
          <button type="button" onClick={() => change('revoke_tool')}>Revoke</button>}
        {mine && row.state === 'approved' &&
          <button type="button" disabled={!input || name !== row.tool_name} onClick={() => void submit(row)}>Run once</button>}
      </fieldset>;
    })}
  </details>;
}
