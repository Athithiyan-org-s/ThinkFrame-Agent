# 08 — Database and Data Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Architecture constraints

Use the existing Supabase/PostgreSQL project, migration conventions, generated types and RLS standards. Inspect current schema before adding objects. Reuse existing provider, model, usage or secret abstractions where present; do not create duplicate tables or competing sources of truth.

## Logical entities

Potential entities (names are illustrative and must be reconciled with existing schema):

- Provider configuration and enablement.
- Model registry and capability metadata.
- Free-access evidence and verification history.
- Provider/account/model quota state and reservations.
- Provider health and circuit-breaker state.
- AI request usage/audit records.
- Administrative audit events.
- Secret references only (never plaintext provider credentials).

## Data integrity

- DB-001: Provider slugs and provider/model identifiers MUST be unique where appropriate.
- DB-002: Access classes and status values MUST be constrained to known enumerations.
- DB-003: Free eligibility MUST be traceable to evidence and verification timestamps.
- DB-004: Quota values MUST specify units, period and reset semantics.
- DB-005: Usage records MUST associate to authorized user/workspace context where applicable.
- DB-006: Request IDs and idempotency keys MUST support safe tracing/deduplication where applicable.
- DB-007: Historical verification and administrative changes SHOULD be retained for audit.

## Security and performance

- DB-010: Enable RLS on user-accessible tables and enforce least privilege.
- DB-011: Provider/model/quota writes MUST be restricted to trusted backend or authorized admin paths.
- DB-012: Index common lookups by provider, model key, capability, access class, status and time.
- DB-013: Avoid storing prompts and media by default; define retention and deletion policies for any retained content.
- DB-014: Use transactions/atomic functions for quota reservation and reconciliation under concurrency.
- DB-015: Migrations MUST be reversible where practical and tested through the existing database CI process.

## Suggested operational records

Store request metadata such as provider/model, capability, status, latency and token counts where available. Do not assume all modalities expose token counts or comparable usage units. Keep provider-reported quota distinct from locally estimated quota.
