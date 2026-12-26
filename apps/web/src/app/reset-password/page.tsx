'use client';
import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';
import { useEffect, useState } from 'react';
import { submitAuth } from '@/lib/browser-auth';
export default function Reset() {
  const [pw, setPw] = useState(''),
    [confirm, setConfirm] = useState(''),
    [err, setErr] = useState(''),
    [msg, setMsg] = useState(''),
    [busy, setBusy] = useState(false);
  const [hydrated, setHydrated] = useState(false);
  useEffect(() => setHydrated(true), []);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setErr('');
    if (pw.length < 12) {
      setErr('Use at least 12 characters.');
      return;
    }
    if (pw !== confirm) {
      setErr('Passwords do not match.');
      return;
    }
    setBusy(true);
    try {
      await submitAuth({ action: 'reset', password: pw });
      setMsg('Password changed successfully.');
    } catch (x) {
      setErr(x instanceof Error ? x.message : 'Reset failed.');
    } finally {
      setBusy(false);
    }
  }
  return (
    <main className="auth-shell">
      <section className="auth-card">
        <BrandLink />
        <h1>New password</h1>
        <form
          className="auth-form"
          onSubmit={submit}
          data-auth-hydrated={hydrated ? 'true' : 'false'}
        >
          <label>
            Password
            <input
              type="password"
              minLength={12}
              value={pw}
              onChange={(e) => setPw(e.target.value)}
              required
            />
          </label>
          <label>
            Confirm password
            <input
              type="password"
              value={confirm}
              onChange={(e) => setConfirm(e.target.value)}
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
            {busy ? 'Saving…' : 'Update password'}
          </button>
        </form>
        {msg && <Link href="/login">Sign in</Link>}
      </section>
    </main>
  );
}
