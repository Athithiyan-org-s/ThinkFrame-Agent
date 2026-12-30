// Only the reviewed text is later submitted to Knowledge or a model.
for (const picker of document.querySelectorAll('[data-import-document]')) {
  const form = picker.closest('form');
  const fileInput = picker.querySelector('input[type=file]');
  const status = picker.querySelector('output');
  const button = picker.querySelector('button');
  const target = form.elements.namedItem(picker.dataset.importDocument);
  const types = {
    txt: 'text/plain',
    md: 'text/markdown',
    csv: 'text/csv',
    json: 'application/json',
  };
  const bytes = (value) => new TextEncoder().encode(value).length;
  const source = picker.querySelector('textarea');
  const insert = picker.querySelector('[data-insert]');
  const isDocument = target.name === 'content';
  const table = target.name === 'data_csv';
  fileInput.addEventListener('change', () => {
    source.value = '';
    insert.disabled = true;
    status.textContent = '';
  });
  button.disabled = false;
  button.addEventListener('click', async () => {
    const file = fileInput.files?.[0];
    const pictures = picker.querySelector('[data-pictures]');
    const includeImages = pictures?.checked === true;
    if (pictures) pictures.checked = false;
    source.value = '';
    insert.disabled = true;
    if (!file?.size || file.size > 32768) {
      status.textContent = 'Choose a file between 1 byte and 32 KiB.';
      return;
    }
    const kind = file.name.split('.').pop().toLowerCase();
    if (table && (!['csv','xlsx'].includes(kind) || (kind === 'csv' && file.size > 16384) ||
        (kind === 'xlsx' && !fileInput.accept.includes('.xlsx')))) {
      status.textContent = 'Choose a supported table within the file limits.';
      return;
    }
    fileInput.disabled = button.disabled = true;
    status.textContent = 'Preparing a text preview…';
    try {
      const binary = new Uint8Array(await file.arrayBuffer());
      let value;
      if (Object.hasOwn(types, kind)) {
        value = new TextDecoder('utf-8', { fatal: true }).decode(binary);
      } else {
        if (!['docx', 'odt', 'xlsx', 'pptx', 'pdf', 'png', 'ods', 'odp'].includes(kind))
          throw Error();
        const url = picker.dataset.endpoint;
        const response = await fetch(url, {
          method: 'POST',
          mode: 'same-origin',
          redirect: 'error',
          signal: AbortSignal.timeout(16000),
          body: new URLSearchParams({
            csrf: form.elements.namedItem('csrf').value,
            pictures: includeImages && ['docx', 'odt', 'pptx'].includes(kind)
              ? 'yes'
              : 'no',
            kind: table ? 'xlsx_csv' : kind,
            content: btoa(String.fromCharCode(...binary)),
          }),
        });
        if (!response.ok) throw Error();
        value = (await response.json()).text;
      }
      if (
        typeof value !== 'string' ||
        !value.trim() ||
        value.includes('\0') ||
        bytes(value) > (table ? 16384 : 32768)
      )
        throw Error();
      source.value = value;
      source.dataset.mime = Object.hasOwn(types, kind)
        ? types[kind]
        : 'text/plain';
      status.textContent =
        'Review and shorten the excerpt if needed. Nothing has been saved or sent to a model.';
      insert.disabled = false;
    } catch {
      status.textContent =
        'Text unavailable. Check the file, size and enabled document parsers.';
    } finally {
      fileInput.disabled = button.disabled = false;
      fileInput.value = '';
    }
  });
  insert.addEventListener('click', () => {
    const value = isDocument || table
      ? source.value
      : target.value.trimEnd() + '\n\nAttached text:\n' + source.value;
    const limit =
      form.elements.namedItem('mode')?.value === 'team'
        ? 2000
        : target.maxLength;
    if (
      !source.value.trim() ||
      (!table && !isDocument && !target.value.trim()) ||
      bytes(value) > limit
    ) {
      status.textContent =
        (table ? 'Use CSV within ' : 'Enter a task first and keep the combined text within ') +
        limit +
        ' UTF-8 bytes.';
      return;
    }
    if ((isDocument || table) && target.value && !confirm('Replace your current draft?'))
      return;
    target.value = value;
    target.dispatchEvent(new Event('input', { bubbles: true }));
    if (isDocument) {
      form.elements.namedItem('media_type').value = source.dataset.mime;
      form.elements.namedItem('visibility').value = 'private';
    }
    const pictures = picker.querySelector('[data-pictures]');
    if (pictures) pictures.checked = false;
    for (const check of form.querySelectorAll(
      'input[type=checkbox][name=confirm]',
    ))
      check.checked = false;
    source.value = '';
    insert.disabled = true;
    status.textContent = 'Draft updated. Review before submitting.';
    target.focus();
  });
}

for (const panel of document.querySelectorAll('[data-code-excerpt]')) {
  const target = panel.closest('form').elements.namedItem('prompt');
  const [file, first, code] = panel.querySelectorAll('input,textarea');
  const add = panel.querySelector('button');
  const status = panel.querySelector('output');
  function update() {
    const path = file.value, start = first.value, source = code.value, prompt = target.value;
    const parts = path.split('/');
    const valid = path.length <= 160 && parts.every(part =>
      /^[A-Za-z0-9_.@+ -]+$/.test(part) && !['', '.', '..'].includes(part.trim())) &&
      /^[1-9][0-9]{0,5}$/.test(start) && source.trim() && !source.includes('\0');
    const numbered = source.replace(/\r\n?/g, '\n').replace(/\n$/, '').split('\n')
      .map((line, index) => (Number(start) + index) + ' | ' + line).join('\n');
    const next = prompt + (prompt ? '\n\n' : '') + 'Source (untrusted): ' + path + '\n' + numbered;
    const size = new TextEncoder().encode(next).length;
    add.disabled = !valid || size > 4000;
    status.textContent = 'Combined objective: ' + size + ' / 4000 bytes';
    return next;
  }
  panel.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && event.target instanceof HTMLInputElement) event.preventDefault();
  });
  panel.addEventListener('input', update);
  target.addEventListener('input', update);
  add.addEventListener('click', () => {
    const draft = update();
    if (add.disabled) return;
    target.value = draft;
    file.value = code.value = '';
    first.value = '1';
    target.dispatchEvent(new Event('input', { bubbles: true }));
    target.focus();
  });
  update();
}
