'use client';

import Link from 'next/link';
import { BrandLink } from '@/components/brand/brand-link';
import { brand } from '@/lib/brand';
import { useEffect, useState } from 'react';
import { safeNextPath } from '@/server/auth-redirect';
import { submitAuth } from '@/lib/browser-auth';

function getContinuation() {
  return safeNextPath(new URLSearchParams(window.location.search).get('next'));
}

export default function Signup() {
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [show, setShow] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const [error, setError] = useState('');

  const [hydrated, setHydrated] = useState(false);
  useEffect(() => setHydrated(true), []);

  async function submit(event: React.FormEvent) {
    event.preventDefault();
    setError('');
    if (name.trim().length < 2) {
      setError('Enter your full name.');
      return;
    }
    if (password.length < 12) {
      setError('Password must contain at least 12 characters.');
      return;
    }
    if (password !== confirm) {
      setError('Passwords do not match.');
      return;
    }
    setBusy(true);
    try {
      const result = await submitAuth({
        action: 'signup', name, email, password, next: getContinuation(),
      });
      if (result.signedIn) {
        window.location.assign(getContinuation());
        return;
      }
      setMessage(
        'Registration submitted. Check your inbox for the verification email.',
      );
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Registration failed.');
    } finally {
      setBusy(false);
    }
  }

  async function resend() {
    setError('');
    try {
      await submitAuth({ action: 'resend', email, next: getContinuation() });
      setMessage(
        'If verification is available for this address, a new email was sent.',
      );
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : 'Resend failed.');
    }
  }

  return (
    <main className="auth-shell">
      <section className="auth-card">
        <BrandLink />
        <h1>Create your account</h1>
        <p className="muted">Start your personal {brand.name} workspace.</p>
        <form
          className="auth-form"
          onSubmit={submit}
          data-auth-hydrated={hydrated ? 'true' : 'false'}
        >
          <label>
            Full name
            <input
              autoComplete="name"
              value={name}
              onChange={(event) => setName(event.target.value)}
              required
              minLength={2}
            />
          </label>
          <label>
            Email
            <input
              type="email"
              autoComplete="email"
              value={email}
              onChange={(event) => setEmail(event.target.value)}
              required
            />
          </label>
          <label>
            Password
            <input
              type={show ? 'text' : 'password'}
              autoComplete="new-password"
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              required
              minLength={12}
            />
            <button type="button" onClick={() => setShow((value) => !value)}>
              {show ? 'Hide' : 'Show'} password
            </button>
            <small>12+ characters; use mixed case, numbers and symbols.</small>
          </label>
          <label>
            Confirm password
            <input
              type={show ? 'text' : 'password'}
              value={confirm}
              onChange={(event) => setConfirm(event.target.value)}
              required
            />
          </label>
          {error && (
            <p className="notice error" role="alert">
              {error}
            </p>
          )}
          {message && (
            <p className="notice success" role="status">
              {message}
            </p>
          )}
          <button className="primary full" disabled={!hydrated || busy}>
            {busy ? 'Creating…' : 'Create account'}
          </button>
          {message && (
            <button type="button" className="secondary full" onClick={resend}>
              Resend verification email
            </button>
          )}
        </form>
        <p className="center muted">
          Already have an account? <Link href="/login">Sign in</Link>
        </p>
      </section>
    </main>
  );
}
