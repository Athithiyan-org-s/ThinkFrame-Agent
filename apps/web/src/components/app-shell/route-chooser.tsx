'use client';

import { useEffect, useRef, useState } from 'react';
import NeuralExecutionStatus from './neural-execution-status';
import { type NeuralExecutionFacts } from '@/lib/workflows';
import RootResourcePanel from './root-resource-panel';
import GraphAdaptationPanel from './graph-adaptation-panel';
import ObjectiveIntakePanel, { SourceReferences } from './objective-intake-panel';

type Item = {
  provider: string;
  model: string;
  state: string;
  reason: string;
  destination?: string;
  deployment?: unknown;
  health?: string;
  context?: number | null;
  remaining?: number;
  slots?: number;
  profile?: unknown;
  allocation?: string;
  prompt?: string;
  decision?: string;
  model_review?: Record<string, unknown>;
  prompt_measurement?: Record<string, unknown>;
  max_output: number;
  input_bound?: number;
  expires?: string;
  context_state?: string;
  context_profile?: {
    engine: string;
    advertised: number;
    configured: number;
    loaded: number;
    effective: number;
    slots: number;
  } | null;
  context_input_bound?: number;
  context_output_reserved?: number;
  context_remaining?: number | null;
  registered_output_ceiling?: number;
};
type MediaRoute = {
  workspace: string;
  model: string;
  revision: string;
  digest: string;
  family: string;
  device: string;
  memory_mib: number;
  [key: string]: unknown;
};
type MediaSource = { title: string; mime: string; size: number; token: string; object: string };
type GraphNode = {
  neural_execution?: NeuralExecutionFacts;
  neural_replacement_reason?: string;
  authorization_status?: string;
  execution_status?: string;
  status_label?: string;
  status_reason?: string | null;
  join_notice?: string;
  join_overflow?: boolean;
  auto_authorized?: boolean;
  grant_revocable?: boolean;
  auto_authorization_state?: string;
  cancellation_requested?: boolean;
  id: string;
  action: string;
  objective: string;
  after: string[];
  max_output: number;
  ready: boolean;
  state: string;
  execution_state?: string;
  pending_continuation?: boolean;
  attempt_erased?: boolean;
  erased_attempt_state?: string | null;
  blocked_reason?: string | null;
  pending_dependencies?: string[];
  uncertain_dependencies?: string[];
  job_id?: string;
  tool?: string;
  input?: string;
  family?: string;
  prompt?: string;
  seed?: number;
  when?: { node: string; field: string; op: string; value?: string };
  dependency_sources?: { node: string; id: string; digest: string; kind: string; excerpt: string }[];
  skipped_dependencies?: string[];
  unavailable_dependencies?: string[];
};
type Report = {
  workspace_id?: string;
  actor_id?: string;
  operation?: string;
  graph_nodes?: string[];
  decision?: string;
  id?: string;
  state?: string;
  graph_digest?: string;
  graph_root?: string;
  graph_node?: string;
  node?: GraphNode;
  signal?: string;
  operation_kind?: string;
  provider?: string;
  grant_digest?: string;
  authorization_state?: string;
  expires_at?: string;
  graph?: Report;
  media_routes?: MediaRoute[];
  media_sources?: MediaSource[];
  caption_sources?: MediaSource[];
  requires_source?: boolean;
  selection?: { route: MediaRoute; source?: MediaSource | null; caption?: MediaSource | null; prompt: string; seed: number; source_sha256?: string | null; caption_sha256?: string | null; execution_contract?: unknown };
  cancellations?: { node: string; job_id: string; state: string }[];
  objective_state?: string;
  graph_revision?: number;
  final_node_id?: string | null;
  objective_waits?: string[];
  authorization_overview?: { state: string; pending_nodes: number; current_grants: number; nodes_requiring_review: number };
  reconciliation_reason?: string | null;
  execution_history_erased?: boolean;
  omitted_work?: boolean;
  synthesis_output_limited?: boolean;
  synthesis_history_unavailable?: boolean;
  missing_citations?: string[];
  citation_review?: string[];
  synthesis_parts?: {manifest_digest?:string;node:string;job_id:string;text:string;finish_reason:string;prompt_tokens:number;completion_tokens:number}[];
  nodes?: GraphNode[];
  routes?: Item[];
  strategy?: string;
  reason?: string;
  recommended?: string;
  capabilities: { name: string; state: string; reason: string }[];
  history: {
    id: string;
    model: string;
    kind: string;
    state: string;
    budget?: { stopped_at?: string; graph_requested?: boolean };
    root_id?: string;
    revision?: number;
    source_id?: string;
    peers?: { id: string }[];
    available_at: string;
    created_at: string;
  }[];
};
type Input = {
  workspace_id: string;
  id: string;
  preference: string;
  objective: string;
  source_id?: string;
  join_released?: boolean;
  graph_outline?: boolean;
  graph_root?: string;
  graph_node?: string;
  graph_digest?: string;
  graph_nodes?: string[];
  max_output: number;
  seconds: number;
  delay?: number;
  aggregate_total_limit?: number;
  media_route?: MediaRoute;
  media_source_token?: string;
  media_caption_source_token?: string;
  media_completion_seconds?: number;
};
export type RouteGraphReport = Report;

export default function RouteChooser({ workspace }: { workspace: string }) {
  const [input, setInput] = useState<Input>();
  const [report, setReport] = useState<Report>();
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState('');
  const [mediaRoute, setMediaRoute] = useState('');
  const [mediaSource, setMediaSource] = useState('');
  const [mediaCaptionSource, setMediaCaptionSource] = useState('');
  const [mediaCompletionSeconds, setMediaCompletionSeconds] = useState(3060);
  const [inferenceConsents, setInferenceConsents] = useState<string[]>([]);
  const [transferConsents, setTransferConsents] = useState<string[]>([]);
  const [grantReceipt, setGrantReceipt] = useState<Report>();
  const activeWorkspace = useRef(workspace);
  const requestSequence = useRef(0);
  const pending = useRef(false);
  activeWorkspace.current = workspace;
  useEffect(() => {
    requestSequence.current += 1;
    pending.current = false;
    setBusy(false);
    setInput(undefined);
    setMediaCompletionSeconds(3060);
    setReport(undefined);
    setStatus('');
    setMediaRoute('');
    setMediaSource('');
    setMediaCaptionSource('');
    setInferenceConsents([]);
    setTransferConsents([]);
    setGrantReceipt(undefined);
    return () => { requestSequence.current += 1; };
  }, [workspace]);
  async function send(payload: Input, operation: string, decision?: string) {
    if (pending.current || payload.workspace_id !== activeWorkspace.current) return;
    const candidate = decision ? report?.routes?.find((item) => item.decision === decision) : undefined;
    const graphModel = !!(decision && payload.graph_root && candidate && ['local', 'gemini'].includes(candidate.provider));
    const review = candidate?.model_review;
    const reviewedSelection = review?.selection as { action?: unknown; prompt?: unknown } | undefined;
    const grantKind = decision && payload.graph_root
      ? report?.operation_kind === 'media' ? 'media' : graphModel ? 'model' : undefined
      : undefined;
    const provider = grantKind === 'media' ? 'local_media' : candidate?.provider;
    if (decision && (operation !== 'submit' || !input || JSON.stringify(input) !== JSON.stringify(payload) ||
        !report || report.id !== payload.id || !report.actor_id ||
        (report.decision !== decision && !candidate) ||
        (payload.graph_root && (report.graph_root !== payload.graph_root || report.graph_node !== payload.graph_node ||
          report.graph_digest !== payload.graph_digest)) ||
        (graphModel && (!review || review.workspace_id !== payload.workspace_id || review.actor_id !== report.actor_id ||
          review.root_id !== payload.graph_root || review.request_id !== payload.id || review.node !== payload.graph_node ||
          review.graph_digest !== payload.graph_digest || reviewedSelection?.action !== candidate?.provider ||
          reviewedSelection?.prompt !== candidate?.prompt)) ||
        (candidate && ['local', 'gemini'].includes(candidate.provider) &&
          (!inferenceConsents.includes(decision) || candidate.provider === 'gemini' && !transferConsents.includes(decision))))) {
      setStatus('Review this exact request and confirm its required permissions before submitting.');
      return;
    }
    const sequence = ++requestSequence.current;
    const expectedActor = report?.workspace_id === payload.workspace_id ? report.actor_id : undefined;
    pending.current = true;
    setBusy(true);
    setStatus('Contacting workspace…');
    setReport(undefined);
    setGrantReceipt(undefined);
    setInferenceConsents([]);
    setTransferConsents([]);
    try {
      const response = await fetch('/api/ai/routes', {
        method: 'POST',
        cache: 'no-store',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          ...payload,
          operation,
          decision,
          ...(grantKind === 'model' && provider === 'gemini' ? { context_transfer_consent: true } : {}),
          consent:
            !!decision || operation === 'stop' || operation === 'bind_graph' ||
            operation === 'cancel_node' || operation === 'cancel_branch' ||
            operation === 'authorize_nodes' || operation === 'revoke_node_authorization',
        }),
      });
      if (!response.ok) throw Error();
      const value = await response.json();
      if (sequence !== requestSequence.current || activeWorkspace.current !== payload.workspace_id) return;
      if (value.id !== payload.id || value.workspace_id !== payload.workspace_id ||
          typeof value.actor_id !== 'string' || (expectedActor && value.actor_id !== expectedActor) ||
          (decision && value.decision !== decision)) throw Error();
      if (operation === 'authorize_nodes' || operation === 'revoke_node_authorization') {
        const selected = operation === 'authorize_nodes' ? payload.graph_nodes : [payload.graph_node];
        if (value.operation !== operation || value.graph_digest !== payload.graph_digest ||
            !Array.isArray(value.nodes) || !selected?.length ||
            !selected.every((id) => value.nodes.some((node: GraphNode) => node.id === id)) ||
            (operation === 'authorize_nodes' && JSON.stringify(value.graph_nodes) !== JSON.stringify(selected)) ||
            (operation === 'revoke_node_authorization' && value.graph_node !== payload.graph_node)) throw Error();
      }
      if (operation === 'cancel_node' || operation === 'cancel_branch') {
        if (value.operation !== operation || value.graph_digest !== payload.graph_digest ||
            value.graph_node !== payload.graph_node || value.state !== 'cancel_requested' ||
            !Array.isArray(value.cancelled_nodes) || !value.cancelled_nodes.includes(payload.graph_node) ||
            value.cancelled_nodes.length > 15 ||
            !value.cancelled_nodes.every((node: unknown) => typeof node === 'string') ||
            new Set(value.cancelled_nodes).size !== value.cancelled_nodes.length ||
            !Array.isArray(value.cancellations) || value.cancellations.length > value.cancelled_nodes.length ||
            !value.cancellations.every((receipt: { node?: string; job_id?: string; state?: string }) =>
              value.cancelled_nodes.includes(receipt.node) && typeof receipt.job_id === 'string' &&
              ['CANCEL_REQUESTED', 'CANCELLED', 'SUCCEEDED', 'FAILED', 'RECONCILIATION_REQUIRED'].includes(receipt.state ?? ''))) throw Error();
        setReport(value);
        setStatus('Cancellation recorded for ' + value.cancelled_nodes.length + ' nodes. Refreshing graph activity.');
        try {
          const refreshed = await fetch('/api/ai/routes', {
            method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ ...payload, operation: 'graph', consent: false,
              graph_root: undefined, graph_node: undefined, graph_digest: undefined, graph_nodes: undefined }),
          });
          if (!refreshed.ok) throw Error();
          const graph = await refreshed.json();
          if (sequence !== requestSequence.current || activeWorkspace.current !== payload.workspace_id) return;
          if (graph.id !== payload.id || graph.workspace_id !== payload.workspace_id ||
              graph.actor_id !== value.actor_id || graph.graph_digest !== payload.graph_digest ||
              graph.state !== 'bound' || !Array.isArray(graph.nodes)) throw Error();
          setInput(payload);
          setReport(graph);
          setStatus('Cancellation recorded. Graph activity is refreshed; in-flight work may still require reconciliation.');
        } catch {
          if (sequence === requestSequence.current && activeWorkspace.current === payload.workspace_id)
            setStatus('Cancellation was confirmed. Graph refresh is unavailable; read the graph again for current execution state.');
        }
        return;
      }
      if (operation === 'stop') {
        setStatus(
          'Stop requested for ' +
            value.id +
            '. Already sent requests still require settlement.',
        );
      } else if (decision && grantKind) {
        const graph = value.graph;
        if (value.operation_kind !== grantKind || value.provider !== provider ||
            value.graph_root !== payload.graph_root || value.graph_node !== payload.graph_node ||
            value.graph_digest !== payload.graph_digest || !/^[a-f0-9]{64}$/.test(value.grant_digest ?? '') ||
            !['authorized', 'revoked', 'expired'].includes(value.authorization_state) ||
            typeof value.expires_at !== 'string' || !graph || graph.id !== payload.graph_root ||
            graph.actor_id !== value.actor_id || graph.workspace_id !== payload.workspace_id || graph.state !== 'bound' ||
            !/^[a-f0-9]{64}$/.test(graph.graph_digest ?? '') || !Array.isArray(graph.nodes) ||
            graph.nodes.length < 2 || graph.nodes.length > 15 ||
            new Set(graph.nodes.map((node: GraphNode) => node.id)).size !== graph.nodes.length ||
            (graph.graph_digest === payload.graph_digest && !graph.nodes.some((node: GraphNode) => node.id === payload.graph_node))) throw Error();
        setGrantReceipt(value);
        setReport(graph);
        setInput({ ...payload, id: payload.graph_root!, graph_root: undefined, graph_node: undefined,
          graph_digest: undefined, media_route: undefined, media_source_token: undefined, media_caption_source_token: undefined });
        setStatus('Exact ' + grantKind + ' authorization confirmed: ' + value.authorization_state + '. Current graph activity is refreshed.');
      } else if (decision) {
        if (value.authorization_state !== undefined) throw Error();
        setStatus(
          'Request ' +
            value.id +
            ' · ' +
            value.state +
            (typeof value.available_at === 'string' ? ' · eligible from ' + value.available_at : '') +
            '. Open the corresponding run history for activity, cancellation and results.',
        );
      } else {
        setInput(payload);
        setReport(value);
        setStatus(
          operation === 'cancel_node' || operation === 'cancel_branch'
            ? 'Cancellation · ' + value.state + ' · ' + (value.cancellations?.length ?? 0) + ' active jobs addressed'
            : value.nodes
              ? 'Graph · ' + value.state
              : value.strategy
                ? 'Proposed strategy · ' + value.strategy + ' · ' + (value.reason ?? value.signal ?? '')
                : 'Current workspace history',
        );
      }
    } catch {
      if (sequence === requestSequence.current && activeWorkspace.current === payload.workspace_id) setStatus(
        'Route unavailable or changed. Read history before submitting another request.',
      );
    } finally {
      if (sequence === requestSequence.current) {
        pending.current = false;
        setBusy(false);
      }
    }
  }
  return (
    <details id="routes">
      <summary>Choose an execution route</summary>
      <ObjectiveIntakePanel key={workspace} workspace={workspace} />
      <p>
        Previewing uses workspace services only. Reviewed graphs support bounded
        sequential dependencies, parallel branches and multi-parent joins.
        Each model, tool or knowledge node has its own exact approval and shares
        the root objective’s resource limits.
      </p>
      <form
        onChange={() => {
          setReport(undefined);
          setStatus('');
        }}
        onSubmit={(event) => {
          event.preventDefault();
          const data = new FormData(event.currentTarget);
          void send(
            {
              workspace_id: workspace,
              id: crypto.randomUUID(),
              objective: String(data.get('objective')),
              preference: String(data.get('preference')),
              max_output: Number(data.get('output')),
              seconds: Number(data.get('seconds')),
              delay: Number(data.get('delay')),
              source_id: String(data.get('source')).trim() || undefined,
              join_released: data.has('join'),
              graph_outline: data.has('graph_outline'),
              aggregate_total_limit: Number(data.get('total')) || undefined,
            },
            'preview',
          );
        }}
      >
        <fieldset disabled={busy}>
          <legend>Objective and limits</legend>
          <label>
            Objective
            <textarea name="objective" required maxLength={2400} />
          </label>
          <label>
            Destination
            <select name="preference">
              <option value="local">Local only</option>
              <option value="auto">Consider both, prefer local</option>
              <option value="gemini">Consider both, prefer Gemini</option>
            </select>
          </label>
          <label>
            <input type="checkbox" name="graph_outline" /> Draft a private
            model-generated graph (new objective, 512-token planner output,
            separate review for each node)
          </label>
          <label>
            Optional routed run or workflow occurrence ID
            <input name="source" maxLength={36} />
          </label>
          <label>
            <input type="checkbox" name="join" /> Include released sibling
            branches for local synthesis (requires a routed source and Local
            only)
          </label>
          <label>
            Output tokens
            <input
              name="output"
              type="number"
              min={1}
              max={512}
              defaultValue={256}
              required
            />
          </label>
          <label>
            Hosted ceiling for root or next allocation
            <input name="total" type="number" min={2} max={4001280} />
          </label>
          <label>
            Delay after approval in seconds
            <input
              name="delay"
              type="number"
              min={0}
              max={180}
              defaultValue={0}
              required
            />
          </label>
          <label>
            Deadline including delay in seconds
            <input
              name="seconds"
              type="number"
              min={30}
              max={300}
              defaultValue={300}
              required
            />
          </label>
          <button>Preview routes</button>
          <button
            type="button"
            onClick={() =>
              void send(
                {
                  workspace_id: workspace,
                  id: crypto.randomUUID(),
                  objective: '',
                  preference: 'local',
                  max_output: 256,
                  seconds: 300,
                },
                'history',
              )
            }
          >
            Refresh history and capabilities
          </button>
        </fieldset>
      </form>
      <p role="status">{status}</p>
      {grantReceipt && (
        <section aria-label="Confirmed operation authorization">
          <h3>Confirmed {grantReceipt.operation_kind} authorization</h3>
          <p>Authorization: {grantReceipt.authorization_state} · Provider: {grantReceipt.provider} · Expires: {grantReceipt.expires_at}</p>
          <p>Request: {grantReceipt.id} · Objective: {grantReceipt.graph_root} · Node: {grantReceipt.graph_node}</p>
          <p style={{ overflowWrap: 'anywhere' }}>Reviewed graph: {grantReceipt.graph_digest} · Review: {grantReceipt.decision} · Grant: {grantReceipt.grant_digest}</p>
          <p>The confirmed authorization permits only this reviewed operation. Current admission, job identity and execution state appear in the refreshed graph below.</p>
          {report?.graph_digest !== grantReceipt.graph_digest && <p>The graph revision changed after this review. This receipt belongs to the reviewed revision; the current graph shows its own authorization state.</p>}
        </section>
      )}
      {report?.routes?.filter((item) => item.provider !== 'local_tool').map((item, i) => (
        <article key={i}>
          <h3 style={{ overflowWrap: 'anywhere' }}>
            {item.provider} · {item.model}
          </h3>
          <p>
            {item.state} · {item.reason}{' '}
            {item.decision &&
              item.decision === report.recommended &&
              '· Recommended'}
          </p>
          {item.allocation && <p>{item.allocation}</p>}
          {item.provider === 'local' && (
            <p>
              Context: {item.context_state ?? 'unavailable'}
              {item.context_profile &&
                ' · advertised ' +
                  item.context_profile.advertised +
                  ' · configured ' +
                  item.context_profile.configured +
                  ' · loaded ' +
                  item.context_profile.loaded +
                  ' · usable ' +
                  item.context_profile.effective +
                  ' tokens · conservative input bound ' +
                  item.context_input_bound +
                  ' · reserved output ' +
                  item.context_output_reserved +
                  ' · remaining ' +
                  item.context_remaining +
                  ' · registered output ceiling ' +
                  item.registered_output_ceiling}
            </p>
          )}
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {JSON.stringify(
              {
                destination: item.destination,
                profile: item.profile,
                deployment: item.deployment,
                health: item.health,
                slots: item.slots,
                context: item.context,
                output: item.max_output,
                remaining: item.remaining,
                inputBound: item.input_bound,
                evidenceExpires: item.expires,
                promptMeasurement: item.prompt_measurement,
              },
              null,
              2,
            )}
          </pre>
          {item.decision && input && (
            <>
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                {item.prompt}
              </pre>
              {item.model_review && <details><summary>Exact operation, payload, evidence and resource contract</summary>
                <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(item.model_review, null, 2)}</pre>
              </details>}
              {item.provider === 'gemini' && <label>
                <input type="checkbox" checked={transferConsents.includes(item.decision)} disabled={busy}
                  onChange={(event) => setTransferConsents((values) => event.target.checked
                    ? [...values, item.decision!] : values.filter((value) => value !== item.decision))} />
                I authorize transfer of this complete displayed payload and released evidence to this Gemini destination, including token counting.
              </label>}
              <label>
                <input type="checkbox" checked={inferenceConsents.includes(item.decision)} disabled={busy}
                  onChange={(event) => setInferenceConsents((values) => event.target.checked
                    ? [...values, item.decision!] : values.filter((value) => value !== item.decision))} />
                I authorize inference for this exact prompt, model, generation configuration and resource ceiling.
              </label>
              <button
                type="button"
                disabled={busy || !inferenceConsents.includes(item.decision) ||
                  item.provider === 'gemini' && !transferConsents.includes(item.decision)}
                onClick={() => void send(input, 'submit', item.decision)}
              >
                {input.graph_root ? 'Authorize this exact model operation' : 'Submit this exact inference request'}
              </button>
            </>
          )}
        </article>
      ))}
      {report?.nodes && (
        <section>
          <h3>Reviewed objective graph</h3>
          {report.id && report.actor_id && <RootResourcePanel key={workspace + ':' + report.actor_id + ':' + report.id + ':' + report.graph_digest}
            workspace={workspace} actor={report.actor_id} root={report.id} graphDigest={report.graph_digest} />}
          {report.id && report.actor_id && report.state === 'bound' && <GraphAdaptationPanel key={'adapt:' + workspace + ':' + report.actor_id + ':' + report.id + ':' + report.graph_digest}
            workspace={workspace} actor={report.actor_id} root={report.id} onAccepted={(graph, message) => {
              if (activeWorkspace.current !== workspace || graph.workspace_id !== workspace || graph.actor_id !== report.actor_id || graph.id !== report.id) return;
              setReport(graph); setGrantReceipt(undefined); setStatus(message);
            }} />}
          <p>
            {report.graph_revision != null && <>Revision {report.graph_revision} · </>}
            State: {report.state} · Objective: {report.objective_state ?? 'not reported'}.
            Planning never authorizes a provider transfer. Fixed-input pure-tool and knowledge nodes can be separately pre-authorized for automatic advancement. Other nodes require exact route approval.
          </p>
          {report.authorization_overview && <p role="status">Authorization: {report.authorization_overview.state.replaceAll('_', ' ')}. Current grants: {report.authorization_overview.current_grants} of {report.authorization_overview.pending_nodes} pending nodes; exact review required: {report.authorization_overview.nodes_requiring_review}.</p>}
          {!!report.objective_waits?.length && <p>Current branch waits (may overlap): {report.objective_waits.map(wait => wait.replaceAll('_', ' ')).join('; ')}.</p>}
          {report.reconciliation_reason && <p role="status">Reconciliation: {report.reconciliation_reason.replaceAll('_', ' ')}. Uncertain attempts cannot be replayed.</p>}
          {report.execution_history_erased && <p>Some retained attempts were erased. Their historical states do not establish current execution or released evidence.</p>}
          {report.omitted_work && <p>Some original work was omitted or unavailable.</p>}
          {report.synthesis_history_unavailable && <p role="alert">A prior release is unavailable. Continuation is blocked.</p>}
          <SourceReferences lines={report.citation_review} />
          {!report.citation_review?.length && !!report.missing_citations?.length && <p>Missing source citations · {report.missing_citations.join(', ')}</p>}
          {report.synthesis_parts?.map((part, index) => (
            <details key={part.job_id}>
              <summary>Part {index + 1} · {part.node} · {part.finish_reason} · {part.prompt_tokens} input and {part.completion_tokens} output tokens</summary>
              <p style={{whiteSpace:'pre-wrap',overflowWrap:'anywhere'}}>{part.text}</p>
              <small>Receipt {part.job_id}</small>
              {part.manifest_digest && <p>Manifest SHA-256 <code>{part.manifest_digest}</code></p>}
            </details>
          ))}
          {report.synthesis_output_limited && <p>Final synthesis reached its output token limit. In adaptive plans, select Final synthesis and propose a continuation. Accept the plan, then review the new local model, token budget and resources before authorizing.</p>}
          {report.nodes.map((node) => (
            <article key={node.id}>
              <h4>
                {node.id} · {node.id === (report.final_node_id ?? 'finish') ? 'Final synthesis' : node.action} · {node.status_label ?? node.state}
              </h4>
              <p>{node.objective}</p>
              {node.action === 'media' && node.job_id && <NeuralExecutionStatus facts={node.neural_execution} job={node.job_id} />}
              {node.neural_replacement_reason && <p>Neural replacement: {node.neural_replacement_reason.replaceAll('_', ' ')}.</p>}
              <p>
                Dependencies: {node.after.join(', ') || 'Planner release'} ·
                Output cap {node.max_output}
              </p>
              {node.when && <p>Condition: {node.when.field} {node.when.op} {node.when.value ?? ''} from {node.when.node}</p>}
              {node.tool && <p>Tool: {node.tool}</p>}
              {node.input && <pre>{node.input}</pre>}
              {node.skipped_dependencies?.length ? <p>Skipped prerequisites: {node.skipped_dependencies.join(', ')}</p> : null}
              {node.unavailable_dependencies?.length ? <p>Unavailable prerequisites: {node.unavailable_dependencies.join(', ')}</p> : null}
              {node.attempt_erased ? <p>Erased attempt · Historical state: {node.erased_attempt_state ?? 'unknown'}. No current job or reusable result.</p> : node.execution_state && <p>Execution: {node.execution_state}</p>}
              {node.pending_dependencies?.length ? <p>Pending dependencies: {node.pending_dependencies.join(', ')}</p> : null}
              {node.uncertain_dependencies?.length ? <p>Uncertain dependencies: {node.uncertain_dependencies.join(', ')}</p> : null}
              <p>Authorization: {(node.authorization_status ?? node.auto_authorization_state ?? 'not_authorized').replaceAll('_', ' ')}</p>
              {node.join_notice && <p role={node.join_overflow ? 'alert' : 'status'}>{node.join_notice}</p>}
              {(node.status_reason ?? node.blocked_reason) && <p>{node.status_reason ?? node.blocked_reason}</p>}
              {report.state === 'bound' && report.id && report.graph_digest && (
                <>
                  {!node.attempt_erased && !node.job_id && !node.auto_authorized && !node.cancellation_requested && node.state !== 'cancelled' &&
                    ['tool', 'knowledge'].includes(node.action) && (
                      <button type="button" disabled={busy} onClick={() => {
                        if (window.confirm('Authorize this exact fixed-input operation to advance automatically when its reviewed dependencies are released?')) {
                          void send({
                            workspace_id: workspace, id: report.id!, objective: '', preference: 'local',
                            max_output: 256, seconds: 300, graph_root: report.id,
                            graph_nodes: [node.id], graph_digest: report.graph_digest,
                          }, 'authorize_nodes');
                        }
                      }}>Authorize automatic advancement</button>
                    )}
                  {(node.grant_revocable ?? node.auto_authorized) && (
                    <button type="button" disabled={busy} onClick={() => {
                      if (window.confirm('Revoke this node authorization? Admitted work may need cancellation or reconciliation.')) {
                        void send({
                          workspace_id: workspace, id: report.id!, objective: '', preference: 'local',
                          max_output: 256, seconds: 300, graph_root: report.id,
                          graph_node: node.id, graph_digest: report.graph_digest,
                        }, 'revoke_node_authorization');
                      }
                    }}>Revoke automatic authorization</button>
                  )}
                </>
              )}
              {node.job_id && <p>{node.job_id}</p>}
              {report.state === 'bound' && report.id && report.graph_digest && (
                <>
                  {!node.attempt_erased && !node.cancellation_requested && (!node.job_id || ['queued', 'running'].includes(node.state)) && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => {
                        if (window.confirm('Cancel this exact graph node? In-flight work may require reconciliation.')) {
                          void send({
                            workspace_id: workspace, id: report.id!, objective: '', preference: 'local',
                            max_output: 256, seconds: 300, graph_root: report.id,
                            graph_node: node.id, graph_digest: report.graph_digest,
                          }, 'cancel_node');
                        }
                      }}
                    >
                      {node.pending_continuation ? 'Decline continuation and cancel node' : 'Cancel node'}
                    </button>
                  )}
                  {node.id !== (report.final_node_id ?? 'finish') && <button
                    type="button"
                    disabled={busy}
                    onClick={() => {
                      if (window.confirm('Cancel this specialist branch and its dependent work? Final synthesis may still use other released evidence; in-flight work may require reconciliation.')) {
                        void send({
                          workspace_id: workspace, id: report.id!, objective: '', preference: 'local',
                          max_output: 256, seconds: 300, graph_root: report.id,
                          graph_node: node.id, graph_digest: report.graph_digest,
                        }, 'cancel_branch');
                      }
                    }}
                  >
                    Cancel branch
                  </button>}
                </>
              )}
              {node.ready && !node.join_overflow && !node.attempt_erased && report.id && report.graph_digest && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() =>
                    {
                      setMediaRoute('');
                      setMediaSource('');
                      setMediaCaptionSource('');
                      void send(
                        {
                          workspace_id: workspace,
                          id: crypto.randomUUID(),
                          objective: '',
                          preference: 'local',
                          max_output: 256,
                          seconds: 300,
                          graph_root: report.id,
                          graph_node: node.id,
                          graph_digest: report.graph_digest,
                        },
                        'preview',
                      );
                    }
                  }
                >
                  Preview exact node route
                </button>
              )}
            </article>
          ))}
          {report.state === 'review' && report.id && report.graph_digest && (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                if (
                  window.confirm(
                    'Bind this exact plan? It authorizes no inference.',
                  )
                )
                  void send(
                    {
                      workspace_id: workspace,
                      id: report.id!,
                      objective: '',
                      preference: 'local',
                      max_output: 256,
                      seconds: 300,
                      graph_digest: report.graph_digest,
                    },
                    'bind_graph',
                  );
              }}
            >
              Bind reviewed plan
            </button>
          )}
          {report.id && (
            <button
              type="button"
              disabled={busy}
              onClick={() =>
                void send(
                  {
                    workspace_id: workspace,
                    id: report.id!,
                    objective: '',
                    preference: 'local',
                    max_output: 256,
                    seconds: 300,
                  },
                  'graph',
                )
              }
            >
              Refresh graph
            </button>
          )}
        </section>
      )}
      {report?.strategy === 'graph' && report.operation_kind === 'media' && report.node &&
        report.graph_root && report.graph_node && report.graph_digest && (
        <section>
          <h3>Review registered media operation</h3>
          <p>{report.signal}</p>
          <p>{report.node.objective}</p>
          <p>Family: {report.node.family} · Operation: {report.node.prompt} · Seed: {report.node.seed}</p>
          <p>Dependencies: {report.node.after.join(', ') || 'Planner release'}</p>
          {report.media_routes?.length ? (
            <>
              <label>
                Registered deployment
                <select value={mediaRoute} onChange={(event) => setMediaRoute(event.target.value)}>
                  <option value="">Choose a registered deployment</option>
                  {report.media_routes.map((route, index) => (
                    <option key={route.digest + ':' + route.revision + ':' + index} value={JSON.stringify(route)}>
                      {route.model} · {route.revision} · {route.device} · {route.memory_mib} MiB
                    </option>
                  ))}
                </select>
              </label>
              {report.requires_source && (
                <label>
                  Private source version
                  <select value={mediaSource} onChange={(event) => setMediaSource(event.target.value)}>
                    <option value="">Choose a private source</option>
                    {(report.media_sources ?? []).map((source) => (
                      <option key={source.token} value={source.token}>
                        {source.title} · {source.mime} · {source.size} bytes
                      </option>
                    ))}
                  </select>
                </label>
              )}
              {report.caption_sources?.length ? (
                <label>
                  Optional private caption sidecar
                  <select value={mediaCaptionSource} onChange={(event) => setMediaCaptionSource(event.target.value)}>
                    <option value="">No caption sidecar</option>
                    {report.caption_sources.map((source) => (
                      <option key={source.token} value={source.token}>
                        {source.title} · {source.mime} · {source.size} bytes
                      </option>
                    ))}
                  </select>
                </label>
              ) : null}
              {report.node.prompt === 'captions-stream' && <label>
                Completion window for this exact PCM operation (seconds)
                <input type="number" min={60} max={3060} step={1} required value={mediaCompletionSeconds}
                  onChange={(event) => setMediaCompletionSeconds(Number(event.target.value))} />
                <span>Supports up to 600 seconds and 32 MiB of finite PCM audio. The exact preview binds each chunk, output limits and this window; the existing objective expiry still applies.</span>
              </label>}
              <button
                type="button"
                disabled={busy || !mediaRoute || (!!report.requires_source && !mediaSource) ||
                  (report.node.prompt === 'captions-stream' && (!Number.isInteger(mediaCompletionSeconds) || mediaCompletionSeconds < 60 || mediaCompletionSeconds > 3060))}
                onClick={() => {
                  try {
                    const route = JSON.parse(mediaRoute) as MediaRoute;
                    void send({
                      workspace_id: workspace,
                      id: report.id!,
                      objective: '',
                      preference: 'local',
                      max_output: 1,
                      seconds: 300,
                      graph_root: report.graph_root,
                      graph_node: report.graph_node,
                      graph_digest: report.graph_digest,
                      media_route: route,
                      media_source_token: mediaSource || undefined,
                      media_caption_source_token: mediaCaptionSource || undefined,
                      ...(report.node?.prompt === 'captions-stream' ? { media_completion_seconds: mediaCompletionSeconds } : {}),
                    }, 'preview');
                  } catch {
                    setStatus('Select a valid registered media deployment.');
                  }
                }}
              >
                Preview exact media selection
              </button>
            </>
          ) : <p>No currently available registered media deployment or private source capability.</p>}
          {report.state === 'eligible' && report.decision && input?.media_route && (
            <>
              <p>Exact reviewed selection: {report.selection?.route.model} · {report.selection?.route.revision}</p>
              <p>Source: {report.selection?.source?.title ?? 'No source (generation)'}</p>
              <p>Caption sidecar: {report.selection?.caption?.title ?? 'None'}</p>
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(report.selection, null, 2)}</pre>
              <p>Objective: {report.graph_root} · Node: {report.graph_node} · Graph: {report.graph_digest}</p>
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  if (window.confirm('Authorize only this exact registered media model, artifact, device, private source versions, parameters, output constraints and resource ceiling until the displayed expiry? The controller may admit it when its dependencies and resources are ready.')) {
                    void send(input, 'submit', report.decision);
                  }
                }}
              >
                Authorize this exact media operation
              </button>
            </>
          )}
        </section>
      )}
      {report?.strategy === 'graph' && report.operation_kind === 'tool' && report.node && report.graph_root && report.graph_node && report.graph_digest && (
        <section>
          <h3>Review graph tool or knowledge node</h3>
          <p>{report.signal}</p>
          <p>{report.node.objective}</p>
          <p>Action: {report.node.action} · {report.node.tool}</p>
          {report.node.input && <pre>{report.node.input}</pre>}
          <p>Dependencies: {report.node.after.join(', ') || 'Planner release'}</p>
          <button
            type="button"
            disabled={busy || !input || !report.decision}
            onClick={() => {
              if (window.confirm('Approve this exact pure-tool or knowledge query and its reviewed graph dependencies?')) {
                if (input && report.decision) void send(input, 'submit', report.decision);
              }
            }}
          >
            Approve and run this exact node
          </button>
        </section>
      )}
      {report?.cancellations && (
        <section>
          <h3>Cancellation receipts</h3>
          {report.cancellations.map((item) => (
            <p key={item.job_id}>{item.node} · {item.state} · {item.job_id}</p>
          ))}
          {report.id && (
            <button
              type="button"
              disabled={busy}
              onClick={() => void send({
                workspace_id: workspace, id: report.id!, objective: '', preference: 'local',
                max_output: 256, seconds: 300,
              }, 'graph')}
            >
              Refresh graph after cancellation
            </button>
          )}
        </section>
      )}
      {report && !report.nodes && !(report.strategy === 'graph' && report.operation_kind === 'tool') && !(report.strategy === 'graph' && report.operation_kind === 'media') && (
        <>
          <h3>Specialized services</h3>
          <ul>
            {report.capabilities.map((c) => (
              <li key={c.name}>
                {c.name} · {c.state} · {c.reason}
              </li>
            ))}
          </ul>
          <h3>Recent decisions</h3>
          {!report.history.length && <p>No retained decisions.</p>}
          {[
            ...new Set(
              report.history.flatMap((h) =>
                h.root_id && !h.budget?.stopped_at ? [h.root_id] : [],
              ),
            ),
          ].map((root) => (
            <button
              key={root}
              type="button"
              disabled={busy}
              onClick={() => {
                if (
                  window.confirm(
                    'Stop every local and hosted branch of ' + root + '?',
                  )
                )
                  void send(
                    {
                      workspace_id: workspace,
                      id: root,
                      objective: '',
                      preference: 'local',
                      max_output: 256,
                      seconds: 300,
                    },
                    'stop',
                  );
              }}
            >
              Stop objective {root}
            </button>
          ))}
          {[
            ...new Set(
              report.history.flatMap((h) =>
                h.root_id && h.budget?.graph_requested ? [h.root_id] : [],
              ),
            ),
          ].map((root) => (
            <button
              key={root}
              type="button"
              disabled={busy}
              onClick={() =>
                void send(
                  {
                    workspace_id: workspace,
                    id: root,
                    objective: '',
                    preference: 'local',
                    max_output: 256,
                    seconds: 300,
                  },
                  'graph',
                )
              }
            >
              Review graph {root}
            </button>
          ))}
          <ol>
            {report.history.map((h) => (
              <li key={h.id} style={{ overflowWrap: 'anywhere' }}>
                {h.created_at} · eligible from {h.available_at} · {h.model} ·{' '}
                {h.state} · {h.id} {h.source_id && ' from ' + h.source_id}{' '}
                {!!h.peers?.length &&
                  ' · joined ' + h.peers.map((p) => p.id).join(', ')}{' '}
                {h.root_id &&
                  ' · root ' + h.root_id + ' · revision ' + h.revision}
              </li>
            ))}
          </ol>
        </>
      )}
    </details>
  );
}
