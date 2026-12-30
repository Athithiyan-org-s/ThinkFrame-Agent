'use client';
import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';
import { useEffect, useState } from 'react';
import { submitAuth } from '@/lib/browser-auth';
import { safeNextPath } from '@/server/auth-redirect';

export default function AuthEmailForm({ resend = false }: { resend?: boolean }) {
  const [email, setEmail] = useState(''),
    [msg, setMsg] = useState(''),
    [err, setErr] = useState(''),
    [busy, setBusy] = useState(false);
  const [hydrated, setHydrated] = useState(false);
  useEffect(() => setHydrated(true), []);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    try {
      setErr('');
      setMsg('');
      if (resend) {
        const next = safeNextPath(new URLSearchParams(location.search).get('next'));
        await submitAuth({ action: 'resend', email, next });
        setMsg('If verification is available, check your inbox and open the link in this browser.');
      } else {
        await submitAuth({ action: 'recover', email });
        setMsg('If the account exists, a recovery email has been sent.');
      }
    } catch (x) {
      setErr(x instanceof Error ? x.message : 'Request failed');
    } finally {
      setBusy(false);
    }
  }
  return (
    <main className="auth-shell">
      <section className="auth-card">
        <BrandLink />
        <Link href="/login">← Sign in</Link>
        <h1>{resend ? 'Verify your email' : 'Reset password'}</h1>
        <form
          className="auth-form"
          onSubmit={submit}
          data-auth-hydrated={hydrated ? 'true' : 'false'}
        >
          <label>
            Email
            <input
              type="email"
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              required
            />
          </label>
          {err && (
            <p role="alert" className="notice error">
              {err}
            </p>
          )}
          {msg && (
            <p role="status" className="notice success">
              {msg}
            </p>
          )}
          <button className="primary" disabled={!hydrated || busy}>
            {busy ? 'Sending…' : resend ? 'Resend verification email' : 'Send recovery email'}
          </button>
        </form>
      </section>
    </main>
  );
}
