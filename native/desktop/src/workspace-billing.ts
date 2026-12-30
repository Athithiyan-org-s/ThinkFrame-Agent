type RecordValue = Record<string, any>;
type Request = (body: RecordValue) => Promise<RecordValue>;
const digest = /^[0-9a-f]{64}$/;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

function text(parent: HTMLElement, value: string, tag = "p") {
  const item = document.createElement(tag); item.textContent = value; parent.append(item); return item;
}
function detail(parent: HTMLElement, label: string, value: unknown) {
  const panel = document.createElement("details"); parent.append(panel);
  text(panel, label, "summary"); text(panel, JSON.stringify(value, null, 2), "pre");
}
function field(parent: HTMLElement, label: string, maximum = 240) {
  const entry = document.createElement("input"); entry.maxLength = maximum; entry.autocomplete = "off";
  text(parent, label, "label").append(entry); return entry;
}
function rows(value: unknown, limit: number): RecordValue[] {
  if (!Array.isArray(value) || value.length > limit || value.some(row => !row || typeof row !== "object" || Array.isArray(row))) throw Error();
  return value;
}
function invoice(value: RecordValue, workspace: string) {
  if (value.workspace_id !== workspace || !uuid.test(value.id) || !digest.test(value.review_digest) ||
      !["draft", "issued", "void"].includes(value.state) || value.currency_precision !== 2 ||
      value.rounding !== "half_up_minor_unit" || value.snapshot.kind !== "internal_invoice" ||
      value.snapshot.amount_due_minor !== 0 || value.totals.amount_due_minor !== "0" ||
      !["USD", "EUR", "GBP", "INR"].includes(value.snapshot.currency)) throw Error();
  rows(value.adjustments, 32); rows(value.history, 67);
}
function validate(value: RecordValue, workspace: string, actor: string, change?: RecordValue) {
  if (value.workspace_id !== workspace || value.actor_id !== actor || value.payments_enabled !== false ||
      !Number.isSafeInteger(value.revision) || value.revision < 0 || value.invoice_limit !== 10 ||
      value.history_limit !== 50 || value.adjustment_limit !== 32 || value.max_adjustment_minor !== "10000000000000" ||
      value.rounding !== "half_up_minor_unit" || ["USD", "EUR", "GBP", "INR"].some(key => value.currency_precision?.[key] !== 2)) throw Error();
  const invoices = rows(value.invoices, 10); invoices.forEach(row => invoice(row, workspace));
  const history = rows(value.history, 50); rows(value.plans, 500); rows(value.periods, 120); rows(value.actions, 1024);
  if (value.selected_invoice !== null) invoice(value.selected_invoice, workspace);
  if (value.next_invoice_id !== null && (invoices.length !== 10 || invoices[9].id !== value.next_invoice_id)) throw Error();
  if (value.next_history_revision !== null && (history.length !== 50 || history[49].revision !== value.next_history_revision)) throw Error();
  if (change) {
    const receipt = value.command_receipt;
    const target = change.action === "draft" ? change.id : change.invoice_id ?? null;
    if (!receipt || receipt.id !== change.id || receipt.actor !== actor || receipt.action !== change.action ||
        receipt.revision <= change.revision || receipt.revision > value.revision || receipt.invoice_id !== target ||
        receipt.reviewed_digest !== (change.expected_digest ?? null) || !digest.test(receipt.request_digest) ||
        typeof receipt.reused !== "boolean") throw Error();
  } else if (value.command_receipt !== null) throw Error();
}

/** Local Tauri surface only; every operation uses the Rust-owned billing bridge. */
export async function workspaceBilling(host: HTMLElement, workspace: string, actor: string,
  request: Request, current: () => boolean) {
  let report: RecordValue | undefined;
  let busy = false;
  let prepared: { name: string; blob: Blob } | undefined;
  let pending: RecordValue | undefined;
  const controls = document.createElement("fieldset"); host.append(controls);
  const notice = text(host, "Reading current internal records…"); notice.setAttribute("role", "status");
  function button(parent: HTMLElement, label: string, action: () => Promise<void> | void) {
    const item = document.createElement("button"); item.type = "button"; item.textContent = label;
    item.onclick = () => { if (current() && !busy) void action(); }; parent.append(item); return item;
  }
  async function send(body: RecordValue = {}) {
    if (busy || !current()) return;
    busy = true; controls.disabled = true; pending = undefined; prepared = undefined;
    notice.textContent = "Reading the authoritative billing ledger…";
    try {
      const value = await request(body); if (!current()) return;
      validate(value, workspace, actor, body.change);
      if (body.invoice_id && value.selected_invoice?.id !== body.invoice_id) throw Error();
      if (body.before_history_revision && value.history.some((row: RecordValue) => row.revision >= body.before_history_revision)) throw Error();
      if (body.export === "json") {
        const artifact = value.export, selected = value.selected_invoice;
        if (!artifact || !selected || artifact.workspace_id !== workspace || artifact.invoice_id !== selected.id ||
            artifact.review_digest !== selected.review_digest || artifact.mime !== "application/json" ||
            artifact.filename !== "thinkframe-internal-invoice-" + selected.id + ".json" ||
            typeof artifact.data !== "string" || artifact.data.length > 174764) throw Error();
        const bytes = Uint8Array.from(atob(artifact.data), character => character.charCodeAt(0));
        const hash = Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))).map(value => value.toString(16).padStart(2, "0")).join("");
        if (!current()) return;
        if (bytes.byteLength < 1 || bytes.byteLength > 131072 || bytes.byteLength !== artifact.bytes || hash !== artifact.sha256) throw Error();
        const record = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
        if (record.schema !== "thinkframe.internal-invoice-export.v1" || record.payments_enabled !== false ||
            record.amount_due_minor !== "0" || record.invoice.workspace_id !== workspace ||
            record.invoice.id !== selected.id || record.invoice.review_digest !== selected.review_digest) throw Error();
        prepared = { name: artifact.filename, blob: new Blob([bytes], { type: "application/json" }) };
      } else if (value.export !== null) throw Error();
      report = value; render();
      notice.textContent = body.change ? "The exact internal decision is confirmed. Current invoice state and history are refreshed."
        : prepared ? "Private invoice export integrity verified." : "Current internal records loaded.";
    } catch {
      if (current()) {
        report = undefined; prepared = undefined; pending = undefined; render();
        notice.textContent = "Record or decision unconfirmed. Read current history before preparing another change. No retry was sent.";
      }
    } finally { if (current()) { busy = false; controls.disabled = false; } }
  }
  function render() {
    controls.replaceChildren();
    text(controls, "Internal allocation records. No payment is due. Prices, rates and tax information come from the workspace owner.");
    button(controls, "Refresh latest invoices", () => send());
    const lookup = field(controls, "Read a retained invoice by its ID", 36);
    button(controls, "Read invoice", async () => {
      if (!uuid.test(lookup.value)) { notice.textContent = "Enter the complete invoice ID."; return; }
      await send({ invoice_id: lookup.value });
    });
    if (!report) return;
    const view = report;
    text(controls, "Shared revision " + view.revision + " · " + view.members + " active members · " + view.invoice_count + " retained invoices");
    text(controls, view.entitled ? "Internal invoicing enabled." : "Internal invoicing inactive.");
    detail(controls, "Current owner-supplied tax and allocation terms", view.current_plan);
    for (const row of view.invoices) {
      const panel = document.createElement("article"); controls.append(panel);
      text(panel, row.snapshot.month + " · " + row.state + " · " + row.totals.total_minor + " " + row.snapshot.currency + " minor units", "h4");
      text(panel, "Invoice " + row.id + " · Two decimal places; integer half-up rounding.");
      button(panel, "Review invoice and adjustment history", () => send({ invoice_id: row.id }));
    }
    if (view.next_invoice_id) button(controls, "Read older invoice page", () => send({ before_invoice_id: view.next_invoice_id }));
    if (view.selected_invoice) {
      const selected = view.selected_invoice;
      detail(controls, "Selected immutable invoice, effective totals and audit history", selected);
      if (!selected.history_complete) text(controls, "This legacy invoice predates exact lifecycle review receipts. The retained history is shown without reconstructing missing evidence.");
      button(controls, "Prepare private JSON export", () => send({ invoice_id: selected.id, export: "json" }));
    }
    if (prepared) {
      const artifact = prepared;
      button(controls, "Save verified " + artifact.name, () => {
        const url = URL.createObjectURL(artifact.blob), link = document.createElement("a");
        link.href = url; link.download = artifact.name; controls.append(link); link.click(); link.remove();
        setTimeout(() => URL.revokeObjectURL(url), 30000);
      });
    }
    detail(controls, "Shared billing and entitlement history page", view.history);
    text(controls, view.history_complete ? "All shared ledger events are displayed." : "Showing " + view.history.length + " of " + view.history_count + " shared ledger events. Select an invoice for its own retained history.");
    if (view.next_history_revision !== null) button(controls, "Read older administrative events", () => send({ before_history_revision: view.next_history_revision }));
    if (!view.can_edit) { text(controls, "Read only. Owner authorization and both write gates are required for changes."); return; }
    const menu = document.createElement("select"); menu.add(new Option("Choose an internal decision", ""));
    view.actions.forEach((offer: RecordValue, index: number) => menu.add(new Option(offer.label, String(index))));
    text(controls, "Owner decision", "label").append(menu);
    const editor = document.createElement("section"); controls.append(editor);
    menu.onchange = () => {
      pending = undefined; editor.replaceChildren();
      if (!menu.value || !current() || busy) return;
      const offer = view.actions[Number(menu.value)]; if (!offer) return;
      text(editor, offer.label, "h4");
      const fields: Record<string, HTMLInputElement> = {};
      let treatment: HTMLSelectElement | undefined;
      if (offer.change.action === "subscribe") {
        for (const [key, label, maximum] of [["tax_label", "Owner tax label", 80], ["tax_bps", "Tax basis points", 5],
          ["rate_minor", "Minor units per million verified tokens", 9], ["jurisdiction", "Owner-supplied jurisdiction (optional)", 80],
          ["reference", "Owner-supplied tax reference (optional)", 80], ["note", "Owner tax note (optional)", 240]] as const) fields[key] = field(editor, label, maximum);
      }
      if (offer.change.action === "adjust") {
        fields.amount_minor = field(editor, "Signed adjustment in integer minor units", 15);
        treatment = document.createElement("select"); treatment.add(new Option("Taxable", "taxable")); treatment.add(new Option("Non-taxable", "non_taxable"));
        text(editor, "Owner-selected tax treatment", "label").append(treatment);
      }
      if (["adjust", "reverse_adjustment"].includes(offer.change.action)) fields.reason = field(editor, "Reason retained in immutable adjustment history", 240);
      const review = document.createElement("section"); editor.append(review);
      const clear = () => { pending = undefined; review.replaceChildren(); };
      Object.values(fields).forEach(entry => entry.addEventListener("input", clear)); treatment?.addEventListener("change", clear);
      button(editor, "Prepare exact owner review", () => {
        clear();
        try {
          const change: RecordValue = { ...offer.change, id: crypto.randomUUID(), revision: view.revision, consent: true };
          for (const key of ["tax_label", "amount_minor", "reason"]) if (fields[key]) change[key] = fields[key].value.trim();
          for (const key of ["tax_bps", "rate_minor"]) if (fields[key]) {
            if (!/^(0|[1-9][0-9]*)$/.test(fields[key].value)) throw Error(); change[key] = Number(fields[key].value);
          }
          const information = Object.fromEntries(["jurisdiction", "reference", "note"].filter(key => fields[key]?.value.trim()).map(key => [key, fields[key].value.trim()]));
          if (Object.keys(information).length) change.tax_information = information;
          if (treatment) change.tax_treatment = treatment.value;
          pending = structuredClone(change);
          text(review, "Actor " + actor + " · Workspace " + workspace + " · Shared revision " + view.revision);
          detail(review, "Exact command to be recorded", change);
          const consent = document.createElement("input"); consent.type = "checkbox";
          text(review, "Confirm this exact internal decision", "label").prepend(consent);
          button(review, "Record reviewed decision", async () => {
            if (!consent.checked || !pending || pending.id !== change.id) return;
            await send({ change: structuredClone(pending) });
          });
        } catch { notice.textContent = "Enter exact integer amounts and the requested owner terms before review."; }
      });
    };
  }
  await send();
}
