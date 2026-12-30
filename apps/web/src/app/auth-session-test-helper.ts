import { vi } from 'vitest';
import { POST } from './api/auth/session/route';

// Run form submissions through the production same-origin BFF, with only the
// Supabase server client and the Next cookie store replaced by fixtures.
export function useSessionRoute() {
  const origin = window.location.origin;
  vi.stubEnv('NEXT_PUBLIC_APP_URL', origin);
  vi.stubGlobal('fetch', (path: string, init: RequestInit) => {
    if (path !== '/api/auth/session') throw Error('Unexpected network call');
    const headers = new Headers(init.headers);
    headers.set('Origin', origin);
    return POST(new Request(new URL(path, origin), { ...init, headers }));
  });
}
