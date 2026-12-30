# Graph operation integration continuation

## Baseline and boundaries

PR #90 remains the open delivery target on `feat/thinkframe-autonomous-integration` against `Develop`. The latest remote head was reconciled before these source updates; see the newest resume checkpoint in `INTEGRATION_IMPLEMENTATION.md`. PR #92 migration-repair work is merged and preserved.

PostgreSQL remains the execution authority. Existing route roots, route legs, route decisions, durable jobs, workflow progress, neural media jobs, and quota/token reservations remain authoritative. No second scheduler queue, tool runtime, knowledge store, media queue, or authorization ledger was introduced.

## Source implemented

The existing bounded reviewed DAG now supports multiple independent roots, multiple predecessors, intermediate joins, conditional branches, terminal fan-in, explicit skipped/blocked/failed/released states, and bounded partial synthesis. The server enforces a 15-node graph and per-node predecessor ceilings. Exact dependency receipts are re-read and fenced at submission/dispatch. The projection distinguishes pending and uncertain ancestors; uncertain reservations and unresolved effects cannot silently become partial-success inputs.

Pure Rust tool and bound knowledge nodes reuse the existing durable workflow queue, checkpoint, worker fence, Rust tool registry and knowledge document/chunk store. Knowledge retrieval executes under the active workflow worker/fence and actor/workspace visibility. Rust tool execution is gated independently from knowledge retrieval: the workflow worker can serve knowledge-only graph jobs when the Rust tool service is disabled, while a disabled pure tool fails closed without retrying.

Registered neural media graph nodes reuse the existing private neural-media job and artifact infrastructure. The reviewed media request binds the graph revision, node definition, released sources, registered model/device route, exact private source and optional caption source, generation settings, delay and deadline. The dispatch guard rechecks the immutable review and source receipts under the worker fence.

The graph operation admission and dispatch migrations are:

- `20261215000200_graph_operation_admission.sql`
- `20261215000300_graph_dispatch_projection.sql`

The source migration collision remains target-specific and history-aware. The connected hosted project has no recorded 66000 entry; its safe staging map is documented in `MIGRATION_66000_RECONCILIATION.md`. The two original 66000 SQL files remain byte-for-byte preserved in the source tree because local and other database histories have not been established. No migration was applied.

The graph operation review and approval interface is now integrated across all five application surfaces:

- Next.js: exact registered media deployment, private source and optional caption selection, re-preview with the same objective/node identity, and explicit final approval.
- Python-rendered web: equivalent private media selection and exact payload-bound approval forms.
- Tauri: native select controls and confirmation for exact media route/source/caption.
- SwiftUI: native deployment/source/caption pickers and stable request identity across selection preview.
- Jetpack Compose: native deployment/source/caption selection and exact approval.

All clients also display the current graph's conditions, dependency states, skipped/blocked/uncertain information where returned, and exact tool/knowledge review. Clients remain presentation-only; the backend and SQL contracts are authoritative.

Node and specialist-branch cancellation now use the existing actor/workspace-scoped `cancel_durable_job` RPC. Branch cancellation walks the reviewed graph's descendants in reverse topological order, cancels active jobs idempotently, and preserves the final `finish` synthesis node when cancelling a specialist branch so it can still use released partial evidence. Cancelling the final node itself remains explicit. Running work receives a durable cancellation request; in-flight effects may still settle or enter reconciliation and are never replayed automatically. Root cancellation continues to use the existing `stop_route_tree` contract. All five clients now expose node/branch cancellation with explicit confirmation.

The graph operation capability gates were separated so neural media and knowledge execution do not accidentally depend on the Rust tool feature flag. The durable workflow worker starts under the workflow feature flag; pure Rust tool nodes check their own availability immediately before execution.

## Remaining source work

The newest [exact operation, revision and resource checkpoint](GRAPH_AUTHORIZATION_AND_RESOURCES.md) supersedes older remaining-work lists. Fixed-input, media and model operations now use their separate exact authorization and admission contracts. Immutable caption text revisions, bounded adaptive proposals/acceptance and resource attribution have source implementations. This does not complete the full autonomous platform.

1. Complete bounded long-form media chunks, timeline provenance, aggregation, verified caption realignment and regeneration.
2. Broaden adaptive recovery beyond the current safe quiescent revision boundary while preserving every attempt, receipt, reservation and changed-payload approval requirement.
3. Finish remaining model/GPU lifecycle, concrete connector/marketplace gaps and enterprise entitlement/admin parity.
4. Continue all outstanding assigned native capability integrations and operational source definitions.
5. Preserve unknown or uncertain resource outcomes; missing hardware/provider/worker evidence cannot become claimed usage or a refunded reservation.
6. Reconcile all remaining Phase04–21, AAI01–09 and eight-sprint requirements against current source. Runtime acceptance remains pending under the owner implementation-only policy.

## Source and acceptance status

Source updates are committed to the existing PR #90 branch. This work was implementation-only: no tests, builds, formatting, lint, type checks, browser validation, database validation, migration replay, manual CI inspection or CI triggering were performed. Existing automated safeguards were not removed or disabled.

Runtime acceptance and migration application remain pending. No hosted migration, production data change, model activation, paid inference, infrastructure provisioning, deployment or merge was performed.


## Media capability discovery gate correction · 2026-12-15

The shared `media_capabilities()` projection now separates private media storage from feature-specific execution gates. Registered neural-media deployments remain discoverable when the workflow worker or Rust tool runtime is disabled, matching the existing neural-media preview and dispatch path. Procedural graphic and melody operations remain gated by both the workflow worker and Rust tool runtime. This changes capability reporting only; registered route, workspace role, source-version, resource and dispatch-time authorization checks remain authoritative. No new worker, queue, grant or migration was added.

## Automatic authorization controls

The authenticated RPC allowlist includes the existing pure-tool/knowledge graph authorization and revocation functions. Grant creation wakes the existing durable worker coordination mechanism. The Next.js reviewed graph displays authorization state and supports explicit fixed-input preauthorization and revocation. Manual tool approval submits the original preview payload and exact operation decision. These changes from `611196c0732a79f7cd5a8dbc2c1abf015b3cd4e4` are preserved.

## Retained-client authorization implementation · 2026-12-15

Scope: AAI-06/08/09, Phases 11/13/20, S5-02/S5-05 and S7-01/S7-02/S7-03/S7-04. The implementation unit adds explicit authorization and revocation to the retained Python compatibility forms, Rust-owned Tauri bridge, SwiftUI and Jetpack Compose views. Next.js remains the only product web frontend. Python compatibility is available only through its existing explicitly selected profile.

The acceptance contract for source implementation is an exact actor/workspace/root/node/graph-digest request, explicit confirmation, the existing `authorize_graph_nodes` and `revoke_graph_node_authorization` RPCs, and refreshed server state after the mutation. No client may infer successful authorization before a matching response, grant model/media operations through the pure-operation controls, or replace the reviewed manual payload/decision with a graph digest. Native and Next.js responses are discarded after their workspace/session/view changes. Python mutations retain the existing CSRF form processing and authenticated session and add an explicit actor binding to the approval form.

The API now checks the authorized node list and revoked node in the RPC receipt and includes that operation identity with the freshly read graph. Python owns the shared `authorization_status`, `execution_status`, `status_label` and `status_reason` presentation. Existing ledger states distinguish dependency waiting, additional approval, queued/running/released work, failure, cancellation and reconciliation. A resource-wait label requires an actual server blocker; absence of a ready node is not evidence of hardware occupancy. These presentation fields confer no authority.

No migration is added by this client unit. Runtime acceptance, platform builds and deployment remain pending. The next implementation unit is cancellation of unadmitted authorized descendants and fair bounded controller scans, followed by separately bound media authorization, source-byte integrity and deferred admission through the existing neural worker. Local-model and Gemini advancement, immutable graph revisions, comprehensive resource accounting and the wider phase/stack requirements remain incomplete.


## Atomic graph cancellation and fair continuation · 2026-12-15

Source checkpoint: retained-client controls confirmed at `158cd67c422783c53103439e66d70afa788f45fc` (same tree as local `92557caaf77dfd0c3390e2decdfadd7b9fcfc22b`). Prepared `20261215000500_graph_control_lifecycle.sql` adds atomic cancellation of admitted and unadmitted nodes, append-only cancellation identity, cancellation-aware grants/dispatch, fair bounded controller polling, actual workflow resource blockers and private budget projection. All retained clients expose unadmitted cancellation; revocation is operation-neutral. The existing queue, workers and authorization RPCs remain authoritative.

See [the current implementation checkpoint](INTEGRATION_IMPLEMENTATION.md) for exact files, boundaries and delivery details. Source implementation of this unit is complete; runtime acceptance remains pending. No tests, builds, lint, type/format checks, browser/database validation, migration replay or manual CI operations were run. Broader phases, AAI requirements and technology sprints remain incomplete. Continue with typed media/model grants and existing-worker automatic advancement; no historical SQL or staging identity was rewritten.

## Exact grants, adaptive revisions and resources · 2026-12-15

The current source continuation adds independently bound media/local/Gemini grants, existing-worker automatic advancement, immutable caption edits, bounded adaptive revision proposals/acceptance, and root resource reporting/configuration. It preserves the existing controller, queues, receipts, strict-free Gemini policy, independent context-transfer consent and owner-approved Next.js frontend. A grant receipt is distinct from job admission. Changed payloads require renewed exact approval; uncertain hosted effects are not replayed.

The preceding cancellation/fairness unit is confirmed remotely at `05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da`, equivalent to preserved local checkpoint `1f1047a6658bf8789cfc0b8c91ecd4b017503b88`. Prepared migrations15000600–15001200 extend existing contracts without changing original SQL. This checkpoint supersedes earlier statements that operation-specific grants, caption edit history and bounded graph revisions have no implementation.

No entire phase, AAI follow-up or technology sprint is marked complete. Runtime acceptance, external activation, platform builds and production deployment remain pending. No tests, verification builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.

Full contracts and prepared migration dependencies: [GRAPH_AUTHORIZATION_AND_RESOURCES.md](GRAPH_AUTHORIZATION_AND_RESOURCES.md).

## Workspace entitlement continuation · 2026-12-15

Source extends the existing billing-event and execution-day ledgers with immutable owner-defined workspace entitlements, subscription/renewal/suspension/cancellation/restoration, feature and resource restrictions, member/seat admission and retained conservative usage. The existing billing and invoice behavior remains separate; no commercial prices, payments or execution grants are created. All five retained applications use explicit exact-command review and server-confirmed policy results.

Prepared migration15001300 follows the confirmed graph/resource delivery at `ef20a49874462a698de60db6cbbe88196ea58b28` (equivalent local `b83fa4071237b3230561247ee1a46d35da5a34de`). Runtime acceptance, policy activation and deployment remain pending. This unit does not mark Phase19, AAI09 or the complete technology stack finished. Long-form media014 and private graph observability015 continue separately; all earlier SQL remains unchanged.

Detailed source contract and remaining scope: [workspace entitlements](WORKSPACE_ENTITLEMENTS.md). No prohibited validation or production operation was performed.


## Bounded PCM caption continuation · 2026-12-15

Prepared migration15001400 integrates independently reviewed 20–120 second WAV/AIFF captions with the existing graph/controller/neural worker. Immutable sample ranges, at most six chunks, two attempts per range, private digest-verified checkpoints, CTC source offsets, all-range bounded aggregation and conservative interrupted processing/storage accounting are implemented. All five retained application surfaces expose server-confirmed progress and private partial export; short-operation grants do not authorize this larger work.

See [the precise long-form source contract](LONGFORM_MEDIA_CONTINUATION.md) for byte/time/resource limits and remaining audio/video scope. No entire phase, AAI requirement or technology sprint is marked complete. Runtime acceptance, external activation and deployment remain pending. No prohibited validation or CI operation was performed. Private aggregate graph monitoring continues as015, followed by marketplace governance and speech process containment.


## Private graph execution observations · 2026-12-15

Prepared migration15001500 and the existing workflow exporter/private operator dashboard now expose bounded aggregate graph states, dependency/resource/approval waits, unsettled reservations, pending adaptive proposals and partial/expired outcomes. PostgreSQL removes all actor/workspace/root/node/model identifiers and private content before returning the observation. The Python projection reuses the application execution-state rules, including not-dispatched operations. Missing, malformed or incomplete samples do not clear outstanding alerts.

The source contract is [private graph observations](../operations/GRAPH_OBSERVABILITY.md). This unit does not introduce another scheduler, user tool, consent boundary, external notification or infrastructure activation. Source implemented for this observation path; runtime acceptance, migration application and deployment remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI activity was performed. Broader phase/AAI/stack work continues.


## CPU speech cancellation and containment · 2026-12-15

The existing CPU recognizer now uses bounded isolated request processes, approved-artifact identity rechecks, process-group cancellation, parent-death protection and confirmed child reaping before forwarding a complete result. The existing440-second caption CPU envelope is preserved across generator/recognizer/codec processes. Ambiguous spawn/release suppresses readiness and retains uncertain reservations. See [the lifecycle contract](../operations/SPEECH_PROCESS_LIFECYCLE.md). No new queue or migration; no model/service activation or prohibited validation. Source implemented for CPU containment; runtime acceptance and deployment remain pending. Broader phase/AAI/technology source continues.


## Exact marketplace review and private governance · 2026-12-15

Prepared migration15001600 extends existing versioned library definitions, managed copies and template events with exact installation/update review, dependency/permission manifests, immutable command receipts, author publication/private sharing, expiring membership-bound group audiences and administrator restriction/restoration. All retained clients use explicit server-confirmed commands; inert library navigation no longer requires a running AI worker. No credentials, private runtime bindings or execution grants are inherited.

See [the source contract](MARKETPLACE_GOVERNANCE.md) for supported definitions and ownership boundaries. Source implemented for this marketplace continuation; runtime acceptance, external activation and deployment remain pending. Phase18/20, AAI and technology-stack requirements are not marked universally complete. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Bounded video interval source continuation · 2026-12-15

Prepared017 extends the existing exact neural graph/worker/chunk ledger with a fixed0–120-second source-PTS window, six immutable intervals, sampled frames and measured PCM/CTC clocks. Independent model/source/resource authorization, operation-specific worker readiness, one admitted invocation per interval, conservative delegated-process reservations and exact private checkpoint exports are implemented across all retained clients. Partial checkpoints never establish parent success or continuous video comprehension. Image source lists and explicit Docker context exclusions now admit the required existing and new modules.

See [VIDEO_INTERVAL_CONTINUATION.md](VIDEO_INTERVAL_CONTINUATION.md) for bounds, affected source and remaining requirements.018 policy-aware discovery and019 connector lifecycle continue separately. Runtime acceptance, external activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed; no full phase, AAI item or stack is marked complete.


## Workspace-aware capability discovery · 2026-12-15

Prepared018 preserves physical listener/context/occupancy facts while adding current workspace subscription, role and CPU/GPU feature restrictions. Local/model/media previews fail closed on missing policy facts, avoid tokenizer work for blocked routes, and show policy blocks separately from absent/busy processors. Adaptive alternatives and017 video-operation readiness use the same current policy projection; no discovery result grants execution or releases reservations.

The exact source contract and paths are in [CAPABILITY_POLICY_VISIBILITY.md](CAPABILITY_POLICY_VISIBILITY.md). This bounded source unit is implemented; broader Phase04–21, AAI01–09 and technology requirements remain open. Runtime acceptance, migration application, external activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Concrete connector lifecycle integration · 2026-12-15

Prepared019 adds an authenticated five-connector registry, independent credential revision and exact same-account GitHub rotation, fenced synchronization outcomes, retained health provenance and activity, and native/Next/Python controls. Fixed-origin OAuth handoffs require the reviewed actor/workspace/revisions plus browser confirmation. Read/revocation survives disabled activation flags; new provider work does not. Caller-owned Gemini keys, model-list verification, strict-free evidence, transfer consent and inference admission remain separate.

See [CONNECTOR_LIFECYCLE.md](CONNECTOR_LIFECYCLE.md) for concrete capabilities, source paths, retained application behavior and remaining scope. Runtime acceptance, configured external dependencies/activation and production deployment remain pending. This does not complete all Phase18/20 or AAI09 requirements. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Retained unsettled graph coverage · 2026-12-15

Prepared020 extends the existing private workflow observer with older retained bound graphs that still hold jobs, reservations or media uncertainty. Complete candidate/cohort counts and bounded oldest-unsettled-first detail remain separate. Missing or incomplete projections never establish release or clear prior alerts; no prompts or tenant identifiers leave PostgreSQL. See [GRAPH_OBSERVABILITY.md](../operations/GRAPH_OBSERVABILITY.md) for the exact coverage and privacy contract.

This bounded source unit is implemented.021 caption regeneration and022 managed training/compute admission continue separately; broader phase/AAI/technology requirements remain incomplete. Runtime acceptance, external dependencies/activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Immutable regenerated caption tracks · 2026-12-15

Prepared021 adopts independently completed, exactly source-bound caption receipts through explicit current-head/request/digest review. Immutable generated provenance, actual CTC times, subsequent timing-bound text edits, historical adoption receipts, deletion-aware history and verified private exports are integrated across the retained applications. Copied caption bytes use the existing root media storage ceiling and resource reports. Details: [CAPTION_REGENERATION.md](CAPTION_REGENERATION.md).

This bounded source unit is implemented; broader phase/AAI/technology scope remains open.022 training,023 internal billing and Tauri DOI intake continue independently. Runtime acceptance, external dependency availability, activation and deployment remain separate. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Tauri DOI research parity · 2026-12-15

The native desktop Studio now reviews one exact DOI/local research request, submits it through the existing Rust-owned fixed session bridge, and presents confirmed citation evidence, partial-output status, local draft/export and retained connector activity. It reuses the authoritative Python context-chat, consent, workspace and resource contracts. This closes the concrete native DOI gap from019. Details: [DESKTOP_RESEARCH_INTAKE.md](DESKTOP_RESEARCH_INTAKE.md).

No new migration or execution authority is introduced.022 managed training and023 invoice lifecycle source continue. Runtime acceptance, configured dependencies, external activation and deployment remain pending; no tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Managed training and exact compute lifecycle · 2026-12-15

Prepared022 connects the existing offline PyTorch/Transformers trainer to the existing durable job and compute ledgers. Operator-pinned actor/workspace/model/data/runtime/device profiles require independent exact per-job review and consent. A durable preparation precedes the dispatch barrier; uncertain execution or missing storage retains its device hold and cannot be replayed. Bounded checkpoints, exact optimizer resume, process-reaping receipts, cancellation, retention/erasure and all retained application controls are integrated. Existing reviewed promotion, rollback and retirement remain separate operator actions.

Details and source paths: [MANAGED_TRAINING.md](MANAGED_TRAINING.md). This bounded source unit is implemented; broad phase/AAI/technology source remains under reconciliation.023 invoice adjustments/audit and024 knowledge continuation are independent next units. Runtime acceptance, configured external dependencies, activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay, manual CI, paid execution, hosted migrations or deployment occurred.


## Immutable internal invoice adjustments and audit · 2026-12-15

Prepared023 extends existing invoice/subscription/statement/quote records and the shared013 billing revision with append-only draft adjustments and reversals, exact content-bound issue/void decisions, owner-supplied tax information, integer currency precision, immutable snapshots and command receipts. All retained applications expose current review, older invoice and administrative-history pages, exact invoice selection and authenticated private exports. Legacy approval gaps remain explicit; no payment balance, commercial price or external receipt is invented.

Source paths and boundaries: [INTERNAL_INVOICE_LIFECYCLE.md](INTERNAL_INVOICE_LIFECYCLE.md). This bounded source unit is implemented.024 knowledge lifecycle and broader source reconciliation continue. Runtime acceptance, migration application, external activation and production deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay, manual CI, hosted migrations, paid infrastructure or payments occurred.


## Local infrastructure frontend alignment · 2026-12-15

The local Terraform source now defaults to the approved Next.js application and
Python Core. Python UI retention requires its own explicit compatibility option
and image. Existing resource keys are preserved, public origins and invitation
links reflect the selected frontend, and worker/provider secrets remain outside
the Next container. Old Python-only inputs require an explicit image/profile
choice before any later authorized plan. No infrastructure state or live service
was changed.

Details: [LOCAL_FRONTEND_CONSOLIDATION.md](LOCAL_FRONTEND_CONSOLIDATION.md). This bounded source unit adds no
migration.024 knowledge lifecycle,025 semantic artifact attestation and backup
recovery continue independently. Broad phase/AAI/technology source remains under
reconciliation; runtime acceptance, external dependencies/activation and
production deployment remain pending. No prohibited validation or CI operation
was performed.


## Exact knowledge lifecycle and expiry · 2026-12-15

Prepared024 adds immutable original/chunk identity, exact citation reads beyond
the newest metadata page, author-reviewed retention/forget commands and bounded
physical expiry through existing maintenance. Durable knowledge checkpoints and
graph evidence release recheck current source identity/access before reuse.
Existing job leases, receipts and unresolved usage remain; separately approved
historical model/provider copies keep their independent retention. All retained
clients use explicit current revision/actor review and server-confirmed results.

Source paths, limits and boundaries:
[KNOWLEDGE_LIFECYCLE.md](KNOWLEDGE_LIFECYCLE.md). This bounded source unit is implemented;025
semantic artifact attestation and backup/recovery source continue independently.
Broad phase/AAI/technology source remains under reconciliation. Runtime
acceptance, external dependencies/activation and deployment remain pending.
No prohibited validation, CI, hosted migration or production operation occurred.


## Artifact-bound semantic retrieval · 2026-12-15

Prepared025 binds the existing semantic service and knowledge worker to a reviewed
complete artifact manifest, exact runtime/model identity and request/source/lease
evidence. Python and PostgreSQL independently verify source hashes and float32
vector publication. New queries select the exact manifest-derived version;
migration does not relabel historical vectors, and explicit reindex/rollback
retains original source identity. Current workspace policy is checked before
embedding. Local infrastructure supplies read-only artifact files, explicit
digest bindings and bounded CPU/memory configuration.

Details: [SEMANTIC_ARTIFACT_ATTESTATION.md](SEMANTIC_ARTIFACT_ATTESTATION.md). The same source increment
corrects local TLS invitation-preview origin handling without sending mail or
permitting hosted database preview. This bounded source unit is implemented;
hard embedding-process cancellation, native audit activity and backup/recovery
remain independent continuation units. Broad source scope is still under
reconciliation. Runtime acceptance, actual approved artifacts, external
activation and deployment remain pending. No prohibited validation or CI
operation was performed.


## Native audit activity continuation · 2026-12-15

Tauri, SwiftUI and Compose now consume the existing authenticated workspace and
organization audit reads with current owner/admin scope, precise timestamp/UUID
pagination, bounded filters and explicit private page export. Scope is checked
again before display/export; stale-session and foreground changes discard
responses. The page is content-free event metadata and is not a complete audit
archive or a new execution receipt. Details and source paths:
[NATIVE_AUDIT_ACTIVITY.md](NATIVE_AUDIT_ACTIVITY.md).

This unit adds no migration or native privilege. Hard semantic-process
cancellation, operational backup/recovery and streamed PCM continuation remain
separate implementation units. Runtime acceptance and external activation,
native builds/distribution and production deployment remain pending. Broad
phase/AAI/technology completion is not asserted; prohibited validation and CI
operations were not performed.


## Cataloged backup and recovery continuation · 2026-12-15

The existing backup/archival entrypoints now publish exact immutable catalogs,
cover the current private Storage buckets, verify complete remote ciphertext
readback and support reviewed local-retention plans with interrupted-intent
recovery. Disposable restore remains isolated and separately authorized.
The source runbook connects draining, original reservations, erasure constraints,
migration reconciliation and schema-compatible immutable-image rollback.
Implementation paths and concrete bounds:
[BACKUP_RECOVERY_SOURCE.md](BACKUP_RECOVERY_SOURCE.md).

This Phase21 unit adds no migration and performs no backup, restore, deletion,
transfer or service operation. Runtime acceptance, external archive/key/export
dependencies, activation and production deployment remain pending. Semantic
process cancellation and streamed PCM continuation are still independent source
work. Broad completion is not asserted; prohibited validation and manual CI were
not performed.


## Bounded semantic process continuation · 2026-12-15

Private semantic computation now uses a fresh attested CPU child per request,
bounded IPC/process resources and one admission slot retained through confirmed
group reaping. Disconnect, shutdown and deadlines stop the child; uncertainty
blocks replacement admission. The existing025 artifact/source/vector evidence
and database contracts remain unchanged. Selected knowledge/local/Gemini context
deadlines are aligned across Core, Go/gRPC and all retained clients. Source,
limits, affected files and the local HTTPS availability correction:
[SEMANTIC_PROCESS_LIFECYCLE.md](SEMANTIC_PROCESS_LIFECYCLE.md).

No migration or model artifact is added. Runtime acceptance, actual approved
artifacts, external activation and deployment remain pending. Streamed PCM026
and controller outcome/recovery027 are independent unfinished source increments.
Broad completion is not asserted. No prohibited validation, manual CI or runtime
activation occurred.

## Graph draft and exact-operation discovery policy · 2026-12-15

The existing Python graph planner now filters proposed tool, knowledge, media and Gemini capability hints through current actor/workspace discovery restrictions. Busy but policy-eligible registered media remains a proposal candidate, not an admission or grant. Exact tool, knowledge and media previews reject the matching feature restrictions before constructing an eligible operation review. Local and Gemini model previews for both graph drafts and retained graph nodes respect the agents restriction; disabled local inference does not invoke the tokenizer. Existing grant reads, cancellation, receipts, strict-free readiness, PostgreSQL admission and worker fencing are unchanged. This is an AAI-03/06/09, Phases 11/13/19 and S5 discovery-policy source increment in `apps/core-api/graph_routing.py` and `apps/core-api/hybrid_routes.py`; it adds no migration or new authorization authority. Runtime acceptance remains pending. No validation, CI operation, activation or deployment was performed.

Recovery provenance: original prepared commit `5bbf72688c5699e587cc6305621d2d922b6513ae`, common ancestor `a10aea99d043c19d099cee8f45c79c2a507f9923`, reconciled parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`. Both Python source blobs were unchanged from the common ancestor; the exact prepared blobs are retained. All concurrent knowledge024, semantic025, native audit, backup/recovery and semantic containment source is preserved. The commit containing this record is the reconciled source revision; independently confirm branch delivery. No new migration. Remaining source gaps include streamed PCM and broader phase/AAI/stack work. Runtime acceptance remains pending.

## Semantic in-flight source fencing and shutdown · 2026-12-15

The existing semantic worker now uses the current fenced knowledge-ingest read before computation, every five seconds during the bounded private embedding request, and again before atomic publication. A changed source or unavailable authority cancels the pending HTTP computation and suppresses publication; an unavailable authority leaves the lease for durable recovery rather than immediately retrying a possibly revoked operation. The concurrent guard takes precedence over a completed response. Semantic worker shutdown disconnects active private requests without treating coroutine cancellation as native process release. The existing single-slot process supervisor still owns hard termination, confirmed reaping and conservative retention when release is uncertain. Existing024/025 source, artifact, vector and atomic publication contracts remain authoritative; no new migration, ledger or execution grant is introduced. Applies to Phase12/17, AAI-06/07/09 and S5/S6. Source paths: `apps/core-api/knowledge_worker.py`, `apps/core-api/semantic_worker.py`. Runtime acceptance remains pending. No prohibited validation, CI activity, model activation or production operation was performed.

Entitlement recovery is independently confirmed at remote `2d0c9a32fbdcf46c9154da9985dc4c8171015d22` (parent `623fcd2893bad8cb2e1db97e61f758c62f2cd603`); both Python blobs exactly match prepared `5bbf72688c5699e587cc6305621d2d922b6513ae`. Native audit, backup/recovery, semantic process containment and forward024/025 are retained. Streamed PCM026 and controller outcome/recovery027 remain separate concurrent continuation units. Broad phase, AAI and stack completion is not asserted.

## Exact context-aware local planning and evidence packing · 2026-12-15

The local objective engine now selects prospective planner slots from the existing output budget and role policy, measures the complete planner prompt with the loaded tokenizer before any inference reservation, and uses a direct answer only when that prospective planner is known not to fit. Other measurement/route/authorization failures fail closed. Existing positional checkpoint reservations preserve the historical slot allocation on resume; older snapshots without these grants retain their legacy rule. Specialist and synthesis preparation preserves the previous packing when eligible, can use the full bounded transport envelope for a longer required objective, and performs at most four exact non-generative measurements while reducing only optional reference/evidence excerpts after a context overflow. Required objectives, system instructions, tool evidence and existing model identity are not shortened or changed. A pre-dispatch specialist context limit leaves that task incomplete while independent branches can continue. The final measured payload is bound to the single existing inference reservation and independently rechecked on dispatch; outer exact-authorized graph model calls retain their original single-call prompt unchanged. No provider transfer, second scheduler, ledger or migration is introduced. Source: `apps/core-api/local_agent.py`. Applies to AAI-02/03/05/07, Phases08/10/13/17 and S5/S6. This does not remove existing API byte limits or enable arbitrary long-context execution. Runtime acceptance remains pending; no prohibited validation, CI activity, activation or deployment was performed.

The semantic in-flight fencing/shutdown unit is confirmed on PR90 at `d28c2624db6706ead719a733220b7945222c6179`. All earlier migrations, including knowledge024 and semantic025, and their source contracts are preserved. Streamed PCM026, graph outcome/recovery027 and broader source requirements remain distinct continuations; no whole phase or sprint is marked complete.


## Streamed PCM caption continuation · 2026-12-15

The exact `captions-stream` graph operation extends finite uncompressed PCM
WAV/AIFF captioning to at most 600 seconds and 32 MiB using an authenticated,
unlinked bounded spool and at most 30 immutable sample ranges. Each range has
one fenced generator attempt, a durable private checkpoint and independently
verified input/output bytes. The existing neural worker and root resource
ledger remain authoritative. The reviewed completion window, deployment,
source version/SHA, ranges, generation limits and private destination all stay
inside the independent exact media authorization; root expiry is never extended.

Next.js, retained Python compatibility, Tauri, SwiftUI and Compose expose exact
review, progress, partial export and 32-cue pages for larger caption histories.
Per-parent limits distinguish legacy 128-cue/16-KiB tracks from the streamed
2,048-cue/256-KiB profile. Generated-track adoption and user text edits preserve
source/timing/receipt identity and require explicit confirmation. Bounded
caption-append transport and temporary container storage are integrated.

Prepared forward migration 026 preserves all original SQL and staging identities.
Source contracts and concrete limits: [STREAMING_PCM_CAPTIONS.md](STREAMING_PCM_CAPTIONS.md). This unit does not enable
compressed long-form audio or continuous video understanding. Controller
outcome/recovery 027 and remaining project/native dependencies are separate
source work. Source implementation, external dependencies, runtime acceptance,
activation and production deployment remain distinct. No prohibited validation,
manual CI, migration application, model activation or deployment was performed.


## Graph outcome and retained attempt continuation · 2026-12-15

Prepared migration027 corrects the existing graph dependency projection, root
outcomes and fair controller scan. Current fenced work remains running;
uncertain local, Gemini and media effects remain blocked for reconciliation,
including after cancellation or expiry. Cancellation markers participate in
partial fan-in readiness. Content-free, append-only attempt tombstones prevent
erased jobs from appearing unadmitted and being replayed under an old grant.
Retained independent provider receipts can still resolve their exact requests;
missing local/media proof does not become a refund or manufactured success.

Bound roots without operation grants may receive the existing bounded advisory
observation. This confers no execution consent. Per-root subtransactions isolate
projection errors while advancing the existing fairness cursor. The018 outer
capability-policy observation filter is preserved. Existing workers, ledgers,
quotas, dispatch fences and human authorization remain authoritative.

Contract, affected files and remaining erased-proof limits: [GRAPH_OUTCOME_RECOVERY.md](GRAPH_OUTCOME_RECOVERY.md).
Source implementation of this unit does not establish runtime acceptance.
Project task dependencies028 and immutable final-synthesis successors029 remain
separate source increments, along with remaining native/data and long-form
compressed-media work. External model/provider dependencies, acceptance,
activation and production deployment stay separate. No tests, verification
builds, lint/type/format checks, browser/database validation, migration replay,
manual CI operations, service activation or deployment were performed.


## Retained desktop project-board continuation · 2026-12-15

Tauri now exposes the existing15 project-board actions through typed native
controls and the fixed Rust-owned library bridge. Explicit reviews bind actor,
workspace, board revision, participants and exact shared artifact content.
Server-returned changes are checked before confirmation; unconfirmed mutations
are not replayed. Private version selection, author-approved replacement,
membership, assignees, due dates, state changes and deletion reuse existing backend
contracts. Visibility and scope changes clear private state and pending reviews.

Source paths, limits and receipt distinctions: [TAURI_PROJECT_BOARDS.md](TAURI_PROJECT_BOARDS.md).
This interface adds no migration or execution authority. Task dependency028 and
Tauri deterministic Data Studio integration remain separate source increments.
Runtime acceptance, native builds/distribution, external activation and deployment
remain pending. No tests, verification builds, checks, browser/database validation,
manual CI operation or runtime activation occurred.


## Retained desktop Data Studio continuation · 2026-12-15

Tauri now exposes the existing deterministic CSV profile and local interpretation
through a dedicated fixed Rust bridge selector. Explicit review captures the
complete bounded CSV/question, actor/workspace and output ceiling. The UI displays
the server's profile, exact decimal strings, local output and incomplete task/
usage evidence; visibility and scope changes discard private state and stale
results. The existing artifact draft and version lifecycle handle chosen output.
No native statistics implementation, new backend, grant, importer or provider is
introduced. [Source contract and files](TAURI_DATA_STUDIO.md).

This source increment adds no migration or model artifact. Actual model
availability, runtime acceptance, native build/distribution, activation and
production deployment remain pending. Task dependency028, synthesis successor029,
governance audit030 and remaining source reconciliation continue independently.
No prohibited validation, CI activity, model request or operational action ran.


## Project task dependency continuation · 2026-12-15

Prepared migration `20261215002800_project_task_dependencies.sql` adds bounded
prerequisite sets to the existing project tasks and board revision contract.
The authenticated backend derives readiness, unavailable prerequisites, allowed
transitions, dependency-edit permission and discard permission. Exact command
UUIDs bind actor, workspace, board, task, revision, complete prerequisite set and
explicit consent in existing immutable audit history. Changed sets advance the
board once; exact no-ops and idempotent replays have distinct confirmed receipts.
No task edge authorizes agent execution or an external effect.

Next.js, retained Python compatibility forms, Tauri, SwiftUI and Compose now
present those authoritative facts and exact prerequisite reviews. The response
receipt is kept separate from a potentially newer board snapshot. Scope changes
clear private state; native and browser clients fence or cancel stale requests.
Python forms retain CSRF and current-user binding. Source contracts, affected
files and retained limits: [PROJECT_TASK_DEPENDENCIES.md](PROJECT_TASK_DEPENDENCIES.md).

This unit is source implemented; overall source requirements remain incomplete.
Runtime acceptance, external activation, native signing/distribution and
production deployment remain pending. Approved model artifacts and live provider
eligibility remain external dependencies. No tests, builds, checks, browser or
database validation, migration replay, manual CI inspection or runtime activation
were performed. Historical migrations and both66000 originals are unchanged.
Next units: immutable final-synthesis successor029 clients, graph governance
audit030, and bounded neural process supervision with conservative resource release.

## In-flight source authority for streaming PCM · 2026-12-15

Extend the delivered026 source without changing any reviewed operation, range, resource or database contract. The existing private source resolver is re-read before, every five seconds during, and after the bounded source transfer; current actor/workspace/source version and worker fence must still match. The same existing fenced neural context read guards each consumed PCM socket invocation. On lost or unavailable authority, computation is disconnected, publication is suppressed, and a consumed attempt is conservatively left for existing durable reconciliation rather than replay. Concurrent observed authority loss takes precedence over completed work. The outer guard remains within the exact original grant and job deadlines. Anonymous spools close after the transfer task is cancelled and joined; no native release is inferred from coroutine/socket cancellation. Source files: `apps/core-api/streaming_pcm.py`, `apps/core-api/graph_media_authorization.py`, `apps/core-api/streaming_caption_worker.py`. Applies to Phase16/17, AAI-06/07/09 and S5/S6. Existing026/027/028 and prior source units are preserved. Separate concurrently recorded029 final-synthesis successors and030 governance audit identities remain reserved; no competing migration is introduced. Runtime acceptance and external activation remain pending. No tests, validation commands, CI inspection, migration application or operational actions were performed.

## Graph recovery observability · 2026-12-15

Forward migration `20261215003100_graph_recovery_observability.sql` extends the existing 020 service-only observer using 027's authoritative root uncertainty predicate and retained attempt tombstones. Counts are derived in one statement snapshot. Older roots with unresolved historical proof, receipt uncertainty or retained provider holds remain in the complete candidate population. The v3 identity-free response adds complete reconciliation-required, older reconciliation-required and explicit history-unresolved counts; detailed node states and erased-attempt counts remain bounded samples. Erased historical execution is not treated as current execution or released evidence. The workflow exporter validates the v3 contract and the private operations dashboard shows a separate complete reconciliation alert. Older observer schemas fail closed rather than report missing coverage as zero. Source files: `apps/core-api/graph_observability.py`, `apps/core-api/ops_dashboard.py`. Applies to Phases 13/21, AAI-07/09 and S5/S8. No new execution ledger, scheduler, privilege, data disclosure, or authorization. Preserve 029 and 030 as independently recorded concurrent continuations; 031 follows 027 and does not replace those changes. Runtime acceptance and deployment pending; no verification commands, tests, builds, CI inspection or migration application performed.

## Retained graph outcome presentation · 2026-12-15

Extend 027 and 031 without changing execution authority. The existing Python graph projection distinguishes an erased attempt from a live job: its current execution state is history-erased, its historical state remains separate, and unresolved effects still take precedence. An erased attempt cannot appear ready or have a current job identity. The shared projection is also used by the identity-free operator observer. Next.js, Python compatibility, Tauri, SwiftUI and Compose present authoritative reconciliation reasons, omitted work and historical-attempt evidence separately from live execution. New node approval/preview and single-node cancellation controls are suppressed for erased attempts; branch cancellation and grant revocation remain available under the existing backend contracts. No erased data is reconstructed, no new grant is created and no migration is added. Source: `apps/core-api/graph_routing.py`, `apps/core-api/graph_observability.py`, `apps/web/src/components/app-shell/route-chooser.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveRouting.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`, `apps/core-api/web_ai.py`. Phase13/20/21, AAI-07/08/09, S5/S7/S8. Concurrent029/030 remain reserved. Runtime acceptance, activation and deployment remain pending. No prohibited validation was run.

### Current objective wait presentation (2026-12-15)

The shared graph read projection exposes bounded, overlapping `objective_waits` derived from authoritative current node states: dependencies, authorization, resources, and released-evidence waits. It does not replace `objective_state`, alter a grant, introduce a durable ledger, or infer eligibility. Settled and expired roots do not acquire new waiting states. Reconciliation still takes precedence for the root; separately waiting branches remain visible. The official Next.js dashboard, Python compatibility profile, Tauri, SwiftUI and Compose consume the same backend facts. Operator metrics expose per-reason **sampled** root counts, which can overlap and must not be summed as a complete candidate count. Source implementation only; no validation, migration application, or runtime acceptance. No migration required; concurrent 029/030 remain reserved.

## Confirmed source continuation checkpoint · 2026-12-15

The current continuation started after the already delivered 026 streamed PCM,
027 graph outcome recovery and 028 project-dependency source at
`49fe04f91849388c7b25c3960b84ab1df322f47d`. Those migrations, the prior
entitlement, semantic, native audit and backup/recovery source, and concurrent
Tauri project/data work are retained.

Independently confirmed on PR #90:

| Commit | Increment |
| --- | --- |
| `f163450315cec09bce556d6e3bf841d0a1411892` | In-flight private PCM transfer and consumed chunk authority fencing, original deadlines and conservative reconciliation. |
| `e4c8d561a8c7e343e0ceb32b273b3426220edc94` | Migration 031, complete retained reconciliation counts, historical uncertainty and identity-free observer v3 with bounded samples. |
| `e5bee59c7cc6c8981914d566e46a1f2c680d0c06` | Retained erased-attempt and root reconciliation presentation across the official Next.js, compatibility Python, Tauri, Apple, Android and operator clients. |
| `74cba88b401ed9a49f6c3d18693cff9a34bc30da` | Shared overlapping current objective waits and sampled per-reason operator counts across those same clients; canonical durable outcomes unchanged. |

The confirmed functional-source head before this documentation checkpoint is
`74cba88b401ed9a49f6c3d18693cff9a34bc30da`, tree
`e4c56c71d4c62f4dd5a05034f0a5e11dc401d5dc`. This checkpoint changes
documentation only. Verify its resulting remote head separately. No historical
acceptance boxes or derived verified-task counts are changed.

029 final-synthesis successor and 030 graph governance audit were already
recorded as separate concurrent working units. Their prepared working source
was not available in this execution, and their delivery was not established.
Do not allocate their identities to another migration or infer their completion.
Reconcile those exact units against the live branch before publication, including
independent final model review, graph authorization/revision audit producers,
and retained native presentation. The 031 observer extends 027, not either
reserved migration. Maintain numerical migration ordering and do not apply or
replay migrations as part of this source continuation.

The overall Phase 04–21, AAI-01–09 and mandatory technology-stack source program
remains incomplete. Continue from the actual branch head with outstanding
neural process supervision/release and remaining phase/AAI/stack requirements
after reconciling the concurrent units. No new testing phase or runtime
acceptance claim is introduced. No tests, builds, lint, formatting or type
checks, browser/database verification, migration application/replay, CI
inspection or triggering, deployment, operations or external activation were
performed. PR #90 remains open, draft, and unmerged.


## Offline neural generator process containment

Source for Phases 16/17/21, AAI-06/07/09 and S5-07/S6-02/S6-03/S8-01/S8-04 now
supervises the bounded image, audio, video and PCM child through process-group
exit and reaping. Complete output frames require confirmed local collection;
uncertain collection prevents new admission on that supervisor. The broker
requires the capability in its private readiness check. Source and limits:
[neural process lifecycle](../operations/NEURAL_PROCESS_LIFECYCLE.md). Runtime acceptance, activation and deployment
remain pending. Unit 032 adds the durable single-invocation dispatch barrier,
uncertain-attempt retention and attempt-bound publication after confirmed local
process reaping. Reserved 029/030 are absent from
the fetched branch and no prepared source was present in this workspace. Their
recorded concurrent source still requires reconciliation.

## Unit 090 — attempt-bound neural compute holds (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. Forward migration `supabase/migrations/20261216002900_neural_compute_holds.sql` adds private dispatch-bound holds for the registered primary CPU/GPU allocation, including each streaming, long-form and video checkpoint. Admission and new dispatch refuse unresolved holds; expired leases, interruption, reconciliation and job erasure do not release them. Existing successful publication transitions release only their matching hold; independently authenticated release evidence still requires implementation. Historical surviving unresolved attempts are backfilled, but erased history is not reconstructed. Delegated speech device accounting, operator release reconciliation, UI/metrics coverage and runtime acceptance remain outstanding. This is cooperative admission accounting, not hardware utilization. Unit 089 (`6afe4b1`) prepared `20261216002800_neural_publication_boundary.sql` and tightened `apps/core-api/neural_worker.py` dispatch acknowledgements. Both original 66000 migrations and reserved 15000100 are untouched; reserved continuations 029/030 were delivered under 20261216000900 and 20261216000700 respectively, not recreated. No validation, migration replay, activation or deployment was performed.

## Unit 091 — continuously fenced neural work and non-replay (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. `apps/core-api/neural_worker.py` now reuses the existing bounded source-authority monitor for private source transfers and single-invocation, video-interval and long-form computation. It recomputes the remaining original deadline before socket transfer; a lost grant, fence, source version or unavailable context after admission is treated as uncertain. Existing streaming PCM already uses the same monitor. `supabase/migrations/20261216003000_longform_dispatch_no_replay.sql` prevents an existing unresolved long-form dispatch from being returned as fresh admission, including on the same fence. Unit 090 (`7bdacec`) adds retained primary device holds in `20261216002900_neural_compute_holds.sql`. Independent supervisor receipts, delegated CPU holds, safe operator release and remaining client/metrics parity are still open. Runtime acceptance and migration application remain pending. No tests, verification commands or CI actions were performed.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

Graph execution retains its current revision, grant and node outcome semantics. Expose authoritative neural execution facts on the existing objective node projections, without manufacturing evidence for erased attempts. No graph-bound replacement is admitted by the standalone review RPC. Unit 102 must integrate an immutable prior-attempt-aware reviewed successor with current aggregate budget and fresh exact graph grants.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 reviewed intake and local teams

Accepted source-free local intake can initiate a separately confirmed request or reviewed bounded text team. The immutable graph remains local to the existing durable worker and uses measured prompt admission and membership and entitlement checks. The existing route-root graph controller still owns cross-capability execution. Unit 134 admits exact document and memory refs for an eligible direct local call. Binding source-backed teams and mixed operations to the controller remains open.

[Batch 02 checklist and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

The first local output supplies real root evidence. A proposal digest anchors revision one. Exact grants, local output limits, source retention and the legacy graph envelope still apply. Joins that lose a direct root input are refused.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

Review each media byte digest and each Gemini transfer independently. Recheck retained evidence before reuse. Downstream operations retain their own grant requirements.

[AAI-02 and AAI-03 evidence](BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.
