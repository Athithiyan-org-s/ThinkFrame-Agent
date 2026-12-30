# Worker Architecture

Status: Mandatory target under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md).

Python workers execute agents, chat, knowledge, teams, media and workflows. Go handles high-concurrency ingress and dispatch. Redis provides bounded cache and dispatch coordination; PostgreSQL/Supabase remains authoritative for job admission, leases, fences, runs, approvals, events and accounting. Preserve the existing database queue. Use transactional outbox, idempotency, bounded retry, cancellation, dead-letter review and recovery; Redis loss cannot lose jobs or grant permissions. Never replay uncertain side effects. Workers recheck caller/workspace authorization, approval, quota and deadlines. Use protected references rather than raw credentials. Rust isolates untrusted execution. Prove competing workers, restart, Redis outage, fencing, duplication and tenant isolation in disposable tests before activation. Previous Trigger.dev/Temporal/BullMQ selections are historical.
