import { readMutationBody } from '@/server/python-json';
import { NextResponse } from 'next/server';
import { pythonInvitationRequest } from '@/server/python-invitations';
import { createSupabaseServerClient } from '@/server/supabase/server';

export async function POST(request: Request) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const body = parsedBody.body;
  if (
    typeof body?.token !== 'string' ||
    body.token.length < 32 ||
    body.token.length > 512
  ) {
    return NextResponse.json(
      { error: 'Invalid invitation token' },
      { status: 400 },
    );
  }

  const python = await pythonInvitationRequest(supabase, user.id, {
    operation: 'accept',
    token: body.token,
  });
  if (python) return python;

  const { data: workspaceId, error } = await supabase.rpc(
    'accept_workspace_invitation',
    {
      invitation_token: body.token,
    },
  );

  if (error?.code === 'PT409') {
    return NextResponse.json(
      {
        error:
          'A membership already exists for this workspace. Contact a workspace administrator.',
        code: 'WORKSPACE_MEMBERSHIP_EXISTS',
      },
      { status: 409 },
    );
  }

  if (error) {
    return NextResponse.json(
      { error: 'Invitation is invalid or cannot be accepted by this account.' },
      { status: 400 },
    );
  }
  if (!workspaceId) {
    return NextResponse.json(
      { error: 'This invitation has expired.' },
      { status: 410 },
    );
  }
  return NextResponse.json({ workspaceId });
}
