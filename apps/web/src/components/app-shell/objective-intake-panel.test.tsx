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
