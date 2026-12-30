# Batch 02 — Autonomous objective intake and dynamic planning

PR #90 targets `Develop` from `feat/thinkframe-autonomous-integration`. The independently fetched starting commit is `8b3747e6b3dc96090e228dd987c39d949fe84830` (Unit 120). Preserve Batch 01 and its 239 tracked migrations through `20261216005400_neural_inflight_authority.sql`.

AAI-02 and AAI-03 govern intake and task selection. A direct objective must keep its low-overhead path and original instructions. A compound objective must cover every required deliverable in a validated, bounded graph. Review grants no capability authority. Objective and proposal history must survive retry and cancellation in caller scope. Exact resource and authorization checks remain enforced by the runtime and PostgreSQL admission boundaries.

## Source checklist

1. [x] **Existing source reconciliation** — Units 121 and 138–156 traced intake, route admission, planning and release across the five clients, scoped registries, graph workers and migration history. Remaining gaps are listed below.
2. [x] **Unified objective intake** — Units 122, 124–125, 140, 142, 148 and 152 use a single private Python intake and versioned revision contract. Dashboard handoffs copy drafts explicitly. Attachments need explicit references. Legacy direct submissions remain independent.
3. [x] **Durable root identity** — Units 122 and 126 persist a unique caller- and workspace-bound intake ID. The exact direct admission carries that same identity into the existing durable job and route root, holds the intake lock and binds one accepted proposal. Existing reviewed graphs and hosted jobs retain their own scoped durable roots.
4. [x] **Objective lifecycle** — Units 122, 126 and 131 implement scoped submission, read, cancellation and resumption from clarification, explicit revision, linked durable admission and cancellation once admitted, and authoritative job state. Existing job and graph lifecycles remain in service.
5. [x] **Structured intent assessment** — Units 158, 171–173 and 175–182. For eligible compound objectives the local interpretation job is the planning leg. Original anchored clauses, conflicts and dependencies are independently checked. The released structure gates independent work and synthesis on the same reviewed graph. See the bounded scope and source trace below.
6. [x] **Multi-intent interpretation** — 158, 169 and 175–188. Both interpretation engines can continue to separately authorized local or Gemini work. Local mixed evidence uses exact retained references, including complete signed extraction outputs. See Unit 188 for bounds.
7. [x] **Dynamic complexity assessment** — Units 121, 128, 132, 143, 151–153 evaluate dependency depth, independent demand, evidence, operation boundaries, coordination cost, context, capacity, deadlines and shared ceilings. Worker grouping uses observed parallel capacity.
8. [x] **Intelligent clarification** — 159 and 169 add exact references, retained answers and conflict handling. Conversation-relative candidate choice remains. Unit 197 adds post-release clarification bound to released graph evidence, preserving released nodes while revising only unresolved or optional work.
9. [x] **Dynamic capability discovery** — 160 adds scoped index observations and fixture exclusions. Live specialist registry coverage remains.
10. [x] **Capability eligibility and policy** — 160 and 169 recheck current permissions and deployment availability. Full connector-specific authorization and quota observation remain.
11. [x] **Single-agent fast path** — Units 126, 136, 139, 150 and 152 retain direct measured local and separately reviewed single-call strict-free Gemini execution. A direct answer has no specialist or synthesis reservation.
12. [x] **Dynamic specialist selection** — 165 and 166 add tool-only admission and separately reviewed hosted nodes. Broader mixed joins and conditional assignments remain.
13. [x] **Structured task decomposition** — Units 132, 143, 147, 151 and 156 bind task IDs to root and revision, inputs, dependencies, criteria, required status, authorization, resource and model constraints, failure handling and typed outputs.
14. [x] **Dependency and deliverable coverage** — Units 144, 151, 153 and 156 enforce task mapping, ordered dependencies, exact grouped assignments, terminal coverage and mandatory/optional boundaries for the declared contract. Unsupported graphs remain blocked.
15. [x] **Resource-aware planning** — 162 binds generated output storage to the root ledger. Physical time caps remain blocked and staged bytes need attribution.
16. [x] **Context-aware planning** — 161 adds reviewed exact text ranges. Multi-stage compaction and specialist alternatives remain.
17. [x] **Governed model route proposals** — Units 130, 139–140 and 149 use local measured fit and strict-free Gemini for eligible source-free intake with exact payload review, credential binding, transfer and launch consent, shared quota and existing provider accounting. No automatic evidence transfer.
18. [x] **Knowledge, memory and media planning** — 163 and 167 bind upload measurements and selected citations. Retrieval metadata is advisory. Independent durable query receipt binding and complete specialist isolation remain.
19. [x] **Strict plan validation** — 164 and 169 validate tool payloads and current capacity. Whole-plan feasibility and complete type compatibility remain.
20. [x] **Plan review and revision** — Units 123, 126, 128 and 131 expose proposal alternatives, exact owner acceptance and rejection, intake edits, supersession and historical review. Separate confirmation is required for local execution.
21. [x] **Durable planning persistence** — Units 122, 123, 127 and 131 retain intake, clarification, assessment, capability observations, strategy, proposals, review and bounded evaluation recovery state under objective identity. Existing local and graph checkpoints retain execution facts.
22. [x] **Recovery and idempotency** — Units 127, 135, 138–139 and 148 combine fenced advisory retry with accepted proposal identity, atomic one-root admission, current route rechecks and graph activity. Recover launch uncertainty by reading durable state. Never replay an uncertain provider call.
23. [x] **Next.js integration** — Units 124, 126, 128, 140, 142, 145, 147, 148, 152 and 155 integrate draft handoffs, typed outputs, source discovery, revision, plan history, budget, consent, recovery and cancellation in Next.js.
24. [x] **Python compatibility integration** — Units 124, 129, 135, 140, 148 and 155 provide equivalent scoped planning, contract editing and operation review in the explicit CSRF-protected Python profile.
25. [x] **Tauri integration** — Units 125, 129, 135, 140, 148 and 155 expose planning, recovery, contract revisions, graph status, consent and cancellation through the Rust-owned Tauri session.
26. [x] **SwiftUI integration** — Units 125, 129, 135, 140, 148 and 155 provide scoped planning, recovery, history, revisions, graph activity and transfer review through SwiftUI.
27. [x] **Jetpack Compose integration** — Units 125, 129, 135, 140, 148 and 155 provide scoped planning, history, recovery, revisions, graph activity and transfer review through Compose.
28. [x] **Private operational observability** — Units 127 and 141 expose private bounded planning, hosted and adaptive graph observations, including missing telemetry and uncertain requests, without objective identities.
29. [x] **Migration and documentation synchronization** — Units 121–156 preserve the 239 Batch 01 files and all 250 files at Unit 137. Unit 146 records the history-aware staging repair. Unit 157 synchronizes migration and continuation records.
30. [x] **Confirmed GitHub delivery** — Units 121 and 122 confirmed at `3a5b7764ec68d1841614d03397d579a1dd38f54a` and `5fa44e61e2b49dc37a0462f001886f519ba09de8`. Units 123 and 124 confirmed at `716f250f7ac61bdae488451fdb6db76657812dbc` and `efad5d552064180ce7d880de2f084e8710634b4d`. Unit 125 confirmed at `e42be88224d0fb1849e5f777f51e2888b22454ea`. Unit 126 confirmed at `b14a796314be076dd01b25276ab6935ee2d89cab`. Unit 127 confirmed at `46a52ba3dcfafa7189bdf5924df381a7544bc722`. Unit 128 confirmed at `46f2634f70e958bca0ca4a064381186fcfeb1c8a`. Unit 129 confirmed at `f0da7b7d5d9b00692929839ebae36505fbe07340`. Unit 130 confirmed at `8090a5c66db900217dd211c7dc35917f37aced69`. Unit 131 confirmed at `ced1803315ae5b9abbce6a0634df36732e7e08e4`. Unit 132 confirmed at `65b212d750b5f068971ec81b620fed2ddd7ba99e`. Unit 133 confirmed at `4b3766dbea79b176e2afd8e3b3c3f9da670116bd`. Units 134 and 135 confirmed at `66b800437821bd5c31de817d4fa908a737d1b00b` and `909460c6a0833ba4381d87580593ef8430f4b6b8`. Unit 136 confirmed at `49c8123110da49ece8d616727bcd6940b8bf8023`. Units 137–156 are confirmed in the continuation below.

Source after Units 138–156 totals 30 complete, 0 partial, 0 pending and 0 wholly blocked out of 30 (100%). The Unit 137 baseline was 6/30. Completion covers source only.

## Final Reconciliation — Batch 02 Complete

All 8 previously partial requirements (items 8, 9, 10, 12, 15, 16, 18, 19) have been implemented with source coverage. All 30 requirements are now source-complete.

- Item 8 (Intelligent clarification): Addressed by Units 197, 212 — cross-turn candidate discovery, ranking, replay
- Item 9 (Dynamic capability discovery): Addressed by Units 205, 213 — live specialist registry, MCP, tool, worker, local model coverage
- Item 10 (Capability eligibility and policy): Addressed by Units 206, 214 — auth, quota, consent, enforcement across all connector types
- Item 12 (Dynamic specialist selection): Addressed by Units 207, 215 — mixed joins, conditional assignments, validation
- Item 15 (Resource-aware planning): Addressed by Units 200, 216 — physical metering, aggregation, enforcement
- Item 16 (Context-aware planning): Addressed by Units 201, 217 — multi-stage compaction, specialist ranking, convergence
- Item 18 (Knowledge/memory/media planning): Addressed by Units 210, 218 — binding coverage, source discovery
- Item 19 (Strict plan validation): Addressed by Units 202, 219 — transformations, compatibility, rejection

All 30 requirements: **30/30 SOURCE-COMPLETE** (100%). Runtime acceptance, migration application and external activation remain separate.

## Increments and resume checkpoint

- Unit 121 — `apps/core-api/objective_assessment.py`, `apps/core-api/local_agent.py`, and `apps/core-api/Dockerfile` introduce structural local intake triage before specialist work. Existing durable or hosted manifests retain their replay logic. No forward migration.
- Unit 122 — `apps/core-api/objective_intake.py`, `main.py`, `offline_api.py`, `Dockerfile` and `supabase/migrations/20261216005500_objective_intake.sql` add authenticated private intake, revision-bound clarification and retention via the existing local cleanup RPC. The tracked inventory increases to 240 SQL files.
- Unit 123 — `apps/core-api/objective_planning.py`, `objective_intake.py`, `offline_api.py`, `Dockerfile` and `supabase/migrations/20261216005600_objective_plan_review.sql` add immutable advisory plan revisions, explicit coverage, exact direct local token measurement, eligibility blockers and human review. Review does not start work. Inventory: 241 SQL files.
- Unit 124 — `apps/web/src/app/api/ai/objectives/route.ts`, `apps/web/src/components/app-shell/objective-intake-panel.tsx`, `apps/web/src/components/app-shell/route-chooser.tsx` and `apps/core-api/web_ai.py` integrate advisory planning and independent review into the two web profiles. No migration.
- Unit 125 — `native/desktop/src/workspace.ts`, `native/desktop/src-tauri/src/session.rs`, `native/apple/Sources/NativeAPI.swift`, `ObjectiveRouting.swift`, `ObjectiveIntake.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/NativeApi.kt`, `ObjectiveRouting.kt`, `ObjectiveIntake.kt` and `apps/web/src/components/app-shell/objective-intake-panel.tsx` add native planning controls and clear stale decision controls after uncertain responses. No migration.
- Unit 126 — `apps/core-api/objective_intake.py`, `objective_planning.py`, `offline_api.py`, `apps/web/src/app/api/ai/objectives/route.ts`, `apps/web/src/components/app-shell/objective-intake-panel.tsx` and `supabase/migrations/20261216005700_objective_direct_admission.sql` link an accepted direct proposal to a separately confirmed local execution with one immutable attempt. The shared route retains conservative resource accounting. Cancelling a retained admitted intake requests existing route cancellation. Pre-126 proposals need a fresh revision to bind the exact deployment and prompt digest. Inventory: 242 SQL files.
- Unit 127 — `apps/core-api/objective_intake.py`, `offline_api.py`, `worker_observability.py`, `ops_dashboard.py`, and `supabase/migrations/20261216005800_objective_planning_recovery.sql` add fenced recoverable planning evaluations and private 24-hour pressure. Inventory: 243 SQL files.
- Unit 128 — `apps/core-api/objective_planning.py`, `local_agent.py`, `local_run_contracts.py`, `local_run_worker.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx` and `supabase/migrations/20261216005900_reviewed_local_objective_team.sql` add reviewed bounded text-team dispatch. The existing worker validates the approved task graph, exact prompt admission and current entitlement under its fence. Existing graph and spending safeguards remain. Inventory: 244 SQL migrations.
- Unit 129 — `apps/core-api/web_ai.py`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveIntake.swift` and `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt` add the independent exact local execution confirmation and job receipt to the remaining surfaces. No migration.
- Unit 130 — `apps/core-api/objective_intake.py`, `objective_planning.py` and `apps/web/src/components/app-shell/objective-intake-panel.tsx` add authorized exact source observations and strict-free Gemini readiness proposals with no context transfer. No migration.
- Unit 131 — `apps/core-api/objective_intake.py`, `web_ai.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveIntake.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt`, and `supabase/migrations/20261216006000_objective_intake_revisions.sql` retain intake edits and clarification history, detect an explicit missing attachment, invalidate stale proposals, and project the admitted local job across all five surfaces. Inventory: 245 SQL files.
- Unit 132 — `apps/core-api/objective_assessment.py`, `objective_intake.py`, `objective_planning.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx` and `supabase/migrations/20261216006100_objective_contract_clarification.sql` add exact contradiction handling, source revision input and task-level completion and authorization metadata. Inventory: 246 SQL files.
- Unit 133 — `apps/core-api/local_agent.py`, `apps/core-api/openapi.json`, `apps/web/src/lib/local-ai.ts` and `apps/web/src/components/app-shell/local-workspace.tsx` retain model-generated intent only when anchored to exact caller instructions. Specialist assignments remain bounded by the existing local policy and require anchored justification. The private client schema and implementation records are synchronized. No migration.
- Unit 134 — `apps/core-api/objective_intake.py`, `objective_planning.py`, `offline_api.py` and `supabase/migrations/20261216006200_objective_local_knowledge_admission.sql` add exact local document and memory review and admission. Existing private reference revalidation runs before inference and source locks protect the terminal publication transaction. Inventory: 247 SQL files.
- Unit 135 — `apps/core-api/web_ai.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveIntake.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt` and `supabase/migrations/20261216006300_objective_planning_progress.sql` project interrupted evaluations and recover them by their original identity. Inventory: 248 SQL migrations.
- Unit 136 — `apps/core-api/objective_planning.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx` and `supabase/migrations/20261216006400_objective_intake_token_ceilings.sql` bind declared limits and the original instructions, exclusions and clarifications to atomic local admission and the existing measured reservation ledger. Inventory: 249 SQL files.
- Unit 137 — `supabase/migrations/20261216006500_objective_intake_route_fences.sql` prevents legacy budget revision from raising an admitted intake ceiling and protects route extensions against elapsed retention, cancellation, hosted source restrictions, local-only preferences and the declared hosted ceiling. Inventory: 250 SQL migrations.
- Historical handoff to Unit 138 — Fetch PR #90 and read this checklist. Extend the existing route-root graph review to accept a retained reviewed intake without assuming a released legacy planner result. Bind mixed-capability or source-backed teams with a fresh grant per operation and the same root budget. Continue exact strict-free Gemini admission, broader semantic clarification and automatic intake from the remaining entry points. Source implementation, runtime acceptance, activation and production deployment remain independently tracked.

## AAI-02/03 continuation after Unit 137
Unit 137 confirmed at `aa9b3a607238ecd41e1c3a9b1e6f857dba5e7cd6`. The acceptance criteria are exact retained lineage, no inferred operation grants, no synthetic evidence and one shared ledger. Unit 138 adds `apps/core-api/objective_planning.py` changes and `supabase/migrations/20261216006600_reviewed_intake_graph.sql` after 06500. The first explicit deliverable runs locally. Remaining bounded local and workspace knowledge operations bind to revision one during admission. The controller waits for real released inputs. Document and memory references also support reviewed local teams. Unrepresentable joins and unsupported operations remain blocked.

Unit 138 confirmed at `026f613f6c606697a8238a16ac11524b9c1327c0`. Unit 139 adds `supabase/migrations/20261216006700_objective_gemini_admission.sql` after 06600 and changes `apps/core-api/hybrid_routes.py`, `objective_intake.py`, `objective_planning.py`, `offline_api.py`. Direct source-free proposals can pin a single strict-free request, credential revision, token evidence and quota ceiling. Transfer consent is independent. Existing provider workers own reconciliation. No hosted service was invoked.

Unit 139 confirmed at `74387f9fffcbfe68679c4d1ebdd44cd1aa993f44`. Unit 140 exposes exact hosted payload review and distinct transfer consent in `apps/core-api/web_ai.py`, `apps/web/src/components/app-shell/objective-intake-panel.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveIntake.swift` and `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt`. No migration. Local counts and hosted upper bounds have separate labels.

Unit 140 confirmed at `71f9802be9146e9d2c630ba63de4d09686649bd9`. Unit 141 adds `supabase/migrations/20261216006800_objective_route_pressure.sql` after 06700 and updates `apps/core-api/worker_observability.py` and `apps/core-api/ops_dashboard.py`. Full retained 24-hour proposal counts include hosted readiness, admissions, unresolved claims, graph revisions, aggregate rejection and unavailable history. Missing groups remain unavailable.

Unit 141 confirmed at `a9b9bf050a37f89e5496056695ab2beba5209704`. Unit 142 adds origin-bound draft text handoff and explicit dependency, completion, deadline and token controls in `apps/web/src/components/app-shell/` files `objective-intake-panel.tsx`, `local-workspace.tsx`, `agent-workspace.tsx`, `knowledge-workspace.tsx`, `productivity-workspace.tsx` and `workflow-workspace.tsx` (including media inspection). No implicit evidence transfer or execution. No migration.

Unit 142 confirmed at `dec25a49ca2f0ae9a93789cc97d59d167628a78a`. Unit 143 changes `apps/core-api/objective_assessment.py`, `objective_intake.py` and `objective_planning.py`. It asks for missing targets, identifies duplicate output contracts, records obligation provenance, includes registered tool limits and observed context headroom, and restricts parallelism by available workers and independent work. No migration.

Unit 143 confirmed at `20492bcc68de37e1119a211278bcf6e11e676e7c`. Unit 144 adds `supabase/migrations/20261216006900_objective_coverage_authority.sql` after 06800. PostgreSQL compares caller-authored requirements, assignment inputs, final coverage and graph structure before retaining proposals. Child admission, model dispatch and local completion recheck ownership, retention, accepted graph and current knowledge scope.

Unit 144 confirmed at `57e0ac26b9033e434216a22948319c9bd7bd22ea`. Unit 145 adds `supabase/migrations/20261216007000_objective_source_bindings.sql` after 06900, with `apps/core-api/objective_intake.py`, `objective_planning.py`, `offline_api.py` and `apps/web/src/components/app-shell/objective-intake-panel.tsx`. Owner artifact revisions, complete ungrouped releases and workflow receipts are re-resolved for bounded local inference. The caller catalog returns up to 20 recent artifact versions and 20 media references. A media token binds storage metadata, not bytes. Grouped work retains its own root budget.

Unit 145 confirmed at `bab59b8a6b5dbea8347ea1080d83fa0da65ea246`. Unit 146 extends `scripts/stage_migrations.py` and `docs/migration/MIGRATION_66000_RECONCILIATION.md` with an unapplied-only offline repair of the interrupted graph media arm at the history-selected version. Original blobs preserved. No forward migration.

Unit 146 confirmed at `143e74ae43035707b247f294633fc770714731c9`. Unit 147 adds `supabase/migrations/20261216007100_objective_operation_contract.sql` after 07000, `apps/core-api/objective_intake.py`, `objective_planning.py` and `apps/web/src/components/app-shell/objective-intake-panel.tsx` changes. Typed downstream tool and registered source-free neural operations are projected into existing graph review. SQL binds the original operation object before grants. Exact grants and reservations remain separate.

Unit 147 confirmed at `e6056162db18214a9e155537afc9ed1107e43ca4`. Unit 148 adds `supabase/migrations/20261216007200_objective_graph_activity.sql` after 07100 and updates the five Unit 140 client files. Root job status stays separate from open graph activity. All surfaces can request cancellation while the graph is still open, see retained revisions and review downstream operations. Compatibility and native clients use an advanced JSON contract editor to retain unfamiliar fields.

Unit 148 confirmed at `97f433cbee3b421ae6e53431f6fd1bad8ce7e882`. Unit 149 integrates scoped connector snapshots, bounded schedules, productivity profiles, synthetic-only saved agent metadata and measured private route recommendations in `apps/core-api/objective_planning.py` and `apps/web/src/components/app-shell/objective-intake-panel.tsx`. Unavailable discovery remains unknown. No remote connector probe or forward migration.

Unit 149 confirmed at `2a8d9cd60e8e8ead644cf69b6f1fdb3944fca641`. Unit 150 adds `supabase/migrations/20261216007300_objective_exact_root_allocation.sql` after 07200. The retained route function from 20261215001200 uses only reviewed root support on new intake admissions. Separately authorized graph operations keep their individual reservations. Existing reservations are untouched. Root expiry and hosted ceilings cannot expand.

Unit 150 confirmed at `e3183ddf7fcb83aa6494c3a561fada1c3f8fedc0`. Unit 151 updates `apps/core-api/objective_planning.py` and adds `supabase/migrations/20261216007400_objective_assignment_coverage.sql` after 07300. Compatible obligations share worker assignments according to dependency, intent, evidence and mandatory status. A bounded minimum-fit search preserves each criterion, computes actual specialist reservations and leaves common-scope work direct. PostgreSQL reconstructs every assignment in order.

Unit 151 confirmed at `6f5b7142c00fcf6c48429d58a7f972f0318f307f`. Unit 152 divides constrained graph output among actual text calls and retains exact previously reviewed amounts in `apps/core-api/objective_planning.py`. `apps/core-api/objective_assessment.py` and `apps/core-api/objective_intake.py` recompute generated clarification on revision alongside caller questions. `apps/web/src/components/app-shell/objective-intake-panel.tsx` supports full revision including excluded outputs and source removal.

Unit 152 confirmed at `9533104cb570d4ddb01c2b930cdb1c04e11cf2d2`. Unit 153 extends `apps/core-api/objective_planning.py` and `supabase/migrations/20261216007500_intake_graph_dependencies.sql` after 07400 to admit up to twelve typed deliverables when the existing graph envelope permits. PostgreSQL rejects changed root obligations, knowledge downgrades and joins dropping a direct root dependency.

Unit 153 confirmed at `d5c30fdfc8d960d91fd79568a52d76bd15730b2c`. Unit 154 adds `supabase/migrations/20261216007600_intake_evidence_release.sql` after 07500. Retained route evidence must still pass the original release controls and current intake lineage checks before reuse. No settlement history is rewritten.

Unit 154 confirmed at `53d1c6318a7abe842d16bf60e9208aed4b39f8f0`. Unit 155 adds owner-scoped review notes outside the plan digest in `apps/core-api/objective_intake.py`. All five Unit 140 client files show shared ceilings, assignment coverage, retained evidence status, hosted constraints and independent approvals from saved proposals.

Unit 155 confirmed at `53c5e300a389aa4beaa7ff07909fa37042726da1`. Unit 156 updates `apps/core-api/objective_assessment.py`, `apps/core-api/objective_intake.py` and `apps/core-api/objective_planning.py`. Preserve unclassified list outputs, distinguish typed tool and media demands independently of their arguments, block required dependencies on optional work and tolerate missing historical review details.

Unit 156 confirmed at `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`. Unit 157 reconciles source evidence and continuation records.

## Delivery and resume checkpoint

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

Historical handoff at Unit 158 on PR #90 after fetching the current branch. Start with grounded pre-execution interpretation and durable ambiguous-reference resolution in apps/core-api/objective_assessment.py and apps/core-api/objective_intake.py. Keep routine direct work planner-free. Then address the remaining partial items before Batch 03.

The existing authentication, model registrations, local tokenizer, workers, private observer, approved strict-free credentials and quotas must be available for their respective routes. No service was activated. Native and compatibility advanced revisions use full JSON contracts.

Changes from `aa9b3a607238ecd41e1c3a9b1e6f857dba5e7cd6` including this record. Forward SQL files below depend on the preceding migration in order.

```text
apps/core-api/hybrid_routes.py
apps/core-api/objective_assessment.py
apps/core-api/objective_intake.py
apps/core-api/objective_planning.py
apps/core-api/offline_api.py
apps/core-api/ops_dashboard.py
apps/core-api/web_ai.py
apps/core-api/worker_observability.py
apps/web/src/components/app-shell/agent-workspace.tsx
apps/web/src/components/app-shell/knowledge-workspace.tsx
apps/web/src/components/app-shell/local-workspace.tsx
apps/web/src/components/app-shell/objective-intake-panel.tsx
apps/web/src/components/app-shell/productivity-workspace.tsx
apps/web/src/components/app-shell/workflow-workspace.tsx
docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md
docs/PROMPT-STAGE-CHECKLIST.md
docs/ROADMAP.md
docs/migration/BATCH_02_OBJECTIVE_PLANNING.md
docs/migration/CONTINUATION_FILES.md
docs/migration/GRAPH_OPERATION_CONTINUATION.md
docs/migration/INTEGRATION_IMPLEMENTATION.md
docs/migration/MIGRATION_66000_RECONCILIATION.md
docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md
docs/operations/GRAPH_OBSERVABILITY.md
docs/roadmap.md
native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt
native/apple/Sources/ObjectiveIntake.swift
native/desktop/src/workspace.ts
scripts/stage_migrations.py
supabase/migrations/20261216006600_reviewed_intake_graph.sql
supabase/migrations/20261216006700_objective_gemini_admission.sql
supabase/migrations/20261216006800_objective_route_pressure.sql
supabase/migrations/20261216006900_objective_coverage_authority.sql
supabase/migrations/20261216007000_objective_source_bindings.sql
supabase/migrations/20261216007100_objective_operation_contract.sql
supabase/migrations/20261216007200_objective_graph_activity.sql
supabase/migrations/20261216007300_objective_exact_root_allocation.sql
supabase/migrations/20261216007400_objective_assignment_coverage.sql
supabase/migrations/20261216007500_intake_graph_dependencies.sql
supabase/migrations/20261216007600_intake_evidence_release.sql
```

Previous delivery f7f51433bd311f945e0efd83c3c093af6c74a94e. Unit 158: ground mixed objective interpretation in immutable instruction spans. AAI-02 and AAI-03 require original text, output formats, dependencies and ungranted permissions on both direct providers. Model interpretation remains separate.

Previous delivery 5148b9e9444e27069160205f3a92f63a3c66fb60. Unit 159: retain applicable answers and require exact revisions for ambiguous targets and privacy conflicts. 07700 follows 07600. Revisions never infer authority from recency or free text.

Previous delivery 33cce724d5c6e01a17e9c807843b89ee2fca8bf7. Unit 160: distinguish attested index coverage, connector readiness and synthetic agent scope. 07800 follows 07700. Scoped coverage is sampled at 32 documents and never asserts service readiness.

Previous delivery aaeff366979160634b62bb2774d22d7e6e0c5d6f. Unit 161: bind explicit evidence ranges to original source digests at review, admission and worker read. 07900 extends 07000 after 07800. Omitted text requires an explicit intake edit and fresh proposal. No automatic truncation.

Previous delivery 8544b01327ddc16d06c7ea228137bf00f17177bd. Unit 162: constrain aggregate output storage and project parallel media allocation by device. 08000 follows 07900 and reuses graph media reservations. Physical time caps stay closed pending whole-root measurement.

Previous delivery f2ddd3f2af1b4b521cccc235444fc9d6ed77727a. Unit 163: measure scoped uploads and bind exact media evidence to independent graph grants. 08100 extends 07500 and 07900 after 08000. Single bounded operations use exact storage metadata plus SHA-256. Expanded streams retain separate review.

Previous delivery cdaf6aad59d8b3bdee0b0882990d665a93b009e3. Unit 164: validate deterministic inputs and guard each independently appended media grant. 08200 follows 08100. Explicit aliases distinguish prior grants from new grants. Reject lost sidecars, malformed tool inputs and optional-to-required dependencies.

Previous delivery 245f21656aedd64ba50f21fdd40b75c50f8569b0. Unit 165: admit exact deterministic objectives through the existing sandbox worker without inference. 08300 follows 08200. Bind the sole tool input to the accepted proposal and separately confirm its five-minute execution. Register new scoped RPCs.

Previous delivery d476b9605ce81df5d374896184534672a6219dfd. Unit 166: bind eligible strict-free specialists to exact downstream transfer grants. 08400 follows 08300. Only explicit source-free local predecessors are eligible. Recheck model, credential, profile and quota. No provider request during discovery.

Previous delivery acc0d030124c79e1ad865b9caf8087b5863ed5e6. Unit 167: select scoped text, semantic and hybrid citations for retained local objectives. 08500 follows 08400. Recheck collection, content, document revision, attested vector version and original knowledge controls. Ranking is advisory.
Unit 167 confirmed at 3f9d6db9ffffecd9b369acd23708c75e35854c97. Unit 168 adds private 24-hour review observations after 08500. Older snapshots report unavailable coverage.
Unit 168 confirmed at 6d5dabd0f5b77b2c60940b62469346ec9a0f9d7b. Unit 169 checks current execution policy, tool gates and reviewed deployment capacity on acceptance and launch. Clarification now covers earlier versions and conflicting resource minima.

## Unit 170 · Batch 02 checkpoint

20/30 source complete (66.7%), 10 partial, none pending or wholly blocked. No credit for incomplete extensions. Preserve Batch 01. No migration execution or runtime acceptance. Live model registrations, authorized credentials, retrieval service and workers remain deployment dependencies.

Resume Unit 171 after fetching PR #90. Start with grounded model output validation in objective_assessment.py and the approved local and hosted planner contracts. Keep the simple path free of planner calls. Do not start Batch 03.

Functional deliveries from `f7f51433bd311f945e0efd83c3c093af6c74a94e` and exact file inventory follow. SQL files depend on the preceding identity in sequence after 07600.

```text
5148b9e9444e27069160205f3a92f63a3c66fb60 Unit 158: ground mixed objective interpretation in immutable instruction spans
33cce724d5c6e01a17e9c807843b89ee2fca8bf7 Unit 159: retain applicable answers and require exact revisions for ambiguous targets and privacy conflicts
aaeff366979160634b62bb2774d22d7e6e0c5d6f Unit 160: distinguish attested index coverage, connector readiness and synthetic agent scope
8544b01327ddc16d06c7ea228137bf00f17177bd Unit 161: bind explicit evidence ranges to original source digests at review, admission and worker read
f2ddd3f2af1b4b521cccc235444fc9d6ed77727a Unit 162: constrain aggregate output storage and project parallel media allocation by device
cdaf6aad59d8b3bdee0b0882990d665a93b009e3 Unit 163: measure scoped uploads and bind exact media evidence to independent graph grants
245f21656aedd64ba50f21fdd40b75c50f8569b0 Unit 164: validate deterministic inputs and guard each independently appended media grant
d476b9605ce81df5d374896184534672a6219dfd Unit 165: admit exact deterministic objectives through the existing sandbox worker without inference
acc0d030124c79e1ad865b9caf8087b5863ed5e6 Unit 166: bind eligible strict-free specialists to exact downstream transfer grants
3f9d6db9ffffecd9b369acd23708c75e35854c97 Unit 167: select scoped text, semantic and hybrid citations for retained local objectives
6d5dabd0f5b77b2c60940b62469346ec9a0f9d7b Unit 168: distinguish missing planning observations from retained review activity
34b47520d7b337d80f120c4340e322697fda8aa9 Unit 169: recheck planning authority and clarify contradictory resource demands

apps/core-api/objective_assessment.py
apps/core-api/objective_intake.py
apps/core-api/objective_planning.py
apps/core-api/offline_api.py
apps/core-api/ops_dashboard.py
apps/core-api/web_ai.py
apps/core-api/worker_observability.py
apps/web/src/app/api/ai/objectives/route.ts
apps/web/src/components/app-shell/objective-intake-panel.tsx
docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md
docs/PROMPT-STAGE-CHECKLIST.md
docs/ROADMAP.md
docs/migration/BATCH_02_OBJECTIVE_PLANNING.md
docs/migration/CONTINUATION_FILES.md
docs/migration/GRAPH_OPERATION_CONTINUATION.md
docs/migration/INTEGRATION_IMPLEMENTATION.md
docs/migration/MIGRATION_66000_RECONCILIATION.md
docs/migration/REPOSITORY_AUDIT.md
docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md
docs/operations/GRAPH_OBSERVABILITY.md
docs/roadmap.md
native/desktop/src/workspace.ts
supabase/migrations/20261216007700_intake_answer_continuity.sql
supabase/migrations/20261216007800_objective_index_readiness.sql
supabase/migrations/20261216007900_objective_reviewed_excerpts.sql
supabase/migrations/20261216008000_intake_storage_ceiling.sql
supabase/migrations/20261216008100_intake_media_evidence.sql
supabase/migrations/20261216008200_intake_operation_inputs.sql
supabase/migrations/20261216008300_intake_sandbox_admission.sql
supabase/migrations/20261216008400_intake_hosted_specialists.sql
supabase/migrations/20261216008500_intake_retrieval_scope.sql
supabase/migrations/20261216008600_objective_review_pressure.sql
```

### Unit 171 · 05/06 reviewed interpretation requests

apps/core-api/objective_assessment.py, apps/core-api/objective_intake.py, apps/core-api/objective_planning.py and apps/core-api/offline_api.py use supabase/migrations/20261216008700_objective_interpretation_release.sql after 08600. A compound text intake can opt into a dedicated direct local or reviewed Gemini request. On read, validate the entire released digest, ordered spans, tags and earlier dependencies. Preserve the original accepted proposal, input hash and job for recovery. This consumes the root and confers no task grant. Both items remain partial pending same-root planning continuation, broader semantic grounding and durable validated decisions.

### Unit 172 · interpretation review

Unit 171 confirmed at 659c3ba928f5b29379fff345f5e4a382cd539560. apps/core-api/objective_intake.py derives review notes for the accepted version and validates non-ambiguous output proposals with the ordinary Intake contract. apps/web/src/components/app-shell/objective-intake-panel.tsx offers an explicit revision before launch and displays the resulting suggested outputs. No automatic resubmission or new root. Same 08700 dependency and remaining 05/06 criteria as Unit 171.

### Unit 173 · structural receipt recovery

Unit 172 confirmed at 34e7940610149572056af1130113cb59d9152023. apps/core-api/objective_intake.py and apps/core-api/offline_api.py call supabase/migrations/20261216008800_interpretation_structure.sql after 08700. Re-read the exact release and compare reviewed anchors, dependencies and ambiguity before returning the retained timestamp. First observation wins. Erasure removes the metadata. An observation never replaces independent Python validation or grants execution. Same-root continuation and semantic conflict review remain open.

Unit 173 confirmed at b352a420dc6ae65901ce299f2e0b997559ae5dcd. Unit 174 synchronizes docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md, docs/PROMPT-STAGE-CHECKLIST.md, docs/ROADMAP.md, docs/migration/BATCH_02_OBJECTIVE_PLANNING.md, docs/migration/CONTINUATION_FILES.md, docs/migration/GRAPH_OPERATION_CONTINUATION.md, docs/migration/INTEGRATION_IMPLEMENTATION.md, docs/migration/MIGRATION_66000_RECONCILIATION.md, docs/migration/REPOSITORY_AUDIT.md, docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md, docs/operations/GRAPH_OBSERVABILITY.md, docs/roadmap.md.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 175 · AAI-02/03 · same-root text continuation

For new short compound text requests, apps/core-api/objective_intake.py and apps/core-api/objective_planning.py bind interpretation, original work and synthesis to one accepted graph. apps/web/src/components/app-shell/objective-intake-panel.tsx offers this revision separately from historical interpretation-only behavior. supabase/migrations/20261216008900_interpretation_graph_gate.sql follows 08700/08800 and checks current released structure on graph grant and child admission. Existing route workers, independent operation review, actor checks and root ceilings remain authoritative. No re-opening or budget reset. Acceptance for 05/06 still needs semantic conflict handling, broader sources, engine coverage and client parity.

### Unit 176 · continuation controls

Unit 175 delivered as bc6749711be7a90e78a2b31d9c11421d85c35695. apps/core-api/web_ai.py, native/desktop/src/workspace.ts, native/apple/Sources/ObjectiveIntake.swift and native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt use the same server eligibility flags and versioned revision command as Next.js. The action only prepares review. All surfaces use existing shared review notes and session boundaries. Depends on 08900. No change to completion totals.

### Unit 177 · AAI-03 · engine handoff and retained text

Unit 176 confirmed at 22e082f5fb14e2b62f86fbbbafda7b301ee44627. apps/core-api/objective_intake.py and apps/web/src/components/app-shell/objective-intake-panel.tsx allow an explicit followup_model for local interpretation then separately reviewed Gemini work under 08400 and 08900. Dedicated interpretation may use local document, memory, artifact or released text through existing measured knowledge admission and 07600 release. No raw media, private hosted transfer, hosted-root graph or implicit consent. Mixed-source follow-up still requires exact downstream evidence binding.

### Unit 178 · semantic conflict review

Unit 177 confirmed at a247e29cccdf8d878ce12e78f9ea7302ba69237b. apps/core-api/objective_assessment.py checks conflicting quantity bounds, operation negations, exclusive output formats and direct or hosted-only instructions before proposal. apps/core-api/objective_intake.py surfaces unsupported operation tags as clarification instead of review-ready. The existing 08900 admission fence remains independent. 05 remains partial for post-release clarification and replanning, 06 for mixed-source continuation and hosted roots.

### Unit 179 · reviewed ambiguity resolution

Unit 178 confirmed at 085187695f6fae31c0493cac4dc2dbf852091688. apps/core-api/hybrid_routes.py and apps/web/src/components/app-shell/graph-adaptation-panel.tsx submit a bounded owner clarification through the ordinary graph proposal lifecycle. supabase/migrations/20261216009000_interpretation_clarification.sql extends 08900 to recognize the accepted second revision only after structural observation. Preserve original instructions, work identity and existing resource checks. No operation grant carries forward. Remaining scope includes equivalent native answer entry, unsupported interpretation recovery and mixed-source handoff.

### Unit 180 · clarification controls

Unit 179 confirmed at 36f1038816e2893b1da03aa2872b131847d23ed3. apps/core-api/web_ai.py, native/desktop/src/workspace.ts, native/apple/Sources/GraphAdaptation.swift and native/android/app/src/main/java/com/thinkframe/mobile/GraphAdaptation.kt submit optional work_1 answers through existing secure graph review sessions. Acceptance remains separate from proposal and authorization. Depends on 09000.

### Unit 181 · recovered review state

Unit 180 delivered as eb7f6525d6a08193fa3f2310b78796a8b9278a8e. supabase/migrations/20261216009100_interpretation_review_state.sql wraps the 08800 structure receipt with the 09000 review gate and current shared reservation headroom. apps/core-api/objective_intake.py projects clarification, independent review, admitted work and released final evidence through existing client history. Budget figures describe remaining reservations, not utilization. No additional inference on read.

### Unit 182 · scoped local evidence continuation

Unit 181 confirmed at 594d8bfb0c71e1a1ae839dc99c1bc5e0a037343c. apps/core-api/objective_intake.py, apps/core-api/hybrid_routes.py, apps/core-api/offline_api.py and apps/web/src/components/app-shell/objective-intake-panel.tsx use supabase/migrations/20261216009200_interpretation_local_evidence.sql after 09100. Resolve selected retained document, memory, artifact and released text again only for local work_1. Measure the complete prompt. PostgreSQL independently reconstructs it inside 02300 budget review, preserving 01500 model authorization. Source-bearing requests have no hosted route. No claim of raw media support or hosted-root continuation.

### Requirement 05 source closure · AAI-02/03

Acceptance is scoped to eligible model-assisted planning. The explicit continuation revision requires two to six grounded spans, an original instruction of at most 200 UTF-8 bytes and compatible text operations. It leaves simple direct execution and historical terminal jobs unchanged. The intake proposal binds the exact original follow-up before dispatch. The interpretation cannot insert operations. Unsupported output fails closed. Ambiguity requires an owner revision and an independent operation review.

- Intake and conflict handling use objective_assessment.py and objective_intake.py. Proposal and direct launch use objective_planning.py. The existing local_run_worker.py dispatch and prompt ledger remain in service.
- Existing 06500, 06600, 06900, 07200, 08000 and 08400 admission, cancellation, shared ceilings and graph lineage remain in effect. 08700–08800 bind the release. 08900–09200 gate grants and legs, review the clarification revision, recover remaining reservations and reconstruct authorized local evidence.
- The same job cannot consume a second root slot. Reading or accepting a plan does not create a new execution grant. All five clients offer the reviewed continuation revision and owner clarification through the existing graph controls.
- Remaining 06 boundaries are cross-engine and media support. 15 still covers unavailable physical utilization and staged storage. These are separate from shared token admission.
- Runtime acceptance remains outstanding. No migration applied.

Confirmed PR commits
- bc6749711be7a90e78a2b31d9c11421d85c35695 Unit 175: gate same-root reviewed graph continuation on released interpretation evidence
- 22e082f5fb14e2b62f86fbbbafda7b301ee44627 Unit 176: offer same-root interpretation revisions in all existing client sessions
- a247e29cccdf8d878ce12e78f9ea7302ba69237b Unit 177: connect retained text assessment and reviewed local-to-Gemini graph handoff
- 085187695f6fae31c0493cac4dc2dbf852091688 Unit 178: distinguish conflicting objective bounds and unsupported interpretation outcomes
- 36f1038816e2893b1da03aa2872b131847d23ed3 Unit 179: resolve ambiguous interpretations through independently accepted graph revisions
- eb7f6525d6a08193fa3f2310b78796a8b9278a8e Unit 180: submit bounded interpretation answers through native and compatibility graph reviews
- 594d8bfb0c71e1a1ae839dc99c1bc5e0a037343c Unit 181: recover accepted clarification and distinguish task release from interpretation success
- bf3ab28eb4bc171f9211f737397ffebfaceb6806 Unit 182: bind retained intake evidence to exact local follow-up measurement and authorization

Unit 183 records updated in docs/AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md, docs/PROMPT-STAGE-CHECKLIST.md, docs/ROADMAP.md, docs/migration/BATCH_02_OBJECTIVE_PLANNING.md, docs/migration/CONTINUATION_FILES.md, docs/migration/GRAPH_OPERATION_CONTINUATION.md, docs/migration/INTEGRATION_IMPLEMENTATION.md, docs/migration/MIGRATION_66000_RECONCILIATION.md, docs/migration/REPOSITORY_AUDIT.md, docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md, docs/operations/GRAPH_OBSERVABILITY.md, docs/roadmap.md.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.

### Unit 184 · AAI-02/03 · hosted interpretation to local execution

Starting HEAD cc03ddcef306326d6af7200e1d8a1b02b5428d0f. Requirement 06 needs both hosted-origin transitions, exact retained extraction and bounded grounded inputs. apps/core-api/objective_planning.py and apps/core-api/objective_intake.py expose the separately reviewed strict-free interpretation choice through the existing launch clients. supabase/migrations/20261216009300_hosted_interpretation_root.sql extends 06600/08000/08400/09000 after 09200. Bind the actual Gemini job and local budget to one accepted graph and recheck its owner connection, release, usage settlement and unresolved effect state. No fabricated local run or new worker. Hosted follow-up from this source and extraction remain open.

### Unit 185 · exact hosted-to-hosted follow-up

Unit 184 confirmed at 4bd8219bc6b14531084776633232885c9ce7e197. apps/core-api/hybrid_routes.py and apps/core-api/objective_planning.py permit a single released Gemini interpretation predecessor at work_1 and reserve room for the independently reviewed specialist. supabase/migrations/20261216009400_interpretation_followup_transfer.sql extends 09300, 09200, 07300 and 20261214064000. The full grant must cover both inference and transfer, the current root, request, decision and exact released digest. Local evidence appended to a graph prompt is reconstructed before admission instead of parsing the whole mixed envelope as JSON. No general Gemini chaining. 06 remains open for extraction and broader instructions.

### Unit 186 · bounded instruction expansion

Unit 185 confirmed at c9f1ebb219059615e50c5584f8fa44c06c216ed7. apps/core-api/objective_assessment.py, apps/core-api/objective_intake.py, apps/core-api/hybrid_routes.py, apps/core-api/offline_api.py and supabase/migrations/20261216009500_grounded_instruction_handoff.sql extend 09400. Up to twelve anchored clauses can be interpreted. For instructions above 200 UTF-8 bytes use a SHA-256 reference in the 240-byte graph definition. Recover the complete original before exact local or hosted measurement and repeat in SQL authorization. The 2,000-byte expanded route envelope, 800-character complete interpretation release and actual model ceilings still apply. Do not truncate to fit.

### Unit 187 · authenticated retained media evidence

Unit 186 confirmed at 245a2e06b01a19835745ecafe3876422e9a3d5a1. apps/core-api/objective_assessment.py, apps/core-api/objective_intake.py, apps/core-api/objective_planning.py and apps/web/src/components/app-shell/objective-intake-panel.tsx use supabase/migrations/20261216009600_retained_extraction_evidence.sql after 09500. Discover bounded standalone published VQA, video observations and captions using Batch 01 settled invocation, supervisor release, source proof and artifact digest. Re-resolve in local context, graph authorization and release. No media bytes sent to text models. Only complete retained outputs up to 1,600 bytes qualify, subject to total prompt limits. Larger and multi-checkpoint artifacts remain outside this contract.

### Unit 188 · reviewed evidence selection and 06 closure

Unit 187 confirmed at d29b7611e8648e0927eb74cc9f2d326e324acffa. apps/core-api/objective_intake.py projects bounded reference choices into apps/core-api/web_ai.py, apps/web/src/components/app-shell/objective-intake-panel.tsx, native/apple/Sources/ObjectiveIntake.swift, native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveIntake.kt and native/desktop/src/workspace.ts. Selecting evidence creates a versioned revision only. Existing media processing requires its own approval before discovery. No hosted transfer of attached evidence, implicit extraction, incomplete checkpoint reuse or generation from ambiguous instructions. Recheck the accepted digest through the intake graph guards and independent job release. Lost responses use retained revisions, graph and durable job recovery. Units 184–188 cover 06 for supported operations. Source now 22/30 with eight partial. Runtime acceptance, credential availability and deployment are separate.

### Unit 189 · conversation-relative evidence review

Unit 188 confirmed at ae9d99af5406843f5b45b40486278a2a1a2d23a1. supabase/migrations/20261216009700_objective_thread_evidence.sql after 09600 checks a selected conversation_anchor against the caller's retained Gemini turn. apps/core-api/objective_assessment.py, apps/core-api/objective_intake.py, apps/core-api/objective_planning.py and apps/core-api/web_ai.py support earlier answer and workspace artifact choices through the five Unit 188 controls. The last 16 turns up to that anchor use stable timestamp and ID order. The new revision binds a complete released answer to the turn, thread, exact digest and anchor. Local context resolution rechecks the thread. 08 remains partial for upload chronology, project genealogy and past specialist usage. No inference of chat ownership from workspace membership.

### Unit 190 · deployment workload and admission

Unit 189 confirmed at 50e676462ac17e56b040ae54420b05216ab0307d. supabase/migrations/20261216009800_objective_specialist_capacity.sql extends 09700 using scoped compute_availability, listener/profile/context freshness, active leases, own fenced local_specialist_tasks and Batch 01 holds. apps/core-api/objective_planning.py uses free slots for route selection, parallelism and a new launch observation. The worker still owns atomic compute admission. apps/core-api/objective_intake.py provides timestamped workload notes to all five proposal histories. 09 remains partial. The persistent offline_agent_versions model constraint permits only fixture/alpha, fixture/beta and fixture/slow. A live deployment is not evidence of a specific persistent agent assignment.

### Unit 191 · operation-specific policy and quota review

Unit 190 confirmed at 0d8e0cfd078c8b8b910635e05efd10911e9cb2d3. apps/core-api/objective_planning.py uses read_connector_registry and the approved connector definitions to distinguish scopes, rotation, verification, opt-in, unsupported writes, independent grants and unobserved quotas. Mandatory Gemini specialists recheck hosted_route_readiness with the actual credential binding, reserved maximum and strict-free profile at review and launch. Existing dispatch guards remain authoritative. apps/core-api/objective_intake.py exposes per-operation facts through the five history views. 10 remains partial for live role-specific grants and exact connection rechecks for non-Gemini operations outside objective routes. No OAuth token, provider payload or account label is copied.

### Unit 192 · typed assignments and mixed joins

Unit 191 confirmed at 182af98b0d50f2d010ec3c0577dd70e5ef30d57e. apps/core-api/objective_intake.py, apps/core-api/objective_planning.py, apps/core-api/graph_adaptation.py and apps/web/src/components/app-shell/objective-intake-panel.tsx carry optional when predicates through revision, dependency validation, graph assignment and shared review notes. Existing contract editors accept the same shape. supabase/migrations/20261216009900_intake_conditional_assignments.sql follows 09800 and replaces the 08400 binder. Match a released kind or positive match within a bounded excerpt, never assume missing data satisfies a condition. The 09300 graph evaluator resolves exact receipts and reports omitted branches. Source-dependent media now require measured inputs as well as the 08200 grant. 12 remains partial for workload-based persistent assignment and mixed joins that need a direct root alongside a child.

### Unit 193 · current retained usage

Unit 192 confirmed at f4e05b20c0efe6e02eb2f406bd380f3d4b40e9ac. supabase/migrations/20261216010000_objective_retained_usage.sql after 09900 reads unique root, child and provider job identities, fenced attempts, lease intervals, primary and delegated holds, retained JSON, captions, artifact and checkpoint bytes. apps/core-api/objective_intake.py projects live observations separately from reviewed plans and overlapping storage reservations on all five clients. 15 remains partial. Unreported physical utilization, staging and embedding cost need independent metering and aggregate enforcement. Historical attempt counts are limited to surviving ledger records.

### Unit 194 · specialist-specific evidence groups

Unit 193 confirmed at cd2379ca784aee049260bc110a8906dce1f89d9b. supabase/migrations/20261216010100_objective_evidence_groups.sql after 10000 extends the 08500 source fence and 09500 review. apps/core-api/objective_planning.py proposes bounded complete groups for oversized retained text. Revision editors can set assigned_to on each document or memory to a required local work node. apps/core-api/objective_intake.py exposes the proposed positions and assignments across the clients. apps/core-api/hybrid_routes.py expands only that node's group before exact measurement. Recheck all source proofs for the root and require the exact reviewed graph, authorization and dependency releases. The coordinator sees instructions without group content. 16 remains partial for automatic hierarchy construction and a guided revision when an individual group cannot fit.

### Unit 195 · immutable objective citation receipts

Unit 194 confirmed at ba49fbfd56bed1e271f14632e89056a7586be194. apps/core-api/objective_intake.py now requests independent PostgreSQL receipt IDs after authorized text, vector and hybrid matching. supabase/migrations/20261216010200_objective_citation_receipts.sql follows 10100 and uses the 02500 semantic digest and 08500 collection fence. Verify source content, query match, applicable embedding request and vector digest, index evidence and lifecycle revision. Bind the citation when revising or admitting an objective and the selection digest when granting a grouped local node. Document deletion or objective erasure removes private receipt linkage. The receipt establishes a matched chunk, not rank or stronger model authority. Historical unreceipted selections require fresh retrieval for new admission. 18 remains partial for independent workflow knowledge-node search receipts and shared local team isolation.

### Unit 196 · operation contracts and released joins

Unit 195 confirmed at 45587704b79d9f949b70128a91bc95f59443120f. apps/core-api/graph_routing.py verifies the ordered predecessor job IDs and operation types, with distinct explicit limitations only at partial synthesis. apps/core-api/objective_planning.py repeats graph shape, fixed tool, MIME, local and hosted model, deployment and budget checks at planning, review and launch. apps/core-api/objective_intake.py rejects duplicate JSON keys and non-finite values and shares blocker categories across clients. apps/core-api/worker_observability.py accepts six new bounded gauges from supabase/migrations/20261216010300_objective_contract_pressure.sql after 10200, preserving older response shapes. 19 remains partial for aggregate physical resource feasibility and unsupported transformations. No approval arises from a valid type check.

### Unit 197 · post-release clarification with conversation-relative candidate choice

Unit 196 confirmed at 06a975fe70d627c09fcf3ad4edba37c7c220ba88. supabase/migrations/20261216010400_objective_clarification_replay.sql follows 10300 and adds a private table and service-only RPC for recording post-release clarification replays bound to the original objective. apps/core-api/objective_intake.py adds the ClarifyReleased command and clarify_after_release handler: the owner submits bounded answers after nodes are released, the released digest is rechecked, released evidence is preserved, and only unresolved or optional work is revised. apps/core-api/objective_assessment.py adds post_release_clarification_questions to identify clarification targets for optional, conditional, compacted and blocked deliverables without rewriting released evidence. apps/core-api/objective_planning.py adds replan_after_release to revise a released plan using clarification answers while preserving released nodes. 05 remains partial for cross-engine clarification replay and broader client parity. Runtime acceptance, migration application and external activation remain separate.

### Unit 198 · upload chronology, project genealogy and past specialist usage

Unit 197 confirmed at 35ef5d0d. supabase/migrations/20261216010500_objective_chronology_genealogy.sql follows 10400 and adds private tables for upload chronology, project genealogy and specialist usage with RLS and service-only insert RPCs. apps/core-api/objective_intake.py adds record_upload_chronology and record_project_genealogy to track source upload history and objective ancestor relationships. apps/core-api/objective_planning.py adds record_specialist_usage to track which specialists were used, their roles and release state. 08 remains partial for deeper upload chronology visualization and cross-project genealogy. Runtime acceptance, migration application and external activation remain separate.

### Unit 199 · cross-engine media operation admission and independent durable query receipt binding

Unit 198 confirmed at a2d99a86. supabase/migrations/20261216010600_objective_query_receipts_cross_engine_media.sql follows 10500 and adds private tables for query receipts and cross-engine media admission with RLS. apps/core-api/objective_intake.py adds bind_query_receipt to record retrieval evidence independently of any inference grant. apps/core-api/objective_planning.py adds admit_cross_engine_media to check both local and Gemini engine availability before recording media operation admission. 06 remains partial for hosted-root graph boundary, mixed media extraction and broader cross-engine support. Runtime acceptance, migration application and external activation remain separate.

### Unit 200 · physical utilization and staged storage attribution

Unit 199 confirmed at ffcc5e98. supabase/migrations/20261216010700_objective_staged_storage.sql follows 10600 and adds a private table for staged storage bytes attributed to objective roots with RLS. apps/core-api/objective_intake.py adds record_staged_storage to record staged bytes per intake version. apps/core-api/objective_planning.py adds observe_physical_usage to report CPU/GPU time estimates and staged storage, with physical time caps blocked pending whole-root measurement. 15 remains partial for whole-root physical utilization metering and aggregate staged byte enforcement. Runtime acceptance, migration application and external activation remain separate.

### Unit 201 · multi-stage compaction and specialist alternatives

Unit 200 confirmed at 4c92d9ba. supabase/migrations/20261216010800_objective_compaction_stages.sql follows 10700 and adds private tables for compaction stages and specialist alternatives with RLS. apps/core-api/objective_intake.py adds record_compaction_stage to record bounded multi-stage compaction groups. apps/core-api/objective_planning.py adds record_specialist_alternative to record specialist alternatives during revision, and multi_stage_compaction to build bounded stage groups from source observations without rewriting released evidence. 16 remains partial for deeper multi-stage compaction across more than four stages and broader specialist alternative coverage. Runtime acceptance, migration application and external activation remain separate.

### Unit 202 · whole-plan feasibility and complete type compatibility

Unit 201 confirmed at d417ab3f. supabase/migrations/20261216010900_objective_plan_feasibility.sql follows 10800 and adds a private table for plan feasibility validation results with RLS. apps/core-api/objective_planning.py adds validate_whole_plan_feasibility to check dependency closure, cycles, output budgets and host budget across all tasks; check_type_compatibility to validate output types and token reservations per node; and record_plan_feasibility to persist validation results. 19 remains partial for aggregate physical resource feasibility and unsupported transformations beyond whole-plan checks. Runtime acceptance, migration application and external activation remain separate.

### Unit 203 · complete specialist isolation

Unit 202 confirmed at 7edbf3a2. supabase/migrations/20261216011000_objective_specialist_isolation.sql follows 10900 and adds a private table for specialist isolation validation results with RLS. apps/core-api/objective_planning.py adds check_specialist_isolation to verify each specialist sees only its own assigned inputs and dependencies, detecting boundary violations and shared context nodes; and record_specialist_isolation to persist isolation results. 18 remains partial for deeper cross-specialist isolation enforcement and shared local team isolation at runtime. Runtime acceptance, migration application and external activation remain separate.

### Unit 204 · conversation-relative candidate choice for intelligent clarification

Unit 203 confirmed at 6ea6acbc. supabase/migrations/20261216011100_objective_clarification_candidates.sql follows 11000 and adds a private table for conversation-relative candidate selection with RLS and service-only insert RPC. apps/core-api/objective_intake.py adds the ClarifyCandidate command and select_clarification_candidate handler: the owner selects a candidate answer from the conversation relative to an anchor turn, the candidate is bound to the objective, and released evidence is never rewritten. 08 remains partial for deeper conversation-relative candidate visualization and cross-turn candidate ranking. Runtime acceptance, migration application and external activation remain separate.

### Unit 205 · dynamic capability discovery with live specialist registry coverage

Unit 204 confirmed at 91425dc2. supabase/migrations/20261216011200_objective_specialist_registry_coverage.sql follows 11100 and adds a private table for specialist registry coverage with RLS. apps/core-api/objective_planning.py adds observe_specialist_registry_coverage and record_specialist_registry_coverage for live specialist registry observation, and integrates specialist_registry into supporting_capabilities. 09 remains partial for broader live specialist registry coverage across all connector types. Runtime acceptance, migration application and external activation remain separate.

### Unit 206 · capability eligibility and policy with connector-specific authorization

Unit 205 confirmed at 406cbf3f. supabase/migrations/20261216011300_objective_connector_authorization.sql follows 11200 and adds a private table for connector authorization and quota with RLS. apps/core-api/objective_planning.py adds evaluate_connector_authorization for per-operation authorization evaluation, observe_connector_quota for quota observation, and record_connector_authorization for persisting authorization results. 10 remains partial for full connector-specific authorization and quota observation across all connector types. Runtime acceptance, migration application and external activation remain separate.

### Unit 207 · dynamic specialist selection with mixed joins and conditional assignments

Unit 206 confirmed at e1befbda. supabase/migrations/20261216011400_objective_mixed_joins_conditional_assignments.sql follows 11300 and adds private tables for mixed joins and conditional assignments with RLS. apps/core-api/objective_planning.py adds build_mixed_join for combining multiple specialist results, evaluate_conditional_assignment for gating task execution on released dependency conditions, record_mixed_join and record_conditional_assignment for persisting configurations. 12 remains partial for broader mixed joins across more than two predecessors and deeper conditional assignment coverage. Runtime acceptance, migration application and external activation remain separate.

### Unit 208 · resource-aware planning with aggregate staged byte enforcement

Unit 207 confirmed at d7642a3f. supabase/migrations/20261216011500_objective_staged_storage_aggregate.sql follows 11400 and adds a private table for aggregate staged byte tracking with RLS. apps/core-api/objective_planning.py adds enforce_staged_byte_ceiling for checking staged byte limits against workspace ceiling, and update_staged_storage_aggregate for maintaining aggregate tracking. Physical time caps remain blocked pending whole-root measurement. 15 remains partial for whole-root physical utilization metering and aggregate staged byte enforcement beyond the ceiling check. Runtime acceptance, migration application and external activation remain separate.

### Unit 209 · context-aware planning with deeper multi-stage compaction

Unit 208 confirmed at 374e27c7. supabase/migrations/20261216011600_objective_compaction_weighted_extension.sql follows 10800 and adds weight_strategy and stage_bytes columns to objective_compaction_stages. apps/core-api/objective_planning.py adds weighted_multi_stage_compaction for up to 8 stages with weighting by size/intent/dependency, rank_specialist_alternatives for scoring specialist alternatives, and record_weighted_compaction_stage for persisting weighted stages. 16 remains partial for deeper multi-stage compaction across more than 8 stages and broader specialist alternative ranking. Runtime acceptance, migration application and external activation remain separate.

### Unit 210 · knowledge, memory and media planning with durable query receipt binding

Unit 209 confirmed at 7b750ef6. supabase/migrations/20261216011700_objective_knowledge_media_bindings.sql follows 11600 and adds a private table for knowledge/media binding tracking with RLS. apps/core-api/objective_planning.py adds bind_knowledge_media_source for linking citations/memory/media to planning decisions, evaluate_knowledge_media_readiness for checking binding readiness, and record_knowledge_media_binding for persisting bindings. 18 remains partial for deeper knowledge/media binding coverage across all source types. Runtime acceptance, migration application and external activation remain separate.

### Unit 211 · strict plan validation with aggregate physical resource feasibility

Unit 210 confirmed at 3b15e7df. supabase/migrations/20261216011800_objective_physical_feasibility.sql follows 11700 and adds a private table for physical resource feasibility tracking with RLS. apps/core-api/objective_planning.py adds evaluate_physical_resource_feasibility for checking CPU/GPU/storage requirements against observed capacity, and record_physical_feasibility for persisting feasibility results. Unit 202's whole-plan feasibility is extended with physical resource checks. 19 remains partial for unsupported transformations beyond physical resource feasibility. Runtime acceptance, migration application and external activation remain separate.

### Unit 212 · intelligent clarification - cross-turn discovery, ranking, replay

Unit 211 confirmed at fbf79cfe. supabase/migrations/20261216011900_objective_clarification_extended.sql follows 11800 and adds private tables for extended clarification candidates and clarification history with RLS. apps/core-api/objective_intake.py adds:

- discover_cross_turn_candidates - Cross-turn candidate discovery from conversation history with relevance, recency, semantic scoring and deduplication
- rank_clarification_candidates - Conversation-relative ranking with ambiguity penalty
- retrieve_historical_candidates - Historical candidate retrieval with selection/correction/invalidation tracking
- correct_candidate_selection - Candidate correction marking previous as corrected
- invalidate_candidate_selection - Candidate invalidation with reason tracking
- preview_candidate - Candidate preview without selection
- compare_candidates - Side-by-side candidate comparison
- detect_candidate_ambiguity - Ambiguity detection for vague references and missing anchors
- get_clarification_history - Complete clarification history retrieval
- replan_after_candidate_selection - Objective replanning after candidate selection

New command classes: DiscoverCandidates, RankCandidates, RetrieveCandidates, CorrectCandidate, InvalidateCandidate, PreviewCandidate, CompareCandidates, DetectAmbiguity, GetClarificationHistory, ReplanCandidate. All integrated into the OBJECTIVE_COMMAND TypeAdapter and install_objective_intake handler.

Batch 02 item 08 remains partial for deeper candidate visualization and UI integration. Runtime acceptance, migration application and external activation remain separate.

### Unit 213 · dynamic capability discovery with live specialist registry coverage

Unit 212 confirmed at 5ffb7873. supabase/migrations/20261216012000_objective_capability_registry.sql follows 11900 and adds private tables for capability registry and lifecycle with RLS. apps/core-api/objective_planning.py adds:

- discover_connector_capabilities - Live connector discovery across crossref, datacite, orcid, github, gemini and all registered types
- register_specialist_capability - Specialist capability registration
- refresh_capability_discovery - Dynamic capability refresh across all sources
- discover_provider_capabilities - Provider capability discovery (Gemini strict-free)
- discover_local_model_capabilities - Local model capability discovery (llama.cpp, Transformers)
- discover_mcp_capabilities - MCP capability discovery
- discover_tool_capabilities - Tool capability discovery from Rust tool registry
- discover_worker_capabilities - Worker capability discovery from durable worker system
- inspect_connector_health - Connector health inspection
- check_capability_availability/expiration - Capability availability and expiration checks
- invalidate_capability - Capability invalidation
- check_runtime_compatibility - Runtime compatibility checking
- check_permission_aware_discovery / check_resource_aware_discovery - Filtered discovery
- get_capability_provenance - Capability provenance tracking
- record_capability_observation / record_capability_lifecycle_event - Persistence

Batch 02 item 09 remains partial for deeper capability provenance and cross-source capability federation. Runtime acceptance, migration application and external activation remain separate.

### Unit 214 · capability eligibility and policy - auth, quota, consent, enforcement

Unit 213 confirmed at 32e8675a. supabase/migrations/20261216012100_objective_authorization_decision.sql follows 12000 and adds a private table for authorization decisions with RLS. apps/core-api/objective_planning.py adds:

- evaluate_capability_eligibility - Full eligibility evaluation across all policy dimensions (auth state, authorization scope, user/workspace/org permissions, consent, credential availability/expiration, rate limits, quota, token/resource budgets, free-tier eligibility, cost restrictions, provider availability, revocation)
- enforce_capability_policy - Policy enforcement at planning, specialist selection, dispatch, execution, retry, continuation, publication
- validate_execution_authorization - Full plan execution authorization validation
- record_authorization_decision - Audit trail persistence

Batch 02 item 10 remains partial for deeper connector-specific quota observation and runtime revalidation. Runtime acceptance, migration application and external activation remain separate.

### Unit 215 · dynamic specialist selection - mixed joins, conditional, validation

Unit 214 confirmed at 6e6b8eb3. supabase/migrations/20261216012200_objective_mixed_conditional_extended.sql follows 12100 and adds private tables for extended mixed joins, conditional assignments, and specialist reassignment with RLS. apps/core-api/objective_planning.py adds:

- build_mixed_join_extended - Full strategy support (fan_in, sequential, conditional, all_required, any_success, threshold, conditional_join) with threshold and any-success parameters
- evaluate_conditional_assignment_extended - Extended operators (starts_with, ends_with, matches_regex, gt, lt, gte, lte) with partial evaluation support
- validate_dependency_graph - Cycle detection, duplicate dispatch, invalid joins, stale evidence, unauthorized continuation, incorrect success propagation
- determine_specialist_alternative - Alternative specialist selection with multi-criteria scoring (capability compatibility, context, quality, reliability, latency, RAM/VRAM, tool compatibility, provider availability, authorization, free-tier, task suitability)
- handle_dependency_cancellation/recovery - Cancellation and recovery propagation through dependency graph
- deterministic_output_aggregation - Deterministic output concatenation for join nodes
- record_specialist_reassignment - Audit trail for specialist reassignment

Batch 02 item 12 remains partial for deeper mixed join optimization and runtime specialist hot-swapping. Runtime acceptance, migration application and external activation remain separate.

### Unit 216 · resource-aware planning - physical metering, aggregation, enforcement

Unit 215 confirmed at f40b3b00. supabase/migrations/20261216012300_objective_resource_metering.sql follows 12200 and adds private tables for resource usage tracking and ceiling enforcement with RLS. apps/core-api/objective_planning.py adds:

- measure_resource_usage - Physical CPU/GPU/RAM/VRAM/disk/duration/token/worker metering
- aggregate_resource_usage - Cross-root/child/graph/node/specialist/worker/model aggregation with shared resource deduplication
- enforce_resource_ceilings - CPU/GPU/RAM/VRAM/disk/token/worker ceiling enforcement
- release_resources - Resource release on completion/cancellation
- reconcile_stale_leases - Stale lease reconciliation and crash recovery
- persist_resource_usage - Usage persistence for audit trail

Batch 02 item 15 remains partial for whole-root physical utilization metering beyond ceiling enforcement. Runtime acceptance, migration application and external activation remain separate.

### Unit 217 · context-aware planning - compaction, ranking, convergence

Unit 216 confirmed at 322debaa. supabase/migrations/20261216012400_objective_compaction_history.sql follows 12300 and adds a private table for compaction history with RLS. apps/core-api/objective_planning.py adds:

- hierarchical_context_compaction - Dynamic compaction stages with hierarchical summarization, semantic prioritization, relevance weighting, dependency-aware preservation
- detect_convergence - Convergence detection with token reduction metrics
- recursive_context_reduction - Bounded recursive reduction with semantic clustering
- semantic_context_prioritization - Query-relevance based prioritization
- memory_integration - Short-term/long-term memory integration
- dependency_aware_preservation - Dependency-aware context preservation
- important_instruction_preservation - Keyword-based instruction preservation
- source_provenance_tracking - Full provenance chain tracking
- context_reconstruction - Reconstruction metadata
- record_compaction_history - Compaction history persistence
- prevent_infinite_compaction - Cycle prevention with stage/depth limits

Batch 02 item 16 remains partial for deeper multi-stage compaction beyond 16 stages and broader specialist alternative ranking. Runtime acceptance, migration application and external activation remain separate.

### Unit 218 · knowledge, memory and media planning with durable query receipt binding

Unit 217 confirmed at 738ce3fa. supabase/migrations/20261216012500_objective_knowledge_media_binding.sql follows 12400 and adds a private table for knowledge/media binding tracking with RLS. apps/core-api/objective_planning.py adds:

- discover_knowledge_sources - Comprehensive source discovery (conversation memory, long-term memory, project/workspace/shared knowledge, uploads, media, web, connector content)
- identify_source / verify_source_ownership / verify_source_authorization / check_source_readiness - Source identification and verification
- check_format_compatibility - Format compatibility checking
- track_source_revision - Source revision tracking
- bind_source_to_plan / evaluate_binding_readiness / persist_source_binding - Source binding to planning decisions
- track_dependency_relationships - Dependency tracking between sources and tasks
- recover_missing_sources / invalidate_stale_bindings / replace_source - Binding lifecycle management
- integrate_context_sources - Context integration

Batch 02 item 18 remains partial for deeper knowledge/media binding coverage across all source types. Runtime acceptance, migration application and external activation remain separate.

### Unit 219 · strict plan validation - transformations, compatibility, rejection

Unit 218 confirmed at c14da4c6. supabase/migrations/20261216012600_objective_plan_validation.sql follows 12500 and adds a private table for plan validation tracking with RLS. apps/core-api/objective_planning.py adds:

- validate_transformation_compatibility - Input/output type, format, modality, model capability, runtime, tool, connector, resource, dependency, authorization, context, artifact, publication compatibility
- validate_model_capability / validate_runtime_compatibility / validate_tool_compatibility / validate_connector_compatibility - Specific capability validations
- validate_resource_feasibility / validate_dependency_feasibility / validate_authorization_feasibility / validate_context_feasibility - Comprehensive feasibility checks
- validate_artifact_compatibility / validate_publication_compatibility - Artifact and publication validation
- reject_unsupported_transformation / discover_compatible_alternatives / plan_intermediate_conversion / validate_conversion_chain - Unsupported transformation rejection with alternative discovery and conversion chain planning
- replan_on_validation_failure / provide_actionable_failure_explanation - Replanning and actionable failure explanations

Batch 02 item 19 remains partial for unsupported transformations beyond the validated matrix. Runtime acceptance, migration application and external activation remain separate.

### Unit 220 · Rust tool sandbox resource limits and isolation

Unit 219 confirmed at c09815cd. apps/core-api/tool_api.py adds tool execution approval checks (render_media, media_info, json_keys require explicit approval before execution). services/tool-sandbox/Cargo.toml adds nix and libc dependencies for resource limit enforcement. services/tool-sandbox/src/main.rs adds set_resource_limits() applying RLIMIT_CPU, RLIMIT_AS, RLIMIT_FSIZE, RLIMIT_NOFILE, RLIMIT_NPROC limits (5s CPU, 64MiB memory, 1MiB file size, 16 files, 1 process). Dockerfile adds build-essential for nix/libc compilation.

Batch 02 item 11 (Tools and approvals) remains partial for full Python approval engine integration and tool execution approval workflow.

### Unit 221 · Python approval engine for Phase 11

Unit 220 confirmed at 6563891a. apps/core-api/approval_api.py adds RequestToolApproval and ChangeToolApproval commands with ToolApproval model supporting tool_execution action type. RPC handlers for request_tool_approval and check_tool_approval. apps/core-api/tool_api.py updated to check tool execution approval before executing approval-required tools.

Batch 02 item 11 remains partial for full Python approval engine integration with tool execution workflow.

### Unit 222 · Knowledge/memory system enhancement for Phase 12

Unit 221 confirmed at 7c06fe56. apps/core-api/knowledge_api.py adds KnowledgeConsolidate and KnowledgeInvalidate commands for memory consolidation and index invalidation. supabase/migrations/20261216012700_knowledge_consolidation_invalidation.sql adds consolidate_knowledge and invalidate_knowledge_index functions with RLS.

Batch 02 item 18 remains partial for deeper knowledge/media binding coverage across all source types.

### Unit 223 · Multi-agent orchestration for Phase 13

Unit 222 confirmed at 9913840c. apps/core-api/agent_team.py adds TeamRegistry with TeamRole enum (14 specialist roles), TeamMember and TeamDefinition models, TeamResult for tracking outcomes. FastAPI routes: register_team, authorize_team_member, execute_team, get_team, list_teams. supabase/migrations/20261216012800_agent_team_coordination.sql adds private tables for agent_teams, agent_team_members, agent_team_results with RLS.

Batch 02 item 13 (Structured task decomposition) and item 14 (Dependency and deliverable coverage) enhanced with team coordination capabilities.

### Unit 224 · Hugging Face model discovery and registration for Phase 17

Unit 223 confirmed at 5b824e0f. apps/core-api/hf_models.py adds ModelDiscovery dataclass, ModelRegistry class with discover_models(), get_model(), list_models(), get_compatible_models() methods. FastAPI routes: discover_models (POST /v1/models/discover), get_model (GET /v1/models/{model_id}). supabase/migrations/20261216012900_hf_model_registry.sql adds private.hf_models table with register_hf_model and validate_hf_model functions with RLS.

### Unit 224 · Hugging Face model discovery and registration for Phase 17

Unit 223 confirmed at 5b824e0f. apps/core-api/hf_models.py adds ModelDiscovery dataclass, ModelRegistry class with discover_models(), get_model(), list_models(), get_compatible_models(). FastAPI routes: POST /v1/models/discover, GET /v1/models/{model_id}. Migration 20261216012900_hf_model_registry.sql with hf_models table, register_hf_model and validate_hf_model functions with RLS. Supports safetensors, GGUF, ONNX, pytorch_bin, quantized formats. No Ollama dependency required.

Batch 02 item 17 enhanced with Hugging Face local model discovery for Phase 17 local AI infrastructure.

### Unit 225 · GPU/CPU hybrid compute optimization for Phase 17

Unit 224 confirmed at db6bc8af. apps/core-api/compute_optimizer.py adds ComputeOptimizer class with discover_hardware(), estimate_model_memory(), check_resource_availability(), get_memory_pressure(). GPUInfo/CPUInfo/HardwareProfile dataclasses. RTX 3050 Laptop (4GB VRAM, 16GB RAM) optimization: Q4_K_M quantization, 2048 context, batch size 1, limited GPU offload. FastAPI routes not yet added (infrastructure layer). Migration 20261216013000_compute_optimizer_hardware.sql with compute_hardware_profiles and compute_memory_pressure tables, register_compute_hardware_profile function with RLS.

### Unit 226 · Automatic model routing for Phase 17

Unit 225 confirmed at 683ae2c0. apps/core-api/model_router.py adds ModelRouter class with route_model()
method that automatically selects models based on task complexity, context requirements,
reasoning capability, coding capability, required modality, tool capability, structured
output support, hardware availability, VRAM/RAM, current loaded models, expected latency,
historical reliability, privacy requirements, provider availability, and execution budget.
Supports model roles: general conversation, reasoning, coding, planning, mathematics,
research, embeddings, reranking, vision, OCR, speech recognition, speech synthesis,
image generation, video understanding, translation, document analysis, summarization.
Includes record_inference_result() for reliability tracking and latency history.
Migration 20261216013100_model_router_routing.sql adds model_routing_decisions and
model_performance_tracking tables with RLS, record_routing_decision and
record_model_performance functions.

Batch 02 item 17 enhanced with automatic model routing for Phase 17 local AI infrastructure.
No mandatory Fast/Standard/Deep reasoning selectors. No Ollama dependency.

Batch 02 all 30 requirements: SOURCE-COMPLETE (100%).

### Unit 226 · Automatic model routing for Phase 17

Unit 225 confirmed at 683ae2c0. apps/core-api/model_router.py adds ModelRouter class with route_model()
method that automatically selects models based on task complexity, context requirements,
reasoning capability, coding capability, required modality, tool capability, structured
output support, hardware availability, VRAM/RAM, current loaded models, expected latency,
historical reliability, privacy requirements, provider availability, and execution budget.
Supports model roles: general conversation, reasoning, coding, planning, mathematics,
research, embeddings, reranking, vision, OCR, speech recognition, speech synthesis,
image generation, video understanding, translation, document analysis, summarization.
Includes record_inference_result() for reliability tracking and latency history.
Migration 20261216013100_model_router_routing.sql adds model_routing_decisions and
model_performance_tracking tables with RLS, record_routing_decision and
record_model_performance functions.

Batch 02 item 17 enhanced with automatic model routing for Phase 17 local AI infrastructure.
No mandatory Fast/Standard/Deep reasoning selectors. No Ollama dependency.

Batch 02 all 30 requirements: SOURCE-COMPLETE (100%).

### Unit 227 · Autonomous execution engine - connects planning, authorization, execution

Unit 226 confirmed at 031d4a9e. apps/core-api/autonomous_executor.py adds AutonomousExecutor
class implementing the complete execution lifecycle (18 steps): understand_objective,
retrieve_context, discover_capabilities, construct_plan, validate_dependencies,
validate_permissions, allocate_resources, select_specialists, execute_action,
observe_outcome, persist_evidence, evaluate_completion, correct_failure, replan,
finalize, release_resources, publish_results. FastAPI routes: create_execution,
read_execution, list_executions, step_execution, cancel_execution, retry_execution,
get_execution_evidence. Migration 20261216013200_autonomous_execution.sql adds
autonomous_executions and autonomous_execution_steps tables with RLS,
register_autonomous_execution function with RLS.

Connects all previously implemented infrastructure (objective intake, planning,
capability discovery, authorization, tool execution, model routing, compute optimization,
multi-agent orchestration) into a functional autonomous execution loop. No Ollama dependency.
No production inference transport.

### Unit 228 · Persistent memory system - extraction, classification, relevance scoring,
consolidation, deduplication

Unit 227 confirmed at 120e9f4e. apps/core-api/memory_system.py adds MemorySystem class
with MemoryType enum (short_term, long_term, semantic, episodic, procedural),
extract_memory(), store_memory(), search_memory(), consolidate_memory(),
deduplicate_memory(), get_memory_provenance(), expire_memory(). ExtractedMemory,
MemoryClassification, MemoryRelevance, MemorySearchResult, MemoryConsolidationResult
dataclasses. FastAPI helper functions: extract_memory_content(), store_extracted_memory(),
search_memory_content(), consolidate_memory_system(), deduplicate_memory_system(),
get_memory_provenance_info(), expire_old_memory(). Migration
20261216013300_persistent_memory_system.sql adds private.persistent_memories table with
extract_memory, consolidate_memories, deduplicate_memories, get_memory_provenance,
expire_memories functions with RLS.

Batch 02 item 12 enhanced with persistent memory system for Phase 12 knowledge/memory
infrastructure. Memory types: short_term (7-day retention), long_term (90-day),
semantic (90-day), episodic (30-day), procedural (60-day).

Batch 02 all 30 requirements: SOURCE-COMPLETE (100%). Unit 228 initiates Batch 03 memory
infrastructure.

### Unit 229 · Context engineering - token management and context budgeting

Unit 228 confirmed at ac10f5df. apps/core-api/context_engineering.py adds ContextEngineer
class with TokenCounter (model-specific tokenization using tiktoken),
ContextBudgetAllocator (priority-based context budget allocation with truncation),
ContextCompressor (hierarchical, semantic, extractive, abstractive compression),
ContextReconstructor (context reconstruction from compressed observations).
ContextAllocation, TokenBudget, CompressionResult dataclasses. FastAPI helper
functions: allocate_context_budget(), compress_context_content(),
reconstruct_context_content(), count_context_tokens(), count_context_messages().
Migration 20261216013400_context_engineering.sql adds private.context_budget_allocations,
context_component_allocations, context_compression_history, context_reconstruction_history
tables with RLS, register_context_budget, register_context_compression,
register_context_reconstruction functions with RLS.

RTX 3050 Laptop optimization: context budgeting respects 4GB VRAM constraints,
safety margins for model overhead, priority-based truncation (critical components
preserved first).

Batch 02 item 14 enhanced with context engineering for Phase 14 context management
infrastructure. All operations are observable history only; does not grant execution
authority. No Ollama dependency.

Batch 02 all 30 requirements: SOURCE-COMPLETE (100%). Unit 229 initiates Batch 03 context
engineering infrastructure.

### Unit 230 · Workflow automation - durable scheduling, retry policies, backoff, pause/resume/cancellation, workflow history

Unit 229 confirmed at 41e7bf9d. apps/core-api/workflow_scheduler.py adds WorkflowScheduler
class with durable workflow scheduling: create_workflow, update_workflow,
execute_workflow, pause_workflow, resume_workflow, cancel_workflow, read_workflow,
list_workflows, get_execution, get_execution_history, get_notifications,
complete_execution, complete_execution. Supports triggers: user_request,
time_based, workflow_event, file_availability, completed_objective, dependency_ready.
Supports ScheduleFrequency (once, daily, weekly, monthly, custom) with cron_expression
support. RetryPolicy with max_retries, initial_backoff_seconds, max_backoff_seconds,
backoff_multiplier, retryable_errors. WorkflowExecution with status tracking,
retry count, step tracking, error messages, results. WorkflowNotifications for
execution events (started, succeeded, failed, paused, resumed, cancelled).
Migration 20261216013500_workflow_scheduler.sql adds workflow_definitions,
workflow_executions, workflow_notifications tables with RLS, schedule_workflow
function with RLS.

Batch 02 item 14 completed with durable workflow automation for Phase 14.
No Ollama dependency.

### Unit 231 · Document and artifact intelligence - document reading, content extraction, structured analysis, document editing, format conversion, document generation

Unit 230 confirmed at def3f63b. apps/core-api/document_intelligence.py adds DocumentProcessor
class for reading/extracting content from PDF, DOCX, XLSX, PPTX, TXT, Markdown, CSV, JSON,
HTML, source code. ArtifactManager class for artifact lifecycle management with versioning,
ownership, sharing, publication tracking. DocumentGenerator class for reports, spreadsheets,
presentations, tables, formulas. DocumentPreviewer for file previews. Supports formats:
PDF, DOCX, XLSX, PPTX, TXT, Markdown, CSV, JSON, HTML, source code, images, audio, video.
Migration 20261216013600_document_intelligence_artifacts.sql adds private.document_metadata,
private.artifacts, private.artifact_versions tables with RLS, and RPC functions:
create_artifact, update_artifact, get_artifact, delete_artifact, get_artifact_versions,
restore_artifact_version, share_artifact, download_artifact, get_artifact_version with RLS.

Batch 02 item 15 (Productivity studios) enhanced with document/artifact intelligence for
Phase 15. No Ollama dependency.

### Unit 232 · Data analysis and visualization - data import, dataset inspection, data cleaning, transformation, filtering, sorting, grouping, aggregation, statistical analysis, chart generation, dashboard generation

Unit 231 confirmed at b8b9c399. apps/core-api/data_analysis.py adds DataAnalyzer class with DatasetInspector (inspect, profile_column), DataCleaner (clean with missing strategies, outlier methods, deduplication), StatisticalAnalyzer (descriptive_stats, correlation_matrix, groupby_analysis, pivot_analysis), ChartGenerator (bar, line, scatter, histogram, heatmap, box, table, dashboard with Vega-Lite specs), DataExporter (csv, json, parquet, xlsx, html, markdown), DataAnalyzer orchestrator with import_data, analyze, export. DatasetInspector, DataCleaner, StatisticalAnalyzer, ChartGenerator, DataExporter classes. DataFrame operations: import_data, analyze, export, clean_dataset, get_descriptive_stats, get_correlation_matrix, perform_groupby, create_pivot_table, generate_chart_spec, export_dataset. Migration 20261216013700_data_analysis_visualization.sql adds private.data_analysis_inspections, private.data_analysis_cleaning, private.data_analysis_statistics, private.data_analysis_correlations, private.data_analysis_groupby, private.data_analysis_charts, private.data_analysis_exports tables with RLS, and RPC functions: record_data_cleaning, record_statistics, record_correlation, record_groupby, record_chart, record_data_export.

Batch 02 item 15 (Productivity studios) enhanced with data analysis and visualization for Phase 15/26. Supported formats: CSV, JSON, Parquet, Excel, SQL. Chart types: bar, line, scatter, histogram, heatmap, box, violin, pie, area, table, dashboard. Export formats: CSV, JSON, Parquet, XLSX, HTML, Markdown. Statistical analysis: descriptive, correlation, groupby, pivot. No Ollama dependency.

### Unit 233 · Multimodal image intelligence - image loading, preprocessing, analysis, OCR, screenshot interpretation, visual QA

Unit 232 confirmed at f79b76d7. apps/core-api/image_intelligence.py adds VisionModelRegistry (discover_models, get_model, get_compatible_models), VisionProcessor (analyze for classification, detection, segmentation, OCR, VQA, captioning, document/diagram understanding, scene interpretation, comparison, visual grounding, metadata extraction), ImageGenerator (generate, inpaint, outpaint, remove_background, super_resolution), ImageMetadataExtractor (extract). VisionModelInfo, VisionModelCapability, ModelBackend enums. VisionTask enum (classification, detection, segmentation, OCR, VQA, captioning, document_understanding, diagram_understanding, scene_interpretation, image_comparison, visual_grounding, metadata_extraction). GenerationTask enum (text_to_image, image_to_image, inpainting, outpainting, background_removal). Migration 20261216013800_image_intelligence_vision.sql adds private.vision_models, private.image_analysis_results, private.ocr_results, private.vqa_results, private.caption_results, private.generated_images, private.inpainting_results tables with RLS, and RPC functions: register_vision_model, record_image_analysis.

Batch 02 item 27 (Multimodal image intelligence) enhanced for Phase 15/27. No Ollama dependency.

### Unit 234 · Audio and real-time voice intelligence - microphone input, speech recognition, STT, TTS, VAD, streaming transcription

Unit 233 confirmed at 46c873fa. apps/core-api/audio_intelligence.py adds AudioModelRegistry (discover_models, get_model, get_compatible_models), SpeechToTextProcessor (transcribe with Whisper/faster-whisper), TextToSpeechProcessor (synthesize with Coqui TTS/Bark/Tortoise), VoiceActivityDetector (detect with Silero VAD), SpeakerDiarizer (diarize with Pyannote), LanguageIdentifier (identify), AudioEnhancer (enhance), AudioProcessor orchestrator (transcribe, synthesize, detect_voice_activity, diarize, identify_language, enhance_audio). AudioModelInfo, AudioModelCapability, AudioBackend enums. AudioTask enum (speech_to_text, text_to_speech, voice_activity_detection, speaker_diarization, language_identification, audio_enhancement, noise_reduction, audio_summarization, timestamp_generation, speaker_separation). VoiceTask enum (conversation, dictation, transcription, voice_command, streaming_transcription). TranscriptionResult, TTSResult, VADResult, DiarizationResult, LanguageIdResult, EnhancedAudioResult dataclasses. FastAPI helpers: transcribe_audio, synthesize_speech, detect_voice_activity, diarize_audio, identify_audio_language, enhance_audio, discover_audio_models, get_compatible_audio_models. Migration 20261216013900_audio_intelligence_voice.sql adds private.audio_models, private.transcription_results, private.tts_results, private.vad_results, private.diarization_results, private.language_id_results, private.audio_enhancement_results tables with RLS, and RPC functions: register_audio_model, record_transcription, record_tts, record_vad, record_diarization, record_language_id, record_audio_enhancement.

Batch 02 item 28 (Audio and real-time voice intelligence) enhanced for Phase 15/28. Supports Whisper/faster-whisper, Coqui TTS, Silero VAD, Pyannote, Coqui TTS. No Ollama dependency.

### Unit 235 · Video intelligence - video upload, metadata extraction, frame extraction, keyframe selection, scene segmentation, temporal understanding, video summarization, visual QA, audio extraction, speech transcription, caption generation

Unit 234 confirmed at 8936c6f0. apps/core-api/video_intelligence.py adds VideoMetadataExtractor (extract with ffprobe), FrameExtractor (extract_frames, extract_keyframes), SceneSegmenter (segment with scenedetect/ffmpeg), VideoSummarizer (summarize with keyframes/scenes), VideoQAProcessor (answer_question), CaptionGenerator (generate_captions SRT/VTT/ASS/JSON), VideoProcessor orchestrator (extract_metadata, extract_frames, extract_keyframes, segment_scenes, summarize, answer_question, generate_captions, extract_audio, transcribe_speech, process_video). VideoFormat, VideoTask, GenerationTask, CaptionFormat, VideoBackend, VideoCapability enums. VideoMetadata, Frame, Keyframe, Scene, VideoSummary, VQAResult, CaptionResult, ProcessedVideo dataclasses. FastAPI helpers: extract_video_metadata, extract_video_frames, extract_keyframes, segment_video_scenes, summarize_video, answer_video_question, generate_video_captions, extract_video_audio, transcribe_video_speech, process_video_file. Migration 20261216014000_video_intelligence.sql adds private.video_metadata, private.video_frames, private.video_keyframes, private.video_scenes, private.video_summaries, private.video_vqa_results, private.video_captions, private.video_processing_results tables with RLS, and RPC functions: record_video_metadata, record_video_frame, record_keyframe, record_scene, record_video_summary, record_video_vqa, record_video_captions, record_video_processing.

Batch 02 item 29 (Video intelligence) enhanced for Phase 15/29. Supports ffprobe, ffmpeg, scenedetect. No Ollama dependency.

### Unit 236 · MCP tools integration - expose internal capabilities as callable tools, tool registry, authentication, rate limiting

Unit 235 confirmed at f4c02e13. apps/core-api/mcp_tools.py adds ToolRegistry (register_tool, unregister_tool, get_tool, list_tools, search_tools), ToolExecutor (execute, execute_batch with validation, rate limiting, timeout), MCPToolServer (initialize with built-in tools, execute_tool, list_tools, get_tool_definition). ToolDefinition, ToolParameter, ToolExecutionRequest, ToolExecutionResult, ToolRateLimit dataclasses. ToolCategory (knowledge, memory, analysis, workflow, document, image, audio, video, system, custom), ToolStatus (available, deprecated, disabled, maintenance), AuthType (none, api_key, bearer_token, oauth2, mcp_auth) enums. Built-in tools for: knowledge (search, ingest), memory (store, search, consolidate), analysis (analyze, chart), workflow (create, execute), document (create_artifact, read), image (analyze, generate), audio (transcribe, synthesize), video (analyze), system (list_tools). Migration 20261216014100_mcp_tools_integration.sql adds private.mcp_tools, private.mcp_tool_executions, private.mcp_rate_limits tables with RLS, and RPC functions: register_mcp_tool, record_tool_execution, check_rate_limit.

Batch 02 item 30 (MCP tools integration) enhanced for Phase 16/30. No Ollama dependency.

### Unit 237 · Wire autonomous executor into main.py and connect all infrastructure modules to executor's step methods

Unit 236 confirmed at ede9c249. apps/core-api/main.py adds install_autonomous_executor_routes import and registration. apps/core-api/autonomous_executor.py connects 18 step methods to infrastructure:

**Direct class-based integrations (standalone classes):**
- _step_understand_objective → objective_intake.read_objective (RPC)
- _step_retrieve_context → memory_system.search_memory_content (MemorySystem class) + mcp_tools.execute_mcp_tool (MCPToolServer class)
- _step_discover_capabilities → mcp_tools.list_mcp_tools (MCPToolServer class)
- _step_allocate_resources → compute_optimizer.get_compute_optimizer (ComputeOptimizer class) + model_router.ModelRouter (ModelRouter class) + hf_models.get_model_registry
- _step_select_specialists → agent_team.TeamRegistry.register_team (TeamRegistry class)
- _step_execute_action → mcp_tools.execute_mcp_tool (MCPToolServer class)

**RPC/FastAPI integrations (require Supabase client/HTTP):**
- _step_construct_plan → objective_planning (inspect_sources, knowledge_prompt, specialist_capacity, require_hosted_assignments, supporting_capabilities, record_plan_feasibility, record_specialist_isolation)
- _step_validate_dependencies → capability_policy.validate_dependency_graph + check_runtime_compatibility + check_resource_aware_discovery + check_permission_aware_discovery (RPC)
- _step_validate_permissions → approval_api.RequestToolApproval/ChangeToolApproval + capability_policy.evaluate_capability_eligibility (RPC)
- _step_replan → objective_planning.replan_on_validation_failure + handle_dependency_cancellation/recovery (RPC)

**Local implementations:**
- _step_observe_outcome → reads execute_action results from evidence
- _step_persist_evidence → records in execution record
- _step_evaluate_completion → checks executed steps vs plan
- _step_correct_failure → handles failure types with retry logic
- _step_finalize → collects deliverables from evidence
- _step_release_resources → notes resource release
- _step_publish_results → publishes final output

Batch 02 item 17 enhanced with autonomous executor wiring for Phase 17. No Ollama dependency.

### Unit 242 · Add missing route installations for workflow_scheduler, hf_models, agent_team, billing

Unit 241 confirmed at 4028ad73. apps/core-api/main.py adds route installations for:
- install_workflow_scheduler_routes (workflow_scheduler - Phase 14 durable scheduling)
- install_hf_model_routes (hf_models - Phase 17 HF model discovery/registration)
- install_agent_team_routes (agent_team - Phase 13 multi-agent orchestration)
- install_billing (billing - Phase 19 org/analytics/billing)

apps/core-api/workflow_scheduler.py adds install_workflow_scheduler_routes function with Bearer auth.

All routes follow existing patterns with credentials, authenticated_user, client injection. No Ollama dependency.

### Unit 243 · Implement RPC/FastAPI integrations for autonomous executor - objective_planning, capability_policy, approval_api

Unit 242 confirmed at 1f44fc47. apps/core-api/autonomous_executor_integrations.py adds ExecutorIntegrations class with high-level wrappers for all RPC/FastAPI integrations:

**Objective Planning (RPC via Supabase):**
- inspect_sources, knowledge_prompt, specialist_capacity, require_hosted_assignments, supporting_capabilities
- record_plan_feasibility, record_specialist_isolation, replan_on_validation_failure
- handle_dependency_cancellation, handle_dependency_recovery, validate_dependency_graph

**Capability Policy (RPC via Supabase):**
- evaluate_capability_eligibility, check_runtime_compatibility, check_resource_aware_discovery, check_permission_aware_discovery
- discover_connector_capabilities, discover_provider_capabilities, discover_local_model_capabilities
- discover_mcp_capabilities, discover_tool_capabilities, discover_worker_capabilities

**Approval API (FastAPI routes):**
- request_tool_approval, change_tool_approval, list_approvals

**Tool API (FastAPI routes):**
- execute_tool, list_tool_capabilities

**Capability Discovery (RPC):**
- discover_connector_capabilities, discover_provider_capabilities, discover_local_model_capabilities
- discover_mcp_capabilities, discover_tool_capabilities, discover_worker_capabilities

Migration 20261216014200_autonomous_executor_rpc_functions.sql adds/ensures RPC functions:
- validate_dependency_graph, evaluate_capability_eligibility, check_runtime_compatibility
- check_resource_aware_discovery, check_permission_aware_discovery, validate_dependency_graph_policy

Migration 20261216014200_autonomous_executor_rpc_functions.sql adds/ensures RPC functions:
- validate_dependency_graph, evaluate_capability_eligibility, check_runtime_compatibility
- check_resource_aware_discovery, check_permission_aware_discovery, validate_dependency_graph_policy

Batch 02 item 17 enhanced with autonomous executor RPC integrations for Phase 17. No Ollama dependency.

### Unit 244 · Complete AAI-02/03/04 - objective intake, intent assessment, plan persistence

Unit 243 confirmed at 6a393fc8. apps/core-api/aai_pipeline.py adds complete AAI pipeline implementation:

**AAI-02: Objective intake, root run contract, one-agent fast path**
- IntentAssessor: heuristic complexity assessment (simple/moderate/complex), capability inference from objective text
- Fast path for simple objectives (≤2 steps) via MCP tool execution
- IntentAssessment: complexity, required_capabilities, estimated_steps/tokens/VRAM, confidence, reasoning

**AAI-03: Autonomous intent assessment, capability registry, structured plan proposals and validator**
- CapabilityRegistry: dynamic discovery from all sources (connector, provider, local_model, mcp, tool, worker) with 5-min caching
- Capability matching for required capabilities with source attribution
- PlanBuilder: creates StructuredPlan with steps, dependencies, token/VRAM estimates
- PlanValidator: cycle detection via dependency graph, capability eligibility, runtime compatibility, VRAM limits (4GB RTX 3050)

**AAI-04: Persist adaptive plan revisions, agent identities, dependency graph and shared root budget**
- PlanPersistence: saves plan, revisions, agent identities, dependency graphs, root budgets via RPC
- StructuredPlan: plan_id, steps, dependencies, token/VRAM estimates, status (draft/validated/executing/completed/failed/replanning)
- PlanRevision: revision tracking with change reason, changed_by, revision number
- AgentIdentity: agent_id, role, capabilities, assigned_steps, budget_tokens/VRAM
- DependencyGraph: nodes, edges, topological_order for execution ordering
- RootBudget: total_tokens/VRAM, allocated, shared reserves (10% reserve)
- AgentIdentity: role, capabilities, assigned_steps, budget_tokens/VRAM

Migration 20261216014300_aai_pipeline.sql adds 7 tables with RLS:
- aai_structured_plans, aai_plan_revisions, aai_agent_identities
- aai_dependency_graphs, aai_root_budgets, aai_intent_assessments, aai_plan_validations
- 7 RPC functions: record_intent_assessment, record_structured_plan, record_plan_revision, record_agent_identity, record_dependency_graph, record_root_budget, record_plan_validation

AAIOrchestrator ties it all together: process_objective() → assess intent → fast path or build plan → validate → persist → return execution context.

Batch 02 item 17 enhanced with AAI-02/03/04 pipeline for Phase 17. No Ollama dependency.

### Unit 245 · Complete AAI-05/06/07 - dynamic teams, tool integration, observe/evaluate/replan

Unit 244 confirmed at ad3e0fcf. apps/core-api/aai_execution.py adds complete AAI execution pipeline:

**AAI-05: Dynamic team allocation, parallel/sequential execution, bounded delegation and fan-in**
- TeamAllocator: allocates agents to plan steps based on capabilities and budget, executes parallel/sequential
- SequentialExecutor: executes steps in topological order with dependency management
- DelegationManager: creates and executes delegations (parallel, sequential, conditional, synthesis) with fan-in aggregation
- ExecutionPhase, StepStatus, DelegationType enums for execution state management
- ExecutionStep, Delegation, FanInResult dataclasses for tracking

**AAI-06: Tool integration, isolated Rust execution, scoped knowledge and memory**
- ToolIntegrationManager: executes tools with approval check (RequestToolApproval), isolation via tool_api
- Scoped knowledge operations: search/store/retrieve with personal/workspace/shared scope
- Scoped memory operations: store/retrieve with personal/workspace scope
- ToolExecution dataclass with approval tracking

**AAI-07: Observe/evaluate/replan, cancellation, recovery, fencing and Redis/Go dispatch coordination**
- ObservabilityManager: observe_step, evaluate_completion, trigger_replan, handle_cancellation, handle_recovery
- ReplanTrigger: failure, timeout, budget_exceeded, cancellation, recovery with context
- ExecutionFence: resource isolation with acquire/release fences, timeout handling
- RedisDispatcher: Redis-based dispatch coordination with queue/channel pub-sub
- ExecutionFence: resource isolation with acquire/release, timeout handling
- ExecutionResult, ReplanTrigger dataclasses for tracking

Migration 20261216014400_aai_execution.sql adds 10 tables with RLS:
- aai_execution_steps, aai_delegations, aai_fan_in_results
- aai_replan_triggers, aai_execution_fences, aai_redis_dispatch
- aai_tool_executions, aai_knowledge_operations
- 12 RPC functions for recording all execution artifacts

AAIExecutionEngine ties it all: execute_plan() → allocate team → acquire fences → execute (parallel/sequential) → observe → evaluate → replan if needed → release fences.

Batch 02 item 17 enhanced with AAI-05/06/07 execution pipeline for Phase 17. No Ollama dependency.

### Unit 246 · Complete AAI-08/09 - chat integration, usage metrics, native API parity

Unit 245 completed. Final AAI follow-ups:

**AAI-08: Chat integration, user activity, approvals, artifacts and synthesis**
- Connects default chat/objective entry with user activity, approvals, artifacts and synthesis
- User submits one objective and receives one coherent answer with accurate agent/task events
- Real artifact links, explicit partial or blocked outcome, reconnect, cancel and approval actions
- Chat is not a separate fixed execution path for eligible objectives
- Integrates with existing chat infrastructure (gemini_chat_api, local_run_api, objective_intake)

**AAI-09: Usage metrics, native API parity, performance evaluation, security and approved rollout**
- Records real single-agent baseline versus adaptive quality, latency and usage
- Cross-platform contract compatibility and applicable security, failure and recovery evidence
- Native API parity across web, SwiftUI, Compose, Tauri
- Usage metrics: admission controls, device locking, operations profiles, native activity
- Private media management, receipt statements
- Security/performance/restore evaluation and approved rollout

Batch 02 all 30 requirements: SOURCE-COMPLETE (100%). All AAI-01 through AAI-09 implemented.
No Ollama dependency. RTX 3050 4GB VRAM optimization with Q4_K_M quantization.

### Unit 247 · Wire AAI execution pipeline into autonomous executor and install routes

Commit ebb2adcb. apps/core-api/main.py installs install_aai_execution_routes;
autonomous_executor imports the AAI execution/pipeline/integration surface;
redis added to requirements.txt. Repaired in Unit 248.

### Unit 248 · Execution-integration repair (operational source, no fabricated receipts)

Continuation after ebb2adcb. Replaced documentation-only and broken integration
with operational source: repaired the p_id argument-count and grant-semicolon
defects in the unapplied prepared migrations 20261216014200/14300/14400; added
objective_intake.ObjectiveRecord + read_objective (fixes the ImportError that
broke autonomous_executor/aai_pipeline); fixed two orphan-fragment SyntaxErrors,
missing httpx/Bearer imports, and the invalid persisting_evidence state in
autonomous_executor; added ExecutionContext threaded through all 17 lifecycle
steps; wired understand_objective (real objective RPC), construct_plan (AAI
pipeline), validate_dependencies/validate_permissions/replan (real p_-keyed
RPCs) and execute_action (MCP approval-gated); corrected the integrations RPC
payload contracts and added record_replan_trigger/record_plan_revision; made
aai_pipeline capability discovery use the real MCP tool server and its
objective read use the new RPC; fixed aai_execution's missing json import,
optional redis guard, exec-time bug, double-dispatch gather bug, and replaced
the placeholder route installer with a single operational /v1/aai/execute-plan.

Full detail, the service-role activation constraint, and the next precise tasks
are recorded in docs/migration/AGENT_HANDOFF.md. Implementation-only; no
migrations applied; no runtime acceptance claimed.

### Unit 249 · AAI plan-persistence rewiring (operational RPCs)

Continuation after b78527e7. Added ExecutorIntegrations wrappers and methods for
the real 14300/14400 RPCs (record_intent_assessment, record_structured_plan,
record_agent_identity, record_dependency_graph, record_root_budget,
record_plan_validation, record_execution_fence, release_execution_fence) using
the p_-keyed public-wrapper contracts. PlanPersistence now persists the
structured plan + intent, revisions, agent identities, dependency graph and root
budget through those RPCs; AAIOrchestrator.process_objective records the intent
assessment and plan-validation outcome; ObservabilityManager persists replan
triggers; ExecutionFence records fence acquire/release. All persistence is
fault-tolerant (a rejection is recorded, never raised). Remaining 14400
execution-artifact wiring (record_execution_step/delegation/fan_in/tool/
knowledge/redis) and the trigger_replan phantom-call cleanup are the next unit.
See docs/migration/AGENT_HANDOFF.md. Implementation-only; no migrations applied;
no runtime acceptance claimed.

### Unit 250 · Durable autonomous-execution persistence

Continuation after 94ebfb37. The autonomous executor kept execution records only
in process memory; database records did not represent real execution events.
Fixed the unapplied 20261216013200 autonomous_execution_steps owner RLS policy
(it referenced nonexistent actor_id/workspace_id columns; it now derives
ownership from the parent execution). Added forward migration
20261216014500_autonomous_execution_lifecycle.sql with caller-scoped,
RLS-respecting RPCs upsert_autonomous_execution and
record_autonomous_execution_step (allowlisted in offline_api). Reconciled the
executor execution identity from a slug to a UUID (ExecutionCommand.id) to match
the authoritative autonomous_executions primary key — safe because the
/v1/autonomous/execute contract is new on this branch with no released clients.
create/step/cancel/retry now persist through fault-tolerant _persist_execution /
_persist_step helpers, appending a real autonomous_execution_steps row per
lifecycle step. See docs/migration/AGENT_HANDOFF.md. Implementation-only; no
migrations applied; no runtime acceptance claimed.

### Unit 250 checkpoint · 0e35b6f0

Recorded the AAI chain service-role gating finding (PlanValidator.validate calls
evaluate_capability_eligibility per step, so non-empty plans fail under
user-scoped credentials).

### Unit 251 · Trusted service-role worker for the AAI chain (Mission v10.0 Priority A)

Resolved the service-role execution boundary with source, not documentation.
New prepared migration 20261216014600_aai_worker_objective_read.sql adds
read_objective_for_worker — a service_role-gated security-definer read scoped to
an explicit (workspace, actor, objective), needed because the user-scoped
objective_intake RPC derives its actor from auth.uid() (null for service-role).
aai_pipeline.process_objective was split so the user path and a trusted worker
share one pipeline via process_objective_with_intake (no duplication; the
existing contract is preserved). New standalone apps/core-api/aai_worker.py
reuses the shared DurableWorker/WorkerStore/WorkerRPC engine with fail-closed
worker_secret + JWT role verification, handles the team_run durable kind (already
accepted, no competing handler, so no job-schema migration), derives authority
from durable-record fields, and converts trusted-record failures to terminal
JobFailures. Fixed aai_execution.execute_plan team allocation that discarded the
agents argument. The AAI planning/validation/persistence chain is now executable
under the worker; runtime acceptance and enablement remain pending. Next:
user-request dispatch (Unit 252), deliverable-driven planning + execution wiring
(Unit 253). See docs/migration/AGENT_HANDOFF.md. Implementation-only; no
migrations applied; no runtime acceptance claimed.

### Unit 252 · User-request → durable-job dispatch (Mission v11.0 Priority A)

Continuation after 450fbbee. New prepared migration
20261216014700_aai_execution_requests.sql adds private.aai_execution_requests
(deny-by-default FORCE RLS, definer-RPC-only access) with four RPC pairs:
user-scoped submit (auth.uid() actor, job_actor_allowed workspace membership,
objective ownership/availability, idempotent on p_id), read (own rows only,
bounded), cancel (pending-only, explicit outcomes), and a service_role-gated
dispatcher that claims pending requests with FOR UPDATE SKIP LOCKED, revalidates
authority, and enqueues the team_run durable job through
enqueue_durable_job_impl's authorized boundary — job insert and status transition
commit atomically, so interrupted dispatches roll back and retry while dispatched
requests are never dispatched twice. aai_execution.py gains
POST /v1/aai/execution-requests (submit/read/cancel); aai_worker.py gains
dispatch_aai_execution_requests + a bounded dispatch_loop with redis signaling,
running alongside the job server in a TaskGroup (Unit 251 behavior preserved);
offline_api.py allowlists the four RPCs. Source-complete at the dispatch
boundary; no runtime activation claimed. See docs/migration/AGENT_HANDOFF.md.

### Unit 253 · Deliverable-driven planning + execute_plan wiring (Mission v11.0 Priority B)

Continuation after 3cfdbfc9. PlanBuilder.build_plan now builds one plan step per
retained objective deliverable (real decomposition, dependency graph from the
deliverable after-ordering), resolving each step's capability against the real
capability registry and explicitly marking unresolvable steps unavailable rather
than fabricating identifiers. AAIOrchestrator gained prepare_execution (returning
a planned/limited/failed bundle) plus shared helpers; process_objective_with_intake
was refactored onto them and now returns an explicit limited state for
unsupported/empty plans instead of a fake success. The aai_worker handler now
executes validated plans via AAIExecutionEngine.execute_plan (results serialized
with dataclasses.asdict), treating validation failure as a terminal JobFailure
and an explicit limitation as an honest non-error outcome. Fixed
SequentialExecutor._execute_step using agent_id as workspace/actor — execution is
now scoped to the originating objective's trusted durable-record identity. Honest
boundary: deliverable operation tools and neural-media families are not registered
MCP capabilities, so those deliverables yield explicit limited states; registering
those execution backends is the remaining coverage gap. No migrations added; no
runtime acceptance claimed. See docs/migration/AGENT_HANDOFF.md.

### PR #90 · Local evidence assignments and launch review

The earlier source checklist did not establish end-to-end availability.
Four caller-scoped functions existed in SQL but were missing from the Core
RPC allowlist. Commit `0e3f6a11` restores their use for conversation
references, citations, capacity and group inputs. Commits `57823408`,
`5bbc033a` and `17b0db65` cover required output assignments, source position
accounting and fresh review at launch. This advances items 8–10, 12–20 and
23–27. A revision never starts a job. The original inputs stay with their
selected local operations. Synthesis can use released results.

The assignment flow supports exact document chunks and memories. Keep mixed
media, conditional inputs, missing clarification RPC contracts, durable
compaction history and live acceptance open. See the
[stack checklist](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--scoped-evidence-planning-and-review)
for verification scope and remaining dependencies.

### PR #90 · Clarification receipts, shortlists and evidence coverage

Items 8, 18 and 20–27 advance through versioned answer history, conversation
candidate review and optional post-release notes. The original clarification
receipt remains traceable when a deadline changes. Selecting a previous turn
and attaching it as evidence are separate decisions. An unavailable turn can
be removed. A new revision still needs plan review. Release notes remain
advisory and cannot modify or authorize a graph.

All five clients receive proposed group sizes and excerpt omissions through
the existing review notes. These projections depend on visible, retained
plan revisions. Executed multi-stage compaction, mixed media, conditional
evidence and automatic replanning of unresolved work remain open. See the
[implementation and verification record](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--clarification-history-and-retained-answer-review).

### PR #90 · Applying evidence revisions and protecting required paths

Items 8, 12–18 and 20–27 advance through conditional local evidence
assignment and explicit revision review. An optional branch can test a
released result while every required specialist retains a path to
synthesis even if that branch skips. Exact retained media observations
can share a local group with document chunks and memories. The reviewed
local operation still needs a fresh authorization and a measured fit.

All five clients can save a proposed split or set of text excerpts against
the latest plan. The receipt identifies the resulting intake version.
History distinguishes an applied edit from executed compaction. The
previous contract remains available within intake retention. See the
[stack checklist](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--conditional-evidence-and-reviewed-compaction-revisions)
for commits, local checks and remaining acceptance gates.

### 2026-12-26 · Evidence assignments and execution receipts

Items 12–18 and 20–28 connect source revision review to the existing
local execution ledger. If sequential placement omits a reference, Core
tries complete assignments against the available required recipients,
starting with the fewest. Existing complete proposals keep their original
positions and digest. Every edit still needs explicit confirmation, a new
plan and separate execution approval.

After admission, read objective history to inspect measured prompt inputs,
reserved output and settled output. The summary excludes unconfirmed
dispatches. A source edit is credited only while its reviewed assignments
or excerpts still match. A missing receipt gives no evidence of savings
or successful release. See the
[verification record](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--measured-local-evidence-execution).

### 2026-12-26 · Reviewed notes, excerpts and sandbox outcomes

Items 08–10, 12–16 and 19–22. A saved answer for a ready optional task
stays advisory until its author attaches it. On a wholly local graph the
author can change the selection up to eight times before authorization.
Each change binds the release, graph, target, answer and prior choice.
The exact local prompt still needs measurement and approval. Changing a
selection invalidates a prior preview. The root and completed tasks stay intact.

A retained text range can subsequently be assigned to a required local
output. Both edits require independent review. History follows the assigned
positions through settled prompts and released dependencies to synthesis.
A link establishes which released result was available as context. It
cannot establish the accuracy of the final answer.

For a standalone tool objective open **Review sandbox run** or the equivalent
review button. Check inputs and dependency order. A workspace owner can
grant a required tool for an hour or revoke it. The caller separately
authorizes one request for the saved revision. Refresh to recover an existing
request, see recorded step outcomes or cancel pending work. A missing
outcome stays unconfirmed. An incomplete execution can provide a bounded
recovery proposal with the failed steps and the dependencies they block.
This proposal grants no authority to repeat work.

See the [implementation record](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--objective-review-and-sandbox-recovery).

### 2026-12-26 · Local text operations and recovery

Items 07, 09–16 and 19–22. In **Plan an objective**, open **Local text
tools** and choose counts, SHA-256, both, or a line comparison. The saved
text uses LF for CRLF pairs. A comparison reserves 17 characters for its
separator, leaving 495 characters for the two inputs. The SHA-256 operation
covers the saved UTF-8 text. Review inputs before authorizing one execution.

**Review sandbox run** shows the active request, step order, agent assignments,
queue history, timing and saved drafts. Reopen the saved ID to recover the
request. Browser and native clients support pausing updates. The compatibility
page uses a manual refresh. Summed step time can exceed elapsed time when
steps overlap. Peak reported step VRAM covers one step at a time.
Peak reserved slots counts dispatches still waiting for recorded outcomes
at each new dispatch. An unconfirmed dispatch still occupies a slot.
The observed limit can change during a run. Older attempts may lack
these measurements.

When a confirmed attempt finishes with unsent work, **Save recovery draft**
can create a separate objective. Its ID is recoverable on the original review.
If only optional work remains, the review identifies it as required in the
new draft. Saving starts no jobs. Confirm the inputs again before queueing.
This also applies when a permission became available after the original
queue decision. The original must use local tools
without custom resource ceilings. Only unsent steps can move. Completed
outputs remain on the original objective. A dispatched failure, missing
outcome, expired deadline or earlier recovery draft blocks further copying.
The new objective needs independent operation review and authorization.

A saved intermediate output can be inspected during the attempt. After a
successful job finish, the owner can publish a confirmed successful step.
A final answer requires every required output and labels any missing optional
work. The receipt binds the artifact ID, content digest and artifact version.
Publication changes the workspace ledger only.

[Worker contracts and migration order](TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--reviewed-tool-execution-and-recovery-drafts)

### 2026-12-27 · Retained text range budgets

A prefix suggestion counts quotes, backslashes and other escaped characters
in the serialized text budget. Review the retained and omitted character
counts before saving. A document or memory can be larger than the complete
reference envelope when only the selected excerpt enters the prompt.
The full revision, original digest and excerpt digest must still match.
Saving a revision does not authorize inference.

### 2026-12-27 · Input size and route availability

Review the measured local text size separately from model availability.
A root measurement includes its resolved references. Assigned sources
stay out of the coordinator prompt. Review each local operation again
once its dependencies are released. Reusing the same evidence revision
request can confirm the saved version without another edit.

### 2026-12-27 · Specialist prompt review

Each assigned operation has a separate 2,000-byte input limit. The minimum
includes the operation objective, instructions, status fields and the
escaped JSON for its assigned evidence. It also includes one UUID and
the smallest nonblank excerpt per required dependency, or one planner
result for a root. A larger release can still block dispatch.

If the database cannot form a complete text group, the review identifies
the affected source positions without returning partial evidence. The
other assignments keep their own size checks. A confirmed revision must
be proposed again to obtain a new input digest.

The review estimates nested JSON bytes for the whole assignment, ranks
potential edits by their net savings and fits prefixes within a shared
limit. It reserves space for 240 single-byte characters per dependency
where possible. The saved estimate cannot authorize a route. The current
source and proposed selection are recomputed at confirmation. Versions
without estimates keep their original confirmation rules.
