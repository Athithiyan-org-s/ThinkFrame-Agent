import { afterEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import type { AiModel } from '@ai-platform/contracts';
import ModelsPage from './page';

const discoveredAt = '2026-12-06T00:00:00.000Z';
const candidate: AiModel = {
  providerId: 'openrouter',
  providerModelId: 'example/preview:free',
  displayName: 'Synthetic catalog model',
  inputModalities: ['text'],
  outputModalities: ['text'],
  contextWindow: 8192,
  accessClass: 'unknown',
  catalogZeroPriceCandidate: true,
  discoveredAt,
  evidenceUrl: 'https://openrouter.ai/api/v1/models',
  verificationStatus: 'unknown',
  freeEligible: false,
  commercialUse: 'unknown',
  paymentMethodRequired: 'unknown',
};
const catalog = {
  discoveredAt,
  totalDiscovered: 1,
  zeroPriceCandidates: 1,
  verifiedHostedFree: 0,
  inferenceEnabled: false,
  catalogSource: 'live-discovery',
  models: [candidate],
  nextOffset: null,
};

function ok(data: object) {
  return { ok: true, status: 200, json: async () => ({ data }) };
}

describe('read-only model catalog preview', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('shows loading, real counts and explicit unverified candidate status', async () => {
    const fetchMock = vi.fn().mockResolvedValue(ok(catalog));
    vi.stubGlobal('fetch', fetchMock);
    render(<ModelsPage />);

    expect(screen.getByText(/Loading model catalog/)).toHaveAttribute('role', 'status');
    expect(
      await screen.findByRole('heading', { name: candidate.displayName }),
    ).toBeVisible();
    expect(
      screen.getByText('Zero-price candidate — not verified'),
    ).toBeVisible();
    expect(screen.getByText('Verified hosted-free models')).toBeVisible();
    expect(
      screen.getByText('AI execution is disabled.', { exact: false }),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'Next' })).toBeDisabled();
    expect(fetchMock).toHaveBeenCalledWith(
      '/api/ai/models?offset=0&limit=25&candidatesOnly=true',
      expect.objectContaining({
        credentials: 'same-origin',
        cache: 'no-store',
      }),
    );
  });

  it('switches to all models without enabling paid entries', async () => {
    const paid: AiModel = {
      ...candidate,
      providerModelId: 'example/paid',
      displayName: 'Synthetic paid model',
      accessClass: 'paid',
      catalogZeroPriceCandidate: false,
    };
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(ok({ ...catalog, totalDiscovered: 2 }))
      .mockResolvedValueOnce(
        ok({ ...catalog, totalDiscovered: 2, models: [candidate, paid] }),
      );
    vi.stubGlobal('fetch', fetchMock);
    render(<ModelsPage />);
    await screen.findByRole('heading', { name: candidate.displayName });

    fireEvent.change(screen.getByLabelText('Catalog filter'), {
      target: { value: 'all' },
    });
    expect(
      await screen.findByRole('heading', { name: paid.displayName }),
    ).toBeVisible();
    expect(screen.getByText('Paid catalog entry — blocked')).toBeVisible();
    expect(fetchMock).toHaveBeenLastCalledWith(
      '/api/ai/models?offset=0&limit=25&candidatesOnly=false',
      expect.anything(),
    );
  });

  it('supports bounded next and previous pages', async () => {
    const records = Array.from({ length: 26 }, (_, index) => ({
      ...candidate,
      providerModelId: 'example/model-' + index + ':free',
      displayName: 'Synthetic model ' + index,
    }));
    const first = {
      ...catalog,
      totalDiscovered: 26,
      zeroPriceCandidates: 26,
      models: records.slice(0, 25),
      nextOffset: 25,
    };
    const last = { ...first, models: records.slice(25), nextOffset: null };
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(ok(first))
      .mockResolvedValueOnce(ok(last))
      .mockResolvedValueOnce(ok(first));
    vi.stubGlobal('fetch', fetchMock);
    render(<ModelsPage />);
    await screen.findByRole('heading', { name: 'Synthetic model 0' });

    fireEvent.click(screen.getByRole('button', { name: 'Next' }));
    expect(
      await screen.findByRole('heading', { name: 'Synthetic model 25' }),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'Next' })).toBeDisabled();
    expect(fetchMock).toHaveBeenLastCalledWith(
      '/api/ai/models?offset=25&limit=25&candidatesOnly=true',
      expect.anything(),
    );

    fireEvent.click(screen.getByRole('button', { name: 'Previous' }));
    expect(
      await screen.findByRole('heading', { name: 'Synthetic model 0' }),
    ).toBeVisible();
  });

  it('fails closed on an unexpected inference-enabled payload and allows retry', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(ok({ ...catalog, inferenceEnabled: true }))
        .mockResolvedValueOnce(ok(catalog)),
    );
    render(<ModelsPage />);
    expect(await screen.findByRole('alert')).toHaveTextContent(
      'The model catalog could not be loaded.',
    );
    expect(
      screen.queryByRole('heading', { name: candidate.displayName }),
    ).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(
      await screen.findByRole('heading', { name: candidate.displayName }),
    ).toBeVisible();
  });

  it('shows a genuine empty state', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValue(
          ok({ ...catalog, zeroPriceCandidates: 0, models: [] }),
        ),
    );
    render(<ModelsPage />);
    expect(
      await screen.findByText('No models found in this catalog page.'),
    ).toBeVisible();
  });
});
