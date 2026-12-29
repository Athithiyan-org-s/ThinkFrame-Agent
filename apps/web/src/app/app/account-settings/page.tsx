'use client';

import Link from 'next/link';
import {
  useAccountSettings,
  type ThemeMode,
} from '@/components/app-shell/account-context';
import styles from './account-settings.module.css';

export default function AccountSettings() {
  const { userEmail, themeMode, applyTheme, hydrated } = useAccountSettings();

  return (
    <section className={styles.root} aria-labelledby="account-settings-heading">
      <header className="dashboard-welcome">
        <p className="page-eyebrow">Personal account</p>
        <h2 id="account-settings-heading">Manage your account</h2>
        <p>
          Manage your profile, appearance, password recovery and signed-in
          session.
        </p>
      </header>

      <div className={styles.grid}>
        <section className={styles.card} aria-labelledby="identity-heading">
          <h3 id="identity-heading">Account information</h3>
          <dl className={styles.details}>
            <div>
              <dt>Sign-in email</dt>
              <dd>{userEmail || 'Email unavailable'}</dd>
            </div>
            <div>
              <dt>Email status</dt>
              <dd>{userEmail ? 'Verified email' : 'Unavailable'}</dd>
            </div>
          </dl>
          <p className="muted">
            Your display name, avatar and profile preferences are managed on
            your profile page.
          </p>
          <Link className="button-secondary" href="/app/profile">
            Edit profile
          </Link>
        </section>

        <section className={styles.card} aria-labelledby="appearance-heading">
          <h3 id="appearance-heading">Appearance</h3>
          <p className="muted" id="account-theme-help">
            Your theme is saved in this browser and stays synchronized with the
            theme control in the top bar.
          </p>
          <div className={styles.field}>
            <label htmlFor="account-appearance-theme">Appearance theme</label>
            <select
              id="account-appearance-theme"
              value={themeMode}
              disabled={!hydrated}
              aria-describedby="account-theme-help"
              onChange={(event) => applyTheme(event.target.value as ThemeMode)}
            >
              <option value="system">System</option>
              <option value="light">Light</option>
              <option value="dark">Dark</option>
            </select>
          </div>
        </section>

        <section className={styles.card} aria-labelledby="security-heading">
          <h3 id="security-heading">Password and security</h3>
          <p className="muted">
            Use the existing email recovery process to reset your password.
            Opening this page does not send an email.
          </p>
          <Link className="button-secondary" href="/forgot-password">
            Request a password reset
          </Link>
          <p className="muted">
            Email address changes and multi-factor authentication management are
            not available yet.
          </p>
        </section>

        <section className={styles.card} aria-labelledby="gemini-heading">
          <h3 id="gemini-heading">AI provider</h3>
          <p className="muted">
            Manage personal provider connections, spending limits and usage receipts.
          </p>
          <Link className="button-secondary" href="/app/ai-settings">
            Personal provider settings
          </Link>
        </section>

        <section className={styles.card} aria-labelledby="requests-heading">
          <h3 id="requests-heading">My training requests</h3>
          <p>Read your results and request training with an eligible workspace profile.</p>
          <Link className="button-secondary" href="/app/training">Requests and results</Link>
        </section>
        <section className={styles.card} aria-labelledby="workspace-heading">
          <h3 id="workspace-heading">Workspaces</h3>
          <p className="muted">
            Manage your workspace memberships, organization settings and team
            access separately from your personal account.
          </p>
          <Link className="button-secondary" href="/app/workspaces">
            Manage workspaces
          </Link>
        </section>
      </div>

      <section className={styles.card} aria-labelledby="session-heading">
        <h3 id="session-heading">Session</h3>
        <p className="muted">
          Sign out when you have finished using the application. Save any
          unsaved changes first.
        </p>
        <form action="/auth/signout" method="post">
          <button className="button-secondary" type="submit">
            Sign out
          </button>
        </form>
      </section>
    </section>
  );
}
