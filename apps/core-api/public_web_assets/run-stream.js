/* Native browser updates: no build step, credentials, HTML injection or mutation. */
(() => {
  const terminal = new Set([
    'succeeded',
    'failed',
    'cancelled',
    'reconciliation_required',
  ]);
  const allowed = new Set(['queued', 'running', ...terminal]);
  const routePattern =
    /^\/app\/workspaces\/[0-9a-f-]{36}\/(?:runs|agent-runs|local-runs|workflows|gemini-chat)\/[0-9a-f-]{36}\/events$/;
  for (const panel of document.querySelectorAll('[data-run-stream]')) {
    const status = panel.querySelector('[data-run-status]');
    const output = panel.querySelector('[data-run-output]');
    const path = panel.dataset.runStream;
    if (!status || !output || !routePattern.test(path)) continue;
    if (!window.EventSource) {
      status.textContent = 'Live updates unavailable. Refresh the result.';
      continue;
    }
    let connection;
    let failures = 0;
    let stopped = false;
    let timer;
    const gemini = path.includes('/gemini-chat/');
    const deadline = Date.now() + 5 * 60 * 1000;
    const stop = (message) => {
      stopped = true;
      clearTimeout(timer);
      if (connection) connection.close();
      if (message) status.textContent = message;
    };
    const reconnect = () => {
      if (connection) connection.close();
      if (stopped) return;
      if ((gemini && Date.now() >= deadline) || ++failures > 4) {
        stop('Live updates interrupted. Refresh the complete result.');
        return;
      }
      status.textContent = 'Reconnecting to durable run state...';
      clearTimeout(timer);
      timer = setTimeout(connect, Math.min(8000, 1000 * 2 ** (failures - 1)));
    };
    function connect() {
      if (stopped) return;
      connection = new EventSource(path);
      connection.onmessage = (event) => {
        try {
          const data = JSON.parse(event.data);
          if (
            !allowed.has(data.state) ||
            typeof data.output !== 'string' ||
            data.output.length > 131072 ||
            (gemini &&
              !['not_available', 'accounting_pending', 'available'].includes(
                data.answer_state,
              ))
          ) {
            throw new Error();
          }
          failures = 0;
          status.textContent =
            'State: ' +
            data.state +
            (gemini && data.answer_state === 'accounting_pending'
              ? ' — awaiting independent cost verification'
              : '');
          output.textContent = data.output;
          if (
            terminal.has(data.state) &&
            data.answer_state !== 'accounting_pending'
          ) {
            stop('State: ' + data.state + '. Refresh for complete details.');
          }
        } catch {
          stop('Live update rejected. Refresh the result.');
        }
      };
      connection.addEventListener('reconnect', reconnect);
      connection.addEventListener('unavailable', () =>
        stop('Run updates unavailable. Refresh to check access.'),
      );
      connection.onerror = reconnect;
    }
    window.addEventListener('pagehide', () => stop(), { once: true });
    connect();
  }
})();
