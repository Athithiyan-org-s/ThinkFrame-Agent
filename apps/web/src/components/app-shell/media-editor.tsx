'use client';

import MediaComposer from './media-composer';
import SpeechJobs from './speech-jobs';
import MediaRenderPanel from './media-render-panel';
import NeuralPanel from './neural-panel';
import VideoExport from './video-export';
import { mediaItems } from '@/lib/workflows';
import { useEffect, useRef, useState } from 'react';

export default function MediaEditor({
  workspaceId,
  storage,
  transcription,
  inference = true,
}: {
  workspaceId: string;
  storage: boolean;
  transcription: boolean;
  inference?: boolean;
}) {
  const [source, setSource] = useState<{ url: string; video: boolean } | null>(
    null,
  );
  const [audio, setAudio] = useState<File | null>(null);
  const [movie, setMovie] = useState('');
  const [clip, setClip] = useState('');
  const [output, setOutput] = useState('');
  const [width, setWidth] = useState(960);
  const [gray, setGray] = useState(false);
  const [notice, setNotice] = useState('');
  const [speech, setSpeech] = useState('');
  const [voices, setVoices] = useState<SpeechSynthesisVoice[]>([]);
  const [voice, setVoice] = useState('');
  const image = useRef<HTMLImageElement>(null);
  const video = useRef<HTMLVideoElement>(null);
  const revision = useRef(0);

  useEffect(
    () => () => {
      if (source) URL.revokeObjectURL(source.url);
    },
    [source],
  );
  useEffect(
    () => () => {
      if (output) URL.revokeObjectURL(output);
    },
    [output],
  );
  useEffect(() => {
    const synth = window.speechSynthesis;
    if (!synth) return;
    const update = () =>
      setVoices(synth.getVoices().filter((item) => item.localService));
    update();
    synth.addEventListener('voiceschanged', update);
    return () => {
      synth.removeEventListener('voiceschanged', update);
      synth.cancel();
    };
  }, []);

  function reset() {
    revision.current++;
    setOutput('');
    setSource(null);
    setNotice('');
  }
  function capture() {
    const frame = source?.video ? video.current : image.current;
    if (!frame) return;
    const w =
      frame instanceof HTMLVideoElement ? frame.videoWidth : frame.naturalWidth;
    const h =
      frame instanceof HTMLVideoElement
        ? frame.videoHeight
        : frame.naturalHeight;
    if (!w || !h || w * h > 24000000 || w > 8192 || h > 8192) {
      setNotice(
        'Wait for a frame or choose an image or video under 24 megapixels and 8,192 pixels per side.',
      );
      return;
    }
    const generation = ++revision.current;
    const canvas = document.createElement('canvas');
    const scale = Math.min(1, width / Math.max(w, h));
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    try {
      const ctx = canvas.getContext('2d');
      if (!ctx || (gray && !('filter' in ctx))) throw Error();
      if (frame instanceof HTMLVideoElement) frame.pause();
      if (gray) ctx.filter = 'grayscale(1)';
      ctx.drawImage(frame, 0, 0, canvas.width, canvas.height);
      canvas.toBlob((blob) => {
        if (revision.current !== generation) return;
        if (!blob) {
          setNotice('PNG export unavailable.');
          return;
        }
        setOutput(URL.createObjectURL(blob));
        setNotice(
          'Created a ' +
            canvas.width +
            ' × ' +
            canvas.height +
            ' PNG on this device.',
        );
      }, 'image/png');
    } catch {
      setNotice('This browser could not process the selected frame.');
    }
  }
  return (
    <section aria-label="On-device media">
      {storage && (
        <NeuralPanel key={'neural-' + workspaceId} workspace={workspaceId} />
      )}
      {storage && (
        <MediaRenderPanel key={workspaceId} workspaceId={workspaceId} />
      )}
      <MediaComposer
        inference={inference}
        key={workspaceId}
        workspaceId={workspaceId}
        publish={(file) => {
          if (file.type === 'audio/wav' || file.type === 'audio/mpeg')
            setAudio(file);
          else {
            reset();
            setOutput(URL.createObjectURL(file));
          }
        }}
      />
      <h3>Image and video frames</h3>
      <p>
        Choose an image or pause a video at the frame you want. Files stay in
        this tab unless you explicitly save or download them.
      </p>
      <label>
        Local file up to 32 MiB
        <input
          type="file"
          accept="image/png,image/jpeg,image/webp,image/bmp,video/mp4,video/webm,video/quicktime"
          onChange={(event) => {
            const file = event.target.files?.[0];
            event.target.value = '';
            if (!file) return;
            reset();
            if (
              !file.size ||
              file.size > 32 * 1024 * 1024 ||
              ![
                'image/png',
                'image/jpeg',
                'image/webp',
                'image/bmp',
                'video/mp4',
                'video/webm',
                'video/quicktime',
              ].includes(file.type)
            ) {
              setNotice(
                'Choose a PNG, JPEG, WebP, BMP, MP4, WebM or compatible MOV within the size limit.',
              );
              return;
            }
            setSource({
              url: URL.createObjectURL(file),
              video: file.type.startsWith('video/'),
            });
          }}
        />
      </label>
      {source && (
        <>
          {source.video ? (
            <video
              ref={video}
              src={source.url}
              controls
              muted
              playsInline
              preload="metadata"
              style={{ maxWidth: '100%' }}
              onError={() => setNotice('Unsupported video codec.')}
            />
          ) : (
            <img
              ref={image}
              src={source.url}
              alt="Selected original"
              style={{ maxWidth: '100%' }}
              onError={() => setNotice('Could not decode this image.')}
            />
          )}
          <label>
            Longest side
            <select
              value={width}
              onChange={(event) => setWidth(Number(event.target.value))}
            >
              {[320, 640, 960, 1280, 1920].map((size) => (
                <option key={size}>{size}</option>
              ))}
            </select>
          </label>
          <label>
            <input
              type="checkbox"
              checked={gray}
              onChange={(event) => setGray(event.target.checked)}
            />
            Grayscale
          </label>
          <button type="button" onClick={capture}>
            Create PNG
          </button>
          <button type="button" onClick={reset}>
            Clear media
          </button>
        </>
      )}
      {output && (
        <div>
          <img alt="Exported frame" src={output} style={{ maxWidth: '100%' }} />
          <a href={output} download="thinkframe-frame.png">
            Download PNG
          </a>
        </div>
      )}
      <p role="status">{notice}</p>
      <VideoExport
        source={source?.video ? source.url : null}
        output={movie}
        publish={setMovie}
      />
      <AudioEditor
        file={audio}
        select={setAudio}
        clip={clip}
        publish={setClip}
      />
      {storage && (
        <MediaLibrary
          transcription={transcription}
          movie={movie}
          workspaceId={workspaceId}
          output={output}
          clip={clip}
          edit={(file) => {
            if (file.type === 'audio/wav' || file.type === 'audio/mpeg')
              setAudio(file);
            else {
              reset();
              setSource({
                url: URL.createObjectURL(file),
                video: file.type.startsWith('video/'),
              });
            }
          }}
        />
      )}
      <h3>On-device speech</h3>
      {voices.length ? (
        <>
          <label>
            Voice
            <select
              value={voice}
              onChange={(event) => setVoice(event.target.value)}
            >
              <option value="">Choose a local voice</option>
              {voices.map((item) => (
                <option key={item.voiceURI} value={item.voiceURI}>
                  {item.name} · {item.lang}
                </option>
              ))}
            </select>
          </label>
          <label>
            Read aloud
            <textarea
              maxLength={2000}
              value={speech}
              onChange={(event) => setSpeech(event.target.value)}
            />
          </label>
          <button
            type="button"
            disabled={!voice || !speech.trim()}
            onClick={() => {
              const selected = speechSynthesis
                .getVoices()
                .find((item) => item.localService && item.voiceURI === voice);
              if (!selected) {
                setNotice('Local voice unavailable.');
                return;
              }
              const phrase = new SpeechSynthesisUtterance(speech);
              phrase.voice = selected;
              phrase.lang = selected.lang;
              phrase.onerror = () =>
                setNotice('Speech stopped or unavailable.');
              speechSynthesis.cancel();
              speechSynthesis.speak(phrase);
            }}
          >
            Speak
          </button>
          <button type="button" onClick={() => speechSynthesis.cancel()}>
            Stop speech
          </button>
        </>
      ) : (
        <p>No on-device speech voice is available.</p>
      )}
    </section>
  );
}

function MediaLibrary({
  workspaceId,
  output,
  clip,
  movie,
  edit,
  transcription,
  inference = true,
}: {
  transcription: boolean;
  inference?: boolean;
  workspaceId: string;
  movie: string;
  output: string;
  clip: string;
  edit: (file: File) => void;
}) {
  const [items, setItems] = useState<ReturnType<typeof mediaItems.parse>>([]);
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState('');
  async function metadata() {
    const response = await fetch('/api/ai/workflows', {
      method: 'POST',
      cache: 'no-store',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ operation: 'media_list', workspace_id: workspaceId }),
      signal: AbortSignal.timeout(17000),
    });
    if (!response.ok) throw Error();
    return mediaItems.parse((await response.json()).data);
  }
  async function act(
    operation:
      | 'upload'
      | 'save'
      | 'audio'
      | 'movie'
      | 'edit'
      | 'download'
      | 'delete'
      | 'list',
    path?: string,
    file?: File,
  ) {
    setBusy(true);
    setStatus('');
    try {
      const target = new URL('/api/ai/media-file', window.location.origin);
      target.searchParams.set('workspace', workspaceId);
      if (path) target.searchParams.set('name', path.split('/').at(-1) ?? '');
      if (
        operation === 'movie' ||
        operation === 'save' ||
        operation === 'audio' ||
        operation === 'upload'
      ) {
        if (operation === 'movie')
          file = new File(
            [await (await fetch(movie)).blob()],
            'thinkframe-video.webm',
            { type: 'video/webm' },
          );
        if (operation === 'audio')
          file = new File(
            [await (await fetch(clip)).blob()],
            'thinkframe-clip.wav',
            { type: 'audio/wav' },
          );
        if (operation === 'save')
          file = new File(
            [await (await fetch(output)).blob()],
            'thinkframe-frame.png',
            { type: 'image/png' },
          );
        if (!file || file.size > 32 * 1024 * 1024 || !file.size) throw Error();
        const title = new TextEncoder().encode(file.name.slice(0, 120));
        const result = await fetch(target, {
          method: 'POST',
          headers: { 'Content-Type': file.type, 'x-media-title': btoa(String.fromCharCode(...title)) },
          body: file,
        });
        if (result.status !== 204) throw Error();
      } else if ((operation === 'download' || operation === 'edit') && path) {
        const result = await fetch(target, { cache: 'no-store' });
        if (!result.ok) throw Error();
        const blob = await result.blob();
        if (operation === 'edit') {
          const mime = blob.type;
          if (
            ![
              'audio/wav',
              'audio/mpeg',
              'image/png',
              'image/jpeg',
              'image/webp',
              'image/bmp',
              'video/mp4',
              'video/webm',
              'video/quicktime',
            ].includes(mime) ||
            blob.size > 33554432
          )
            throw Error();
          edit(new File([blob], 'source', { type: mime }));
          setStatus('Opened a private copy for local editing.');
          return;
        }
        const link = document.createElement('a');
        const url = URL.createObjectURL(blob);
        link.href = url;
        link.download = 'thinkframe.' + path.split('.').at(-1);
        link.click();
        setTimeout(() => URL.revokeObjectURL(url), 30000);
      } else if (operation === 'delete' && path) {
        const result = await fetch(target, { method: 'DELETE' });
        if (result.status !== 204) throw Error();
      }
      const rows = await metadata();
      setItems(rows);
      setStatus(rows.length + ' files in private storage.');
    } catch {
      setItems([]);
      setStatus(
        'Operation unconfirmed. Refresh your library before trying again.',
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <fieldset disabled={busy}>
      <legend>Private workspace media</legend>
      <p>
        Upload to your account in this workspace. Up to 20 files of 32 MiB each.
        Unused upload slots expire after 15 minutes.
      </p>
      <label>
        Upload file
        <input
          type="file"
          accept="image/png,image/jpeg,image/webp,image/bmp,audio/wav,audio/mpeg,audio/aiff,audio/flac,audio/ogg,audio/mp4,audio/x-aiff,video/mp4,video/webm,video/quicktime,video/x-matroska,text/vtt,application/x-subrip,.srt,.vtt"
          onChange={(event) => {
            const file = event.target.files?.[0];
            event.target.value = '';
            if (
              file &&
              confirm('Upload this file to private workspace storage?')
            ) {
              const extension = file.name.split('.').pop()?.toLowerCase();
              const mime =
                extension === 'srt'
                  ? 'application/x-subrip'
                  : extension === 'vtt'
                    ? 'text/vtt'
                    : file.type === 'audio/x-aiff'
                      ? 'audio/aiff'
                      : file.type === 'image/x-ms-bmp'
                        ? 'image/bmp'
                        : file.type;
              void act(
                'upload',
                undefined,
                mime === file.type
                  ? file
                  : new File([file], file.name, { type: mime }),
              );
            }
          }}
        />
      </label>
      {movie && (
        <button type="button" onClick={() => void act('movie')}>
          Upload exported WebM
        </button>
      )}
      {clip && (
        <button type="button" onClick={() => void act('audio')}>
          Upload exported WAV
        </button>
      )}
      {output && (
        <button type="button" onClick={() => void act('save')}>
          Upload exported PNG
        </button>
      )}
      <button type="button" onClick={() => void act('list')}>
        Refresh private files
      </button>
      <p role="status">{status}</p>
      {transcription && (
        <SpeechJobs
          key={items.map((item) => item.path).join(',')}
          items={items}
          workspaceId={workspaceId}
        />
      )}
      {items.map((item) => (
        <article key={item.path}>
          <p>
            {item.title} · {new Date(item.created_at).toLocaleString()}
          </p>
          {[
            '.wav',
            '.mp3',
            '.png',
            '.jpg',
            '.webp',
            '.bmp',
            '.mp4',
            '.webm',
            '.mov',
          ].some((ext) => item.path.endsWith(ext)) && (
            <button type="button" onClick={() => void act('edit', item.path)}>
              Open in editor
            </button>
          )}
          <button type="button" onClick={() => void act('download', item.path)}>
            Download
          </button>
          <button
            type="button"
            onClick={() => {
              if (confirm('Permanently delete this stored file?'))
                void act('delete', item.path);
            }}
          >
            Delete
          </button>
        </article>
      ))}
    </fieldset>
  );
}

function AudioEditor({
  file,
  select,
  clip,
  publish,
}: {
  file: File | null;
  select: (file: File | null) => void;
  clip: string;
  publish: (url: string) => void;
}) {
  const [start, setStart] = useState('0');
  const [end, setEnd] = useState('');
  const [mono, setMono] = useState(false);
  const [normalize, setNormalize] = useState(false);
  const [status, setStatus] = useState('');
  const [busy, setBusy] = useState(false);
  const current = useRef<Worker | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  useEffect(
    () => () => {
      if (clip) URL.revokeObjectURL(clip);
    },
    [clip],
  );
  useEffect(() => {
    setBusy(false);
    publish('');
    setStatus('');
    setStart('0');
    setEnd('');
    return () => {
      current.current?.terminate();
      current.current = null;
      clearTimeout(timer.current);
    };
  }, [file, publish]);
  function stop(message: string) {
    clearTimeout(timer.current);
    current.current?.terminate();
    current.current = null;
    setBusy(false);
    setStatus(message);
  }
  async function convert() {
    if (!file || current.current) return;
    if (!file.size || file.size > 33554432) {
      setStatus('Choose a WAV or MP3 file within 32 MiB.');
      return;
    }
    setBusy(true);
    setStatus('Processing locally…');
    publish('');
    let worker: Worker;
    try {
      worker = new Worker('/pcm-worker.js');
    } catch {
      stop('Background processing unavailable.');
      return;
    }
    current.current = worker;
    timer.current = setTimeout(() => stop('Processing timed out.'), 30000);
    worker.onerror = () => {
      if (current.current === worker) stop('Could not process audio.');
    };
    worker.onmessage = ({ data }) => {
      if (current.current !== worker) return;
      if (data.error === 'codec') {
        stop('MP3 decoding is unavailable in this browser. Choose PCM WAV.');
        return;
      }
      if (data.error) {
        stop(
          'Check the time range and format. Use 16-bit mono or stereo PCM WAV or a supported MP3 up to 150 seconds.',
        );
        return;
      }
      publish(URL.createObjectURL(new Blob([data.wav], { type: 'audio/wav' })));
      stop(
        data.seconds.toFixed(2) +
          ' s · ' +
          data.rate +
          ' Hz · ' +
          data.tracks +
          ' channels · Before normalization, peak ' +
          data.peak.toFixed(3) +
          ' and RMS ' +
          data.rms.toFixed(3),
      );
    };
    try {
      const buffer = await file.arrayBuffer();
      if (current.current === worker)
        worker.postMessage(
          {
            buffer,
            mp3: file.type === 'audio/mpeg' || /\\.mp3$/i.test(file.name),
            start: Number(start),
            end: end ? Number(end) : null,
            mono,
            normalize,
          },
          [buffer],
        );
    } catch {
      if (current.current === worker) stop('Could not read file.');
    }
  }
  return (
    <section aria-label="Audio editor">
      <h3>Trim and normalize audio</h3>
      <fieldset disabled={busy}>
        <legend>16-bit PCM WAV or MP3 · up to 32 MiB</legend>
        <p>
          MP3 up to 150 seconds requires local WebCodecs support. Export a WAV
          clip of 0.25–20 seconds for private transcription. Listen before
          uploading.
        </p>
        <label>
          Source
          <input
            type="file"
            accept=".wav,audio/wav,.mp3,audio/mpeg"
            onChange={(e) => {
              const source = e.target.files?.[0];
              e.target.value = '';
              if (source) select(source);
            }}
          />
        </label>
        {file && <p>{file.name}</p>}
        <label>
          Start in seconds
          <input
            type="number"
            min="0"
            step="0.01"
            value={start}
            onChange={(e) => setStart(e.target.value)}
          />
        </label>
        <label>
          End in seconds (optional)
          <input
            type="number"
            min="0"
            step="0.01"
            value={end}
            onChange={(e) => setEnd(e.target.value)}
          />
        </label>
        <label>
          <input
            type="checkbox"
            checked={mono}
            onChange={(e) => setMono(e.target.checked)}
          />
          Mix down to mono
        </label>
        <label>
          <input
            type="checkbox"
            checked={normalize}
            onChange={(e) => setNormalize(e.target.checked)}
          />
          Normalize peak to 95%
        </label>
        <button type="button" disabled={!file} onClick={() => void convert()}>
          Create clip
        </button>
        <button type="button" onClick={() => select(null)}>
          Clear audio
        </button>
      </fieldset>
      {busy && (
        <button type="button" onClick={() => stop('Cancelled.')}>
          Cancel processing
        </button>
      )}
      <p role="status">{status}</p>
      {clip && (
        <>
          <audio controls src={clip} />
          <a download="thinkframe-clip.wav" href={clip}>
            Download WAV
          </a>
        </>
      )}
    </section>
  );
}
