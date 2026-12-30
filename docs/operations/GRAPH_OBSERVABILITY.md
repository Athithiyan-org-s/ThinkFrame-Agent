# Private graph observations

The existing workflow worker can publish bounded graph observations through its existing authenticated loopback metrics listener. The existing private operations dashboard consumes those metrics and retains its bounded in-memory alerts and notification cooldown. This source does not enable telemetry, expose another endpoint to users, create a scheduler, send external notifications or provision infrastructure.

## Source contract

Migration `20261215001500_private_graph_observability.sql` introduced the service-only `worker_graph_observation` RPC. Prepared forward migration `20261215002000_retained_graph_observability.sql` extends that same RPC with the `thinkframe.operator-graph-observation.v2` coverage contract. The original migration is unchanged. The RPC reads the same current graph projection used by the applications, with current actor/workspace membership checks. It restores the caller's request identity after each sampled projection and on exceptional exits, including query cancellation. The operation cannot bind a plan, create a grant, admit a node or trigger a tool. The shared graph projection retains its existing idempotent media reconciliation from authenticated receipts; telemetry introduces no independent settlement decision or inference of process release.

The RPC returns only enum/boolean facts and aggregate quantities. It removes root/job/node identities, graph definitions, private prompts, source excerpts, artifact paths, model identities and credentials before the response leaves PostgreSQL. Python reuses the authoritative graph presentation rules to classify execution states; malformed or stale observations become unavailable telemetry.

`graph_observability.py`, `workflow_worker.py`, `durable_worker.py` and `worker_observability.py` connect the read to the existing worker. Sampling has its own three-second deadline and fifteen-second interval. Graph telemetry failure cannot block dispatch or erase the separate queue/readiness sample. Samples expire after forty-five seconds. Only the workflow exporter publishes `thinkframe_worker_graph_*` gauges, with fixed field names and no tenant labels.

## Coverage and meaning

The candidate set contains every retained bound graph created within the last twenty-four hours and every older retained bound graph with outstanding work. Outstanding work means an actual queued, running or reconciliation-required root/descendant/controller job; a local prompt reservation in `reserved`, `dispatched` or `uncertain`; a Gemini quota reservation in `reserved`, `claimed` or `ambiguous`; a media leg in `reserved` or `unresolved`; or the root's explicit historical-media uncertainty flag. A retained budget ceiling or cumulative resource charge alone does not establish that a process or provider request remains active.

The complete candidate counts and the selected root identities come from one PostgreSQL statement snapshot. The pass selects at most sixteen roots, first taking the oldest unsettled candidates and then the newest remaining recent candidates. Root identities stay inside PostgreSQL. The response reports these coverage quantities:

| Field | Meaning |
| --- | --- |
| `roots_total` | Complete count of recent bound graphs plus older unsettled bound graphs at the selection snapshot. |
| `recent_roots` | Bound graph roots from the last twenty-four hours. |
| `older_unsettled` | Older bound graph roots that retain at least one outstanding attempt, reservation or explicit media uncertainty marker. |
| `unsettled_total` | All candidate roots with outstanding work, including recent roots. |
| `sampled`, `sampled_unsettled`, `sampled_older` | Selected projections, with unsettled and older cohort counts; selection remains capped at sixteen. |
| `unavailable` | Selected roots whose current authorized graph projection could not be obtained. |
| `truncated` | More candidates exist than fit in the selected sample. |

The Python contract enforces `roots_total = recent_roots + older_unsettled` and the exact sampling bounds. Per-node state, root outcome and reservation-detail gauges still describe successfully obtained **sampled projections**. They are not complete fleet totals when the sample is truncated or a projection is unavailable. An expired, erased, inaccessible or concurrently changed graph remains counted in the candidate snapshot when its retained ledger evidence qualifies it, but its unavailable projection never becomes an empty successful graph. Counts can remain conservatively positive for a pass when normal authenticated reconciliation settles a receipt during projection.

Gemini ancestry includes retained child runs and the existing immutable objective-dispatch links. Exact graph admission digests also retain attribution to an outstanding quota row after its private request payload is erased. The observer never reconstructs an erased prompt, recreates a child or interprets an expired authorization as permission to execute. Fully erased graph roots are outside this retained-bound-graph projection; the separate provider-pressure metrics still report their retained provider reservations when those rows remain.

The dashboard shows:

- Node execution, dependency waits, resource waits, additional approval and independent receipt waits.
- Partial root outcomes, expiration, pending revision proposals and revoked grants.
- Retained unsettled local, Gemini and media reservations.
- Explicit uncertainty in historical media accounting.
- Complete counts of older unsettled graph roots, with a local operator warning that persists while their retained evidence remains outstanding.

Approval requests, revoked grants and pending proposals are ordinary governance states, not automatic failures. Uncertain effects, older unsettled work and resource waits use the existing operator-alert path. The dashboard marks incomplete detailed coverage explicitly. Missing, unavailable, truncated or invalid coverage never clears prior workflow alerts. Metrics never authorize a request or establish that a reservation can be refunded. Compute occupancy remains separate from measured hardware utilization, and independent provider usage remains separate from quota reservations; the optional hardware exporter is unchanged.

## Operational boundary

The existing metrics and operations token files, loopback binding, private access policy, bounds and cooldown remain in force. The matching forward migration and worker image are prerequisites for this expanded observation. A v1 response from migration015 does not prove coverage of older unsettled roots: the updated exporter rejects it as unavailable until the v2 contract is present. Missing migration or access is reported as unavailable; no fallback fabricates a zero count. Existing public/user RPC allowlists do not include this service-only observation. The new partial local-reservation index supports the retained-root predicate and does not change any reservation or settlement rule.

Source is prepared for the current continuation. Runtime acceptance, migration application, external activation and deployment remain pending. No tests, builds, formatting/type/lint checks, browser/database validation, migration replay or manual CI activity were performed.

## Graph recovery observability · 2026-12-15

Forward migration `20261215003100_graph_recovery_observability.sql` extends the existing 020 service-only observer using 027's authoritative root uncertainty predicate and retained attempt tombstones. Counts are derived in one statement snapshot. Older roots with unresolved historical proof, receipt uncertainty or retained provider holds remain in the complete candidate population. The v3 identity-free response adds complete reconciliation-required, older reconciliation-required and explicit history-unresolved counts; detailed node states and erased-attempt counts remain bounded samples. Erased historical execution is not treated as current execution or released evidence. The workflow exporter validates the v3 contract and the private operations dashboard shows a separate complete reconciliation alert. Older observer schemas fail closed rather than report missing coverage as zero. Source files: `apps/core-api/graph_observability.py`, `apps/core-api/ops_dashboard.py`. Applies to Phases 13/21, AAI-07/09 and S5/S8. No new execution ledger, scheduler, privilege, data disclosure, or authorization. Preserve 029 and 030 as independently recorded concurrent continuations; 031 follows 027 and does not replace those changes. Runtime acceptance and deployment pending; no verification commands, tests, builds, CI inspection or migration application performed.

### Current objective wait presentation (2026-12-15)

The shared graph read projection exposes bounded, overlapping `objective_waits` derived from authoritative current node states: dependencies, authorization, resources, and released-evidence waits. It does not replace `objective_state`, alter a grant, introduce a durable ledger, or infer eligibility. Settled and expired roots do not acquire new waiting states. Reconciliation still takes precedence for the root; separately waiting branches remain visible. The official Next.js dashboard, Python compatibility profile, Tauri, SwiftUI and Compose consume the same backend facts. Operator metrics expose per-reason **sampled** root counts, which can overlap and must not be summed as a complete candidate count. Source implementation only; no validation, migration application, or runtime acceptance. No migration required; concurrent 029/030 remain reserved.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](../migration/BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

Neural worker pressure now returns complete, statement-snapshot counts for active attempts, primary CPU/GPU and delegated speech holds, pending and missing receipts, uncertain/interrupted attempts, unresolved release, pending settlement, reconciliation, oldest unresolved hold age and non-live allocations blocking replacement. These count ledger facts, not hardware utilization. Missing or stale reads are unavailable. The operational observer has no recovery mutation authority; restricted maintenance lists a bounded 40-row detail sample with a separate complete total, and includes termination intent/erased-history metadata. Do not expose job identity in the metrics.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](../migration/BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](../migration/BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 intake and evaluation pressure

Migration `20261216005800_objective_planning_recovery.sql` adds identity-free pressure through the existing service-only `worker_pressure` RPC for `local_chat`. The 24-hour ledger describes received objectives, clarification, direct and team proposals, unavailable route and context evidence, resource and review blockers, and interrupted, failed and recovered planning evaluations. Duration covers completed retained evaluations. Blocker categories can overlap. Expired private proposal payloads are counted as unavailable evidence. The local exporter and operator dashboard treat missing or incomplete coverage as unavailable. Planning evaluation performs read-only route discovery and exact direct prompt measurement. It uses a short durable fence and bounded recovery, independently of execution admission.

## Batch 02 continuation through Unit 133

Objective planning metrics describe pre-execution evaluation and related private planning pressure. Existing graph execution, neural release and hold metrics remain independent. For unavailable proposal payloads or stale collection, use the reported coverage state.

[Batch 02 checklist and resume checkpoint](../migration/BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

Unit 141 adds the retained 24-hour hosted and graph planning cohort, route restrictions, uncertain admissions, graph revisions and budget pressure to the private observer. Missing or stale observations remain unavailable. Cohort counts can overlap and should not be summed.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](../migration/BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

08600 extends local worker pressure with 24-hour retained proposal counts and ambiguous intake counts. Categories overlap. Unsupported snapshots show missing coverage, never a fabricated zero.

[AAI-02 and AAI-03 evidence](../migration/BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.
