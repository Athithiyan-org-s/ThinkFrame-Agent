// @vitest-environment node
import operations from '../../../../packages/contracts/fixtures/core-operations.json';
import profileRead from '../../../../packages/contracts/fixtures/profile-read.json';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  createPythonOrganization,
  readPythonProfile,
  readPythonWorkspaces,
  updatePythonProfile,
} from './python-core';

const id = '11111111-1111-4111-8111-111111111111';
const { profile } = profileRead;

describe('Python core profile bridge', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('forwards only the user token to the configured core origin', async () => {
    const transport = vi.fn(async () => Response.json({ profile }));
    vi.stubGlobal('fetch', transport);
    const result = await readPythonProfile('https://core.example', id, 'token');
    expect(await result.json()).toEqual({ profile });
    expect(result.headers.get('Cache-Control')).toBe('no-store');
    expect(transport).toHaveBeenCalledWith(
      new URL('https://core.example/v1/profile'),
      expect.objectContaining({
        headers: { Authorization: 'Bearer token' },
        cache: 'no-store',
        redirect: 'error',
      }),
    );
  });

  it('rejects an insecure remote origin before forwarding credentials', async () => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    expect(
      (await readPythonProfile('http://core.example', id, 'token')).status,
    ).toBe(503);
    expect(transport).not.toHaveBeenCalled();
  });

  it('rejects another user and malformed upstream data', async () => {
    const transport = vi
      .fn()
      .mockResolvedValueOnce(
        Response.json({
          profile: {
            ...profile,
            user_id: '22222222-2222-4222-8222-222222222222',
          },
        }),
      )
      .mockResolvedValueOnce(Response.json({ profile: {} }));
    vi.stubGlobal('fetch', transport);
    for (let attempt = 0; attempt < 2; attempt++) {
      expect(
        (await readPythonProfile('https://core.example', id, 'token')).status,
      ).toBe(502);
    }
  });

  it('fails closed without exposing upstream error details', async () => {
    const upstream = new Response('private upstream error', { status: 500 });
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(upstream));
    const result = await readPythonProfile('https://core.example', id, 'token');
    expect(result.status).toBe(503);
    expect(await result.json()).toEqual({ error: 'Profile fetch failed' });
  });
});

describe('Python core workspace bridge', () => {
  afterEach(() => vi.unstubAllGlobals());

  const [membership] = operations.workspaceList.workspaces;

  it('preserves the workspace contract and forwards the session token', async () => {
    const body = { workspaces: [membership] };
    const transport = vi.fn(async () => Response.json(body));
    vi.stubGlobal('fetch', transport);
    const result = await readPythonWorkspaces('https://core.example', 'token');
    expect(await result.json()).toEqual(body);
    expect(transport).toHaveBeenCalledWith(
      new URL('https://core.example/v1/workspaces'),
      expect.objectContaining({
        headers: { Authorization: 'Bearer token' },
        redirect: 'error',
      }),
    );
  });

  it('rejects suspended, duplicated or inconsistent membership data', async () => {
    for (const rows of [
      [{ ...membership, status: 'suspended' }],
      [membership, membership],
      [{ ...membership, workspaces: { ...membership.workspaces, id: 'bad' } }],
    ]) {
      vi.stubGlobal(
        'fetch',
        vi.fn().mockResolvedValue(Response.json({ workspaces: rows })),
      );
      const response = await readPythonWorkspaces(
        'https://core.example',
        'token',
      );
      expect(response.status).toBe(502);
    }
  });
});

describe('Python core write bridge', () => {
  afterEach(() => vi.unstubAllGlobals());

  const origin = 'https://core.example';
  const input = operations.organization.request;

  it('forwards a single profile mutation and preserves the response', async () => {
    const body = operations.profilePatch.request;
    const result = operations.profilePatch.response;
    const transport = vi.fn().mockResolvedValue(Response.json(result));
    vi.stubGlobal('fetch', transport);
    const response = await updatePythonProfile(origin, id, 'token', body);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(result);
    expect(transport).toHaveBeenCalledTimes(1);
    expect(transport).toHaveBeenCalledWith(
      new URL('/v1/profile', origin),
      expect.objectContaining({
        method: 'PATCH',
        body: JSON.stringify(body),
        headers: {
          Authorization: 'Bearer token',
          'Content-Type': 'application/json',
        },
      }),
    );
  });

  it('preserves organization creation status', async () => {
    const response = Response.json(operations.organization.response, {
      status: 201,
    });
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(response));
    const result = await createPythonOrganization(origin, 'token', input);
    expect(result.status).toBe(201);
    expect(await result.json()).toEqual(operations.organization.response);
  });

  it('maps only the allowlisted duplicate slug error', async () => {
    const response = Response.json(
      { detail: 'Slug already exists.', private: 'never return this' },
      { status: 400 },
    );
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(response));
    const result = await createPythonOrganization(origin, 'token', input);
    expect(result.status).toBe(400);
    expect(await result.json()).toEqual({ error: 'Slug already exists.' });
  });

  it('never retries a mutation after a transport failure', async () => {
    const transport = vi.fn().mockRejectedValue(new Error('private'));
    vi.stubGlobal('fetch', transport);
    const result = await createPythonOrganization(origin, 'token', input);
    expect(result.status).toBe(503);
    expect(transport).toHaveBeenCalledTimes(1);
  });
});
