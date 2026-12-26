# ADR-005: Durable Execution

Status: Revised by [ADR-008](ADR-008-mandatory-polyglot-stack.md); earlier Trigger.dev selection superseded.

Python/Go workers and Redis cache/dispatch are required. PostgreSQL is the single durable job authority. Preserve its fenced queue; add transactional outbox and idempotent Redis dispatch, leases, reauthorization, approval waits, cancellation, bounded retry and database recovery on Redis loss. Never replay ambiguous effects or pass raw keys. Test competing claims, restart, Redis outage, deduplication, tenant denial and budget parity. No substitute queue engine without approval. Earlier evaluations remain in Git history.
