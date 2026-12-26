# Internal invoice adjustments and administrative history

## Implemented source

Prepared `20261215002300_internal_invoice_adjustments.sql` extends the existing
internal subscription, quote, closed-statement, invoice and shared billing-event
ledgers. It preserves013 workspace entitlements and their shared optimistic
revision. There is no external payment transport, payable balance, invented
price, tax determination or provider settlement.

Managed training022 is confirmed on PR90 at remote
`776069ae96c71d77982818b9f3eb745d50c98c2f`, tree
`e0d9dc32c7e061cadfc0583281aa7383165ab575`, equivalent to preserved local
`b7a70749cdd495535d5bbab93f51cb94f17454c8`. This invoice source is a separate
increment; runtime acceptance and activation remain pending.

## Authoritative lifecycle

The current workspace owner may select approved seat-estimate terms, supply an
internal tax label/basis points and allocation rate, and attach optional
jurisdiction, reference and note text. These are explicitly owner-supplied
fields. The existing closed statement must retain independently verified
zero-cost receipt evidence. Reported provider token totals are preserved;
input/output categories are not rewritten to manufacture a different total.

Each invoice retains its immutable statement and quote snapshot, original plan
revision, currency, integer minor-unit amounts and rounding policy. USD, EUR,
GBP and INR use the existing two-decimal minor-unit contract. Half-up rounding
is performed in integer arithmetic. All payable balances stay zero.

Drafts support at most32 append-only adjustments. Each adjustment records a
canonical signed integer minor-unit string, explicit reason and selected
taxable/non-taxable treatment. Its absolute amount cannot exceed
10000000000000 minor units. A reversal adds a separate event and can occur once
per original adjustment. Reversed events are retained. Subtotals and taxable
bases cannot become negative. Issued and void invoices cannot acquire further
adjustments. Issuance additionally requires the current eligible internal plan.

Issue, void, adjustment and reversal commands carry the exact invoice review
digest and the current shared billing revision. The digest covers the raw
immutable invoice snapshot, state, adjustment history and current totals;
separately projected audit rows and their completeness flag are excluded.
Clients do not normalize timestamp spellings before recomputing this digest.
Current membership, owner permission, backend write settings, entitlement
state, exact record identity and revision are rechecked in the transaction.
The same immutable command UUID and payload returns its own confirmed receipt;
a changed payload conflicts. A lost response is not silently retried.

Database triggers independently protect invoice snapshots and valid state
transitions, plan revisions, closed reporting documents, quote terms and
append-only event records. Permitted account anonymization retains history.
The old records are not rewritten to invent missing approval digests or audit
associations. Historical incompleteness remains visible.

## Complete bounded access and private export

The existing authenticated `POST /v1/billing` remains the sole application
transport. `read_workspace_invoice` and `read_workspace_billing_history` reuse
the same current membership and workspace revision lock.

| Read operation | Contract |
| --- | --- |
| Current report | Empty read fields; ten latest retained invoices and fifty latest administrative events |
| Selected invoice | `invoice_id` reads any retained invoice in the current workspace |
| Older invoices | `before_invoice_id` selects strictly older creation-time/UUID pairs |
| Older administrative events | `before_history_revision` selects revisions strictly below the last displayed cursor |
| Private export | `invoice_id` plus `export:"json"` |

The report returns complete total counts and separate page limits/cursors.
A page does not claim to contain the entire history. An invoice carries up to67
associated lifecycle events and an explicit historical-completeness flag.
The administrative cursor permits access to earlier subscription,
cancellation, invoice and entitlement decisions without increasing the
two-MiB transport ceiling.

An export contains the exact selected invoice, its audit, workspace and review
digest. UTF-8 JSON is bounded to128KiB with exact bytes, MIME, safe filename and
SHA-256. Next and Python verify both the bytes and selected record; native
clients verify the authenticated file receipt and scope before presenting a
local save action. Export never sends an invoice to an external destination.
Private responses use no-store caching.

## Application integration

Next.js, the explicit Python compatibility surface, Tauri, SwiftUI and Compose
show current plans, invoice totals, original snapshots, adjustment/reversal
history, owner tax information, precision, exact review identity and
server-confirmed decisions. They support older invoice/admin pages, exact
invoice selection and private exports. The Python forms preserve CSRF,
caller identity and workspace scope. The Next proxy checks the reviewed actor
before mutations. Native clients retain their secure session bridges and
suppress stale scope responses. Tauri's remote content gains no new command.

Primary source paths:

- `supabase/migrations/20261215002300_internal_invoice_adjustments.sql`
- `apps/core-api/billing_contracts.py`, `billing.py`, `web_billing.py`
- Existing authenticated RPC allowlist, compatibility installer and core/web
  image source closures
- `apps/web/src/lib/billing.ts`, the existing billing BFF and billing panel
- `native/desktop/src/workspace-billing.ts` and its existing administration entry
- `native/apple/Sources/BillingView.swift`
- `native/android/app/src/main/java/com/thinkframe/mobile/BillingPanel.kt`

## Status

Source implemented for this internal invoice lifecycle continuation. Existing
owner-configured commercial assumptions are preserved as internal inputs.
Real payment processing stays disabled. Runtime acceptance, prepared-migration
application, external activation and production deployment remain pending.

No tests were added, modified or run. No builds, lint/format/type checks,
browser/database validation, migration replay, manual CI activity,
production change, infrastructure provisioning or payment occurred.024
knowledge retention/citation lifecycle and remaining phase/AAI/technology
source reconciliation continue independently.
