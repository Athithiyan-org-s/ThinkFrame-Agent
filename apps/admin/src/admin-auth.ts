/// <reference types="vite/client" />
import { previewStorage } from './preview-session';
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
const preview = import.meta.env.DEV && window.location.origin === 'http://127.0.0.1:5173'
  && authBase === 'http://127.0.0.1:54321' && ['http://127.0.0.1:8099','http://127.0.0.1:8000'].includes(apiBase);
// Supabase also uses storageKey for BroadcastChannel. Keep authentication
// events scoped to the tab even when another preview is open on this origin.
const envelope = apiBase === 'http://127.0.0.1:8000' ? 'thinkframe.admin.compose.v1' : 'thinkframe.admin.local.v1';
function tabKey() {
  const name = envelope + '.tab';
  const id = sessionStorage.getItem(name) || crypto.randomUUID();
  sessionStorage.setItem(name,id);
  return envelope + '.' + id;
}
const storageKey = preview ? tabKey() : envelope;
const storage = preview && publicKey ? previewStorage(storageKey,envelope) : undefined;
export function forgetPreview() { storage?.removeItem(storageKey); }
export const client = authBase && publicKey ? createClient(authBase, publicKey, {
  auth: { persistSession: Boolean(storage), ...(storage ? {storage,storageKey} : {}), detectSessionInUrl: false, autoRefreshToken: true },
}) : null;

