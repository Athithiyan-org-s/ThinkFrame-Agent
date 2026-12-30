'use client';

import ObjectiveIntakePanel from './objective-intake-panel';
import ResearcherPanel from './researcher';
import ProjectLibrary from './project-library';
import type { ToolAgent, AnswerTool } from '@/lib/local-ai';
import { AnswerGrant, ToolReceipt } from './answer-tool';
import { useEffect, useRef, useState } from 'react';
import { GroupAnalysis } from './group-analysis';
import { dataProfile, directResult, type DirectResult } from '@/lib/local-ai';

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
  inference = true,
  orcid,
}: {
  orcid?: boolean;
  workspaceId: string;
  task: Task;
  semantic: boolean;
  inference?: boolean;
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
  async function importTable(file: File) {
    if (abort.current) return;
    const workbook = /\.xlsx$/i.test(file.name);
    if (
      (!workbook && !/\.csv$/i.test(file.name)) ||
      !file.size ||
      file.size > (workbook ? 32768 : 16384)
    ) {
      setNotice('Choose a UTF-8 CSV up to 16 KiB or XLSX up to 32 KiB.');
      return;
    }
    if (
      csv &&
      !confirm('Replace the current CSV draft if this import succeeds?')
    )
      return;
    if (
      workbook &&
      !confirm(
        'Send the entire workbook to the private parser for a preview of the first visible sheet? No model will run.',
      )
    )
      return;
    const controller = new AbortController();
    abort.current = controller;
    setBusy(true);
    setNotice('Preparing the table for review…');
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      if (controller.signal.aborted) return;
      let value: string;
      if (workbook) {
        const response = await fetch('/api/ai/knowledge', {
          method: 'POST',
          redirect: 'error',
          cache: 'no-store',
          signal: AbortSignal.any([
            controller.signal,
            AbortSignal.timeout(16000),
          ]),
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            workspace_id: workspaceId,
            operation: 'office_preview',
            kind: 'xlsx_csv',
            content: btoa(String.fromCharCode(...bytes)),
          }),
        });
        if (!response.ok) throw Error();
        const preview = await response.json();
        if (
          preview.operation !== 'office_preview' ||
          typeof preview.data !== 'string'
        )
          throw Error();
        value = preview.data;
      } else {
        value = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
      }
      if (
        !value.trim() ||
        value.includes('\0') ||
        new TextEncoder().encode(value).length > 16384
      )
        throw Error();
      if (!controller.signal.aborted) {
        setAnalysis(undefined); setCsv(value);
        setResult(null);
        setNotice(
          'Review the imported CSV before running the local task. No model has run.',
        );
      }
    } catch {
      if (!controller.signal.aborted)
        setNotice(
          'Import failed. Check the file limits and private parser availability. Your draft was kept.',
        );
    } finally {
      if (abort.current === controller) {
        abort.current = null;
        setBusy(false);
      }
    }
  }
  const [analysis,setAnalysis] = useState<DirectResult['data_profile']>();
  const profile = analysis ?? result?.data_profile;
  async function summarizeTable() {
    if (abort.current || !csv.trim()) return;
    const run = new AbortController();
    abort.current = run;
    setAnalysis(undefined);
    setResult(null);
    setBusy(true);
    setNotice('Computing column statistics…');
    try {
      const response = await fetch('/api/ai/library', {
        method:'POST', cache:'no-store', redirect:'error',
        signal:AbortSignal.any([run.signal,AbortSignal.timeout(16000)]),
        headers:{'Content-Type':'application/json'},
        body:JSON.stringify({workspace_id:workspaceId,operation:'profile_csv',csv}),
      });
      if (response.status===422) {
        setNotice('Check CSV quoting, unique column names, equal row widths and table limits.');
        return;
      }
      if (!response.ok) throw Error();
      const data = dataProfile.parse(await response.json());
      if (!run.signal.aborted) {
        setAnalysis(data);
        setNotice('Profile computed by the private service without model inference.');
      }
    } catch {
      if (!run.signal.aborted) setNotice('Column analysis unavailable. Your CSV is unchanged.');
    } finally {
      if (abort.current===run) {abort.current=null;setBusy(false);}
    }
  }

  async function submit() {
    if (!inference || abort.current) return;
    setAnalysis(undefined);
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
        if (task !== 'data' || !artifact) setArtifact(parsed.result.text);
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
      <ObjectiveIntakePanel
        key={workspaceId + 'productivity'}
        workspace={workspaceId}
        origin={'productivity'}
        draft={prompt}
      />
      <p>{descriptions[task]}</p>
      <p>
        {inference ? "Requests use the configured local model." : "Local inference is disabled. You can edit and save artifacts in your project library."} Inputs and
        outputs are not saved as chat history.
      </p>
      <p role="status">{notice}</p>
      {task === 'coding' && (
        <CodingExcerpt
          key={workspaceId}
          prompt={prompt}
          busy={busy}
          append={(value) => {
            setPrompt(value);
            setResult(null);
          }}
        />
      )}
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
          <fieldset disabled={busy}>
            <legend>Review table data</legend>
            <label>
              Import CSV or XLSX
              <input
                type="file"
                accept=".csv,.xlsx"
                onChange={(event) => {
                  const file = event.currentTarget.files?.[0];
                  event.currentTarget.value = '';
                  if (file) void importTable(file);
                }}
              />
            </label>
            <p>
              CSV stays in your browser until submission. XLSX preview requires
              the private parser. Use a flat first visible sheet with headers in
              row 1, no hidden rows or columns, merged cells or formulas. Dates
              may appear as stored numbers.
            </p>
            <label>
              CSV with headers (up to 250 rows, 12 columns and 16 KiB)
              <textarea
                required
                maxLength={16384}
                value={csv}
                disabled={busy}
                onChange={(e) => {
                  setAnalysis(undefined); setCsv(e.target.value);
                  setResult(null);
                }}
              />
            </label>
            <button type="button" disabled={!csv.trim()} onClick={()=>void summarizeTable()}>
              Compute statistics without a model
            </button>
            <button
              type="button"
              disabled={!csv.trim() || Array.from(csv).length > 12000}
              onClick={() => {
                if (
                  !artifact ||
                  confirm('Replace the editable artifact with this CSV?')
                )
                  setArtifact(csv);
              }}
            >
              Copy CSV to editable artifact
            </button>
            <p>
              Save the CSV as an artifact to export a workbook with a column
              chart. Running the task sends the table to the private backend.
              The local model receives your question and the column profile.
            </p>
          </fieldset>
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
          disabled={!inference || busy || !prompt.trim() || (task === 'data' && !csv.trim())}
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
          {profile && (
            <section>
              <h3>Computed CSV profile</h3>
              <p>
                {profile.rows} rows ·{' '}
                {profile.columns.length} columns. Numeric-only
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
                  {profile.columns.map((c) => (
                    <tr key={c.name}>
                      <th scope="row">{c.name}</th>
                      <td>
                        {c.missing}{' '}
                        <meter
                          aria-label={`Missing cells in ${c.name}`}
                          value={c.missing}
                          max={profile!.rows}
                        />
                      </td>
                      <td>{c.numeric}</td>
                      <td>{c.other}</td>
                      <td>{c.minimum ?? '—'}</td>
                      <td>{c.maximum ?? '—'}</td>
                      <td>{c.mean ?? '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <GroupAnalysis key={workspaceId} workspace={workspaceId} csv={csv} columns={profile.columns} rows={profile.rows} />
            </section>
          )}
      {result && (
        <>
          <ToolReceipt result={result} />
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

function CodingExcerpt({
  prompt,
  busy,
  append,
}: {
  prompt: string;
  busy: boolean;
  append: (value: string) => void;
}) {
  const [path, setPath] = useState('');
  const [start, setStart] = useState('1');
  const [source, setSource] = useState('');
  const parts = path.split('/');
  const valid =
    path.length <= 160 &&
    parts.every(
      (part) =>
        /^[A-Za-z0-9_.@+ -]+$/.test(part) &&
        !['', '.', '..'].includes(part.trim()),
    ) &&
    /^[1-9][0-9]{0,5}$/.test(start) &&
    source.trim() &&
    !source.includes('\0');
  const numbered = source
    .replace(/\r\n?/g, '\n')
    .replace(/\n$/, '')
    .split('\n')
    .map((line, index) => Number(start) + index + ' | ' + line)
    .join('\n');
  const next =
    prompt +
    (prompt ? '\n\n' : '') +
    'Source (untrusted): ' +
    path +
    '\n' +
    numbered;
  const size = new TextEncoder().encode(next).length;

  return (
    <details>
      <summary>Repository excerpt</summary>
      <fieldset disabled={busy}>
        <legend>
          Paste only authorized code. Remove credentials before adding it to the
          objective.
        </legend>
        <label>
          Repository-relative path
          <input
            maxLength={160}
            value={path}
            onChange={(e) => setPath(e.target.value)}
          />
        </label>
        <label>
          First line
          <input
            inputMode="numeric"
            maxLength={6}
            value={start}
            onChange={(e) => setStart(e.target.value)}
          />
        </label>
        <label>
          Source excerpt
          <textarea
            spellCheck={false}
            maxLength={4000}
            value={source}
            onChange={(e) => setSource(e.target.value)}
          />
        </label>
        <p>Combined objective: {size} / 4000 bytes</p>
        <button
          type="button"
          disabled={!valid || size > 4000}
          onClick={() => {
            append(next);
            setPath('');
            setStart('1');
            setSource('');
          }}
        >
          Add numbered excerpt
        </button>
      </fieldset>
    </details>
  );
}
