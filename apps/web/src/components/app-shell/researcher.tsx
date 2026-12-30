'use client';

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { researcher, type Researcher } from '@/lib/orcid';

type Work = NonNullable<Researcher['works']>[number];

export default function ResearcherPanel({
  workspaceId,
  select,
}: {
  workspaceId: string;
  select?: (doi: string) => void;
}) {
  const [profile, setProfile] = useState<Researcher | null>(null);
  const [works, setWorks] = useState<Work[]>([]);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const current = useRef<AbortController | null>(null);
  useEffect(() => {
    setProfile(null); setWorks([]); setMessage(''); setBusy(false);
    return () => {current.current?.abort(); current.current = null;};
  }, [workspaceId]);
  async function run(
    operation: 'start' | 'works' | 'status' | 'disconnect',
    cursor?: string,
  ) {
    if (current.current) return;
    if (
      operation === 'disconnect' &&
      !confirm(
        'Remove the ORCID iD from this workspace? Saved citations will remain.',
      )
    )
      return;
    const controller = new AbortController();
    current.current = controller;
    setBusy(true);
    setMessage('');
    try {
      const response = await fetch('/api/ai/orcid', {
        method: 'POST',
        signal: controller.signal,
        cache: 'no-store',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/json', ...(profile ? {'X-ThinkFrame-Actor': profile.actor_id} : {}) },
        redirect: 'error',
        body: JSON.stringify({
          workspace_id: workspaceId,
          operation,
          revision: profile?.revision,
          ...(cursor ? { cursor } : {}),
        }),
      });
      if (controller.signal.aborted || current.current !== controller) return;
      if (response.status === 409) {
        setWorks([]);
        setProfile((current) =>
          current ? { ...current, next_cursor: null } : null,
        );
        setMessage(
          'Public works changed or continuation expired. Request the first page again.',
        );
        return;
      }
      if (response.status === 400) {
        setWorks([]);
        setProfile((current) =>
          current ? { ...current, next_cursor: null } : null,
        );
        setMessage(
          'The continuation is invalid. Request the first page again.',
        );
        return;
      }
      if (!response.ok) throw Error();
      const row = researcher.parse((await response.json()).data);
      if (controller.signal.aborted || current.current !== controller) return;
      if (
        row.workspace_id !== workspaceId ||
        (operation !== 'status' && row.actor_id !== profile?.actor_id)
      )
        throw Error();
      if (operation === 'start') {
        if (
          !row.authorize_url ||
          new URL(row.authorize_url).origin !== 'https://orcid.org'
        )
          throw Error();
        window.location.assign(row.authorize_url);
        return;
      }
      setProfile(row);
      if (operation === 'works') {
        setWorks((current) =>
          cursor
            ? [
                ...current,
                ...(row.works ?? []).filter(
                  (work) =>
                    !current.some(
                      (existing) =>
                        existing.doi.toLowerCase() === work.doi.toLowerCase(),
                    ),
                ),
              ]
            : (row.works ?? []),
        );
        if (!row.works?.length)
          setMessage(
            row.next_cursor
              ? 'No supported public DOI records on this page. Load the next page to continue.'
              : 'No supported public DOI records returned.',
          );
      } else {
        setWorks([]);
      }
      if (operation === 'disconnect')
        setMessage(
          'Workspace link removed. Manage provider access separately in ORCID.',
        );
    } catch {
      if (!controller.signal.aborted && current.current === controller) {
        setProfile(null);
        setWorks([]);
        setMessage(
          'Operation unconfirmed. Refresh the link before trying again.',
        );
      }
    } finally {
      if (current.current === controller) {
        current.current = null;
        if (!controller.signal.aborted) setBusy(false);
      }
    }
  }
  return (
    <fieldset disabled={busy}>
      <legend>ORCID researcher identity</legend>
      <p>
        Link a public researcher iD to this workspace. ThinkFrame keeps the
        identifier and link time. It discards the OAuth token and requests no
        write access.
      </p>
      <button type="button" onClick={() => void run('status')}>
        Show my workspace link
      </button>
      {profile &&
        (!profile.researcher ? (
          select ? (
            <Link href="/app/integrations">Connect ORCID in Integrations</Link>
          ) : (
            <>
              <p>No researcher iD linked.</p>
              <button type="button" onClick={() => void run('start')}>
                Continue to ORCID
              </button>
            </>
          )
        ) : (
          <>
            <p>
              {profile.researcher} · Linked {profile.linked_at}
            </p>
            <button type="button" onClick={() => void run('works')}>
              Request first page of up to ten public DOI records
            </button>
            {works.map((work) => (
              <p key={work.doi}>
                {work.title} · {work.doi}{' '}
                {select && (
                  <button
                    type="button"
                    onClick={() => {
                      select(work.doi);
                      setMessage(
                        'DOI selected. Review the separate permission before requesting a citation.',
                      );
                    }}
                  >
                    Use DOI
                  </button>
                )}
              </p>
            ))}
            {profile.next_cursor && (
              <button
                type="button"
                onClick={() =>
                  void run('works', profile.next_cursor ?? undefined)
                }
              >
                Load next page of public works
              </button>
            )}
            {!select && (
              <p>
                <Link href="/app/research">
                  Select a public work in Research Studio
                </Link>
              </p>
            )}
          </>
        ))}
      <p role="status">{busy ? 'Waiting for the connection…' : message}</p>
    </fieldset>
  );
}
