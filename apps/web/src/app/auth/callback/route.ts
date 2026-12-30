import { NextResponse } from 'next/server';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { safeNextPath } from '@/server/auth-redirect';

export async function GET(request: Request) {
  const url = new URL(request.url);
  const origin = process.env.NEXT_PUBLIC_APP_URL || url.origin;
  const code = url.searchParams.get('code');
  if (!code)
    return NextResponse.redirect(
      new URL('/auth/error?reason=missing', origin),
    );
  const destination = safeNextPath(url.searchParams.get('next'));
  if (destination === '/reset-password') {
    const response = NextResponse.redirect(new URL(destination, origin));
    if (code.length > 2048) return NextResponse.redirect(new URL('/auth/error?reason=expired', origin));
    // Exchange the one-use PKCE code on password submission. An ordinary
    // signed-in session is insufficient to complete the recovery form.
    response.cookies.set('thinkframe-recovery-code', code, {
      httpOnly: true, sameSite: 'lax', secure: new URL(origin).protocol === 'https:',
      path: '/', maxAge: 600,
    });
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('Referrer-Policy', 'no-referrer');
    return response;
  }
  const supabase = await createSupabaseServerClient();
  const { error } = await supabase.auth.exchangeCodeForSession(code);
  if (error)
    return NextResponse.redirect(
      new URL('/auth/error?reason=expired', origin),
    );
  if (new URL(destination, origin).pathname === '/auth/verified') {
    const {
      data: { user },
    } = await supabase.auth.getUser();
    if (!user?.email_confirmed_at)
      return NextResponse.redirect(
        new URL('/auth/error?reason=unverified', origin),
      );
  }
  return NextResponse.redirect(new URL(destination, origin));
}
