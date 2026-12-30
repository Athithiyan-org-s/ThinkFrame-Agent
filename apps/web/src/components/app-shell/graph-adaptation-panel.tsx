'use client';

import { useEffect, useRef, useState } from 'react';
import type { RouteGraphReport } from './route-chooser';

type ObjectValue = Record<string, unknown>;
type Proposal = ObjectValue & {
  id: string; digest: string; root_id: string; workspace_id: string; actor_id: string;
  previous_revision: number; revision: number; previous_graph_digest: string; new_graph_digest: string;
  reason: string; status: string; expires_at: string; created_at: string;
  observation_digest: string; plan?: { version: number; tasks: ObjectValue[] } | null;
  authorization_state: ObjectValue;
};
type Adaptation = ObjectValue & {
  workspace_id: string; actor_id: string; id: string; operation: string; state: string;
  graph_revision: number; graph_digest: string; proposals: Proposal[]; history: ObjectValue[];
  plan: { version: number; tasks: ObjectValue[] } | null;
  observation: (ObjectValue & { digest: string; activation_blockers: string[]; nodes: ObjectValue[] }) | null;
};
const object = (value: unknown): value is ObjectValue => typeof value === 'object' && value !== null && !Array.isArray(value);
const digest = (value: unknown): value is string => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const uuid = (value: unknown): value is string => typeof value === 'string' && /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(value);
const show = (value: unknown) => JSON.stringify(value, null, 2);

export default function GraphAdaptationPanel({ workspace, actor, root, onAccepted }: {
  workspace: string; actor: string; root: string; onAccepted: (graph: RouteGraphReport, receipt: string) => void;
}) {
  const [view, setView] = useState<Adaptation>();
  const [clarification, setClarification] = useState('');
  const [target, setTarget] = useState('');
  const [consent, setConsent] = useState<string>();
  const [busy, setBusy] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const [notice, setNotice] = useState('');
  const identity = workspace + ':' + actor + ':' + root;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false);
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setConsent(undefined); setTarget(''); setClarification(''); setUncertain(false); setBusy(false); setNotice('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);

  function scoped(value: unknown): asserts value is ObjectValue {
    if (!object(value) || value.workspace_id !== workspace || value.actor_id !== actor || value.id !== root) throw Error();
  }
  function proposal(value: unknown): asserts value is Proposal {
    if (!object(value) || !uuid(value.id) || !digest(value.digest) || value.workspace_id !== workspace || value.actor_id !== actor || value.root_id !== root ||
        !Number.isInteger(value.previous_revision) || Number(value.previous_revision) < 1 || Number(value.previous_revision) > 7 || value.revision !== Number(value.previous_revision) + 1 ||
        !digest(value.previous_graph_digest) || !digest(value.new_graph_digest) || !digest(value.observation_digest) ||
        typeof value.reason !== 'string' || typeof value.expires_at !== 'string' || typeof value.created_at !== 'string' ||
        !['review_required', 'accepted', 'expired', 'erased', 'superseded', 'observation_changed', 'rejected'].includes(String(value.status)) ||
        !object(value.authorization_state) || value.authorization_state.plan_only !== true ||
        (value.plan != null && (!object(value.plan) || value.plan.version !== 1 || !Array.isArray(value.plan.tasks) || value.plan.tasks.length < 2 || value.plan.tasks.length > 15)) ||
        (value.status === 'review_required' && !object(value.plan))) throw Error();
  }
  function readView(value: unknown): Adaptation {
    scoped(value);
    if (value.operation !== 'graph_adaptation' || !Number.isInteger(value.graph_revision) || Number(value.graph_revision) < 1 || Number(value.graph_revision) > 8 ||
        !digest(value.graph_digest) || !Array.isArray(value.proposals) || value.proposals.length > 16 ||
        !Array.isArray(value.history) || value.history.length > 8 || value.history.some((item) => !object(item))) throw Error();
    value.proposals.forEach(proposal);
    if (new Set(value.proposals.map((item) => item.id)).size !== value.proposals.length) throw Error();
    if (value.state === 'bound' && (!object(value.observation) || !digest(value.observation.digest) ||
        value.observation.graph_digest !== value.graph_digest || value.observation.graph_revision !== value.graph_revision ||
        !Array.isArray(value.observation.activation_blockers) || value.observation.activation_blockers.some((item) => typeof item !== 'string') ||
        !Array.isArray(value.observation.nodes) || value.observation.nodes.length > 15 ||
        !object(value.plan) || !Array.isArray(value.plan.tasks) || value.plan.tasks.length < 2 || value.plan.tasks.length > 15)) throw Error();
    return value as Adaptation;
  }
  async function call(body: ObjectValue, controller: AbortController) {
    const response = await fetch('/api/ai/routes', { method: 'POST', cache: 'no-store', signal: controller.signal,
      headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ workspace_id: workspace, id: root, ...body }) });
    if (!response.ok) {
      if (active.current && current.current === identity && [401, 403].includes(response.status)) setView(undefined);
      throw Error();
    }
    const value: unknown = await response.json();
    if (!object(value) || value.workspace_id !== workspace || value.actor_id !== actor || value.id !== root) {
      if (active.current && current.current === identity) setView(undefined);
      throw Error();
    }
    scoped(value); return value;
  }
  async function send(operation: 'graph_adaptation' | 'propose_revision' | 'accept_revision' | 'reject_revision', selected?: Proposal) {
    if (request.current || !active.current) return;
    const snapshot = view;
    if (operation !== 'graph_adaptation' && (!snapshot || snapshot.state !== 'bound' || uncertain)) return;
    if (operation === 'accept_revision' && (!snapshot || !snapshot.observation || !selected || consent !== selected.digest || selected.status !== 'review_required' ||
        selected.previous_revision !== snapshot.graph_revision || selected.previous_graph_digest !== snapshot.graph_digest ||
        selected.observation_digest !== snapshot.observation.digest || snapshot.observation.activation_blockers.length ||
        !snapshot.proposals.some((item) => item.id === selected.id && item.digest === selected.digest))) return;
    if (operation === 'reject_revision' && (!snapshot || !selected || !selected.neural_replacements ||
        selected.status !== 'review_required' || selected.previous_graph_digest !== snapshot.graph_digest ||
        !snapshot.proposals.some((item) => item.id === selected.id && item.digest === selected.digest))) return;
    const controller = new AbortController(); request.current = controller;
    setBusy(true); setConsent(undefined); setNotice('Reading or updating immutable plan history…');
    try {
      const body: ObjectValue = { operation };
      if (operation !== 'graph_adaptation') Object.assign(body, { graph_root: root, graph_digest: snapshot!.graph_digest });
      if (operation === 'propose_revision' && target) body.graph_node = target;
      if (operation === 'propose_revision' && target === 'work_1' && clarification.trim())
        body.interpretation_clarification = clarification.trim();
      if (operation === 'accept_revision' || operation === 'reject_revision') Object.assign(body, { proposal_id: selected!.id, proposal_digest: selected!.digest, consent: true });
      const result = await call(body, controller);
      if (!active.current || current.current !== identity || request.current !== controller) return;
      if (result.operation !== operation) throw Error();
      if (operation === 'accept_revision') {
        if (result.proposal_id !== selected!.id || result.proposal_digest !== selected!.digest || result.state !== 'accepted' || result.execution_authorized !== false ||
            result.previous_graph_digest !== selected!.previous_graph_digest || result.previous_revision !== selected!.previous_revision ||
            result.graph_digest !== selected!.new_graph_digest || result.graph_revision !== selected!.revision) throw Error();
        const graph = result.graph; scoped(graph);
        if (graph.state !== 'bound' || !digest(graph.graph_digest) || !Array.isArray(graph.nodes) || graph.nodes.length < 2 || graph.nodes.length > 15 ||
            new Set(graph.nodes.map((node) => object(node) ? node.id : undefined)).size !== graph.nodes.length ||
            graph.nodes.some((node) => !object(node) || typeof node.id !== 'string' || typeof node.action !== 'string' || typeof node.objective !== 'string' ||
              !Array.isArray(node.after) || typeof node.ready !== 'boolean' || typeof node.state !== 'string' || !Number.isInteger(node.max_output))) throw Error();
        setUncertain(false);
        onAccepted({ ...graph, capabilities: [], history: [] } as RouteGraphReport,
          'Plan revision ' + result.graph_revision + ' confirmed from proposal ' + selected!.id + '. Execution permissions remain separate; current graph state is refreshed.');
        return;
      }
      if (operation === 'reject_revision') {
        if (result.state !== 'rejected' || result.execution_authorized !== false ||
            result.proposal_id !== selected!.id || result.proposal_digest !== selected!.digest ||
            result.graph_digest !== snapshot!.graph_digest) throw Error();
        const refreshed = readView(await call({ operation: 'graph_adaptation' }, controller));
        if (!active.current || current.current !== identity || request.current !== controller) return;
        setView(refreshed); setUncertain(false); setNotice('Neural replacement proposal rejected.');
        return;
      }
      if (operation === 'propose_revision') {
        if (result.graph_digest !== snapshot!.graph_digest || result.graph_revision !== snapshot!.graph_revision ||
            !['review_required', 'no_safe_alternative'].includes(String(result.state))) throw Error();
        if (result.state === 'review_required') {
          proposal(result.proposal);
          if (result.proposal.previous_graph_digest !== snapshot!.graph_digest || result.proposal.previous_revision !== snapshot!.graph_revision) throw Error();
          setNotice('Alternative proposal recorded. Refreshing current observations and proposal history.');
        } else if (result.proposal !== null) throw Error();
        const refreshed = readView(await call({ operation: 'graph_adaptation' }, controller));
        if (!active.current || current.current !== identity || request.current !== controller) return;
        setView(refreshed); setUncertain(false);
        setNotice(result.state === 'no_safe_alternative' ? 'The backend found no safe alternative under the current evidence, capabilities and resources. Current observations are refreshed.' : 'Immutable alternative proposal recorded. Review its full changes before accepting the plan.');
      } else { setView(readView(result)); setUncertain(false); setNotice('Authoritative observations, proposals and immutable revision history loaded.'); }
    } catch {
      if (active.current && current.current === identity && request.current === controller) {
        if (operation !== 'graph_adaptation') setUncertain(true);
        setNotice('Adaptation request is unconfirmed or the graph changed. Read current revision history before another change; no retry was sent.');
      }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }

  return <details>
    <summary>Adaptive plans, alternatives and immutable history</summary>
    <p>Alternative proposals change plan structure. Acceptance grants no inference, private-context transfer, media processing or external-action permission. New operations retain their independent exact review.</p>
    <button type="button" disabled={busy} onClick={() => void send('graph_adaptation')}>Read current adaptation state</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>State: {view.state} · Graph revision: {view.graph_revision} · Objective: {root}</p>
      <p style={{ overflowWrap: 'anywhere' }}>Current graph: {view.graph_digest} · Observation: {view.observation?.digest ?? 'Unavailable'}</p>
      {view.observation && <>
        <h4>Current activation blockers</h4>
        {view.observation.activation_blockers.length ? <ul>{view.observation.activation_blockers.map((item) => <li key={item}>{item.replaceAll('_', ' ')}</li>)}</ul> : <p>No activation blocker was reported in this snapshot. Acceptance rechecks current state.</p>}
        <details><summary>Observed dependencies, attempts, capabilities, budgets and released evidence</summary><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{show(view.observation)}</pre></details>
      </>}
      <label>Alternative target<select value={target} disabled={busy || uncertain} onChange={(event) => { setTarget(event.target.value); setClarification(''); setConsent(undefined); }}>
        <option value="">Evaluate the complete current graph</option>
        {view.plan?.tasks.map((node, index, tasks) => <option key={String(node.id)} value={String(node.id)}>{String(node.id)} · {index === tasks.length - 1 ? 'Final synthesis' : String(node.action)}</option>)}
      </select></label>
      {target === 'work_1' && view.graph_revision === 1 && <label>Answer a pending interpretation question (optional)
        <input value={clarification} disabled={busy || uncertain} maxLength={180}
          onChange={event => setClarification(event.target.value)} />
      </label>}
      <button type="button" disabled={busy || uncertain || view.state !== 'bound' || view.graph_revision >= 8} onClick={() => void send('propose_revision')}>Propose an alternative or continue a limited final</button>
      <h4>Retained proposals</h4>
      {!view.proposals.length && <p>No retained alternative proposals.</p>}
      {view.proposals.map((item) => {
        const eligible = !uncertain && item.status === 'review_required' && item.previous_graph_digest === view.graph_digest &&
          item.previous_revision === view.graph_revision && item.observation_digest === view.observation?.digest && !view.observation?.activation_blockers.length;
        return <article key={item.id}>
          <h5>Revision {item.revision} · {item.reason.replaceAll('_', ' ')} · {item.status.replaceAll('_', ' ')}</h5>
          <p>Proposal: {item.id} · Created: {item.created_at} · Expires: {item.expires_at}</p>
          <p style={{ overflowWrap: 'anywhere' }}>Previous graph: {item.previous_graph_digest} · Proposed graph: {item.new_graph_digest} · Proposal digest: {item.digest}</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{show({ proposing_agent: item.proposing_agent,
            changed_nodes: item.changed_nodes, added_nodes: item.added_nodes, removed_nodes: item.removed_nodes,
            dependencies: item.dependencies, capability_requirements: item.capability_requirements,
            replacement_attempts: item.replacement_attempts, neural_replacements: item.neural_replacements, alternatives: item.alternatives, released_evidence: item.released_evidence,
            continuation: item.continuation, authorization_state: item.authorization_state, partial_result: item.partial_result })}</pre>
          <details><summary>Complete proposed plan</summary>{item.plan ? <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{show(item.plan)}</pre> : <p>The private plan payload was erased. Its immutable identity remains in history.</p>}</details>
          <label><input type="checkbox" checked={consent === item.digest} disabled={busy || !eligible}
            onChange={(event) => setConsent(event.target.checked ? item.digest : undefined)} />Accept this exact plan revision, proposed graph digest and immutable attempt replacements. Execution authorizations remain separate.</label>
          <button type="button" disabled={busy || !eligible || consent !== item.digest} onClick={() => void send('accept_revision', item)}>Confirm this exact plan revision</button>
          {object(item.neural_replacements) && item.status === 'review_required' && (
            <button type="button" disabled={busy || uncertain} onClick={() => void send('reject_revision', item)}>Reject neural replacement</button>
          )}
        </article>;
      })}
      <details><summary>Immutable accepted revision history ({view.history.length})</summary>
        {view.history.map((item, index) => <pre key={index} style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{show(item)}</pre>)}
      </details>
    </>}
  </details>;
}
