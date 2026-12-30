'use strict';
for (const panel of document.querySelectorAll('[data-local-token-stream]')) {
  const form = panel.querySelector('form'),
    status = panel.querySelector('[data-local-status]'),
    output = panel.querySelector('[data-local-output]'),
    cancel = panel.querySelector('[data-local-cancel]');
  if (!form || !status || !output || !cancel) continue;
  const workspace = panel.getAttribute('data-local-token-stream');
  const submit = form.querySelector('button[type="submit"],button:not([type])');
  const encoder = new TextEncoder();
  let active = null;
  cancel.addEventListener('click', () => active?.abort());
  window.addEventListener('pagehide', () => active?.abort());
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (active) return;
    const values = new FormData(form),
      prompt = values.get('prompt'),
      maximum = Number(values.get('max_tokens'));
    if (
      typeof prompt !== 'string' ||
      !prompt.trim() ||
      encoder.encode(prompt).length > 8000 ||
      !Number.isInteger(maximum) ||
      maximum < 1 ||
      maximum > 512
    ) {
      status.textContent = 'Check the message and output limits.';
      return;
    }
    if (!globalThis.crypto?.randomUUID) {
      status.textContent = 'A secure browser context is required.';
      return;
    }
    const requestID = crypto.randomUUID();
    values.set('request_id', requestID);
    const url = new URL(form.action, location.origin);
    if (
      url.origin !== location.origin ||
      url.pathname !== '/app/workspaces/' + workspace + '/local-ai/stream'
    )
      return;
    const controller = new AbortController();
    active = controller;
    cancel.disabled = false;
    if (submit) submit.disabled = true;
    status.textContent = 'Receiving local response…';
    output.textContent = '';
    let reader;
    try {
      const response = await fetch(url, {
        method: 'POST',
        credentials: 'same-origin',
        cache: 'no-store',
        redirect: 'error',
        headers: { Accept: 'text/event-stream' },
        body: new URLSearchParams(values),
        signal: controller.signal,
      });
      if (
        !response.ok ||
        !response.body ||
        response.headers.get('content-type')?.split(';', 1)[0] !==
          'text/event-stream'
      )
        throw Error();
      reader = response.body.getReader();
      const decoder = new TextDecoder('utf-8', { fatal: true });
      let pending = '',
        text = '',
        bytes = 0,
        textBytes = 0,
        sequence = 0,
        finished = false;
      while (!finished) {
        const next = await reader.read();
        if (next.done) throw Error();
        bytes += next.value.byteLength;
        if (bytes > 1024 * 1024) throw Error();
        pending += decoder.decode(next.value, { stream: true });
        let split;
        while ((split = pending.indexOf('\n\n')) >= 0) {
          const frame = pending.slice(0, split);
          pending = pending.slice(split + 2);
          if (encoder.encode(frame).length > 256 * 1024) throw Error();
          const isDelta = frame.startsWith('event: delta\ndata: ');
          const isComplete = frame.startsWith('event: complete\ndata: ');
          if (!isDelta && !isComplete) throw Error();
          const row = JSON.parse(
            frame.slice(
              (isDelta ? 'event: delta\ndata: ' : 'event: complete\ndata: ')
                .length,
            ),
          );
          if (
            row.workspace_id !== workspace ||
            row.request_id !== requestID ||
            row.sequence !== ++sequence ||
            sequence > 2049
          )
            throw Error();
          if (isDelta) {
            if (typeof row.text !== 'string' || !row.text) throw Error();
            textBytes += encoder.encode(row.text).length;
            if (textBytes > 32768) throw Error();
            text += row.text;
            output.textContent = text;
          } else {
            const result = row.result;
            if (
              !result ||
              result.text !== text ||
              !text.trim() ||
              result.model !== 'thinkframe-local' ||
              result.cost_status !== 'local_no_provider_charge' ||
              !['stop', 'length'].includes(result.finish_reason) ||
              !Number.isInteger(result.completion_tokens) ||
              result.completion_tokens < 1 ||
              result.completion_tokens > maximum ||
              !Number.isInteger(result.prompt_tokens) ||
              result.prompt_tokens < 1 ||
              result.prompt_tokens + result.completion_tokens > 4096
            )
              throw Error();
            let usage=result.completion_tokens;
            let activity='';
            if (result.steps!==undefined) {
              if (values.get('adaptive')!=='yes' || !Array.isArray(result.steps) ||
                  result.steps.length<1 || result.steps.length>4) throw Error();
              const calls=result.planning?[result.planning,...result.steps]:result.steps;
              if(calls.some(call=>!Number.isInteger(call.prompt_tokens)||call.prompt_tokens<0||
                 !Number.isInteger(call.completion_tokens)||call.completion_tokens<1||
                 call.prompt_tokens+call.completion_tokens>4096)) throw Error();
              usage=calls.reduce((sum,call)=>sum+call.completion_tokens,0);
              if (usage!==result.total_completion_tokens || usage>maximum+768 ||
                  calls.reduce((sum,call)=>sum+call.prompt_tokens,0)!==result.total_prompt_tokens ||
                  result.steps.at(-1).completion_tokens!==result.completion_tokens) throw Error();
              activity=' · '+(result.planning?'Planning → ':'')+
                result.steps.map(step=>step.role+' ('+step.completion_tokens+')').join(' → ');
            }
            status.textContent =
              (result.finish_reason==='length'?'Incomplete. Output limit reached. ':
                result.incomplete_tasks?.length?'Partial response. Unfinished tasks: '+result.incomplete_tasks.join(', ')+'. ':'Complete. ')+
              usage+' output tokens. No hosted provider charge.'+activity;
            finished = true;
            break;
          }
        }
        if (encoder.encode(pending).length > 256 * 1024) throw Error();
      }
    } catch {
      output.textContent = '';
      status.textContent = controller.signal.aborted
        ? 'Stream cancelled. No automatic retry.'
        : 'Stream interrupted. Partial output discarded; no automatic retry.';
    } finally {
      if (reader) {
        await reader.cancel().catch(() => {});
        reader.releaseLock();
      }
      active = null;
      cancel.disabled = true;
      if (submit) submit.disabled = false;
    }
  });
}
