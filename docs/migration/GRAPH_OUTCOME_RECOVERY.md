# Graph outcomes, cancellation and retained attempt identity

## Source status

Prepared on 2026-12-15 for the existing integration branch and PR #90. This unit extends the existing PostgreSQL controller, route roots, route legs, authorization history and workers. It does not introduce a scheduler, queue, authorization service or replacement accounting ledger.

Source files:

- `supabase/migrations/20261215002700_graph_outcome_recovery.sql`
- `apps/core-api/graph_adaptation.py`

The forward migration depends on the graph lifecycle, media authorization, model authorization, immutable revisions, resource attribution, entitlements and media chunk definitions from migrations 005, 006, 009, 011, 012, 013, 014 and 017. The new 026 streaming PCM contract uses the same chunk attempt and process-release fields. Original migrations remain unchanged. The migration has not been applied or replayed, and no automated tests, builds, lint, type checks, browser validation, database validation or CI inspection were performed under the implementation-only policy. Runtime acceptance remains pending.

## Corrected behavior

### Cancellation participates in dependency evaluation

The original dependency fold now reads the current graph's append-only cancellation markers before deriving descendant readiness. A cancelled, unadmitted node is terminally cancelled. Its ordinary descendants remain blocked; final fan-in can explicitly account for an unavailable branch using the existing partial-synthesis rules. Running work and uncertain work remain pending or blocked through the dispatch projection.

Final synthesis still needs an exact final-prompt review, loaded-tokenizer measurement, independent authorization and resource reservation. Cancellation does not authorize a changed prompt or turn an unknown effect into a terminal failure. Previously released evidence is still read through the existing current-source, privacy, retention and receipt checks.

The advisory planner receives an explicit `cancellation_requested` fact. It does not propose an automatic specialist replacement that reinstates a user-cancelled branch. It also does not propose a final-node replacement after an attempt is bound or while the root requires uncertain-effect reconciliation. Other already-authorized, independent branches can continue through the existing controller.

The observation extension replaces the underlying `graph_adaptation_before_capability_policy` projection. Migration018's existing outer capability-policy filter and canonical observation digest remain in place; callers still use `graph_adaptation_observation`. Current entitlements and workspace restrictions therefore continue to constrain proposed capabilities.

### Active execution differs from unresolved execution

The shared `private.graph_revision_job_unresolved` predicate now serves dependency projection, revision acceptance and root outcomes. Normal current local dispatch and Gemini claims remain in progress. Uncertain states retain priority over cancellation and expiry.

| Existing authoritative evidence | Graph behavior |
| --- | --- |
| Local prompt dispatched under the current active worker fence | Running; descendants wait |
| Local prompt marked uncertain, or dispatched without its current active owner | Reconciliation required; descendants remain blocked |
| Gemini claim with its current active durable owner | Running; descendants wait |
| Ambiguous Gemini effect, lost claim owner, or settled usage without matching independently verified zero-cost receipt | Reconciliation required; no replay |
| Active media reservation and current-fence chunk process | Running; descendants wait |
| Unresolved media reservation, terminal reserved hold, or interrupted/stale/terminal chunk lacking confirmed process release | Reconciliation required; descendants remain blocked |
| Root media-history uncertainty or erased unresolved execution proof | Reconciliation required, including after cancellation or expiry |
| Fully released final result with omitted or unavailable work | Partially completed |

The media check covers the shared long-form chunk ledger used by audio and video. A terminal parent or a replacement fence is not proof that an earlier process was reaped. Retained processing ceilings remain charged. The migration does not reinterpret compute lease intervals as hardware utilization, replace quota receipts, settle reservations, refund resources or authorize a provider call.

The original dependency projection under `private.review_route_graph_before_auto_advance` propagates the same uncertainty facts through multi-parent dependencies. A root-only label would be insufficient: descendants must remain fenced before their operation-specific review and admission.

### Erasure cannot make an attempted node appear new

Before an existing child job is removed, PostgreSQL appends a content-free attempt tombstone to its existing route root. It preserves the job ID, node identity, admission revision, graph revision, job kind, attempt, fence, last known state and erasure timestamp. Relevant provider request IDs remain attached to the root so independent Gemini reconciliation can continue after the private job is deleted. No prompt, source excerpt, artifact bytes, credential or generated output enters this history.

Tombstones are append-only and retain their ordinal prefix. Repeated deletion cannot append another record for the same job. Erased node IDs cannot be reused, edited into a new attempted operation or counted as unadmitted work by revision proposals. Projection marks an erased attempted node unavailable, and never silently queues it again under an old grant. Replacement proposals retain the previous attempt's ID and fence when that metadata remains available.

The lifetime route-admission counter is independently constrained to 0–16 by the existing root contract; plan revisions are independently bounded to 8 and do not reset that counter. The tombstone array allows 128 entries, covering the product of those independent bounds without expanding either admission limit. Each entry is bounded to 8 KiB, with at most 64 provider request IDs; the entire array is bounded to 1 MiB. Current governed Gemini objectives permit their original call and at most three children. Nothing is silently truncated when a plan revision removes earlier nodes.

For previously erased exact Gemini graph admissions, the migration uses only retained, matching grant and quota identities. Missing admission ordinals, attempt numbers, job outcomes and erasure timestamps remain null. Independent quota settlement can therefore resolve these requests without an unconditional permanent flag. Their raw execution state is `history_erased`; the normal client projection continues to present an unavailable or blocked node.

If an older admission has no independently retained identity, the root records `graph_history_unresolved`. Its unknown admission gap blocks new node admission because the system cannot determine which node previously ran. It does not fabricate a tombstone, restore an erased prompt or guess an execution result.

The existing media-history flag and the new general history flag preserve uncertainty when retention deletes unresolved proof rows. Confirmed media publication is reconciled through the existing receipt path before erasure is classified. Separately retained Gemini quota rows remain independently reconcilable. A missing private local reservation or an unconfirmed media process whose proof has been erased cannot be declared settled through these APIs; the root remains explicitly blocked for reconciliation.

### The existing scanner observes roots without operation grants

The service-only `enqueue_pending_graph_advances` scanner now considers every current bound root, including roots whose authorization history is empty. The existing per-node eligibility predicate still decides whether there is authorized execution or a due advisory observation. Observation can append only a bounded observation or proposal; it does not authorize inference, context transfer, media processing, external effects or resource reservations.

The existing 30-second observation cooldown, observation-digest deduplication, 64-observation limit, 16-proposal limit and three workflow process slots remain in force. The fair scan still considers at most 100 roots, orders by the last scan cursor, uses `SKIP LOCKED`, retains the root advisory lock and avoids duplicate active controllers. An index supports this existing cursor.

Each root is inspected in a separate PL/pgSQL subtransaction. Its cursor advances outside that block. A failing root's writes and any controller admission roll back together, while later roots remain eligible for consideration. Private root metadata records only the last SQLSTATE and failure timestamp, with a 30-second error retry cooldown. Authorization and history faults never become readiness. Cancellation of the database operation still propagates. All actor, role and claims settings are restored after each root and on fatal exits.

## Existing API compatibility

There is no new public mutation or worker RPC. Existing graph review and adaptation routes return the corrected projection.

Additional read metadata:

- Graph `reconciliation_reason`: `RETAINED_EXECUTION_HISTORY_UNAVAILABLE`, `MEDIA_HISTORY_UNAVAILABLE`, `UNSETTLED_EXECUTION_REQUIRES_RECONCILIATION`, or null.
- Graph `execution_history_erased`: whether a retained attempt tombstone exists.
- Node `attempt_erased` and `erased_attempt_state`: whether the durable attempt was erased and its state when known.
- Adaptation observation `cancellation_requested`: the current exact graph-node cancellation marker.

The existing canonical execution and authorization states remain authoritative. Clients must not infer execution success from a tombstone, a retained grant, a quota count, a reserved capacity number or a cancellation request. Source erasure cannot authorize recovery or release capacity.

## Remaining boundaries and next source work

This unit closes the identified cancellation-fold, active-versus-uncertain, retention-identity and observation-scanner gaps. It does not establish completion of all Phases 04–21 or AAI requirements.

The existing graph grammar requires the terminal node ID `finish`, and accepted revisions prohibit replacing an already attempted final node. Safely creating a new final-synthesis attempt after a settled final failure therefore remains a separate source unit: it requires an immutable successor identity, compatible final-node graph semantics, renewed exact prompt authorization and the same reservation/settlement rules. This migration retains the current prohibition.

Unknown historical local/media proof remains a real reconciliation limitation when its underlying private records were erased. No automatic source component can recover deleted prompts or prove an absent process receipt. Independent retained Gemini receipts may still settle their exact requests. Runtime acceptance, model/provider activation and production deployment remain separate pending statuses.

## Graph recovery observability · 2026-12-15

Forward migration `20261215003100_graph_recovery_observability.sql` extends the existing 020 service-only observer using 027's authoritative root uncertainty predicate and retained attempt tombstones. Counts are derived in one statement snapshot. Older roots with unresolved historical proof, receipt uncertainty or retained provider holds remain in the complete candidate population. The v3 identity-free response adds complete reconciliation-required, older reconciliation-required and explicit history-unresolved counts; detailed node states and erased-attempt counts remain bounded samples. Erased historical execution is not treated as current execution or released evidence. The workflow exporter validates the v3 contract and the private operations dashboard shows a separate complete reconciliation alert. Older observer schemas fail closed rather than report missing coverage as zero. Source files: `apps/core-api/graph_observability.py`, `apps/core-api/ops_dashboard.py`. Applies to Phases 13/21, AAI-07/09 and S5/S8. No new execution ledger, scheduler, privilege, data disclosure, or authorization. Preserve 029 and 030 as independently recorded concurrent continuations; 031 follows 027 and does not replace those changes. Runtime acceptance and deployment pending; no verification commands, tests, builds, CI inspection or migration application performed.

## Retained graph outcome presentation · 2026-12-15

Extend 027 and 031 without changing execution authority. The existing Python graph projection distinguishes an erased attempt from a live job: its current execution state is history-erased, its historical state remains separate, and unresolved effects still take precedence. An erased attempt cannot appear ready or have a current job identity. The shared projection is also used by the identity-free operator observer. Next.js, Python compatibility, Tauri, SwiftUI and Compose present authoritative reconciliation reasons, omitted work and historical-attempt evidence separately from live execution. New node approval/preview and single-node cancellation controls are suppressed for erased attempts; branch cancellation and grant revocation remain available under the existing backend contracts. No erased data is reconstructed, no new grant is created and no migration is added. Source: `apps/core-api/graph_routing.py`, `apps/core-api/graph_observability.py`, `apps/web/src/components/app-shell/route-chooser.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveRouting.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`, `apps/core-api/web_ai.py`. Phase13/20/21, AAI-07/08/09, S5/S7/S8. Concurrent029/030 remain reserved. Runtime acceptance, activation and deployment remain pending. No prohibited validation was run.

### Current objective wait presentation (2026-12-15)

The shared graph read projection exposes bounded, overlapping `objective_waits` derived from authoritative current node states: dependencies, authorization, resources, and released-evidence waits. It does not replace `objective_state`, alter a grant, introduce a durable ledger, or infer eligibility. Settled and expired roots do not acquire new waiting states. Reconciliation still takes precedence for the root; separately waiting branches remain visible. The official Next.js dashboard, Python compatibility profile, Tauri, SwiftUI and Compose consume the same backend facts. Operator metrics expose per-reason **sampled** root counts, which can overlap and must not be summed as a complete candidate count. Source implementation only; no validation, migration application, or runtime acceptance. No migration required; concurrent 029/030 remain reserved.
