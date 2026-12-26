import { cookies } from 'next/headers';
import { z } from 'zod';
import { safeNextPath } from '@/server/auth-redirect';
import { JsonTransportError, readTransportJson } from '@/server/python-json';
import { configuredSameOrigin } from '@/server/request-origin';
import { createSupabaseServerClient } from '@/server/supabase/server';

const email = z.string().trim().email().max(254).toLowerCase();
const password = z.string().min(12).max(4096);
const next = z.string().max(4096).optional();
const command = z.discriminatedUnion('action', [
  z.object({ action: z.literal('login'), email, password: z.string().min(1).max(4096) }).strict(),
  z.object({ action: z.literal('signup'), email, password, name: z.string().trim().min(2).max(120), next }).strict(),
  z.object({ action: z.literal('resend'), email, next }).strict(),
  z.object({ action: z.literal('recover'), email }).strict(),
  z.object({ action: z.literal('reset'), password }).strict(),
]);

function reply(body: { error?: string; signedIn?: boolean }, status = 200) {
  return Response.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
}

export async function POST(request: Request) {
  const origin = process.env.NEXT_PUBLIC_APP_URL;
  if (!origin || !configuredSameOrigin(request, origin))
    return reply({ error: 'Authentication request denied.' }, 403);
  if (request.headers.get('content-type')?.split(';')[0].trim() !== 'application/json')
    return reply({ error: 'Expected JSON.' }, 415);

  try {
    const parsed = command.safeParse(await readTransportJson(request, 16384));
    if (!parsed.success) return reply({ error: 'Invalid authentication request.' }, 400);
    const input = parsed.data;
    const { auth } = await createSupabaseServerClient();
    const callback = new URL('/auth/callback', origin);
    switch (input.action) {
      case 'login': {
        const { error } = await auth.signInWithPassword({ email: input.email, password: input.password });
        return error ? reply({ error: 'Sign-in failed. Check your email and password.' }, 401) : reply({ signedIn: true });
      }
      case 'signup':
      case 'resend': {
        const verified = new URL('/auth/verified', origin);
        verified.searchParams.set('next', safeNextPath(input.next ?? null));
        callback.searchParams.set('next', verified.pathname + verified.search);
        const options = { emailRedirectTo: callback.href };
        if (input.action === 'resend') {
          const { error } = await auth.resend({ type: 'signup', email: input.email, options });
          return error ? reply({ error: 'Verification email request could not be confirmed.' }, 400) : reply({});
        }
        const { data, error } = await auth.signUp({
          email: input.email, password: input.password,
          options: { ...options, data: { display_name: input.name } },
        });
        return error ? reply({ error: 'Registration could not be confirmed.' }, 400) : reply({ signedIn: Boolean(data.session) });
      }
      case 'recover': {
        callback.searchParams.set('next', '/reset-password');
        const { error } = await auth.resetPasswordForEmail(input.email, { redirectTo: callback.href });
        return error ? reply({ error: 'Recovery email request could not be confirmed.' }, 400) : reply({});
      }
      case 'reset': {
        const store = await cookies();
        const code = store.get('thinkframe-recovery-code')?.value;
        if (!code) return reply({ error: 'Recovery session expired. Request a new link.' }, 401);
        store.delete('thinkframe-recovery-code');
        const { data, error } = await auth.exchangeCodeForSession(code);
        if (error || !data.session || !('redirectType' in data) || data.redirectType !== 'recovery')
          return reply({ error: 'Recovery link expired. Request a new link.' }, 401);
        const result = await auth.updateUser({ password: input.password });
        await auth.signOut({ scope: 'local' });
        return result.error ? reply({ error: 'Password update could not be confirmed. Request a new link.' }, 400) : reply({});
      }
    }
  } catch (error) {
    return error instanceof JsonTransportError
      ? reply({ error: error.message }, error.status)
      : reply({ error: 'Authentication service unavailable.' }, 503);
  }
}

export async function GET() {
  try {
    const { auth } = await createSupabaseServerClient();
    const { data: { user }, error } = await auth.getUser();
    if (error || !user?.email_confirmed_at) return reply({ error: 'Unauthorized' }, 401);
    return Response.json({ id: user.id }, { headers: { 'Cache-Control': 'private, no-store' } });
  } catch {
    return reply({ error: 'Authentication service unavailable.' }, 503);
  }
}
