/// <reference types="vite/client" />
import { createClient } from '@supabase/supabase-js';
import { useEffect, useState, type ReactNode } from 'react';

function origin(value: string) {
  try {
    const url = new URL(value);
    if (url.origin !== value.replace(/\/$/, '') ||
        (url.protocol !== 'https:' && !(url.protocol === 'http:' &&
          ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)))) return '';
    return url.origin;
  } catch { return ''; }
}

const apiBase = origin(import.meta.env.VITE_CORE_API_URL || 'http://127.0.0.1:8099');
const authBase = origin(import.meta.env.VITE_SUPABASE_URL || '');
const publicKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY || import.meta.env.VITE_SUPABASE_ANON_KEY;
const client = authBase && publicKey ? createClient(authBase, publicKey, {
  auth: { persistSession: false, detectSessionInUrl: false, autoRefreshToken: false },
}) : null;

export function AdminSession({ children }: {
  children: (api: string, token: string, disconnect: () => void) => ReactNode;
}) {
  const [token, setToken] = useState('');
  const [expires, setExpires] = useState(0);
  const [factor, setFactor] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  function disconnect() {
    setToken('');
    setFactor('');
    setExpires(0);
    setNotice('');
    if (client) void client.auth.signOut({scope: 'local'});
  }
  useEffect(() => {
    if (!expires) return;
    const timer = window.setTimeout(disconnect, Math.max(0, expires - Date.now()));
    return () => window.clearTimeout(timer);
  }, [expires]);

  async function connect(data: FormData) {
    if (busy) return;
    setBusy(true);
    setNotice('');
    try {
      if (!client) {
        const bearer = String(data.get('bearer') || '').trim();
        if (!bearer) throw Error();
        setExpires(Date.now() + 15 * 60_000);
        setToken(bearer);
        return;
      }
      if (!factor) {
        const login = await client.auth.signInWithPassword({
          email: String(data.get('email')).trim(), password: String(data.get('password')),
        });
        if (login.error || !login.data.user.email_confirmed_at) throw Error();
        const factors = await client.auth.mfa.listFactors();
        const totp = factors.data?.totp.find(item => item.status === 'verified');
        if (!totp) {
          await client.auth.signOut({scope:'local'});
          setNotice('Enroll a verified authenticator in your account before signing in.');
          return;
        }
        setFactor(totp.id);
        return;
      }
      const result = await client.auth.mfa.challengeAndVerify({
        factorId: factor, code: String(data.get('code')).trim(),
      });
      if (result.error) throw Error();
      const {data: {session}} = await client.auth.getSession();
      if (!session?.expires_at) throw Error();
      setExpires(session.expires_at * 1000);
      setToken(session.access_token);
    } catch {
      setNotice('Sign-in failed. Check your credentials or authenticator code.');
    } finally {
      setBusy(false);
    }
  }

  if (!apiBase) return <p>Configure a secure Core API origin.</p>;
  if (token) return children(apiBase, token, disconnect);
  return <main className="content"><section className="card">
    <h1>ThinkFrame Admin</h1>
    <p>Core API · {apiBase}</p>
    <form className="authbar" onSubmit={event => {
      event.preventDefault();
      const data = new FormData(event.currentTarget);
      event.currentTarget.reset();
      void connect(data);
    }}>
      {!client ? <label>Supabase AAL2 token<input type="password" name="bearer" autoComplete="off" required /></label>
        : factor ? <label>Authenticator code<input name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{6}" required /></label>
        : <><label>Email<input type="email" name="email" autoComplete="username" required /></label>
          <label>Password<input type="password" name="password" autoComplete="current-password" required /></label></>}
      <button type="submit" disabled={busy}>{factor ? 'Verify' : 'Connect'}</button>
      {factor && <button type="button" disabled={busy} onClick={disconnect}>Cancel</button>}
    </form>
    <p role="status">{notice}</p>
  </section></main>;
}
