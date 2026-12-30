'use client';
import { useRef, useState } from 'react';
import { checkJsonFields } from '@/lib/json-fields';
import { renderDesign, renderHistory, type RenderRow } from '@/lib/workflows';

const graphic = {
  kind: 'graphic',
  palette: [
    [20, 25, 40],
    [240, 170, 60],
  ],
  shapes: [{ kind: 'oval', x: 24, y: 24, w: 80, h: 80, color: 1 }],
};
const melody = {
  kind: 'melody',
  duration_ms: 1000,
  notes: [
    { start_ms: 0, length_ms: 450, frequency_hz: 440, gain: 600 },
    { start_ms: 500, length_ms: 450, frequency_hz: 550, gain: 600 },
  ],
};
export default function MediaRenderPanel({
  workspaceId,
}: {
  workspaceId: string;
}) {
  const panel = useRef<HTMLElement>(null);
  const [design, setDesign] = useState(JSON.stringify(graphic, null, 2));
  const [rows, setRows] = useState<RenderRow[]>([]);
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState('');
  const [pending, setPending] = useState<string | null>(null);
  async function request(action: string, fields: Record<string, unknown> = {}) {
    const response = await fetch('/api/ai/workflows', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      cache: 'no-store',
      body: JSON.stringify({
        operation: 'media_render',
        workspace_id: workspaceId,
        action,
        ...fields,
      }),
    });
    if (!response.ok) throw Error('Request unavailable');
    const raw = await response.text();
    checkJsonFields(raw);
    const history = renderHistory.parse(JSON.parse(raw).data);
    if (
      !panel.current?.isConnected ||
      history.some(
        (row) =>
          row.workspace_id !== workspaceId ||
          !(Date.parse(row.expires_at) > Date.now()) ||
          (action !== 'read' && row.artifact) ||
          (action === 'erase' && row.id === fields.id),
      ) ||
      (['submit', 'read'].includes(action) &&
        (history.length !== 1 || history[0]?.id !== fields.id))
    )
      throw Error('Unconfirmed render');
    return history;
  }
  async function act(
    action: 'submit' | 'list' | 'read' | 'cancel' | 'erase',
    id?: string,
  ) {
    if (busy) return;
    setBusy(true);
    setStatus('');
    try {
      let fields: Record<string, unknown> = id ? { id } : {};
      if (action === 'submit') {
        checkJsonFields(design);
        const parsed = renderDesign.parse(JSON.parse(design));
        if (
          !confirm(
            'Render this exact design locally and retain the result privately for up to 24 hours?',
          )
        )
          return;
        const jobId = crypto.randomUUID();
        setPending(jobId);
        fields = { id: jobId, design: parsed, consent: true };
      }
      if (action === 'erase') {
        if (
          !confirm(
            'Erase the retained design and artifact? Downloaded copies are unaffected.',
          )
        )
          return;
        fields = { ...fields, consent: true };
      }
      const result = await request(action, fields);
      if (action === 'read') {
        const row = result[0],
          artifact = row?.artifact;
        if (!artifact) throw Error('Artifact not available');
        const bytes = Uint8Array.from(artifact.hex.match(/../g) ?? [], (x) =>
          parseInt(x, 16),
        );
        const digest = await crypto.subtle.digest('SHA-256', bytes);
        if (
          !panel.current?.isConnected ||
          !(Date.parse(row.expires_at) > Date.now()) ||
          Array.from(new Uint8Array(digest), (b) =>
            b.toString(16).padStart(2, '0'),
          ).join('') !== artifact.sha256
        )
          throw Error('Unverified artifact');
        const url = URL.createObjectURL(
          new Blob([bytes], { type: artifact.mime }),
        );
        const anchor = document.createElement('a');
        anchor.href = url;
        anchor.download = row.id + (row.mime === 'image/bmp' ? '.bmp' : '.wav');
        anchor.click();
        setTimeout(() => URL.revokeObjectURL(url), 30000);
        setStatus(
          'Download requested. To keep a workspace copy, upload it using private media.',
        );
      } else if (action === 'submit') {
        setRows((old) => [
          ...result,
          ...old.filter((row) => row.id !== result[0]?.id),
        ]);
        setPending(null);
        setStatus('Render submitted. Refresh to see its result.');
      } else {
        setRows(result);
        if (
          action === 'list' &&
          pending &&
          result.some((row) => row.id === pending)
        )
          setPending(null);
        setStatus('Render history refreshed.');
      }
    } catch {
      setStatus(
        'Operation was not confirmed. Refresh history before trying again.',
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <section ref={panel} aria-label="Private background media renders">
      <h3>Private background renders</h3>
      <p>
        Review a small procedural design. The local worker produces a 128 × 128
        BMP or up to two seconds of PCM audio. No hosted model is called.
        Designs and results expire after 24 hours.
      </p>
      <button
        disabled={busy}
        onClick={() => setDesign(JSON.stringify(graphic, null, 2))}
      >
        Graphic preset
      </button>
      <button
        disabled={busy}
        onClick={() => setDesign(JSON.stringify(melody, null, 2))}
      >
        Melody preset
      </button>
      <label>
        Design JSON
        <textarea
          rows={10}
          maxLength={8192}
          value={design}
          disabled={busy}
          onChange={(e) => setDesign(e.target.value)}
        />
      </label>
      <button disabled={busy || !!pending} onClick={() => void act('submit')}>
        Review and submit render
      </button>
      <button disabled={busy} onClick={() => void act('list')}>
        Refresh renders
      </button>
      {pending && (
        <p>
          Unconfirmed submission: {pending}. Refresh history before clearing
          this reference.
        </p>
      )}
      {pending && (
        <button
          disabled={busy}
          onClick={() => {
            if (
              confirm(
                'Clear the reference without retrying? The original job may still exist.',
              )
            )
              setPending(null);
          }}
        >
          Clear reference
        </button>
      )}
      <p role="status">{status}</p>
      {rows.map((row) => (
        <article key={row.id}>
          <p>
            {row.mime} — {row.state} — expires {row.expires_at}
          </p>
          <p>{row.id}</p>
          {row.state === 'succeeded' && (
            <button disabled={busy} onClick={() => void act('read', row.id)}>
              Download verified artifact
            </button>
          )}
          {['queued', 'running'].includes(row.state) ? (
            <button disabled={busy} onClick={() => void act('cancel', row.id)}>
              Cancel
            </button>
          ) : (
            <button disabled={busy} onClick={() => void act('erase', row.id)}>
              Erase
            </button>
          )}
        </article>
      ))}
    </section>
  );
}
