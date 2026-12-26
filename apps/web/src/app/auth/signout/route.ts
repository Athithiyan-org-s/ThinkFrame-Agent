import { NextResponse } from 'next/server';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';

export async function POST(request: Request) {
  const origin = process.env.NEXT_PUBLIC_APP_URL;
  if (!origin || !configuredSameOrigin(request, origin)) return new Response(null, { status: 403 });
  const s = await createSupabaseServerClient();
  await s.auth.signOut();
  return NextResponse.redirect(new URL('/login', origin), { status: 303 });
}
