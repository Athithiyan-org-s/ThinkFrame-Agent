import 'server-only';
import { createClient } from '@supabase/supabase-js';
import type { Database } from '@ai-platform/db/types';
import { getServerEnv } from '../env.server';
import { pythonPrimary } from '../python-primary';
import { assertSupabaseConfigured } from '../env';
export function createSupabaseAdminClient() {
  // Privileged application operations are Python-maintenance owned in the
  // primary runtime. An accidental legacy call must not acquire a credential.
  if (pythonPrimary())
    throw new Error('Legacy admin client disabled in Python-primary mode');
  const { url } = assertSupabaseConfigured();
  const { SUPABASE_SERVICE_ROLE_KEY } = getServerEnv();
  if (!SUPABASE_SERVICE_ROLE_KEY)
    throw new Error('SUPABASE_SERVICE_ROLE_KEY is not configured');
  return createClient<Database>(url, SUPABASE_SERVICE_ROLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}
