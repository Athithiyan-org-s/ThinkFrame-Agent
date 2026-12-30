import { NextResponse } from 'next/server';
import { pythonInvitationRequest } from '@/server/python-invitations';
import { createSupabaseServerClient } from '@/server/supabase/server';
type C = { params: Promise<{ workspaceId: string; invitationId: string }> };
export async function PATCH(_: Request, ctx: C) {
  const s = await createSupabaseServerClient();
  const {
    data: { user },
  } = await s.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const { workspaceId, invitationId } = await ctx.params;
  const python = await pythonInvitationRequest(s, user.id, {
    operation: 'revoke',
    workspaceId,
    invitationId,
  });
  if (python) return python;
  const { data, error } = await s
    .from('invitations')
    .update({ status: 'revoked' })
    .eq('workspace_id', workspaceId)
    .eq('id', invitationId)
    .eq('status', 'pending')
    .select('id,status')
    .maybeSingle();
  if (error || !data)
    return NextResponse.json(
      { error: 'Revocation denied by policy' },
      { status: 403 },
    );
  return NextResponse.json({ invitation: data });
}
