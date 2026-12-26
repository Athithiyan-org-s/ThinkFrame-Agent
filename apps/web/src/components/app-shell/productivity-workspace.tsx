'use client';

import ObjectiveIntakePanel from './objective-intake-panel';
import ResearcherPanel from './researcher';
import ProjectLibrary from './project-library';
import type { ToolAgent, AnswerTool } from '@/lib/local-ai';
import { AnswerGrant, ToolReceipt } from './answer-tool';
import { useEffect, useRef, useState } from 'react';
import { directResult, type DirectResult } from '@/lib/local-ai';

type Task = 'research' | 'coding' | 'documents' | 'data' | 'creative';
const titles: Record<Task, string> = {
  research: 'Research',
  coding: 'Coding',
  documents: 'Documents',
  data: 'Data analysis',
  creative: 'Creative',
};
const descriptions: Record<Task, string> = {
  creative:
    'Develop text concepts, scripts, copy and storyboards from a brief.',
  research:
    'Synthesize supplied notes and optional visible knowledge. No live web browsing.',
  coding: 'Explain or draft code without running it or accessing a repository.',
  documents:
    'Draft, revise or summarize text. No automatic publishing or file modification.',
  data: 'Profile a bounded CSV table deterministically and ask the local model to interpret the summary.',
};

export default function ProductivityWorkspace({
  workspaceId,
  task,
  semantic,
  orcid,
}: {
  orcid?: boolean;
  workspaceId: string;
  task: Task;
  semantic: boolean;
}) {
  const [agent, setAgent] = useState<ToolAgent>('answer');
  const [tool, setTool] = useState<AnswerTool | ''>('');
  const [registry, setRegistry] = useState('Crossref');
  const [doi, setDoi] = useState('');
  const [prompt, setPrompt] = useState('');
  const [artifact, setArtifact] = useState('');
  const [csv, setCsv] = useState('');
  const [docs, setDocs] = useState(false);
  const [memories, setMemories] = useState(false);
  const [result, setResult] = useState<DirectResult | null>(null);
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const abort = useRef<AbortController | null>(null);
  useEffect(() => () => abort.current?.abort(), []);
  async function submit() {
    if (abort.current) return;
    if (
      !prompt.trim() ||
      new TextEncoder().encode(prompt).length > 4000 ||
      (task === 'data' &&
        (!csv.trim() || new TextEncoder().encode(csv).length > 16384))
    ) {
      setNotice('Check the task and data byte limits.');
      return;
    }
    const lookup = task === 'research' && doi.trim();
    if (lookup) {
      if (tool || docs || memories || !['answer', 'analyze'].includes(agent)) {
        setNotice(
          'Choose Answer or Analyst and clear sandbox and saved context selections before requesting a citation.',
        );
        return;
      }
      if (
        !confirm(
          'Authorize one public bibliographic lookup of ' +
            lookup +
            ' by the first ' +
            agent +
            ' role? Only this DOI goes to ' +
            registry +
            '. Local collaborators may see its findings.',
        )
      )
        return;
    }
    const controller = new AbortController();
    abort.current = controller;
    setDoi('');
    setTool('');
    setBusy(true);
    setNotice('');
    setResult(null);
    try {
      const response = await fetch('/api/ai/local', {
        method: 'POST',
        cache: 'no-store',
        headers: { 'Content-Type': 'application/json' },
        signal: controller.signal,
        body: JSON.stringify({
          operation: 'direct',
          workspace_id: workspaceId,
          mode: 'chat',
          task,
          prompt,
          ...(lookup
            ? {
                grant: {
                  agent,
                  tool:
                    registry === 'DataCite'
                      ? 'datacite_record'
                      : 'crossref_work',
                  doi: lookup,
                  consent: true,
                },
              }
            : tool
              ? { grant: { agent, tool } }
              : {}),
          max_output: 512,
          use_documents: task !== 'data' && docs,
          use_memories: task !== 'data' && memories,
          ...(task === 'data' ? { data_csv: csv } : {}),
        }),
      });
      if (!response.ok) throw Error();
      const parsed = directResult.parse((await response.json()).data);
      if (!controller.signal.aborted) {
        setResult(parsed);
        setArtifact(parsed.result.text);
        if (lookup && !parsed.tool_activity)
          setNotice(
            'The selected specialist was not needed. No citation was retrieved.',
          );
      }
    } catch {
      if (!controller.signal.aborted)
        setNotice(
          'Local task unavailable or not confirmed. No automatic retry or hosted fallback.',
        );
    } finally {
      if (abort.current === controller) {
        abort.current = null;
        setBusy(false);
      }
    }
  }
  return (
    <section aria-label={titles[task]}>
      <h2>{titles[task]}</h2>
      <ObjectiveIntakePanel key={workspaceId + ('productivity')} workspace={workspaceId}
        origin={'productivity'} draft={prompt} />
      <p>{descriptions[task]}</p>
      <p>
        This request uses only the explicitly configured local model. Inputs and
        outputs are not saved as chat history.
      </p>
      <p role="status">{notice}</p>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label>
          Task or question
          <textarea
            required
            maxLength={4000}
            value={prompt}
            disabled={busy}
            onChange={(e) => setPrompt(e.target.value)}
          />
        </label>
        {task === 'data' ? (
          <label>
            CSV with headers (up to 250 rows, 12 columns and 16 KiB)
            <textarea
              required
              maxLength={16384}
              value={csv}
              disabled={busy}
              onChange={(e) => setCsv(e.target.value)}
            />
          </label>
        ) : (
          semantic && (
            <fieldset disabled={busy}>
              <legend>Optional local context</legend>
              <label>
                <input
                  type="checkbox"
                  checked={docs}
                  onChange={(e) => setDocs(e.target.checked)}
                />{' '}
                Retrieve visible documents
              </label>
              <label>
                <input
                  type="checkbox"
                  checked={memories}
                  onChange={(e) => setMemories(e.target.checked)}
                />{' '}
                Use visible saved memories
              </label>
            </fieldset>
          )
        )}
        {task === 'research' && (
          <fieldset disabled={busy}>
            <legend>Optional public citation</legend>
            {orcid && (
              <ResearcherPanel workspaceId={workspaceId} select={setDoi} />
            )}
            <label>
              Metadata provider
              <select
                value={registry}
                onChange={(event) => setRegistry(event.target.value)}
              >
                <option>Crossref</option>
                <option>DataCite</option>
              </select>
            </label>
            <label>
              Public DOI
              <input
                type="text"
                value={doi}
                maxLength={173}
                placeholder="10.1234/example"
                onChange={(e) => setDoi(e.target.value)}
              />
            </label>
            <p>
              Requires operator activation. Use a public DOI only. Choose Answer
              or Analyst below, leave sandbox access off and clear private
              context. Each provider returns bibliographic metadata only.
              Unavailable records do not trigger another provider.
            </p>
          </fieldset>
        )}
        <AnswerGrant
          workspaceId={workspaceId}
          agent={agent}
          setAgent={setAgent}
          tool={tool}
          setTool={setTool}
          busy={busy}
        />
        <button
          className="button-primary"
          disabled={busy || !prompt.trim() || (task === 'data' && !csv.trim())}
        >
          {busy ? 'Running…' : 'Run local task'}
        </button>
        {busy && (
          <button
            type="button"
            onClick={() => {
              abort.current?.abort();
              setNotice(
                'Cancelled waiting for the result. A running model kernel may finish locally.',
              );
            }}
          >
            Cancel waiting
          </button>
        )}
      </form>
      <label>
        Editable artifact
        <textarea
          value={artifact}
          maxLength={12000}
          disabled={busy}
          onChange={(event) => setArtifact(event.target.value)}
        />
      </label>
      <ProjectLibrary
        workspaceId={workspaceId}
        kind="artifact"
        disabled={busy}
        read={() => ({ studio: task, text: artifact })}
        open={(value) => {
          if ('text' in value) {
            setArtifact(value.text);
            setResult(null);
          }
        }}
      />
      <button
        type="button"
        disabled={
          busy || !artifact || new TextEncoder().encode(artifact).length > 4000
        }
        onClick={() => setPrompt(artifact)}
      >
        Use artifact as task
      </button>
      {result && (
        <>
          <ToolReceipt result={result} />
          {result.data_profile && (
            <section>
              <h3>Computed CSV profile</h3>
              <p>
                {result.data_profile.rows} rows ·{' '}
                {result.data_profile.columns.length} columns. Numeric-only
                summaries, excluding missing and other cells.
              </p>
              <table>
                <thead>
                  <tr>
                    {[
                      'Column',
                      'Missing',
                      'Numeric',
                      'Other',
                      'Min',
                      'Max',
                      'Mean',
                    ].map((s) => (
                      <th key={s} scope="col">
                        {s}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {result.data_profile.columns.map((c) => (
                    <tr key={c.name}>
                      <th scope="row">{c.name}</th>
                      <td>{c.missing}</td>
                      <td>{c.numeric}</td>
                      <td>{c.other}</td>
                      <td>{c.minimum ?? '—'}</td>
                      <td>{c.maximum ?? '—'}</td>
                      <td>{c.mean ?? '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </section>
          )}
          <h3>Local model response</h3>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {result.result.text}
          </pre>
          <p>
            {result.result.completion_tokens} output tokens · No hosted provider
            charge
          </p>
          {'steps' in result.result && result.result.incomplete_tasks && (
            <p role="status">
              Some specialist assignments could not be completed.
            </p>
          )}
          <a
            download="thinkframe-output.txt"
            href={
              'data:text/plain;charset=utf-8,' +
              encodeURIComponent(result.result.text)
            }
          >
            Download text
          </a>
          {(result.documents.length > 0 || result.memory_ids.length > 0) && (
            <section>
              <h3>Retrieved references</h3>
              {result.documents.map((d) => (
                <p key={d.document_id + d.revision + d.ordinal}>
                  Document {d.document_id} · revision {d.revision} · excerpt{' '}
                  {d.ordinal}
                </p>
              ))}
              {result.memory_ids.map((id) => (
                <p key={id}>Memory {id}</p>
              ))}
            </section>
          )}
        </>
      )}
    </section>
  );
}
