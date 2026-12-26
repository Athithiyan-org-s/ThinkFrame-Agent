for (const form of document.querySelectorAll('form[data-media-upload]')) {
  const submit = form.querySelector('button');
  const output = form.querySelector('output');
  submit.disabled = false;
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    const data = new FormData(form);
    const file = data.get('source');
    const title = new TextEncoder().encode(data.get('title').trim());
    const extension = file?.name?.split('.').pop()?.toLowerCase();
    const mime =
      extension === 'srt'
        ? 'application/x-subrip'
        : extension === 'vtt'
          ? 'text/vtt'
          : file?.type === 'audio/x-aiff'
            ? 'audio/aiff'
            : file?.type === 'image/x-ms-bmp'
              ? 'image/bmp'
              : file?.type;
    if (
      !file?.size ||
      file.size > 33554432 ||
      !mime ||
      !title.length ||
      title.length > 120
    ) {
      output.textContent =
        'Use a supported file up to 32 MiB and a title up to 120 UTF-8 bytes.';
      return;
    }
    submit.disabled = true;
    output.textContent = 'Uploading private copy…';
    try {
      const response = await fetch(form.action, {
        method: 'POST',
        body: file,
        credentials: 'same-origin',
        mode: 'same-origin',
        redirect: 'error',
        signal: AbortSignal.timeout(60000),
        headers: {
          'Content-Type': mime,
          'X-CSRF-Token': data.get('csrf'),
          'X-Media-Title': btoa(String.fromCharCode(...title)),
          'X-Private-Copy': data.get('confirm'),
        },
      });
      if (response.status !== 204) throw Error();
      form.reset();
      location.reload();
    } catch {
      output.textContent =
        'Upload unconfirmed. Refresh private files before retrying.';
      submit.disabled = false;
    }
  });
}
