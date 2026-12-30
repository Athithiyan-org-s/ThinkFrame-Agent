# Phase 06 — Gemini-only bring-your-own-key implementation roadmap

Status: Owner-approved scope under [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md); implementation and live verification pending. This replaces the 200+ model implementation plan. Phase 06 is provider gateway; agent runtime belongs to Phase 10. The initial acceptance target is one eligible Gemini text model, governed by the [active testing and acceptance criteria](09-testing-and-acceptance.md). Additional eligible models require independent validation and authorization.

## Implementation stages and acceptance

1. Audit and retain existing Python adapters, registry, quota, security and CI evidence. Disable non-Gemini dispatch and discovery exposure without deleting historical work.
2. Implement authenticated user-owned Gemini connection settings: masked key input, encrypted server-side Vault references, tenant ownership, isolated least-privilege resolver, validation, rotation, revocation and audit. Never log/return raw keys, fall back to a global key, or accept arbitrary provider origins.
3. Implement Python/FastAPI/Pydantic Gemini adapter, verified discovery, capability metadata, normalized streaming, cancellation, timeout and stable errors. Add Go/gRPC ingress after Python contract parity. No aggregator or alternative hosted provider.
4. Independently verify account/model free-tier access, terms and quotas; key possession is not evidence of eligibility. Fail closed for paid/trial/unknown routes or exhausted quota. Use atomic account/model/user/workspace reservation, usage settlement, idempotency, bounded retry and health checks. No hidden fallback.
5. Integrate Gemini Model Hub and chat boundaries with authenticated Next.js UI and PostgreSQL persistence in their assigned phases. Surface real connection/eligibility errors and unsupported capabilities. No artificial model count.
6. Verify secret isolation, rotation/revocation, two-tenant RLS, concurrency, quota, SSRF, cancellation, retry and streaming with deterministic and disposable tests. Preserve CI, rollback and privacy gates.
7. Require exact-head checks and controlled owner-approved live Gemini acceptance before claiming real inference. Phase 04/05 external acceptance and Phase 21 release gates remain. No hosted mutation, paid inference, merge or deployment without explicit approval.

There is no 200+ model target. Other cloud providers and any change to strict-free policy require explicit owner approval. Existing code and reports remain historical evidence, not a production authorization.
