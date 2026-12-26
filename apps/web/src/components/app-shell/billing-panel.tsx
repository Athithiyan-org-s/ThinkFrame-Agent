'use client';

import { useEffect, useRef, useState } from 'react';
import { billingCommand, confirmedBilling, invoiceBytes, type BillingCommand, type BillingInvoice, type BillingOffer, type BillingReport } from '@/lib/billing';
import EntitlementsPanel from './entitlements-panel';

function minor(value: string) {
  const negative = value.startsWith('-'), digits = (negative ? value.slice(1) : value).padStart(3, '0');
  return (negative ? '-' : '') + digits.slice(0, -2) + '.' + digits.slice(-2);
}
function InvoiceView({ invoice }: { invoice: BillingInvoice }) {
  return <section aria-label={'Invoice ' + invoice.id}>
    <h4>{invoice.snapshot.month} · {invoice.state}</h4>
    <p>{invoice.id} · {minor(invoice.totals.total_minor)} {invoice.snapshot.currency} internal allocation · Amount due 0</p>
    <dl>
      <dt>Base allocation</dt><dd>{minor(invoice.totals.base_subtotal_minor)}</dd>
      <dt>Active adjustments</dt><dd>{minor(invoice.totals.adjustment_minor)}</dd>
      <dt>{invoice.snapshot.tax_label}</dt><dd>{minor(invoice.totals.tax_minor)} · {invoice.snapshot.tax_bps} basis points</dd>
      <dt>Precision</dt><dd>Two decimal places; half-up rounding to the minor unit</dd>
      <dt>Review digest</dt><dd style={{ overflowWrap: 'anywhere' }}>{invoice.review_digest}</dd>
    </dl>
    {invoice.snapshot.tax_information && <p>Owner-supplied tax information: {Object.values(invoice.snapshot.tax_information).filter(Boolean).join(' · ')}</p>}
    <h5>Adjustment history</h5>
    {invoice.adjustments.length === 0 && <p>No adjustments.</p>}
    <ul>{invoice.adjustments.map((item) => <li key={item.id}>
      {minor(item.amount_minor)} {invoice.snapshot.currency} · {item.tax_treatment.replaceAll('_', ' ')} · {item.reason}
      <br />{item.created_at} · Revision {item.revision} · {item.id}
      {item.reversal && <p>Reversed at revision {item.reversal.revision}: {item.reversal.reason} · {item.reversal.created_at}</p>}
    </li>)}</ul>
    <details><summary>Invoice audit and immutable terms</summary>
      <p>{invoice.history_complete ? 'Complete retained invoice history' : 'Some historical invoice events are unavailable'}</p>
      <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(invoice, null, 2)}</pre>
    </details>
  </section>;
}
export default function BillingPanel({ workspace }: { workspace: string }) {
  const [ledger, setLedger] = useState<BillingReport>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [selected, setSelected] = useState<BillingOffer>();
  const [download, setDownload] = useState<{ url: string; name: string }>();
  const generation = useRef(0), abort = useRef<AbortController | undefined>(undefined), working = useRef(false);
  const currentWorkspace = useRef(workspace), downloadURL = useRef<string | undefined>(undefined);
  currentWorkspace.current = workspace;
  useEffect(() => {
    generation.current += 1;
    abort.current?.abort(); working.current = false;
    setLedger(undefined); setSelected(undefined); setBusy(false); setNotice(''); setDownload(undefined);
    if (downloadURL.current) URL.revokeObjectURL(downloadURL.current);
    downloadURL.current = undefined;
    return () => { generation.current += 1; abort.current?.abort(); if (downloadURL.current) URL.revokeObjectURL(downloadURL.current); };
  }, [workspace]);

  async function load(fields: Omit<BillingCommand, 'workspace_id'> = {}) {
    if (working.current) return;
    const scope = workspace, sequence = ++generation.current, controller = new AbortController();
    working.current = true; abort.current = controller; setBusy(true); setNotice(''); setSelected(undefined);
    if (downloadURL.current) URL.revokeObjectURL(downloadURL.current);
    downloadURL.current = undefined; setDownload(undefined);
    const current = () => currentWorkspace.current === scope && sequence === generation.current;
    try {
      const command = billingCommand.parse({ workspace_id: scope, ...fields });
      const response = await fetch('/api/ai/billing', {
        method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', ...(ledger ? { 'X-ThinkFrame-Actor': ledger.actor_id } : {}) },
        body: JSON.stringify(command),
      });
      if (!response.ok) throw Error();
      const raw = (await response.json()).data;
      const data = await confirmedBilling(raw, scope, ledger?.actor_id ?? raw.actor_id, command);
      if (!current()) return;
      setLedger(data);
      if (data.export) {
        const url = URL.createObjectURL(new Blob([invoiceBytes(data.export)], { type: data.export.mime }));
        downloadURL.current = url; setDownload({ url, name: data.export.filename });
      }
      setNotice(command.change
        ? 'The server confirmed decision ' + data.command_receipt!.id + ' at revision ' + data.command_receipt!.revision + '.'
        : command.export ? 'Private invoice export verified. Use the download link to save it.'
        : 'Current internal billing loaded.');
    } catch {
      if (current()) {
        setLedger(undefined);
        setNotice(fields.change ? 'Decision ' + fields.change.id + ' is unconfirmed. Refresh the ledger and inspect its history before submitting another decision.'
          : 'Billing could not be read. Refresh to obtain a current review.');
      }
    } finally {
      if (current()) { working.current = false; setBusy(false); }
    }
  }
  async function submit(form: FormData) {
    if (!ledger || !selected || form.get('consent') !== 'yes') return;
    const extra: Record<string, unknown> = {};
    if (selected.change.action === 'subscribe') {
      extra.tax_label = form.get('tax_label');
      extra.tax_bps = Number(form.get('tax_bps'));
      extra.rate_minor = Number(form.get('rate_minor'));
      const info = Object.fromEntries(['jurisdiction', 'reference', 'note'].map((name) => [name, form.get(name)]).filter(([, value]) => value !== ''));
      if (Object.keys(info).length) extra.tax_information = info;
    }
    if (selected.change.action === 'adjust') {
      extra.amount_minor = form.get('amount_minor'); extra.tax_treatment = form.get('tax_treatment');
    }
    if (['adjust', 'reverse_adjustment'].includes(selected.change.action)) extra.reason = form.get('reason');
    try {
      const command = billingCommand.parse({ workspace_id: workspace, change: {
        ...selected.change, ...extra, id: crypto.randomUUID(), revision: ledger.revision, consent: true,
      } });
      await load({ change: command.change });
    } catch { setNotice('Complete the exact required fields before confirming this decision.'); }
  }
  const selectedInvoice = ledger?.selected_invoice;
  return <details>
    <summary>Internal plans and invoices</summary>
    <EntitlementsPanel key={workspace} workspace={workspace} />
    <p>Internal allocations use workspace-supplied terms. No payment is due. Create a seat estimate against a closed, verified usage statement before selecting terms.</p>
    <button type="button" disabled={busy} onClick={() => void load()}>Refresh billing</button>
    <p role="status" aria-live="polite">{notice}</p>
    {ledger && <>
      <p>Revision {ledger.revision} · {ledger.members} active members · Invoicing {ledger.entitled ? 'enabled' : 'inactive'} · {ledger.can_edit ? 'Owner decisions available' : 'Read only'}</p>
      {ledger.current_plan && <p>{ledger.current_plan.name} · {ledger.current_plan.seats} seats · {ledger.current_plan.rate_minor} {ledger.current_plan.currency} minor units per million verified tokens · {ledger.current_plan.tax_label} {ledger.current_plan.tax_bps} basis points</p>}
      {!ledger.reporting && <p>Monthly reporting must be enabled before a plan can be selected.</p>}
      <h3>Invoices</h3><p>Showing {ledger.invoices.length} of {ledger.invoice_count} retained invoices.</p>
      <form onSubmit={(event) => { event.preventDefault(); void load({ invoice_id: String(new FormData(event.currentTarget).get('invoice_id')) }); }}>
        <label>Read an older invoice by its ID<input name="invoice_id" required maxLength={36} pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}" /></label>
        <button disabled={busy}>Read exact invoice</button>
      </form>
      {ledger.invoices.map((row) => <details key={row.id}>
        <summary>{row.snapshot.month} · {row.state} · {minor(row.totals.total_minor)} {row.snapshot.currency}</summary>
        <InvoiceView invoice={row} />
        <button type="button" disabled={busy} onClick={() => void load({ invoice_id: row.id })}>Select this invoice and its available decisions</button>
        <button type="button" disabled={busy} onClick={() => void load({ invoice_id: row.id, export: 'json' })}>Prepare private JSON export</button>
      </details>)}
      {ledger.next_invoice_id && <button type="button" disabled={busy} onClick={() => void load({ before_invoice_id: ledger.next_invoice_id! })}>Older invoices</button>}
      {selectedInvoice && <details open><summary>Selected invoice · {selectedInvoice.id}</summary><InvoiceView invoice={selectedInvoice} />
        <button type="button" disabled={busy} onClick={() => void load({ invoice_id: selectedInvoice.id, export: 'json' })}>Prepare private JSON export</button>
      </details>}
      {download && <p><a href={download.url} download={download.name}>{download.name}</a></p>}
      <details><summary>Administrative history</summary>
        <p>Showing {ledger.history.length} of {ledger.history_count} events. {ledger.history_complete ? 'Complete retained history.' : 'One page of retained history; each selected invoice also includes its own audit.'}</p>
        <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(ledger.history, null, 2)}</pre>
        {ledger.next_history_revision !== null && <button type="button" disabled={busy} onClick={() => void load({ before_history_revision: ledger.next_history_revision! })}>Older administrative events</button>}
      </details>
      {ledger.can_edit && ledger.actions.length > 0 && <label>Review action
        <select disabled={busy} value={selected ? ledger.actions.indexOf(selected) : ''} onChange={(event) => setSelected(event.target.value === '' ? undefined : ledger.actions[Number(event.target.value)])}>
          <option value="">Choose an action</option>{ledger.actions.map((entry, index) => <option value={index} key={index}>{entry.label}</option>)}
        </select>
      </label>}
      {selected && <form key={JSON.stringify(selected.change)} onSubmit={(event) => { event.preventDefault(); void submit(new FormData(event.currentTarget)); }}>
        <p>Reviewing workspace revision {ledger.revision}: {selected.label}</p>
        {'expected_digest' in selected.change && <p style={{ overflowWrap: 'anywhere' }}>Exact invoice digest: {selected.change.expected_digest}</p>}
        {selected.change.action === 'subscribe' && <>
          <label>Internal tax label<input name="tax_label" required maxLength={80} /></label>
          <label>Tax basis points<input name="tax_bps" type="number" required step={1} min={0} max={10000} /></label>
          <label>Minor units per million verified tokens<input name="rate_minor" type="number" required step={1} min={0} max={100000000} /></label>
          <label>Owner-supplied jurisdiction, optional<input name="jurisdiction" maxLength={80} /></label>
          <label>Owner-supplied tax reference, optional<input name="reference" maxLength={80} /></label>
          <label>Owner-supplied tax note, optional<input name="note" maxLength={240} /></label>
        </>}
        {selected.change.action === 'adjust' && <>
          <label>Signed adjustment in integer minor units<input name="amount_minor" required inputMode="text" pattern="-?[1-9][0-9]{0,13}" maxLength={15} /></label>
          <p>For these currencies, 100 minor units equals 1.00. Enter a negative value for a reduction. Maximum absolute value: {ledger.max_adjustment_minor} minor units.</p>
          <label>Tax treatment<select name="tax_treatment" required defaultValue=""><option value="" disabled>Choose treatment</option><option value="taxable">Taxable adjustment</option><option value="non_taxable">Non-taxable adjustment</option></select></label>
        </>}
        {['adjust', 'reverse_adjustment'].includes(selected.change.action) && <label>Reason<input name="reason" required maxLength={240} /></label>}
        <label><input type="checkbox" name="consent" value="yes" required />I confirm this exact internal decision and the entered terms.</label>
        <button disabled={busy}>Record internal decision</button>
      </form>}
    </>}
  </details>;
}
