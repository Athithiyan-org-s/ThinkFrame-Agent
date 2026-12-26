# Provider intelligence reconciliation

This migration-owned candidate preserves accepted dashboard #63 and the
stacked routing/health history of PRs #67 and #68. The original PRs and
Develop are unchanged. Retry code and tests from #65 are already present
byte-for-byte in #67 and #68, so only one implementation is retained.

## Source and acceptance evidence

- Retry #65: `8ab67fbf27d22b67e377e4fea624e76479fd1c10`. All four
  PR workflows and three push workflows passed. Retry source blob
  `d357640f548bdbce7827d9c36946404f7961a78d` and test blob
  `fa594b19a60001e27db4a156f40e9a8aa9b830f6` match #67 and #68.
- Routing #67: `c4b6ae3fb14028b8c1507a7821923eab13445cbd`.
  [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47624892533),
  [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47624892538),
  [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47624892547)
  and [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47624892582)
  passed.
- Health #68: `294182949bc5a364797c3546ebb8b3054a4fd841`.
  Exact-head push [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47625244048),
  [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47625244067)
  and [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47625244068)
  and PR [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47625258042)
  passed. Retargeting is not required on the independent PR; this combined
  migration candidate must run all four workflows.

The six existing Python source/test blobs are preserved exactly. The
Docker allowlist and image now include all three modules, and CI imports
them inside the private image with networking disabled. No new HTTP
endpoint, database privilege, provider transport, credential, dependency
or inference grant is added.

## Boundaries

Failure advice, route plans and account health are advisory and cannot
authorize execution. Keep existing strict-free evidence and quota gates.
A fallback must acquire fresh authorization and a durable reservation,
and may not replay uncertain dispatch or partial output. Health recovery
requires fresh trusted evidence, not just elapsed time. The HealthStore
protocol is not a production durable adapter. Its trusted writer,
credential provenance, real account evidence, recovery scheduling,
settlement and cross-process recovery remain separate acceptance gates.

Owner-approved Phase 04/05 final acceptance remains deferred; regression
and security checks continue. No schema or production release changes.
Rollback: omit this candidate; the previous private API is unchanged.
