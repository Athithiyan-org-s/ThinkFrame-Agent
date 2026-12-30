import { createHash, randomBytes } from 'node:crypto';
import { NextResponse } from 'next/server';
import { pythonInvitationRequest } from '@/server/python-invitations';
import {
  deliverInvitation,
  isInvitationEmailConfigured,
} from '@/server/invitations/email-provider';
import { createSupabaseServerClient } from '@/server/supabase/server';

type Context = {
  params: Promise<{ workspaceId: string; invitationId: string }>;
};
type SupabaseClient = Awaited<ReturnType<typeof createSupabaseServerClient>>;

async function revokePendingInvitation(
  supabase: SupabaseClient,
  invitationId: string,
) {
  const { data, error } = await supabase
    .from('invitations')
    .update({ status: 'revoked' })
    .eq('id', invitationId)
    .eq('status', 'pending')
    .select('id')
    .maybeSingle();
  return !error && Boolean(data);
}

function resolveInvitationOrigin(requestUrl: string): string | null {
  const isProduction = process.env.NODE_ENV === 'production';
  const configuredOrigin = process.env.NEXT_PUBLIC_APP_URL;
  if (isProduction && !configuredOrigin) return null;

  try {
    const parsed = new URL(configuredOrigin || requestUrl);
    if (
      isProduction &&
      (parsed.protocol !== 'https:' || parsed.username || parsed.password)
    )
      return null;
    return parsed.origin;
  } catch {
    return null;
  }
}

export async function POST(request: Request, context: Context) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const { workspaceId, invitationId } = await context.params;
  const python = await pythonInvitationRequest(supabase, user.id, {
    operation: 'resend',
    workspaceId,
    invitationId,
  });
  if (python) return python;
  const { data: invitation, error: lookupError } = await supabase
    .from('invitations')
    .select('id, invited_email, role, expires_at')
    .eq('workspace_id', workspaceId)
    .eq('id', invitationId)
    .eq('status', 'pending')
    .maybeSingle();

  if (lookupError || !invitation) {
    return NextResponse.json(
      { error: 'Invitation not found or not authorized' },
      { status: 404 },
    );
  }

  const isProduction = process.env.NODE_ENV === 'production';
  if (isProduction && !isInvitationEmailConfigured()) {
    return NextResponse.json(
      { error: 'Email delivery is not configured.' },
      { status: 503 },
    );
  }

  const origin = resolveInvitationOrigin(request.url);
  if (!origin) {
    return NextResponse.json(
      { error: 'Invitation application URL must be configured with HTTPS.' },
      { status: 500 },
    );
  }

  const token = randomBytes(32).toString('base64url');
  const tokenHash = createHash('sha256').update(token).digest('hex');
  const expiresAt = new Date(
    Date.now() + 7 * 24 * 60 * 60 * 1000,
  ).toISOString();

  const { error: rotateError } = await supabase.rpc(
    'resend_workspace_invitation',
    {
      p_invitation_id: invitationId,
      p_token_hash: tokenHash,
      p_expires_at: expiresAt,
    },
  );

  if (rotateError) {
    if (rotateError.message.toLowerCase().includes('cooldown')) {
      return NextResponse.json(
        { error: 'Please wait before resending this invitation.' },
        { status: 429 },
      );
    }
    return NextResponse.json(
      {
        error: 'Invitation resend is not authorized or is no longer available.',
      },
      { status: 403 },
    );
  }

  const acceptUrl = new URL('/invite/accept', origin);
  acceptUrl.searchParams.set('token', token);
  const { data: workspace } = await supabase
    .from('workspaces')
    .select('name')
    .eq('id', workspaceId)
    .maybeSingle();

  try {
    const delivery = await deliverInvitation({
      to: invitation.invited_email,
      workspaceName: workspace?.name || 'workspace',
      role: invitation.role,
      acceptUrl: acceptUrl.toString(),
      expiresAt,
    });

    if (delivery.status === 'sent') {
      return NextResponse.json({ delivery: 'sent', expiresAt });
    }

    if (isProduction) {
      const revoked = await revokePendingInvitation(supabase, invitationId);
      return NextResponse.json(
        {
          error: revoked
            ? 'Email delivery is unavailable; invitation was revoked.'
            : 'Email delivery is unavailable and invitation cleanup could not be confirmed.',
        },
        { status: revoked ? 503 : 500 },
      );
    }

    return NextResponse.json({
      delivery: 'not_configured',
      developmentPreviewUrl: acceptUrl.toString(),
      expiresAt,
    });
  } catch {
    if (isProduction) {
      const revoked = await revokePendingInvitation(supabase, invitationId);
      return NextResponse.json(
        {
          error: revoked
            ? 'Delivery failed; invitation was revoked.'
            : 'Delivery failed and invitation cleanup could not be confirmed.',
        },
        { status: revoked ? 502 : 500 },
      );
    }

    return NextResponse.json(
      {
        delivery: 'failed',
        developmentPreviewUrl: acceptUrl.toString(),
        expiresAt,
      },
      { status: 502 },
    );
  }
}
