/// <reference types="vite/client" />
import { createClient } from "@supabase/supabase-js";

function origin(value: string) {
  try {
    const url = new URL(value);
    if (url.origin !== value.replace(/\/$/, '') ||
        (url.protocol !== 'https:' && !(url.protocol === 'http:' &&
          ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)))) return '';
    return url.origin;
  } catch { return ''; }
}

export const apiBase = origin(import.meta.env.VITE_CORE_API_URL || 'http://127.0.0.1:8099');
const authBase = origin(import.meta.env.VITE_SUPABASE_URL || '');
const publicKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY || import.meta.env.VITE_SUPABASE_ANON_KEY;
export const client = authBase && publicKey ? createClient(authBase, publicKey, {
  auth: { persistSession: false, detectSessionInUrl: false, autoRefreshToken: true },
}) : null;

