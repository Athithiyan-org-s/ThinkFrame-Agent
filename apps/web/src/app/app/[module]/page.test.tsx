import { describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import ModulePlaceholder from './page';

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: vi.fn(async () => ({ auth: { getUser: async () => ({ data: { user: null } }) } })),
}));
vi.mock('next/headers', () => ({ cookies: vi.fn() }));
vi.mock('@/server/ai/python-offline', () => ({
  offlineUiEnabled: () => false,
}));

describe('planned module placeholders', () => {
  it.each([
    ['agents', 'Agents', 'Phase 06'],
    ['agent-teams', 'Agent teams', 'Phase 07'],
    ['workflows', 'Workflows', 'Phase 10'],
    ['activity', 'Activity', 'Phase 12'],
  ])(
    'shows the accurate status and owning phase for %s',
    async (module, title, phase) => {
      const page = await ModulePlaceholder({
        params: Promise.resolve({ module }),
      });
      render(page);
      expect(
        screen.getByRole('heading', { name: title + ' is not available yet' }),
      ).toBeTruthy();
      expect(
        screen.getByText(new RegExp('Planned capability.*' + phase)),
      ).toBeTruthy();
      expect(screen.getByRole('note')).toHaveTextContent(phase);
      expect(
        screen.getByText(
          /does not execute, save, connect, or display simulated records/,
        ),
      ).toBeTruthy();
      expect(
        screen.getByRole('link', { name: 'Return to dashboard' }),
      ).toHaveAttribute('href', '/app');
    },
  );
});

it.each(['knowledge', 'integrations'])('requires a verified account before rendering %s', async (module) => {
  expect(await ModulePlaceholder({ params: Promise.resolve({ module }) })).toBeNull();
});
