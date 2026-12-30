type Row = Record<string, any>;
type Button = (
  parent: HTMLElement,
  label: string,
  run: () => Promise<void>,
) => void;
const formats =
  'png jpg webp bmp wav aiff mp3 flac ogg m4a mp4 webm mov mkv vtt srt'.split(
    ' ',
  );
const audio = 'wav aiff mp3 flac ogg m4a mp4 webm mov mkv'.split(' ');
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/;
const limit = 32 * 1024 * 1024;
function encode(bytes: Uint8Array) {
  const chunks = [];
  for (let i = 0; i < bytes.length; i += 24576)
    chunks.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 24576))));
  return chunks.join('');
}

export function privateMedia(
  parent: HTMLElement,
  space: string,
  actor: string,
  current: () => boolean,
  call: (resource: string, payload: Row) => Promise<any>,
  button: Button,
  download: (node: HTMLElement, name: string, blob: Blob) => void,
) {
  const panel = document.createElement('details');
  parent.append(panel);
  const add = (target: HTMLElement, tag: string, value: string) => {
    const node = document.createElement(tag);
    node.textContent = value;
    target.append(node);
    return node;
  };
  add(panel, 'summary', 'Private files and local transcription');
  add(
    panel,
    'p',
    'Choose one image, recording, video or caption file up to 32 MiB. Uploading sends the file and its name to your workspace’s private storage. Transcription requires separate permission.',
  );
  const picker = document.createElement('input');
  picker.type = 'file';
  picker.accept = formats.map((s) => '.' + s).join(',') + ',.jpeg';
  add(panel, 'label', 'Private file').append(picker);
  const notice = add(panel, 'p', '');
  notice.setAttribute('role', 'status');
  const review = document.createElement('section'),
    files = document.createElement('section'),
    jobs = document.createElement('section');
  const live = () => current() && panel.isConnected;
  const prefix = space + '/' + actor + '/';
  function extension(path: unknown) {
    if (typeof path !== 'string' || !path.startsWith(prefix)) throw Error();
    const parts = path.slice(prefix.length).split('.');
    if (
      parts.length !== 2 ||
      !uuid.test(parts[0]) ||
      !formats.includes(parts[1])
    )
      throw Error();
    return parts[1];
  }
  function confirmAction(
    description: string,
    label: string,
    run: () => Promise<void>,
  ) {
    if (!live()) return;
    review.replaceChildren();
    const message = add(review, 'p', description);
    button(review, label, async () => {
      if (!live() || !message.isConnected) return;
      review.replaceChildren();
      notice.textContent = 'Action unconfirmed. Refresh before retrying.';
      await run();
    });
    button(review, 'Go back', async () => review.replaceChildren());
    review.scrollIntoView({ block: 'nearest' });
  }
  function checked(rows: unknown): Row[] {
    if (
      !Array.isArray(rows) ||
      rows.length > 20 ||
      rows.some((r) => r.workspace_id !== space || r.actor_id !== actor)
    )
      throw Error();
    return rows;
  }
  async function speech(action: string, fields: Row = {}) {
    if (!live()) return;
    const result = await call('workflow', {
      operation: 'speech',
      action,
      ...fields,
    });
    if (!live()) return;
    const rows = checked(result);
    if (
      new Set(rows.map((r) => r.id)).size !== rows.length ||
      rows.some(
        (r) =>
          !audio.includes(extension(r.path)) ||
          typeof r.id !== 'string' ||
          !uuid.test(r.id) ||
          typeof r.model !== 'string' ||
          !/^[a-f0-9]{64}$/.test(r.model) ||
          ![
            'queued',
            'running',
            'failed',
            'cancelled',
            'succeeded',
            'reconciliation_required',
          ].includes(r.state) ||
          typeof r.expires_at !== 'string' ||
          !(Date.parse(r.expires_at) > Date.now()) ||
          (r.text !== null &&
            (r.state !== 'succeeded' ||
              typeof r.text !== 'string' ||
              r.text.length > 8192)),
      ) ||
      (action === 'submit' &&
        !rows.some((r) => r.id === fields.id && r.path === fields.path)) ||
      (action === 'erase' && rows.some((r) => r.id === fields.id))
    )
      throw Error();
    jobs.replaceChildren();
    notice.textContent = rows.length
      ? 'Transcription history refreshed.'
      : 'No retained transcriptions.';
    for (const row of rows) {
      const item = add(jobs, 'article', '');
      add(
        item,
        'p',
        row.id +
          ' · ' +
          row.state +
          ' · ' +
          row.path.slice(prefix.length) +
          ' · Expires ' +
          new Date(row.expires_at).toLocaleString(),
      );
      if (row.text) add(item, 'pre', row.text);
      if (['queued', 'running'].includes(row.state))
        button(item, 'Request transcription cancellation', () =>
          speech('cancel', { id: row.id }),
        );
      else
        button(item, 'Review transcript erasure', async () =>
          confirmAction(
            'Erase the retained transcript for ' +
              row.id +
              '? The source file remains.',
            'Erase transcript',
            () => speech('erase', { id: row.id, consent: true }),
          ),
        );
    }
  }
  async function list() {
    if (!live()) return;
    const result = await call('workflow', { operation: 'media_list' });
    if (!live()) return;
    const rows = checked(result);
    if (
      new Set(rows.map((r) => r.path)).size !== rows.length ||
      rows.some(
        (r) =>
          !extension(r.path) ||
          typeof r.title !== 'string' ||
          !r.title.trim() ||
          r.title.length > 240,
      )
    )
      throw Error();
    files.replaceChildren();
    notice.textContent = rows.length
      ? 'Private files refreshed.'
      : 'No private files.';
    for (const row of rows) {
      const ext = extension(row.path),
        item = add(files, 'article', '');
      add(item, 'h4', row.title);
      add(item, 'p', row.path.slice(prefix.length));
      button(item, 'Download private file', async () => {
        if (!live() || !item.isConnected) return;
        const result = await call('privateMedia', {
          action: 'download',
          path: row.path,
          consent: true,
        });
        if (!live() || !item.isConnected) return;
        if (
          result.path !== row.path ||
          typeof result.data !== 'string' ||
          result.data.length > Math.ceil(limit / 3) * 4
        )
          throw Error();
        const binary = atob(result.data);
        if (!binary.length || binary.length > limit) throw Error();
        const data = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) data[i] = binary.charCodeAt(i);
        download(
          panel,
          'thinkframe-' + row.path.slice(prefix.length),
          new Blob([data], { type: 'application/octet-stream' }),
        );
      });
      if (audio.includes(ext))
        button(item, 'Review local transcription', async () =>
          confirmAction(
            'Process ' +
              row.title +
              ' (' +
              row.path.slice(prefix.length) +
              ') with the configured local speech model and retain its transcript privately?',
            'Authorize local transcription',
            async () => {
              const id = crypto.randomUUID();
              notice.textContent =
                'Check transcription history for ' + id + ' before retrying.';
              await speech('submit', { id, path: row.path, consent: true });
            },
          ),
        );
      button(item, 'Review file deletion', async () =>
        confirmAction(
          'Delete ' +
            row.title +
            ' (' +
            row.path.slice(prefix.length) +
            ') from private storage? Downloaded copies remain.',
          'Delete this private file',
          async () => {
            const removed = await call('privateMedia', {
              action: 'delete',
              path: row.path,
              consent: true,
            });
            if (!live() || removed.path !== row.path) throw Error();
            files.replaceChildren();
            jobs.replaceChildren();
            await list();
          },
        ),
      );
    }
  }
  picker.onchange = () => review.replaceChildren();
  button(panel, 'Review upload', async () => {
    const file = picker.files?.[0],
      suffix = file?.name.split('.').pop()?.toLowerCase();
    const ext = suffix === 'jpeg' ? 'jpg' : suffix;
    if (
      !file ||
      !file.name.includes('.') ||
      !ext ||
      !formats.includes(ext) ||
      file.size < 1 ||
      file.size > limit ||
      Array.from(file.name).length > 120
    ) {
      notice.textContent =
        'Choose a supported file up to 32 MiB with a name of at most 120 characters.';
      return;
    }
    confirmAction(
      'Upload ' +
        file.name +
        ' (' +
        file.size +
        ' bytes) to private storage in ' +
        space +
        '?',
      'Upload this file',
      async () => {
        const bytes = new Uint8Array(await file.arrayBuffer());
        if (!live() || picker.files?.[0] !== file || bytes.length !== file.size)
          return;
        const saved = await call('privateMedia', {
          action: 'upload',
          extension: ext,
          title: file.name,
          data: encode(bytes),
          consent: true,
        });
        if (!live() || extension(saved.path) !== ext) throw Error();
        picker.value = '';
        await list();
      },
    );
  });
  button(panel, 'Refresh private files', async () => {
    review.replaceChildren();
    files.replaceChildren();
    jobs.replaceChildren();
    await list();
  });
  button(panel, 'Refresh transcriptions', async () => {
    review.replaceChildren();
    jobs.replaceChildren();
    await speech('list');
  });
  panel.append(review, files, jobs);
}
