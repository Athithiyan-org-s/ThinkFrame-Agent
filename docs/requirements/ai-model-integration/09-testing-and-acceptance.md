# 09 — Gemini-only Phase 06 Testing and Acceptance

This is the active acceptance contract under [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and replaces the prior multi-provider and bulk model acceptance plan for Phase 06. The initial acceptance target is a single eligible Gemini text model using an authenticated user's own API key. Existing regression suites remain intact. The superseded checklist is preserved in Git history; it is not an additional exit gate.

## Required automated tests

- AT-001: Gemini adapter request, response, stream, error and usage contracts.
- AT-002: Free-only policy denies paid, trial-only, unknown, stale, unsupported and disabled routes.
- AT-003: Authenticated BYOK connection, secure Vault write, opaque binding, masked status, key replacement and disconnect.
- AT-004: Missing, invalid, revoked and wrong-tenant credentials fail closed; no owner-key, alternate-key or provider fallback.
- AT-005: Atomic request/token quotas across provider/account, model, workspace and user; concurrency, duplicate claims, expiry and reconciliation.
- AT-006: Keys never appear in returned data, logs, telemetry, browser persistence, URLs or fixtures; dedicated broker grants and tenant RLS verified.
- AT-007: Gemini model/project evidence, billing restrictions, discovery freshness and unsupported capability rejection.
- AT-008: Bounded streaming, header/body cancellation, deadline and lease expiry, malformed/truncated response, rate limits and safe non-replay.
- AT-009: Durable health, cooldowns, verified recovery and scheduled maintenance without billable probes or unsafe latches being cleared.
- AT-010: Caller-scoped usage, redacted latency/error telemetry, token accounting and unknown-cost preservation.

## Acceptance checklist

- [ ] User can securely connect, validate, replace and disconnect their own Gemini key.
- [ ] User/workspace ownership and authorization are enforced end to end.
- [ ] The configured Gemini text model is eligible and callable under verified free-only conditions.
- [ ] The production execution boundary performs eligibility, scoped reserve, atomic credential claim, stream, cancellation and accounting.
- [ ] No paid requests, alternate-key substitution or other-provider execution is permitted.
- [ ] Unknown cost is preserved and resolved through the approved reconciliation policy.
- [ ] Durable quota, health, recovery and usage tests pass.
- [ ] Setup documentation and safe connection/error states are complete.
- [ ] Python, application, database, browser, build and runner checks pass on the exact final commit.
- [ ] Explicitly approved bounded Gemini live acceptance succeeds without paid usage.

No minimum model count or additional provider is required. If actual credential access, verified free eligibility or live testing is blocked, record the blocker and keep inference disabled. Mock success alone is not production acceptance.
