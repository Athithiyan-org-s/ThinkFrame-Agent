'use client';

import ObjectiveIntakePanel from './objective-intake-panel';
import ProjectLibrary from './project-library';
import type { ToolAgent, AnswerTool } from '@/lib/local-ai';
import { AnswerGrant, ToolReceipt } from './answer-tool';

import { useEffect, useRef, useState } from 'react';
import { watchRun } from '@/lib/run-events';
import { streamLocalChat } from '@/lib/local-token-stream';
import {
  localHistory,
  localRun,
  localCancel,
  localForget,
  directResult,
  explicitPlan,
  type ExplicitNode,
  type AgentPolicy,
  type LocalRun,
  type LocalCommand,
  type DirectResult,
} from '@/lib/local-ai';

type Mode = 'chat' | 'team';
const defaultPolicy: AgentPolicy = {
  roles: ['analyze', 'outline', 'compose', 'critique'],
  parallelism: 2,
  support_tokens: 768,
};
const active = (row: LocalRun) =>
  row.state === 'queued' || row.state === 'running';

function RunUsage({ row }: { row: LocalRun }) {
  const nodes = row.prompt_accounting?.nodes;
  if (!nodes?.length) return null;
  const used = nodes.reduce((total, item) => total + (item.actual_output_tokens ?? 0), 0);
  const held = nodes.reduce((total, item) =>
    total + (item.state === 'settled' ? 0 : item.output_tokens), 0);
  const unresolved = !active(row) && nodes.some(item =>
    item.state === 'dispatched' || item.state === 'uncertain');
  return (
    <>
      <p>This run · {used} output tokens confirmed · {held} reserved without a final count</p>
      {unresolved && <p role="status">Some model calls have no confirmed usage. Review the steps before retrying.</p>}
    </>
  );
}

async function command(actorId:string,input: LocalCommand, signal?: AbortSignal) {
  const response = await fetch('/api/ai/local', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json','X-ThinkFrame-Actor':actorId },
    body: JSON.stringify(input),
    cache: 'no-store',
    signal,
  });
  if (!response.ok) throw new Error('Local operation not confirmed');
  return (await response.json()).data as unknown;
}

function Result({ result }: { result: DirectResult['result'] }) {
  return (
    <div className="feedback">
      <h3>Local model response</h3>
      <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
        {result.text}
      </pre>
      <p>
        {result.completion_tokens} output tokens · No hosted provider charge
      </p>
      {'steps' in result && (
        <>
          <h4>Agent activity</h4>
          {result.structured && (
            <p>
              Explicit deliverables supplied the plan. No planning inference was
              used.
            </p>
          )}
          {result.planning?.interpretation && <details>
            <summary>Objective interpretation</summary>
            <ul>{result.planning.interpretation.map((item) => <li key={item.anchor}>
              {item.intent.replaceAll('_', ' ')} · {item.anchor}
              {item.task_ids.length ? ' · ' + item.task_ids.join(', ') : ''}
            </li>)}</ul>
          </details>}
          {result.incomplete_tasks && (
            <p role="status">
              {result.incomplete_tasks.length} assignments could not be
              completed.
            </p>
          )}
          {result.steps.map((step) => (
            <section key={step.task_id ?? step.role}>
              <h5>{step.role}</h5>
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                {step.text}
              </pre>
            </section>
          ))}
          <p>Recorded output tokens: {result.total_completion_tokens}</p>
        </>
      )}
    </div>
  );
}

export default function LocalWorkspace({
  actorId,
  workspaceId,
  mode,
  durable,
  semantic,
  vision,
}: {
  workspaceId: string;
  actorId:string;
  mode: Mode;
  durable: boolean;
  semantic: boolean;
  vision: boolean;
}) {
  const [policy, setPolicy] = useState<AgentPolicy>(defaultPolicy);
  const settings = mode === 'team' ? { policy } : {};
  const [agent, setAgent] = useState<ToolAgent>('answer');
  const [tool, setTool] = useState<AnswerTool | ''>('');
  const [mixed, setMixed] = useState(false);
  const [nodes, setNodes] = useState<ExplicitNode[]>([
    {
      id: 'node_1',
      role: 'tool',
      agent: 'answer',
      tool: 'text_stats',
      after: [],
      consent: true,
    },
  ]);
  const [runs, setRuns] = useState<LocalRun[]>([]);
  const [prompt, setPrompt] = useState('');
  const [maximum, setMaximum] = useState(256);
  const [parent, setParent] = useState<string | null>(null);
  const [save, setSave] = useState(durable);
  const useMixed = mode === 'team' && save && durable && mixed;
  function editNode(index: number, node: ExplicitNode) {
    setNodes((current) =>
      current.map((item, i) => (i === index ? node : item)),
    );
  }
  const [attachment, setAttachment] = useState<File>();
  const [preview, setPreview] = useState('');
  useEffect(() => {
    if (!attachment) {
      setPreview('');
      return;
    }
    const url = URL.createObjectURL(attachment);
    setPreview(url);
    return () => URL.revokeObjectURL(url);
  }, [attachment]);
  const [collection, setCollection] = useState('');
  const [documents, setDocuments] = useState(false);
  const [memories, setMemories] = useState(false);
  const [direct, setDirect] = useState<DirectResult | null>(null);
  const [streaming, setStreaming] = useState(false);
  const [draftOutput, setDraftOutput] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [reload, setReload] = useState(0);
  const inFlight = useRef(false);
  const controller = useRef<AbortController | null>(null);

  useEffect(() => () => controller.current?.abort(), []);
  useEffect(() => {
    if (!durable || busy) return;
    const abort = new AbortController();
    const deadline = Date.now() + 5 * 60 * 1000;
    let timer: ReturnType<typeof setTimeout>;
    async function read() {
      try {
        const rows = localHistory.parse(
          await command(actorId,
            { operation: 'list', workspace_id: workspaceId },
            abort.signal,
          ),
        );
        if (abort.signal.aborted) return;
        setRuns(rows);
        setParent((current) =>
          current &&
          rows.some(
            (row) =>
              row.id === current &&
              row.mode === 'chat' &&
              row.state === 'succeeded',
          )
            ? current
            : null,
        );
        const pending = rows.find(active);
        if (pending && Date.now() < deadline) {
          await watchRun(
            '/api/ai/local',
            workspaceId,
            pending,
            (raw) => localRun.parse(raw),
            (row) => {
              if (!abort.signal.aborted)
                setRuns((previous) =>
                  previous.map((entry) => (entry.id === row.id ? row : entry)),
                );
            },
            abort.signal,
          );
          if (!abort.signal.aborted && Date.now() < deadline)
            timer = setTimeout(read, 1000);
        }
      } catch {
        if (!abort.signal.aborted) {
          setRuns([]);
          setParent(null);
          setNotice('History unavailable. Refresh before submitting again.');
        }
      }
    }
    void read();
    return () => {
      abort.abort();
      clearTimeout(timer);
    };
  }, [actorId,workspaceId, durable, busy, reload]);

  async function send(input: LocalCommand) {
    if (inFlight.current) return;
    inFlight.current = true;
    setBusy(true);
    setNotice('');
    const abort = new AbortController();
    controller.current = abort;
    try {
      const raw = await command(actorId,input, abort.signal);
      if (abort.signal.aborted) return;
      if (input.operation === 'direct') {
        setDirect(directResult.parse(raw));
      } else if (input.operation === 'cancel') {
        localCancel.parse(raw);
      } else if (input.operation === 'forget') {
        if (!localForget.parse(raw).removed) throw new Error('Not removed');
        setRuns((previous) => previous.filter((row) => row.id !== input.id));
        if (parent === input.id) setParent(null);
      } else {
        const row = localRun.parse(raw);
        setRuns((previous) =>
          [row, ...previous.filter((entry) => entry.id !== row.id)].slice(
            0,
            10,
          ),
        );
        if (
          input.operation !== 'revoke_tool' &&
          input.operation !== 'revoke_node_tool'
        ) {
          setPrompt('');
          setParent(null);
        }
      }
    } catch {
      if (!abort.signal.aborted)
        setNotice(
          'Operation not confirmed. Refresh before submitting again. No automatic retry.',
        );
    } finally {
      if (controller.current === abort) controller.current = null;
      inFlight.current = false;
      if (!abort.signal.aborted) setBusy(false);
    }
  }

  async function sendStream() {
    if (inFlight.current) return;
    inFlight.current = true;
    setBusy(true);
    setStreaming(true);
    setNotice('');
    setDraftOutput('');
    const abort = new AbortController();
    controller.current = abort;
    try {
      let image: string | undefined;
      if (attachment) {
        const bytes = new Uint8Array(await attachment.arrayBuffer());
        abort.signal.throwIfAborted();
        let binary = '';
        for (let i = 0; i < bytes.length; i += 8192)
          binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
        image = btoa(binary);
      }
      const result = await streamLocalChat(
        {
          actor_id:actorId,
          workspace_id: workspaceId,
          request_id: crypto.randomUUID(),
          image,
          use_documents: documents,
          use_memories: memories,
          collection: documents && collection.trim() ? collection.trim() : undefined,
          prompt,
          max_output: maximum,
        },
        abort.signal,
        (value) => {
          if (!abort.signal.aborted) setDraftOutput(value);
        },
      );
      if (!abort.signal.aborted)
        setDirect(result);
    } catch {
      if (!abort.signal.aborted)
        setNotice(
          attachment ? 'Image request interrupted. Check the approved vision model, image dimensions and context limit.'
            : 'Stream interrupted. Partial output discarded. No automatic retry.',
        );
    } finally {
      if (controller.current === abort) {
        controller.current = null;
        setStreaming(false);
        setDraftOutput('');
        setBusy(false);
        if (abort.signal.aborted)
          setNotice('Local stream cancelled. No automatic retry.');
      }
      inFlight.current = false;
    }
  }

  const limit = mode === 'team' ? 2000 : save ? 4000 : 8000;
  return (
    <section
      aria-label={mode === 'team' ? 'Local Agent Studio' : 'Local AI chat'}
    >
      <h2>{mode === 'team' ? 'Local Agent Studio' : 'Local AI chat'}</h2>
      <ObjectiveIntakePanel key={workspaceId + (mode === 'team' ? 'agent_studio' : 'chat')} workspace={workspaceId}
        origin={mode === 'team' ? 'agent_studio' : 'chat'} draft={prompt} />
      <p>
        {mode === 'team'
          ? 'Let ThinkFrame select and coordinate local specialists when the objective benefits from delegation.'
          : 'Chat with the configured local model.'}{' '}
        No hosted inference is used.
      </p>
      {notice && <p role="alert">{notice}</p>}
      {mode === 'team' && (
        <ProjectLibrary
          workspaceId={workspaceId}
          kind="agent"
          disabled={busy}
          read={() => ({ objective: prompt, max_output: maximum, policy })}
          open={(value) => {
            if ('objective' in value) {
              setPolicy(value.policy ?? defaultPolicy);
              setPrompt(value.objective);
              setMaximum(value.max_output);
              setParent(null);
              setTool('');
              setMixed(false);
              setDocuments(false);
              setMemories(false);
              setDirect(null);
            }
          }}
        />
      )}
      <form
        onSubmit={(event) => {
          event.preventDefault();
          if (
            !prompt.trim() ||
            new TextEncoder().encode(prompt).length > limit ||
            !Number.isInteger(maximum) ||
            maximum < 1 ||
            maximum > 512
          ) {
            setNotice('Check the prompt byte limit and token limit.');
            return;
          }
          setDirect(null);
          if (attachment && (save || tool || documents || memories || mode !== 'chat')) {
            setNotice('Remove the image before changing execution mode or adding context.');
            return;
          }
          const plan = useMixed
            ? explicitPlan.safeParse({ explicit: true, tasks: nodes })
            : null;
          if (plan && !plan.success) {
            setNotice('Choose at least one tool and complete each assignment.');
            return;
          }
          if (
            plan?.success &&
            !window.confirm(
              'Authorize each listed tool node once on the exact prompt below? No model output or retrieved context is sent to a tool.\n\n' +
                plan.data.tasks
                  .map(
                    (node) =>
                      node.id +
                      ': ' +
                      (node.role === 'tool'
                        ? node.agent + ' / ' + node.tool
                        : node.role + ' / ' + node.objective),
                  )
                  .join('\n') +
                '\n\n' +
                prompt,
            )
          )
            return;
          if (
            !useMixed &&
            tool &&
            mode === 'team' &&
            agent !== 'answer' &&
            !policy.roles.includes(agent)
          ) {
            setNotice('Choose an allowed recipient or remove tool access.');
            return;
          }
          if (
            !useMixed &&
            tool &&
            !window.confirm(
              'Authorize ' +
                agent +
                ' to use ' +
                tool +
                ' once on this exact prompt? The result may be included in the answer.',
            )
          )
            return;
          setTool('');
          if (save && durable) {
            void send({
              ...settings,
              operation: 'submit',
              workspace_id: workspaceId,
              ...(plan?.success
                ? { explicit_plan: plan.data }
                : mode === 'team' && tool
                  ? { grant: { agent, tool } }
                  : {}),
              id: crypto.randomUUID(),
              mode,
              prompt,
              max_output: maximum,
              parent_id: parent,
              use_documents: documents,
              use_memories: memories,
              ...(documents && collection.trim()
                ? { collection: collection.trim() }
                : {}),
            });
          } else if (mode === 'chat' && !tool) {
            void sendStream();
          } else {
            void send({
              ...settings,
              operation: 'direct',
              workspace_id: workspaceId,
              mode,
              prompt,
              ...(tool ? { grant: { agent, tool } } : {}),
              max_output: maximum,
              use_documents: documents,
              use_memories: memories,
              ...(documents && collection.trim()
                ? { collection: collection.trim() }
                : {}),
            });
            setTool('');
          }
        }}
      >
        {mode === 'team' && (
          <fieldset disabled={busy}>
            <legend>Specialist policy</legend>
            {defaultPolicy.roles.map((role) => (
              <label key={role}>
                <input
                  type="checkbox"
                  checked={policy.roles.includes(role)}
                  onChange={(e) =>
                    setPolicy({
                      ...policy,
                      roles: e.target.checked
                        ? [...policy.roles, role]
                        : policy.roles.filter((item) => item !== role),
                    })
                  }
                />
                {role}
              </label>
            ))}
            <label>
              Shared planning and specialist token limit
              <input
                type="number"
                required
                min={0}
                max={768}
                value={policy.support_tokens}
                onChange={(e) =>
                  setPolicy({
                    ...policy,
                    support_tokens: Number(e.target.value),
                  })
                }
              />
            </label>
            <label>
              <input
                type="checkbox"
                checked={policy.parallelism === 2}
                onChange={(e) =>
                  setPolicy({
                    ...policy,
                    parallelism: e.target.checked ? 2 : 1,
                  })
                }
              />
              Allow parallel assignments
            </label>
            <p>
              No roles or a budget below 256 selects one answer agent. Its
              output limit is separate.
            </p>
          </fieldset>
        )}
        {durable && (
          <label>
            <input
              type="checkbox"
              checked={save}
              disabled={busy || !!attachment}
              onChange={(event) => {
                setTool('');
                setSave(event.target.checked);
                setParent(null);
                setDocuments(false);
                setMemories(false);
              }}
            />{' '}
            Save as a durable local run
          </label>
        )}
        {parent && (
          <p>
            Continuing one saved turn.{' '}
            <button
              type="button"
              disabled={busy}
              onClick={() => setParent(null)}
            >
              Start new chat
            </button>
          </p>
        )}
        <label>
          {mode === 'team' ? 'Agent task' : 'Message'}
          <textarea
            required
            maxLength={limit}
            value={prompt}
            onChange={(event) => setPrompt(event.target.value)}
            disabled={busy}
          />
        </label>
        <p>Maximum {limit.toLocaleString()} UTF-8 bytes.</p>
        <label>
          Output token limit
          <input
            type="number"
            min={1}
            max={512}
            step={1}
            required
            value={maximum}
            onChange={(event) => setMaximum(Number(event.target.value))}
            disabled={busy}
          />
        </label>
        {mode === 'team' && save && durable && (
          <fieldset disabled={busy}>
            <legend>Explicit model and tool graph</legend>
            <label>
              <input
                type="checkbox"
                checked={mixed}
                onChange={(e) => {
                  setMixed(e.target.checked);
                  setTool('');
                }}
              />
              Use an explicitly authorized graph instead of adaptive planning
            </label>
            {useMixed && (
              <>
                <p>
                  Up to three prerequisite nodes, then one final answer. Every
                  tool uses only the exact original prompt. Model nodes see
                  their selected dependencies.
                </p>
                {nodes.map((node, index) => (
                  <fieldset key={node.id}>
                    <legend>{node.id}</legend>
                    <label>
                      Action{' '}
                      <select
                        value={node.role}
                        onChange={(e) => {
                          const role = e.target.value as ExplicitNode['role'];
                          editNode(
                            index,
                            role === 'tool'
                              ? {
                                  id: node.id,
                                  role,
                                  agent: 'answer',
                                  tool: 'text_stats',
                                  after: node.after,
                                  consent: true,
                                }
                              : {
                                  id: node.id,
                                  role,
                                  objective: '',
                                  after: node.after,
                                },
                          );
                        }}
                      >
                        <option value="tool">Pure sandbox tool</option>
                        {policy.roles.map((role) => (
                          <option key={role}>{role}</option>
                        ))}
                      </select>
                    </label>
                    {node.role === 'tool' ? (
                      <>
                        <label>
                          Tool agent{' '}
                          <select
                            value={node.agent}
                            onChange={(e) =>
                              editNode(index, {
                                ...node,
                                agent: e.target.value as ToolAgent,
                              })
                            }
                          >
                            {(['answer', ...policy.roles] as ToolAgent[]).map(
                              (role) => (
                                <option key={role}>{role}</option>
                              ),
                            )}
                          </select>
                        </label>
                        <label>
                          Exact action{' '}
                          <select
                            value={node.tool}
                            onChange={(e) =>
                              editNode(index, {
                                ...node,
                                tool: e.target.value as AnswerTool,
                              })
                            }
                          >
                            <option value="text_stats">Text statistics</option>
                            <option value="sha256">SHA-256</option>
                            <option value="line_diff">Line difference</option>
                          </select>
                        </label>
                      </>
                    ) : (
                      <label>
                        Model assignment{' '}
                        <input
                          required
                          maxLength={220}
                          value={node.objective}
                          onChange={(e) =>
                            editNode(index, {
                              ...node,
                              objective: e.target.value,
                            })
                          }
                        />
                      </label>
                    )}
                    {nodes.slice(0, index).map((dep) => (
                      <label key={dep.id}>
                        <input
                          type="checkbox"
                          checked={node.after.includes(dep.id)}
                          onChange={(e) =>
                            editNode(index, {
                              ...node,
                              after: e.target.checked
                                ? [...node.after, dep.id]
                                : node.after.filter((id) => id !== dep.id),
                            })
                          }
                        />
                        Wait for {dep.id}
                      </label>
                    ))}
                  </fieldset>
                ))}
                <button
                  type="button"
                  disabled={nodes.length >= 3}
                  onClick={() =>
                    setNodes((current) => [
                      ...current,
                      {
                        id: 'node_' + (current.length + 1),
                        role: 'tool',
                        agent: 'answer',
                        tool: 'sha256',
                        after: [current[current.length - 1].id],
                        consent: true,
                      },
                    ])
                  }
                >
                  Add node
                </button>
                <button
                  type="button"
                  disabled={nodes.length <= 1}
                  onClick={() => setNodes((current) => current.slice(0, -1))}
                >
                  Remove last node
                </button>
              </>
            )}
          </fieldset>
        )}
        {vision && mode === 'chat' && !save && !tool && !documents && !memories && (
          <fieldset disabled={busy}>
            <legend>Ask about an image on the local vision model</legend>
            {attachment ? <>
              {preview && <img src={preview} alt="Selected attachment" style={{ maxWidth: '100%', maxHeight: 220 }} />}
              <button type="button" onClick={() => setAttachment(undefined)}>Remove image</button>
            </> : <label>
              JPEG or PNG, up to 512 KiB and 4 megapixels. This turn is unsaved.
              <input type="file" accept="image/png,image/jpeg" onChange={(event) => {
                const file = event.currentTarget.files?.[0];
                if (!file) return;
                if (!['image/jpeg', 'image/png'].includes(file.type) || file.size > 524288 || !file.size) {
                  setNotice('Select a JPEG or PNG up to 512 KiB.');
                  event.currentTarget.value = '';
                  return;
                }
                setNotice('');
                setAttachment(file);
              }} />
            </label>}
          </fieldset>
        )}
        {!attachment && !useMixed && (!save || mode === 'team') && (
          <AnswerGrant
            workspaceId={workspaceId}
            agent={agent}
            setAgent={setAgent}
            tool={tool}
            setTool={setTool}
            busy={busy}
          />
        )}
        {semantic && !parent && !attachment && (
          <fieldset>
            <legend>Optional private local context</legend>
            <label>
              <input
                type="checkbox"
                checked={documents}
                onChange={(event) => setDocuments(event.target.checked)}
                disabled={busy}
              />{' '}
              Retrieve visible documents
            </label>
            {documents && (
              <label>
                Personal collection (blank searches all visible documents)
                <input
                  maxLength={80}
                  disabled={busy}
                  value={collection}
                  onChange={(event) => setCollection(event.target.value)}
                />
              </label>
            )}
            <label>
              <input
                type="checkbox"
                checked={memories}
                onChange={(event) => setMemories(event.target.checked)}
                disabled={busy}
              />{' '}
              Use visible saved memories
            </label>
            <p>
              {save
                ? 'Source identifiers, task checkpoints and the response are saved locally. The response may contain excerpts even after a source expires.'
                : 'Context stays local and this request is not saved.'}
            </p>
          </fieldset>
        )}
        <button className="button-primary" disabled={busy || !prompt.trim()}>
          {busy ? 'Working…' : save ? 'Queue local run' : 'Run local model'}
        </button>
      </form>
      {streaming && (
        <section aria-label="Live local response">
          <p role="status">Receiving local model output…</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {draftOutput}
          </pre>
          <button type="button" onClick={() => controller.current?.abort()}>
            Cancel streaming
          </button>
        </section>
      )}
      {direct && (
        <>
          <Result result={direct.result} />
          <ToolReceipt result={direct} />
          {(direct.documents.length > 0 || direct.memory_ids.length > 0) && (
            <section>
              <h3>Context references</h3>
              {direct.documents.map((ref) => (
                <p key={ref.document_id + ref.ordinal}>
                  Document {ref.document_id} · revision {ref.revision} · excerpt{' '}
                  {ref.ordinal}
                </p>
              ))}
              {direct.memory_ids.map((id) => (
                <p key={id}>Memory {id}</p>
              ))}
            </section>
          )}
        </>
      )}
      {durable && (
        <>
          <h3>Saved runs</h3>
          <button
            type="button"
            className="button-secondary"
            disabled={busy}
            onClick={() => setReload((value) => value + 1)}
          >
            Refresh history
          </button>
          {runs.map((row) => (
            <article className="feedback" key={row.id}>
              <p role="status">{row.state.replaceAll('_', ' ')}</p>
              {row.model_route && (
                <p style={{ overflowWrap: 'anywhere' }}>
                  Bound model: {row.model_route.alias}
                  {row.model_route.mode === 'registered' && (
                    <>
                      {' '}
                      · revision {row.model_route.revision} ·{' '}
                      {row.model_route.device}
                    </>
                  )}
                </p>
              )}
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                {row.prompt}
              </pre>
              <RunUsage row={row} />
              {row.prompt_accounting && (
                <details>
                  <summary>
                    Shared tokens remaining · {row.prompt_accounting.input_remaining} input
                    {' · '}{row.prompt_accounting.output_remaining} output
                  </summary>
                  <p>
                    Reserved across this objective · {row.prompt_accounting.input_reserved} of{' '}
                    {row.prompt_accounting.input_limit} input · {row.prompt_accounting.output_reserved} of{' '}
                    {row.prompt_accounting.output_limit} output
                  </p>
                  {row.prompt_accounting.nodes.map(item => (
                    <p key={item.node}>
                      {item.node} · {item.state} · {item.input_tokens} input reserved ·{' '}
                      {item.output_tokens} output reserved
                      {item.actual_output_tokens !== null && ` · ${item.actual_output_tokens} output used`}
                      {item.blocked_reason && ' · ' + item.blocked_reason}
                    </p>
                  ))}
                </details>
              )}
              {row.node_tool_activity?.map((item) => (
                <section key={item.task_id}>
                  <p>
                    {item.task_id} · {item.agent} · {item.tool} ·{' '}
                    {item.state === 'requested' && item.dispatched_at
                      ? 'outcome unresolved'
                      : item.state}
                  </p>
                  <p>
                    Payload SHA-256: {item.payload_digest} · Expires{' '}
                    {new Date(item.expires_at).toLocaleString()}
                  </p>
                  {item.invocation_id && <p>Invocation {item.invocation_id}</p>}
                  {active(row) &&
                    !item.dispatched_at &&
                    ['available', 'requested'].includes(item.state) && (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => {
                          if (
                            window.confirm('Revoke only ' + item.task_id + '?')
                          )
                            void send({
                              operation: 'revoke_node_tool',
                              workspace_id: workspaceId,
                              id: row.id,
                              task_id: item.task_id,
                              consent: true,
                            });
                        }}
                      >
                        Revoke {item.task_id}
                      </button>
                    )}
                </section>
              ))}
              {row.grant && (
                <>
                  <p>
                    {row.grant.agent} · {row.grant.tool} ·{' '}
                    {row.tool_revoked_at
                      ? 'revoked'
                      : row.tool_dispatched_at && row.tool_state === 'requested'
                        ? 'outcome unresolved'
                        : (row.tool_state ??
                          (active(row) ? 'available' : 'unused'))}
                    {row.tool_task_id && ' · assignment ' + row.tool_task_id}
                    {row.tool_invocation && ' · ' + row.tool_invocation}
                  </p>
                  {active(row) &&
                    !row.tool_revoked_at &&
                    !row.tool_dispatched_at &&
                    (!row.tool_invocation ||
                      (row.tool_task_id && row.tool_state === 'requested')) && (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => {
                          if (
                            window.confirm('Revoke the unused tool permission?')
                          )
                            void send({
                              operation: 'revoke_tool',
                              workspace_id: workspaceId,
                              id: row.id,
                              consent: true,
                            });
                        }}
                      >
                        Revoke tool permission
                      </button>
                    )}
                </>
              )}
              {active(row) && row.activity && (
                <ul aria-label="Agent activity">
                  {row.activity.map((task) => (
                    <li key={task.id}>
                      {task.role} · {task.state}
                    </li>
                  ))}
                </ul>
              )}
              {row.result && <Result result={row.result} />}
              {row.error_code && <p role="alert">{row.error_code}</p>}
              {row.knowledge_refs?.map((ref) => (
                <p key={ref.kind + ref.id + ref.ordinal}>
                  {ref.kind} · {ref.id}{' '}
                  {ref.revision &&
                    ' · revision ' + ref.revision + ' · excerpt ' + ref.ordinal}
                </p>
              ))}
              {row.parent_id && <p>Previous turn: {row.parent_id}</p>}
              {!active(row) && row.mode === mode && (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => {
                    setPolicy(row.policy ?? defaultPolicy);
                    setPrompt(row.prompt);
                    setMaximum(row.max_output);
                    setSave(true);
                    setTool('');
                    setMixed(false);
                    setDocuments(false);
                    setMemories(false);
                    setParent(null);
                  }}
                >
                  Edit or regenerate as a new run
                </button>
              )}
              {active(row) ? (
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => {
                    if (window.confirm('Cancel this local run?'))
                      void send({
                        operation: 'cancel',
                        workspace_id: workspaceId,
                        id: row.id,
                      });
                  }}
                >
                  Cancel
                </button>
              ) : (
                <>
                  {mode === 'chat' &&
                    row.mode === 'chat' &&
                    row.state === 'succeeded' && (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => {
                          setSave(true);
                          setDocuments(false);
                          setMemories(false);
                          setParent(row.id);
                        }}
                      >
                        Continue conversation
                      </button>
                    )}
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => {
                      if (window.confirm('Remove this saved local run?'))
                        void send({
                          operation: 'forget',
                          workspace_id: workspaceId,
                          id: row.id,
                        });
                    }}
                  >
                    Forget run
                  </button>
                </>
              )}
            </article>
          ))}
        </>
      )}
    </section>
  );
}
