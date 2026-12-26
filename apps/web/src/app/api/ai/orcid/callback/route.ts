import { NextRequest, NextResponse } from 'next/server';
import { orcid } from '@/server/ai/orcid';

export async function GET(request: NextRequest) {
  const origin = process.env.NEXT_PUBLIC_APP_URL;
  if (!origin?.startsWith('https://'))
    return new Response(null, { status: 404 });
  const destination = new URL('/app/integrations', origin);
  try {
    const binding = request.cookies
      .get('__Host-thinkframe-orcid')
      ?.value.split('.');
    const params = request.nextUrl.searchParams;
    const code = params.get('code'),
      state = params.get('state');
    if (
      !binding?.[0] ||
      binding.length !== 2 ||
      !state ||
      binding[1] !== state ||
      params.has('error') ||
      !code ||
      code.length > 256 ||
      params.getAll('code').length !== 1 ||
      params.getAll('state').length !== 1
    )
      throw Error();
    const connection = await orcid({
      operation: 'callback',
      workspace_id: binding[0],
      state,
      code,
    });
    destination.searchParams.set('workspace_id', connection.workspace_id);
  } catch {
    destination.searchParams.set('orcid', 'unconfirmed');
  }
  const response = NextResponse.redirect(destination, 303);
  response.headers.set('Cache-Control', 'no-store');
  response.headers.set('Referrer-Policy', 'no-referrer');
  response.cookies.set('__Host-thinkframe-orcid', '', {
    secure: true,
    httpOnly: true,
    sameSite: 'lax',
    path: '/',
    maxAge: 0,
  });
  return response;
}
