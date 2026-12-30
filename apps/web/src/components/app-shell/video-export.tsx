'use client';

import { useEffect, useRef, useState } from 'react';

type Props = {
  source: string | null;
  output: string;
  publish: (url: string) => void;
};

function seek(video: HTMLVideoElement, start: number, signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    signal.addEventListener('abort', () => reject(Error()), { once: true });
    video.addEventListener('error', () => reject(Error()), {
      once: true,
      signal,
    });
    video.addEventListener(
      'loadedmetadata',
      () => {
        if (
          !video.videoWidth ||
          video.videoWidth * video.videoHeight > 24000000 ||
          !Number.isFinite(video.duration) ||
          start >= video.duration
        ) {
          reject(Error());
          return;
        }
        video.addEventListener('seeked', () => resolve(), {
          once: true,
          signal,
        });
        video.currentTime = start;
      },
      { once: true, signal },
    );
    video.load();
  });
}

function caption(ctx: CanvasRenderingContext2D, text: string, title: boolean) {
  const { width, height } = ctx.canvas;
  ctx.fillStyle = '#111827';
  ctx.fillRect(0, title ? 0 : height - 90, width, title ? height : 90);
  ctx.font = '600 32px system-ui';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillStyle = '#f8fafc';
  ctx.fillText(text, width / 2, title ? height / 2 : height - 45, width - 64);
}

async function render(
  source: string | null,
  start: number,
  seconds: number,
  lines: string[],
  signal: AbortSignal,
  progress: (p: number) => void,
) {
  const canvas = document.createElement('canvas');
  canvas.width = 1280;
  canvas.height = 720;
  const ctx = canvas.getContext('2d');
  if (!ctx || !canvas.captureStream || typeof MediaRecorder === 'undefined')
    throw Error();
  const mimeType = [
    'video/webm;codecs=vp9',
    'video/webm;codecs=vp8',
    'video/webm',
  ].find((type) => MediaRecorder.isTypeSupported(type));
  if (!mimeType) throw Error();
  const video = document.createElement('video');
  video.muted = true;
  video.playsInline = true;
  const stream = canvas.captureStream(24);
  let frame = 0;
  try {
    if (source) {
      video.src = source;
      await seek(video, start, signal);
      if (start + seconds > video.duration + 0.01) throw Error();
    }
    signal.throwIfAborted();
    const recorder = new MediaRecorder(stream, {
      mimeType,
      videoBitsPerSecond: 2500000,
    });
    const chunks: Blob[] = [];
    let bytes = 0;
    const result = await new Promise<Blob>((resolve, reject) => {
      const stop = () => {
        cancelAnimationFrame(frame);
        if (recorder.state !== 'inactive') recorder.stop();
      };
      const fail = () => {
        reject(Error());
        stop();
      };
      signal.addEventListener('abort', fail, { once: true });
      recorder.onerror = fail;
      recorder.ondataavailable = (event) => {
        bytes += event.data.size;
        if (bytes > 33554432) {
          fail();
          return;
        }
        if (event.data.size) chunks.push(event.data);
      };
      recorder.onstop = () => {
        signal.removeEventListener('abort', fail);
        if (!bytes || signal.aborted) {
          reject(Error());
          return;
        }
        resolve(new Blob(chunks, { type: 'video/webm' }));
      };
      let began = 0;
      function draw(now: number) {
        if (signal.aborted || recorder.state !== 'recording') return;
        try {
          if (document.hidden || video.error) throw Error();
          if (!began) began = now;
          const elapsed = source
            ? Math.max(0, video.currentTime - start)
            : (now - began) / 1000;
          if (elapsed >= seconds || (source && video.ended)) {
            if (elapsed + 0.1 < seconds) throw Error();
            stop();
            return;
          }
          const index = Math.min(
            lines.length - 1,
            Math.floor((elapsed / seconds) * lines.length),
          );
          ctx!.fillStyle = '#000';
          ctx!.fillRect(0, 0, 1280, 720);
          if (source) {
            const scale = Math.min(
              1280 / video.videoWidth,
              720 / video.videoHeight,
            );
            const width = video.videoWidth * scale,
              height = video.videoHeight * scale;
            ctx!.drawImage(
              video,
              (1280 - width) / 2,
              (720 - height) / 2,
              width,
              height,
            );
          }
          if (lines[index]) caption(ctx!, lines[index]!, !source);
          progress(Math.floor((elapsed / seconds) * 100));
          frame = requestAnimationFrame(draw);
        } catch {
          fail();
        }
      }
      recorder.start(500);
      if (source)
        void video.play().then(() => {
          frame = requestAnimationFrame(draw);
        }, fail);
      else frame = requestAnimationFrame(draw);
    });
    return result;
  } finally {
    cancelAnimationFrame(frame);
    stream.getTracks().forEach((track) => track.stop());
    video.pause();
    video.removeAttribute('src');
    video.load();
  }
}

export default function VideoExport({ source, output, publish }: Props) {
  const [start, setStart] = useState('0');
  const [duration, setDuration] = useState('5');
  const [titles, setTitles] = useState('');
  const [status, setStatus] = useState('');
  const [progress, setProgress] = useState<number | null>(null);
  const current = useRef<AbortController | null>(null);
  useEffect(
    () => () => {
      if (output) URL.revokeObjectURL(output);
    },
    [output],
  );
  useEffect(() => {
    publish('');
    setProgress(null);
    setStatus('');
    setStart('0');
    return () => {
      current.current?.abort();
      current.current = null;
    };
  }, [source, publish]);
  async function run() {
    if (current.current) return;
    const from = Number(start),
      seconds = Number(duration);
    const lines = titles
      .split('\n')
      .map((line) => line.trim())
      .filter(Boolean);
    if (
      !Number.isFinite(from) ||
      from < 0 ||
      !Number.isFinite(seconds) ||
      seconds < 1 ||
      seconds > 30 ||
      (!source && !lines.length) ||
      lines.length > 12 ||
      lines.some((line) => line.length > 80)
    ) {
      setStatus(
        'Choose 1–30 seconds and up to 12 lines of 80 characters. Title cards require text.',
      );
      return;
    }
    const controller = new AbortController();
    current.current = controller;
    const timeout = setTimeout(() => controller.abort(), (seconds + 12) * 1000);
    setProgress(0);
    publish('');
    setStatus('Rendering on this device. Keep this tab visible.');
    try {
      const blob = await render(
        source,
        from,
        seconds,
        lines,
        controller.signal,
        setProgress,
      );
      if (current.current !== controller || controller.signal.aborted) return;
      publish(URL.createObjectURL(blob));
      setStatus('WebM created locally. Review the video before saving.');
    } catch {
      if (current.current === controller)
        setStatus(
          controller.signal.aborted
            ? 'Cancelled or timed out.'
            : 'Unable to record. Check WebM support, tab visibility and the selected time range.',
        );
    } finally {
      clearTimeout(timeout);
      if (current.current === controller) {
        current.current = null;
        setProgress(null);
      }
    }
  }
  return (
    <section aria-label="Local video rendering">
      <h3>{source ? 'Trim and caption video' : 'Create video title cards'}</h3>
      <p>
        Silent 720p WebM rendered in real time. Each line is shown for an equal
        part of the video. No AI service is used.
      </p>
      <fieldset disabled={progress !== null}>
        <legend>{source ? 'Selected video' : 'Text only'}</legend>
        {source && (
          <label>
            Start in seconds
            <input
              type="number"
              min="0"
              step="0.1"
              value={start}
              onChange={(e) => setStart(e.target.value)}
            />
          </label>
        )}
        <label>
          Duration in seconds
          <input
            type="number"
            min="1"
            max="30"
            value={duration}
            onChange={(e) => setDuration(e.target.value)}
          />
        </label>
        <label>
          {source ? 'Optional captions' : 'Title cards'}
          <textarea
            maxLength={972}
            value={titles}
            onChange={(e) => setTitles(e.target.value)}
          />
        </label>
        <button type="button" onClick={() => void run()}>
          Render WebM
        </button>
      </fieldset>
      {progress !== null && (
        <>
          <progress max={100} value={progress} aria-label="Video export" />
          <button type="button" onClick={() => current.current?.abort()}>
            Cancel rendering
          </button>
        </>
      )}
      <p role="status">{status}</p>
      {output && (
        <>
          <video
            muted
            controls
            playsInline
            src={output}
            style={{ maxWidth: '100%' }}
          />
          <a href={output} download="thinkframe-video.webm">
            Download WebM
          </a>
          <button type="button" onClick={() => publish('')}>
            Clear export
          </button>
        </>
      )}
    </section>
  );
}
