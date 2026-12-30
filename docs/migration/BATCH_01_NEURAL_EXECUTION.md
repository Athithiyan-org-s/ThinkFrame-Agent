# Batch 01 — Neural execution and independent resource release

Authoritative source completion checkpoint, 17 December 2026 (IST). Earlier unit records remain as implementation history. PR #90 remains the only integration target; branch `feat/thinkframe-autonomous-integration`, base `Develop`.

- User checkpoint: `dc02fdd7b146da3718de26ba9813af6d6960b993` (Unit 091).
- Actual remote starting HEAD: `48ede16f320ce080fd786a2a1e442496f4d6bf24` (concurrent Unit 092).
- Last independently fetched functional HEAD: `440091e621029400143bcc1ffddcfb09544026b4` (Unit 102).
- Unit 101 documentation checkpoint: `c01a5111fc5f413cc9924ded76517d9dc82e1dee`. Unit 103 updates this authoritative checkpoint after Unit 102; its Git identity is the commit containing this file. Resume from the latest remote branch HEAD (fetch first), not a detached commit or the older supplied checkpoint.
- Batch 01 Part 3 start: `957055d49ba43affbe63f8ae0703cc7e4e64431a` (Unit 103).
- Batch 01 Part 3 confirmed functional HEAD: `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf` (Unit 119). Unit 120 records the completion checkpoint in this file.
- Source completion: **23/23 (100%)**, 0 partial, 0 pending, 0 wholly blocked. Runtime acceptance and database validation were outside the owner's implementation-only scope.

## Delivered source and documentation commits

| Unit | Remote SHA | Source scope |
| --- | --- | --- |
| 093 | `a4781a0ed2c10c39ec0a8c8fd6fc447233d8de7d` | Checkpoint receipts and publication fencing |
| 094 | `e8b432afd33acc360b56b4841cedfbb9e94e3711` | Independent delegated speech receipts and retained CPU allocations |
| 095 | `01fb030d9f5fc0be91afe6f88441bb0a10178b91` | Restricted release reconciliation and receipt recovery |
| 096 | `fc8f55e607155a6865698dc2a4efa8cc9037fd45` | Shared private execution projections and worker pressure |
| 097 | `2dd676d62b20b55027f78753eb0ee2f0371da6ab` | Five application surfaces and maintenance mounts |
| 098 | `0ea1f1a7011266cda358ca8dd034aa45e0ec6e53` | Restore complete Python source after connector truncation |
| 099 | `e86ea19e877218f406ac5c8181c33271d53dd269` | Fresh standalone replacement authorization and five-client review controls |
| 100 | `2bb9456a93a745cc4d5d12001e3e65bcd7613d56` | Termination intent and erased execution history |
| 101 | `c01a5111fc5f413cc9924ded76517d9dc82e1dee` | Synchronize the 23-item checklist, inventories and continuation records |
| 102 | `440091e621029400143bcc1ffddcfb09544026b4` | Retained graph-hold fencing and exact graph revision receipt binding |

Unit 097's initial connector upload truncated `apps/core-api/web_ai.py`; Unit 098 restored the exact complete intended blob, and the remote Git tree was matched against the preserved local tree. Units 099 and 100 were published only after the exact intended tree matched. Unit 100's branch delivery was independently fetched after publication even though the PR metadata initially lagged.

## Persistent checklist (original 23 requirements)

1. [x] **Durable single-invocation dispatch** — 20261215003200, Units 089/091/092; 099 requires a new job rather than replay.
2. [x] **Attempt-bound dispatch identity** — Unit 091 `dc02fdd7b146da3718de26ba9813af6d6960b993`; 092, 093 and 094 include dispatch, fence, exact request and checkpoint/speech identity.
3. [x] **Process lifecycle supervision** — Units 092–094 and 099: network-disconnected primary supervision, separate speech process group, bounded cleanup and generation-specific evidence.
4. [x] **Confirmed process reaping** — Units 092–094 and 099: group reaping, receipt callback after cleanup, no receipt on uncertain reaping; no broker boolean is proof.
5. [x] **Legacy publication bypass prevention** — Unit 089 migration `20261216002800_neural_publication_boundary.sql`; 092–094 require signed matching evidence on settlement/checkpoint transition.
6. [x] **GitHub delivery confirmed** — The existing PR branch independently includes Units 089–119. Unit 120 is the documentation checkpoint containing this checklist.
7. [x] **Existing neural implementation reconciliation** — Units 105, 109, 113, 114 reconcile current and retained historical evidence through the existing restricted service boundary. A signed no-start or definitive absence of signed admission carries a distinct classification. The operator can record irretrievable evidence loss while retaining unresolved holds.
8. [x] **Cancellation and shutdown propagation** — Units 106, 113, 115, 116, 119 bind primary and delegated supervisor release, classify local interruptions, persist independent broker authority changes, recheck entitlement in flight, and retain exact receipts across disconnect, shutdown and late spawn collection.
9. [x] **Conservative CPU allocation retention** — 090 primary CPU holds, 094 separate delegated CPU holds and independent receipt-only release; CPU conflicts fail closed. Backfill only surviving identifiable evidence; pre-ledger missing execution history is not synthesized.
10. [x] **Conservative GPU allocation retention** — 090 persistent GPU holds; 092–094 authenticate exact primary release independently of publication. Expired lease and erased job do not release retained holds.
11. [x] **Uncertain dispatch recovery** — Units 105, 109, 113, 114 provide bounded independent spool import, safe delegated no-start sealing, recoverable classification and authorized evidence-loss decisions. Missing authenticated proof remains quarantined. No earlier release evidence is synthesized.
12. [x] **Attempt-bound settlement** — Units 104, 107, 108, 112, 114, 115, 118 settle exact dispatches with signed evidence and bind graph successor grants and reservations to distinct durable jobs. Root scope retains previous processing expenditure, separately reports occupancy and measured supervisor duration, accounts for published storage, and counts reused checkpoints without charging a new execution.
13. [x] **Authorization and source fencing** — Units 104, 108, 111, 113, 116, 118, 119 bind current owner, graph revision, entitlement, retained source/version, route, grant, worker fence and deadlines through review, admission, transfer, computation and publication. Old grant and old output identities cannot authorize a new execution.
14. [x] **Artifact publication integrity** — Units 107, 108, 112, 118, 119 require signed process and source evidence for new final publication, retain independent speech release, and aggregate exact retained checkpoint provenance under current authorization. Existing terminal digests and predecessor artifacts are preserved.
15. [x] **Documentation synchronization** — Units 101, 103 and 120 synchronize the roadmap pair, prompt checklist, AAI register, technology stack, continuation records, lifecycle, observability and inventory. This is the authoritative 23-item checklist.
16. [x] **Safe replacement execution** — Unit 099 standalone review and Units 104, 107, 111, 112, 118 graph review implement exact acceptance, rejection, supersession, expiration, fresh grants, atomic unique admission, prior consumption and retained checkpoint reuse. A new grant can select changed deployment and source values for a fresh computation. Reusing a checkpoint requires identical input, deployment and execution contract.
17. [x] **Next.js integration** — Units 097, 099, 100, 104, 111, 117 include standalone review, graph proposal preview and rejection, lifecycle, blocker presentation and erased history.
18. [x] **Python compatibility integration** — Units 097–100, 104, 111, 117 integrate authenticated and CSRF-bound lifecycle, graph review/rejection and blocker presentation in the existing compatibility profile.
19. [x] **Tauri integration** — Units 097, 099, 100, 104, 111, 117 integrate the existing Rust-owned session path with both replacement reviews, rejection and lifecycle/provenance presentation.
20. [x] **SwiftUI integration** — Units 097, 099, 100, 104, 111, 117 integrate native actor/workspace-bound both replacement reviews, rejection, lifecycle and blocker presentation.
21. [x] **Jetpack Compose integration** — Units 097, 099, 100, 104, 111, 117 integrate the secure-session workflow with both replacement reviews, rejection, lifecycle and blocker presentation.
22. [x] **Private operational observability** — Units 096, 110, 111, 116, 117, 118 maintain private complete release counts and classify one primary replacement blocker per candidate, with unavailable evaluation separated from review and known denial. Operation, reservation and duration totals exclude sampled-detail truncation.
23. [x] **Migration reconciliation** — Unit 119 branch has 239 tracked SQL files. Appended 03900–05400 only. Both 66000 originals, the reserved 15000100 staging identity, and historical governance and synthesis migrations remain intact.

## Forward migrations prepared

- `supabase/migrations/20261216003200_neural_checkpoint_receipts.sql`
- `supabase/migrations/20261216003300_neural_delegated_speech_release.sql`
- `supabase/migrations/20261216003400_neural_release_reconciliation.sql`
- `supabase/migrations/20261216003500_neural_execution_projection.sql`
- `supabase/migrations/20261216003600_neural_safe_replacement.sql`
- `supabase/migrations/20261216003700_neural_termination_history.sql`
- `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql`

The migration source directory contains 223 tracked SQL files at Unit 102. Historical duplicate 66000 implementations remain side by side; the approved history-aware staging procedure remains authoritative. Historical reserved identities for synthesis and governance were delivered under 20261216000900 and 20261216000700: do not recreate them. Unit 090's 02900 and Unit 091's 03000 are existing migrations, not new copies.

## Operational activation dependencies (not activated)

- Separately provision 32-byte hex signing keys for primary and speech supervisors and corresponding Vault entries `thinkframe_neural_supervisor_receipt` and `thinkframe_speech_supervisor_receipt`. Mount only in the respective supervisor service; never in the broker. Preserve durable exclusive dispatch markers and receipt spools with secure permissions; the maintenance and broker paths receive read-only access. Trusted child/runtime isolation and host process/secret custody must be established by the operator before activation.
- Upgrade SQL and matching broker/supervisor/application source as a coordinated, independently approved rollout; previous receiptless attempts cannot be released based on lease expiry, a missing socket, or a service restart. No keys, infrastructure, models or services were provisioned.
- Private maintenance `/internal/neural/releases` and detail/decision routes require current dedicated reconciliation authorization. Operator retain/confirm decisions never substitute for signed release. Confirmation imports primary and independent speech spool evidence in order; when evidence is missing, holds remain.
- Standalone and graph replacement use separate reviewed grant paths. Unresolved predecessors, exhausted budgets and revoked or unavailable source/operation authority continue to block execution.
- Erased history exposes at most 20 minimal metadata records for retained caller-bound durable rows. A fully deleted durable row has no reliable caller binding and remains operator-only. Missing projection is reported as unavailable, not zero.
- Runtime acceptance, external activation, and production deployment: **pending / not performed**. Owner implementation-only policy: no tests added/modified/executed, builds, lint, formatting checks, type checks, browser validation, database validation, migration replay or manual CI inspection. Existing automated safeguards unchanged.

## Historical Unit 103 resume checkpoint

Start Unit 104 after fetching the latest PR #90 branch. First extend the existing reviewed immutable graph-revision successor architecture with a neural-attempt-specific replacement lineage and exact review; require authenticated previous release, definitive classification, current revision, fresh grants, current entitlement, available aggregate objective budget and device capacity before any new execution. Preserve historical attempt identity and prevent old receipt/artifact reuse. Then reconcile independent supervisor termination reason/receipt import across every cancellation and shutdown route, remaining historical settlement/publication evidence, and refresh this checklist only against actual source. No graph replacement may be enabled solely by an operator release decision.

## Exact changed files, Units 093–103

Functional source (including forward SQL):

- `apps/core-api/graph_routing.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/longform_worker.py`
- `apps/core-api/maintenance_api.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/ops_dashboard.py`
- `apps/core-api/streaming_caption_worker.py`
- `apps/core-api/video_interval_worker.py`
- `apps/core-api/web_ai.py`
- `apps/core-api/web_media.py`
- `apps/core-api/worker_observability.py`
- `apps/web/src/components/app-shell/neural-execution-status.tsx`
- `apps/web/src/components/app-shell/neural-panel.tsx`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `apps/web/src/lib/workflows.ts`
- `compose.neural.yaml`
- `compose.speech.yaml`
- `infra/terraform/local/neural.tf`
- `infra/terraform/local/speech.tf`
- `infra/terraform/local/variables.tf`
- `native/android/app/src/main/java/com/thinkframe/mobile/NeuralMedia.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/NeuralMedia.swift`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/desktop/src/workspace.ts`
- `services/model-training/Dockerfile.inference`
- `services/model-training/Dockerfile.neural`
- `services/model-training/neural.py`
- `services/model-training/neural_process.py`
- `services/model-training/neural_receipts.py`
- `services/model-training/speech.py`
- `services/model-training/speech_receipts.py`
- `supabase/migrations/20261216003200_neural_checkpoint_receipts.sql`
- `supabase/migrations/20261216003300_neural_delegated_speech_release.sql`
- `supabase/migrations/20261216003400_neural_release_reconciliation.sql`
- `supabase/migrations/20261216003500_neural_execution_projection.sql`
- `supabase/migrations/20261216003600_neural_safe_replacement.sql`
- `supabase/migrations/20261216003700_neural_termination_history.sql`
- `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql`

Documentation:

- `docs/ROADMAP.md`
- `docs/roadmap.md`
- `docs/PROMPT-STAGE-CHECKLIST.md`
- `docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md`
- `docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md`
- `docs/migration/INTEGRATION_IMPLEMENTATION.md`
- `docs/migration/CONTINUATION_FILES.md`
- `docs/migration/GRAPH_OPERATION_CONTINUATION.md`
- `docs/operations/NEURAL_PROCESS_LIFECYCLE.md`
- `docs/operations/GRAPH_OBSERVABILITY.md`
- `docs/audit/repository-inventory.md`
- `docs/migration/MIGRATION_66000_RECONCILIATION.md`
- `docs/migration/BATCH_01_NEURAL_EXECUTION.md`


## Part 3 source completion and acceptance criteria

- **07 and 11. Historical and uncertain recovery.** Exact retained holds can be classified and independently settled through authenticated receipts, or through the post-cutover no-admission evidence. Older receiptless, abolished or erased evidence remains distinguishable from a definitive stop. The private operator can attest evidence loss without clearing an unresolved allocation.
- **08. Cancellation and shutdown.** Existing node, branch, root and job cancellation feed the in-flight authority monitor. Current membership, entitlement, grant, source and deadline checks stop unauthorized progression. The supervisor signs what it observed after reaping, while broker intent remains separate. Subsequent workers and restricted maintenance can import either authority's persisted receipt.
- **12. Attempt-bound settlement.** Failed graph execution can settle without artifact publication. Root limits still account for attempted execution, delegated CPU, storage, coordination and unfunded reservations. Supervisor duration and hold occupancy have separate ledger lines. Reuse has a provenance line and no second compute charge for that interval.
- **13 and 14. Authorization and publication.** Newly issued supervisor admission authenticates exact deployment, source bytes, attempt, graph and allocations. Publication rechecks current authorization, retention, grant, worker fence, deadline, signed completion and output digest. Compatible retained checkpoints remain referenced by original job, dispatch and receipts, including across later successor revisions.
- **16. Safe replacement.** Owner-selected graph proposals bind exact predecessor evidence and current observation. Approval, rejection and stale review are recorded by the existing revision and audit ledgers. Accepted revisions still require fresh exact media authorization and atomic resource admission. The predecessor's authentic execution revision survives unrelated plan revisions. Continued checkpoints require identical reviewed inputs and contract.

## Activation and historical boundaries

- Provision independent 32-byte hex supervisor keys through the approved secret file references and matching Vault entries `thinkframe_neural_supervisor_receipt` and `thinkframe_speech_supervisor_receipt`. Both supervisors and the broker must use the signed-admission protocol during the coordinated rollout.
- Keep the existing durable, protected primary and delegated receipt spools mounted and readable by the authorized recovery process. Spool saturation closes new supervisor admissions. Retention and capacity management remain operational responsibilities. Signed monotonic duration measures the supervised execution window. Hardware utilization remains separately unreported by the root ledger.
- Historical attempts with no authenticated release or definitive post-cutover prevention remain unresolved. The historical classifier does not restore erased prompts, media, grants or artifacts, and it cannot reconstruct ownership of evidence erased before ledger capture.
- Source delivery complete. Historical data reconciliation remains evidence-dependent. External services, keys, migrations, runtime acceptance and production deployment were outside this source delivery. No owner-prohibited validation or manual CI inspection was performed.

## Part 3 delivered units

| Unit | Confirmed remote SHA | Source |
| --- | --- | --- |
| 104 | `ba2906cfcf7f3f88ff9860dfde2cea2c1620e66d` | review and fence graph-bound neural successors |
| 105 | `c1cf91caa946c2b48069951cf34e1d9e6a6268c0` | recover independent supervisor receipts after broker loss |
| 106 | `9043cdcb394c5fb73ffd7f08616f22eed5aae0e7` | authenticate neural interruptions and recover late-spawn release evidence |
| 107 | `3bb5a38e4ef224d3340459236b4655fd1495c9d9` | reuse retained authenticated checkpoints in reviewed graph successors |
| 108 | `1b9107d7f5dcfe384bf6a3a6665f379cdea50b3e` | bind signed source evidence to attempt publication |
| 109 | `897393b90703f2e7f1ed9160a80849277742c233` | distinguish unrecoverable historical evidence from confirmed release |
| 110 | `0e191b2c698798af646698d1769b7e1d7c44553d` | count authoritative replacement blockers without double-counting |
| 111 | `5cfd90c20283d5563412f4c5dec49660206be0a3` | allow exact graph neural proposal rejection across all clients |
| 112 | `dd06c76c5a37463bb484cf3a18272dca619f12b3` | preserve original checkpoint identity across successor chains |
| 113 | `a7896f74747bbe1e03a2aea858c5c4d130818fad` | authenticate supervisor admission and recover unissued dispatches |
| 114 | `ef1e9c8b1d7e70dcfb517769a0c1060fa82d170f` | settle prevented dispatches without manufacturing process receipts |
| 115 | `ca178559dc30a3e20f2ce15719c094d961b4f2d0` | attribute signed neural duration and retained occupancy to the root ledger |
| 116 | `2f953138e0fca6fa27d44ebad080e5f91e9111b2` | correlate cancellation authority with dispatch-bound termination intent |
| 117 | `77f1dbc78bfb01ae93a34a3ba2ec3cb1c1a538a9` | project graph replacement eligibility and repair maintenance imports |
| 118 | `9d1a25943c14f7265a504afb73b0b4a817a3fc60` | bind successor admission to both reviewed and historical revisions |
| 119 | `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf` | enforce current entitlement throughout neural computation |
| 120 | Commit containing this checkpoint | Synchronize source completion and resume records |

## Part 3 forward migrations

- `supabase/migrations/20261216003900_reviewed_graph_neural_replacement.sql`
- `supabase/migrations/20261216004000_neural_receipt_recovery.sql`
- `supabase/migrations/20261216004100_neural_interruption_receipts.sql`
- `supabase/migrations/20261216004200_graph_neural_checkpoint_reuse.sql`
- `supabase/migrations/20261216004300_neural_publication_source_fencing.sql`
- `supabase/migrations/20261216004400_neural_historical_reconciliation.sql`
- `supabase/migrations/20261216004500_neural_replacement_observability.sql`
- `supabase/migrations/20261216004600_graph_neural_proposal_rejection.sql`
- `supabase/migrations/20261216004700_retained_neural_checkpoint_lineage.sql`
- `supabase/migrations/20261216004800_neural_authenticated_admission.sql`
- `supabase/migrations/20261216004900_neural_pretransfer_settlement.sql`
- `supabase/migrations/20261216005000_graph_neural_resource_attribution.sql`
- `supabase/migrations/20261216005100_neural_termination_authority.sql`
- `supabase/migrations/20261216005200_graph_neural_replacement_status.sql`
- `supabase/migrations/20261216005300_graph_neural_successor_exact_binding.sql`
- `supabase/migrations/20261216005400_neural_inflight_authority.sql`

Live source inventory at Unit 119: 239 tracked migration SQL files. Unit 092 remains `20261216003100_neural_supervisor_release.sql`. Both historical `20261214066000` SQL files and reserved staging identity `20261215000100` remain preserved under the existing history-aware staging procedure.

## Exact changed files, Units 104–120

- `apps/core-api/graph_adaptation.py`
- `apps/core-api/hybrid_routes.py`
- `apps/core-api/maintenance_api.py`
- `apps/core-api/neural_media.py`
- `apps/core-api/neural_receipt_recovery.py`
- `apps/core-api/neural_worker.py`
- `apps/core-api/offline_api.py`
- `apps/core-api/ops_dashboard.py`
- `apps/core-api/web_ai.py`
- `apps/core-api/worker_observability.py`
- `apps/web/src/app/api/ai/routes/route.ts`
- `apps/web/src/components/app-shell/graph-adaptation-panel.tsx`
- `apps/web/src/components/app-shell/route-chooser.tsx`
- `native/android/app/src/main/java/com/thinkframe/mobile/GraphAdaptation.kt`
- `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`
- `native/apple/Sources/GraphAdaptation.swift`
- `native/apple/Sources/ObjectiveRouting.swift`
- `native/desktop/src/workspace.ts`
- `services/model-training/neural.py`
- `services/model-training/neural_process.py`
- `services/model-training/neural_receipts.py`
- `services/model-training/speech.py`
- `services/model-training/speech_receipts.py`
- `supabase/migrations/20261216003900_reviewed_graph_neural_replacement.sql`
- `supabase/migrations/20261216004000_neural_receipt_recovery.sql`
- `supabase/migrations/20261216004100_neural_interruption_receipts.sql`
- `supabase/migrations/20261216004200_graph_neural_checkpoint_reuse.sql`
- `supabase/migrations/20261216004300_neural_publication_source_fencing.sql`
- `supabase/migrations/20261216004400_neural_historical_reconciliation.sql`
- `supabase/migrations/20261216004500_neural_replacement_observability.sql`
- `supabase/migrations/20261216004600_graph_neural_proposal_rejection.sql`
- `supabase/migrations/20261216004700_retained_neural_checkpoint_lineage.sql`
- `supabase/migrations/20261216004800_neural_authenticated_admission.sql`
- `supabase/migrations/20261216004900_neural_pretransfer_settlement.sql`
- `supabase/migrations/20261216005000_graph_neural_resource_attribution.sql`
- `supabase/migrations/20261216005100_neural_termination_authority.sql`
- `supabase/migrations/20261216005200_graph_neural_replacement_status.sql`
- `supabase/migrations/20261216005300_graph_neural_successor_exact_binding.sql`
- `supabase/migrations/20261216005400_neural_inflight_authority.sql`
- `docs/ROADMAP.md`
- `docs/roadmap.md`
- `docs/PROMPT-STAGE-CHECKLIST.md`
- `docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md`
- `docs/audit/repository-inventory.md`
- `docs/migration/CONTINUATION_FILES.md`
- `docs/migration/GRAPH_AUTHORIZATION_AND_RESOURCES.md`
- `docs/migration/GRAPH_OPERATION_CONTINUATION.md`
- `docs/migration/INTEGRATION_IMPLEMENTATION.md`
- `docs/migration/MIGRATION_66000_RECONCILIATION.md`
- `docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md`
- `docs/operations/GRAPH_OBSERVABILITY.md`
- `docs/operations/NEURAL_PROCESS_LIFECYCLE.md`
- `docs/migration/BATCH_01_NEURAL_EXECUTION.md`

## Current resume checkpoint

Batch 01 is source-complete at Unit 120. The functional branch checkpoint is `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf` (Unit 119), followed by the documentation commit containing this record. Fetch the current head of PR #90 on `feat/thinkframe-autonomous-integration` before resuming. **Batch 02 of 25 is the next assignment.** It remains unstarted.
