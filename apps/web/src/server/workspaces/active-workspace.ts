import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';
import { pythonActiveWorkspace } from '@/server/workspaces/python-active-workspace';
import { createSupabaseServerClient } from '@/server/supabase/server';

export async function getActiveWorkspaceId() {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect('/login');

  const cookieStore = await cookies();
  const requested = cookieStore.get('active-workspace')?.value;
  const python = await pythonActiveWorkspace(
    supabase,
    user.id,
    requested ?? null,
    'resolve',
  );
  if (python) {
    if (python.status === 401) redirect('/login');
    if (python.status !== 200) throw new Error('Active workspace unavailable');
    return python.activeWorkspaceId;
  }
  if (requested) {
    const { data: membership } = await supabase
      .from('workspace_members')
      .select('workspace_id')
      .eq('workspace_id', requested)
      .eq('user_id', user.id)
      .eq('status', 'active')
      .maybeSingle();
    if (membership) return membership.workspace_id;
  }

  const { data: fallback } = await supabase
    .from('workspace_members')
    .select('workspace_id')
    .eq('user_id', user.id)
    .eq('status', 'active')
    .order('joined_at', { ascending: true })
    .limit(1)
    .maybeSingle();
  return fallback?.workspace_id || null;
}
