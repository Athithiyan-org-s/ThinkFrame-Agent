'use client';

import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';
import { directResult } from '@/lib/local-ai';

const color = z.string().regex(/^#[a-fA-F0-9]{6}$/);
const unit = z.number().min(0).max(1);
const size = unit.positive();
const poster = z
  .object({
    background: color,
    shapes: z
      .array(z.tuple([z.enum(['box', 'oval']), unit, unit, size, size, color]))
      .min(1)
      .max(64),
    labels: z
      .array(
        z.tuple([
          z.string().trim().min(1).max(80),
          unit,
          unit,
          z.number().int().min(18).max(130),
          color,
        ]),
      )
      .max(8),
  })
  .strict();
const score = z
  .object({
    bpm: z.number().int().min(50).max(200),
    notes: z
      .array(
        z
          .tuple([
            z.number().min(0),
            z.number().min(0.125).max(8),
            z.number().int().min(36).max(96),
            size,
          ])
          .refine(([start, duration]) => start + duration <= 48),
      )
      .min(1)
      .max(96),
  })
  .strict();

const formats = {
  poster:
    'Create a 1280 by 720 poster. Return only JSON with background, shapes and labels. Colors are #RRGGBB. Coordinates and sizes are fractions from 0 to 1. Use 1 to 64 shapes of ["box" or "oval",centerX,centerY,width,height,color]. Use 0 to 8 labels of [text,centerX,centerY,fontPixels,color], 18 to 130 pixels, 80 characters maximum.',
  score:
    'Compose an original short tune. Return only JSON with integer bpm from 50 to 200 and notes as 1 to 96 arrays of [startBeat,durationBeats,MIDIKey,gain]. Beats start at 0. Durations are 0.125 to 8. End by beat 48. Use integer keys 36 to 96 and positive gains up to 1. Notes can overlap.',
};
type Medium = keyof typeof formats;

async function draw(data: unknown) {
  const scene = poster.parse(data);
  const canvas = document.createElement('canvas');
  canvas.width = 1280;
  canvas.height = 720;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw Error();
  ctx.fillStyle = scene.background;
  ctx.fillRect(0, 0, 1280, 720);
  for (const [shape, x, y, w, h, fill] of scene.shapes) {
    ctx.fillStyle = fill;
    if (shape === 'box')
      ctx.fillRect((x - w / 2) * 1280, (y - h / 2) * 720, w * 1280, h * 720);
    else {
      ctx.beginPath();
      ctx.ellipse(x * 1280, y * 720, w * 640, h * 360, 0, 0, 2 * Math.PI);
      ctx.fill();
    }
  }
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  for (const [label, x, y, pixels, fill] of scene.labels) {
    ctx.fillStyle = fill;
    ctx.font = 'bold ' + pixels + 'px sans-serif';
    ctx.fillText(label, 1280 * x, 720 * y, 1200);
  }
  return new Promise<File>((resolve, reject) =>
    canvas.toBlob((blob) => {
      if (blob) resolve(new File([blob], 'poster.png', { type: 'image/png' }));
      else reject(Error());
    }, 'image/png'),
  );
}

function synthesize(data: unknown, signal: AbortSignal) {
  const parsed = score.parse(data);
  return new Promise<File>((resolve, reject) => {
    const worker = new Worker('/pcm-worker.js');
    const stop = () => {
      worker.terminate();
      clearTimeout(timer);
      signal.removeEventListener('abort', cancel);
    };
    const cancel = () => {
      stop();
      reject(Error());
    };
    const timer = setTimeout(cancel, 15000);
    signal.addEventListener('abort', cancel, { once: true });
    worker.onerror = cancel;
    worker.onmessage = ({ data }) => {
      stop();
      if (data.wav instanceof ArrayBuffer && data.wav.byteLength > 44)
        resolve(new File([data.wav], 'composition.wav', { type: 'audio/wav' }));
      else reject(Error());
    };
    worker.postMessage({ score: parsed });
  });
}

export default function MediaComposer({
  workspaceId,
  publish,
  inference = true,
}: {
  workspaceId: string;
  publish: (file: File) => void;
  inference?: boolean;
}) {
  const [medium, setMedium] = useState<Medium>('poster');
  const [brief, setBrief] = useState('');
  const [drafts, setDrafts] = useState({ poster: '', score: '' });
  const [status, setStatus] = useState('');
  const [busy, setBusy] = useState(false);
  const current = useRef<AbortController | null>(null);
  useEffect(
    () => () => {
      current.current?.abort();
      current.current = null;
    },
    [],
  );
  function edit(value: string) {
    setDrafts((old) => ({ ...old, [medium]: value }));
  }
  async function create(render: boolean) {
    if (!render && !inference) return;
    if (current.current) return;
    const run = new AbortController();
    current.current = run;
    setBusy(true);
    setStatus(
      render
        ? 'Rendering on this device…'
        : 'Requesting an editable draft from the local model…',
    );
    try {
      if (render) {
        const data: unknown = JSON.parse(drafts[medium]);
        const file =
          medium === 'poster'
            ? await draw(data)
            : await synthesize(data, run.signal);
        if (run.signal.aborted) return;
        publish(file);
        setStatus(
          medium === 'poster'
            ? 'PNG ready below.'
            : 'WAV loaded into the audio editor. Select Create clip to export or trim.',
        );
      } else {
        const prompt = formats[medium] + '\nBrief\n' + brief;
        const response = await fetch('/api/ai/local', {
          method: 'POST',
          cache: 'no-store',
          redirect: 'error',
          headers: { 'Content-Type': 'application/json' },
          signal: run.signal,
          body: JSON.stringify({
            operation: 'direct',
            workspace_id: workspaceId,
            mode: 'chat',
            task: 'creative',
            prompt,
            max_output: 512,
            use_documents: false,
            use_memories: false,
          }),
        });
        if (!response.ok) throw Error();
        const reply = directResult.parse((await response.json()).data);
        if (run.signal.aborted) return;
        edit(
          reply.result.text
            .trim()
            .replace(/^\x60{3}(?:json)?\s*/i, '')
            .replace(/\s*\x60{3}$/, ''),
        );
        setStatus(
          'Review the draft. Fix incomplete or invalid JSON before rendering.',
        );
      }
    } catch {
      if (!run.signal.aborted)
        setStatus(
          render
            ? 'Could not render. Check the format and browser capabilities.'
            : 'Local creative model unavailable. No hosted request was made.',
        );
    } finally {
      if (current.current === run) {
        current.current = null;
        setBusy(false);
      }
    }
  }
  return (
    <details>
      <summary>Compose a poster or instrumental track</summary>
      <p>
        Describe your idea for the configured local model, or enter a design
        directly. Rendering runs on this device. Uploading is a separate action.
      </p>
      <fieldset disabled={busy}>
        <legend>Design</legend>
        <label>
          Output
          <select
            value={medium}
            onChange={(e) => {
              setMedium(e.target.value as Medium);
              setStatus('');
            }}
          >
            <option value="poster">Graphic poster · PNG</option>
            <option value="score">Instrumental · WAV</option>
          </select>
        </label>
        <label>
          Creative brief
          <textarea
            value={brief}
            maxLength={700}
            onChange={(e) => setBrief(e.target.value)}
          />
        </label>
        <button
          type="button"
          disabled={!inference || !brief.trim()}
          onClick={() => {
            if (
              !drafts[medium] ||
              confirm('Replace this draft with a new local model response?')
            )
              void create(false);
          }}
        >
          {inference ? "Request local draft" : "Local drafting disabled"}
        </button>
        <p>{formats[medium]}</p>
        <label>
          Editable JSON
          <textarea
            rows={8}
            value={drafts[medium]}
            maxLength={12000}
            onChange={(e) => edit(e.target.value)}
          />
        </label>
        <button
          type="button"
          disabled={!drafts[medium].trim()}
          onClick={() => void create(true)}
        >
          Render on device
        </button>
      </fieldset>
      {busy && (
        <button
          type="button"
          onClick={() => {
            current.current?.abort();
            setStatus('Cancelled.');
          }}
        >
          Cancel
        </button>
      )}
      <p role="status">{status}</p>
    </details>
  );
}
