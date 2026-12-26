type Row = Record<string, any>;

const UUID_RE = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const DIGEST_RE = /^[0-9a-f]{64}$/;
const MODEL_RE = /^models\/[a-zA-Z0-9._-]+$/;

function el<K extends keyof HTMLElementTagNameMap>(parent: HTMLElement, tag: K, text?: string): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  parent.append(node);
  return node;
}

function utf8Bytes(value: string): number {
  return new TextEncoder().encode(value).length;
}

function validatePreview(
  raw: any,
  workspace: string,
  actor: string,
  requestId: string,
  mode: string,
  maxOutput: number,
  hasQuery: boolean,
  useMemories: boolean,
): Row {
  if (!raw || typeof raw !== 'object') throw Error();
  const expectedMax = mode === 'chat' ? maxOutput : Math.min(256, maxOutput);
  if (raw.workspace_id !== workspace || raw.actor_id !== actor || raw.id !== requestId ||
      raw.mode !== mode || raw.max_output !== expectedMax ||
      typeof raw.model_id !== 'string' || !MODEL_RE.test(raw.model_id) ||
      typeof raw.prompt !== 'string' || utf8Bytes(raw.prompt) < 1 || utf8Bytes(raw.prompt) > 4000 ||
      typeof raw.digest !== 'string' || !DIGEST_RE.test(raw.digest)) throw Error();
  if (!Array.isArray(raw.documents) || raw.documents.length > 4 ||
      !Array.isArray(raw.memory_ids) || raw.memory_ids.length > 2) throw Error();
  if ((!raw.documents.length && !raw.memory_ids.length) ||
      (!hasQuery && raw.documents.length) || (!useMemories && raw.memory_ids.length)) throw Error();
  for (const doc of raw.documents) {
    if (!doc || typeof doc !== 'object' || !UUID_RE.test(String(doc.document_id ?? '')) ||
        typeof doc.revision !== 'string' || !DIGEST_RE.test(doc.revision) ||
        !Number.isInteger(doc.ordinal) || doc.ordinal < 0 || doc.ordinal > 511) throw Error();
  }
  for (const memoryId of raw.memory_ids) {
    if (typeof memoryId !== 'string' || !UUID_RE.test(memoryId)) throw Error();
  }
  return raw;
}

export function workspaceGeminiContext(
  parent: HTMLElement,
  workspace: string,
  actor: string,
  bridge: (payload: Row) => Promise<any>,
  isCurrent: () => boolean,
  onSubmitted: (run: Row) => void,
) {
  let mode: 'objective' | 'chat' | 'agent' = 'objective';
  let prompt = '';
  let query = '';
  let collection = '';
  let method: 'text' | 'vector' | 'hybrid' = 'text';
  let useMemories = false;
  let maxOutput = 256;
  let preview: Row | undefined;
  let selection: Row | undefined;
  let queuedId: string | undefined;
  let uncertain = false;
  let busy = false;
  let disposed = false;
  let epoch = 0;

  const panel = document.createElement('fieldset');
  parent.append(panel);
  const notice = el(parent, 'p');
  notice.setAttribute('role', 'status');
  notice.setAttribute('aria-live', 'polite');

  const inScope = () => !disposed && panel.isConnected && isCurrent();
  const current = () => inScope() && document.visibilityState === 'visible';

  async function prepare() {
    if (!current() || busy) return;
    const trimmedPrompt = prompt.trim();
    const trimmedQuery = query.trim();
    const trimmedCollection = collection.trim();
    const byteCap = mode === 'chat' ? 2000 : 400;
    if (!trimmedPrompt || utf8Bytes(prompt) > byteCap || (!trimmedQuery && !useMemories) ||
        trimmedQuery.length > 256 || trimmedCollection.length > 80 ||
        !Number.isInteger(maxOutput) || maxOutput < 1 || maxOutput > 512) {
      notice.textContent = 'Provide a valid message, private search or memory selection, and output token ceiling.';
      return;
    }
    const reqEpoch = ++epoch;
    busy = true;
    panel.disabled = true;
    queuedId = undefined;
    uncertain = false;
    notice.textContent = 'Preparing non-executing private context preview…';
    const requestId = crypto.randomUUID();
    const input: Row = {
      operation: 'context_preview',
      id: requestId,
      mode,
      prompt,
      max_output: maxOutput,
      method: trimmedQuery ? method : 'text',
      document_query: trimmedQuery || null,
      use_memories: useMemories,
      ...(trimmedQuery && trimmedCollection ? { collection: trimmedCollection } : {}),
    };
    try {
      const result = validatePreview(
        await bridge(input), workspace, actor, requestId, mode, maxOutput, Boolean(trimmedQuery), useMemories,
      );
      if (!inScope() || reqEpoch !== epoch) return;
      selection = input;
      preview = result;
      notice.textContent = 'Exact outgoing prompt ready for review. No Gemini request has been sent.';
      render();
    } catch {
      if (inScope() && reqEpoch === epoch) {
        notice.textContent = 'No preview was confirmed. Check private knowledge access and matching sources.';
        render();
      }
    } finally {
      if (inScope() && reqEpoch === epoch) {
        busy = false;
        panel.disabled = document.visibilityState !== 'visible';
      }
    }
  }

  async function submit() {
    if (!current() || busy || uncertain || !preview || !selection || queuedId) return;
    const reqEpoch = ++epoch;
    busy = true;
    panel.disabled = true;
    notice.textContent = 'Submitting authorized private-context request…';
    try {
      const saved = await bridge({
        ...selection,
        operation: 'context_submit',
        digest: preview.digest,
        consent: true,
      });
      if (!saved || saved.id !== preview.id || saved.workspace_id !== workspace ||
          saved.actor_id !== actor || saved.model_id !== preview.model_id ||
          saved.prompt !== preview.prompt || saved.max_output !== preview.max_output) throw Error();
      if (!inScope() || reqEpoch !== epoch) return;
      queuedId = saved.id;
      notice.textContent = 'Queued. The answer remains private until independent zero-cost verification.';
      render();
      onSubmitted(saved);
    } catch {
      if (inScope() && reqEpoch === epoch) {
        uncertain = true;
        notice.textContent = 'Submission was not confirmed. Look up this request ID before creating another request.';
        render();
      }
    } finally {
      if (inScope() && reqEpoch === epoch) {
        busy = false;
        panel.disabled = document.visibilityState !== 'visible';
      }
    }
  }

  async function lookup() {
    if (!current() || busy || !preview) return;
    const reqEpoch = ++epoch;
    busy = true;
    panel.disabled = true;
    notice.textContent = 'Checking saved request status…';
    try {
      const row = await bridge({ operation: 'read', id: preview.id });
      if (!row || row.id !== preview.id || row.workspace_id !== workspace || row.actor_id !== actor) throw Error();
      if (!inScope() || reqEpoch !== epoch) return;
      queuedId = row.id;
      uncertain = false;
      notice.textContent = 'Found saved request in Gemini history.';
      render();
      onSubmitted(row);
    } catch {
      if (inScope() && reqEpoch === epoch) {
        notice.textContent = 'Saved request not found or status unavailable. Check Hosted chat history before retrying.';
        render();
      }
    } finally {
      if (inScope() && reqEpoch === epoch) {
        busy = false;
        panel.disabled = document.visibilityState !== 'visible';
      }
    }
  }

  function render() {
    if (!inScope()) return;
    panel.replaceChildren();
    el(panel, 'legend', 'Gemini with private context');
    el(panel, 'p', 'Only your private document excerpts and private memories are eligible. Preview makes no Gemini request. Confirming authorizes sending and saving the exact displayed prompt.');

    if (!preview) {
      const modeLabel = el(panel, 'label', 'Execution mode');
      const modeSelect = document.createElement('select');
      modeSelect.add(new Option('Adaptive objective', 'objective'));
      modeSelect.add(new Option('Chat', 'chat'));
      modeSelect.add(new Option('Agent draft', 'agent'));
      modeSelect.value = mode;
      modeSelect.onchange = () => { mode = modeSelect.value as 'objective' | 'chat' | 'agent'; render(); };
      modeLabel.append(modeSelect);

      const promptLabel = el(panel, 'label', `Message or task (max ${mode === 'chat' ? '2,000' : '400'} UTF-8 bytes)`);
      const promptInput = document.createElement('textarea');
      promptInput.rows = 4;
      promptInput.value = prompt;
      promptInput.oninput = () => { prompt = promptInput.value; };
      promptLabel.append(promptInput);

      const queryLabel = el(panel, 'label', 'Private document search (optional)');
      const queryInput = document.createElement('input');
      queryInput.maxLength = 256;
      queryInput.value = query;
      queryInput.oninput = () => {
        const hadQuery = Boolean(query.trim());
        query = queryInput.value;
        if (hadQuery !== Boolean(query.trim())) render();
      };
      queryLabel.append(queryInput);

      if (query.trim()) {
        const colLabel = el(panel, 'label', 'Collection name (optional)');
        const colInput = document.createElement('input');
        colInput.maxLength = 80;
        colInput.value = collection;
        colInput.oninput = () => { collection = colInput.value; };
        colLabel.append(colInput);

        const methodLabel = el(panel, 'label', 'Document retrieval method');
        const methodSelect = document.createElement('select');
        methodSelect.add(new Option('Full text', 'text'));
        methodSelect.add(new Option('Local vector', 'vector'));
        methodSelect.add(new Option('Full text and local vector', 'hybrid'));
        methodSelect.value = method;
        methodSelect.onchange = () => { method = methodSelect.value as 'text' | 'vector' | 'hybrid'; };
        methodLabel.append(methodSelect);
        el(panel, 'p', 'A collection, vector or hybrid search requires at least one matching private excerpt. Filtering stays local.');
      }

      const memLabel = el(panel, 'label');
      const memBox = document.createElement('input');
      memBox.type = 'checkbox';
      memBox.checked = useMemories;
      memBox.onchange = () => { useMemories = memBox.checked; };
      memLabel.append(memBox, document.createTextNode(' Include recent private memories'));

      const maxLabel = el(panel, 'label', 'Maximum output tokens');
      const maxInput = document.createElement('input');
      maxInput.type = 'number';
      maxInput.min = '1';
      maxInput.max = '512';
      maxInput.value = String(maxOutput);
      maxInput.oninput = () => { maxOutput = Number(maxInput.value); };
      maxLabel.append(maxInput);

      const previewBtn = el(panel, 'button', 'Preview exact prompt');
      previewBtn.type = 'button';
      previewBtn.onclick = () => void prepare();
    } else {
      el(panel, 'h4', 'Exact outgoing prompt');
      el(panel, 'p', `${preview.model_id} · ${preview.max_output} maximum output tokens · ${selection?.method ?? 'text'} retrieval · ${preview.documents.length} document excerpts · ${preview.memory_ids.length} memories`);
      if (preview.documents.length || preview.memory_ids.length) {
        const details = el(panel, 'details');
        el(details, 'summary', 'Attributed private sources');
        for (const doc of preview.documents) {
          el(details, 'p', `Document ${doc.document_id} · rev ${String(doc.revision).slice(0, 12)}… · chunk ${doc.ordinal}`);
        }
        for (const memoryId of preview.memory_ids) {
          el(details, 'p', `Memory ${memoryId}`);
        }
      }
      const pre = el(panel, 'pre', preview.prompt);
      pre.style.whiteSpace = 'pre-wrap';
      el(panel, 'p', `Request ID: ${preview.id}`);

      if (!queuedId) {
        const consentLabel = el(panel, 'label');
        const consentBox = document.createElement('input');
        consentBox.type = 'checkbox';
        consentBox.disabled = uncertain;
        consentLabel.append(consentBox, document.createTextNode(' I authorize sending and saving this exact private-context prompt with Gemini.'));

        const submitBtn = el(panel, 'button', 'Confirm and queue');
        submitBtn.type = 'button';
        submitBtn.disabled = true;
        consentBox.onchange = () => { submitBtn.disabled = uncertain || !consentBox.checked; };
        submitBtn.onclick = () => void submit();

        if (uncertain) {
          const lookupBtn = el(panel, 'button', 'Look up this request');
          lookupBtn.type = 'button';
          lookupBtn.onclick = () => void lookup();
        }
        const discardBtn = el(panel, 'button', uncertain ? 'Dismiss without retrying' : 'Discard preview');
        discardBtn.type = 'button';
        discardBtn.onclick = () => {
          preview = undefined;
          selection = undefined;
          uncertain = false;
          queuedId = undefined;
          notice.textContent = '';
          render();
        };
      } else {
        const resetBtn = el(panel, 'button', 'Prepare another private-context prompt');
        resetBtn.type = 'button';
        resetBtn.onclick = () => {
          preview = undefined;
          selection = undefined;
          queuedId = undefined;
          prompt = '';
          query = '';
          collection = '';
          method = 'text';
          useMemories = false;
          notice.textContent = '';
          render();
        };
      }
    }

    panel.disabled = busy || document.visibilityState !== 'visible';
  }

  function visibility() {
    if (!inScope()) return;
    if (document.visibilityState !== 'visible') {
      ++epoch;
      preview = undefined;
      selection = undefined;
      uncertain = false;
      queuedId = undefined;
      render();
      notice.textContent = 'Private context preview was cleared while the window was inactive.';
    } else {
      panel.disabled = busy;
    }
  }

  function dispose() {
    if (disposed) return;
    disposed = true;
    ++epoch;
    document.removeEventListener('visibilitychange', visibility);
    window.removeEventListener('pagehide', dispose);
    observer.disconnect();
    preview = undefined;
    selection = undefined;
    panel.replaceChildren();
    notice.textContent = '';
  }

  const observer = new MutationObserver(() => {
    if (!panel.isConnected || !isCurrent()) dispose();
  });
  document.addEventListener('visibilitychange', visibility);
  window.addEventListener('pagehide', dispose);
  observer.observe(document.body, { childList: true, subtree: true });
  render();
}
