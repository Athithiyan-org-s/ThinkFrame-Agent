import 'server-only';
import { githubConnection } from '@/lib/connectors';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { boundedText } from '@/server/ai/python-offline';

export async function githubProfile(command: {
  workspace_id: string;
  operation: string;
  revision?: number | undefined;
  credential_revision?: number | undefined;
  consent?: boolean;
  state?: string;
  code?: string;
}, expectedActor?: string) {
  if (process.env.THINKFRAME_GITHUB_PROFILE_ENABLED !== 'true' && !['status', 'disconnect', 'disable_sync'].includes(command.operation)) throw Error();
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
  const response = await fetch(
    new URL(
      '/v1/github-profile',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
    ),
    {
      method: 'POST',
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(20000),
      headers: {
        Authorization: 'Bearer ' + session.access_token,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(command),
    },
  );
  if (!response.ok) {
    await response.body?.cancel();
    throw Error();
  }
  const data = githubConnection.parse(JSON.parse(await boundedText(response, 8192)));
  if (
    data.workspace_id !== command.workspace_id.toLowerCase() ||
    data.actor_id !== user.id ||
    (['start', 'reauthorize'].includes(command.operation)) !== Boolean(data.authorize_url) ||
    (command.operation === 'repositories') !== Boolean(data.snapshot) ||
    (command.operation === 'repositories') !== Array.isArray(data.repositories)
  )
    throw Error();
  return data;
}
