// @vitest-environment node
import fixture from '../../../../../packages/contracts/fixtures/provider-catalog.json';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  createOpenRouterCatalogAdapter,
  createPythonOpenRouterCatalogAdapter,
  providerCatalog,
} from './catalog';
import {
  createDirectCatalogAdapter,
  readPythonGeminiCatalog,
  readPythonGroqCatalog,
} from './direct-catalog';

const secret = 'synthetic-catalog-operator-secret-only';
const origin = 'https://core.example';
const signal = new AbortController().signal;

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('shared provider discovery contracts', () => {
  for (const entry of fixture.cases) {
    it(entry.name + ' matches the TypeScript adapter', async () => {
      const transport = vi.fn<typeof fetch>();
      for (const page of entry.pages) {
        transport.mockResolvedValueOnce(Response.json(page));
      }
      const adapter =
        entry.provider === 'openrouter'
          ? createOpenRouterCatalogAdapter(transport)
          : createDirectCatalogAdapter(
              entry.provider === 'gemini' ? 'gemini' : 'groq',
              'synthetic-test-key',
              transport,
            );
      const result = await adapter.discover();
      for (const model of result.models) {
        expect(model.discoveredAt).toBe(result.discoveredAt);
      }
      expect({
        ...result,
        discoveredAt: fixture.timestamp,
        models: result.models.map((model) => ({
          ...model,
          discoveredAt: fixture.timestamp,
        })),
      }).toEqual(entry.expected);
      expect(transport).toHaveBeenCalledTimes(entry.pages.length);
    });

    it(entry.name + ' matches the private Python bridge', async () => {
      const transport = vi.fn<typeof fetch>();
      transport.mockResolvedValue(Response.json(entry.expected));
      vi.stubGlobal('fetch', transport);
      const python = createPythonOpenRouterCatalogAdapter(
        origin,
        secret,
        transport,
      );
      const readDirect =
        entry.provider === 'gemini'
          ? readPythonGeminiCatalog
          : readPythonGroqCatalog;
      const result =
        entry.provider === 'openrouter'
          ? await python.discover(signal)
          : await readDirect(new URL(origin), 'Bearer ' + secret, signal);
      expect(result).toEqual(entry.expected);
      expect(transport).toHaveBeenCalledTimes(1);
      expect(transport).toHaveBeenCalledWith(
        new URL('/v1/internal/catalog/' + entry.provider, origin),
        expect.objectContaining({
          headers: { Authorization: 'Bearer ' + secret },
          redirect: 'error',
          cache: 'no-store',
          signal: expect.any(AbortSignal),
        }),
      );
    });
  }
});

describe('private Python catalog failure handling', () => {
  it('rejects an unsafe origin and a missing operator secret before fetch', async () => {
    const transport = vi.fn<typeof fetch>();
    await expect(
      createPythonOpenRouterCatalogAdapter(
        'http://core.example',
        secret,
        transport,
      ).discover(),
    ).rejects.toThrow();
    const missing = createPythonOpenRouterCatalogAdapter(
      origin,
      undefined,
      transport,
    );
    await expect(missing.discover()).rejects.toThrow();
    expect(transport).not.toHaveBeenCalled();
  });

  it('fails closed when the enabled OpenRouter core returns an error', async () => {
    vi.stubEnv('PYTHON_OPENROUTER_DISCOVERY_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', origin);
    vi.stubEnv('AI_CATALOG_REFRESH_SECRET', secret);
    const transport = vi.fn<typeof fetch>();
    transport.mockResolvedValue(
      new Response('synthetic private error', { status: 503 }),
    );
    vi.stubGlobal('fetch', transport);
    await expect(providerCatalog.discover()).rejects.toThrow(
      'Provider catalog unavailable',
    );
    expect(transport).toHaveBeenCalledTimes(1);
    expect(transport).toHaveBeenCalledWith(
      new URL('/v1/internal/catalog/openrouter', origin),
      expect.anything(),
    );
  });

  it('rejects inconsistent or incorrectly attributed catalog metadata', async () => {
    const entry = fixture.cases.find(
      (item) => item.name === 'openrouter-pricing-and-duplicates',
    )!;
    const invalid = { ...entry.expected, totalDiscovered: 999 };
    const transport = vi.fn<typeof fetch>();
    transport.mockResolvedValue(Response.json(invalid));
    const adapter = createPythonOpenRouterCatalogAdapter(
      origin,
      secret,
      transport,
    );
    await expect(adapter.discover()).rejects.toThrow(
      'Provider catalog unavailable',
    );
    vi.stubGlobal(
      'fetch',
      vi.fn<typeof fetch>().mockResolvedValue(Response.json(entry.expected)),
    );
    await expect(
      readPythonGeminiCatalog(new URL(origin), 'Bearer ' + secret, signal),
    ).rejects.toThrow();
  });
});
