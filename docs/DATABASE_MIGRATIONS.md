# Database migrations

Migration SQL under `supabase/migrations` is the source of truth.

## Preparing pending migrations for an existing project

Use the database connection for the intended project with read access to
`supabase_migrations.schema_migrations`. Set the connection through your
existing secure PostgreSQL client configuration. The project label is supplied
by the operator. Confirm the connection independently before capturing it.

```sh
umask 077
work=$(mktemp -d)
psql -XAtq -v ON_ERROR_STOP=1 -v target="$PROJECT_REF" \
  -f scripts/read_migration_history.sql > "$work/history.json" &&
python scripts/stage_migrations.py "$work/pending" \
  --history "$work/history.json" --pending-for "$PROJECT_REF"
```

Keep the work directory outside the checkout. The query exports names, versions,
row count, timestamp and SHA-256 digests. It leaves SQL text in the database.
For each single stored SQL string, both sides convert CRLF to LF and trim
outer spaces, tabs and line endings. The digest must match the original
source or its known offline repair. A migration stored as several statement
fragments needs independent review because the original spacing is unknown.

The recorded rows must match the beginning of the staged sequence without gaps.
The 14 historical workspace names have explicit timestamp aliases. The
[66000 collision procedure](migration/MIGRATION_66000_RECONCILIATION.md)
still requires independent original blob evidence for either occupied slot.
Add that evidence to the relevant snapshot rows as `source_git_blob_sha`
only after establishing which source was applied. Never guess from the name.

Use a fresh snapshot within 24 hours. An empty history needs the separate
empty-database procedure and independent confirmation of an empty database.
The v1 full staging workflow is unchanged. The pending directory contains
only outstanding SQL and a manifest. It omits project configuration and seeds.
Discard an incomplete output and use a new destination. Check for unrecorded
schema changes separately, rehearse on a disposable copy, and recapture
history before any approved rollout.

### PR #90 production observation on 2026-12-26

The first 16 of 370 source files matched the recorded versions, names and
SQL digests through `20261202162929`. The pending sequence starts with
`20261205163000_invitation_existing_membership_conflict.sql`. There are 339
earlier pending files before the final 15 from `20261216017100` through
`20261216018500`. Production lacked these prerequisites for the first of those 15.

| Required object | Source version |
| --- | --- |
| `private.route_roots` | `20261214041000` |
| `private.objective_clarification_replays` | `20261216010400` |
| `public.objective_release_clarifications` | `20261216016700` |

Keep the coordinated step output and worker upgrade together. Drain workers
before changing the draft receipt contract in `20261216018400`. The offline
inventory establishes history coverage only. No hosted SQL was applied.

## Isolated upgrade rehearsal

On 2026-12-27, PR #90 at `2d0b2a3f` passed the following sequence in
PostgreSQL 17.5 (PGlite 0.3.14 with pgvector). The goal was to apply every
pending migration in order, retain existing workspace ownership, then reopen
the database and verify a complete history with zero outstanding files.

| Step | Applied | Last version | Total recorded |
| --- | ---: | --- | ---: |
| Reconstruct the documented baseline | 16 | `20261202162929` | 16 |
| Install prerequisites | 339 | `20261216017000` | 355 |
| Finish the original 354 pending migrations | 15 | `20261216018500` | 370 |
| Add graph receipts from the current branch | 1 | `20261216018600` | 371 |

Run from the checkout root with Node 22+ and Python 3.11+ on PATH as `python`.

```sh
npm ci --prefix scripts/rehearsal --ignore-scripts --no-audit --no-fund
node scripts/rehearsal/replay.mjs
```

The runner accepts no target or connection string. It uses an in-memory
database and temporary staging directories. It provisions two synthetic
owners at the baseline and reopens that snapshot before the upgrade.
It runs each staged file unchanged, records the SQL as one history entry
after success and stops on the first error. At each boundary it reads back
versions, names and normalized digests, checks the two collision identities
against the execution manifest and stages only the remainder. It uses the
existing offline repairs. No historical migration was edited.

After reopening the final snapshot, all 371 history rows reconciled. Both
owners retained their profiles and active memberships. Each authenticated
owner could read only their own workspace. The catalog contained 233 public
and private tables, 124 policies and no invalid indexes. The output and
dispatch triggers were enabled, and graph receipt execution remained
restricted to the service role among the three application roles.
`knowledge_document_retention_bound` was the sole unvalidated constraint,
as declared by `20261215002400`. Existing document data still needs review
before any future validation on a populated target.

The staged inventory SHA-256 was
`0e54f9526b1d3aabc83f13993995c7d757b7e6272dd607451b7f19259e307ab2`.
It covers the ordered lines of each staged SHA-256, two spaces, filename and LF.

This rehearsal uses local SQL fixtures for Auth, Storage, Vault and pgcrypto.
It does not exercise real secret operations, managed extension installation,
hosted privileges or production data. No hosted history was refreshed and
no production database was contacted. Keep the separate target review,
worker drain and rollout gates above.

### Allocation receipt follow-up

On 2026-12-27 the same sequence through `20261216018700` reconciled
372 rows and zero pending migrations. Inventory SHA-256 was
`d5fd45ae4161ddb95dad9c62bba28d792cedb25b2b0e74cddfc1afd637658faf`.
After reopening, the runner executes the exception assertions in the
reviewed execution, bound dispatch, graph and allocation tests. It omits
only pgTAP setup and reporting. The test transactions roll back and the
two baseline owner records are checked again.

Stage `20261216018700_aai_allocation_receipts.sql` after 18600. It
preserves the service RPC signatures and storage row IDs. Existing
workers already save the graph before the budget and the budget before
agents. No historical data repair or hosted migration was performed.

### Reviewed tool permissions

Stage `20261216018800_reviewed_aai_permissions.sql` after 18700 and
before activating the revised objective permission controls. It adds
`change_reviewed_aai_permission` for authenticated workspace owners.
The function checks the caller's saved objective revision and capability,
locks the target permission and compares the active expiry before calling
the existing workspace setter. It issues no jobs. Standalone workspace
settings keep their existing RPC. Older objective clients must refresh
with an updated client to send the action digest. No fallback write is
attempted if this RPC is unavailable or a decision is stale.

The December 27 isolated upgrade reconciled 373 SQL identities with no
pending entries. The staged inventory SHA-256 was
`02b85246e21050f233ada52f5bf7f794fb97620495895c6387da62986ba68a60`.
All five rollback test groups passed. The new tests include a replacement
grant between review and revocation. Simultaneous database sessions and
hosted rollout remain unverified.

## Hosted deployment record

The hosted project was inspected before DDL: no public application tables and no migration history. Applied:

- `20261128000100_workspace_security_foundation.sql`
- `20261128000200_invitation_expiry_and_privilege_grants.sql`
- `20261128000300_storage_viewer_permissions.sql`
- `20261128000500_harden_rls_auto_enable_function.sql`
- `20261128000600_least_privilege_table_grants_and_org_policy.sql`
- `20261128000700_audit_events_foundation.sql`
- `20261128000800_preserve_audit_history_on_workspace_delete.sql`
- `20261128000400_auth_workspace_provisioning_audit.sql` (applied during Phase 04; recorded after the original Phase 03 sequence)
- `20261128000900_invitation_resend_and_rejection.sql`
- `20261128001000_workspace_settings_rpc.sql`
- `20261128001100_organization_rpc_invoker_security.sql`
- `20261128001200_allow_secure_invitation_token_rotation.sql`
- `20261128001300_fix_invitation_rejection_and_org_rpc.sql`

All listed migrations are recorded in the hosted project. The Phase 04 migrations provide Auth signup provisioning, invitation lifecycle RPCs, and workspace settings. Hosted migration history uses generated version timestamps, so the migration 004 name appears later than 008 in the remote history.

## Remote workflow

Inspect health/history/schema; review SQL and privileges; commit migration; apply through authorized integration; verify catalog/history/advisors; generate hosted types and commit; run CI on disposable DB. Never use CI against hosted.

## Optional local contributor workflow

`pnpm db:start`, `pnpm db:reset`, `pnpm db:test`, `pnpm db:lint`, `pnpm db:types`. Never reset hosted DB.

## Prepared source migrations (not applied)

- `20261214012000_orcid_work_cursor.sql` — adds a forced-RLS private ledger for one-use, actor/workspace/identity-revision-bound ORCID continuation digests and a broker-only issue/consume RPC. It depends on `20261214001000_researcher_identity.sql`, the existing `thinkframe_orcid_broker` role and `private.job_actor_allowed`. It follows the prepared `20261214011000_private_context_search.sql` version. This file is committed source only; no local or hosted migration was applied.

- `20261214013000_gemini_objective_plans.sql` — prepared only. Adds a forced-RLS private ledger for validated hosted objective manifests and up to three specialist tasks, plus a caller-bound revision-fenced read/save RPC. It references the root `durable_jobs` row with cascade deletion; it does not create an execution queue. The `THINKFRAME_GEMINI_OBJECTIVE_PLAN_LEDGER` activation flag remains false by default. No local or hosted apply was performed.

- `20261214014000_bound_local_tool_grants.sql` — prepared only. Bind existing local inspection grants and activity to the concrete assignment, exact input digest and worker fence. Atomic dispatch boundary, revocation and no replay; drain previous local workers before the replacement RPC is enabled. No migration apply performed.

- `20261214015000_objective_action_approvals.sql` — prepared only. Extend the existing artifact approval and delivery ledger with retained local objective/task identity, exact action binding and unique receiver receipt evidence. Reconciliation never authorizes retry. No migration apply performed.

- `20261214016000_hosted_plan_integrity.sql` — prepared only. Repair caller/root scope of optional 13000 plan ledger, use SHA-256 manifest/plan digests, require live independently released root evidence and append-only revisions. Default-off activation retained.

- `20261214017000_hosted_objective_lineage.sql` — prepared only. Extends the existing child dispatch ledger with deterministic root/node, exact consent/dependencies and atomic output reservations; adds pre-effect retained-source checks, metadata-only retained lineage and explicit exact-group deletion. Remove the legacy authenticated child submission grant; drain older workers and use compatible readers/writers. No change to single-flight hosted admission. Neither migration applied.

- `20261214018000_hosted_effect_capacity.sql` — prepared only. Immutable exact caller consent on newly queued hosted requests, dedicated operator-only time-limited revisioned outstanding-effect capacity policy for provider/model/workspace/user/account, atomic quota-claim and fenced pre-dispatch checks using the existing ledger, and caller-scoped read-only status. Defaults inactive and never changes one-in-flight admission. Requires 17000 and the existing free-only scoped quota/receipt contracts. No migration or policy activation performed.

- `20261214019000_gemini_consent_boundary.sql` — requires explicit, manifest-bound user consent at the final hosted Gemini effect boundary even when operator capacity controls are disabled; revokes legacy direct write RPCs and restricts the old turn RPC to read-only thread pagination.
- `20261214020000_hosted_sibling_admission.sql` — prepares a default-off, operator-only two-sibling batch policy with exact per-child consent, transaction-bound enqueue authorization, shared root output budget, per-scope effect capacity, durable sibling lineage and independent receipts. No migration was applied.

- `20261214021000_local_mixed_objective.sql` — prepared only. Private per-node grants and receipts reuse durable local jobs, scoped activity and the existing worker fence. Requires the preceding bound grant and checkpoint migrations; upgrade all readers and workers together. No migration application performed.

- `20261214022000_external_action_adapters.sql` — prepared only. Extends the existing artifact dispatch ledger with fixed action kinds and operator-only expiring registration revisions, preserves legacy binding digests and one-effect uniqueness, computes the objective binding in the original insert, and splits legacy and new effect claims so old workers cannot send new effects. Requires 15000; no migration applied.

- `20261214023000_hosted_objective_token_budget.sql` — prepared only. Anchors shared input/total ceilings to a retained root and its original scoped reservation; checks claims and pre-effect dispatch using existing quota/receipt accounting, including conservative unsettled charges. Exposes actor/workspace-scoped budget status. Requires prior hosted lineage, capacity, consent and sibling migrations. No migration applied.

- `20261214024000_mixed_distributed_specialists.sql` — prepared only. Extends existing specialist lease publication and completion checks for immutable mixed graphs; tools remain on the separate one-use permission ledger. Requires mixed graph and specialist lease migrations.
- `20261214025000_retained_local_recovery.sql` — prepared only. Exact receipt-bound retained evidence copy to a fresh local objective with source locks, current actor/workspace release, explicit digest consent, prefix verification and ordinary durable admission. Requires retained hosted lineage. No migrations applied.

- `20261214026000_hosted_sibling_headroom.sql` — prepared only. Restrictive five-scope headroom check for optional paired admission. Depends on the prepared sibling and capacity policies. Source repair to 20000 fixes its SQL dollar delimiter before any application. No migration applied.

- `20261214027000_scheduled_outcome_conditions.sql` — prepared only. Adds typed conditions and explicit skipped receipts to existing bounded branch scheduling. Depends on 163000 and the retained local result contract. No application.

- `20261214028000_private_media_formats.sql` — prepared only. Adds private BMP, AIFF and MOV slots and version-bound AIFF speech submission to the existing media library and durable speech functions, preserving original access and retention.
- `20261214029000_objective_aggregate_caps.sql` — prepared only. Restricts the existing shared hosted budget to optional immutable caller input/total ceilings, without increasing any independently reserved quota. No migrations applied.

- `20261214030000_bound_local_model_route.sql` — prepared only. Persists the first fenced local route, retains legacy/unbound history, binds the specialist assignment and filters reservation by registered alias and inventory digest. Requires prior local checkpoint, grants and specialist migrations. Upgrade registered model listeners and all consumers together.
- `20261214031000_specialist_dispatch_fence.sql` — prepared only. Rechecks the exact specialist claim, root lease, context and expiry at the final pre-dispatch boundary. No application.

- `20261214032000_private_media_renders.sql` — prepared only. Dedicated one-node render admission, caller-scoped lifecycle, fenced workflow checkpoints, digest-validated small artifacts, erase and 24-hour cleanup. Depends on existing durable workflow and progress migrations. Ordinary workflow catalog and history exclude private renders.
- `20261214033000_registered_local_claim.sql` — prepared only. Shares the existing durable lease transition with a registered-only scope/route filter and atomic first route binding. Requires the prior local run and registered route migrations. Legacy claim cannot select a registered-bound local run. Migration 30000's SQL function delimiter was corrected before application. No migrations applied.

## Source inventory continuation · 2026-12-15

The source directory remains authoritative. The following inventory continues the earlier prepared list; historical names and SQL are preserved. Both66000 entries intentionally remain at their original filenames. Target-specific offline staging reserves15000100 for the history-selected copy; it is not an unrelated source migration. No database history or migration replay was inspected or executed during this source continuation.

| Source migration | Status |
| --- | --- |
| `20261214034000_route_decisions.sql` | Prepared source; not applied in this continuation |
| `20261214035000_neural_media.sql` | Prepared source; not applied in this continuation |
| `20261214036000_compute_capacity.sql` | Prepared source; not applied in this continuation |
| `20261214037000_route_readiness.sql` | Prepared source; not applied in this continuation |
| `20261214038000_workspace_billing.sql` | Prepared source; not applied in this continuation |
| `20261214039000_template_installations.sql` | Prepared source; not applied in this continuation |
| `20261214040000_hosted_budget_repair.sql` | Prepared source; not applied in this continuation |
| `20261214041000_shared_route_roots.sql` | Prepared source; not applied in this continuation |
| `20261214042000_private_formats_repair.sql` | Prepared source; not applied in this continuation |
| `20261214043000_private_vision.sql` | Prepared source; not applied in this continuation |
| `20261214044000_route_stop.sql` | Prepared source; not applied in this continuation |
| `20261214045000_compute_occupancy.sql` | Prepared source; not applied in this continuation |
| `20261214046000_scheduled_route_release.sql` | Prepared source; not applied in this continuation |
| `20261214047000_reviewed_turns.sql` | Prepared source; not applied in this continuation |
| `20261214048000_gemini_queue_scope.sql` | Prepared source; not applied in this continuation |
| `20261214049000_loaded_model_context.sql` | Prepared source; not applied in this continuation |
| `20261214050000_route_fan_in.sql` | Prepared source; not applied in this continuation |
| `20261214051000_private_media_transforms.sql` | Prepared source; not applied in this continuation |
| `20261214052000_media_provenance.sql` | Prepared source; not applied in this continuation |
| `20261214053000_worker_pressure.sql` | Prepared source; not applied in this continuation |
| `20261214054000_media_captions.sql` | Prepared source; not applied in this continuation |
| `20261214054001_hosted_objective_budget_guard_compat.sql` | Prepared source; not applied in this continuation |
| `20261214055000_context_profile_binding.sql` | Prepared source; not applied in this continuation |
| `20261214056000_timed_caption_artifacts.sql` | Prepared source; not applied in this continuation |
| `20261214057000_reviewed_route_graph.sql` | Prepared source; not applied in this continuation |
| `20261214058000_provider_readiness_metrics.sql` | Prepared source; not applied in this continuation |
| `20261214059000_sequential_route_graph.sql` | Prepared source; not applied in this continuation |
| `20261214060000_local_prompt_token_reservations.sql` | Prepared source; not applied in this continuation |
| `20261214061000_specialist_prompt_dispatch.sql` | Prepared source; not applied in this continuation |
| `20261214062000_gemini_token_count_evidence.sql` | Prepared source; not applied in this continuation |
| `20261214063000_adaptive_route_dependencies.sql` | Prepared source; not applied in this continuation |
| `20261214064000_general_adaptive_route_graph.sql` | Prepared source; not applied in this continuation |
| `20261214064100_route_admission_column_safe.sql` | Prepared source; not applied in this continuation |
| `20261214064200_graph_peer_bound.sql` | Prepared source; not applied in this continuation |
| `20261214065000_graph_tool_knowledge_nodes.sql` | Prepared source; not applied in this continuation |
| `20261214065100_graph_partial_synthesis.sql` | Prepared source; not applied in this continuation |
| `20261214066000_gemini_credential_verification.sql` | Prepared source; not applied in this continuation |
| `20261214066000_graph_media_nodes.sql` | Prepared source; not applied in this continuation |
| `20261215000200_graph_operation_admission.sql` | Prepared source; not applied in this continuation |
| `20261215000300_graph_dispatch_projection.sql` | Prepared source; not applied in this continuation |
| `20261215000400_graph_auto_advancement.sql` | Prepared source; not applied in this continuation |
| `20261215000500_graph_control_lifecycle.sql` | Prepared source; not applied in this continuation |
| `20261215000600_graph_media_authorization.sql` | Prepared source; not applied in this continuation |
| `20261215000700_gemini_count_contract_repair.sql` | Prepared source; not applied in this continuation |
| `20261215000800_specialist_prompt_reauthorization.sql` | Prepared source; not applied in this continuation |
| `20261215000900_graph_model_authorization.sql` | Prepared source; not applied in this continuation |
| `20261215001000_caption_revisions.sql` | Prepared source; not applied in this continuation |
| `20261215001100_adaptive_graph_revisions.sql` | Prepared source; not applied in this continuation |
| `20261215001200_root_resource_attribution.sql` | Prepared source; not applied in this continuation |

Migrations15000600–15001200 and exact historical61000/62000 offline-copy repairs are described in [GRAPH_AUTHORIZATION_AND_RESOURCES.md](migration/GRAPH_AUTHORIZATION_AND_RESOURCES.md). The existing [66000 reconciliation procedure](migration/MIGRATION_66000_RECONCILIATION.md) remains mandatory. Runtime/migration acceptance, activation and deployment remain pending; older operational instructions in this document do not override the current implementation-only policy.

- `20261215001300_workspace_entitlements.sql` — prepared only. Immutable typed entitlement definitions and subscription lifecycle reuse existing billing records; authoritative admission/claim/dispatch and seat/member restrictions retain read/cancel/settlement access. Conservative resource counters extend the existing execution-day ledger. Depends on012 and earlier billing, graph, local token, Gemini quota and compute contracts. No migration was applied. See [workspace entitlements](migration/WORKSPACE_ENTITLEMENTS.md).


### 20261215001400 — bounded PCM caption chunks

`20261215001400_longform_media_chunks.sql` depends on006–013. It adds exact aggregate authorization, immutable PCM ranges, fenced private chunk attempts/checkpoints, all-range canonical publication, private progress/export and retained conservative accounting to the existing neural job. Original migrations, both66000 implementations and reserved staging15000100 remain unchanged. Source prepared; no replay or hosted application. See [the contract](migration/LONGFORM_MEDIA_CONTINUATION.md).


### 20261215001500 — private graph observation

`20261215001500_private_graph_observability.sql` adds only the service-scoped observation RPC over current graph/resource/revision/entitlement projections. It returns bounded enum/boolean/count data without tenant or execution identities. It retains existing receipt-derived reconciliation in the shared graph projection; it cannot create grants or admissions. Source prepared after014; no migration replay or hosted application.


### 20261215001600 — marketplace governance

`20261215001600_marketplace_governance.sql` reuses library versions, template installs and events for exact compatibility/review manifests, command receipts, publication/sharing/governance history and current audience checks. Depends on existing library/template/project ledgers, graph canonical digests and013 entitlement definitions. Source prepared; no replay or hosted application. The later017–026 inventory below supersedes the historical017/018 reservation note. Original migration history remains unchanged.


## Prepared continuation inventory through026 · 2026-12-15

All entries below are source only. No replay, database validation or local/hosted
application was performed in this continuation. Dependencies include all earlier
source contracts through the preceding version; target-specific staging still
uses `scripts/stage_migrations.py` and the existing66000 reconciliation record.
Both original66000 files and reserved staging identity15000100 remain intact.

| Source file | Implemented contract |
| --- | --- |
| `20261215001700_video_intervals.sql` | Bounded immutable video intervals, source-linked summaries and private checkpoint receipts. |
| `20261215001800_capability_policy_visibility.sql` | Caller/workspace policy-aware capability availability without authorization creation. |
| `20261215001900_connector_lifecycle_registry.sql` | Concrete connector lifecycle, scoped synchronization grants and immutable connection revisions. |
| `20261215002000_retained_graph_observability.sql` | Retained unsettled graph cohort counts, bounded private detail and conservative accounting. |
| `20261215002100_caption_regeneration.sql` | Independently generated same-source caption reviews and immutable adoption receipts. |
| `20261215002200_managed_model_training.sql` | Exact managed training admission, process/resource fences, checkpoint/promotion history. |
| `20261215002300_internal_invoice_adjustments.sql` | Append-only internal adjustments/reversals and exact invoice lifecycle review, without payments. |
| `20261215002400_knowledge_lifecycle.sql` | Immutable source/chunk publication, current-source citations and scoped retention/forget recovery. |
| `20261215002500_semantic_artifact_attestation.sql` | Exact semantic artifact, loaded tokenizer, request and vector publication evidence. |
| `20261215002600_longform_pcm_streaming.sql` | Independently authorized bounded PCM spooling/chunks, one-attempt checkpoints and per-parent larger caption limits. |

026 reuses014 chunk ledgers and021 caption provenance rather than creating a
second queue or rewriting older media grants. Its exact source/window/resource
contracts are documented in
[migration/STREAMING_PCM_CAPTIONS.md](migration/STREAMING_PCM_CAPTIONS.md).
027 is reserved for the concurrent graph outcome/recovery source increment;
its presence in a working checkout does not establish delivery or application.


### 20261215002700 — graph outcome and retained attempt recovery

`20261215002700_graph_outcome_recovery.sql` replaces the existing dependency,
uncertainty and fair-scan projections, extends existing route roots with bounded
append-only content-free attempt tombstones, and preserves missing-proof
uncertainty through retention. It depends on the005/006/009/011/012/013/014/017
contracts and preserves018's outer capability-policy observation wrapper;
026 uses the same media chunk process-release evidence. No replacement queue or
resource ledger is introduced. Source prepared only; not replayed or applied.
See [graph outcome recovery](migration/GRAPH_OUTCOME_RECOVERY.md).

028 project task dependencies and029 final-synthesis successor identity are
reserved for separately owned source increments. Neither reservation means the
source has been delivered, accepted at runtime or applied to a database.


### 20261215002800 — project task prerequisites

`20261215002800_project_task_dependencies.sql` extends existing project tasks,
board revision and immutable audit command receipts. It enforces bounded,
same-board, acyclic prerequisite sets, transitive readiness, safe reopening and
discard, exact current actor/revision/consent and idempotent command identity.
No execution authority or scheduler is added. Existing retention can leave
unavailable prerequisite IDs visible; authorized repair must be explicit.
[Source and client contract](migration/PROJECT_TASK_DEPENDENCIES.md).
The forward migration depends on existing board and artifact-proposal contracts;
it is prepared only. No migration was applied or replayed. All prior identities,
including both66000 originals and reserved15000100 staging, remain unchanged.

## Queued sandbox permissions

On PR #90, stage `20261216018900_aai_queued_grants.sql` after 18800.
Drain pending and active team runs before upgrading. Existing requests have
no recorded grant set and cannot issue further sandbox calls. Keep their
outcomes for review. Apply SQL before the worker and Core API, and reload
the PostgREST schema cache. The reviewed RPC overloads compare all relevant
expiry instants, including optional grants. Legacy submissions also record
the set present at admission. A grant issued or renewed later cannot expand
that request. Reverting clients leaves the database dispatch guard intact.
Pause dispatch if rolling back the worker. No hosted changes were made.

## Optional tool recovery

Stage `20261216019000_optional_tool_recovery.sql` after 18900. Deploy
compatible Core readers first. The migration replaces only the private
proposal function. It preserves previous links, forbids chains, and
requires every copied step to lack a dispatch marker. Existing steps
keep their original requirement flags. The new draft needs a separate
save confirmation, permission review and queue confirmation.

## Dispatch slot measurements

Stage `20261216019100_aai_dispatch_occupancy.sql` after 19000. The existing
admission trigger stores the live slot limit and reservation count on
each new dispatch. Null pairs preserve older markers. Only complete
measurements for the reviewed attempt appear in the owner response.
Rolling back the reader leaves the capacity guard in place.

## Verified knowledge excerpts

Stage `20261216019200_reviewed_source_ranges.sql` after 19100. Existing
private document and memory readers verify the complete source and
the chosen range under shared locks. Compaction saves now recheck
prefixes individually and complete assignments by group. The migration
adds no RPC, grant or data backfill. Older proposals with escape-heavy
text may need a new review because Core now budgets JSON escapes.

## Assigned evidence measurements

Stage `20261216019300_assigned_evidence_measurements.sql` after 19200.
The private grouping function adds the ordered source positions and
serialized fragment size for each destination to the existing preview.
The coordinator input and digest stay unchanged. Existing readers can
ignore this metadata. Core rechecks any measured assignments on launch.
A reader that can no longer obtain a saved measurement requires a new
review. No public function, grant or historical payload changes.

## Group limit review

Stage `20261216019400_group_limit_review.sql` after 19300. The existing
authenticated knowledge preview can return a review-only response for
assigned documents and memories. It resolves each group under the same
caller, checks later references after a size failure, and returns positions
with a size or an overflow flag. There is no input or digest in this
response. Older readers reject it. Other failures propagate. The private
admission resolver, grants, historical rows and public signature stay
unchanged. No hosted migration has been applied.

## Direct objective answers

Stage `20261216019500_objective_direct_result.sql` after 19400. The
authenticated `objective_direct_result` function reads an owner's retained
answer for the accepted proposal and intake version. It excludes team
graphs and interpretation, reuses the route release checks and verifies
the full answer against the digest. Gemini uses its existing zero-cost
receipt projection. The function stores no copy. Prior clients continue
using the original objective RPC. Core can omit the additional read to
roll back independently. No hosted migration was applied.
