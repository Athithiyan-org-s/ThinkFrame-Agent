# Checkpoint 06: Model Hub domain service

First independent, offline/read-only slice based on accepted Checkpoint 04.
No public or private HTTP endpoint, UI replacement, credential transport,
favorites storage, live discovery, paid inference or schema change.

## Implemented

- `model_hub.py` uses the existing provider catalog contracts and a
  trusted, injected snapshot-reader interface.
- The fixed OpenRouter registry reader delegates only to the existing
  service-only `read_ai_catalog_snapshot` RPC. Its actual privileged
  transport remains deliberately unwired. No key enters the Python core.
- Gemini and Groq may be supplied as separately trusted metadata
  snapshots. They are not persisted in the OpenRouter registry or
  interpreted as independently verified free models.
- Provider, name/ID search, input/output modality, candidate filtering,
  deterministic ordering, bounded pagination and provider-scoped detail.
  Results disclose which providers were actually queried, metadata
  freshness and counts; availability stays unknown and inference disabled.
- Each snapshot is limited to 8 MiB and 2,000 models. Future, stale
  (older than 15 minutes), duplicate, malformed or internally inconsistent
  snapshots fail closed. Unknown pricing is not free eligibility. No retry,
  refresh or partial-source fallback occurs.
- Tests reuse the existing provider-catalog contract fixture; all reader
  calls are injected. No production provider or database request.

## Remaining acceptance gates

The reconciled domain candidate #57 passed all four exact-head workflows
at `69b4e6f26e56e012d1e779d16b1e83a6a7406e52` and was integrated only
into the migration branch, with Checkpoint 05 and Develop #53 preserved.
[Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47615598275),
[Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47615598302),
[Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47615598323),
[Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47615598293).
The production trusted registry boundary and caller authorization,
private HTTP contract, bridge, shared TS parity, live UI integration and
browser tests remain separate. Preserve PR #50's read-only preview.
Favorites are deferred pending explicit scope and persistence approval.
Chat persistence, streaming, context and usage integration remain gated
on workspace authorization and reviewed tenant-scoped SQL.

## Checkpoint 07 legacy reconciliation notes

Reviewed PR #27 at `26b574cb9f642a092cd9d28a2d97dac2ee5cdc8a`. Its
agent definition, run creation and event contracts and historical
migration `20261203000100_agent_runtime_foundation.sql` provide a useful
compatibility reference. Reuse the six lifecycle states and transition
graph, workspace-bound composite foreign keys, ordered event identity and
workspace/creator idempotency constraints.

Do not merge the legacy PR wholesale. Its direct provider proxy and
Vault history must not bypass strict-free execution. Its SQL currently
allows workspace-member creation and broad service-role writes; review
role-specific creation/run permissions, delete cascades and audit
retention, immutable input identity, atomic claim/event ordering,
idempotency conflicts, budget enforcement, approval transitions,
cancellation races, lease recovery and service-only grants before
adopting durable runtime records. The draft does not establish a safe
worker execution or receipt-reconciliation boundary. Keep PR #27 intact.
No agent tables or runtime routes are created by this slice.
