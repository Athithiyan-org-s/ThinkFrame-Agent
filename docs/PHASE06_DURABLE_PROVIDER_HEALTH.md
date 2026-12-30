# Phase 06 — Durable provider account health candidate

Status: migration candidate for disposable validation. Production wiring remains disabled.

## Storage and credential binding

The service-only table is keyed by the existing free account ID. It
stores opaque credential references, timestamps, monotonic revisions,
failure counts, cooldowns and review latches, never secret values or
prompts. Enabled and forced RLS, explicit grants and SECURITY INVOKER
RPCs follow the existing provider registry pattern. See
[Data API security guidance](https://supabase.com/docs/guides/api/securing-your-api).

The read RPC returns one account-scoped snapshot or null. The write RPC
validates exact JSON fields and typed values, locks the existing account
before its health row, checks the current credential binding and revision,
and returns SAVED or CONFLICT. A trigger checks direct trusted writes
too: revisions cannot reset, stale observations cannot advance state,
account identity is immutable, and active cooldowns cannot shorten.
Credential rotation cannot discard an account-level block. Unknown reset
and credential/cost review latches cannot be cleared by this candidate,
even if the offline transition helper accepts a reviewed event; a
separately authorized and audited recovery operation is required.
The trusted service role receives no delete or truncate privilege.
This is not a secret vault, live credential verification or permission
to execute inference.

The Python RPCHealthStore implements the prior HealthStore protocol with
strict snapshot decoding, scope/revision validation and fixed RPC names.
It does not hold a service key or create a network client. The injected
privilege boundary remains to be wired in a separately reviewed runtime.
No public route or production writer is registered. Only synthetic
disposable database CI uses a service-role credential.

## Migration and verification

The permanent migration `20261206081022_phase06_provider_health_store.sql` and database types were recovered from disposable [database run 47626453256](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47626453256). The SQL blob is `3ee2c2378958b98e64fea16d06e437c1176a5a8d` and the generated type blob is `1bf1817701f55bc30738f25259647d995dcaf3f6`. CI replays the checked-in migration, enforces type parity and tests competing initial writers and fresh-client recovery.

The event coordinator reconciles an ambiguous write with a single bounded read. Only the exact intended revision and snapshot can confirm persistence. A divergent revision or failed read leaves the outcome unknown. It never submits a second write.

## Remaining gates

The adapter has no production transport. Keep the writer disconnected during rollback and retain the additive schema. Provider probes, credential provisioning, clearing review latches, and production recovery scheduling require separate authorization.
