import 'server-only';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { boundedText } from '@/server/ai/python-offline';
import { researcher } from '@/lib/orcid';

export class OrcidPaginationError extends Error {
  constructor(readonly status: 400 | 409) {
    super('ORCID pagination request rejected');
  }
}

export async function orcid(command: {
  workspace_id: string;
  operation: 'status' | 'start' | 'disconnect' | 'callback' | 'works';
  revision?: number | undefined;
  state?: string;
  code?: string;
  cursor?: string;
}, expectedActor?: string) {
  if (process.env.THINKFRAME_ORCID_ENABLED !== 'true' && !['status', 'disconnect'].includes(command.operation)) throw Error();
  const client = await createSupabaseServerClient();
  const {
    data: { user },
    error,
  } = await client.auth.getUser();
  if (error || !user?.email_confirmed_at) throw Error();
  if (expectedActor !== undefined && expectedActor !== user.id) throw Error();
  const {
    data: { session },
    error: sessionError,
  } = await client.auth.getSession();
  if (sessionError || !session || session.user.id !== user.id) throw Error();
  const url = new URL(
    '/v1/orcid-profile',
    privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
  );
  const response = await fetch(url, {
    method: 'POST',
    cache: 'no-store',
    redirect: 'error',
    signal: AbortSignal.timeout(20000),
    headers: {
      'Content-Type': 'application/json',
      Authorization: 'Bearer ' + session.access_token,
    },
    body: JSON.stringify(command),
  });
  if (!response.ok) {
    await response.body?.cancel();
    if (response.status === 400 || response.status === 409)
      throw new OrcidPaginationError(response.status);
    throw Error();
  }
  const result = researcher.parse(
    JSON.parse(await boundedText(response, 24576)),
  );
  if (
    result.actor_id !== user.id ||
    result.workspace_id !== command.workspace_id ||
    (command.operation === 'start') !== Boolean(result.authorize_url) ||
    (command.operation === 'works') !== Array.isArray(result.works) ||
    (command.operation !== 'works' && result.next_cursor !== null) ||
    (command.operation === 'disconnect' && result.researcher) ||
    (command.operation === 'callback' && !result.researcher)
  )
    throw Error();
  return result;
}
