# Workspace entitlement definitions and lifecycle

This continuation extends the existing internal billing/governance source. It reuses `private.billing_events`, `private.billing_plans` and the existing workspace execution-day ledger. It does not introduce commercial prices, external payment processing, tax obligations, payment receipts, credentials or execution grants.

## Administrative contract

The authenticated `/v1/entitlements` endpoint and `workspace_entitlements(uuid,jsonb)` RPC read workspace-scoped policy and accept explicit owner commands. Owners and administrators can inspect governance independently of execution availability. Changes require the existing shared billing revision, an immutable command UUID and explicit confirmation. Conflicting or uncertain responses require a fresh read; clients do not automatically retry mutations.

The Python command models define twelve feature switches: Chat, comparisons, agents, knowledge, workflows, tools, local inference, Gemini inference, speech, media, CPU compute and GPU compute. A definition also carries a workspace-local plan identity/name, seats, members, maximum period and ten explicit ceilings. These are additional restrictions over existing permissions and budgets. They cannot enable an unavailable model/provider, grant a tool, establish strict-free eligibility or consent to private context transfer.

Supported owner decisions are definition publication, definition withdrawal, subscription, renewal configuration, renewal, suspension, explicit expiration, cancellation and restoration. Definitions and subscription revisions are immutable snapshots in the existing administrative ledger. A subscription retains the selected definition revision; later definition changes do not silently alter it. Automatic renewal requires a separately reviewed bounded end date. Existing issued/void financial records, statements and quotes remain separate and unchanged; financial views filter their original event types.

Unmanaged workspaces retain their pre-existing policy. A managed policy can be active, renewal-due, suspended, cancelled or expired. Restoring an entitlement changes policy availability only; it does not replay jobs or revive erased evidence.

## Authoritative enforcement

Migration `20261215001300_workspace_entitlements.sql` applies policy at new execution admission, worker claim, relevant pre-effect/model dispatch boundaries and member/invitation transitions. Knowledge-only workflow operations use the knowledge feature; a Rust-tool flag does not authorize or deny unrelated knowledge access. Internal graph controllers remain coordination over existing process slots and membership, without receiving user execution grants or being counted as new user workflow activity.

Current membership remains the basis for reads, cancellation, revocation, independent receipts, reconciliation, settlement and owner restoration. `private.job_actor_allowed` is not replaced by an entitlement check. Already admitted fenced neural work can finish private publication and settlement; policy suspension is not permission to replay an uncertain effect or discard its reservation.

The graph projection presents an entitlement blocker separately from missing execution consent. It preserves existing grants while explaining feature, lifecycle or resource restrictions. The scanner continues unrelated eligible branches and bounded observations instead of repeatedly enqueuing an operation denied by the same unchanged policy.

The existing synchronous tool endpoint, local chat/context-chat, local token stream and document preview also consult the authenticated restriction RPC after membership authorization. A managed subscription requires registered durable local inference, so a direct compatibility call cannot bypass its reservation ceilings. The initial and repeated streaming checks use the same policy. Status reads, existing history, cancellation and receipt reconciliation do not acquire this new execution restriction. The policy receipt explicitly reports that it grants no execution authority.

## Resource ceilings and retained history

| Ceiling | Unit and scope |
| --- | --- |
| Workspace daily/monthly jobs | Existing admissions, grouped by UTC day/month |
| Member daily jobs | Existing per-member admissions |
| Concurrent jobs | Existing occupied operation slots; controller process limits remain separate |
| Local input/output | Independently retained tokenizer reservation units |
| Gemini tokens | Independent request-bound quota reservation units |
| Media jobs | Existing registered neural-media admissions |
| CPU/GPU time | Reserved registered local/neural allocation milliseconds; not measured utilization |

The existing execution-day ledger retains conservative reservation counters. Current-month retained reservations are incorporated by the prepared migration; previously erased records are not reconstructed. Reservations are charged once from their existing authoritative records and are not refunded merely because private content or job history is deleted. Actual provider usage and zero-cost evidence remain in their separate receipt ledgers. Neither hardware utilization nor provider usage is inferred from these counters.

Usage quantities that may exceed a JavaScript exact-integer range travel as decimal strings. Clients preserve that precision and display the evidence basis, remaining headroom, current seat/member occupancy and bounded history. Up to 64 definitions and 100 history entries are returned with explicit history coverage. These views are not a commercial invoice or an independent usage attestation.

## Application integration

Next.js extends the existing billing workspace with typed entitlement review and lifecycle controls. Tauri, SwiftUI and Compose expose native definition, feature, limit, lifecycle and renewal interfaces through the same authoritative endpoint. Every client checks actor/workspace, shared revision and command identity before showing a successful change. The Python compatibility frontend uses a three-step definition wizard and a final CSRF-protected exact-command confirmation, preserving its existing sixteen-field form bound.

The Go/gRPC and Rust-owned native bridges add only the fixed `/v1/entitlements` route. They do not duplicate policy or accept arbitrary origins. Existing billing and invoice controls remain available. The core and compatibility images include their respective modules.

Read access uses the existing `PYTHON_USAGE_READS_ENABLED` configuration. Changes remain disabled by default behind `THINKFRAME_ENTITLEMENT_WRITES=false` and the separate trusted PostgreSQL `app.thinkframe_entitlement_writes` setting. The environment example and existing billing Compose overlay describe the application gate without enabling it. No setting, subscription, membership, payment or infrastructure was changed by this source work.

## Status and continuing scope

This unit implements internal workspace restrictions, lifecycle and assigned client controls. It does not complete every Phase19 enterprise requirement. Broader administrative/security audits, all entitlement-aware capability-discovery surfaces, complete historical export/report coverage and remaining organization/billing requirements must continue against actual source. Runtime acceptance, migration application, external activation and production deployment remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI activity were performed.
