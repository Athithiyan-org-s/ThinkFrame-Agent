import { readMutationBody } from '@/server/python-json';
import { createHash, randomBytes } from 'node:crypto';
import { NextResponse } from 'next/server';
import { pythonInvitationRequest } from '@/server/python-invitations';
import {
  deliverInvitation,
  isInvitationEmailConfigured,
} from '@/server/invitations/email-provider';
import { createSupabaseServerClient } from '@/server/supabase/server';

type Context = { params: Promise<{ workspaceId: string }> };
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

export async function GET(_request: Request, context: Context) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const { workspaceId } = await context.params;
  const python = await pythonInvitationRequest(supabase, user.id, {
    operation: 'list',
    workspaceId,
  });
  if (python) return python;
  const { data, error } = await supabase
    .from('invitations')
    .select('id, invited_email, role, status, expires_at, created_at')
    .eq('workspace_id', workspaceId)
    .eq('status', 'pending');

  if (error)
    return NextResponse.json(
      { error: 'Invitation access denied' },
      { status: 403 },
    );
  return NextResponse.json({ invitations: data });
}

export async function POST(request: Request, context: Context) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });

  const { workspaceId } = await context.params;
  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const body = parsedBody.body;
  if (
    !body ||
    typeof body.email !== 'string' ||
    body.email.length > 254 ||
    typeof body.role !== 'string' ||
    !['admin', 'manager', 'member', 'viewer'].includes(body.role)
  ) {
    return NextResponse.json(
      { error: 'Email and supported role required' },
      { status: 400 },
    );
  }

  const email = body.email.trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    return NextResponse.json({ error: 'Invalid email' }, { status: 400 });
  }

  const python = await pythonInvitationRequest(supabase, user.id, {
    operation: 'create',
    workspaceId,
    email,
    role: body.role,
  });
  if (python) return python;

  const isProduction = process.env.NODE_ENV === 'production';
  const origin = resolveInvitationOrigin(request.url);
  if (!origin) {
    return NextResponse.json(
      { error: 'Invitation application URL must be configured with HTTPS.' },
      { status: 500 },
    );
  }
  // Fail before creating a pending row when production email delivery is unavailable.
  if (isProduction && !isInvitationEmailConfigured()) {
    return NextResponse.json(
      { error: 'Invitation email delivery is not configured.' },
      { status: 503 },
    );
  }

  const token = randomBytes(32).toString('base64url');
  const tokenHash = createHash('sha256').update(token).digest('hex');
  const expiresAt = new Date(
    Date.now() + 7 * 24 * 60 * 60 * 1000,
  ).toISOString();

  const { data: invitation, error: insertError } = await supabase
    .from('invitations')
    .insert({
      workspace_id: workspaceId,
      invited_email: email,
      role: body.role,
      token_hash: tokenHash,
      expires_at: expiresAt,
      invited_by: user.id,
    })
    .select('id, invited_email, role, expires_at')
    .single();

  if (insertError || !invitation) {
    return NextResponse.json(
      { error: 'Invitation not authorized or already pending' },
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
      to: email,
      workspaceName: workspace?.name || 'workspace',
      role: body.role,
      acceptUrl: acceptUrl.toString(),
      expiresAt: invitation.expires_at,
    });

    if (delivery.status === 'sent') {
      return NextResponse.json(
        { invitation, delivery: 'sent', provider: delivery.provider },
        { status: 201 },
      );
    }

    if (isProduction) {
      const revoked = await revokePendingInvitation(supabase, invitation.id);
      return NextResponse.json(
        {
          error: revoked
            ? 'Email delivery is unavailable; invitation was revoked.'
            : 'Email delivery is unavailable and invitation cleanup could not be confirmed.',
        },
        { status: revoked ? 503 : 500 },
      );
    }

    return NextResponse.json(
      {
        invitation,
        delivery: 'not_configured',
        provider: delivery.provider,
        developmentPreviewUrl: acceptUrl.toString(),
      },
      { status: 201 },
    );
  } catch {
    if (isProduction) {
      const revoked = await revokePendingInvitation(supabase, invitation.id);
      return NextResponse.json(
        {
          error: revoked
            ? 'Invitation email delivery failed; invitation was revoked.'
            : 'Invitation email delivery failed and invitation cleanup could not be confirmed.',
        },
        { status: revoked ? 502 : 500 },
      );
    }

    return NextResponse.json(
      {
        invitation,
        delivery: 'failed',
        developmentPreviewUrl: acceptUrl.toString(),
      },
      { status: 201 },
    );
  }
}
