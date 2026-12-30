# Durable offline conversations and comparison

This candidate extends the existing bounded comparison engine with caller-owned conversation records, atomic queue admission, fenced response deltas, retained history, bounded context assembly and explicit regeneration. Chat and Compare use the shared durable worker, not a separate queue. A comparison has one group job and independently cancellable lanes. Usage is measured in synthetic bytes for fixture assertions only; it is not hosted-provider usage or evidence of free eligibility.

The browser uses a strict shared contract, caller-token Next.js bridge, Python API and validated SSE snapshots from the durable run. An interrupted stream must reconnect to saved history; it never fabricates success. The API and worker require the explicit offline flag, GitHub-hosted disposable runner and loopback Supabase origin. The worker service credential is supplied only to the disposable worker process. Real providers, credentials, network tools and production startup are not enabled.

Acceptance requires the permanent CLI-generated migration, exact generated types and OpenAPI, pinned formatting, all existing mandatory CI plus the actual database and browser journeys. User-facing modules remain planned with the offline flag disabled. Do not merge this candidate before exact-head verification and reconciliation of its Model Hub and worker parents.

Rollback: disable the offline flag and stop the disposable worker; preserve historical data and do not replay ambiguous effects. A production provider adapter, production policy and activation are not included or approved.
