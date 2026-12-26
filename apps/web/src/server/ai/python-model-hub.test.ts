// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import fixture from '../../../../../packages/contracts/fixtures/model-hub.json';
import { readPythonModelHub } from './python-model-hub';

const origin = 'http://127.0.0.1:8000';
const stamp = new Date().toISOString();
const page = {
  ...fixture.page,
  discoveredAt: stamp,
  models: fixture.page.models.map((model) => ({
    ...model,
    discoveredAt: stamp,
  })),
};
const detail = {
  ...fixture.detail,
  metadata: { ...fixture.detail.metadata, discoveredAt: stamp },
};
const fetcher = vi.fn();

describe('Python Model Hub registry bridge', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    vi.stubGlobal('fetch', fetcher);
    fetcher.mockImplementation(async () => Response.json(page));
  });
  afterEach(() => vi.unstubAllGlobals());

  it('forwards only the caller token and validated filters', async () => {
    const result = await readPythonModelHub(
      origin,
      'synthetic-token',
      new URLSearchParams('search=alpha&inputModality=text'),
    );
    expect(result.status).toBe(200);
    const [url, options] = fetcher.mock.calls[0];
    expect(url.pathname).toBe('/v1/models');
    expect(url.searchParams.get('input_modality')).toBe('text');
    expect(url.searchParams.get('search')).toBe('alpha');
    expect(options.headers).toEqual({
      Authorization: 'Bearer synthetic-token',
    });
    expect(options.redirect).toBe('error');
  });
  it('rejects duplicates, actor injection and invalid detail IDs', async () => {
    for (const query of [
      'offset=0&offset=1',
      'userId=forged',
      'provider=groq&modelId=https%3A%2F%2Felsewhere.test',
    ]) {
      expect(
        (
          await readPythonModelHub(
            origin,
            'synthetic-token',
            new URLSearchParams(query),
          )
        ).status,
      ).toBe(400);
    }
    expect(fetcher).not.toHaveBeenCalled();
  });
  it('retrieves exact provider-bound detail', async () => {
    fetcher.mockImplementationOnce(async () => Response.json(detail));
    const result = await readPythonModelHub(
      origin,
      'synthetic-token',
      new URLSearchParams(
        'provider=openrouter&modelId=fixture%2Fhub-alpha%3Afree',
      ),
    );
    expect(result).toEqual({ status: 200, data: detail });
    expect(fetcher.mock.calls[0][0].pathname).toBe('/v1/models/detail');
  });
  it('fails closed on stale, unsafe or mismatched responses', async () => {
    for (const invalid of [
      { ...page, discoveredAt: '2020-01-01T00:00:00Z' },
      { ...page, inferenceEnabled: true },
      { ...page, models: [{ ...page.models[0], freeEligible: true }] },
      { ...page, provider: 'groq' },
      { ...page, nextOffset: 25 },
    ]) {
      fetcher.mockImplementationOnce(async () => Response.json(invalid));
      expect(
        (
          await readPythonModelHub(
            origin,
            'synthetic-token',
            new URLSearchParams(),
          )
        ).status,
      ).toBe(502);
    }
    fetcher.mockImplementationOnce(async () =>
      Response.json({ private: 'diagnostic' }, { status: 403 }),
    );
    expect(
      await readPythonModelHub(
        origin,
        'synthetic-token',
        new URLSearchParams(),
      ),
    ).toEqual({ status: 403 });
  });
});
