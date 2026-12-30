# 07 — API, Gateway and Routing Requirements

**Historical requirements — superseded 2026-12-06:** Earlier multi-provider and 200+ model requirements are not active Phase 06 scope. [ADR-008](../../architecture/adr/ADR-008-mandatory-polyglot-stack.md) and the [Gemini-only BYOK implementation roadmap](10-implementation-roadmap.md) override conflicting requirements. Preserve compatible security, quota and test evidence; do not enable other hosted providers or implement a model-count target.

## API design

The gateway MUST follow existing repository routing conventions. The following are logical operations, not a mandate to create duplicate route trees:

- List providers and eligible models.
- Chat/text completion and streaming.
- Coding and reasoning requests.
- Image generation.
- Audio transcription and speech synthesis.
- Embeddings and reranking.
- Video analysis and, only where eligible, video generation.
- Usage, quota and health inspection for authorized callers.

## Canonical request

A normalized request SHOULD contain request ID, authenticated user/workspace context, capability, optional provider/model selection, input/messages, output limits, streaming preference and idempotency key where supported. Provider secrets MUST never be accepted from client request bodies.

## Adapter contract

Adapters MUST normalize:

- Authentication and endpoint selection.
- Request/response payloads.
- Streaming events and termination.
- Usage/token metadata.
- Provider error classes and retryability.
- Capability declarations and quota information.

## Routing algorithm

1. Authenticate and authorize the caller.
2. Validate input, requested capability and model selection.
3. Apply strict-free policy before contacting any provider.
4. Filter by endpoint eligibility, capability, quota, account configuration and health.
5. Rank candidates using configurable quality/latency/quota signals.
6. Reserve quota atomically.
7. Execute with bounded timeout and safe cancellation.
8. Normalize response and reconcile actual usage.
9. On eligible transient failure, try a compatible free candidate within a bounded retry budget.
10. Record decision and outcome with sensitive data redacted.

## Fallback rules

- HTTP 429: respect Retry-After and provider reset guidance; try another eligible candidate only when safe.
- HTTP 5xx/network error: bounded retry and circuit-breaker handling.
- HTTP 401/403: do not repeatedly retry; disable or flag the affected credential/endpoint and alert administrators.
- Timeout: cancel where possible; avoid duplicate non-idempotent work.
- Quota exhausted: mark unavailable until the authoritative reset or re-verification.
- Unsupported modality/context: do not fallback to an incompatible endpoint.
- No eligible candidate: return stable `FREE_CAPACITY_EXHAUSTED` or capability-specific error.

## Quota model

Quota tracking MUST support provider, account, model, user and capability dimensions as applicable. Reservations and reconciliation MUST be atomic or otherwise concurrency-safe. Published provider limits MUST retain units, period, evidence and last verification timestamp. Application-side limits are safety caps, not claims about provider limits.

## Error contract

Return stable machine-readable codes, safe user messages, retryability metadata and request correlation ID. Do not expose upstream credentials, raw stack traces or sensitive provider response bodies.
