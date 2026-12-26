# 06 — Security and Privacy Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Secrets

- SEC-001: Provider API keys MUST remain server-side.
- SEC-002: Secrets MUST be stored in the repository-approved secret manager (for example, Supabase Vault or deployment secret storage), not plaintext application tables.
- SEC-003: Supabase service-role credentials MUST never be exposed to browser/mobile clients.
- SEC-004: Secrets MUST be redacted from logs, traces, exceptions and analytics.
- SEC-005: Credential rotation, revocation and provider disablement MUST be supported.
- SEC-006: Secret access MUST be restricted to the minimum backend runtime and administrative roles.

## Authentication and authorization

- SEC-010: Every user-facing gateway request MUST use the existing authentication and workspace authorization model.
- SEC-011: Provider administration MUST be restricted to authorized administrators.
- SEC-012: Database tables MUST have appropriate RLS policies; service-only writes MUST be enforced where required.
- SEC-013: Users MUST only read usage records and settings permitted by their ownership/workspace scope.

## Input and output safety

- SEC-020: Validate request size, MIME type, file size, model ID and capability before provider execution.
- SEC-021: Apply upload scanning/validation and storage access controls consistent with existing application standards.
- SEC-022: Treat provider output as untrusted data; never execute generated code or tool instructions without the platform's existing authorization/approval controls.
- SEC-023: Apply abuse controls, per-user quotas and request limits.
- SEC-024: Avoid logging raw prompts, uploaded media or generated sensitive content by default.

## Provider privacy and compliance

- SEC-030: Document each provider's retention, training, processing location and data-use terms when available.
- SEC-031: Unknown provider data handling MUST be clearly identified.
- SEC-032: Sensitive or regulated data MUST NOT be routed to a provider unless policy, consent and contractual requirements permit it.
- SEC-033: Commercial-use restrictions MUST be represented and surfaced to administrators.

## Audit and incident response

- SEC-040: Administrative changes to providers, models, free eligibility and secrets MUST be auditable without storing secret values.
- SEC-041: Security events and repeated credential failures MUST be observable.
- SEC-042: A compromised credential MUST be disableable without a full application redeployment where the secret platform supports it.
