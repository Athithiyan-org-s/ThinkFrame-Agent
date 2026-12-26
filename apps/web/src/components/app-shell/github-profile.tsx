'use client';
import { directResult } from '@/lib/local-ai';
import { useEffect, useRef, useState } from 'react';
import { githubConnection, type GitHubConnection } from '@/lib/connectors';

export default function GitHubProfile({
  workspaceId,
  actorId,
}: {
  workspaceId: string;
  actorId: string;
}) {
  const [profile, setProfile] = useState<GitHubConnection | null>(null);
  const request = useRef<AbortController | null>(null);
  useEffect(() => {setProfile(null); return () => {request.current?.abort(); request.current = null;};}, [workspaceId]);
  const [agent, setAgent] = useState<'answer' | 'analyze'>('answer');
  const [analysis, setAnalysis] = useState('');
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  async function command(
    operation:
      | 'status'
      | 'start'
      | 'repositories'
      | 'sync'
      | 'disconnect'
      | 'enable_sync'
      | 'disable_sync',
  ) {
    if (request.current) return;
    const controller = new AbortController(); request.current = controller;
    setAnalysis('');
    setBusy(true);
    setNotice('');
    try {
      const response = await fetch('/api/ai/github', {
        method: 'POST',
        signal: controller.signal,
        cache: 'no-store',
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actorId },
        body: JSON.stringify({
          workspace_id: workspaceId,
          operation,
          revision: profile?.revision,
        }),
      });
      if (!response.ok) throw Error();
      const data = githubConnection.parse((await response.json()).data);
      if (controller.signal.aborted || request.current !== controller) return;
      if (data.workspace_id !== workspaceId || data.actor_id !== actorId) throw Error();
      if (operation === 'start') {
        if (!data.authorize_url) throw Error();
        const target = new URL(data.authorize_url);
        if (target.origin !== 'https://github.com' || target.pathname !== '/login/oauth/authorize') throw Error();
        window.location.assign(target.href);
        return;
      }
      setProfile(data);
      if (operation === 'disconnect')
        setNotice(
          'Local credentials removed. Revoke the app in GitHub settings to remove its authorization.',
        );
    } catch {
      if (controller.signal.aborted || request.current !== controller) return;
      setProfile(null);
      setNotice(
        'GitHub action unconfirmed. Refresh the connection before retrying.',
      );
    } finally {
      if (request.current === controller) {request.current = null; setBusy(false);}
    }
  }
  async function review() {
    if (
      !profile?.repositories?.length ||
      !profile.login ||
      !profile.snapshot ||
      busy || request.current
    )
      return;
    const prompt =
      'Analyze the public repository metadata and recommend maintenance priorities. Explain limitations. Use only the granted counts and dates. If you have no repository evidence, say so. Do not claim to inspect code.';
    if (
      !confirm(
        'Allow the first local ' +
          agent +
          ' role to read these public records again from GitHub once and use them in this response? Other agents may see its findings. Changed data requires fresh consent.',
      )
    )
      return;
    const controller = new AbortController(); request.current = controller;
    setAnalysis('');
    setBusy(true);
    setNotice('');
    try {
      const response = await fetch('/api/ai/local', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.any([controller.signal, AbortSignal.timeout(130000)]),
        body: JSON.stringify({
          workspace_id: workspaceId,
          operation: 'direct',
          mode: 'chat',
          task: 'research',
          grant: {
            agent,
            tool: 'github_public',
            consent: true,
            revision: profile.revision,
            snapshot: profile.snapshot,
          },
          max_output: 512,
          prompt,
          use_documents: false,
          use_memories: false,
        }),
      });
      if (!response.ok) throw Error();
      const value = directResult.parse((await response.json()).data);
      if (controller.signal.aborted || request.current !== controller) return;
      if (value.tool_activity?.tool !== 'github_public') {
        setNotice(
          'The planner did not use the selected role. No repository evidence was retrieved.',
        );
        return;
      }
      setAnalysis(value.result.text);
    } catch {
      if (controller.signal.aborted || request.current !== controller) return;
      setNotice(
        'Local analysis unavailable or records changed. Refresh the public records before trying again.',
      );
    } finally {
      if (request.current === controller) {request.current = null; setBusy(false);}
    }
  }
  return (
    <article className="feedback">
      <h3>GitHub public profile</h3>
      <p>
        Connect without private repository or write scopes. ThinkFrame stores an
        encrypted access token, your account identity and public repository
        count.
      </p>
      <p role="status">{notice}</p>
      <button disabled={busy} onClick={() => void command('status')}>
        Refresh connection
      </button>
      {profile &&
        (profile.login ? (
          <>
            <p>
              {profile.login} · {profile.public_repos} public repositories ·{' '}
              {profile.synced_at}
            </p>
            <p>
              Credential revision {profile.credential_revision} · {profile.credential_state} · Hourly sync {profile.auto_sync ? 'enabled' : 'off'} ·{' '}
              {profile.failures} consecutive failures
            </p>
            <button
              disabled={busy}
              onClick={() => {
                if (profile.auto_sync) void command('disable_sync');
                else if (
                  confirm(
                    'Allow hourly public profile reads and refreshes after signed pushes from your own public repositories?',
                  )
                )
                  void command('enable_sync');
              }}
            >
              {profile.auto_sync
                ? 'Stop automatic sync'
                : 'Enable automatic sync'}
            </button>
            <button
              disabled={busy}
              onClick={() => void command('repositories')}
            >
              Read five recently updated public repositories
            </button>
            {profile.repositories && (
              <section>
                {!profile.repositories.length && (
                  <p>No public repositories returned.</p>
                )}
                {profile.repositories.map((row) => (
                  <p key={row.name}>
                    {row.name} · {row.language ?? 'Unknown language'} ·{' '}
                    {row.archived ? 'Archived' : 'Active'} · {row.stars} stars ·{' '}
                    {row.open_items} open items · {row.updated_at}
                  </p>
                ))}
                {!!profile.repositories.length && (
                  <label>
                    Grant one public metadata read to
                    <select
                      disabled={busy}
                      value={agent}
                      onChange={(event) =>
                        setAgent(
                          event.target.value === 'analyze'
                            ? 'analyze'
                            : 'answer',
                        )
                      }
                    >
                      <option value="answer">Answer agent</option>
                      <option value="analyze">
                        Analysis specialist if selected
                      </option>
                    </select>
                  </label>
                )}
                {!!profile.repositories.length && (
                  <button disabled={busy} onClick={() => void review()}>
                    Analyze these records with local Research Studio
                  </button>
                )}
                {analysis && (
                  <pre style={{ whiteSpace: 'pre-wrap' }}>{analysis}</pre>
                )}
              </section>
            )}
            <button disabled={busy} onClick={() => void command('sync')}>
              Sync profile from GitHub
            </button>
            <button
              disabled={busy}
              onClick={() => {
                if (
                  confirm(
                    'Delete this workspace connection and its stored token?',
                  )
                )
                  void command('disconnect');
              }}
            >
              Disconnect
            </button>
          </>
        ) : (
          <button disabled={busy} onClick={() => void command('start')}>
            Connect GitHub
          </button>
        ))}
      <a href="https://github.com/settings/applications" rel="noreferrer">
        GitHub authorizations
      </a>
    </article>
  );
}
