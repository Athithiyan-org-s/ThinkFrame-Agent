import { afterEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, within } from '@testing-library/react';
import fixture from '../../../../../../packages/contracts/fixtures/model-hub.json';
import ModelHubClient from './model-hub';

afterEach(() => vi.unstubAllGlobals());

describe('authenticated Model Hub presentation', () => {
  it('loads details through the API and renders availability without execution controls', async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json({ data: fixture.page }))
      .mockResolvedValueOnce(Response.json({ data: fixture.detail }));
    vi.stubGlobal('fetch', fetcher);
    render(<ModelHubClient />);
    await screen.findByRole('heading', { name: 'Synthetic Hub Alpha' });
    fireEvent.click(
      screen.getByRole('button', {
        name: 'View details for Synthetic Hub Alpha',
      }),
    );
    const details = screen.getByRole('region', { name: 'Model details' });
    expect(
      await within(details).findByText('fixture/hub-alpha:free'),
    ).toBeVisible();
    expect(within(details).getByText('Execution is disabled.')).toBeVisible();
    expect(fetcher.mock.calls[1][0]).toContain(
      'modelId=fixture%2Fhub-alpha%3Afree',
    );
    expect(screen.queryByRole('button', { name: 'Run model' })).toBeNull();
  });

  it('searches and filters, showing a genuine empty result', async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json({ data: fixture.page }))
      .mockResolvedValueOnce(
        Response.json({ data: { ...fixture.page, matching: 0, models: [] } }),
      );
    vi.stubGlobal('fetch', fetcher);
    render(<ModelHubClient />);
    await screen.findByRole('heading', { name: 'Synthetic Hub Alpha' });
    fireEvent.change(screen.getByLabelText('Search models'), {
      target: { value: 'missing' },
    });
    fireEvent.change(screen.getByLabelText('Input capability'), {
      target: { value: 'text' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Search catalog' }));
    expect(await screen.findByText('No matching models.')).toBeVisible();
    expect(fetcher.mock.calls[1][0]).toContain('search=missing');
    expect(fetcher.mock.calls[1][0]).toContain('inputModality=text');
  });
});
