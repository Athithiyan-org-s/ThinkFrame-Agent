import Link from 'next/link';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { getActiveWorkspaceId } from '@/server/workspaces/active-workspace';
import { localMode } from '@/server/ai/python-local';
import LocalCatalog from './local-catalog';
import ModelActions from './model-actions';
import ModelsPreview from './models-preview';
import ModelHubClient from './model-hub';

export const dynamic = 'force-dynamic';

export default async function ModelsPage() {
  const client=await createSupabaseServerClient();
  const {data:{user},error}=await client.auth.getUser();
  if(error||!user?.email_confirmed_at)return <p role="alert">Sign in with a verified account to discover models.</p>;
  const workspace=await getActiveWorkspaceId();
  if(!workspace)return <Link href="/app/workspaces">Select a workspace to discover models</Link>;
  const gemini=process.env.PYTHON_GEMINI_BYOK_ENABLED==='true';
  return <section className="app-page" key={user.id+workspace}>
    <ModelActions actor={user.id} workspace={workspace} stream={Boolean(localMode())}/>
    <LocalCatalog actor={user.id}/>
    {gemini&&<section className="dashboard-welcome">
      <h2>Google Gemini</h2>
      <p>Discovery depends on your personal connection, current model eligibility and workspace limits.</p>
      <Link className="button-secondary" href="/app/ai-settings">Connection settings</Link>
    </section>}
    {!gemini&&process.env.PYTHON_MODEL_HUB_ENABLED==='true'
      ? <ModelHubClient preferencesEnabled={process.env.PYTHON_MODEL_HUB_PREFERENCES_ENABLED==='true'}/>
      : !gemini&&<ModelsPreview/>}
  </section>;
}
