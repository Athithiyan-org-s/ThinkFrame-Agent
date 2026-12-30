import { readTransportJson } from '@/server/python-json';
import { pythonPrimary, pythonUnavailable } from '@/server/python-primary';
// Retained browser-session adapter; invitation policy and writes live in Python.
import { NextResponse } from 'next/server';
import { z } from 'zod';
import type { createSupabaseServerClient } from './supabase/server';
import { privateCoreOrigin } from './python-core';

type Client = Awaited<ReturnType<typeof createSupabaseServerClient>>;
type Command =
  | { operation: 'list'; workspaceId: string }
  | { operation: 'create'; workspaceId: string; email: string; role: string }
  | {
      operation: 'resend' | 'revoke';
      workspaceId: string;
      invitationId: string;
    }
  | { operation: 'accept' | 'reject'; token: string };

const id = z.string().uuid();
const role = z.enum(['admin', 'manager', 'member', 'viewer']);
const row = z.object({
  id,
  invited_email: z.string(),
  role,
  expires_at: z.string(),
});
const delivery = z.enum(['sent', 'not_configured']);
const preview = z.string().max(2048).optional();
const resultSchemas = {
  list: z.object({
    invitations: z
      .array(
        row.extend({ status: z.literal('pending'), created_at: z.string() }),
      )
      .max(1000),
  }),
  create: z.object({
    invitation: row,
    delivery,
    provider: z.enum(['resend', 'none']),
    developmentPreviewUrl: preview,
  }),
  resend: z.object({
    expiresAt: z.string(),
    delivery,
    developmentPreviewUrl: preview,
  }),
  revoke: z.object({
    invitation: z.object({ id, status: z.literal('revoked') }),
  }),
  accept: z.object({ workspaceId: id }),
  reject: z.object({ workspaceId: id, rejected: z.literal(true) }),
};
const failure = z.object({
  error: z.string().max(400),
  code: z.literal('WORKSPACE_MEMBERSHIP_EXISTS').optional(),
});

function validPreview(value: string) {
  try {
    const url = new URL(value);
    const params = [...url.searchParams.entries()];
    return (
      process.env.NODE_ENV !== 'production' &&
      url.protocol === 'http:' &&
      ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname) &&
      !url.username &&
      !url.password &&
      !url.hash &&
      url.pathname === '/invite/accept' &&
      params.length === 1 &&
      params[0]?.[0] === 'token' &&
      /^[A-Za-z0-9_-]{32,512}$/.test(params[0][1])
    );
  } catch {
    return false;
  }
}

export async function pythonInvitationRequest(
  client: Client,
  userId: string,
  command: Command,
): Promise<NextResponse | null> {
  if (process.env.PYTHON_INVITATIONS_ENABLED !== 'true')
    return pythonPrimary() ? pythonUnavailable() : null;
  const fail = (error: string, status: number) =>
    NextResponse.json(
      { error },
      { status, headers: { 'Cache-Control': 'no-store' } },
    );
  const unknown = () =>
    fail(
      'Invitation operation could not be confirmed. Reload before retrying.',
      503,
    );
  const origin = process.env.PYTHON_CORE_URL;
  if (!origin || process.env.PYTHON_CORE_WRITES_ENABLED !== 'true')
    return fail('Python invitation service unavailable', 503);
  try {
    const {
      data: { session },
    } = await client.auth.getSession();
    if (!session || session.user.id !== userId)
      return fail('Unauthorized', 401);
    const response = await fetch(
      new URL('/internal/invitations', privateCoreOrigin(origin)),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(command),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(65_000),
      },
    );
    const value: unknown = await readTransportJson(response, 2 * 1024 * 1024);
    if (response.status === 401) return fail('Unauthorized', 401);
    if (!response.ok) {
      const parsed = failure.safeParse(value);
      if (
        !parsed.success ||
        ![400, 403, 404, 409, 410, 429, 500, 502, 503].includes(response.status)
      )
        return unknown();
      return NextResponse.json(parsed.data, {
        status: response.status,
        headers: { 'Cache-Control': 'no-store' },
      });
    }
    const parsed = resultSchemas[command.operation].safeParse(value);
    if (
      !parsed.success ||
      response.status !== (command.operation === 'create' ? 201 : 200)
    )
      return unknown();
    const result = parsed.data;
    if ('delivery' in result) {
      if (
        result.delivery === 'not_configured'
          ? !result.developmentPreviewUrl ||
            !validPreview(result.developmentPreviewUrl)
          : result.developmentPreviewUrl !== undefined
      )
        return unknown();
    }
    if (
      command.operation === 'create' &&
      (!('invitation' in result) ||
        !('invited_email' in result.invitation) ||
        result.invitation.invited_email !== command.email ||
        result.invitation.role !== command.role)
    )
      return unknown();
    if (
      command.operation === 'revoke' &&
      (!('invitation' in result) ||
        result.invitation.id !== command.invitationId.toLowerCase())
    )
      return unknown();
    return NextResponse.json(result, {
      status: response.status,
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    // Never fall back after selecting Python for a mutation.
    return unknown();
  }
}
