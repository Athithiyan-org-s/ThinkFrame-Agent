import { getActiveWorkspaceId } from '@/server/workspaces/active-workspace';
import GeminiConnectionForm from './gemini-connection-form';
import ProviderPreferences from './provider-preferences';
import { createSupabaseServerClient } from '@/server/supabase/server';

export default async function AISettingsPage() {
  const workspace = await getActiveWorkspaceId();
  if (!workspace)
    return <p role="status">Select an active workspace to connect Gemini.</p>;
  const client = await createSupabaseServerClient();
  const {data: {user}, error} = await client.auth.getUser();
  if (error || !user?.email_confirmed_at) return <p role="status">Sign in with a verified account to manage your connection.</p>;
  return (
    <>
      <GeminiConnectionForm key={workspace + ':' + user.id} workspaceId={workspace} actorId={user.id}
        enabled={process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true'} />
      <ProviderPreferences actorId={user.id} key={user.id + workspace} workspaceId={workspace} />
    </>
  );
}
