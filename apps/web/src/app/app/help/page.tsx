import Link from 'next/link';

export default function HelpPage() {
  return (
    <section className="app-page" aria-labelledby="help-heading">
      <section className="dashboard">
        <header className="dashboard-welcome">
          <p className="page-eyebrow">Workspace guidance</p>
          <h2 id="help-heading">Get help with your workspace</h2>
          <p>
            Find the controls that are available today and learn how to resolve
            common account and workspace issues.
          </p>
        </header>

        <article className="dashboard-card">
          <h3>Account and security</h3>
          <p>
            Update your display name or avatar on your profile. Use account
            settings for appearance and sign-out, or request a password reset
            through the existing email recovery flow.
          </p>
          <Link href="/app/profile">Edit your profile</Link>
          <Link href="/app/account-settings">Open account settings</Link>
          <Link href="/forgot-password">Request a password reset</Link>
        </article>

        <article className="dashboard-card">
          <h3>Workspaces and invitations</h3>
          <p>
            Use the workspace selector to switch between memberships. Owners and
            administrators can manage permitted team roles and invitations. If
            an invitation has expired, contact a workspace administrator for a
            new invitation. Use the email address that was invited.
          </p>
          <Link href="/app/workspaces">Manage workspaces</Link>
          <Link href="/app/team">Open team management</Link>
          <Link href="/app/settings">Open workspace settings</Link>
        </article>

        <article className="dashboard-card">
          <h3>Navigation and appearance</h3>
          <p>
            Open the command palette with Ctrl+K on Windows or Command+K on
            macOS. Escape closes the palette or navigation drawer. Choose Light,
            Dark or System in the top bar or account settings. Theme and desktop
            sidebar preferences are saved in this browser.
          </p>
        </article>

        <article className="dashboard-card">
          <h3>AI capabilities and limitations</h3>
          <p>
            Chat, agents and workflow runs depend on workspace permissions and configured services. You can prepare artifacts and version plans independently. Model discovery alone does not grant inference access.
          </p>
        </article>

        <article className="dashboard-card">
          <h3>Report a problem safely</h3>
          <p>
            Record the affected page, the action you attempted, the error
            message and the steps to reproduce it. Share those details with your
            workspace administrator or application maintainer. Do not share
            passwords, recovery links, invitation tokens, API keys or private
            workspace data. There is no integrated support-ticket service yet.
          </p>
          <Link href="/app">Return to dashboard</Link>
        </article>
      </section>
    </section>
  );
}
