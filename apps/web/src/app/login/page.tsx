'use client';

import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';
import { useEffect, useState } from 'react';
import { submitAuth } from '@/lib/browser-auth';
import { safeNextPath } from '@/server/auth-redirect';

export default function Login() {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [hydrated, setHydrated] = useState(false);

  useEffect(() => setHydrated(true), []);

  async function submit(event: React.FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError('');

    try {
      await submitAuth({ action: 'login', email, password });

      const requested = new URLSearchParams(window.location.search).get('next');
      window.location.assign(safeNextPath(requested));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Sign in failed.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <main className="auth-shell">
      <section className="auth-card">
        <BrandLink />
        <h1>Sign in</h1>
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
              onChange={(event) => setEmail(event.target.value)}
              required
              autoComplete="email"
            />
          </label>
          <label>
            Password
            <input
              type={showPassword ? 'text' : 'password'}
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              required
              autoComplete="current-password"
            />
            <button
              type="button"
              onClick={() => setShowPassword((value) => !value)}
            >
              {showPassword ? 'Hide' : 'Show'} password
            </button>
          </label>
          <Link href="/forgot-password">Forgot password?</Link>
          <Link href="/auth/resend">Resend verification email</Link>
          {error && (
            <p className="notice error" role="alert">
              {error}
            </p>
          )}
          <button className="primary full" disabled={busy}>
            {busy ? 'Signing in…' : 'Sign in'}
          </button>
        </form>
        <p className="center muted">
          New?{' '}
          <Link
            href="/signup"
            onClick={(event) => {
              const requested = new URLSearchParams(window.location.search).get(
                'next',
              );
              if (!requested) return;
              event.preventDefault();
              window.location.assign(
                `/signup?next=${encodeURIComponent(safeNextPath(requested))}`,
              );
            }}
          >
            Create account
          </Link>
        </p>
      </section>
    </main>
  );
}
