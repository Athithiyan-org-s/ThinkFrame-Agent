import { NextResponse } from 'next/server';
import { z } from 'zod';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { orcid, OrcidPaginationError } from '@/server/ai/orcid';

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
    const input = z
      .object({
        workspace_id: z.string().uuid(),
        operation: z.enum(['status', 'start', 'works', 'disconnect']),
        revision: z.number().int().nonnegative().optional(),
        cursor: z
          .string()
          .min(1)
          .max(2048)
          .regex(/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$/)
          .optional(),
      })
      .strict()
      .refine(
        (value) => value.cursor === undefined || value.operation === 'works',
      )
      .parse(JSON.parse(await boundedText(request, 2048)));
    const actor = request.headers.get('x-thinkframe-actor');
    if (input.operation !== 'status' && !z.string().uuid().safeParse(actor).success) throw Error();
    const data = await orcid(input, actor ?? undefined);
    const response = NextResponse.json({ data }, { headers });
    if (data.authorize_url) {
      const url = new URL(data.authorize_url);
      const state = url.searchParams.get('state');
      if (
        url.origin !== 'https://orcid.org' ||
        url.pathname !== '/oauth/authorize' ||
        url.username ||
        url.password ||
        url.searchParams.get('redirect_uri') !==
          new URL('/api/ai/orcid/callback', origin).href ||
        url.searchParams.get('scope') !== '/authenticate' ||
        url.searchParams.get('response_type') !== 'code' ||
        !state ||
        !/^[a-z0-9_-]{43}$/i.test(state)
      )
        throw Error();
      response.cookies.set(
        '__Host-thinkframe-orcid',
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
  } catch (error) {
    if (error instanceof OrcidPaginationError) {
      return NextResponse.json(
        {
          error:
            error.status === 409
              ? 'Public works changed or continuation expired. Request the first page again.'
              : 'Invalid continuation.',
        },
        { status: error.status, headers },
      );
    }
    return NextResponse.json(
      { error: 'Connection unavailable' },
      { status: 503, headers },
    );
  }
}
