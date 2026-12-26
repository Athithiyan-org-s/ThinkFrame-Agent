// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { env, createAdapter, discover, python, pythonGemini, pythonDeepSeek } =
  vi.hoisted(() => ({
    env: vi.fn(),
    python: vi.fn(),
    pythonGemini: vi.fn(),
    pythonDeepSeek: vi.fn(),
    createAdapter: vi.fn(),
    discover: vi.fn(),
  }));

vi.mock('@/server/env.server', () => ({ getServerEnv: env }));
vi.mock('@/server/ai/direct-catalog', () => ({
  createDirectCatalogAdapter: createAdapter,
  readPythonGroqCatalog: python,
  readPythonGeminiCatalog: pythonGemini,
  readPythonDeepSeekCatalog: pythonDeepSeek,
  DirectCatalogError: class extends Error {},
}));

const { publishDirectRegistry } = vi.hoisted(() => ({
  publishDirectRegistry: vi.fn(),
}));
vi.mock('@/server/ai/registry', () => ({ publishDirectRegistry }));

import { POST } from './route';

const secret = 'synthetic-direct-discovery-secret-only';
const base = 'https://app.example.test/api/internal/ai/catalog/direct';

function request(provider: string, authorized = true) {
  return new Request(base + '?provider=' + provider, {
    method: 'POST',
    headers: authorized ? { authorization: 'Bearer ' + secret } : {},
  });
}

describe('operator direct discovery endpoint', () => {
  afterEach(() => vi.unstubAllEnvs());
  beforeEach(() => {
    vi.stubEnv('PYTHON_GROQ_DISCOVERY_ENABLED', 'false');
    vi.stubEnv('PYTHON_GEMINI_DISCOVERY_ENABLED', 'false');
    vi.stubEnv('PYTHON_DEEPSEEK_DISCOVERY_ENABLED', 'false');
    vi.stubEnv('PYTHON_VAULT_CATALOG_ENABLED', 'false');
    vi.resetAllMocks();
    env.mockReturnValue({
      AI_DIRECT_DISCOVERY_ENABLED: true,
      AI_CATALOG_REFRESH_SECRET: secret,
      GOOGLE_GENERATIVE_AI_API_KEY: 'synthetic-gemini',
      GROQ_API_KEY: 'synthetic-groq',
    });
    createAdapter.mockReturnValue({ discover });
    discover.mockResolvedValue({
      models: [],
      totalDiscovered: 0,
      verifiedHostedFree: 0,
      zeroPriceCandidates: 0,
    });
  });

  it('denies disabled and unauthorized access before creating adapters', async () => {
    env.mockReturnValueOnce({ AI_DIRECT_DISCOVERY_ENABLED: false });
    expect((await POST(request('groq'))).status).toBe(404);
    expect((await POST(request('gemini', false))).status).toBe(401);
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('uses the private origin only for authorized Groq discovery and fails closed', async () => {
    vi.stubEnv('PYTHON_GROQ_DISCOVERY_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', 'https://core.example');
    expect((await POST(request('groq', false))).status).toBe(401);
    expect(python).not.toHaveBeenCalled();
    python.mockResolvedValueOnce({ models: [], verifiedHostedFree: 0 });
    const response = await POST(request('groq'));
    expect((await response.json()).data.inferenceEnabled).toBe(false);
    expect(python).toHaveBeenCalledWith(
      new URL('https://core.example'),
      'Bearer ' + secret,
      expect.any(AbortSignal),
    );
    python.mockRejectedValueOnce(new Error('synthetic upstream failure'));
    expect((await POST(request('groq'))).status).toBe(503);
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('uses Python Gemini only when explicitly enabled and never falls back', async () => {
    vi.stubEnv('PYTHON_GEMINI_DISCOVERY_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', 'https://core.example');
    expect((await POST(request('gemini', false))).status).toBe(401);
    expect(pythonGemini).not.toHaveBeenCalled();
    pythonGemini.mockResolvedValueOnce({ models: [], verifiedHostedFree: 0 });
    const response = await POST(request('gemini'));
    expect(response.status).toBe(200);
    expect((await response.json()).data.inferenceEnabled).toBe(false);
    expect(pythonGemini).toHaveBeenCalledWith(
      new URL('https://core.example'),
      'Bearer ' + secret,
      expect.any(AbortSignal),
    );
    pythonGemini.mockRejectedValueOnce(new Error('synthetic upstream failure'));
    expect((await POST(request('gemini'))).status).toBe(503);
    expect(python).not.toHaveBeenCalled();
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('requires the private Python adapter for DeepSeek', async () => {
    expect((await POST(request('deepseek'))).status).toBe(404);
    vi.stubEnv('PYTHON_DEEPSEEK_DISCOVERY_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', 'https://core.example');
    expect((await POST(request('deepseek', false))).status).toBe(401);
    expect(pythonDeepSeek).not.toHaveBeenCalled();
    pythonDeepSeek.mockResolvedValueOnce({ models: [], verifiedHostedFree: 0 });
    const response = await POST(request('deepseek'));
    expect(response.status).toBe(200);
    expect((await response.json()).data.inferenceEnabled).toBe(false);
    expect(pythonDeepSeek).toHaveBeenCalledWith(
      new URL('https://core.example'),
      'Bearer ' + secret,
      expect.any(AbortSignal),
    );
    pythonDeepSeek.mockRejectedValueOnce(new Error('synthetic failure'));
    expect((await POST(request('deepseek'))).status).toBe(503);
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('does not fall back to local Gemini keys in Vault mode', async () => {
    vi.stubEnv('PYTHON_VAULT_CATALOG_ENABLED', 'true');
    expect((await POST(request('gemini'))).status).toBe(404);
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('rejects unknown or repeated provider selections', async () => {
    expect((await POST(request('other'))).status).toBe(400);
    const repeated = request('groq&provider=gemini');
    expect((await POST(repeated)).status).toBe(400);
    expect(createAdapter).not.toHaveBeenCalled();
  });

  it('publishes only authorized direct metadata when persistence is enabled', async () => {
    env.mockReturnValue({
      AI_DIRECT_DISCOVERY_ENABLED: true,
      AI_PERSISTENT_CATALOG_ENABLED: true,
      AI_CATALOG_REFRESH_SECRET: secret,
      GROQ_API_KEY: 'synthetic-groq',
    });
    expect((await POST(request('groq', false))).status).toBe(401);
    expect(publishDirectRegistry).not.toHaveBeenCalled();
    publishDirectRegistry.mockResolvedValueOnce({ status: 'published' });
    const response = await POST(request('groq'));
    expect(response.status).toBe(200);
    expect((await response.json()).data.catalogSource).toBe('registry');
    expect(publishDirectRegistry).toHaveBeenCalledWith(
      expect.objectContaining({ verifiedHostedFree: 0 }),
      'groq',
    );
    publishDirectRegistry.mockResolvedValueOnce({ status: 'cooldown' });
    expect((await POST(request('groq'))).status).toBe(429);
  });

  it('selects only server-configured credentials and disables inference', async () => {
    const response = await POST(request('gemini'));
    expect(createAdapter).toHaveBeenCalledWith('gemini', 'synthetic-gemini');
    expect(response.status).toBe(200);
    expect(response.headers.get('cache-control')).toBe('no-store');
    const body = await response.json();
    expect(body.data.inferenceEnabled).toBe(false);
    expect(body.data.verifiedHostedFree).toBe(0);
    expect(JSON.stringify(body)).not.toContain('synthetic-gemini');
    await POST(request('groq'));
    expect(createAdapter).toHaveBeenCalledWith('groq', 'synthetic-groq');
  });
});
