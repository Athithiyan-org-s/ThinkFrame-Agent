import { hasNoAsciiControls } from './text-controls';
import { z } from 'zod';

const id = z.string().uuid();
const digest = z.string().regex(/^[a-f0-9]{64}$/);
const timestamp = z.string().datetime({ offset: true });
const revision = z.number().int().min(0).max(2147483647);
const count = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER);
const amount = z.string().regex(/^(0|[1-9][0-9]{0,27})$/);
const signed = z.string().regex(/^(0|-?[1-9][0-9]{0,27})$/);
const text = (maximum: number) => z.string().min(1).max(maximum).refine(hasNoAsciiControls);
const currency = z.enum(['USD', 'EUR', 'GBP', 'INR']);
const taxInformation = z.object({
  jurisdiction: text(80).nullable().optional(), reference: text(80).nullable().optional(), note: text(240).nullable().optional(),
}).strict();
const mutation = { id, revision: revision.max(2147483646), consent: z.literal(true) };
const invoiceMutation = { ...mutation, invoice_id: id, expected_digest: digest };
export const billingChange = z.discriminatedUnion('action', [
  z.object({ ...mutation, action: z.literal('subscribe'), quote_id: id, tax_label: text(80),
    tax_bps: z.number().int().min(0).max(10000), rate_minor: z.number().int().min(0).max(100000000),
    tax_information: taxInformation.nullable().optional() }).strict(),
  z.object({ ...mutation, action: z.literal('cancel') }).strict(),
  z.object({ ...mutation, action: z.literal('draft'), document_id: id }).strict(),
  z.object({ ...invoiceMutation, action: z.literal('issue') }).strict(),
  z.object({ ...invoiceMutation, action: z.literal('void') }).strict(),
  z.object({ ...invoiceMutation, action: z.literal('adjust'), amount_minor: z.string().regex(/^-?[1-9][0-9]{0,13}$/),
    tax_treatment: z.enum(['taxable', 'non_taxable']), reason: text(240) }).strict(),
  z.object({ ...invoiceMutation, action: z.literal('reverse_adjustment'), adjustment_id: id, reason: text(240) }).strict(),
]);
export const billingCommand = z.object({
  workspace_id: id, change: billingChange.optional(), invoice_id: id.optional(), before_invoice_id: id.optional(),
  before_history_revision: revision.min(1).optional(), export: z.literal('json').optional(),
}).strict().refine((value) => [value.change, value.invoice_id, value.before_invoice_id, value.before_history_revision]
  .filter((item) => item !== undefined).length <= 1 && (!value.export || Boolean(value.invoice_id)));
export type BillingCommand = z.infer<typeof billingCommand>;
const fixedInvoice = { invoice_id: id, expected_digest: digest };
const offeredChange = z.discriminatedUnion('action', [
  z.object({ action: z.literal('subscribe'), quote_id: id }).strict(),
  z.object({ action: z.literal('cancel') }).strict(),
  z.object({ action: z.literal('draft'), document_id: id }).strict(),
  z.object({ action: z.literal('issue'), ...fixedInvoice }).strict(),
  z.object({ action: z.literal('void'), ...fixedInvoice }).strict(),
  z.object({ action: z.literal('adjust'), ...fixedInvoice }).strict(),
  z.object({ action: z.literal('reverse_adjustment'), ...fixedInvoice, adjustment_id: id }).strict(),
]);
const offer = z.object({ label: text(512), change: offeredChange }).strict();
export type BillingOffer = z.infer<typeof offer>;
const statement = z.object({
  month: z.string().regex(/^[0-9]{4}-(0[1-9]|1[0-2])$/), receipts: count.min(1),
  input_tokens: amount, output_tokens: amount, total_tokens: amount, cost_status: z.literal('zero_verified'),
}).strict();
const terms = z.object({
  kind: z.literal('internal_invoice'), month: statement.shape.month, statement, plan: text(80), currency,
  seats: z.number().int().min(1).max(100000), unit_minor: z.number().int().min(0).max(100000000),
  seat_minor: amount, rate_minor: z.number().int().min(0).max(100000000), usage_minor: amount,
  tax_label: text(80), tax_bps: z.number().int().min(0).max(10000), tax_minor: amount, total_minor: amount,
  amount_due_minor: z.literal(0), currency_precision: z.literal(2).nullable().optional(),
  rounding: z.literal('half_up_minor_unit').nullable().optional(), tax_information: taxInformation.nullable().optional(),
}).strict();
const reversal = z.object({ id, revision: revision.min(1), actor: id.nullable(), reason: text(240), created_at: timestamp }).strict();
const adjustment = z.object({
  id, revision: revision.min(1), actor: id.nullable(), amount_minor: signed, tax_treatment: z.enum(['taxable', 'non_taxable']),
  reason: text(240), created_at: timestamp, reversal: reversal.nullable(),
}).strict();
const invoiceEvent = z.object({
  id, revision: revision.min(1), actor: id.nullable(), action: z.enum(['draft', 'adjust', 'reverse_adjustment', 'issue', 'void']),
  created_at: timestamp, reviewed_digest: digest.nullable(),
}).strict();
const totals = z.object({
  seat_minor: amount, usage_minor: amount, base_subtotal_minor: amount, taxable_adjustment_minor: signed,
  non_taxable_adjustment_minor: signed, adjustment_minor: signed, subtotal_minor: amount, taxable_minor: amount,
  tax_minor: amount, total_minor: amount, amount_due_minor: z.literal('0'),
}).strict();
export const billingInvoice = z.object({
  id, workspace_id: id, plan_revision: revision.min(1), document_id: id, snapshot: terms,
  state: z.enum(['draft', 'issued', 'void']), created_at: timestamp, issued_at: timestamp.nullable(), voided_at: timestamp.nullable(),
  issued_review_digest: digest.nullable(), voided_review_digest: digest.nullable(), currency_precision: z.literal(2),
  rounding: z.literal('half_up_minor_unit'), adjustment_revision: revision, adjustment_limit: z.literal(32),
  adjustments: z.array(adjustment).max(32), totals, history: z.array(invoiceEvent).min(1).max(67),
  history_complete: z.boolean(), review_digest: digest,
}).strict();
export type BillingInvoice = z.infer<typeof billingInvoice>;
const artifact = z.object({
  workspace_id: id, invoice_id: id, review_digest: digest, filename: text(100), mime: z.literal('application/json'),
  bytes: z.number().int().min(1).max(131072), sha256: digest, data: z.string().max(174764),
}).strict();
const currentPlan = z.object({
  revision: revision.min(1), quote_id: id, name: text(80), seats: z.number().int().min(1).max(100000),
  unit_minor: z.number().int().min(0).max(100000000), currency, currency_precision: z.literal(2), tax_label: text(80),
  tax_bps: z.number().int().min(0).max(10000), tax_information: taxInformation.nullable(),
  rate_minor: z.number().int().min(0).max(100000000), withdrawn: z.boolean(),
}).strict();
const plan = currentPlan.pick({ name: true, seats: true, currency: true, currency_precision: true, unit_minor: true }).extend({ id }).strict();
const event = z.object({
  id, revision: revision.min(1), actor: id.nullable(),
  action: z.enum(['subscribe', 'cancel', 'draft', 'issue', 'void', 'adjust', 'reverse_adjustment',
    'define_entitlements', 'withdraw_entitlements', 'subscribe_entitlements', 'suspend_entitlements',
    'cancel_entitlements', 'restore_entitlements', 'renew_entitlements', 'expire_entitlements', 'configure_entitlement_renewal']),
  created_at: timestamp, details: z.record(z.string(), z.unknown()),
}).strict();
const receipt = z.object({
  id, revision: revision.min(1), action: z.enum(['subscribe', 'cancel', 'draft', 'issue', 'void', 'adjust', 'reverse_adjustment']),
  actor: id, created_at: timestamp, invoice_id: id.nullable(), reviewed_digest: digest.nullable(), request_digest: digest, reused: z.boolean(),
}).strict();
export const billingReport = z.object({
  workspace_id: id, actor_id: id, revision, members: count, can_edit: z.boolean(), reporting: z.boolean(), entitled: z.boolean(),
  payments_enabled: z.literal(false), currency_precision: z.object({ USD: z.literal(2), EUR: z.literal(2), GBP: z.literal(2), INR: z.literal(2) }).strict(),
  rounding: z.literal('half_up_minor_unit'), adjustment_limit: z.literal(32), max_adjustment_minor: z.literal('10000000000000'),
  invoice_limit: z.literal(10), next_invoice_id: id.nullable(), next_history_revision: revision.min(1).nullable(), history_limit: z.literal(50), invoice_count: count,
  history_count: count, history_complete: z.boolean(), current_plan: currentPlan.nullable(), plans: z.array(plan).max(500),
  periods: z.array(z.object({ id, month: statement.shape.month, tokens: amount }).strict()).max(120),
  invoices: z.array(billingInvoice).max(10), history: z.array(event).max(50), selected_invoice: billingInvoice.nullable(),
  command_receipt: receipt.nullable(), actions: z.array(offer).max(1024), export: artifact.nullable(),
}).strict();
export type BillingReport = z.infer<typeof billingReport>;

function canonical(value: unknown): string {
  if (value === null || typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean') return JSON.stringify(value);
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']';
  if (typeof value !== 'object') throw Error('Invalid billing contract');
  return '{' + Object.entries(value).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
    .map(([key, item]) => JSON.stringify(key) + ':' + canonical(item)).join(',') + '}';
}
async function hash(bytes: Uint8Array<ArrayBuffer>) {
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (value) => value.toString(16).padStart(2, '0')).join('');
}
function bytes(value: unknown) { return new TextEncoder().encode(canonical(value)); }
export function invoiceBytes(file: z.infer<typeof artifact>) {
  if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(file.data)) throw Error('Invalid invoice export');
  return Uint8Array.from(atob(file.data), (value) => value.charCodeAt(0));
}

export async function confirmedBilling(raw: unknown, workspace: string, actor: string, command: BillingCommand): Promise<BillingReport> {
  const data = billingReport.parse(raw);
  if (data.workspace_id !== workspace || data.actor_id !== actor || command.workspace_id !== workspace ||
    new Set(data.invoices.map((row) => row.id)).size !== data.invoices.length ||
    new Set(data.history.map((row) => row.id)).size !== data.history.length ||
    data.invoice_count < data.invoices.length || data.history_count < data.history.length ||
    data.history_complete !== (data.history.length === data.history_count) ||
    data.next_invoice_id !== null && (data.invoices.length !== 10 || data.invoices[9].id !== data.next_invoice_id) ||
    data.next_history_revision !== null && (data.history.length !== 50 || data.history[49].revision !== data.next_history_revision) ||
    command.before_history_revision !== undefined && data.history.some((row) => row.revision >= command.before_history_revision!) ||
    data.history.some((row, index) => row.revision > data.revision || index > 0 && row.revision >= data.history[index - 1].revision))
    throw Error('Billing scope or history changed');
  const invoices = [...data.invoices, ...(data.selected_invoice ? [data.selected_invoice] : [])];
  for (const row of invoices) {
    const { review_digest, history, history_complete, ...invoice } = row;
    if (row.workspace_id !== workspace ||
      new Set(history.map((entry) => entry.id)).size !== history.length ||
      new Set(row.adjustments.map((entry) => entry.id)).size !== row.adjustments.length ||
      await hash(bytes({ schema: 'thinkframe.internal-invoice-review.v1', invoice })) !== review_digest)
      throw Error('Exact invoice review changed');
  }
  for (const entry of data.actions) {
    const operation = entry.change;
    if ('invoice_id' in operation) {
      const row = invoices.find((invoice) => invoice.id === operation.invoice_id);
      if (!row || row.review_digest !== operation.expected_digest) throw Error('Invoice action changed its review');
    }
  }
  if (command.invoice_id && data.selected_invoice?.id !== command.invoice_id) throw Error('Selected invoice changed');
  const received = data.command_receipt, change = command.change;
  if (change) {
    const expectedInvoice = change.action === 'draft' ? change.id : 'invoice_id' in change ? change.invoice_id : null;
    if (!received || received.id !== change.id || received.actor !== actor || received.action !== change.action ||
      received.revision <= change.revision || received.revision > data.revision || received.invoice_id !== expectedInvoice ||
      received.reviewed_digest !== ('expected_digest' in change ? change.expected_digest : null) ||
      expectedInvoice !== null && data.selected_invoice?.id !== expectedInvoice) throw Error('Billing decision is unconfirmed');
  } else if (received !== null) throw Error('Unexpected billing decision');
  if (command.export) {
    const file = data.export, invoice = data.selected_invoice;
    if (!file || !invoice || file.workspace_id !== workspace || file.invoice_id !== invoice.id || file.review_digest !== invoice.review_digest ||
      file.filename !== 'thinkframe-internal-invoice-' + invoice.id + '.json') throw Error('Invoice export changed');
    const output = invoiceBytes(file);
    if (output.length !== file.bytes || await hash(output) !== file.sha256 ||
      canonical(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(output))) !==
        canonical({ schema: 'thinkframe.internal-invoice-export.v1', payments_enabled: false, amount_due_minor: '0', invoice }))
      throw Error('Private invoice artifact failed integrity checks');
  } else if (data.export !== null) throw Error('Unexpected private export');
  return data;
}
