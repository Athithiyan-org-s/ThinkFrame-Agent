import { useState } from 'react';
import {
  toolHistory,
  type AnswerTool,
  type ToolAgent,
  type DirectResult,
} from '@/lib/local-ai';

export function AnswerGrant({
  workspaceId,
  agent,
  setAgent,
  tool,
  setTool,
  busy,
}: {
  workspaceId: string;
  agent: ToolAgent;
  setAgent: (agent: ToolAgent) => void;
  tool: AnswerTool | '';
  setTool: (tool: AnswerTool | '') => void;
  busy: boolean;
}) {
  const [rows, setRows] = useState<ReturnType<typeof toolHistory.parse>>([]);
  const [status, setStatus] = useState('');
  async function load() {
    setRows([]);
    setStatus('Loading…');
    try {
      const response = await fetch('/api/ai/local', {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        signal: AbortSignal.timeout(15000),
        body: JSON.stringify({
          operation: 'tool_history',
          workspace_id: workspaceId,
        }),
      });
      if (!response.ok) throw Error();
      const records = toolHistory.parse((await response.json()).data);
      setRows(records);
      setStatus(records.length ? '' : 'No recorded requests.');
    } catch {
      setStatus('Tool history unavailable.');
    }
  }
  return (
    <fieldset disabled={busy}>
      <legend>One-time sandbox access</legend>
      <label>
        Recipient
        <select
          value={agent}
          onChange={(e) => {
            setAgent(e.target.value as ToolAgent);
            setTool('');
          }}
        >
          <option value="answer">Answer agent</option>
          <option value="analyze">First analyst</option>
          <option value="outline">First outliner</option>
          <option value="compose">First writer</option>
          <option value="critique">First critic</option>
        </select>
      </label>
      <label>
        Inspect this prompt once
        <select
          value={tool}
          onChange={(event) => setTool(event.target.value as AnswerTool | '')}
        >
          <option value="">No tool access</option>
          <option value="text_stats">Count words, lines and characters</option>
          <option value="line_diff">Compare two versions by line</option>
          <option value="sha256">Compute SHA-256</option>
        </select>
      </label>
      {tool === 'line_diff' && (
        <p>
          Paste both versions into the prompt, separated by a line containing{' '}
          <code>--- revised ---</code>. Up to 512 lines each. The tool counts
          retained, removed and added lines.
        </p>
      )}
      <p>
        Unused permissions expire with the request. A specialist can include
        findings in its reply.
      </p>
      <details>
        <summary>Personal tool journal</summary>
        <button type="button" onClick={() => void load()}>
          Load latest requests
        </button>
        <p role="status">{status}</p>
        <ul>
          {rows
            .filter((row) => row.workspace_id === workspaceId)
            .map((row) => (
              <li key={row.id}>
                {new Date(row.created_at).toLocaleString()} · {row.agent} ·{' '}
                {row.tool} · {row.state}
              </li>
            ))}
        </ul>
      </details>
    </fieldset>
  );
}

export function ToolReceipt({ result }: { result: DirectResult }) {
  const activity = result.tool_activity;
  if (!activity) return null;
  return (
    <details>
      <summary>
        {activity.agent} · {activity.tool}
      </summary>
      <p>Invocation {activity.invocation_id}</p>
      <pre>{JSON.stringify(activity.data, null, 2)}</pre>
    </details>
  );
}
