import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import ObjectiveIntakePanel from './objective-intake-panel';

const workspace = '11111111-1111-4111-8111-111111111111';

afterEach(() => vi.unstubAllGlobals());

function change(field: HTMLElement, value: string) {
  fireEvent.change(field, { target: { value } });
}

function editPair() {
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Objective instructions'), 'Count words and compare versions');
  const add = screen.getByText('Add output');
  fireEvent.click(add);
  fireEvent.click(add);
  screen.getAllByLabelText('Outcome').forEach((field, i) => change(field, 'Result ' + i));
  screen.getAllByLabelText('Completion criteria').forEach(field => change(field, 'Checked'));
  return screen.getByText('Save objective');
}

it('allows a tool root after adding a dependent output, with no hidden model grant', async () => {
  const fetcher = vi.fn().mockResolvedValue(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  const save = editPair();
  fireEvent.click(screen.getByLabelText('Include strict-free Gemini readiness'));
  change(screen.getByLabelText('Optional strict-free specialist model'), 'models/example');
  const selectors = screen.getAllByLabelText('Separate operation');
  expect(selectors).toHaveLength(2);
  change(selectors[0], 'text_stats');
  expect(save).toBeDisabled();
  change(screen.getByLabelText('Exact tool input'), 'First input');
  change(selectors[1], 'sha256');
  change(screen.getAllByLabelText('Exact tool input')[1], 'Second input');
  fireEvent.click(screen.getByLabelText('Depends on output 1'));
  fireEvent.click(save);
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(1));
  expect(fetcher.mock.calls[0][0]).toBe('/api/ai/objectives');
  const { intake } = JSON.parse(fetcher.mock.calls[0][1].body);
  expect(intake.deliverables[0].operation.tool).toBe('text_stats');
  expect(intake.deliverables[1].after).toEqual(['output_1']);
  expect(intake.deliverables[1]).not.toHaveProperty('hosted_model');
});

it('requires a valid mandatory path before saving', () => {
  const save = editPair();
  const [first, second] = screen.getAllByLabelText('Required');
  fireEvent.click(first);
  fireEvent.click(screen.getByLabelText('Depends on output 1'));
  expect(screen.getByText(/cannot depend on an optional output/)).toBeInTheDocument();
  expect(save).toBeDisabled();
  fireEvent.click(second);
  expect(screen.getByText(/at least one required/)).toBeInTheDocument();
  expect(save).toBeDisabled();
  fireEvent.click(first);
  expect(save).toBeEnabled();
});

it('clears a specialist selection when hosted readiness is removed', () => {
  editPair();
  const hosted = screen.getByLabelText('Include strict-free Gemini readiness');
  fireEvent.click(hosted);
  change(screen.getByLabelText('Optional strict-free specialist model'), 'models/example');
  fireEvent.click(hosted);
  fireEvent.click(hosted);
  expect(screen.getByLabelText('Optional strict-free specialist model')).toHaveValue('');
});

it('keeps status and history available without offering an unsupported run or stale publication', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ ...current, state: 'ready_for_planning', version: 3, answers: {},
      intake: { instructions: 'Summarize this', missing_inputs: [] }, tool_run_blocker: 'Review local model fit.' }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }))
    .mockResolvedValueOnce(Response.json([{ title: 'Synthesis', id: 'saved', plan_id: 'plan', version: 1,
      status: 'draft', objective_version: 2, steps_total: 3, steps_succeeded: 2, steps_skipped: 1,
      steps_failed: 0, required_total: 2, required_succeeded: 2, created_at: '2026-12-01T12:00:00Z' }]));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  expect(await screen.findByText('Review local model fit.')).toBeInTheDocument();
  expect(screen.queryByText('Run objective once')).not.toBeInTheDocument();
  expect(screen.getByText('Review inputs, permissions and run status')).toBeEnabled();
  fireEvent.click(screen.getByText('View autonomous results'));
  expect(await screen.findByText(/Objective revision 2 · Historical result/)).toBeInTheDocument();
  expect(screen.getByText(/2 of 2 required steps succeeded/)).toBeInTheDocument();
  expect(screen.queryByText('Publish result')).not.toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledTimes(3);
});

it('requires assignment of every exact source and sends only a revision for review', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const intake = { instructions: 'Compare findings', missing_inputs: [],
    sources: [{ id: 'first', ordinal: 0, retrieval: { receipt_id: 'receipt' } }, { id: 'second' }] };
  const review = { targets: [{ id: 'work_1', label: 'Summary' }, { id: 'work_3', label: 'Analysis' }],
    sources: [{ label: 'Document chunk 0', selected: '' }, { label: 'Private memory', selected: '' }] };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ ...current, state: 'ready_for_planning', version: 4,
      intake, answers: {}, evidence_review: review }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  const save = await screen.findByText('Save evidence assignments');
  expect(save).toBeDisabled();
  change(screen.getByLabelText('Document chunk 0'), 'work_3');
  expect(save).toBeDisabled();
  change(screen.getByLabelText('Private memory'), 'work_1');
  fireEvent.click(save);
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(3));
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toEqual({
    workspace_id: workspace, id, version: 4, intake, operation: 'revise',
    source_assignments: ['work_3', 'work_1'], request_id: expect.any(String),
  });
});

it('keeps a prior clarification editable until the user saves it against the current version', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ ...current, state: 'clarification_required', version: 3,
      intake: { instructions: 'Summarize', missing_inputs: [{ id: 'style', question: 'Which format?' }] },
      answers: {}, previous_answers: { style: { version: 2, answer: 'Table' } } }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  const review = await screen.findByText('Review answer from version 2');
  const field = screen.getByLabelText('Which format?');
  expect(field).toHaveValue('');
  expect(screen.getByText('Save clarification')).toBeDisabled();
  fireEvent.click(review);
  expect(field).toHaveValue('Table');
  change(field, 'Short table');
  expect(review).toBeDisabled();
  expect(fetcher).toHaveBeenCalledTimes(2);
  fireEvent.click(screen.getByText('Save clarification'));
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(3));
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toMatchObject({
    id, version: 3, operation: 'clarify', answers: { style: 'Short table' },
  });
});

it('shortlists first and only attaches the reviewed references on a separate revision', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const option = { label: 'Shortlist answer', turn: 'turn', anchor: 'anchor', digest: 'a'.repeat(64) };
  const intake = { instructions: 'Summarize earlier findings', missing_inputs: [], sources: [] };
  const draft = { ...intake, sources: [{ id: 'turn', kind: 'conversation_turn', digest: option.digest }] };
  const view = { ...current, version: 4, state: 'ready_for_planning', intake, answers: {} };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ ...view, shortlist_options: [option] }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...current, state: 'candidate_selected' }))
    .mockResolvedValueOnce(Response.json({ ...view, shortlist_options: [{ ...option, selection: 'selection', label: 'Remove from shortlist' }],
      shortlist_revision: JSON.stringify(draft) }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Shortlist answer'));
  const attach = await screen.findByText('Attach shortlisted answers as a new revision');
  const command = (n: number) => JSON.parse(fetcher.mock.calls[n][1].body);
  expect(command(2)).toMatchObject({ id, operation: 'clarify_candidate', version: 4,
    anchor_turn_id: 'anchor', candidate_turn_id: 'turn', candidate_text_digest: option.digest });
  expect(command(2)).not.toHaveProperty('intake');
  expect(command(3).operation).toBe('read');
  fireEvent.click(attach);
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(5));
  expect(command(4)).toMatchObject({ id, operation: 'revise', version: 4, intake: draft });
});

it('binds an optional review note to its release, enforces UTF-8 bytes and refreshes without dispatch', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const note = { anchor: 'work_1', outcome: 'Add chart', key: 'optional_extra', answer: '', digest: 'a'.repeat(64) };
  const view = { ...current, version: 3, state: 'admitted', intake: { instructions: 'Summarize', missing_inputs: [] } };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json({ ...view, release_notes: [note] }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...current, state: 'clarified' }))
    .mockResolvedValueOnce(Response.json({ ...view, release_notes: [{ ...note, answer: 'Line chart' }] }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  const field = await screen.findByLabelText('Add chart');
  change(field, 'é'.repeat(201));
  expect(screen.getByText('Save review note')).toBeDisabled();
  change(field, 'Line chart');
  fireEvent.click(screen.getByText('Save review note'));
  await screen.findByText('Add chart · Line chart');
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toMatchObject({
    operation: 'clarify_released', id, version: 3, anchor: 'work_1', released_digest: note.digest,
    answers: { optional_extra: 'Line chart' },
  });
  expect(fetcher).toHaveBeenCalledTimes(4);
});

it.each(['save', 'edited', 'stale'] as const)('binds proposed evidence changes to the reviewed revision (%s)', async mode => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const intake = { instructions: 'Compare sources', missing_inputs: [], sources: [] };
  const view = { ...current, version: 4, state: 'ready_for_planning', intake, answers: {} };
  const proposal = {
    id: '33333333-3333-4333-8333-333333333333', state: 'awaiting_review', digest: 'a'.repeat(64),
    revision: 1, intake_version: mode === 'stale' ? 3 : 4, compaction_action: 'Use all proposed excerpts',
    review_notes: ['Source 1 keeps 525 characters and omits 275.'],
    plan: { tasks: [], strategy: 'direct', routes: [], requirements: [], blockers: ['exact_source_review_required'],
      capabilities: { local_text: 'unknown', gemini: 'unavailable' } },
  };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [proposal] }))
    .mockResolvedValueOnce(Response.json({ ...view, version: 5 }))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [] }));
  vi.stubGlobal('fetch', fetcher);
  vi.stubGlobal('confirm', vi.fn().mockReturnValueOnce(false).mockReturnValueOnce(true));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  await screen.findByText(proposal.review_notes[0]);
  if (mode === 'stale') {
    expect(screen.queryByText(proposal.compaction_action)).not.toBeInTheDocument();
    return;
  }
  const button = screen.getByText(proposal.compaction_action);
  if (mode === 'edited') {
    change(screen.getByLabelText('Full objective JSON'), '{"instructions":"Unsaved draft"}');
    expect(button).toBeDisabled();
    return;
  }
  fireEvent.click(button);
  expect(fetcher).toHaveBeenCalledTimes(2);
  fireEvent.click(button);
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(4));
  expect(JSON.parse(fetcher.mock.calls[2][1].body)).toEqual({
    operation: 'apply_compaction', id, workspace_id: workspace, version: 4, request_id: expect.any(String),
    proposal_id: proposal.id, digest: proposal.digest, confirmed: true,
  });
  expect(JSON.parse(fetcher.mock.calls[3][1].body).operation).toBe('plans');
  expect(screen.queryByText(proposal.compaction_action)).not.toBeInTheDocument();
});

it.each(['accepted', 'superseded', 'stale'])('scopes local settlement summaries to the current accepted plan (%s)', async mode => {
  const id = '22222222-2222-4222-8222-222222222222';
  const current = { workspace_id: workspace, id, execution_authorized: false };
  const view = { ...current, version: 4, state: 'ready_for_planning', answers: {},
    intake: { instructions: 'Compare sources', missing_inputs: [], sources: [] } };
  const proposal = {
    id: '33333333-3333-4333-8333-333333333333', state: mode === 'stale' ? 'accepted' : mode,
    digest: 'a'.repeat(64), revision: 2, intake_version: mode === 'stale' ? 3 : 4,
    evidence_summary: 'Local evidence · 1 of 2 prompts settled · 123 input and 11 output tokens settled',
    review_notes: ['work_3 · source positions 2 · uncertain · observed output unknown'],
    plan: { tasks: [], strategy: 'direct', routes: [], requirements: [], blockers: [],
      capabilities: { local_text: 'unknown', gemini: 'unavailable' } },
  };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...current, proposals: [proposal] }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  await screen.findByText(proposal.review_notes[0]);
  expect(!!screen.queryByText(proposal.evidence_summary)).toBe(mode === 'accepted');
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it('drops revised text when switching to optional single-text hashing', async () => {
  const fetcher = vi.fn().mockResolvedValue(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Task'), 'revision_report');
  change(screen.getByLabelText('Revised text'), 'Excluded');
  change(screen.getByLabelText('Task'), 'summary_optional_sha256');
  expect(screen.queryByLabelText('Revised text')).toBeNull();
  change(screen.getByLabelText('Original text'), 'Before');
  fireEvent.click(screen.getByText('Save local text task'));
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(1));
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({
    id: expect.any(String), workspace_id: workspace, operation: 'save_tool_draft',
    task: 'summary_optional_sha256', original: 'Before',
  });
});

it.each(['revision_report', 'revision_report_sha256', 'revision_report_optional_sha256'])('saves %s inputs without dispatching a tool', async task => {
  const fetcher = vi.fn().mockResolvedValue(new Response(null, { status: 409 }));
  vi.stubGlobal('fetch', fetcher);
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Task'), task);
  const save = screen.getByText('Save local text task');
  change(screen.getByLabelText('Original text'), 'Before');
  expect(save).toBeDisabled();
  change(screen.getByLabelText('Revised text'), 'x'.repeat(490));
  expect(save).toBeDisabled();
  change(screen.getByLabelText('Revised text'), 'one\n--- revised ---\ntwo');
  expect(save).toBeDisabled();
  expect(screen.getByText(/Remove the reserved/)).toBeInTheDocument();
  expect(fetcher).not.toHaveBeenCalled();
  change(screen.getByLabelText('Revised text'), '🌲'.repeat(489));
  expect(save).toBeEnabled();
  change(screen.getByLabelText('Revised text'), 'After');
  fireEvent.click(save);
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(1));
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({
    id: expect.any(String), workspace_id: workspace, operation: 'save_tool_draft',
    task, original: 'Before', revised: 'After',
  });
});

it('shows a linked recovery overview without publishing, requeuing or opening the draft', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const draft = '33333333-3333-4333-8333-333333333333';
  const scope = { workspace_id: workspace, id, execution_authorized: false };
  const view = { ...scope, state: 'ready_for_planning', version: 1, answers: {},
    intake: { instructions: 'Compare', missing_inputs: [] } };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...scope, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: {
      summary: 'Original run incomplete', capacity: 'Idle', owner: false, permissions: [], steps: [],
      queue_notice: 'Outside this run when queued · sha256.',
      dispatch_notice: 'Unconfirmed tool outcomes · <b>example</b>.',
      activity: { summary: 'Attempt 1', plan: id, timing: 'Done', usage: 'Local', steps: [], events: [],
        performance: ['Elapsed from assignment to job finish · 912 ms', 'agent_aabbccdd_0 · text_stats'],
        impact: ['revised failed. Required · line_diff.'] },
      remaining: { draft, overview: 'Net change · +1 word\nline_diff · recovery run' },
    } }));
  vi.stubGlobal('fetch', (url: string, request: RequestInit) => url === '/api/ai/worker-availability'
    ? Promise.resolve(Response.json({}, { status: 503 })) : fetcher(url, request));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  fireEvent.click(screen.getByText('Plan an objective'));
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  const overview = await screen.findByRole('region', { name: 'Recovery overview', hidden: true });
  expect(screen.getByText('Outside this run when queued · sha256.')).toBeVisible();
  expect(screen.getByText('Unconfirmed tool outcomes · <b>example</b>.')).toBeVisible();
  expect(screen.getByText('Dependency impact')).toBeInTheDocument();
  fireEvent.click(screen.getByText('Assignments and resource use'));
  expect(screen.getByText('Time and agent usage')).toBeVisible();
  expect(screen.getByText('Elapsed from assignment to job finish · 912 ms')).toBeVisible();
  expect(screen.getByText('agent_aabbccdd_0 · text_stats')).toBeVisible();
  const execution = screen.getByRole('region', { name: 'Current execution', hidden: true });
  expect(execution).toHaveTextContent('revised failed. Required · line_diff.');
  expect(execution.querySelector('details')).not.toHaveTextContent('revised failed');
  expect(overview).toHaveTextContent('Net change · +1 word');
  expect(overview).toHaveTextContent('line_diff · recovery run');
  expect(overview.querySelectorAll('button')).toHaveLength(1);
  expect(screen.getByText('Open recovery draft')).toBeEnabled();
  expect(fetcher.mock.calls.map(([, request]) => JSON.parse(request.body).operation))
    .toEqual(['read', 'plans', 'review_tools']);
});

it('returns from a recovery review to the original with scoped reads only', async () => {
  const id = '33333333-3333-4333-8333-333333333333';
  const original = '22222222-2222-4222-8222-222222222222';
  const scope = { workspace_id: workspace, id, execution_authorized: false };
  const view = { ...scope, state: 'ready_for_planning', version: 1, answers: {},
    intake: { instructions: 'Remaining work', missing_inputs: [] } };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...scope, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: {
      summary: 'Recovery', capacity: 'Idle', owner: false, permissions: [], steps: [],
      original: { id: original, overview: '3 tool dispatches across both runs' },
    } }))
    .mockResolvedValueOnce(Response.json({ ...view, id: original, version: 3 }))
    .mockResolvedValueOnce(Response.json({ ...scope, id: original, proposals: [] }));
  vi.stubGlobal('fetch', (url: string, request: RequestInit) => url === '/api/ai/worker-availability'
    ? Promise.resolve(Response.json({}, { status: 503 })) : fetcher(url, request));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  fireEvent.click(screen.getByText('Plan an objective'));
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  expect(await screen.findByText('3 tool dispatches across both runs')).toBeVisible();
  expect(fetcher).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByText('Open original objective'));
  await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(5));
  expect(screen.getByLabelText('Saved objective ID')).toHaveValue(original);
  expect(screen.queryByText('Open original objective')).not.toBeInTheDocument();
  expect(fetcher.mock.calls.slice(3).map(([, request]) => JSON.parse(request.body))).toEqual([
    { workspace_id: workspace, id: original, operation: 'read' },
    { workspace_id: workspace, id: original, operation: 'plans' },
  ]);
});

it('shows the permission impact before confirming only the reviewed queue request', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const scope = { workspace_id: workspace, id, execution_authorized: false };
  const view = { ...scope, state: 'ready_for_planning', version: 2, answers: {},
    intake: { instructions: 'Compare', missing_inputs: [] } };
  const digest = 'd'.repeat(64);
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...scope, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: {
      summary: 'No saved tool run.', capacity: 'Idle', owner: false, permissions: [], steps: [], digest,
      permission_review: ['Dependency level 1 · original (required)', 'Unavailable · extra (optional) · sha256 permission missing'],
    } }))
    .mockResolvedValueOnce(Response.json(view));
  vi.stubGlobal('fetch', (url: string, request: RequestInit) => url === '/api/ai/worker-availability'
    ? Promise.resolve(Response.json({}, { status: 503 })) : fetcher(url, request));
  vi.stubGlobal('confirm', vi.fn().mockReturnValueOnce(false).mockReturnValueOnce(true));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  fireEvent.click(screen.getByText('Plan an objective'));
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  const preview = await screen.findByRole('region', { name: 'Permissions by step' });
  expect(preview).toHaveTextContent('original (required)');
  expect(preview).toHaveTextContent('sha256 permission missing');
  fireEvent.click(screen.getByText('Queue tool run'));
  expect(fetcher).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByText('Queue tool run'));
  await waitFor(() => expect(screen.queryByText('Queue tool run')).not.toBeInTheDocument());
  expect(fetcher).toHaveBeenCalledTimes(4);
  expect(JSON.parse(fetcher.mock.calls[3][1].body)).toEqual({
    operation: 'queue_tools', workspace_id: workspace, id, version: 2, confirmed: true, digest,
  });
});

it.each(['refreshed', 'other revision', 'other actor', 'second conflict', 'network error'])(
  'checks tool state without repeating a queue write after a conflict (%s)', async scenario => {
    const id = '22222222-2222-4222-8222-222222222222';
    const actor = '33333333-3333-4333-8333-333333333333';
    const scope = { workspace_id: workspace, actor_id: actor, id, execution_authorized: false };
    const view = { ...scope, state: 'ready_for_planning', version: 2, answers: {},
      intake: { instructions: 'Compare', missing_inputs: [] } };
    const review = { capacity: 'Idle', owner: false, permissions: [], steps: [] };
    const fetcher = vi.fn()
      .mockResolvedValueOnce(Response.json(view))
      .mockResolvedValueOnce(Response.json({ ...scope, proposals: [] }))
      .mockResolvedValueOnce(Response.json({ ...view, tool_review: {
        ...review, summary: 'Review', digest: 'd'.repeat(64),
      } }))
      .mockResolvedValueOnce(new Response(null, { status: scenario === 'network error' ? 503 : 409 }))
      .mockResolvedValueOnce(scenario === 'second conflict' ? new Response(null, { status: 409 }) :
        Response.json({ ...view, version: scenario === 'other revision' ? 3 : 2,
          actor_id: scenario === 'other actor' ? id : actor,
          tool_review: { ...review, summary: 'Updated review', blocker: 'Permission required' } }));
    vi.stubGlobal('fetch', fetcher);
    vi.stubGlobal('confirm', vi.fn().mockReturnValue(true));
    render(<ObjectiveIntakePanel workspace={workspace} />);
    change(screen.getByLabelText('Saved objective ID'), id);
    fireEvent.click(screen.getByText('Read objective and history'));
    fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
    fireEvent.click(await screen.findByText('Queue tool run'));
    if (scenario === 'refreshed') {
      expect(await screen.findByText(/Action unconfirmed/)).toBeInTheDocument();
      expect(screen.getByText('Permission required')).toBeInTheDocument();
    } else {
      expect(await screen.findByText(/Objective state could not be confirmed/)).toBeInTheDocument();
      expect(screen.queryByText('Updated review')).not.toBeInTheDocument();
    }
    expect(screen.queryByText('Queue tool run')).not.toBeInTheDocument();
    const calls = fetcher.mock.calls.map(([, request]) => JSON.parse(request.body));
    expect(calls.filter(c => c.operation === 'queue_tools')).toHaveLength(1);
    expect(calls.slice(4)).toEqual(scenario === 'network error' ? [] :
      [{ operation: 'review_tools', workspace_id: workspace, id, version: 2 }]);
  },
);

it.each([true, false])('confirms only the reviewed permission change and refreshes a conflict (active %s)', async active => {
  const id = '22222222-2222-4222-8222-222222222222';
  const actor_id = '33333333-3333-4333-8333-333333333333';
  const scope = { workspace_id: workspace, id, actor_id, execution_authorized: false };
  const view = { ...scope, state: 'ready_for_planning', version: 2, answers: {},
    intake: { instructions: 'Compare', missing_inputs: [] } };
  const digest = 'e'.repeat(64);
  const permission = { name: 'sha256', active, label: 'Hash', impact: 'Optional · original_sha256, line_diff', digest };
  const review = { summary: 'Review', capacity: 'Idle', owner: true, permissions: [permission], steps: [] };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...scope, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: { ...review, digest: 'd'.repeat(64) } }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: { ...review, permissions: [], summary: 'Updated review' } }));
  vi.stubGlobal('fetch', fetcher);
  vi.stubGlobal('confirm', vi.fn().mockReturnValueOnce(false).mockReturnValueOnce(true));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  expect(await screen.findByText(permission.impact)).toBeInTheDocument();
  const button = screen.getByText(active ? 'Revoke workspace permission' : 'Allow across workspace for one hour');
  fireEvent.click(button);
  expect(fetcher).toHaveBeenCalledTimes(3);
  fireEvent.click(button);
  expect(await screen.findByText('Updated review')).toBeInTheDocument();
  expect(fetcher.mock.calls.slice(3).map(([, request]) => JSON.parse(request.body))).toEqual([
    { operation: 'tool_permission', workspace_id: workspace, id, version: 2,
      capability: 'sha256', enabled: !active, confirmed: true, digest },
    { operation: 'review_tools', workspace_id: workspace, id, version: 2 },
  ]);
});

it.each([
  ['stop_tools', 'Cancel tool run'],
  ['save_remaining', 'Save recovery draft'],
  ['publish_tool_result', 'Publish this result'],
])('refreshes the saved revision after a %s conflict without replaying the write', async (operation, label) => {
  const id = '22222222-2222-4222-8222-222222222222';
  const actor_id = '33333333-3333-4333-8333-333333333333';
  const digest = 'a'.repeat(64);
  const view = { workspace_id: workspace, actor_id, id, execution_authorized: false,
    state: 'ready_for_planning', version: 2, answers: {}, intake: { instructions: 'Compare', missing_inputs: [] } };
  const review = { capacity: 'Idle', owner: false, permissions: [], steps: [] };
  const action = operation === 'stop_tools' ? { request_id: id, request_version: 1 }
    : operation === 'save_remaining' ? { remaining: { plan: id, digest, steps: ['count'], notice: 'Required only in the new draft.' } }
    : { results: [{ id, plan: id, title: 'Report', answer: 'Done', status: 'draft', publishable: true, version: 1, digest }] };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...view, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: { ...review, summary: 'Review', ...action } }))
    .mockResolvedValueOnce(new Response(null, { status: 409 }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: { ...review, summary: 'Updated review' } }));
  vi.stubGlobal('fetch', (url: string, request: RequestInit) => url === '/api/ai/worker-availability'
    ? Promise.resolve(Response.json({}, { status: 503 })) : fetcher(url, request));
  vi.stubGlobal('confirm', vi.fn().mockReturnValue(true));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  fireEvent.click(screen.getByText('Plan an objective'));
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  if (operation === 'save_remaining') {
    fireEvent.click(await screen.findByText('Review unsent work'));
    expect(screen.getByText('Required only in the new draft.')).toBeVisible();
  }
  fireEvent.click(await screen.findByText(label));
  expect(await screen.findByText(/Action unconfirmed/)).toBeInTheDocument();
  expect(screen.getByText('Updated review')).toBeInTheDocument();
  expect(screen.queryByText(label)).not.toBeInTheDocument();
  const writes = fetcher.mock.calls.slice(3).map(([, request]) => JSON.parse(request.body));
  expect(writes).toEqual([
    expect.objectContaining({ operation, id, workspace_id: workspace, version: 2, confirmed: true }),
    { operation: 'review_tools', id, workspace_id: workspace, version: 2 },
  ]);
});

it('clears private draft fields and aborts a pending read on a workspace switch', async () => {
  const fetcher = vi.fn().mockImplementation(() => new Promise(() => {}));
  vi.stubGlobal('fetch', fetcher);
  const { rerender } = render(<ObjectiveIntakePanel workspace={workspace} />);
  change(screen.getByLabelText('Objective instructions'), 'Private notes');
  change(screen.getByLabelText('Saved objective ID'), '22222222-2222-4222-8222-222222222222');
  fireEvent.click(screen.getByText('Read objective and history'));
  const signal = fetcher.mock.calls[0][1].signal;
  expect(signal.aborted).toBe(false);
  rerender(<ObjectiveIntakePanel workspace="33333333-3333-4333-8333-333333333333" />);
  expect(signal.aborted).toBe(true);
  expect(screen.getByLabelText('Saved objective ID')).toHaveValue('');
  expect(screen.getByLabelText('Objective instructions')).toHaveValue('');
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it('pauses live tool updates when a different actor returns the same run', async () => {
  const id = '22222222-2222-4222-8222-222222222222';
  const actor_id = '33333333-3333-4333-8333-333333333333';
  const view = { workspace_id: workspace, actor_id, id, execution_authorized: false,
    state: 'ready_for_planning', version: 2, answers: {}, intake: { instructions: 'Compare', missing_inputs: [] } };
  const review = { run_id: id, live: true, capacity: 'Idle', owner: false, permissions: [], steps: [] };
  const fetcher = vi.fn()
    .mockResolvedValueOnce(Response.json(view))
    .mockResolvedValueOnce(Response.json({ ...view, proposals: [] }))
    .mockResolvedValueOnce(Response.json({ ...view, tool_review: { ...review, summary: 'Last confirmed' } }))
    .mockResolvedValueOnce(Response.json({ ...view, actor_id: id, tool_review: { ...review, summary: 'Other actor' } }));
  vi.stubGlobal('fetch', (url: string, request: RequestInit) => url === '/api/ai/worker-availability'
    ? Promise.resolve(Response.json({}, { status: 503 })) : fetcher(url, request));
  render(<ObjectiveIntakePanel workspace={workspace} />);
  fireEvent.click(screen.getByText('Plan an objective'));
  change(screen.getByLabelText('Saved objective ID'), id);
  fireEvent.click(screen.getByText('Read objective and history'));
  fireEvent.click(await screen.findByText('Review inputs, permissions and run status'));
  expect(await screen.findByText(/Last known sandbox state/, {}, { timeout: 5000 })).toBeInTheDocument();
  expect(screen.queryByText('Other actor')).not.toBeInTheDocument();
  expect(screen.getByText('Last confirmed')).toBeInTheDocument();
  expect(fetcher).toHaveBeenCalledTimes(4);
}, 8000);
