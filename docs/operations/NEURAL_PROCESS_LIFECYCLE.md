# Offline neural generator process lifecycle

The network-disconnected neural generator admits one child at a time. The
regular image, audio and video profiles and the streamed PCM child share the
same Linux supervisor. It launches only the fixed service entrypoints in their
own process groups and installs parent-death protection before computation.
The video encoder inherits that process group and uses the existing pinned
FFmpeg binary. CPU, CUDA, model, artifact and media limits still come from the
registered deployment and approved operation.

IPC input remains capped at 5,700,000 bytes. Child output is read incrementally
and capped at 524,288 bytes, or 16,384 bytes for PCM. The five-second spawn
ceiling and five-second cleanup interval fit within the existing 230-second
single-invocation or 100-second PCM envelope. The existing broker can close
sooner when its own job deadline or grant expires. Disconnect and shutdown stop
the child, with a bounded SIGTERM interval followed by SIGKILL if necessary.
The Linux supervisor reaps adopted descendants and confirms the process group
is gone before it returns a complete output frame or takes another request.

A spawn that cannot be attributed or a process group whose release cannot be
confirmed poisons this supervisor. Its private status advertises uncertainty
and its broker stops claiming work against that inventory. Late spawn cleanup
keeps the original process handle. A supervisor restart, socket failure or
cancelled broker request alone provides no evidence about a prior attempt.
For delegated speech, only a successful reply on the existing separately
supervised CPU speech protocol supplies its own release evidence.

Deploy the new broker and generator images together during separately approved
activation. The broker requires the supervisor capability in the existing
readiness handshake. This source increment changes process containment and
preserves the existing 026 attempt receipts. Forward migration
`20261215003200_neural_invocation_settlement.sql` adds the single-invocation
dispatch boundary. The database consumes one immutable attempt/fence/request
digest before generator transfer. Any interruption afterward remains uncertain
and cannot be replayed automatically. Publication requires that same dispatch,
the original compute allocation and confirmed process reaping before atomic
artifact and durable-job settlement. Existing neural-job reads expose bounded
dispatch, release and settlement state. Streaming PCM, video intervals and
long-form execution retain their separate checkpoint ledgers. Runtime
acceptance, activation and deployment remain pending.

## Reconciliation of an uncertain single invocation

Every uncertain attempt previously accumulated without a bounded path to a
terminal operator record. Forward migration
`20261216000100_neural_invocation_reconciliation.sql` adds the only permitted
terminal transition for an attempt that consumed its dispatch barrier but never
produced a confirmed publication.

An attempt is eligible only when its own durable job is no longer `running`,
its lease has expired and the attempt still belongs to that job's current try,
worker and fence. A live owner keeps its attempt: heartbeat renewal moves the
lease forward, so a running worker is never reconciled away, and dispatch and
publication both recheck the same job row under lock.

Reconciliation is deliberately weaker than settlement. It records
`PROCESS_RELEASE_UNCONFIRMED` and leaves the dispatch, release and settlement
fields untouched, so a reconciled attempt can never be read as a generation and
a later `publish_neural_attempt` for it is rejected. It never replays the
request, never fabricates a receipt, and never releases the attempt's compute
allocation through this path. Reserved 029 and 030 remain absent and are not
invented here.

Operators run the service-only RPC `reconcile_neural_invocations` through the
private maintenance operation `/internal/neural/reconcile`, which is gated by
`THINKFRAME_NEURAL_RECONCILIATION_ENABLED` and requires
`THINKFRAME_NEURAL_RECONCILIATION_SECRET`. It is disabled by default, exposes no
caller-supplied batch parameters and never dispatches inference. Reaping the
retained compute allocation still belongs to the existing bounded reaper, and
runtime acceptance, migration application and deployment remain pending.

## Unit 089 — final neural publication boundary (Batch 01)

Phases 16/17/20/21, AAI-06/07/09, S5-07/S6-01/S6-03. Source increment: `supabase/migrations/20261216002800_neural_publication_boundary.sql` revokes direct service execution of every historical final `publish_neural` overload and `publish_neural_attempt`; the existing `neural_publication_receipt` SECURITY DEFINER path remains the entry point. Its standalone attempt publisher selects the existing source-fenced eight-argument implementation when there is no graph envelope; graph and checkpoint aggregation retain their existing exact-contract checks. `apps/core-api/neural_worker.py` removes direct final publishers from its RPC allowlist and checks the returned exact request digest and dispatch UUID before socket transfer. No historical migration is modified. The supervisor-authenticated attempt release evidence, retained physical allocation accounting, independent checkpoint release and client/operational parity remain open. Runtime acceptance and migration application remain pending; no validation commands or CI actions were performed.

## Unit 091 — continuously fenced neural work and non-replay (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. `apps/core-api/neural_worker.py` now reuses the existing bounded source-authority monitor for private source transfers and single-invocation, video-interval and long-form computation. It recomputes the remaining original deadline before socket transfer; a lost grant, fence, source version or unavailable context after admission is treated as uncertain. Existing streaming PCM already uses the same monitor. `supabase/migrations/20261216003000_longform_dispatch_no_replay.sql` prevents an existing unresolved long-form dispatch from being returned as fresh admission, including on the same fence. Unit 090 (`7bdacec`) adds retained primary device holds in `20261216002900_neural_compute_holds.sql`. Independent supervisor receipts, delegated CPU holds, safe operator release and remaining client/metrics parity are still open. Runtime acceptance and migration application remain pending. No tests, verification commands or CI actions were performed.

## Unit 092 — authenticated single-invocation release (Batch 01)

Phases 16/17/20/21, AAI-06/07/09, S5-07/S6-01/S6-03. Forward migration `20261216003100_neural_supervisor_release.sql` persists the exact single-invocation dispatch, graph, allocation and deadline binding before transfer and accepts only the supervisor HMAC over that binding and confirmed process-group collection. `services/model-training/neural_receipts.py`, `neural_process.py`, `neural.py`, `Dockerfile.neural` and `apps/core-api/neural_worker.py` add a separately framed request, durable exclusive dispatch marker, bounded immutable receipt spool and database-authenticated submission. Successful single-invocation publication requires the signed output digest, not just the broker boolean. Nondelegated primary holds release independently of publication. Delegated-family holds remain conservative; checkpoint receipts, speech receipts, recovery import, replacement, and client/observer parity remain open. Provision the same dedicated 32-byte hex-encoded key in the supervisor-only file and the private Vault secret `thinkframe_neural_supervisor_receipt` before activation; do not mount it into the broker. Compose and Terraform add only source configuration. Drain old invocations before migration; do not rotate a key while its receipts are outstanding. Receipt spool retention and privileged recovery are outstanding. No migration application, activation, deployment or validation performed.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](../migration/BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

Current receipt protocol supersedes the earlier publication-coupled checkpoint/CPU release descriptions: primary supervisor receipts are HMAC-bound to the exact durable dispatch and original bytes, signed only after collection. Delegated speech has its own authority, held CPU allocation, derived-input digest or explicit no-start seal. An independently proven primary stop cannot release delegated speech. On broker interruption, Unit 100 may record termination intent for the exact dispatch; intent is not a native signal acknowledgement, release, or publication approval. Unsigned/missing receipts, interrupted import and historical unknowns remain fail-closed. The spool and Vault keys require separately approved activation; do not mount either key into the broker.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](../migration/BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](../migration/BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.
