type Row = Record<string, any>;

export const EXTERNAL_ACTION_PATHS: Record<string, string> = {
  create_work_item_v1: '/thinkframe/work-items',
  publish_review_notice_v1: '/thinkframe/review-notices',
};

export function deliveryPath(effect?: string | null): string {
  return effect ? (EXTERNAL_ACTION_PATHS[effect] ?? '') : '/thinkframe/artifacts';
}

const UUID_RE = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const HOST_RE = /^[a-z0-9][a-z0-9.-]*\.[a-z]{2,63}$/;
const DIGEST_RE = /^[0-9a-f]{64}$/;
const AGENT_RE = /^[a-z][a-z0-9_-]{0,23}$/;
const STATES = new Set(['pending', 'approved', 'rejected', 'revoked', 'queued', 'sending', 'accepted', 'unknown', 'expired']);

async function sha256Hex(value: string): Promise<string> {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
  return Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, '0')).join('');
}

async function validateInbox(
  raw: any,
  workspace: string,
  actor: string,
  action: string,
  target?: Row,
  requestPayload?: Row,
): Promise<Row> {
  if (!raw || typeof raw !== 'object') throw Error();
  if (raw.workspace_id !== workspace || raw.actor_id !== actor || typeof raw.admin !== 'boolean') throw Error();
  if (raw.destination != null && (typeof raw.destination !== 'string' || !HOST_RE.test(raw.destination))) throw Error();
  if (raw.enabled_actions != null && (!Array.isArray(raw.enabled_actions) || raw.enabled_actions.length > 2 ||
      raw.enabled_actions.some((item: unknown) => typeof item !== 'string' || !(item in EXTERNAL_ACTION_PATHS)))) throw Error();
  if (!Array.isArray(raw.entries) || raw.entries.length > 50) throw Error();
  const seen = new Set<string>();
  for (const item of raw.entries) {
    if (!item || typeof item !== 'object' || typeof item.id !== 'string' || !UUID_RE.test(item.id) || seen.has(item.id)) throw Error();
    seen.add(item.id);
    if (item.workspace_id !== workspace || (!raw.admin && item.author !== actor) ||
        !UUID_RE.test(String(item.author ?? '')) || !UUID_RE.test(String(item.artifact ?? '')) ||
        !Number.isInteger(item.revision) || item.revision < 1 ||
        typeof item.host !== 'string' || item.host.length > 253 || !HOST_RE.test(item.host) ||
        typeof item.digest !== 'string' || !DIGEST_RE.test(item.digest) ||
        typeof item.state !== 'string' || !STATES.has(item.state)) throw Error();
    const hasObjective = item.objective_id != null;
    if (hasObjective !== (item.agent_id != null) || hasObjective !== (item.binding_digest != null)) throw Error();
    if (hasObjective && (!UUID_RE.test(String(item.objective_id)) ||
        typeof item.agent_id !== 'string' || !AGENT_RE.test(item.agent_id) ||
        typeof item.binding_digest !== 'string' || !DIGEST_RE.test(item.binding_digest))) throw Error();
    if (item.external_action != null && (typeof item.external_action !== 'string' ||
        !(item.external_action in EXTERNAL_ACTION_PATHS) || !hasObjective)) throw Error();
    const receiptFlags = [item.receipt_id != null, item.receipt_digest != null, item.receipt_outcome != null, item.receipt_observed_at != null];
    if (receiptFlags.some(Boolean) && !receiptFlags.every(Boolean)) throw Error();
    if (item.receipt_id != null && (!UUID_RE.test(String(item.receipt_id)) ||
        typeof item.receipt_digest !== 'string' || !DIGEST_RE.test(item.receipt_digest) ||
        !['applied', 'not_applied'].includes(String(item.receipt_outcome)) ||
        typeof item.receipt_observed_at !== 'string' || !['accepted', 'unknown'].includes(item.state))) throw Error();
  }
  if (target) {
    if (raw.entries.length !== 1) throw Error();
    const row = raw.entries[0];
    for (const key of ['id', 'host', 'digest', 'author', 'artifact', 'revision', 'objective_id', 'agent_id', 'binding_digest', 'external_action']) {
      if ((row[key] ?? null) !== (target[key] ?? null)) throw Error();
    }
  }
  if (action === 'request' && requestPayload) {
    if (raw.entries.length !== 1) throw Error();
    const row = raw.entries[0];
    if (row.id !== requestPayload.id || row.host !== requestPayload.host || row.artifact !== requestPayload.artifact ||
        row.revision !== requestPayload.revision || row.author !== actor ||
        (row.objective_id ?? null) !== (requestPayload.objective_id ?? null) ||
        (row.agent_id ?? null) !== (requestPayload.agent_id ?? null) ||
        (row.external_action ?? null) !== (requestPayload.external_action ?? null)) throw Error();
  }
  if (action === 'review') {
    if (typeof raw.body !== 'string' || raw.body.length > 32000 || !target) throw Error();
    if ((await sha256Hex(raw.body)) !== target.digest) throw Error();
  } else if (raw.body != null) {
    throw Error();
  }
  return raw;
}

function el<K extends keyof HTMLElementTagNameMap>(parent: HTMLElement, tag: K, text?: string): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  parent.append(node);
  return node;
}

export function workspaceDelivery(
  parent: HTMLElement,
  workspace: string,
  actor: string,
  bridge: (payload: Row) => Promise<any>,
  isCurrent: () => boolean,
  options?: { allowRequest?: boolean },
) {
  let inbox: Row | undefined;
  let savedArtifacts: Row[] = [];
  let selectedKey = '';
  let effect = '';
  let objective = '';
  let agent = 'answer';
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

  async function send(action: string, extra: Row = {}, target?: Row) {
    if (!current() || busy) return;
    const reqEpoch = ++epoch;
    busy = true;
    panel.disabled = true;
    notice.textContent = 'Updating delivery inbox…';
    const command: Row = {
      operation: 'delivery',
      kind: 'artifact',
      action,
      ...extra,
    };
    try {
      const raw = await bridge(command);
      const checked = await validateInbox(raw, workspace, actor, action, target, action === 'request' ? command : undefined);
      if (!inScope() || reqEpoch !== epoch) return;
      inbox = checked;
      notice.textContent = checked.entries.length ? 'Server delivery inbox loaded.' : 'No requests in this delivery inbox.';
      render();
    } catch {
      if (inScope() && reqEpoch === epoch) {
        inbox = undefined;
        notice.textContent = 'Delivery unavailable or outcome unconfirmed. Refresh before taking another action.';
        render();
      }
    } finally {
      if (inScope() && reqEpoch === epoch) {
        busy = false;
        panel.disabled = document.visibilityState !== 'visible';
      }
    }
  }

  async function loadMyArtifacts() {
    if (!current() || busy) return;
    const reqEpoch = ++epoch;
    busy = true;
    panel.disabled = true;
    notice.textContent = 'Loading your private artifacts…';
    try {
      const rows = await bridge({ operation: 'browse', kind: 'artifact', offset: 0 });
      if (!inScope() || reqEpoch !== epoch) return;
      savedArtifacts = Array.isArray(rows)
        ? rows.filter((row: Row) => row && row.workspace_id === workspace && row.actor_id === actor &&
            row.kind === 'artifact' && row.content && typeof row.content.text === 'string')
        : [];
      if (savedArtifacts.length && !savedArtifacts.some((r) => `${r.id}:${r.revision}` === selectedKey)) {
        selectedKey = `${savedArtifacts[0].id}:${savedArtifacts[0].revision}`;
      }
      notice.textContent = savedArtifacts.length ? 'Private artifacts loaded. Select one to request administrator review.' : 'Save an artifact version in this workspace before requesting delivery.';
      render();
    } catch {
      if (inScope() && reqEpoch === epoch) {
        notice.textContent = 'Could not load private artifacts.';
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
    el(panel, 'legend', 'External artifact delivery and reviewed actions');
    el(panel, 'p', 'A different workspace administrator must approve the exact saved JSON version. Only the author can queue external delivery. Revocation remains available until claimed.');
    const refreshBtn = el(panel, 'button', 'Refresh delivery inbox');
    refreshBtn.type = 'button';
    refreshBtn.onclick = () => void send('list');

    if (inbox) {
      if (!inbox.destination) {
        el(panel, 'p', 'No external delivery destination is configured for this workspace.');
      } else if (options?.allowRequest) {
        const reqBox = el(panel, 'section');
        el(reqBox, 'h4', 'Request external review for a saved artifact');
        const loadBtn = el(reqBox, 'button', 'Load my saved artifacts');
        loadBtn.type = 'button';
        loadBtn.onclick = () => void loadMyArtifacts();

        const selected = savedArtifacts.find((r) => `${r.id}:${r.revision}` === selectedKey);
        if (savedArtifacts.length) {
          const artLabel = el(reqBox, 'label', 'Saved artifact version');
          const artSelect = document.createElement('select');
          for (const row of savedArtifacts) {
            artSelect.add(new Option(`${row.title} · v${row.revision} · ${row.content.studio}`, `${row.id}:${row.revision}`));
          }
          artSelect.value = selectedKey;
          artSelect.onchange = () => { selectedKey = artSelect.value; render(); };
          artLabel.append(artSelect);
        }

        if (selected) {
          const path = deliveryPath(effect || undefined);
          el(reqBox, 'p', `Target: https://${inbox.destination}${path} · v${selected.revision} of ${selected.title}`);
          const pre = el(reqBox, 'pre', JSON.stringify(selected.content, null, 2));
          pre.style.whiteSpace = 'pre-wrap';

          const actLabel = el(reqBox, 'label', 'External action');
          const actSelect = document.createElement('select');
          actSelect.add(new Option('Deliver artifact', ''));
          for (const item of inbox.enabled_actions ?? []) {
            actSelect.add(new Option(item === 'create_work_item_v1' ? 'Create work item' : 'Publish review notice', item));
          }
          actSelect.value = effect;
          actSelect.onchange = () => { effect = actSelect.value; render(); };
          actLabel.append(actSelect);

          const objLabel = el(reqBox, 'label', 'Released local objective ID (required for external actions)');
          const objInput = document.createElement('input');
          objInput.maxLength = 36;
          objInput.value = objective;
          objInput.oninput = () => { objective = objInput.value; };
          objLabel.append(objInput);

          const agLabel = el(reqBox, 'label', 'Task ID (answer for final output)');
          const agInput = document.createElement('input');
          agInput.maxLength = 24;
          agInput.value = agent;
          agInput.oninput = () => { agent = agInput.value; };
          agLabel.append(agInput);

          const reqBtn = el(reqBox, 'button', 'Request administrator review');
          reqBtn.type = 'button';
          reqBtn.onclick = () => {
            const cleanObjective = objective.trim().toLowerCase();
            const cleanAgent = agent.trim();
            if (effect && (!Array.isArray(inbox?.enabled_actions) || !inbox.enabled_actions.includes(effect) || !cleanObjective)) {
              notice.textContent = 'Select an enabled external action and enter its released objective UUID.';
              return;
            }
            if (cleanObjective && (!UUID_RE.test(cleanObjective) || !AGENT_RE.test(cleanAgent))) {
              notice.textContent = 'Enter a valid released objective UUID and task identifier.';
              return;
            }
            const destPath = deliveryPath(effect || undefined);
            if (!window.confirm(`Request administrator review of the exact saved JSON for https://${inbox!.destination}${destPath}? External delivery requires separate author consent.`)) return;
            void send('request', {
              id: crypto.randomUUID(),
              host: inbox!.destination,
              artifact: selected.id,
              revision: selected.revision,
              content: selected.content,
              consent: true,
              ...(effect ? { external_action: effect } : {}),
              ...(cleanObjective ? { objective_id: cleanObjective, agent_id: cleanAgent } : {}),
            });
          };
        }
      }

      for (const row of inbox.entries) {
        const card = el(panel, 'article');
        const active = ['pending', 'approved', 'queued'].includes(row.state);
        const mine = row.author === actor;
        const path = deliveryPath(row.external_action);
        el(card, 'h4', `${row.external_action ?? 'Artifact delivery'} · ${row.state}`);
        el(card, 'p', `https://${row.host}${path}`);
        el(card, 'p', `${row.artifact} · v${row.revision} · requested by ${row.author}`);
        if (row.objective_id) el(card, 'p', `Objective ${row.objective_id} · task ${row.agent_id}`);
        if (row.binding_digest) el(card, 'p', `Action binding ${row.binding_digest}`);
        if (row.reviewer) el(card, 'p', `Reviewed by ${row.reviewer}`);
        if (row.receipt_outcome) {
          el(card, 'p', `Authenticated receiver receipt: ${row.receipt_outcome.replace('_', ' ')} · ${row.receipt_observed_at ?? ''}. No replay authorized.`);
          el(card, 'p', `Receipt ${row.receipt_id} · SHA-256 ${row.receipt_digest}`);
        }
        else if (row.state === 'unknown') el(card, 'p', 'Receipt uncertain. Delivery will not be retried.');
        else if (row.state === 'accepted') el(card, 'p', 'The endpoint returned HTTP success. Downstream processing is unconfirmed.');
        const history = [row.created_at && `Created ${row.created_at}`, row.decided_at && `Decided ${row.decided_at}`,
          row.queued_at && `Queued ${row.queued_at}`, row.sent_at && `Sent ${row.sent_at}`, row.closed_at && `Closed ${row.closed_at}`].filter(Boolean);
        if (history.length) el(card, 'p', history.join(' · '));
        if (active) el(card, 'p', `Expires ${row.expires_at}`);

        const decide = (actionName: 'approve' | 'reject' | 'queue' | 'revoke') => {
          const promptText = actionName === 'queue'
            ? `Execute ${row.external_action ?? 'artifact delivery'} with the reviewed JSON at https://${row.host}${path}? This can be irreversible.`
            : `${actionName} this delivery request for https://${row.host}${path}?`;
          if (!window.confirm(promptText)) return;
          void send(actionName, {
            id: row.id,
            host: row.host,
            digest: row.digest,
            ...(row.binding_digest ? { binding_digest: row.binding_digest } : {}),
            ...(row.external_action ? { external_action: row.external_action } : {}),
            consent: true,
          }, row);
        };

        if (active && typeof inbox.body !== 'string') {
          const revBtn = el(card, 'button', 'Inspect payload');
          revBtn.type = 'button';
          revBtn.onclick = () => void send('review', { id: row.id }, row);
        }
        if (active && typeof inbox.body === 'string') {
          el(card, 'p', `Exact JSON for https://${row.host}${path}`);
          const pre = el(card, 'pre', inbox.body);
          pre.style.whiteSpace = 'pre-wrap';
          el(card, 'p', `SHA-256 ${row.digest}`);
          if (inbox.admin && !mine && row.state === 'pending') {
            const approveBtn = el(card, 'button', 'Approve exact payload');
            approveBtn.type = 'button';
            approveBtn.onclick = () => decide('approve');
          }
          if (mine && row.state === 'approved' && row.reviewer && row.reviewer !== actor) {
            const queueBtn = el(card, 'button', 'Authorize external delivery');
            queueBtn.type = 'button';
            queueBtn.onclick = () => decide('queue');
          }
        }
        if (inbox.admin && !mine && row.state === 'pending') {
          const rejectBtn = el(card, 'button', 'Reject');
          rejectBtn.type = 'button';
          rejectBtn.onclick = () => decide('reject');
        }
        if (active) {
          const revokeBtn = el(card, 'button', 'Revoke');
          revokeBtn.type = 'button';
          revokeBtn.onclick = () => decide('revoke');
        }
      }
    }
    panel.disabled = busy || document.visibilityState !== 'visible';
  }

  function visibility() {
    if (!inScope()) return;
    if (document.visibilityState !== 'visible') {
      ++epoch;
      inbox = undefined;
      render();
      notice.textContent = 'Delivery payloads were cleared while the window was inactive. Refresh current state when ready.';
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
    inbox = undefined;
    savedArtifacts = [];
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
