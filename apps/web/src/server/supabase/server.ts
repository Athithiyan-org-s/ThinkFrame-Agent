import 'server-only';
import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';
import type { Database } from '@ai-platform/db/types';
import { assertSupabaseConfigured } from '../env';

export async function createSupabaseServerClient() {
  const { url, anonKey } = assertSupabaseConfigured();
  const store = await cookies();

  return createServerClient<Database, 'public'>(url, anonKey, {
    cookieOptions: { httpOnly: true, sameSite: 'lax', secure: process.env.NEXT_PUBLIC_APP_URL?.startsWith('https://') },
    cookies: {
      getAll: () => store.getAll(),
      setAll: (items) => {
        try {
          items.forEach(({ name, value, options }) =>
            store.set(name, value, options),
          );
        } catch {
          // Server components cannot set cookies.
        }
      },
    },
  });
}
