import { createServerClient } from '@supabase/ssr';
import { NextResponse, type NextRequest } from 'next/server';
import { safeNextPath } from '@/server/auth-redirect';

function redirectWithCookies(destination: URL, response: NextResponse) {
  const redirectResponse = NextResponse.redirect(destination);
  response.cookies
    .getAll()
    .forEach((cookie) => redirectResponse.cookies.set(cookie));
  return redirectResponse;
}

export async function middleware(request: NextRequest) {
  let response = NextResponse.next({ request });
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) return response;
  const supabase = createServerClient(url, key, {
    cookieOptions: { httpOnly: true, sameSite: 'lax', secure: process.env.NEXT_PUBLIC_APP_URL?.startsWith('https://') },
    cookies: {
      getAll: () => request.cookies.getAll(),
      setAll(values) {
        values.forEach(({ name, value }) => request.cookies.set(name, value));
        response = NextResponse.next({ request });
        values.forEach(({ name, value, options }) =>
          response.cookies.set(name, value, options),
        );
      },
    },
  });
  const {
    data: { user },
  } = await supabase.auth.getUser();
  const appOrigin = process.env.NEXT_PUBLIC_APP_URL || request.url;
  if (request.nextUrl.pathname.startsWith('/app') && !user) {
    const target = new URL('/login', appOrigin);
    target.searchParams.set(
      'next',
      safeNextPath(`${request.nextUrl.pathname}${request.nextUrl.search}`),
    );
    return redirectWithCookies(target, response);
  }
  if (user && ['/login', '/signup'].includes(request.nextUrl.pathname)) {
    const target = new URL(
      safeNextPath(request.nextUrl.searchParams.get('next')),
      appOrigin,
    );
    return redirectWithCookies(target, response);
  }
  return response;
}

export const config = { matcher: ['/app/:path*', '/login', '/signup'] };
