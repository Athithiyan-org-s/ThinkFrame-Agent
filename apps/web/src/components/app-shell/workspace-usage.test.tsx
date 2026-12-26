import { afterEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import fixture from '../../../../../packages/contracts/fixtures/usage-summary.json';
import { WorkspaceUsage } from './workspace-usage';

const base = fixture.summary;

function show() {
  render(
    <WorkspaceUsage
      workspaceId={base.workspace_id}
      organizationId={base.organization_id}
      initialFrom="2026-12-06"
      initialTo="2026-12-07"
    />,
  );
  fireEvent.click(screen.getByRole('button', { name: 'Load workspace usage' }));
}

afterEach(() => vi.unstubAllGlobals());

describe('workspace usage presentation', () => {
  it('distinguishes claimed records from settlement and preserves unknown cost', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(Response.json({ data: base })),
    );
    show();
    expect(await screen.findByText('Workspace usage loaded.')).toBeVisible();
    expect(screen.getByText('Unknown cost')).toBeVisible();
    expect(screen.getByText('Tokens not settled')).toBeVisible();
    expect(
      screen.getByText('Workspace quota limit: unavailable.'),
    ).toBeVisible();
  });

  it('shows an empty cohort without inventing settled tokens', async () => {
    const empty = {
      ...base,
      counts: Object.fromEntries(
        Object.keys(base.counts).map((key) => [key, 0]),
      ),
      settled_usage: null,
      history: [],
      next_cursor: null,
    };
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(Response.json({ data: empty })),
    );
    show();
    expect(
      await screen.findByText('No reservations in this range.'),
    ).toBeVisible();
    expect(
      screen.getByText('No confirmed settlement in this range.'),
    ).toBeVisible();
  });

  it('shows restricted access rather than a zero report', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(new Response(null, { status: 403 })),
    );
    show();
    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Usage is restricted to workspace owners and administrators.',
    );
    expect(screen.queryByText('No reservations in this range.')).toBeNull();
  });
});
