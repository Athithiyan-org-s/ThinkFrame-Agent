type Row = Record<string, any>;
type Button = (
  parent: HTMLElement,
  label: string,
  fn: () => Promise<void>,
) => void;
const states = [
  'queued',
  'running',
  'succeeded',
  'failed',
  'cancelled',
  'reconciliation_required',
];
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/;

function bounded(n: unknown, min: number, max: number): n is number {
  return (
    typeof n === 'number' && Number.isSafeInteger(n) && min <= n && n <= max
  );
}
function exact(row: Row, keys: string) {
  return (
    row &&
    typeof row === 'object' &&
    !Array.isArray(row) &&
    Object.keys(row).sort().join(' ') === keys &&
    keys.split(' ').every((key) => Object.hasOwn(row, key))
  );
}
function validDesign(d: Row) {
  if (d?.kind === 'graphic') {
    return (
      exact(d, 'kind palette shapes') &&
      Array.isArray(d.palette) &&
      bounded(d.palette.length, 2, 16) &&
      d.palette.every(
        (rgb: unknown) =>
          Array.isArray(rgb) &&
          rgb.length === 3 &&
          rgb.every((c) => bounded(c, 0, 255)),
      ) &&
      Array.isArray(d.shapes) &&
      bounded(d.shapes.length, 1, 16) &&
      d.shapes.every(
        (s: Row) =>
          exact(s, 'color h kind w x y') &&
          ['box', 'oval'].includes(s.kind) &&
          bounded(s.x, 0, 127) &&
          bounded(s.y, 0, 127) &&
          bounded(s.w, 1, 128 - s.x) &&
          bounded(s.h, 1, 128 - s.y) &&
          bounded(s.color, 0, d.palette.length - 1),
      )
    );
  }
  return (
    d?.kind === 'melody' &&
    exact(d, 'duration_ms kind notes') &&
    bounded(d.duration_ms, 100, 2000) &&
    Array.isArray(d.notes) &&
    bounded(d.notes.length, 1, 16) &&
    d.notes.every(
      (n: Row) =>
        exact(n, 'frequency_hz gain length_ms start_ms') &&
        bounded(n.start_ms, 0, 1999) &&
        bounded(n.length_ms, 25, d.duration_ms - n.start_ms) &&
        bounded(n.frequency_hz, 80, 2000) &&
        bounded(n.gain, 1, 1000),
    )
  );
}

async function verifiedFile(row: Row) {
  const a = row.artifact;
  if (
    !exact(a, 'bytes hex mime sha256') ||
    a.mime !== row.mime ||
    !bounded(a.bytes, 44, 16502) ||
    typeof a.hex !== 'string' ||
    a.hex.length !== 2 * a.bytes ||
    !/^[a-f0-9]+$/.test(a.hex) ||
    typeof a.sha256 !== 'string' ||
    !/^[a-f0-9]{64}$/.test(a.sha256)
  )
    throw Error();
  const bytes = Uint8Array.from(a.hex.match(/../g) as string[], (x) =>
    parseInt(x, 16),
  );
  const hash = await crypto.subtle.digest('SHA-256', bytes);
  if (
    Array.from(new Uint8Array(hash), (n) =>
      n.toString(16).padStart(2, '0'),
    ).join('') !== a.sha256
  )
    throw Error();
  const view = new DataView(bytes.buffer);
  const word = (i: number) => view.getUint32(i, true);
  if (a.mime === 'image/bmp') {
    const count = word(46),
      offset = 54 + count * 4;
    if (
      view.getUint16(0, true) !== 0x4d42 ||
      word(2) !== a.bytes ||
      word(6) !== 0 ||
      word(10) !== offset ||
      word(14) !== 40 ||
      word(18) !== 128 ||
      word(22) !== 128 ||
      word(26) !== 0x80001 ||
      word(30) !== 0 ||
      ![0, 16384].includes(word(34)) ||
      word(38) !== 0 ||
      word(42) !== 0 ||
      word(50) !== 0 ||
      !bounded(count, 2, 16) ||
      a.bytes !== offset + 16384 ||
      bytes.subarray(offset).some((n) => n >= count)
    )
      throw Error();
    for (let i = 57; i < offset; i += 4) if (bytes[i] !== 0) throw Error();
  } else if (
    a.hex.slice(0, 8) !== '52494646' ||
    word(4) !== a.bytes - 8 ||
    word(40) !== a.bytes - 44 ||
    a.hex.slice(16, 80) !==
      '57415645666d74201000000001000100401f0000401f00000100080064617461' ||
    !bounded((a.bytes - 44) / 8, 100, 2000)
  )
    throw Error();
  return new Blob([bytes], { type: a.mime });
}

export function mediaRender(
  parent: HTMLElement,
  workspace: string,
  actor: string,
  current: () => boolean,
  bridge: (payload: Row) => Promise<unknown>,
  button: Button,
  download: (node: HTMLElement, name: string, data: Blob) => void,
) {
  const panel = document.createElement('details');
  parent.append(panel);
  const add = (target: HTMLElement, tag: string, value: string) => {
    const el = document.createElement(tag);
    el.textContent = value;
    target.append(el);
    return el;
  };
  add(panel, 'summary', 'Private graphics and audio');
  add(
    panel,
    'p',
    'Review a 128 × 128 indexed image or up to two seconds of audio. Local rendering keeps the design and result privately for up to 24 hours.',
  );
  const input = document.createElement('textarea');
  input.rows = 10;
  input.maxLength = 4096;
  const graphic = JSON.stringify(
    {
      kind: 'graphic',
      palette: [
        [19, 37, 51],
        [128, 218, 195],
      ],
      shapes: [{ kind: 'box', x: 24, y: 40, w: 80, h: 48, color: 1 }],
    },
    null,
    2,
  );
  const tone = JSON.stringify(
    {
      kind: 'melody',
      duration_ms: 500,
      notes: [{ start_ms: 0, length_ms: 400, frequency_hz: 440, gain: 400 }],
    },
    null,
    2,
  );
  input.value = graphic;
  button(panel, 'Load graphic example', async () => {
    input.value = graphic;
    review.replaceChildren();
  });
  button(panel, 'Load single tone example', async () => {
    input.value = tone;
    review.replaceChildren();
  });
  add(panel, 'label', 'Design JSON').append(input);
  const review = document.createElement('section'),
    history = document.createElement('section');
  const notice = add(panel, 'p', '');
  notice.setAttribute('role', 'status');
  let pending: string | undefined;
  input.oninput = () => review.replaceChildren();
  const live = () => panel.isConnected && current();
  async function run(action: string, fields: Row = {}) {
    if (!live()) return;
    const rows = await bridge({ operation: 'media_render', action, ...fields });
    if (!live()) return;
    if (
      !Array.isArray(rows) ||
      rows.length > 20 ||
      new Set(rows.map((r) => r.id)).size !== rows.length ||
      rows.some(
        (r) =>
          !exact(
            r,
            'actor_id artifact expires_at id mime state workspace_id',
          ) ||
          r.workspace_id !== workspace ||
          r.actor_id !== actor ||
          typeof r.id !== 'string' ||
          !uuid.test(r.id) ||
          !states.includes(r.state) ||
          !['image/bmp', 'audio/wav'].includes(r.mime) ||
          typeof r.expires_at !== 'string' ||
          !(Date.parse(r.expires_at) > Date.now()) ||
          (action !== 'read' && r.artifact !== null),
      )
    )
      throw Error();
    if (
      ['read', 'submit'].includes(action) &&
      (rows.length !== 1 || rows[0].id !== fields.id)
    )
      throw Error();
    if (action === 'read') {
      const row = rows[0];
      if (row.state !== 'succeeded') throw Error();
      const file = await verifiedFile(row);
      if (live() && Date.parse(row.expires_at) > Date.now())
        download(
          panel,
          row.id + (row.mime === 'image/bmp' ? '.bmp' : '.wav'),
          file,
        );
      return;
    }
    if (
      action === 'submit' &&
      rows[0].mime !==
        (fields.design.kind === 'graphic' ? 'image/bmp' : 'audio/wav')
    )
      throw Error();
    if (action === 'erase' && rows.some((r) => r.id === fields.id))
      throw Error();
    if (pending && rows.some((r) => r.id === pending)) pending = undefined;
    if (!pending)
      notice.textContent = rows.length ? '' : 'No retained renders.';
    history.replaceChildren();
    for (const row of rows) {
      const item = add(history, 'article', '');
      add(
        item,
        'p',
        row.id +
          ' · ' +
          row.mime +
          ' · ' +
          row.state +
          ' · Expires ' +
          new Date(row.expires_at).toLocaleString(),
      );
      if (row.state === 'succeeded')
        button(item, 'Download verified file', () =>
          run('read', { id: row.id }),
        );
      if (['queued', 'running'].includes(row.state))
        button(item, 'Request cancellation', () =>
          run('cancel', { id: row.id }),
        );
      else
        button(item, 'Review erasure', async () => {
          item.replaceChildren();
          add(
            item,
            'p',
            'Erase the private design and result for ' +
              row.id +
              '? Downloaded copies remain.',
          );
          button(item, 'Erase this render', () =>
            run('erase', { id: row.id, consent: true }),
          );
          button(item, 'Keep render', () => run('list'));
        });
    }
  }
  button(panel, 'Review exact design', async () => {
    review.replaceChildren();
    if (!live() || pending) return;
    let design;
    try {
      design = JSON.parse(input.value);
    } catch {
      notice.textContent = 'Enter valid JSON.';
      return;
    }
    if (input.value.length > 4096 || !validDesign(design)) {
      notice.textContent =
        'Check the shape coordinates, palette or audio note limits.';
      return;
    }
    notice.textContent = '';
    const source = input.value;
    const preview = add(review, 'pre', JSON.stringify(design, null, 2));
    button(
      review,
      'Authorize this local render and private retention',
      async () => {
        if (
          !live() ||
          pending ||
          !preview.isConnected ||
          input.value !== source
        )
          return;
        pending = crypto.randomUUID();
        notice.textContent =
          'Check history for ' + pending + ' before submitting again.';
        review.replaceChildren();
        await run('submit', { id: pending, design, consent: true });
      },
    );
  });
  button(panel, 'Refresh render history', () => run('list'));
  button(panel, 'Dismiss unconfirmed request without retrying', async () => {
    if (pending) {
      notice.textContent = 'No retry sent. Check history for ' + pending;
      pending = undefined;
    }
  });
  panel.append(review, history);
}
