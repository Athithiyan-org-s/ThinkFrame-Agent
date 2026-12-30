# 03 — Non-Functional Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## Cost and fail-safe behavior

- NFR-001: Application AI inference MUST have a zero-paid-usage policy.
- NFR-002: Unknown price, ambiguous billing, expired trial, exhausted quota or missing eligibility evidence MUST fail closed.
- NFR-003: The system MUST NOT silently enable paid overages or paid fallback routes.
- NFR-004: Internal safety quotas SHOULD be lower than published provider limits to account for concurrency and uncertainty.

## Reliability and performance

- NFR-010: Provider failures MUST be isolated so one provider outage does not make unrelated providers unavailable.
- NFR-011: Network calls MUST have bounded timeouts and cancellation where supported.
- NFR-012: Retry behavior MUST use bounded attempts, backoff and jitter, and respect Retry-After.
- NFR-013: Non-idempotent operations MUST NOT be blindly retried.
- NFR-014: Routing SHOULD consider capability fit, health, quota headroom and measured latency.
- NFR-015: Availability and latency objectives MUST be established from measured baseline data before production SLOs are promised.

## Scalability

- NFR-020: Registry queries MUST be indexed for provider, capability, access class and status.
- NFR-021: Quota enforcement MUST remain correct under concurrent requests and across multiple application instances.
- NFR-022: Provider adapters SHOULD be independently testable and deployable within the existing application architecture.

## Maintainability

- NFR-030: Provider-specific logic MUST be isolated behind typed adapters.
- NFR-031: Provider configuration and model metadata MUST be data-driven rather than scattered hardcoded conditionals.
- NFR-032: API contracts, environment variables, migrations and operational procedures MUST be documented.
- NFR-033: Dependencies MUST follow repository package-management and lockfile conventions.

## Observability

- NFR-040: The system MUST record structured metrics for request outcomes, latency, quota decisions, fallback and provider health.
- NFR-041: Logs MUST redact API keys, authorization headers and sensitive prompt content by default.
- NFR-042: Admin metrics MUST distinguish estimated quota state from authoritative provider-reported quota.

## Compatibility

- NFR-050: Changes MUST preserve existing authentication, workspace authorization, RLS and API conventions.
- NFR-051: Changes MUST pass required Application CI and Supabase Database CI.
- NFR-052: New functionality MUST be feature-flagged or safely disabled where incomplete.
