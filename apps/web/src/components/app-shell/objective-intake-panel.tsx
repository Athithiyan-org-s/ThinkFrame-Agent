'use client';

import { z } from 'zod';
import AnswerArtifact from './answer-artifact';
import { useEffect, useRef, useState } from 'react';

export function SourceReferences({ lines }: { lines?: string[] }) {
  if (!lines?.length) return null;
  return <details style={{ overflowWrap: 'anywhere' }}>
    <summary>Source references</summary>
    <p>{lines[0]}</p>
    <ul>{lines.slice(1).map(line => <li key={line}>{line}</li>)}</ul>
  </details>;
}

type Source = { retrieval?: { method: string; receipt_id: string; objective_id: string; intake_version: number }; kind: string; id: string; version: string; digest: string; ordinal?: number };
type EvidenceReview = {
  sources: { label: string; selected: string }[];
  targets: { id: string; label: string }[];
};

type CopyTarget = { id: string; studio_copy?: Intake['studio_copy']; studio_notice?: string };
type Intake = {
  evidence_review?: EvidenceReview;
  answer_history?: { version: number; question: string; answer: string; active: boolean }[];
  answer_history_notice?: string;
  previous_answers?: Record<string, { version: number; answer: string }>;
  id: string; actor_id?: string; state: string; version: number;
  release_notes?: { key: string; digest: string; outcome: string; anchor: string; answer: string;
    selected?: boolean; editable?: boolean; replay_id?: string; choice_version?: number }[];
  release_notice?: string;
  shortlist_options?: { label: string; turn: string; anchor: string; digest: string; selection?: string }[];
  shortlist_revision?: string; shortlist_notice?: string;
  summary_revision?: { description: string; contract: string };
  reference_choices?: {label: string; reference: string}[]; reference_notice?: string;
  tool_run_blocker?: string | null;
  tool_review?: {
    run_id?: string; live?: boolean;
    permission_review?: string[];
    original?: { id: string; overview: string };
    remaining?: { report?: CopyTarget; plan: string; digest: string; draft?: string; overview?: string; notice?: string; steps?: string[] };
    activity?: { plan: string; summary: string; usage: string; timing: string; impact?: string[]; performance?: string[]; steps: string[]; events: string[] };
    results?: (CopyTarget & { plan: string; title: string; status: string; answer: string; digest: string;
      version: number; publishable: boolean; receipt: string | null })[];
    capacity: string; summary: string; queue_notice?: string; dispatch_notice?: string; timeline?: string[]; receipt?: string; blocker?: string; steps: string[];
    owner: boolean; permissions: { name: string; active: boolean; label: string; impact?: string; digest?: string }[];
    digest?: string; request_id?: string; request_version?: number;
  };
  can_interpret?: boolean; can_continue_interpretation?: boolean;
  model_assessment?: { proposed_outputs?: object[]; state: string; model?: string };
  intake: { privacy?: string; continue_after_interpretation?: boolean; interpretation_only?: boolean; instructions: string; sources?: Source[]; missing_inputs: { id: string; question: string }[] } | null;
  answers: Record<string, string> | null;
  studio_copy?: { id: string; title: string; bytes: number; digest: string; saved: boolean };
  reference_copy?: Intake['studio_copy'];
  reference_copy_notice?: string;
  studio_notice?: string;
  synthesis_notice?: string;
  synthesis_output?: string;
  citation_review?: string[];
  sandbox_output?: string;
  sandbox_notice?: string;
  execution?: { id: string; state: string; cancellation_requested?: boolean; graph_open?: boolean; graph_revision?: number; graph_active?: number } | null;
  intake_history?: { request_id: string; previous_version: number; intake: { instructions: string } | null }[];
  assessment?: { signal: string; deliverables: { clause: string; intent: string; required: boolean }[] };
};
type Proposal = {
  review_notes?: string[];
  evidence_summary?: string;
  compaction_action?: string;
  id: string; digest: string; intake_version: number; revision: number; state: string;
  plan: {
    recommended_route?: { provider: string; model: string; reason: string };
    deterministic?: { action: string };
    route_graph?: { tasks: object[] }; strategy: string; blockers: string[];
    local_token_budget?: { input_ceiling: number; output_ceiling: number; final_output_ceiling: number; specialist_output_ceiling: number };
    hosted_routes?: { model: string; state: string; reason: string; reserved_token_ceiling?: number }[];
    sources?: { id: string; kind: string; state: string; ordinal?: number }[];
    requirements: { id: string; outcome: string; completion: string; required: boolean }[];
    tasks: { id: string; action: string; authorization: string; after: string[]; deliverables: string[] }[];
    routes: { model: string; state: string; reason: string; input_tokens: number | null; output_ceiling: number }[];
    capabilities: { registry?: object; tools?: object[]; media?: object[]; local_text: string; gemini: string; workflow: boolean; approved_tools: boolean; knowledge: boolean };
  } | null;
};
type Evaluation = { proposal_id: string; intake_version: number; state: string; retryable: boolean };
type Launch = {
  proposal_id: string; digest: string; prompt?: string; seconds?: number;
  job: { id: string; state: string; deadline: string } | null;
  routes: { model: string; processor: string; transfer?: string; decision: string; input_tokens: number; output_ceiling: number }[];
};
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const label = (value: string) => value.replaceAll('_', ' ');

const generators = ['stable-diffusion', 'musicgen', 'vits', 'text-to-video', 'blip-vqa', 'stable-edit', 'image-filter', 'audio-filter', 'video-frame', 'video-clip', 'speech-caption-srt', 'speech-caption-vtt', 'video-understanding'];
const tools = ['sha256', 'text_stats', 'line_diff', 'json_keys', 'media_info'];
type Operation = { action: 'tool'; tool: string; input: string } |
  { action: 'media'; family: string; prompt: string; seed: number };
type Output = { when?: {node: string; field: 'text' | 'kind'; op: 'exists' | 'contains'; value?: string}; hosted_model?: string; operation?: Operation; id: string; outcome: string; completion: string; required: boolean; after: string[] };

function LocalTextDraft({ save, busy }: { save: (fields: Record<string, string>) => void; busy: boolean }) {
  const [task, setTask] = useState('summary');
  const [original, setOriginal] = useState('');
  const [revised, setRevised] = useState('');
  const diff = ['line_diff', 'revision_report', 'revision_report_sha256', 'revision_report_optional_sha256'].includes(task);
  const separator = '\n--- revised ---\n';
  const versions = (original + separator + revised).split(separator);
  const ambiguous = diff && (versions.length !== 2 || versions[0] !== original || versions[1] !== revised);
  const remaining = diff ? 495 - Array.from(original).length - Array.from(revised).length : 512 - Array.from(original).length;
  return <details>
    <summary>Local text tools</summary>
    <fieldset disabled={busy}>
      <legend>Save inputs for review</legend>
      <label>Task<select value={task} onChange={event => setTask(event.target.value)}>
        <option value="summary">Counts and SHA-256</option>
        <option value="summary_optional_sha256">Counts with optional SHA-256</option>
        <option value="text_stats">Counts</option>
        <option value="sha256">SHA-256</option><option value="line_diff">Compare lines</option>
        <option value="revision_report">Revision report (counts and line changes)</option>
        <option value="revision_report_sha256">Revision report with SHA-256 for both versions</option>
        <option value="revision_report_optional_sha256">Revision report with optional SHA-256</option>
      </select></label>
      <label>Original text<textarea value={original} maxLength={1024} onChange={e => setOriginal(e.target.value)} /></label>
      {diff && <label>Revised text<textarea value={revised} maxLength={990} onChange={e => setRevised(e.target.value)} /></label>}
      <p>{remaining} characters left. Line endings use LF. Saving does not run tools.</p>
      {ambiguous && <p role="alert">Remove the reserved --- revised --- separator from the text before comparing.</p>}
      <button type="button" disabled={ambiguous || remaining < 0 || !original.trim() || (diff && !revised.trim())}
        onClick={() => save(diff ? { task, original, revised } : { task, original })}>Save local text task</button>
    </fieldset>
  </details>;
}

const retainedEntries = z.array(z.object({
  id:z.string().uuid(),version:z.number().int().positive(),cancelled:z.boolean(),
  created_at:z.string().datetime({offset:true}),expires_at:z.string().datetime({offset:true}),
}).strict()).max(32);

type PanelProps = { visible?: boolean; initialText?: string; standalone?: boolean; workspace: string; origin?: string; draft?: string };

export default function ObjectiveIntakePanel(props: PanelProps) {
  // Discard the previous workspace's drafts, reviews and outstanding reads together.
  return <WorkspaceIntake key={props.workspace} {...props} />;
}

function WorkspaceIntake({ workspace, origin, draft, standalone, initialText, visible = true }: PanelProps) {
  const [outputs, setOutputs] = useState<Output[]>([]);
  const outputIssue = outputs.length && !outputs.some(item => item.required)
    ? 'Choose at least one required output.'
    : outputs.some(item => item.required && outputs.some(parent => !parent.required && item.after.includes(parent.id)))
      ? 'A required output cannot depend on an optional output.'
      : outputs.some(item => item.after.length > 8)
        ? 'Choose at most eight dependencies per output.'
        : '';
  const [limits, setLimits] = useState<Record<string, number>>({});
  const [deadline, setDeadline] = useState('');
  function updateOutput(index: number, patch: Partial<Output>) {
    setOutputs(outputs.map((item, position) => position === index ? { ...item, ...patch } : item));
  }
  const [instructions, setInstructions] = useState(initialText ?? '');
  const [contract, setContract] = useState<string>();
  const [revisionText, setRevisionText] = useState<string>();
  const [source, setSource] = useState<Omit<Source, 'ordinal'> & { ordinal: string }>({ kind: 'document', id: '', version: '', digest: '', ordinal: '' });
  const [query, setQuery] = useState('');
  const [collection, setCollection] = useState('');
  const [method, setMethod] = useState('text');
  const [options, setOptions] = useState<Source[]>([]);
  const [missing, setMissing] = useState('');
  const [surface, setSurface] = useState(origin ?? 'chat');
  const [followupModel, setFollowupModel] = useState('');
  const [considerHosted, setConsiderHosted] = useState(false);
  const [id, setId] = useState('');
  const [recent,setRecent] = useState<z.infer<typeof retainedEntries>>();
  const [view, setView] = useState<Intake>();
  const [proposals, setProposals] = useState<Proposal[]>([]);
  const [evaluations, setEvaluations] = useState<Evaluation[]>([]);
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [launch, setLaunch] = useState<Launch>();
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const pending = useRef<AbortController | null>(null);
  useEffect(() => () => pending.current?.abort(), []);
  useEffect(() => {
    setQuery('');
    setCollection('');
    setMethod('text');
    setOptions([]);
  }, [id, workspace]);

  async function send(operation: string, extra: Record<string, unknown> = {}, target = id) {
    if (pending.current || !uuid.test(target)) return;
    const controller = new AbortController();
    pending.current = controller;
    setBusy(true);
    if (operation !== 'launch' && operation !== 'recent') setLaunch(undefined);
    setRecent(undefined);
    setNotice(operation === 'propose' ? 'Assessing deliverables and current routes…' : 'Reading objective state…');
    let reviewConflict = false;
    const post = (command: string, values: Record<string, unknown>) =>
      fetch('/api/ai/objectives', {
        method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ id: target, workspace_id: workspace, operation: command, ...values }),
      });
    const call = async (command: string, values: Record<string, unknown> = {}) => {
      let response = await post(command, values);
      if (response.status === 409 && ['queue_tools', 'tool_permission', 'stop_tools', 'save_remaining', 'publish_tool_result', 'save_tool_result'].includes(command)) {
        // A conflict can follow a write. Only reread this revision, with no consent or mutation fields.
        reviewConflict = true;
        response = await post('review_tools', { version: values.version });
      }
      if (!response.ok) throw Error();
      const value = await response.json();
      if (reviewConflict && (value.version !== values.version || !value.tool_review ||
          typeof value.actor_id !== 'string' || value.actor_id !== view?.actor_id || Array.isArray(value.proposals))) throw Error();
      if (command === 'save_tool_result' && !reviewConflict) {
        const targets = [...value.tool_review.results, value.tool_review.remaining?.report];
        const saved = targets.filter((item?: CopyTarget) => item?.studio_copy?.saved === true);
        if (!view?.actor_id || value.actor_id !== view.actor_id || value.version !== values.version ||
            saved?.length !== 1 || saved[0].id !== values.artifact_id ||
            saved[0].studio_copy.digest !== values.digest) throw Error();
      }
      if (command === 'save_answer' || command === 'save_referenced_answer') {
        const key = command === 'save_answer' ? 'studio_copy' : 'reference_copy';
        const receipt = value[key];
        if (value.actor_id !== values.actor_id || value.version !== values.version ||
            receipt?.saved !== true || receipt.digest !== values.digest || receipt.id !== view?.[key]?.id) throw Error();
      }
      const launchOperation = ['launch_preview', 'launch'].includes(command);
      if (value.id !== target || value.workspace_id !== workspace || typeof value.execution_authorized !== 'boolean' ||
          (!launchOperation && value.execution_authorized) ||
          (launchOperation && (value.proposal_id !== values.proposal_id || value.digest !== values.digest ||
            !view?.actor_id || value.actor_id !== view.actor_id))) throw Error();
      return value;
    };
    try {
      let result = await call(operation, extra);
      if (controller.signal.aborted) return;
      if (operation === 'recent') {
        const page=retainedEntries.parse(result.items);
        if (page.some(entry=>entry.id===extra.before)) throw Error();
        setRecent(page);
        if (!page.length && extra.before) {
          setRecent(undefined);
          setNotice('No older retained objectives. Browse again to see the latest.');
          return;
        }
        setNotice('');
        return;
      }
      if (['clarify_candidate', 'invalidate_candidate', 'clarify_released', 'choose_release_note'].includes(operation)) {
        result = await call('read');
      }
      if (controller.signal.aborted) return;
      if (operation === 'source_options') {
        if (result.actor_id !== view?.actor_id || !Array.isArray(result.sources)) throw Error();
        if (extra.discovery && (result.version !== view?.version || result.sources.length > 6 ||
            result.sources.some((item: Source) => item.kind !== 'document' || !item.retrieval?.receipt_id ||
              item.retrieval.objective_id !== target || item.retrieval.intake_version !== result.version))) throw Error();
        setOptions(result.sources);
      }
      else if (operation === 'launch' || operation === 'launch_preview') {
        // A revision or a new proposal may have superseded the reviewed
        // route while it was being measured. Never replay the mutation.
        const [current, history] = await Promise.all([call('read'), call('plans')]);
        if (controller.signal.aborted) return;
        if (current.actor_id !== result.actor_id || history.actor_id !== result.actor_id ||
            !Array.isArray(history.proposals)) throw Error();
        const latest = history.proposals.find((p: Proposal) => p.id === result.proposal_id);
        const usable = latest?.state === 'accepted' && latest?.digest === result.digest &&
          latest.intake_version === current.version && latest.plan?.blockers.length === 0 &&
          (result.job || (current.state === 'ready_for_planning' && result.seconds === extra.seconds &&
            !result.execution_authorized && operation === 'launch_preview'));
        setView(current);
        setProposals(history.proposals);
        setEvaluations(history.evaluations ?? []);
        setLaunch(usable ? result : undefined);
        if (!usable) {
          setNotice('The reviewed request is no longer current. Check the saved objective and plan history.');
          return;
        }
      }
      else if (Array.isArray(result.proposals)) {
        setProposals(result.proposals);
        setEvaluations(result.evaluations ?? []);
      }
      else {
        setView(result);
        setFollowupModel('');
        setRevisionText(undefined);
        setContract(undefined);
        setOptions([]);
        setSource({ kind: 'document', id: '', version: '', digest: '', ordinal: '' });
        setAnswers({});
        if (['read', 'revise', 'cancel', 'apply_compaction'].includes(operation)) {
          const history = await call('plans');
          if (!controller.signal.aborted) {
            setProposals(history.proposals);
            setEvaluations(history.evaluations ?? []);
          }
        }
      }
      setNotice(reviewConflict
        ? 'Action unconfirmed. Check the refreshed run, permissions and saved results before taking another action.'
        : operation === 'source_options' && !result.sources.length ? 'No new matching sources.' : '');
    } catch {
      if (!controller.signal.aborted) {
        if (operation === 'recent') {
          setNotice('Recent objectives unavailable. You can still open a saved ID.');
          return;
        }
        if (operation === 'source_options') {
          setOptions([]);
          setNotice('Source search unavailable. Check the current objective before trying again.');
          return;
        }
        setView(undefined);
        setProposals([]);
        setEvaluations([]);
        setAnswers({});
        setLaunch(undefined);
        setNotice('Objective state could not be confirmed. Read the saved ID and proposal history before trying again.');
      }
    } finally {
      pending.current = null;
      if (!controller.signal.aborted) setBusy(false);
    }
  }

  const open = view?.id === id ? view : undefined;
  const [expanded, setExpanded] = useState(Boolean(standalone));
  const [toolPause, setToolPause] = useState<'paused' | 'error'>();
  const runId = open?.tool_review?.live ? open.tool_review.run_id : undefined;
  const version = open?.version;
  const actor = open?.actor_id;
  useEffect(() => setToolPause(undefined), [workspace, id, version, runId]);
  useEffect(() => {
    if (!visible || !runId || !version || !expanded || busy || toolPause) return;
    const controller = new AbortController();
    let timer: number;
    async function poll() {
      if (controller.signal.aborted || pending.current) return;
      if (!document.hidden) {
        try {
          const response = await fetch('/api/ai/objectives', {
            method: 'POST', cache: 'no-store', signal: AbortSignal.any([controller.signal, AbortSignal.timeout(22000)]),
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ workspace_id: workspace, id, version, operation: 'review_tools' }),
          });
          if (!response.ok) throw Error();
          const data = await response.json();
          if (controller.signal.aborted || pending.current) return;
          if (!actor || data.actor_id !== actor || data.id !== id || data.workspace_id !== workspace || data.version !== version ||
              data.execution_authorized !== false || data.tool_review?.run_id !== runId ||
              typeof data.tool_review.live !== 'boolean') throw Error();
          setView(current => current?.id === id && current.actor_id === actor && current.version === version &&
            current.tool_review?.run_id === runId ? { ...current, tool_review: data.tool_review } : current);
          if (!data.tool_review.live) return;
        } catch {
          if (!controller.signal.aborted && !pending.current) setToolPause('error');
          return;
        }
      }
      timer = window.setTimeout(poll, 5000);
    }
    timer = window.setTimeout(poll, 3000);
    return () => { controller.abort(); window.clearTimeout(timer); };
  }, [workspace, actor, id, version, runId, visible, expanded, busy, toolPause]);
  const [paused, setPaused] = useState(false);
  const [failed, setFailed] = useState(false);
  const job = open && (launch?.job ?? open.execution);
  const jobId = job?.id;
  const live = !!job && (['queued', 'running'].includes(job.state) ||
    (open?.execution?.graph_active ?? 0) > 0);
  useEffect(() => {
    setFailed(false);
    setPaused(false);
  }, [workspace, id, jobId]);
  useEffect(() => {
    if (!visible || !expanded || !live || busy || paused || failed || !jobId) return;
    const controller = new AbortController();
    let disposed = false;
    let timer: number;
    async function refresh() {
      if (document.visibilityState === 'visible' && !pending.current) {
        const timeout = window.setTimeout(() => controller.abort(), 15000);
        try {
          const response = await fetch('/api/ai/objectives', {
            method: 'POST', cache: 'no-store', signal: controller.signal,
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ id, workspace_id: workspace, operation: 'read' }),
          });
          if (!response.ok) throw Error();
          const value = await response.json();
          if (disposed || pending.current) return;
          if (!actor || value.actor_id !== actor || value.id !== id || value.workspace_id !== workspace ||
              value.execution_authorized !== false || value.execution?.id !== jobId ||
              typeof value.execution.state !== 'string' || typeof value.state !== 'string') throw Error();
          setView(value);
          setLaunch(current => current?.job && current.job.id === jobId
            ? { ...current, job: { ...current.job, state: value.execution.state } } : current);
        } catch {
          if (!disposed && !pending.current) setFailed(true);
          return;
        } finally {
          window.clearTimeout(timeout);
        }
      }
      if (!disposed) timer = window.setTimeout(refresh, 5000);
    }
    timer = window.setTimeout(refresh, 2500);
    return () => {
      disposed = true;
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [visible, expanded, live, busy, paused, failed, id, workspace, actor, jobId]);

  return <details open={expanded} onToggle={event => setExpanded(event.currentTarget.open)}>
    <summary>Plan an objective</summary>
    {visible && expanded && workspace && <WorkerAvailability key={workspace} workspace={workspace} />}
    {!id && <LocalTextDraft key={workspace} busy={busy} save={fields => {
      const target = crypto.randomUUID();
      setId(target);
      void send('save_tool_draft', fields, target);
    }} />}
    {draft && <button type="button" disabled={busy || !!id || draft.length > 2400}
      onClick={() => setInstructions(draft)}>Use current draft text only</button>}
    <label>Objective instructions<textarea maxLength={2400} value={instructions}
      onChange={(event) => setInstructions(event.target.value)} disabled={busy} /></label>
    <label>Missing information to request, if known<input maxLength={400} value={missing}
      onChange={(event) => setMissing(event.target.value)} disabled={busy} /></label>
    <label>Objective origin<select value={surface} onChange={(event) => setSurface(event.target.value)} disabled={busy || !!origin}>
      <option value="chat">Chat</option><option value="agent_studio">Agent Studio</option>
      <option value="workflow">Workflow</option><option value="productivity">Productivity</option>
      <option value="knowledge">Knowledge</option><option value="media">Media</option>
    </select></label>
    <label><input type="checkbox" checked={considerHosted} disabled={busy}
      onChange={(event) => {
        setConsiderHosted(event.target.checked);
        if (!event.target.checked) {
          setOutputs(current => current.map(item => ({ ...item, hosted_model: undefined })));
          setFollowupModel('');
        }
      }} />Include strict-free Gemini readiness</label>
    <details>
      <summary>Deliverables, dependencies and budget</summary>
      <fieldset disabled={busy || !!id}>
        <legend>Required and optional outputs</legend>
        {outputs.map((item, index) => <fieldset key={item.id}>
          <legend>Output {index + 1}</legend>
          <label>Outcome<input maxLength={400} value={item.outcome}
            onChange={event => updateOutput(index, { outcome: event.target.value })} /></label>
          <label>Completion criteria<input maxLength={400} value={item.completion}
            onChange={event => updateOutput(index, { completion: event.target.value })} /></label>
          <label>Separate operation<select value={
            item.operation?.action === 'tool' ? item.operation.tool : item.operation?.family ?? ''
          } onChange={event => {
            const name = event.target.value;
            updateOutput(index, { hosted_model: undefined, operation: !name ? undefined : tools.includes(name)
              ? { action: 'tool', tool: name, input: '' }
              : { action: 'media', family: name, prompt: '', seed: 0 } });
          }}>
            <option value="">Automatic text or knowledge planning</option>
            {[...tools, ...(index ? generators : [])].map(name => <option key={name} value={name}>{label(name)}</option>)}
          </select></label>
          {index > 0 && considerHosted && !item.operation && <label>Optional strict-free specialist model
            <input value={item.hosted_model ?? ''} placeholder="models/…" maxLength={96}
              onChange={event => updateOutput(index, { hosted_model: event.target.value || undefined })} />
          </label>}
          {item.operation?.action === 'tool' && <label>Exact tool input<textarea value={item.operation.input}
            maxLength={512} onChange={event => {
              if (item.operation?.action === 'tool') updateOutput(index, { operation: { ...item.operation, input: event.target.value } });
            }} /></label>}
          {item.operation?.action === 'media' && <>
            <label>Exact prompt or approved media preset<input value={item.operation.prompt} maxLength={256}
              onChange={event => {
                if (item.operation?.action === 'media') updateOutput(index, { operation: { ...item.operation, prompt: event.target.value } });
              }} /></label>
            <label>Seed<input type="number" min={0} max={2147483647} value={item.operation.seed}
              onChange={event => {
                if (item.operation?.action === 'media') updateOutput(index, { operation: { ...item.operation, seed: Number(event.target.value) } });
              }} /></label>
          </>}
          <label><input type="checkbox" checked={item.required}
            onChange={event => updateOutput(index, { required: event.target.checked, when: undefined })} />Required</label>
          {outputs.slice(0, index).map((previous, i) => <label key={previous.id}>
            <input type="checkbox" checked={item.after.includes(previous.id)}
              onChange={event => updateOutput(index, { when: !event.target.checked && item.when?.node === previous.id ? undefined : item.when,
                after: event.target.checked
                ? [...item.after, previous.id] : item.after.filter(key => key !== previous.id) })} />
            Depends on output {i + 1}</label>)}
          {!item.required && index > 1 && <>
            <label>Optional condition<select value={item.when?.node ?? ''} onChange={event => updateOutput(index, {
              when: event.target.value ? {node: event.target.value, field: 'kind', op: 'exists'} : undefined,
            })}>
              <option value="">No additional condition</option>
              {outputs.slice(1, index).map((prev, pos) => item.after.includes(prev.id) &&
                <option key={prev.id} value={prev.id}>Released output {pos + 2}</option>)}
            </select></label>
            {item.when && <label>Required text in the first 240 released characters (blank for existence only)
              <input maxLength={240} value={item.when.value ?? ''} onChange={event => updateOutput(index, {
                when: event.target.value ? {node: item.when!.node, field: 'text', op: 'contains', value: event.target.value}
                  : {node: item.when!.node, field: 'kind', op: 'exists'},
              })} /></label>}
          </>}
        </fieldset>)}
        <button type="button" disabled={outputs.length >= 12} onClick={() => setOutputs([...outputs, {
          id: 'output_' + (outputs.length + 1), outcome: '', completion: '', required: true, after: [],
        }])}>Add output</button>
        {outputs.length > 0 && <button type="button" onClick={() => setOutputs(outputs.slice(0, -1))}>Remove last output</button>}
        {['local_input_tokens', 'local_output_tokens', 'hosted_tokens'].map(name =>
          <label key={name}>{label(name)} ceiling<input type="number" min={name === 'hosted_tokens' ? 2 : 1}
            value={limits[name] ?? ''} onChange={event => {
              const next = { ...limits };
              if (event.target.value) next[name] = event.target.valueAsNumber;
              else delete next[name];
              setLimits(next);
            }} /></label>)}
        <label>Deadline in local time<input type="datetime-local" value={deadline}
          onChange={event => setDeadline(event.target.value)} /></label>
      </fieldset>
    </details>
    {!id && outputIssue && <p role="alert">{outputIssue}</p>}
    <button type="button" disabled={busy || !!id || !instructions.trim() || !!outputIssue ||
      outputs.some(item => !item.outcome.trim() || !item.completion.trim() ||
        (item.operation?.action === 'tool' && !item.operation.input) ||
        (item.operation?.action === 'media' && !item.operation.prompt.trim()))} onClick={() => {
      const target = crypto.randomUUID();
      setId(target);
      void send('submit', { intake: { instructions, surface, deliverables: outputs,
        ceilings: limits, deadline: deadline ? new Date(deadline).toISOString() : undefined, privacy: considerHosted ? 'review_hosted' : 'local_only',
        missing_inputs: missing.trim() ? [{ id: 'details', question: missing }] : [] } }, target);
    }}>Save objective</button>
    <button type="button" disabled={busy} onClick={()=>void send('recent',{},crypto.randomUUID())}>
      Browse my retained objectives
    </button>
    {recent && <section aria-label="My retained objectives">
      <button type="button" onClick={()=>setRecent(undefined)}>Close list</button>
      {!recent.length && <p>No retained objectives in this workspace.</p>}
      {recent.map(item=><article key={item.id}>
        <button type="button" disabled={busy} onClick={()=>{
          setId(item.id);setView(undefined);setProposals([]);setEvaluations([]);setAnswers({});
          void send('read',{},item.id);
        }}>Open {new Date(item.created_at).toLocaleString()} · revision {item.version}</button>
        <small>{item.cancelled?'Cancelled · ':''}Retained until {new Date(item.expires_at).toLocaleString()}</small>
        <code>{item.id}</code>
      </article>)}
      {recent.length===32 && <button type="button" disabled={busy}
        onClick={()=>void send('recent',{before:recent[31]!.id},crypto.randomUUID())}>Browse older objectives</button>}
    </section>}
    <label>Saved objective ID<input maxLength={36} value={id} disabled={busy} onChange={(event) => {
      setId(event.target.value.trim().toLowerCase()); setView(undefined); setProposals([]); setEvaluations([]); setAnswers({}); setLaunch(undefined);
    }} /></label>
    <button type="button" disabled={busy || !uuid.test(id)} onClick={() => void send('read')}>Read objective and history</button>
    <button type="button" disabled={busy || !id} onClick={() => {
      setId(''); setView(undefined); setProposals([]); setEvaluations([]); setAnswers({}); setLaunch(undefined); setNotice('');
    }}>Clear selection</button>
    <p role="status">{notice}</p>
    {open && <>
      <p>{label(open.state)} · revision {open.version}</p>
      {job && <p role="status">Objective job {job.id} · {label(job.state)}
        {open.execution?.cancellation_requested ? ' · cancellation requested' : ''}</p>}
      {live && <button type="button" disabled={busy} onClick={() => {
        setPaused(!paused && !failed); setFailed(false);
      }}>{failed ? 'Retry status updates' : paused ? 'Resume status updates' : 'Pause status updates'}</button>}
      {live && failed && <p role="alert">Showing the last known job status. Live updates are unavailable.</p>}
      {open.execution?.state === 'succeeded' && open.synthesis_notice && <section>
        <p role="status">{open.synthesis_notice}</p>
        {open.synthesis_output && <div style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{open.synthesis_output}</div>}
        {open.synthesis_output && <SourceReferences lines={open.citation_review} />}
        {open.synthesis_output && <details key={open.id + ':' + open.version}>
          <summary>Copy released answer to a private artifact</summary>
          <AnswerArtifact workspace={workspace} answer={open.synthesis_output}/>
        </details>}
      </section>}
      {open.execution?.state === 'succeeded' && (open.sandbox_output
        ? <section><h4>Sandbox result</h4><pre>{open.sandbox_output}</pre></section>
        : open.sandbox_notice && <p role="status">{open.sandbox_notice}</p>)}
      {open.studio_notice && <p role="status">{open.studio_notice}</p>}
      {open.reference_copy_notice && <p>{open.reference_copy_notice}</p>}
      {open.actor_id && (['studio_copy', 'reference_copy'] as const).map(key => {
        const copy = open[key];
        if (!copy) return null;
        const referenced = key === 'reference_copy';
        return <section key={copy.id}>
          <p>{copy.title} · {copy.bytes} bytes</p>
          {copy.saved ? <p role="status">Saved privately in Studio under Objectives.</p> : <>
            <p>The private copy stays in Studio after this result expires.</p>
            <button type="button" disabled={busy} onClick={() => void send(
              referenced ? 'save_referenced_answer' : 'save_answer',
              { version: open.version, actor_id: open.actor_id, digest: copy.digest, confirmed: true }, open.id
            )}>{referenced ? 'Save private copy with source references' : 'Save private copy to Studio'}</button>
          </>}
        </section>;
      })}
      {open.execution?.graph_revision && <p>Graph revision {open.execution.graph_revision} · {open.execution.graph_active} active jobs ·
        {open.execution.graph_open ? ' open for review' : ' closed'}</p>}
      {open.intake && <p>{open.intake.instructions}</p>}
      {open.model_assessment && <p role="status">Interpretation · {open.model_assessment.model} {label(open.model_assessment.state)}</p>}
      {open.intake?.continue_after_interpretation && <p>Interpretation is the first step. Review the released result, then authorize each graph operation separately. All steps share this objective’s budget.</p>}
      {open.evidence_review && open.intake && <EvidenceAssignments
        key={'assign:' + workspace + ':' + id + ':' + open.version} review={open.evidence_review}
        disabled={busy || contract !== undefined || revisionText !== undefined || !!source.id}
        save={source_assignments => void send('revise', { version: open.version, intake: open.intake,
          source_assignments, request_id: crypto.randomUUID() })} />}
      {open.release_notice && <p role="status">{open.release_notice}</p>}
      {!!open.release_notes?.length && <fieldset disabled={busy}>
        <legend>Optional work after release</legend>
        <p>Save a note for review. You can attach it to an eligible local task before approving the exact prompt. Neither action starts work.</p>
        {open.release_notes.map(note => {
          const text = answers[note.key] ?? '';
          const bytes = new TextEncoder().encode(text).length;
          return note.answer ? <div key={note.key}>
            <p>{note.outcome} · {note.answer}</p>
            {note.selected && <p>Attached to the local prompt for {note.anchor}.</p>}
            {note.editable && note.replay_id && note.choice_version !== undefined &&
              <button type="button" onClick={() => void send('choose_release_note', {
                version: open.version, request_id: crypto.randomUUID(), anchor: note.anchor,
                replay_id: note.replay_id, released_digest: note.digest, choice_version: note.choice_version,
                selected: !note.selected, confirmed: true,
              })}>{note.selected ? 'Remove from local prompt' : 'Attach to local prompt'}</button>}
          </div> :
            <div key={note.key}>
              <label>{note.outcome}<textarea value={text} maxLength={400}
                onChange={event => setAnswers({ ...answers, [note.key]: event.target.value })} /></label>
              <span>{bytes}/400 UTF-8 bytes</span>
              <button type="button" disabled={!text.trim() || bytes > 400} onClick={() => void send('clarify_released', {
                version: open.version, request_id: crypto.randomUUID(), anchor: note.anchor,
                released_digest: note.digest, answers: { [note.key]: text },
              })}>Save review note</button>
            </div>;
        })}
      </fieldset>}
      {open.summary_revision && <section>
        <h4>Reduce oversized model inputs</h4>
        <p>{open.summary_revision.description}</p>
        <button type="button" disabled={busy || contract !== undefined || revisionText !== undefined ||
          !!source.id || Object.values(answers).some(Boolean)}
          onClick={() => void send('revise', { request_id: crypto.randomUUID(), version: open.version,
            intake: JSON.parse(open.summary_revision!.contract) })}>Save revised draft for review</button>
      </section>}
      {open.shortlist_notice && <p role="status">{open.shortlist_notice}</p>}
      {!!open.shortlist_options?.length && <fieldset disabled={busy || contract !== undefined ||
        revisionText !== undefined || !!source.id || Object.values(answers).some(Boolean)}>
        <legend>Review earlier answers</legend>
        <p>Shortlists apply to this version. Attaching creates a revision and requires fresh clarification answers.</p>
        {open.shortlist_options.map(item => <button key={item.turn} type="button" onClick={() => {
          const scope = { version: open.version, request_id: crypto.randomUUID(),
            anchor_turn_id: item.anchor, candidate_turn_id: item.turn };
          if (item.selection) void send('invalidate_candidate', { ...scope, candidate_id: item.selection, reason: 'Removed from shortlist' });
          else void send('clarify_candidate', { ...scope, candidate_text_digest: item.digest, selection_reason: 'Shortlisted for review' });
        }}>{item.label}</button>)}
      </fieldset>}
      {open.shortlist_revision && <button type="button" disabled={busy || contract !== undefined ||
        revisionText !== undefined || !!source.id || Object.values(answers).some(Boolean)}
        onClick={() => void send('revise', { request_id: crypto.randomUUID(), version: open.version,
          intake: JSON.parse(open.shortlist_revision!) })}>Attach shortlisted answers as a new revision</button>}
      {open.reference_notice && <p role="status">{open.reference_notice}</p>}
      {open.reference_choices?.map(choice => <button key={choice.reference} type="button" disabled={busy}
        onClick={() => void send('revise', {request_id: crypto.randomUUID(), version: open.version,
          intake: {...open.intake, sources: [...(open.intake?.sources ?? []), JSON.parse(choice.reference)]}})}>
        {choice.label}</button>)}
      {open.state === 'ready_for_planning' && open.can_interpret && open.can_continue_interpretation &&
        <fieldset disabled={busy}>
        {open.intake?.privacy === 'review_hosted' && !open.intake.sources?.length && <label>Optional Gemini follow-up model ID
          <input maxLength={96} value={followupModel} onChange={event => setFollowupModel(event.target.value)} />
          Leave blank for local work. Sharing requires separate review.
        </label>}
        <button type="button" disabled={busy} onClick={() => void send('revise', {
          request_id: crypto.randomUUID(), version: open.version,
          intake: { ...open.intake, interpretation_only: true, continue_after_interpretation: true, followup_model: followupModel.trim() || undefined },
        })}>Prepare interpretation and reviewed follow-up</button></fieldset>}
      {open.state === 'ready_for_planning' && open.intake && (open.can_interpret || open.intake.interpretation_only) &&
        <button type="button" disabled={busy} onClick={() => {
          const active = open.intake!.interpretation_only;
          if (!active && !window.confirm('Use this objective for interpretation only? Launching the reviewed request consumes this objective. The original tasks will need a separate review and submission.')) return;
          void send('revise', { request_id: crypto.randomUUID(), version: open.version,
            intake: { ...open.intake, interpretation_only: !active, continue_after_interpretation: false, followup_model: undefined, deliverables: [], constraints: [] } });
        }}>{open.intake.interpretation_only ? 'Return to task planning' : 'Prepare interpretation only'}</button>}
      {open.model_assessment?.proposed_outputs && <details>
        <summary>Review suggested outputs and dependencies</summary>
        <p>These suggestions carry no permission to run tools or share context.</p>
        <pre>{JSON.stringify(open.model_assessment.proposed_outputs, null, 2)}</pre>
      </details>}
      {open.assessment && <ul>{open.assessment.deliverables.map((item, index) =>
        <li key={index}>{item.clause} · {label(item.intent)}{item.required ? '' : ' · optional'}</li>)}</ul>}
      {open.state === 'clarification_required' && open.intake?.missing_inputs.map((item) =>
        ["source_evidence", "objective_conflict"].includes(item.id) ? <p key={item.id}>{item.question}</p> :
          open.answers?.[item.id] ? <p key={item.id}>{item.question} — {open.answers[item.id]}</p> :
          <div key={item.id}>
            <label>{item.question}<input maxLength={400} value={answers[item.id] ?? ''}
              disabled={busy} onChange={(event) => setAnswers({ ...answers, [item.id]: event.target.value })} /></label>
            {open.previous_answers?.[item.id] && <button type="button" disabled={busy || !!answers[item.id]}
              onClick={() => setAnswers({ ...answers, [item.id]: open.previous_answers![item.id].answer })}>
              Review answer from version {open.previous_answers[item.id].version}
            </button>}
          </div>)}
      {open.state === 'clarification_required' && <button type="button"
        disabled={busy || !Object.values(answers).some((answer) => answer.trim())} onClick={() => void send('clarify', {
          request_id: crypto.randomUUID(), version: open.version,
          answers: Object.fromEntries(Object.entries(answers).filter(([, answer]) => answer.trim())),
        })}>Save clarification</button>}
      {open.state === 'ready_for_planning' && <button type="button" disabled={busy}
        onClick={() => void send('propose', { proposal_id: crypto.randomUUID(), version: open.version })}>Propose plan</button>}
      {(['clarification_required', 'ready_for_planning'].includes(open.state) ||
        (open.state === 'admitted' && (open.execution?.graph_open || ['queued', 'running'].includes(open.execution?.state ?? '')))) && <button type="button" disabled={busy}
        onClick={() => { if (window.confirm('Cancel this saved objective?')) void send('cancel'); }}>Cancel objective</button>}
      {open.intake && ['ready_for_planning', 'clarification_required'].includes(open.state) && !launch?.job && <details>
        <summary>Revise objective or add an exact source</summary>
        <details>
          <summary>Edit all constraints, outputs and references</summary>
          <p>Saving this version replaces the whole intake. Previous reviews stay in history.</p>
          <label>Full objective JSON<textarea rows={14} disabled={busy}
            value={contract ?? JSON.stringify(open.intake, null, 2)}
            onChange={(event) => setContract(event.target.value)} /></label>
          <button type="button" disabled={busy || !contract} onClick={() => {
            try {
              const intake = JSON.parse(contract ?? '');
              if (!intake || typeof intake.instructions !== 'string') throw Error();
              void send('revise', { request_id: crypto.randomUUID(), version: open.version, intake });
            } catch {
              setNotice('Enter a JSON object with objective instructions.');
            }
          }}>Save full revision</button>
          <button type="button" disabled={busy} onClick={() => setContract(undefined)}>Discard JSON edits</button>
        </details>
        <label>Revised instructions<textarea maxLength={2400} value={revisionText ?? open.intake.instructions}
          onChange={(event) => setRevisionText(event.target.value)} disabled={busy} /></label>
        <label>Source type<select disabled={busy || !!source.retrieval} value={source.kind} onChange={(event) => setSource({ ...source, kind: event.target.value })}>
          <option value="document">Document chunk</option><option value="memory">Memory</option>
          {['artifact', 'image', 'video', 'audio', 'attachment', 'image_extraction', 'audio_extraction', 'video_extraction'].map(kind => <option key={kind} value={kind}>{kind}</option>)}
          <option value="released_evidence">Released evidence</option><option value="workflow">Released workflow evidence</option>
        </select></label>
        <button type="button" disabled={busy} onClick={() => void send('source_options')}>Find artifacts, uploads and released extractions</button>
        <label>Find document evidence<input disabled={busy} maxLength={256} value={query}
          onChange={event => { setOptions([]); setQuery(event.target.value); }} /></label>
        <label>Collection (optional)<input disabled={busy} maxLength={80} value={collection}
          onChange={event => { setOptions([]); setCollection(event.target.value); }} /></label>
        <select disabled={busy} aria-label="Private retrieval method" value={method}
          onChange={event => { setOptions([]); setMethod(event.target.value); }}>
          <option value="text">Full text</option><option value="vector">Local semantic</option><option value="hybrid">Hybrid</option>
        </select>
        <button type="button" disabled={busy || !query.trim()} onClick={() => {
          if (method !== 'text' && !window.confirm('Embed this query using the registered local model?')) return;
          void send('source_options', { discovery: { method, query, collection: collection || null, version: open.version, confirmed: true } });
        }}>Find exact citations</button>
        {options.map(item => <button type="button" key={item.id + item.version + item.ordinal} disabled={busy}
          onClick={() => setSource({ ...item, ordinal: item.ordinal?.toString() ?? '' })}>
          {item.retrieval && item.retrieval.method + ' · '}{item.kind} · {item.id} · {item.version} {item.ordinal !== undefined && ' · chunk ' + item.ordinal}</button>)}
        {source.retrieval && <p role="status">
          Selected {source.retrieval.method} citation · {source.id} · chunk {source.ordinal}. Save a revision to attach it.{' '}
          <button type="button" disabled={busy} onClick={() => setSource({ kind: 'document', id: '', version: '', digest: '', ordinal: '' })}>
            Clear selected citation
          </button>
        </p>}
        <p>Video extractions contain sampled evidence only. Media tokens identify a storage version. Processing still requires a separate operation review.</p>
        <label>Exact source ID<input disabled={busy || !!source.retrieval} maxLength={36} value={source.id}
          onChange={(event) => setSource({ ...source, id: event.target.value.trim().toLowerCase() })} /></label>
        <label>Source version<input disabled={busy || !!source.retrieval} maxLength={128} value={source.version}
          onChange={(event) => setSource({ ...source, version: event.target.value.trim() })} /></label>
        <label>Source digest<input disabled={busy || !!source.retrieval} maxLength={64} value={source.digest}
          onChange={(event) => setSource({ ...source, digest: event.target.value.trim().toLowerCase() })} /></label>
        {source.kind === 'document' && <label>Chunk ordinal<input type="number" min={0} max={511}
          disabled={busy || !!source.retrieval} value={source.ordinal} onChange={(event) => setSource({ ...source, ordinal: event.target.value })} /></label>}
        <button type="button" disabled={busy || contract !== undefined || Object.values(answers).some(Boolean) ||
            (!revisionText?.trim() && !source.id)} onClick={() => {
          const existing = open.intake!.sources ?? [];
          const sources = source.id ? [...existing, { ...source,
            ordinal: source.kind === 'document' && source.ordinal !== '' ? Number(source.ordinal) : undefined,
          }] : existing;
          void send('revise', { request_id: crypto.randomUUID(), version: open.version,
            intake: { ...open.intake, instructions: revisionText ?? open.intake!.instructions, sources } });
        }}>Save objective revision</button>
      </details>}
      {open.answer_history_notice && <p role="status">{open.answer_history_notice}</p>}
      {!!open.answer_history?.length && <details>
        <summary>Saved clarification answers</summary>
        {open.answer_history.map((item, index) => <div key={index}>
          <p>Revision {item.version} · {item.active ? 'In use' : 'Earlier answer'}</p>
          <p>{item.question}</p>
          <p style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{item.answer}</p>
        </div>)}
      </details>}
      {open.intake_history?.map((entry) => <details key={entry.request_id}>
        <summary>Previous objective revision {entry.previous_version}</summary>
        <p>{entry.intake?.instructions ?? 'Objective text unavailable'}</p>
      </details>)}
      {evaluations.filter((evaluation) => evaluation.state !== 'completed').map((evaluation) =>
        <div key={evaluation.proposal_id}>
          <p>Planning evaluation · {label(evaluation.state)}</p>
          {evaluation.retryable && evaluation.intake_version === open.version && open.state === 'ready_for_planning' &&
            <button type="button" disabled={busy} onClick={() => void send('propose', {
              proposal_id: evaluation.proposal_id, version: evaluation.intake_version,
            })}>Resume planning evaluation</button>}
        </div>)}
      {proposals.map((proposal) => <details key={proposal.id}>
        <summary>Plan {proposal.revision} · {label(proposal.state)}{proposal.plan ? ' · ' + label(proposal.plan.strategy) : ''}</summary>
        {proposal.plan && <>
          {proposal.state === 'accepted' && proposal.intake_version === open.version && proposal.evidence_summary &&
            <p><strong>{proposal.evidence_summary}</strong></p>}
          {proposal.review_notes && <details><summary>Assignments, evidence and authorization</summary>
            <ul>{proposal.review_notes.map((note, i) => <li key={i}>{note}</li>)}</ul>
            {proposal.compaction_action && proposal.state === 'awaiting_review' &&
              open.state === 'ready_for_planning' && proposal.intake_version === open.version &&
              <button type="button" disabled={busy || contract !== undefined || revisionText !== undefined || !!source.id}
                onClick={() => {
                  if (window.confirm('Save this evidence change as a new revision? Review clarification answers again and propose a new plan.')) {
                    void send('apply_compaction', { version: open.version, request_id: crypto.randomUUID(),
                      proposal_id: proposal.id, digest: proposal.digest, confirmed: true });
                  }
                }}>{proposal.compaction_action}</button>}
          </details>}
          <ul>{proposal.plan.requirements.map((item) => <li key={item.id}>{item.outcome} · {item.completion}</li>)}</ul>
          <ul>{proposal.plan.tasks.map((task) => <li key={task.id}>{task.id} covers {task.deliverables.join(', ')}
            {task.after.length ? ' after ' + task.after.join(', ') : ''}</li>)}</ul>
          <p>Local text {label(proposal.plan.capabilities.local_text)} · Gemini {label(proposal.plan.capabilities.gemini)}</p>
          {proposal.plan.local_token_budget && <p>
            Objective ceilings · {proposal.plan.local_token_budget.input_ceiling} input tokens ·{' '}
            {proposal.plan.local_token_budget.output_ceiling} output tokens ·{' '}
            {proposal.plan.local_token_budget.specialist_output_ceiling} for specialists
          </p>}
          {proposal.plan.recommended_route && <p>Recommended for review · {proposal.plan.recommended_route.model} ·
            {label(proposal.plan.recommended_route.reason)}</p>}
          {proposal.plan.capabilities.registry && <details><summary>Observed capabilities and execution limits</summary>
            <pre>{JSON.stringify(proposal.plan.capabilities, null, 2)}</pre></details>}
          {proposal.plan.route_graph && <details><summary>Exact downstream requests · separate approvals required</summary>
            <pre>{JSON.stringify(proposal.plan.route_graph.tasks, null, 2)}</pre></details>}
          {proposal.plan.tasks.map(task => <p key={task.id}>{task.id} · {task.action} · {label(task.authorization ?? "review required")}</p>)}
          {proposal.plan.routes.map((route, index) => <p key={index}>{route.model} · {label(route.state)} · {route.reason}
            {route.input_tokens !== null ? ' · ' + route.input_tokens + ' measured input tokens' : ''} · {route.output_ceiling} output ceiling</p>)}
          {proposal.plan.hosted_routes?.map((route, index) => <p key={index}>{route.model} · {label(route.state)} · {route.reason}
            {route.reserved_token_ceiling !== undefined ? ' · ' + route.reserved_token_ceiling + ' proposed token ceiling' : ''}</p>)}
          {proposal.plan.sources?.map((source) => <p key={source.kind + source.id + (source.ordinal ?? '')}>
            {label(source.kind)} {source.id} · {label(source.state)}</p>)}
          {proposal.plan.blockers.length > 0 && <ul>{proposal.plan.blockers.map((blocker) => <li key={blocker}>{label(blocker)}</li>)}</ul>}
        </>}
        {proposal.state === 'accepted' && proposal.intake_version === open.version && proposal.plan &&
          proposal.plan.blockers.length === 0 && open.state === 'ready_for_planning' &&
          <button type="button" disabled={busy} onClick={() => void send('launch_preview', {
            proposal_id: proposal.id, digest: proposal.digest, seconds: proposal.plan?.deterministic ? 300 : proposal.plan?.strategy === "direct" ? 60 : 180,
          })}>Review exact execution</button>}
        {launch?.proposal_id === proposal.id && launch.digest === proposal.digest &&
          proposal.intake_version === open.version && proposal.state === 'accepted' &&
          (launch.job || (open.state === 'ready_for_planning' && proposal.plan?.blockers.length === 0)) && <div>
          {launch.job ? <p role="status">Objective job {launch.job.id} · {label(launch.job.state)} · deadline {launch.job.deadline}</p> : <>
            <p>{launch.prompt}</p>
            {launch.routes.length === 0 && <p>No reviewed route is currently available.</p>}
            {launch.routes.map((route) => <div key={route.decision}>
              <p>{route.model} · {route.processor} · {route.input_tokens} {route.transfer ? "input token upper bound" : "measured input tokens"} · {route.output_ceiling} output ceiling</p>
              {route.transfer && <pre>{route.transfer}</pre>}
              <button type="button" disabled={busy} onClick={() => {
                if (route.transfer && !window.confirm('Transfer this exact request to Gemini?')) return;
                if (window.confirm('Authorize this exact request on ' + route.model + '?')) {
                  void send('launch', { proposal_id: proposal.id, digest: proposal.digest, decision: route.decision,
                    seconds: launch.seconds, confirmed: true, transfer_confirmed: Boolean(route.transfer) });
                }
              }}>{route.transfer ? 'Review Gemini transfer and execution' : 'Authorize local execution'}</button>
            </div>)}
          </>}
        </div>}
        {proposal.state === 'awaiting_review' && proposal.intake_version === open.version &&
          open.state === 'ready_for_planning' &&
          (['accept', 'reject'] as const).filter(op => op === 'reject' || proposal.plan?.blockers.length === 0).map((operation) => <button key={operation} type="button" disabled={busy} onClick={() => {
            if (window.confirm(operation === 'accept' ? 'Accept this plan for review history? Execution requires separate authorization.' : 'Reject this plan?')) {
              void send(operation, { proposal_id: proposal.id, digest: proposal.digest,
                version: proposal.intake_version, confirmed: true });
            }
          }}>{operation === 'accept' ? 'Accept plan' : 'Reject plan'}</button>)}
      </details>)}
      {['ready_for_planning', 'clarification_required'].includes(open.state) && <fieldset
        disabled={busy || revisionText !== undefined || contract !== undefined || !!source.id || Object.values(answers).some(Boolean)}>
        <legend>Sandbox run</legend>
        {!open.tool_review && open.tool_run_blocker && <p>{open.tool_run_blocker}</p>}
        <button type="button" onClick={() => void send('review_tools', { version: open.version })}>
          {open.tool_review ? 'Refresh sandbox run' : 'Review inputs, permissions and run status'}
        </button>
        {runId && <button type="button" disabled={busy} onClick={() => setToolPause(toolPause ? undefined : 'paused')}>
          {toolPause ? 'Resume sandbox updates' : 'Pause sandbox updates'}
        </button>}
        {runId && toolPause === 'error' && <p role="alert">Last known sandbox state shown. Refresh to reconnect.</p>}
        {open.tool_review && <ToolRunReview review={open.tool_review} version={open.version} send={send} openDraft={target => {
          if (pending.current || !uuid.test(target)) return;
          setId(target); setView(undefined); setProposals([]); setEvaluations([]); setAnswers({});
          void send('read', {}, target);
        }} />}
      </fieldset>}
      <LocalRoute planning={busy} propose={() => void send('propose', {
        proposal_id: crypto.randomUUID(), version: open.version,
      })} key={'route:' + workspace + ':' + id + ':' + open.version} workspace={workspace} objective={id} version={open.version} />
      <SandboxPermission key={workspace} workspace={workspace} />
      {open.intake && ['ready_for_planning', 'clarification_required'].includes(open.state) &&
        <ObjectiveResults key={'results:' + workspace + ':' + id + ':' + open.version}
          workspace={workspace} objective={id} version={open.version} />}
    </>}
  </details>;
}

function EvidenceAssignments({ review, disabled, save }: {
  review: EvidenceReview; disabled: boolean; save: (targets: string[]) => void;
}) {
  const [choices, setChoices] = useState(() => review.sources.map(source => source.selected));
  const complete = choices.every(id => review.targets.some(target => target.id === id));
  const changed = choices.some((id, index) => id !== review.sources[index].selected);
  return <fieldset disabled={disabled}>
    <legend>Assign evidence to local outputs</legend>
    <p>Only the selected output receives each original source. Other steps can use released results.
      Saving creates a revision without running it. Review any prior clarification answers again.</p>
    {review.sources.map((source, index) => <label key={source.label}>{source.label}
      <select value={choices[index]} onChange={event => {
        const next = choices.slice();
        next[index] = event.target.value;
        setChoices(next);
      }}>
        <option value="">Choose a required output</option>
        {review.targets.map(target => <option key={target.id} value={target.id}>{target.label}</option>)}
      </select>
    </label>)}
    <button type="button" disabled={!complete || !changed} onClick={() => save(choices)}>Save evidence assignments</button>
  </fieldset>;
}

type ObjectiveArtifact = {
  plan_id: string; version: number; content_digest: string; steps_total?: number; steps_succeeded?: number;
  steps_failed?: number; steps_skipped?: number;
  objective_version?: number; required_total?: number; required_succeeded?: number;
  id: string; title: string; status: string; content: unknown; created_at: string; receipt?: string };

function ObjectiveResults({ workspace, objective, version }: { workspace: string; objective: string; version: number }) {
  const [items, setItems] = useState<ObjectiveArtifact[]>();
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState(false);
  const active = useRef<AbortController | null>(null);
  useEffect(() => () => { active.current?.abort(); }, []);

  async function refresh(item?: ObjectiveArtifact) {
    if (active.current) return;
    if (item && !window.confirm('Publish this saved result and record an immutable receipt?')) return;
    const controller = new AbortController();
    active.current = controller;
    setLoading(true);
    setError(false);
    if (!item) setItems(undefined);
    try {
      const response = await fetch('/api/ai/objective-results', {
        method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ workspace_id: workspace, objective_id: objective, version,
          operation: item ? 'publish' : 'read', artifact_id: item?.id,
          artifact_version: item?.version, content_digest: item?.content_digest }),
      });
      if (!response.ok) throw Error();
      const rows = await response.json();
      if (item) {
        if (rows.id !== item.id || typeof rows.receipt !== 'string') throw Error();
        setItems(current => current?.map(row => row.id === item.id
          ? { ...row, status: 'published', receipt: rows.receipt } : row));
        return;
      }
      if (!Array.isArray(rows)) throw Error();
      setItems(rows);
    } catch {
      if (!controller.signal.aborted) setError(true);
    } finally {
      active.current = null;
      setLoading(false);
    }
  }

  return <section aria-label="Autonomous results" aria-busy={loading}>
    <button type="button" disabled={loading} onClick={() => void refresh()}>
      {loading ? 'Loading results…' : items ? 'Refresh results' : 'View autonomous results'}
    </button>
    {error && <p role="alert">Could not confirm the result. Refresh before retrying.</p>}
    {items?.length === 0 && <p role="status">No saved results for this objective yet.</p>}
    {!!items?.length && <p>Recent results across plans for this objective. Publication records a receipt for one result.</p>}
    {items?.map(item => <details key={item.id}>
      <summary>{item.title} · {item.status} · {new Date(item.created_at).toLocaleString()}</summary>
      <p>Plan <code>{item.plan_id}</code> · result version {item.version}</p>
      <p>Objective revision {item.objective_version ?? 'unconfirmed'}
        {item.objective_version !== undefined && item.objective_version !== version && ' · Historical result'}
      </p>
      {item.required_total !== undefined && <p>{item.required_succeeded} of {item.required_total} required steps succeeded.</p>}
      {item.steps_total !== undefined && <p>{item.steps_succeeded} of {item.steps_total} linked steps succeeded.
        {item.steps_failed !== undefined && <> {item.steps_failed} failed · {item.steps_skipped} skipped.</>}
      </p>}
      <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
        {JSON.stringify(item.content, null, 2)}
      </pre>
      {item.status === 'draft' && (item.objective_version === undefined || item.objective_version === version) &&
        <button type="button" disabled={loading || error}
        onClick={() => void refresh(item)}>Publish result</button>}
      {item.receipt && <p role="status">Publication receipt <code style={{ overflowWrap: 'anywhere' }}>{item.receipt}</code></p>}
    </details>)}
  </section>;
}

function ToolRunReview({ review, version, send, openDraft }: {
  openDraft: (id: string) => void;
  review: NonNullable<Intake['tool_review']>; version: number;
  send: (operation: string, fields: Record<string, unknown>) => Promise<void>;
}) {
  function privateCopy(item: CopyTarget) {
    return <>
      {item.studio_notice && <p>{item.studio_notice}</p>}
      {item.studio_copy && <>
        <p>{item.studio_copy.title} · {item.studio_copy.bytes} bytes</p>
        {item.studio_copy.saved ? <p role="status">Saved privately in Studio under Objectives.</p> :
          <button type="button" onClick={() => change('Keep this private copy in Studio after the result expires?',
            'save_tool_result', { artifact_id: item.id, digest: item.studio_copy?.digest })}>
            Save private copy to Studio
          </button>}
      </>}
    </>;
  }
  const offer = review.remaining;
  function change(message: string, operation: string, fields: Record<string, unknown>) {
    if (window.confirm(message)) void send(operation, { ...fields, version, confirmed: true });
  }
  return <>
    {review.receipt && <p role="status">{review.receipt}</p>}
    <p role="status">{review.summary}</p>
    {review.queue_notice && <p role="status">{review.queue_notice}</p>}
    {review.dispatch_notice && <p role="status">{review.dispatch_notice}</p>}
    {review.activity && <section aria-label="Current execution">
      <p>{review.activity.summary}</p>
      {!!review.activity.impact?.length && <>
        <h4>Dependency impact</h4>
        <ul>{review.activity.impact.map(line => <li key={line}>{line}</li>)}</ul>
      </>}
      <details>
        <summary>Assignments and resource use</summary>
        <p>Plan <code>{review.activity.plan}</code></p>
        <p>{review.activity.timing}</p>
        <p>{review.activity.usage}</p>
        {!!review.activity.performance?.length && <>
          <h4>Time and agent usage</h4>
          <ul>{review.activity.performance.map(line => <li key={line}>{line}</li>)}</ul>
        </>}
        <ol>{review.activity.steps.map(step => <li key={step}>{step}</li>)}</ol>
        <h4>Queue history</h4>
        <ol>{review.activity.events.map((event, i) => <li key={i}>{event}</li>)}</ol>
      </details>
    </section>}
    {review.original && <section aria-label="Original objective">
      <p>Original objective <code>{review.original.id}</code></p>
      <p style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{review.original.overview}</p>
      <button type="button" onClick={() => review.original && openDraft(review.original.id)}>Open original objective</button>
    </section>}
    {offer && (offer.draft ? <section aria-label="Recovery overview">
      <p>Recovery draft <code>{offer.draft}</code></p>
      {offer.overview && <p style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{offer.overview}</p>}
      {offer.report && offer.overview && privateCopy(offer.report)}
      <button type="button" onClick={() => offer.draft && openDraft(offer.draft)}>Open recovery draft</button>
    </section> : <details>
      <summary>Review unsent work</summary>
      <p>Completed outputs stay on this objective. Saving a draft starts no work.</p>
      {offer.notice && <p>{offer.notice}</p>}
      {offer.steps?.map(step => <pre key={step} style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{step}</pre>)}
      <button type="button" onClick={() => change('Save only these steps for separate review?', 'save_remaining',
        { plan_id: offer.plan, digest: offer.digest })}>Save recovery draft</button>
    </details>)}
    {review.results?.map(item => <article key={item.id} style={{ overflowWrap: 'anywhere' }}>
      <h4>{item.title} · {item.status}</h4>
      <p style={{ whiteSpace: 'pre-wrap' }}>{item.answer}</p>
      {privateCopy(item)}
      {item.receipt && <p>Publication receipt <code>{item.receipt}</code></p>}
      {item.publishable && <button type="button" onClick={() => change(
        'Publish this result in the workspace for revision ' + version + '?', 'publish_tool_result',
        { artifact_id: item.id, plan_id: item.plan, artifact_version: item.version, digest: item.digest }
      )}>Publish this result</button>}
    </article>)}
    {review.timeline && <ol aria-label="Sandbox step history">
      {review.timeline.map(event => <li key={event}>{event}</li>)}
    </ol>}
    <p>{review.capacity}</p>
    {review.blocker && <p>{review.blocker}</p>}
    {review.permission_review ? <section aria-label="Permissions by step">
      <h4>Permissions by step</h4>
      <ul>{review.permission_review.map(line => <li key={line}>{line}</li>)}</ul>
    </section> : review.steps.length > 0 && <p>Unavailable optional steps and their dependents may be skipped.</p>}
    {review.steps.map((step, index) => <pre key={index} style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{step}</pre>)}
    {review.permissions.map(permission => <div key={permission.name}>
      <p>{permission.label}</p>
      {permission.impact && <p>{permission.impact}</p>}
      {review.owner && permission.digest && <button type="button" onClick={() => change(
        (permission.active ? 'Revoke ' : 'Allow for one hour · ') + permission.name + ' across this workspace?',
        'tool_permission', { capability: permission.name, enabled: !permission.active, digest: permission.digest },
      )}>{permission.active ? 'Revoke workspace permission' : 'Allow across workspace for one hour'}</button>}
    </div>)}
    {review.digest && <button type="button" onClick={() => change(
      'Authorize these operations once for saved revision ' + version + '?', 'queue_tools', { digest: review.digest },
    )}>Queue tool run</button>}
    {review.request_id && <button type="button" onClick={() => change(
      'Stop the tool run for revision ' + review.request_version + '?', 'stop_tools',
      { request_id: review.request_id, request_version: review.request_version },
    )}>Cancel tool run</button>}
  </>;
}

function SandboxPermission({ workspace }: { workspace: string }) {
  const [tool, setTool] = useState('text_stats');
  const [pending, setPending] = useState(false);
  const [notice, setNotice] = useState('');
  async function change(enabled: boolean) {
    if (!window.confirm((enabled ? 'Allow ' : 'Revoke ') + tool +
        ' for authorized autonomous jobs across this workspace' + (enabled ? ' for one hour?' : '?'))) return;
    setPending(true);
    setNotice('');
    try {
      const response = await fetch('/api/ai/objective-run', {
        method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ operation: 'permission', workspace_id: workspace, capability: tool, enabled }),
      });
      if (response.status === 403) return setNotice('Only workspace owners can change permissions.');
      if (!response.ok) throw Error();
      const result = await response.json();
      setNotice(enabled ? 'Permission granted until ' + new Date(result.expires_at).toLocaleString()
        : 'Permission revoked for future dispatches.');
    } catch {
      setNotice('Permission change could not be confirmed.');
    } finally {
      setPending(false);
    }
  }
  return <details>
    <summary>Workspace sandbox permissions</summary>
    <p>Owners can authorize a tool for all eligible workspace jobs. The worker must also support it.</p>
    <label>Tool <select disabled={pending} value={tool}
      onChange={event => { setTool(event.target.value); setNotice(''); }}>
      <option value="text_stats">Text statistics</option>
      <option value="sha256">SHA-256 digest</option>
      <option value="line_diff">Line comparison</option>
    </select></label>
    <button type="button" disabled={pending} onClick={() => void change(true)}>Allow for one hour</button>
    <button type="button" disabled={pending} onClick={() => void change(false)}>Revoke</button>
    <p role="status">{notice}</p>
  </details>;
}

function WorkerAvailability({ workspace }: { workspace: string }) {
  const [revision, setRevision] = useState(0);
  const [status, setStatus] = useState('');
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    let timer: number | undefined;
    let active: AbortController | undefined;
    async function refresh() {
      window.clearTimeout(timer);
      active?.abort();
      if (document.hidden) return;
      const controller = new AbortController();
      active = controller;
      setLoading(true);
      try {
        const response = await fetch('/api/ai/worker-availability', {
          method: 'POST', cache: 'no-store', signal: controller.signal,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ workspace_id: workspace }),
        });
        if (!response.ok) throw Error();
        const value = await response.json();
        if (controller.signal.aborted) return;
        const time = new Date(value.observed_at).toLocaleTimeString();
        setStatus('Worker hosts at ' + time + ' · ' + value.ready_workers + ' ready · ' + value.busy_workers + ' busy. No capacity reserved.');
      } catch {
        if (!controller.signal.aborted) setStatus('Could not load worker status. Try refreshing.');
      } finally {
        if (!controller.signal.aborted) {
          setLoading(false);
          timer = window.setTimeout(refresh, 30000);
        }
      }
    }
    void refresh();
    document.addEventListener('visibilitychange', refresh);
    return () => {
      document.removeEventListener('visibilitychange', refresh);
      window.clearTimeout(timer);
      active?.abort();
    };
  }, [workspace, revision]);

  return <section aria-label="Worker availability" aria-busy={loading}>
    <span role="status">{status || 'Checking worker availability…'}</span>{' '}
    <button type="button" disabled={loading} onClick={() => setRevision(value => value + 1)}>
      Refresh workers
    </button>
  </section>;
}

type LocalRunStatus = { id: string; state: string; cancel_requested?: boolean; text?: string };

function LocalRoute({ workspace, objective, version, propose, planning }: {
  workspace: string; objective: string; version: number; propose: () => void; planning: boolean;
}) {
  const [needsPlan, setNeedsPlan] = useState(false);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [token, setToken] = useState('');
  const [run, setRun] = useState<LocalRunStatus>();
  const [transition, setTransition] = useState<{ id: string, deadline: number }>();
  const [suggestion, setSuggestion] = useState<{ name: string, token: string }>();
  const [paused, setPaused] = useState(false);
  const active = useRef<AbortController | null>(null);
  const storage = 'thinkframe.local-run.' + workspace + '.' + objective + '.' + version;
  const running = run?.state === 'queued' || run?.state === 'running';

  useEffect(() => {
    try {
      const id = sessionStorage.getItem(storage);
      if (id?.length === 36) setRun({ id, state: 'restoring' });
    } catch { /* Private browsing can disable session storage. */ }
    return () => { active.current?.abort(); };
  }, [storage]);

  async function send(operation: 'preview' | 'dispatch' | 'read' | 'cancel' | 'history' | 'releases' | 'prepare' | 'transition' | 'cancel_switch') {
    if (active.current) return;
    if (operation === 'cancel_switch' && (!transition ||
        !window.confirm('Cancel this pending switch and request the previous model?'))) return;
    if (operation === 'prepare' && (!suggestion || !window.confirm(
      'Switch the shared listener to ' + suggestion.name + '? Active requests will drain. Queued jobs pinned to the previous model may be interrupted.'
    ))) return;
    setSuggestion(undefined);
    if (operation === 'prepare') setToken('');
    if (operation === 'dispatch' && (!token || !window.confirm(
      'Run the instructions from saved revision ' + version + ' on the checked local model and save the answer?'
    ))) return;
    const controller = new AbortController();
    active.current = controller;
    setBusy(true);
    if (operation === 'preview') {
      setToken('');
      setMessage('Checking the approved local listener…');
    }
    try {
      const response = await fetch('/api/ai/model-route', {
        method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ workspace_id: workspace, objective_id: objective, operation,
          id: run?.id, transition_id: transition?.id, objective_version: version, confirmed: operation === 'cancel_switch' || undefined, ...(['prepare', 'dispatch'].includes(operation) ? { confirmed: true,
            route_token: operation === 'prepare' ? suggestion?.token : token } : {}) }),
      });
      if (response.status === 409 && (operation === 'preview' || operation === 'dispatch')) {
        setToken('');
        setMessage('The saved revision or available model changed. Refresh the objective and check again.');
        return;
      }
      if (!response.ok) throw Error();
      const result = await response.json();
      if (controller.signal.aborted) return;
      if (operation === 'preview') {
        if (result.objective_version !== version) return setMessage('Refresh the objective to load its latest revision.');
        setSuggestion(result.suggestion);
        setNeedsPlan(result.plan_required === true);
        setToken(result.dispatch_allowed ? result.route_token : '');
        setMessage((result.active_model ? result.active_model + ' (' + result.active_revision + ') · ' : '') + result.engine + ' · ' + result.device.toUpperCase() + ' · ' +
          result.input_tokens + ' input + ' + result.output_reserved + ' output tokens within a ' +
          result.context_limit + ' token context. ' + (result.dispatch_allowed
            ? 'Capacity will be checked again at execution.'
            : result.plan_required
              ? 'This estimate covers the instructions only. Prepare a plan to measure sources, dependencies and specialist budgets.'
              : 'Direct execution requires a plain text objective and an enabled durable local worker.'));
      } else if (operation === 'prepare') {
        setTransition({ id: result.transition_id, deadline: Date.now() + 240000 });
        setMessage('Switch requested. Waiting for the local listener…');
      } else if (operation === 'cancel_switch') {
        setTransition(undefined);
        setMessage('Cancellation requested. Check model fit after the listener settles.');
      } else if (operation === 'transition') {
        const notices: Record<string, string> = {
          requested: 'Waiting for the supervisor…', draining: 'Waiting for active requests to finish…',
          loading: 'Loading the selected model…', ready: 'Model ready. Check fit again before running.',
          restored: 'The switch failed. The previous model is selected.',
          superseded: 'The selection or objective changed. Check model fit again.',
          failed: 'The listener could not confirm the switch. Check model fit before retrying.',
        };
        if (!['requested', 'draining', 'loading'].includes(result.state)) setTransition(undefined);
        setMessage(notices[result.state]);
      } else if (operation === 'history') {
        const attempts = result.attempts.map((row: { attempt: number, expired: boolean, published: boolean }) =>
          'Attempt ' + row.attempt + ' · ' + (row.published ? 'selection published' :
            row.expired ? 'lease expired without confirmation' : 'worker preparing selection'));
        setMessage((attempts.join('. ') || 'No worker switch recorded') + '. ' +
          (result.bound ? 'The listener profile was bound to this run.' : 'No listener profile bound yet.'));
      } else if (operation === 'releases') {
        setMessage(result.length ? result.map((row: { attempt: number, device: string, released: string, reason: string }) =>
          'Attempt ' + row.attempt + ' · ' + row.device.toUpperCase() + ' reservation released ' +
          new Date(row.released).toLocaleString() + ' (' + row.reason.replaceAll('_', ' ') + ').'
        ).join(' ') + ' Physical memory reclamation is unverified.' : 'No reservation release has been recorded yet.');
      } else if (operation === 'cancel') {
        setMessage('Checking cancellation status…');
        setRun(current => current && { ...current, state: 'restoring' });
        setPaused(false);
      } else {
        if (operation === 'dispatch') {
          setToken('');
          try { sessionStorage.setItem(storage, result.id); } catch { /* Keep the in-memory receipt. */ }
        }
        setRun(operation === 'dispatch' ? { id: result.id, state: 'restoring' } : result);
        setPaused(false);
        setMessage('');
      }
    } catch {
      if (!controller.signal.aborted) {
        if (operation === 'transition') setTransition(undefined);
        setPaused(true);
        if (operation === 'dispatch') setToken('');
        setMessage(operation === 'dispatch' ? 'Submission outcome unknown. Check local run history before submitting again.'
          : 'Could not confirm the current model or run status. Check access and try again.');
      }
    } finally {
      active.current = null;
      setBusy(false);
    }
  }

  useEffect(() => {
    if (paused || busy || (!running && run?.state !== 'restoring')) return;
    const timer = window.setTimeout(() => void send('read'), run?.state === 'restoring' ? 0 : 3000);
    return () => window.clearTimeout(timer);
  }, [run, paused, busy, running, workspace, objective, version]);

  useEffect(() => {
    if (!transition || busy) return;
    if (Date.now() >= transition.deadline) {
      setTransition(undefined);
      setMessage('Status monitoring timed out. Check model fit before requesting another switch.');
      return;
    }
    const timer = window.setTimeout(() => void send('transition'), 2500);
    return () => window.clearTimeout(timer);
  }, [transition, busy, workspace, objective, version]);

  return <section aria-label="Local model execution">
    {!transition && !running && run?.state !== 'restoring' &&
      <button type="button" disabled={busy} onClick={() => void send('preview')}>Check local model fit</button>}
    {suggestion && <button type="button" disabled={busy} onClick={() => void send('prepare')}>
      Load recommended model · {suggestion.name}
    </button>}
    {transition && <button type="button" disabled={busy} onClick={() => void send('cancel_switch')}>
      Cancel pending model switch
    </button>}
    {needsPlan && !transition && <button type="button" disabled={planning || busy}
      onClick={() => { setNeedsPlan(false); propose(); }}>Prepare a plan for review</button>}
    {token && <button type="button" disabled={busy} onClick={() => void send('dispatch')}>Run on local model</button>}
    <p role="status">{message}</p>
    {run && <>
      <p role="status">Local run · {run.cancel_requested && running ? 'Cancellation requested' : run.state.replaceAll('_', ' ')}</p>
      <code>{run.id}</code>
      <button type="button" disabled={busy} onClick={() => void send('history')}>Check model handoff</button>
      <button type="button" disabled={busy} onClick={() => void send('read')}>Refresh local result</button>
      {running && !run.cancel_requested &&
        <button type="button" disabled={busy} onClick={() => void send('cancel')}>Cancel local run</button>}
      {!running && run.state !== 'restoring' &&
        <button type="button" disabled={busy} onClick={() => void send('releases')}>Check resource release</button>}
      {run.text && <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{run.text}</pre>}
    </>}
  </section>;
}
