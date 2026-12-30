'use client';

import { hasNoAsciiControls } from '@/lib/text-controls';

import { useEffect, useRef, useState } from 'react';
import { captionView, type CaptionView } from '@/lib/workflows';
import { captionOrigin, sameCaptionLimits } from '@/lib/caption-contracts';
import CaptionRegenerationPanel from './caption-regeneration-panel';

export default function CaptionPanel({ workspace, actor, job, generatedSha256, sourceToken, sourceSha256, streaming = false }: {
  workspace: string; actor: string; job: string;
  generatedSha256: string; sourceToken: string; sourceSha256: string; streaming?: boolean;
}) {
  const [view, setView] = useState<CaptionView>();
  const [cuePage, setCuePage] = useState(0);
  const [texts, setTexts] = useState<string[]>([]);
  const [language, setLanguage] = useState('');
  const [format, setFormat] = useState<'srt' | 'vtt'>('srt');
  const [saveConsent, setSaveConsent] = useState(false);
  const [eraseConsent, setEraseConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [regenerationBusy, setRegenerationBusy] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const [notice, setNotice] = useState('');
  const [file, setFile] = useState<{ url: string; name: string }>();
  const active = useRef(true);
  const identity = [workspace, actor, job, generatedSha256, sourceToken, sourceSha256, streaming].join(':');
  const binding = useRef(identity); binding.current = identity;
  const current = () => active.current && binding.current === identity && document.visibilityState === 'visible';
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setCuePage(0); setTexts([]); setLanguage(''); setFile(undefined);
    setSaveConsent(false); setEraseConsent(false); setBusy(false); setRegenerationBusy(false); setUncertain(false); setNotice('');
    const hidden = () => { if (document.visibilityState !== 'visible') {
      request.current?.abort(); request.current = undefined; setView(undefined); setCuePage(0); setTexts([]); setLanguage('');
      setFile(undefined); setSaveConsent(false); setEraseConsent(false); setBusy(false); setRegenerationBusy(false);
    } };
    document.addEventListener('visibilitychange', hidden);
    return () => { document.removeEventListener('visibilitychange', hidden); active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);
  useEffect(() => () => { if (file) URL.revokeObjectURL(file.url); }, [file]);

  async function run(action: 'history' | 'read' | 'append' | 'erase', revision?: number, downloadFormat?: 'srt' | 'vtt') {
    if (request.current || !current() || regenerationBusy) return;
    const reviewed = view;
    const selected = reviewed?.selected;
    const mutation = action === 'append' || action === 'erase';
    if (mutation && (!reviewed || uncertain || reviewed.version >= 64)) return;
    if (action === 'append' && (!saveConsent || !reviewed || reviewed.version >= 63 || !selected || selected.revision !== reviewed.head_revision ||
      !selected.available || selected.sha256 !== reviewed.head_sha256 || texts.length !== selected.cues.length)) return;
    if (action === 'erase' && !eraseConsent) return;
    const edits = texts.map((text, index) => ({ ordinal: index + 1, text }));
    const expectedRevision = revision === undefined ? undefined : reviewed?.history.find((item) => item.revision === revision);
    const controller = new AbortController(); request.current = controller;
    const responseCurrent = () => current() && request.current === controller && !controller.signal.aborted;
    setBusy(true); setNotice('Contacting private caption history…'); setFile(undefined);
    setSaveConsent(false); setEraseConsent(false);
    try {
      const response = await fetch('/api/ai/workflows', {
        method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor },
        body: JSON.stringify({ workspace_id: workspace, operation: 'caption_revisions', action, job_id: job,
          consent: mutation, ...(mutation ? { expected_version: reviewed?.version, expected_sha256: reviewed?.head_sha256 } : {}),
          ...(action === 'append' ? { edits, format, language: language.trim() || null, expected_timing_revision: selected?.timing_revision } : {}),
          ...(revision !== undefined ? { revision } : {}), ...(downloadFormat ? { format: downloadFormat } : {}) }),
      });
      if (!response.ok) {
        if (responseCurrent() && [401, 403].includes(response.status)) { setView(undefined); setCuePage(0); setTexts([]); setLanguage(''); }
        throw Error();
      }
      const result = captionView.parse((await response.json()).data);
      if (result.limits.version !== (streaming ? 2 : 1) ||
          (reviewed && !sameCaptionLimits(result.limits, reviewed.limits)) || result.workspace_id !== workspace || result.actor_id !== actor || result.job_id !== job ||
          result.generated_sha256 !== generatedSha256 || result.source_token !== sourceToken || result.source_sha256 !== sourceSha256 ||
          (expectedRevision && (result.selected?.revision !== expectedRevision.revision || result.selected.sha256 !== expectedRevision.sha256))) throw Error();
      if (action === 'append' && (!selected || !result.selected || result.selected.timing_revision !== selected.timing_revision ||
          JSON.stringify(result.selected.generation) !== JSON.stringify(selected.generation) || result.selected.cues.length !== selected.cues.length ||
          result.selected.cues.some((cue, index) => cue.ordinal !== selected.cues[index].ordinal ||
            cue.start_ms !== selected.cues[index].start_ms || cue.end_ms !== selected.cues[index].end_ms || cue.text !== edits[index]?.text))) throw Error();
      let exported: { url: string; name: string } | undefined;
      if (downloadFormat) {
        const artifact = result.export;
        if (!artifact || artifact.format !== downloadFormat) throw Error();
        const bytes = Uint8Array.from(atob(artifact.data), (value) => value.charCodeAt(0));
        const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (value) => value.toString(16).padStart(2, '0')).join('');
        if (bytes.length !== artifact.bytes || digest !== artifact.sha256) throw Error();
        if (!responseCurrent()) return;
        exported = { url: URL.createObjectURL(new Blob([bytes], { type: artifact.mime })), name: artifact.filename };
      }
      if (!responseCurrent()) { if (exported) URL.revokeObjectURL(exported.url); return; }
      setView(result); setCuePage(0); setUncertain(false); setFile(exported);
      setTexts(result.selected?.cues.map((cue) => cue.text) ?? []);
      setLanguage(result.selected?.origin === 'user_edited' ? result.selected.language ?? '' : '');
      setFormat(result.selected?.mime === 'text/vtt' ? 'vtt' : 'srt');
      setNotice(action === 'append' ? 'Immutable user-edited revision saved and history refreshed from the server.' :
        action === 'erase' ? 'All added generated tracks and text edits erased. The original retains its existing source access and retention.' :
        downloadFormat ? 'Authenticated export digest verified. Download the private copy below.' :
        action === 'history' ? 'Revision metadata loaded. Reading caption text still requires current source access.' : 'Authoritative caption history loaded.');
    } catch {
      if (responseCurrent()) {
        if (mutation) setUncertain(true);
        setNotice(mutation ? 'Caption operation unconfirmed or history changed. Reload current metadata before another change; no retry was sent.' :
          'Caption read unavailable. Load revision metadata to review or erase retained added tracks. No content was changed.');
      }
    } finally {
      if (request.current === controller) {
        if (current()) setBusy(false);
        request.current = undefined;
      }
    }
  }

  const selected = view?.selected;
  const locked = busy || regenerationBusy;
  const editable = !!view && !!selected && selected.available && selected.revision === view.head_revision && selected.sha256 === view.head_sha256 && !uncertain && view.version < 63;
  const pageCount = Math.max(1, Math.ceil((selected?.cues.length ?? 0) / 32));
  const firstCue = Math.min(cuePage, pageCount - 1) * 32;
  const textBytes = texts.reduce((total, text) => total + new TextEncoder().encode(text).length, 0);
  const textValid = !!view && texts.length <= view.limits.max_cues && textBytes <= view.limits.max_bytes && texts.every((text) => text.trim().length > 0 && new TextEncoder().encode(text).length <= 384 &&
    hasNoAsciiControls(text) && !/[<>&]/u.test(text) && !text.includes('-->'));
  return <details>
    <summary>Caption text revisions and private SRT/WebVTT export</summary>
    <p>Text edits preserve their selected generated timing track and remain labelled user-edited. Independently generated tracks require the separate receipt review below; neither operation verifies subtitle alignment.</p>
    <button type="button" disabled={locked} onClick={() => void run('read')}>Load current caption head</button>
    <button type="button" disabled={locked} onClick={() => void run('history')}>Load revision metadata only</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>Caption limits: {view.limits.max_cues} cues, {view.limits.max_bytes} bytes; source duration {view.limits.duration_ms} ms. Draft text uses {textBytes} bytes; the server also bounds serialized caption output.</p>
      <p>History version {view.version} · current revision {view.head_revision} · expires {view.expires_at}</p>
      <details><summary>Source and original receipt</summary><p>{view.source_token}</p><p>Source SHA-256 {view.source_sha256}</p><p>Generated SHA-256 {view.generated_sha256}</p><p>Current head SHA-256 {view.head_sha256}</p></details>
      <ul>{view.history.map((item) => <li key={item.revision}>
        Revision {item.revision} · {captionOrigin(item)} · Timing revision {item.timing_revision} · {item.created_at} · {item.language ?? 'Language unspecified'} ({item.language_origin.replaceAll('_', ' ')})
        {!item.available && <p>Track content erased or no longer retained · {item.erased_at}. Only provenance metadata remains.</p>}
        {item.generation && <details><summary>Independent generation receipt and source</summary><pre>{JSON.stringify(item.generation, null, 2)}</pre></details>}
        <button type="button" disabled={locked || !item.available} onClick={() => void run('read', item.revision)}>Read revision {item.revision}</button>
      </li>)}</ul>
      {selected && <>
        <h5>Revision {selected.revision} · {captionOrigin(selected)} · Timing revision {selected.timing_revision}</h5>
        {!editable && <p>This revision is read-only. Load the current head to prepare an edit when the retained history permits it.</p>}
        <p>Cues {firstCue + 1}–{Math.min(firstCue + 32, selected.cues.length)} of {selected.cues.length}</p>
        <button type="button" disabled={locked || firstCue === 0} onClick={() => setCuePage((page) => Math.max(0, page - 1))}>Previous cues</button>
        <button type="button" disabled={locked || firstCue + 32 >= selected.cues.length} onClick={() => setCuePage((page) => Math.min(pageCount - 1, page + 1))}>Next cues</button>
        <form onSubmit={(event) => { event.preventDefault(); if (textValid) void run('append'); }}>
          <fieldset disabled={locked || !editable}>
            {selected.cues.slice(firstCue, firstCue + 32).map((cue, pageIndex) => <label key={cue.ordinal} style={{ display: 'block' }}>
              Cue {cue.ordinal} · {cue.start_ms}–{cue.end_ms} ms (fixed)
              <input value={texts[firstCue + pageIndex] ?? cue.text} maxLength={384} required onChange={(event) => {
                const value = event.target.value;
                setTexts((old) => old.map((text, offset) => offset === firstCue + pageIndex ? value : text)); setSaveConsent(false);
              }} />
            </label>)}
            <p>Each cue must remain a single printable line, up to 384 UTF-8 bytes. Caption markup is not accepted.</p>
            <label>Language supplied by you (optional, for example en or ta-IN)
              <input value={language} maxLength={35} pattern="[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}" onChange={(event) => { setLanguage(event.target.value); setSaveConsent(false); }} />
            </label>
            <label>Revision format<select value={format} onChange={(event) => { setFormat(event.target.value as 'srt' | 'vtt'); setSaveConsent(false); }}>
              <option value="srt">SRT</option><option value="vtt">WebVTT</option>
            </select></label>
            <label><input type="checkbox" checked={saveConsent} onChange={(event) => setSaveConsent(event.target.checked)} /> Save this exact text and language as a new immutable revision with the displayed timestamps.</label>
            <button disabled={!saveConsent || !textValid}>Save user-edited revision</button>
          </fieldset>
        </form>
        <button type="button" disabled={locked} onClick={() => void run('read', selected.revision, 'srt')}>Prepare private SRT export</button>
        <button type="button" disabled={locked} onClick={() => void run('read', selected.revision, 'vtt')}>Prepare private WebVTT export</button>
      </>}
      {view.head_revision > 0 && <fieldset disabled={locked || uncertain || view.version >= 64}>
        <legend>Erase all added caption tracks and edits</legend>
        <p>This removes every adopted generated track and user-edited revision for this job, including unavailable tracks. The generated original, independently executed jobs and parent media job have separate deletion controls. Bounded adoption receipt metadata remains.</p>
        <label><input type="checkbox" checked={eraseConsent} onChange={(event) => setEraseConsent(event.target.checked)} /> Permanently erase all displayed added tracks and text edits.</label>
        <button type="button" disabled={!eraseConsent} onClick={() => void run('erase')}>Erase added caption history</button>
      </fieldset>}
      {view.version >= 63 && <p>The shared edit and adoption limit has been reached. Any remaining added history can still be erased. New generation always requires separate approval.</p>}
    </>}
    {file && <a href={file.url} download={file.name}>Download verified {file.name}</a>}
    <CaptionRegenerationPanel streaming={streaming} workspace={workspace} actor={actor} job={job} sourceToken={sourceToken} sourceSha256={sourceSha256}
      generatedSha256={generatedSha256} disabled={busy} onBusy={setRegenerationBusy} onUncertain={() => { setUncertain(true); setSaveConsent(false); setEraseConsent(false); }}
      onAdopted={(value) => {
        if (!current() || value.limits.version !== (streaming ? 2 : 1)) return;
        setCuePage(0); setView(value); setUncertain(false); setSaveConsent(false); setEraseConsent(false); setFile(undefined);
        setTexts(value.selected?.cues.map((cue) => cue.text) ?? []);
        setLanguage(value.selected?.origin === 'user_edited' ? value.selected.language ?? '' : '');
        setFormat(value.selected?.mime === 'text/vtt' ? 'vtt' : 'srt');
        setNotice('Caption adoption receipt confirmed. Showing the server’s current retained head and immutable history.');
      }} />
  </details>;
}
