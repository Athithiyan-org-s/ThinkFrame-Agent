# Durable Python workers

One PostgreSQL queue owns execution leases for chat, comparison, agents,
knowledge ingestion, teams and workflows. Domain creation must atomically
create its resource and enqueue the corresponding job through the private
helper. Do not expose generic creation to user-controlled input.

Private forced-RLS job/event tables expose no ordinary or service-role
table grants. Public invoker worker RPCs are service-only and use private
bounded helpers. The caller cancellation wrapper binds the current JWT,
workspace and creator. Claims use SKIP LOCKED, monotonically increasing
fences and database time. Every write checks the current lease, worker,
fence and relevant authorization. Retry backoff and deadlines are durable.
An effect barrier is irreversible: uncertain outcomes are held for review,
never automatically replayed or refunded. No external effects are enabled.

DurableWorker dispatches only an injected internal handler map, runs
bounded heartbeats, cancels work on a lost lease and never retries an
ambiguous finish. A shutdown stops new work and a cancelled task leaves
the lease for recovery. The queue does not itself expose user content or
provide any production startup hook.

Tests cover real competing workers, idempotency, crash/reconnect recovery,
fencing, cancellation, bounded retry and effect reconciliation against the
disposable CI database. Before domain integration, commit the permanent
CLI-generated migration and exact generated types, and pass all four
hosted gates. Rollback: stop workers and disable domain feature flags;
do not delete jobs or automatically replay uncertain effects.
