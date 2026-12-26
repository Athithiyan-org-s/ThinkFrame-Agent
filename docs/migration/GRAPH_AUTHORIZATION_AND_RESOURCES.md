# Exact graph operations, revisions and resource attribution

This source continuation extends PR #90 on `feat/thinkframe-autonomous-integration` against `Develop`. Its starting remote commit is `05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da`, confirmed through the authenticated connector. That commit has the same source tree as preserved local checkpoint `1f1047a6658bf8789cfc0b8c91ecd4b017503b88`. The preceding client-authorization delivery is remote `158cd67c422783c53103439e66d70afa788f45fc`, equivalent to local `92557caaf77dfd0c3390e2decdfadd7b9fcfc22b`.

This document describes source behavior. Runtime acceptance, migration application, external activation, platform builds and deployment remain separate pending activities. No test, build, lint, formatting/type check, browser/database validation, migration replay or manual CI operation was run. Historical SQL, both original 66000 sources, PR #92 reconciliation and reserved staging identity15000100 remain preserved.

## Operation-specific grants

The existing `route_roots`, `route_legs`, `route_decisions`, durable jobs, workflow progress, authorization history, neural-media jobs, local prompt reservations, Gemini quotas and compute allocations remain authoritative. The workflow scanner and internal `graph_advance` operation remain the only graph controller. Redis supplies wakeups; it does not establish admission or completion.

| Operation | Independent review and consent | Admission and execution |
| --- | --- | --- |
| Fixed-input pure tool or knowledge | Existing `authorize_graph_nodes` contract and current graph/node identity | Existing workflow queue, actor/workspace policy, checkpoints and fenced tools/knowledge RPC |
| Registered neural media | Source-version metadata and independently read source/caption byte hashes; exact registered deployment, model artifact, physical device, generation settings, output and processing ceilings | Existing neural job, source reread, deployment/worker/capacity checks, atomic root holds, fenced private publication |
| Registered local model | Complete final prompt, loaded-tokenizer measurement, prompt digest, registered model/artifact/device, runtime and context profile, generation allocation and released dependency receipts | Coordinator creates one existing prompt reservation; the worker adopts that exact reservation under its current fence and independently remeasures before dispatch |
| Gemini | Exact final request, supported model, credential revision, count/usage contract and independent affirmative inference and context-transfer choices | Existing strict-free readiness, independent quota reservation, root budget, ordinary single-flight/effect-capacity checks, worker fence and independently settled usage |

Graph approval does not authorize future unknown content. Dependent prompt composition uses only current released evidence. Changed prompt, receipt, source bytes, source version, deployment, credential or operation requires a new exact review. Generic fixed-input grants cannot authorize model or media work. Model grants do not enable inner unreviewed planning, tools or specialists; the graph node is the reviewed call. Intermediate and final synthesis use the same measured prompt and reservation lifecycle.

The returned approval is a grant receipt, not proof of admission. All retained clients validate caller/workspace/root/node/request/decision identity, show the confirmed grant and reload the authoritative graph. They distinguish dependency waits, resource waits, additional approval, queued/running/released work, failure, cancellation and reconciliation. Next.js remains the official web application; Python-rendered forms remain explicit compatibility. Tauri uses its existing Rust-owned authenticated fixed-origin bridge. SwiftUI and Compose retain native session and lifecycle boundaries.

Local reservations are not duplicated by coordinators and specialists. Specialist dispatch consumes the measured authorization once, followed by non-consuming lease/measurement rechecks. Missing completion and usage evidence remain conservative. Gemini counting, transfer permission, inference permission, quota reservation, reported usage and independent zero-cost evidence remain distinct. Uncertain hosted requests are not replayed.

## Immutable adaptive revisions

Migration011 adds bounded append-only plan revisions, proposals and observations to the existing root. The retained original planner digest is separate from the current revision digest. Every accepted revision records previous/new graph identities, reason, proposing actor/controller, changed/added/removed nodes, dependencies, capabilities, released receipts, old attempts, replacement lineage and authorization state.

The Python observer can propose a replacement specialist, another available registered local deployment, a smaller output allocation after a context or budget change, a safe pre-dispatch retry, or partial synthesis over retained released evidence. The observer is advisory: it cannot authorize, reserve or dispatch its proposal. The existing scanner observes blocked roots with a stable observation digest and cooldown; unchanged observations do not create an endless queue loop.

Acceptance requires the exact proposal and current revision, a fresh authoritative observation, reread released receipts and explicit caller confirmation. Activation currently requires a quiescent boundary: no active attempt or unresolved external effect. An already attempted operation is immutable; reassignment receives a fresh node identity. An admitted final `finish` attempt cannot be silently replaced or reopened. Remaining grants are revoked when the graph digest changes; unchanged released evidence may be retained but no execution grant carries forward automatically. An accepted plan grants no execution or context-transfer permission. All five retained clients read observations/history, request backend-generated alternatives, inspect complete plans and accept only the exact proposal with separate confirmation; they check the returned previous/new revision identity and explicit execution_authorized:false receipt.

Current bounds are eight graph revisions, sixteen proposals, sixty-four observation receipts and the existing graph/root attempt and byte limits. This implements bounded safe adaptation, not unrestricted live replacement. Omitted work remains visible in partial root outcomes. Erasure removes historical payload copies while retaining permitted identity and receipt-digest metadata.

## Resource records and configurable ceilings

Migration012 reads the existing token, provider, media, compute and job ledgers in their own units. It adds immutable fenced worker-duration receipts and per-operation workflow observations. Both are accounting ledgers over existing jobs, not queues or dispatch authority.

| Evidence | Meaning and limits |
| --- | --- |
| Local tokenizer reservation | Exact measured input, reserved output, prompt identity and retained settlement; an unmeasured or unresolved output stays unknown |
| Gemini quota and usage | One independently scoped reservation total and provider-reported input/output/total; zero-cost evidence is returned only when the actual matching receipt is retained |
| Compute interval | Reserved and occupied CPU/GPU lease time, with physical device/route identity where retained; cooperative occupancy is not hardware utilization or VRAM partitioning |
| Worker duration | Monotonic elapsed handler time reported under the current attempt and fence; it does not refund unresolved reservations |
| Tool/knowledge observation | Individual attempt identity, input digest, elapsed call time, outcome and whether a response was received; retries remain separate and absent responses are not counted as confirmed invocations |
| Logical workflow completion | Retained successful node result, separate from attempted or confirmed calls |
| Media generation | Reviewed wall/CPU/storage ceilings, actual hash-bound private output bytes, publication/erasure state and conservative unknown processing |
| Caption storage | Bytes for each retained immutable edit revision, separate from the original generated artifact |
| Queue and coordination | Current slots, database-clock wait intervals and measured controller overhead, without converting them into model-token charges |

The authenticated `root_resources` operation returns complete retained totals and at most512 detail records, explicitly indicating truncation and missing evidence. Deleted records are not reconstructed. Hardware utilization is explicitly unavailable in this ledger; the independently configured telemetry path remains separate. Historical media uncertainty and reservations above a ceiling remain visible; remaining capacity is never negative and overcommit is reported separately.

An owned root can configure seven ceilings with explicit consent and an exact current budget revision/digest: local input/output tokens, Gemini total tokens, media request count, media wall seconds, media CPU seconds and media storage bytes. Changes append immutable budget history, cannot forgive outstanding reservations and cannot exceed platform bounds. Route admission and coordinator/specialist reservation preserve configured lower ceilings. Changing a budget does not activate a model, grant a tool, prove free eligibility or transfer context. A pending exact contract whose resource binding changes needs renewed review.

## Caption lifecycle

Migration010 and `caption_revisions.py` retain generated SRT/WebVTT as the original source-linked revision and add immutable user edits with optimistic version/hash fencing. Text-only edits preserve cue order and timestamps; origin and language metadata distinguish generated, user-edited and unspecified values. Read, history, append, authenticated export and explicit erase use the existing neural artifact and current actor/workspace/source/receipt boundary. Next.js, Python compatibility, Tauri, SwiftUI and Compose expose the same lifecycle.

There are at most63 edit revisions and a reserved final erasure revision. History remains metadata-only after source revocation; cues and bytes cannot be read or edited through a revoked source. Original generated evidence is never overwritten by an edit. Arbitrary timestamp correction, verified realignment, regeneration and long-form chunk processing are separate remaining units; this source does not fabricate alignment.

## Prepared migration dependency order

| Migration | Purpose and dependencies |
| --- | --- |
| `20261215000600_graph_media_authorization.sql` | Typed media grants, exact source hashes, bounded holds, controller extension, fenced publication/settlement/retention; depends on005 and original media/dispatch contracts |
| `20261215000700_gemini_count_contract_repair.sql` | Idempotent complete count evidence contract, preserving supported model identity and separate usage/zero-cost settlement |
| `20261215000800_specialist_prompt_reauthorization.sql` | Non-consuming recheck after the existing one-use specialist dispatch authorization |
| `20261215000900_graph_model_authorization.sql` | Typed local/Gemini grants and existing-controller/worker integration; depends on006–008 and exact tokenizer/quota ledgers |
| `20261215001000_caption_revisions.sql` | Immutable caption edits and private lifecycle over existing neural artifacts |
| `20261215001100_adaptive_graph_revisions.sql` | Bounded revisions, failure/capability observations, proposals and explicit fenced acceptance; depends on operation-specific grants |
| `20261215001200_root_resource_attribution.sql` | Worker/operation receipts, root resource read/configure and configured budget enforcement; depends on006/009/010/011 |

The staging utility additionally recognizes the exact original61000 blob with malformed function delimiters and the exact62000 count-contract source. Only unapplied offline copies receive the recorded repair; already recorded versions and historical source files remain unchanged. The007 contract is idempotent when selected both for the earlier staged copy and its later forward identity. No staging or migration execution occurred in this source session.

## Continuing scope

The broad phase and eight-sprint checklists remain incomplete. Continue source work on bounded long-form media and timestamp provenance, caption regeneration/alignment with retained evidence, complete GPU/training lifecycle, shared connector and marketplace gaps, enterprise entitlements and administrative parity, wider native capabilities and remaining operational definitions. Cross-engine accounting still depends on actual worker/provider receipts and must retain unknowns. Automatic observation and proposal generation do not replace user approval at changed payload or external-effect boundaries.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.
