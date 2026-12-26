# ADR-003: AI Provider Gateway

Status: Accepted; revised by [ADR-008](ADR-008-mandatory-polyglot-stack.md).

Python owns provider adapters, capabilities, quotas, routing, errors and streaming. Go/gRPC owns ingress, not domain policy. Phase 06 is Gemini only with authenticated user-provided keys, encrypted tenant-bound credential references, independent strict-free eligibility and quota evidence, rotation and revocation. No 200+ count, other hosted providers, arbitrary endpoint or paid fallback. Existing provider code remains disabled historical evidence. Never expose keys in logs, responses or job payloads; no live dispatch without approval.
