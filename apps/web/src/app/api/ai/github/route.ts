import { NextResponse } from 'next/server';
import { z } from 'zod';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { githubProfile } from '@/server/ai/github-profile';

const headers = {
  'Cache-Control': 'no-store',
  'Referrer-Policy': 'no-referrer',
};
export async function POST(request: Request) {
  try {
    const origin = process.env.NEXT_PUBLIC_APP_URL;
    if (
      !origin?.startsWith('https://') ||
      !configuredSameOrigin(request, origin) ||
      request.headers.get('content-type') !== 'application/json'
    )
      throw Error();
    const command = z
      .object({
        operation: z.enum([
          'status',
          'start',
          'reauthorize',
          'repositories',
          'sync',
          'disconnect',
          'enable_sync',
          'disable_sync',
        ]),
        workspace_id: z.string().uuid(),
        revision: z.number().int().nonnegative().optional(),
        credential_revision: z.number().int().min(0).max(2147483646).optional(),
        consent: z.literal(true).optional(),
      })
      .strict()
      .refine((value) => value.operation === 'reauthorize'
        ? value.consent === true && value.revision !== undefined && value.credential_revision !== undefined
        : value.consent === undefined && value.credential_revision === undefined)
      .parse(JSON.parse(await boundedText(request, 2048)));
    const actor = request.headers.get('x-thinkframe-actor');
    if (command.operation !== 'status' && !z.string().uuid().safeParse(actor).success) throw Error();
    const data = await githubProfile(command, actor ?? undefined);
    const response = NextResponse.json({ data }, { headers });
    if (data.authorize_url) {
      const url = new URL(data.authorize_url);
      const state = url.searchParams.get('state');
      if (
        url.origin !== 'https://github.com' ||
        url.pathname !== '/login/oauth/authorize' ||
        url.searchParams.get('redirect_uri') !==
          new URL('/api/ai/github/callback', origin).href ||
        !state ||
        !/^[a-z0-9_-]{43}$/i.test(state)
      )
        throw Error();
      response.cookies.set(
        '__Host-thinkframe-github',
        data.workspace_id + '.' + state,
        {
          secure: true,
          httpOnly: true,
          sameSite: 'lax',
          path: '/',
          maxAge: 300,
        },
      );
    }
    return response;
  } catch {
    return NextResponse.json(
      { error: 'Connection unavailable' },
      { status: 503, headers },
    );
  }
}
