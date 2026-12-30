# Phase 06 — Provider account health

Status: implemented as an offline candidate; focused Python tests passed.
Production persistence, trusted observations and exact-head CI remain open.

## Scope

Stack on PR #67 at `c4b6ae3fb14028b8c1507a7821923eab13445cbd`.
The existing Python migration branch is unchanged. The account health
module extends the existing strict-free route planner instead of
implementing another gateway or accepting new public request inputs.
Phase 04/05 final acceptance remains deferred until after Phase 21
implementation; security and regression testing continue throughout.

## Health state and recovery

- Scope observations by provider and opaque account ID, not by model.
  Bind healthy observations to the credential reference; changing
  credentials does not clear account-wide rate limits or review locks.
- A fresh successful trusted observation is healthy for 30 seconds.
  Missing, stale or future success observations are unknown.
- The first transient failure makes an account unavailable. Three
  consecutive transient failures open the circuit. Local cooldowns
  increase through 5, 10, 30, 60, 120, 240 and 300 seconds, saturating
  at 300. These are internal safety settings, not provider limits.
- A rate-limit observation preserves the later of known reset times.
  Unknown reset information latches the block until reviewed recovery.
  Never shorten a provider-supplied cooldown or invent a reset time.
- Authentication and unsafe-cost observations latch review requirements;
  subsequent transient failures cannot clear them. Cost review takes
  precedence over credential review.
- Time alone never restores health. Recovery needs a fresh successful
  trusted observation after all known cooldowns; unknown-reset and
  credential/cost locks additionally require reviewed recovery.

## Persistence boundary and routing integration

`HealthStore` defines a durable read and compare-and-swap contract.
Revisions increase monotonically. One write attempt is allowed;
conflicts, read failures and ambiguous write outcomes return stable
errors without automatic replay. Snapshots and events are strictly
validated, and duplicate, stale and wrong-scope events are rejected.

The route-planning wrapper requires both fresh account and model-level
health; missing observations cannot be treated as healthy. Its observation
timestamp is the older of the capacity/model and account observations, so
the existing fallback planner rechecks freshness at the planned retry
time. Existing eligibility, scope, quota and compatibility tests remain
active. A plan is still non-executable and needs fresh authorization and
a durable quota reservation.

The store is a protocol, not a production database adapter. The current
candidate does not persist health in Supabase or run probes. The future
trusted runtime must serialize account observations, invalidate affected
routing snapshots on rejected failure events, conflicting or ambiguous
writes, and reconcile them before resuming selection. It must verify
operator recovery evidence, enforce atomic CAS and retention, prohibit
revision reset, and perform cross-process and restart tests. Never expose
the event writer, store, account references or recovery controls to
untrusted clients. Recovery is not proof of free access.

## Verification

Local Python 3.13.5, Pydantic 2.13.5 and pytest 9.0.2:
36 new health cases and 53 existing routing cases passed (89 total).
Python compilation passed. Existing dependency files and routing fixtures
matched their Git blob hashes; the new source and tests match the tested
blob hashes. Tests exercise synthetic states, competing CAS writes,
rate-limit and credential isolation, recovery latches and fallback
freshness. No real database persistence, probe, service credential,
provider inference or paid call is tested or enabled.

## Remaining gates

Implement the approved durable store, trusted event provenance and
reconciliation, authorized health reporting, and bounded recovery worker.
Use disposable database tests and full application/Python/database CI.
Supabase CLI and Docker are unavailable in this isolated local environment;
no migration is authored or applied by this candidate. No deployment,
merge, hosted configuration change or provider request.

## Durable storage verification

Database CI 47626453256 passed 177 pgTAP assertions and disposable health
CAS/reconnect verification. The exact CLI-generated migration is included
in the [consolidated candidate](PHASE06_CONSOLIDATED_IMPLEMENTATION.md).
Trusted recovery and actual production event provenance remain open.

## Durable provider health storage

See [durable provider health](PHASE06_DURABLE_PROVIDER_HEALTH.md) for the
revision-checked store, concurrency and restart evidence. The combined
candidate preserves the #73 single-read reconciliation of ambiguous writes;
no replay or live probing is enabled.
