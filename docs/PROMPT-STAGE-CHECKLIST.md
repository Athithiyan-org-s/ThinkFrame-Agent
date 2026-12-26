# Prompt Stage Checklist

This is the source-of-truth checklist for the sequential implementation prompts in docs/prompts/. Update this file whenever a stage changes status or a new stage prompt is issued. Do not mark a stage complete merely because code exists: use CI, tests, target-environment verification, and the phase acceptance criteria.

**Binding scope:** [TECH_STACK_FINAL.md](architecture/TECH_STACK_FINAL.md), [ADR-008](architecture/adr/ADR-008-mandatory-polyglot-stack.md), and [roadmap](ROADMAP.md) govern all phases. Gemini-only BYOK supersedes multi-provider and 200+ requirements for Phase 06. Historical evidence and statuses below are preserved.

**Continuation after 967fa29** — The [source checklist](migration/INTEGRATION_IMPLEMENTATION.md#continuation-from-967fa29) records implementation by commit. The [next increments](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-03703f7) cover consented recovery, workflows, native routing, isolated previews and approved delivery. See [adaptive runtime, policy and compute changes](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-d92c96a). Phase acceptance is unchanged.

**Integration draft:** [PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90) delivers consolidated implementation with the owner's implementation-only process. Track current source coverage and open requirements in the [roadmap](ROADMAP.md) and [integration record](migration/INTEGRATION_IMPLEMENTATION.md). Earlier evidence below applies to its original revision. Hosted Auth, production activation, payments and paid AI require separate authorization.

| Stage | Prompt / workstream                       | Status       | Exit condition / note                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| ----- | ----------------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 00    | Repository audit and product discovery    | [x] Complete | Audit, requirements, backlog, and risk records committed                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| 01    | Technology and architecture decisions     | [x] Complete | Owner-approved ADRs recorded on 2026-11-28                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| 02    | Project foundation                        | [x] Complete | Foundation implemented; application CI passed                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 03    | Supabase database foundation and security | [x] Complete | Hosted project ACTIVE_HEALTHY/Postgres 17.12; migrations 001–008 applied; six public tables have RLS enabled and forced; grants, policies, Storage and synthetic remote tenant checks verified; hosted types generated. See docs/PHASE03_HOSTED_IMPLEMENTATION.md.                                                                                                                                                                                                                          |
| 04    | Authentication and workspace management   | Implemented  | Identity, sessions, profiles, workspaces, roles, invitations and transactional email transport. Hosted Auth SMTP and controlled inbox acceptance are pending.                                                                                                                                                                                                                                                                                                                               |
| 05    | Application shell and design system       | Implemented  | Responsive ThinkFrame shell, activity, real workspace metrics, navigation, themes and account settings. Integrated acceptance is pending.                                                                                                                                                                                                                                                                                                                                                   |
| 06    | Provider gateway                          | In Progress  | Gemini-only BYOK, Vault, health, streaming, quota and receipts with Go/gRPC. Added file-backed worker and broker secrets and transactional connection binding for dependent requests. Live activation requires independent eligibility, billing and receipt evidence.                                                                                                                                                                                                                       |
| 07    | Model registry and Model Hub              | Implemented  | Python-backed model detail, capabilities, account-scoped favorites and recents.                                                                                                                                                                                                                                                                                                                                                                                                             |
| 08    | AI chat                                   | In Progress  | Gemini and local history, cancellation, reconnectable snapshots, continuations, regeneration, edit-as-new, text attachments, retained history search, pinning, labels, archive and objective intake. Rich attachments and grouped multi-turn threads remain open.                                                                                                                                                                                                                           |
| 09    | Model comparison and AI routing           | In Progress  | Comparison of released answers includes settled token totals, queue-to-answer time and optional local synthesis of authorized excerpts. Capability selection and ingress are bounded. Separate model authorization, concurrent model comparisons and automatic fallback across eligible accounts remain open.                                                                                                                                                                               |
| 10    | Agent runtime                             | In Progress  | Shared intent selection and validated plans, local fenced checkpoints, private versioned objective presets and hosted resume from settled request history. Rich configurable specialist policies and hosted root lifecycle controls remain open.                                                                                                                                                                                                                                            |
| 11    | Tool registry and approvals               | In Progress  | Rust sandbox, document sharing approvals and single-use grants for the local answer agent to measure or hash the original prompt. General external effect approvals and durable agent tool history remain open.                                                                                                                                                                                                                                                                             |
| 12    | Knowledge base and memory                 | In Progress  | CSV, JSON, text and Markdown ingestion, embeddings, pgvector retrieval, memory and durable document and memory references with repeated authorization. Native clients can select saved retrieval and see citations. Personal collections filter text, vector and local agent retrieval. Richer binary parsers remain open.                                                                                                                                                                  |
| 13    | Multi-agent teams                         | In Progress  | Bounded local delegation, dependency waves, synthesis, reassignment, separate worker claims and recovery of committed child replies. Gemini supports bounded child delegation and advances serially with independent consent. Deeper hierarchy and hosted adaptive recovery remain open.                                                                                                                                                                                                    |
| 14    | Workflow automation                       | In Progress  | Conditional workflow editor, scheduled plans, triggers, version history, JSON exchange and explicit handoff from a successful node to a durable local objective. Fully scheduled adaptive nodes and richer graph editing remain open.                                                                                                                                                                                                                                                       |
| 15    | Productivity studios                      | In Progress  | Five local studios, editable text assets, project grouping, private versions, import and export, task reuse and Rust tool grants. Project membership, planning and shared artifact lifecycle remain open.                                                                                                                                                                                                                                                                                   |
| 16    | Creative media                            | In Progress  | Queued Rust header sampling and PCM peak and RMS analysis, browser image resize, video frame capture, local voice playback and PNG export. Private storage includes upload, listing, frame persistence, download and deletion. Large-file processing jobs and supported generative endpoints remain open. The restored source-bound composite video and generated CTC SRT/VTT paths are in 54000/56000, with fixed audio enhancement presets and five-client export; no runtime acceptance. |
| 17    | Local and hybrid AI                       | In Progress  | Isolated llama.cpp, C++, Transformers, PyTorch, training and promotion, CUDA admission and optional shared GPU lock. One-way hosted-to-local synthesis requires explicit consent. Automatic hybrid routing and hardware acceptance remain open.                                                                                                                                                                                                                                             |
| 18    | Integrations and marketplace              | In Progress  | Opt-in GitHub public profile OAuth, leased opt-in synchronization, signed public push hints, Gemini credentials, workspace marketplace for agent presets and workflows, private installation and withdrawal. Broader integration adapters, agent grants and policy-controlled external effects remain open.                                                                                                                                                                                 |
| 19    | Organization, analytics, and billing      | In Progress  | Organization roles, audit and usage exports, retained job performance metrics, daily workspace limits and change history. Optional free reporting subscriptions provide monthly receipt records. Commercial plans, invoicing and broader enterprise administration remain open. Payments and paid inference stay disabled.                                                                                                                                                                  |
| 20    | Desktop and mobile clients                | In Progress  | Tauri approved workspace destinations, SwiftUI and Compose live specialist activity, session, chat, approvals and notifications. Apple and Android support hosted objective intake, review and advancement plus local knowledge selection. Broader parity, platform builds and signing remain open.                                                                                                                                                                                         |
| 21    | Production readiness                      | In Progress  | Docker, Terraform, TLS proxy, bounded production logs, private metrics, file-based secrets, encrypted backup timer and existing recovery tooling. Off-host storage, environment provisioning, operational acceptance and rollout remain pending.                                                                                                                                                                                                                                            |

## Status legend

- [x] Complete: all acceptance criteria are implemented, tested, and verified.
- Implemented means integrated source exists. Accepted or Verified requires evidence.
- [ ] Not started: no implementation work has been accepted for the stage.
- [!] Blocked: a specific external dependency or approval prevents progress; describe the blocker.

## Operating rules

1. Issue and execute one phase prompt at a time.
2. Keep docs/ROADMAP.md, docs/PROGRESS.md, and this checklist consistent.
3. Distinguish CI test databases from the connected hosted Supabase project.
4. Do not require the owner to use a local terminal, CLI, or Docker. Use GitHub Actions and connected remote integrations where available.
5. Never claim hosted deployment, external email delivery, or production readiness without direct verification.
6. Use dependency order for implementation. Track external acceptance independently.

## Historical Phase 04 and 05 evidence

- Phase 04. Hosted migrations 004 and 009–014 applied. Signup/sign-in/callback, verification resend, password recovery/reset, profile/avatar, personal/organization workspaces, settings, memberships, invitation lifecycle, audit history, token digest/rotation, durable expiry, and database resend cooldown are implemented. Hosted RPC privilege/search-path checks, synthetic invitation tests (rolled back), security/health advisors, and hosted RLS checks passed. Application CI passed on code snapshot 6f28473: format, lint, typecheck, 38 unit tests, production build and 5 Playwright browser smoke tests (run 46139799192). Database CI passed on the same snapshot (run 46139799244): migration replay, DB lint, pgTAP, type generation and generated-type/application typecheck. Remaining: deployed HTTPS app and runtime config; hosted Auth Site URL/redirect allow-list/email confirmation/Auth SMTP; separate Resend invitation delivery; live controlled-inbox signup/confirmation/login/recovery and invitation acceptance/rejection/expiry/cooldown/tenant-role journeys. Vercel is deferred by owner; no hosting deployment has been created.
- Phase 05. Shell components and 61 unit tests committed. On remediation commit `5cdbe84`, format/lint/typecheck, 61 unit tests, production build and 6 Playwright smoke tests passed; database CI passed. One duplicate DB run had a port collision. Authenticated browser/responsive verification at six viewports and automated accessibility/contrast checks remain outstanding. Phase 04 remains partially complete. See docs/PHASE05_IMPLEMENTATION.md.

Phase 05 follow-up: CI successfully initialized disposable Supabase and synthetic user, but formatting/parser failed before test execution. The TypeScript axe-test syntax was fixed in `f1f4b0a80bcd405d18732371861d6005e6eb3f91`; final CI evidence is pending.

CI security refinement: local Supabase startup output is suppressed to avoid printing generated service keys, and the ephemeral anon/service keys and generated E2E password are masked in GitHub Actions logs. No secrets are committed.

## Authenticated E2E remediation update

The first full CI browser execution exposed a real public-environment bundling defect: the client helper passed the complete `process.env` object to validation, preventing Next.js from statically replacing `NEXT_PUBLIC_*` variables in the client bundle. The authenticated browser therefore displayed a missing Supabase configuration alert and all login-dependent scenarios failed before authentication. Fixed in `env.ts` by referencing each public variable directly, with a regression unit test. Re-run CI on the fix commit is required before acceptance. Responsive and axe tests did not reach their intended authenticated states in the failed run; no responsive/accessibility pass is claimed.

Latest Application CI was blocked at Supabase CLI installation by a GitHub API rate limit (`setup-cli@v1` resolving `latest`). Both workflows now use `setup-cli@v3` with `v2.stable` to avoid the GitHub release lookup and pin the CLI major; rerun verification is pending.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](migration/CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.

## Strict-free quota lifecycle candidate

Checkpoint 03 passed all four exact-head hosted workflows at `4a3b286f`.
Checkpoint 04 extends the existing PostgreSQL reservation lifecycle and
adds a fail-closed Python policy boundary. See the
[checkpoint 04 report](migration/CHECKPOINT04_EXECUTION_POLICY.md) for implementation and verification status.
No live inference is authorized; durable recovery scheduling and verified
credential provenance remain separate acceptance gates.

## Consolidated Phase 06 implementation

See [Phase 06 crosswalk](PHASE06_CONSOLIDATED_IMPLEMENTATION.md) for the
candidate scope and outstanding live acceptance. Phase 04/05 remaining
acceptance is deferred until after Phase 21 implementation.

[Subsequent source changes](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-94efabb) include adaptive private context, retained thread deletion, scheduled tool lifetime restrictions and native project, attachment, approval and recovery interfaces. Existing release gates are unchanged.

[Scheduled dependencies, role-scoped public metadata, and private speech job sources](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-5bafc69) are recorded separately from external activation.

[Additional source](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-8950ab5) covers pre-start recovery, scoped planning, pro forma estimates, native Knowledge and studios, and Terraform deployment inputs. Payments and rollout remain inactive.

[PR 90 source through 7869c1e](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-299e136) includes scheduled joins, role admission, routing and context updates, project administration and proposal controls. Acceptance remains separate.

[PR 90 source through e3f6cae](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-1bf0620) covers local structural delegation, optional OCR, graphic and instrumental composition, native template installation and schedule controls.

[PR 90 source through d9ee066](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-36d7cf5) includes production infrastructure definitions, encrypted transcript files and one-use research citations. No hosted activation.

### PR 90 implementation continuation after cf10913

[Source evidence](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-cf10913) extends Phases 06 and 08–13 with released metrics, scoped context, objective intake, specialist budgeting and OCR. Phases 15–16 and 18–21 add a bounded MP3 path, researcher attribution, optional infrastructure and native governance. Acceptance and production activation remain separate.

Phases 12, 14, 16, 20 and 21 have additional [source evidence and rollout dependencies](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-35abaa8) for isolated recognition, workflow recovery, native controls and encrypted media archives. Acceptance status is unchanged.

The [2026-12-14 continuation](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-9b7b6d4) records model ranking, specialist intake, recovery, Python workflow controls, mobile frame capture, capacity views and timer metrics. Phase and acceptance gates remain unchanged.

See [private source protection and project integration](migration/INTEGRATION_IMPLEMENTATION.md#continuation-after-e13836a) for the latest Phase 06, 08, 10–12, 15–16, 18 and 20–21 additions. No automated checks or external providers were activated.

The [current checkpoint](migration/INTEGRATION_IMPLEMENTATION.md#resume-checkpoint--2026-12-14) includes the private retrieval migration and delivery controls. All source increments remain separate from external acceptance.

### Route and private media implementation

Phases 06, 08–10, 13, 16, 17 and 19–21 remain in progress. [Source increments and pending work](migration/INTEGRATION_IMPLEMENTATION.md#route-and-media-checkpoint) include the route chooser, retained source transfers, local compute admission, private neural jobs, native media and optional infrastructure. No new verification or release status.

### Shared route source

- [x] Retained transfer allocations, template lifecycle, internal subscription records and mixed ingestion on API and clients.
- [ ] Remaining phase work and [first replay prerequisite](migration/INTEGRATION_IMPLEMENTATION.md#shared-route-checkpoint). No acceptance or activation recorded.

### Private vision and route cancellation

Phases 13, 16, 17 and 20–21 add source-bound vision, cancellation controls and GPU placement. See the [checkpoint](migration/INTEGRATION_IMPLEMENTATION.md#private-vision-checkpoint). No acceptance changes.

### Reviewed workflow release and compute history

Phases 13–14 and 19–21, AAI-04/06–09 and sprints 2, 4–8 include occurrence-level review, delayed release and retained slot reports. See [source and outstanding work](migration/INTEGRATION_IMPLEMENTATION.md#workflow-and-capacity-checkpoint). No new acceptance evidence.

### Native desktop workspace

Phase 20, AAI-08/09 and S7 now include independent Tauri session management, route consent and activity controls. The remote workspace retains its isolated webview. See [implementation and remaining parity](migration/INTEGRATION_IMPLEMENTATION.md#desktop-bridge-checkpoint). No platform acceptance recorded.

### Reviewed conversation transfers

Phases 06, 08, 09 and 20, AAI-02/06/08 and S2/S5/S7 include reviewed follow-ups in five clients. The existing queue, consent and receipt gates still apply. [Source and remaining work](migration/INTEGRATION_IMPLEMENTATION.md#reviewed-conversation-checkpoint). Runtime acceptance pending.

### Loaded context and released evidence

Phases 06, 09, 13, 17 and 20, AAI-03/04/05/06/07/08 and S2/S5/S6/S7 now include context-bound local selection, reviewed inventory changes and local synthesis of retained sibling outputs. [Commit evidence and open work](migration/INTEGRATION_IMPLEMENTATION.md#model-lifecycle-and-synthesis-checkpoint). No runtime acceptance recorded.

### Private media operations

Phases 12, 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 include scoped offline processing, source receipts and retained visual answer search in five clients. [Source records and open work](migration/INTEGRATION_IMPLEMENTATION.md#private-processing-checkpoint). No runtime acceptance recorded.

## Registered loaded-context binding · 2026-12-14

Registered local routes now publish advertised, configured, loaded and effective runtime context and slot counts through the existing listener registry. Reviewed route decisions bind the complete profile; the first registered claim records objective, route revision, artifact/device/inventory identity, worker/fence and generation ceiling in the existing local run. Replacement fences must retain that profile; specialists independently check their runtime. All five route clients display context state and conservative input/output allowance, distinct from exact template token counts at dispatch. Migration 20261214055000 is source-only. The existing 4096 platform ceiling remains; missing observations block execution.

Source commits `70f394e65e859d59349e7ad1b50cdfd28a8c04db` and `419816f078cddd2efcd8638647b165eef3cbadac`. AAI-03, AAI-04, AAI-05, AAI-07, AAI-08, AAI-09; S2, S5, S6, S7. No validation, CI inspection, hosted migration, activation or deployment. Historical registered jobs without a complete profile cannot be silently rebound; drain or obtain a fresh reviewed route. The original live head did not contain migration 54000 or the documented composite-media implementation; those missing components are unfinished. Next restore the missing media source and continue mixed local/Gemini graph placement.

## Private media restoration and timed captions · 2026-12-14

Source commits `6f26e1b3fd13d24f61368e4868a1fc3295f06b19` and `d18e09275fa6303865586cc6bf1e28f1e622662b` supersede the earlier missing-media checkpoint. The existing 54000 migration name is now present on the remote integration branch; 56000 extends its source-bound ledger with SRT/VTT artifacts. Approved workspace-bound BLIP plus CPU speech routes combine bounded sampled-frame evidence, local transcription and optional private subtitle sidecars. Independent source versions and digests fence publication. Supported private media now includes FLAC, Ogg, M4A and Matroska, in addition to the earlier formats. Fixed offline audio presets add denoise, speech filtering, leading-silence removal and a three-second clip. The existing imageio-ffmpeg 0.6.0 pin is retained for the neural image and added to speech inference; no unapproved models were downloaded. Caption-only routes use a registered CPU recognizer's emitted CTC word offsets and actual convolutional stride, group bounded monotonic cues, and fail closed when offsets are unavailable. These are decoded-audio-relative timings, not verified dialogue or a guarantee of alignment to every container's video timeline. The five clients can select caption sidecars and preview/export receipt-verified SRT/VTT artifacts; source and output remain private with the existing expiry and erasure controls. Phases 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 remain In Progress. No runtime validation, tests, CI inspection, hosted migration, deployment or activation performed. Next: automatic reviewed mixed-model graph scheduling; full timeline/long-file media processing and hardware/runtime acceptance remain open.

## Reviewed mixed-model objective graph · 2026-12-14

Source commit `0ce19ac7ccac26993da8a8f160b45282b7a9b45f` and prepared migration `20261214057000_reviewed_route_graph.sql` extend the existing route roots and legs. A reviewed local planner run produces a strictly validated JSON plan of one to three independent text specialists and one local final synthesis. The exact retained planner-release digest binds the plan. Each branch uses the existing credential, model, context, quota, output, shared-budget, lease and consent checks; the graph grants no authority, reserves nothing when read/bound, cannot add unreviewed branches, and never sends unrelated plan text to Gemini. Atomic per-node admission allows each node once and requires current released dependencies; local fan-in waits for all branch releases and retains transitive source authorization. Next.js, Python web, Tauri, SwiftUI and Compose can draft/review/bind the plan, refresh its durable node state and preview/approve a ready node. Local-only plans reject Gemini assignments. Failure/expiry/erasure leaves the affected graph unavailable or blocked; no automatic uncertain replay or automatic provider transfer. The current graph shape is deliberately bounded fan-out/fan-in, not arbitrary mixed DAGs, automatic dispatch without approval, general tool/media-node graphs or adaptive replanning of failed branches. AAI-03/04/05/07/08/09 and Phases 10/13/17/20 remain in progress. Runtime, model output compatibility, migration replay and client acceptance remain unverified under implementation-only scope.

### Provider readiness, measured hardware and temporal evidence (2026-12-14)

Implementation-only source increments: `6a9f72c01067cd7b6eb9f17bae3978e41f8a7aef` adds forward migration `20261214058000_provider_readiness_metrics.sql` and extends Gemini worker/pressure observations and the private operations dashboard with current credential and worker binding, independent account/free-model/billing/health evidence, and provider/model/user/workspace request and token window headroom. Absent, stale or incomplete evidence is unavailable; metrics do not authorize or dispatch inference. `18df720869accdfab83825b10b942e51bcf409b2` adds the optional authenticated loopback host exporter (8067) for measured CPU activity, memory and visible NVIDIA device utilization/VRAM, with no tenant or device UUID labels. The systemd service requires operator-configured credentials, host driver access and explicit activation; select `hardware` in the operations dashboard worker list. Measured values are distinct from allocation reservations.

`473212705b4ebd15a573fbdf716b774a1cfb22dd` adds decoder-observed frame presentation timestamps and bounded ordered visual samples, optional real tokenizer language metadata, and audio PTS association only when the resampled PCM clock and contiguous decoded sample count are verified. Subtitle sidecar alignment remains explicitly unverified; repeated sampled answers are not continuous scene recognition. Existing source, output, speech deployment and processor digests, 4 MiB input/20-second audio limits, private receipts and cancellation boundaries remain. Re-registration of the changed approved codec artifact is required for activation; no model or service was activated. Caption revision editing, broader mixed graph scheduling/recovery, complete compute/governance accounting and other outstanding phase source work remain open. No validation, migration replay, CI inspection, deployment or hosted calls were performed.

## Exact loaded-tokenizer route preview · 2026-12-14

Registered local route previews now obtain exact non-generative chat-template token counts from the loaded llama.cpp or Transformers listener. The exact route and full context profile are rechecked around tokenization; unavailable counts block eligibility instead of falling back to a byte estimate. This improves route selection but does not replace exact dispatch-time accounting for later planner, knowledge, tool and specialist prompts. Phase 17 and AAI-03/04/07 remain In Progress.


## Durable Gemini count evidence and coordinator local settlement · 2026-12-14

Source commits include `f6f240255f7ab8d69f0d163cfb3d912a0b3c7bf4`, `efe7fb0ffd7249adfc5e8386a80361aa1cfc194a`, `36959392e54ce293352375ba03e55f3c9ca2656c`, `8603cc11816545863bbac84ec01e3ebb55737ac4`, `1f48351de323fcd4f9f24dc88175ab271da0b103`, `a2caec4e10d11a3b57c2d4d0316c9a9488f979f3`, `77836d66e0dca57dae80f94db098161d9c242d54`, `f4f0485b891e03ec30badddebc3d201d6a23d714`, `eb213d5c3a86105d05b4d9d3af6dd076688cf233`, `c8ebf32084ff235de4648b5b75d890a5b27a0477` and `41ce0a9cd98ad62ddfc9e7d89dd1566ca216f8eb`. Forward migration `20261214062000_gemini_token_count_evidence.sql` adds immutable count-preflight evidence directly to the existing `public.ai_free_quota_reservations` rows; it does not create a second provider ledger. The service-only RPC binds evidence to the claimed quota reservation, durable worker/fence, actor, workspace, root, node, model, credential revision, model evidence revision and route digest. It stores request digest, count-response digest, method, timestamp, modality, coverage and exact count or an explicit unavailable status. Count evidence is persisted before the durable effect barrier and cannot authorize inference or settle a provider charge. The existing quota lifecycle continues to hold the provider request, actual usage and independent cost reconciliation. A forward wrapper records whether exact preflight input count matches provider-reported actual input usage; mismatches are explicitly surfaced while conservative settlement rules remain in force. The live Gemini worker now requires the evidence callback and moves the effect barrier after count preflight, preventing a count-only request from being recorded as inference dispatch.

The supported exact count remains the current text-only `prepare_text` GenerateContent request. Unsupported/failed count operations persist `unavailable` evidence and retain the model-derived conservative upper bound. Image, audio, video and arbitrary function-declaration payloads are not claimed to be exactly counted by this adapter. Provider-reported usage, count evidence and independently verified zero-cost evidence remain separate. No paid fallback or alternate provider was added.

The registered-local coordinator now invokes the existing SQL `dispatch_local_prompt_tokens`, `settle_local_prompt_tokens` and `mark_local_prompt_uncertain` lifecycle for non-distributed local model calls. Distributed specialist nodes continue using the same reservation and specialist preflight/dispatch/settlement row, avoiding double reservation. Coordinator recovery reads the existing `read_local_prompt_budget` projection before execution and reconciles again after completion, so retained reservations are not double-counted on resume and uncertain dispatched work remains charged. Local root totals are checked against actual successful usage without refunding unresolved reservations. Tool-only nodes remain outside model-token accounting.

Prepared migration only; no database replay or hosted migration was applied. No tests, builds, formatting, lint, type checks, browser checks, manual CI inspection, deployment or activation were performed. Runtime acceptance, provider API behavior, and external zero-cost evidence remain unverified. The reviewed objective graph is still bounded fan-out/fan-in, not arbitrary adaptive mixed DAG scheduling. Next source work is dependency-ready adaptive graph scheduling/recovery and the remaining Phase 16 media lifecycle, accelerator accounting, enterprise, connector/marketplace, native parity and infrastructure gaps. Phases 04–21, AAI-01–09 and the technology checklist remain in progress where source requirements are still open.


## Reviewed mixed-graph dependency scheduling · 2026-12-14

Prepared forward migration `20261214063000_adaptive_route_dependencies.sql` extends the existing `private.reviewable_graph` validator and `public.review_route_graph` projection without adding another queue or ledger. Reviewed graph plans can now express up to three bounded local/Gemini model nodes in topological order, with each non-final node having either no predecessor or one previously declared predecessor; the existing final local synthesis remains the bounded fan-in over all released nodes. A dependent node is not marked ready until its predecessor has a released, authorized source receipt. The returned node projection identifies the dependency and source job. Existing per-node consent, payload digest, model/route eligibility, quota, root-budget, worker lease and dispatch gates remain in the original route submission path. Parallel independent nodes remain possible under the existing single-flight/route capacity controls. The graph is still deliberately bounded: it does not yet support arbitrary multi-parent intermediate joins, conditional nodes, general Rust tool/knowledge/media nodes, automatic permission expansion or full adaptive reassignment after uncertain effects. Migration is prepared only; runtime acceptance and migration replay remain pending.


Graph refinement: migration `20261214063000_adaptive_route_dependencies.sql` now validates a topologically ordered bounded DAG in which each non-final node is independent or depends on one earlier node, and final synthesis depends on the graph's terminal nodes. This permits mixed sequential chains and independent branches while preserving exact released-source receipts. `route_siblings` resolves the actual terminal dependencies for fan-in rather than assuming all terminals share one parent. Intermediate multi-parent joins, conditional/tool/knowledge/media nodes and automatic uncertain-effect reassignment remain unsupported and must stay blocked rather than being silently dropped.

## Source continuation · adaptive graph and client operation review · 2026-12-15

Source updates extend the reviewed graph through the preserved bounded multi-parent DAG, conditional evaluation, partial synthesis, pure tool/knowledge operations, registered media operations and dispatch-time uncertain-ancestor guards. The existing route roots/legs/decisions, durable workflow queue, knowledge store and neural-media queue remain authoritative.

All five client surfaces now provide exact registered media deployment/source/caption selection and explicit approval: Next.js, Python-rendered web, Tauri, SwiftUI and Jetpack Compose. The Python-rendered graph projection displays up to fifteen nodes. Rust tool availability is separated from knowledge/media workflow availability; a disabled pure-tool runtime still blocks tool dispatch.

This does not mark Phases 13, 16, 17 or 20 complete. Automatic graph advancement after each release, immutable plan revisions, broader adaptive reassignment, branch cancellation, unified resource accounting, long-form media/caption editing, enterprise, marketplace, connector and infrastructure requirements remain open. Runtime acceptance and external activation are separate statuses. No tests, builds, formatting, lint, type checks, browser/database validation, migration replay or manual CI inspection were performed.

## Graph cancellation continuation · 2026-12-15

The backend now supports exact graph-node cancellation and specialist-branch cancellation using the existing durable-job lifecycle. Branch descendants are cancelled in reverse topological order; final synthesis is preserved for eligible partial evidence unless explicitly selected. All five application surfaces expose confirmation and cancellation receipts. In-flight work remains subject to worker fencing and uncertain-effect reconciliation.

This does not complete Phase 13 or AAI-07. Full adaptive plan revision, automatic dispatch of already-authorized nodes, replacement-worker reconciliation and cross-engine settlement remain open. No runtime acceptance was performed.


## Media capability discovery gate correction · 2026-12-15

The Python route capability projection now keeps registered neural-media discovery independent of workflow and Rust tool feature flags while retaining the media-storage, registered deployment, workspace role and resource gates. Procedural rendering remains gated by the workflow and Rust tool runtimes. This is a source-only Phase 16 / AAI-08 correction; it does not complete media processing, long-form chunking, caption revisions, graph scheduling or native acceptance. Phase 16, AAI-08 and S5-07 remain In Progress. No tests, builds, validation, CI inspection, migration replay, hosted changes or activation were performed.


## Retained graph authorization clients · 2026-12-15

Source implementation continues from confirmed PR #90 head `611196c0732a79f7cd5a8dbc2c1abf015b3cd4e4`; that commit's Next.js controls, exact manual decision binding and Redis worker wakeup are preserved. Python compatibility forms, the Rust-owned Tauri API bridge, SwiftUI and Jetpack Compose now expose explicit per-node fixed-input pure-tool/knowledge authorization and revocation. Requests retain caller, workspace, root, node, exact graph digest and explicit consent. The API checks node-specific RPC receipts and returns a freshly read graph. Clients display server authorization/execution states and reject stale workspace/session responses. Manual tool/media approval keeps the original reviewed payload and operation decision.

Applicable scope: AAI-06/08/09, Phases 11/13/20; S5-02/S5-05 and S7-01/S7-02/S7-03/S7-04. Next.js remains the only product web frontend; Python-rendered forms remain an explicitly selected compatibility surface. The existing SQL authorization functions and durable controller are reused. No migration is added by this client unit.

Source behavior and remaining boundaries are recorded in [graph continuation](migration/GRAPH_OPERATION_CONTINUATION.md). Automatic operation-specific media/local/Gemini advancement, cancellation of unadmitted authorized descendants, fair bounded controller scans, immutable adaptive revisions, resource accounting and broader phase/stack work remain incomplete. No phase or sprint is marked complete. Runtime acceptance, external activation and production deployment remain separate pending activities. No tests, validation builds, lint, formatting checks, type checks, browser/database validation, migration replay or manual CI inspection/triggering were performed.


## Atomic graph cancellation and fair continuation · 2026-12-15

Source checkpoint: retained-client controls confirmed at `158cd67c422783c53103439e66d70afa788f45fc` (same tree as local `92557caaf77dfd0c3390e2decdfadd7b9fcfc22b`). Prepared `20261215000500_graph_control_lifecycle.sql` adds atomic cancellation of admitted and unadmitted nodes, append-only cancellation identity, cancellation-aware grants/dispatch, fair bounded controller polling, actual workflow resource blockers and private budget projection. All retained clients expose unadmitted cancellation; revocation is operation-neutral. The existing queue, workers and authorization RPCs remain authoritative.

See [the current implementation checkpoint](migration/INTEGRATION_IMPLEMENTATION.md) for exact files, boundaries and delivery details. Source implementation of this unit is complete; runtime acceptance remains pending. No tests, builds, lint, type/format checks, browser/database validation, migration replay or manual CI operations were run. Broader phases, AAI requirements and technology sprints remain incomplete. Continue with typed media/model grants and existing-worker automatic advancement; no historical SQL or staging identity was rewritten.

## Exact grants, adaptive revisions and resources · 2026-12-15

The current source continuation adds independently bound media/local/Gemini grants, existing-worker automatic advancement, immutable caption edits, bounded adaptive revision proposals/acceptance, and root resource reporting/configuration. It preserves the existing controller, queues, receipts, strict-free Gemini policy, independent context-transfer consent and owner-approved Next.js frontend. A grant receipt is distinct from job admission. Changed payloads require renewed exact approval; uncertain hosted effects are not replayed.

The preceding cancellation/fairness unit is confirmed remotely at `05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da`, equivalent to preserved local checkpoint `1f1047a6658bf8789cfc0b8c91ecd4b017503b88`. Prepared migrations15000600–15001200 extend existing contracts without changing original SQL. This checkpoint supersedes earlier statements that operation-specific grants, caption edit history and bounded graph revisions have no implementation.

No entire phase, AAI follow-up or technology sprint is marked complete. Runtime acceptance, external activation, platform builds and production deployment remain pending. No tests, verification builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.

See [the exact operation and resource contracts](migration/GRAPH_AUTHORIZATION_AND_RESOURCES.md) for implemented behavior, units, bounds and remaining source work. Continue with bounded long-form media, caption alignment/regeneration, remaining model/GPU lifecycle, integrations/marketplace/enterprise gaps and native/operational parity.

## Workspace entitlement continuation · 2026-12-15

Source extends the existing billing-event and execution-day ledgers with immutable owner-defined workspace entitlements, subscription/renewal/suspension/cancellation/restoration, feature and resource restrictions, member/seat admission and retained conservative usage. The existing billing and invoice behavior remains separate; no commercial prices, payments or execution grants are created. All five retained applications use explicit exact-command review and server-confirmed policy results.

Prepared migration15001300 follows the confirmed graph/resource delivery at `ef20a49874462a698de60db6cbbe88196ea58b28` (equivalent local `b83fa4071237b3230561247ee1a46d35da5a34de`). Runtime acceptance, policy activation and deployment remain pending. This unit does not mark Phase19, AAI09 or the complete technology stack finished. Long-form media014 and private graph observability015 continue separately; all earlier SQL remains unchanged.

Detailed source contract and remaining scope: [workspace entitlements](migration/WORKSPACE_ENTITLEMENTS.md). No prohibited validation or production operation was performed.


## Bounded PCM caption continuation · 2026-12-15

Prepared migration15001400 integrates independently reviewed 20–120 second WAV/AIFF captions with the existing graph/controller/neural worker. Immutable sample ranges, at most six chunks, two attempts per range, private digest-verified checkpoints, CTC source offsets, all-range bounded aggregation and conservative interrupted processing/storage accounting are implemented. All five retained application surfaces expose server-confirmed progress and private partial export; short-operation grants do not authorize this larger work.

See [the precise long-form source contract](migration/LONGFORM_MEDIA_CONTINUATION.md) for byte/time/resource limits and remaining audio/video scope. No entire phase, AAI requirement or technology sprint is marked complete. Runtime acceptance, external activation and deployment remain pending. No prohibited validation or CI operation was performed. Private aggregate graph monitoring continues as015, followed by marketplace governance and speech process containment.


## Private graph execution observations · 2026-12-15

Prepared migration15001500 and the existing workflow exporter/private operator dashboard now expose bounded aggregate graph states, dependency/resource/approval waits, unsettled reservations, pending adaptive proposals and partial/expired outcomes. PostgreSQL removes all actor/workspace/root/node/model identifiers and private content before returning the observation. The Python projection reuses the application execution-state rules, including not-dispatched operations. Missing, malformed or incomplete samples do not clear outstanding alerts.

The source contract is [private graph observations](operations/GRAPH_OBSERVABILITY.md). This unit does not introduce another scheduler, user tool, consent boundary, external notification or infrastructure activation. Source implemented for this observation path; runtime acceptance, migration application and deployment remain pending. No tests, builds, lint/format/type checks, browser/database validation, migration replay or manual CI activity was performed. Broader phase/AAI/stack work continues.


## CPU speech cancellation and containment · 2026-12-15

The existing CPU recognizer now uses bounded isolated request processes, approved-artifact identity rechecks, process-group cancellation, parent-death protection and confirmed child reaping before forwarding a complete result. The existing440-second caption CPU envelope is preserved across generator/recognizer/codec processes. Ambiguous spawn/release suppresses readiness and retains uncertain reservations. See [the lifecycle contract](operations/SPEECH_PROCESS_LIFECYCLE.md). No new queue or migration; no model/service activation or prohibited validation. Source implemented for CPU containment; runtime acceptance and deployment remain pending. Broader phase/AAI/technology source continues.


## Exact marketplace review and private governance · 2026-12-15

Prepared migration15001600 extends existing versioned library definitions, managed copies and template events with exact installation/update review, dependency/permission manifests, immutable command receipts, author publication/private sharing, expiring membership-bound group audiences and administrator restriction/restoration. All retained clients use explicit server-confirmed commands; inert library navigation no longer requires a running AI worker. No credentials, private runtime bindings or execution grants are inherited.

See [the source contract](migration/MARKETPLACE_GOVERNANCE.md) for supported definitions and ownership boundaries. Source implemented for this marketplace continuation; runtime acceptance, external activation and deployment remain pending. Phase18/20, AAI and technology-stack requirements are not marked universally complete. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Bounded video interval source continuation · 2026-12-15

Prepared017 extends the existing exact neural graph/worker/chunk ledger with a fixed0–120-second source-PTS window, six immutable intervals, sampled frames and measured PCM/CTC clocks. Independent model/source/resource authorization, operation-specific worker readiness, one admitted invocation per interval, conservative delegated-process reservations and exact private checkpoint exports are implemented across all retained clients. Partial checkpoints never establish parent success or continuous video comprehension. Image source lists and explicit Docker context exclusions now admit the required existing and new modules.

See [VIDEO_INTERVAL_CONTINUATION.md](migration/VIDEO_INTERVAL_CONTINUATION.md) for bounds, affected source and remaining requirements.018 policy-aware discovery and019 connector lifecycle continue separately. Runtime acceptance, external activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed; no full phase, AAI item or stack is marked complete.


## Workspace-aware capability discovery · 2026-12-15

Prepared018 preserves physical listener/context/occupancy facts while adding current workspace subscription, role and CPU/GPU feature restrictions. Local/model/media previews fail closed on missing policy facts, avoid tokenizer work for blocked routes, and show policy blocks separately from absent/busy processors. Adaptive alternatives and017 video-operation readiness use the same current policy projection; no discovery result grants execution or releases reservations.

The exact source contract and paths are in [CAPABILITY_POLICY_VISIBILITY.md](migration/CAPABILITY_POLICY_VISIBILITY.md). This bounded source unit is implemented; broader Phase04–21, AAI01–09 and technology requirements remain open. Runtime acceptance, migration application, external activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Concrete connector lifecycle integration · 2026-12-15

Prepared019 adds an authenticated five-connector registry, independent credential revision and exact same-account GitHub rotation, fenced synchronization outcomes, retained health provenance and activity, and native/Next/Python controls. Fixed-origin OAuth handoffs require the reviewed actor/workspace/revisions plus browser confirmation. Read/revocation survives disabled activation flags; new provider work does not. Caller-owned Gemini keys, model-list verification, strict-free evidence, transfer consent and inference admission remain separate.

See [CONNECTOR_LIFECYCLE.md](migration/CONNECTOR_LIFECYCLE.md) for concrete capabilities, source paths, retained application behavior and remaining scope. Runtime acceptance, configured external dependencies/activation and production deployment remain pending. This does not complete all Phase18/20 or AAI09 requirements. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Retained unsettled graph coverage · 2026-12-15

Prepared020 extends the existing private workflow observer with older retained bound graphs that still hold jobs, reservations or media uncertainty. Complete candidate/cohort counts and bounded oldest-unsettled-first detail remain separate. Missing or incomplete projections never establish release or clear prior alerts; no prompts or tenant identifiers leave PostgreSQL. See [GRAPH_OBSERVABILITY.md](operations/GRAPH_OBSERVABILITY.md) for the exact coverage and privacy contract.

This bounded source unit is implemented.021 caption regeneration and022 managed training/compute admission continue separately; broader phase/AAI/technology requirements remain incomplete. Runtime acceptance, external dependencies/activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Immutable regenerated caption tracks · 2026-12-15

Prepared021 adopts independently completed, exactly source-bound caption receipts through explicit current-head/request/digest review. Immutable generated provenance, actual CTC times, subsequent timing-bound text edits, historical adoption receipts, deletion-aware history and verified private exports are integrated across the retained applications. Copied caption bytes use the existing root media storage ceiling and resource reports. Details: [CAPTION_REGENERATION.md](migration/CAPTION_REGENERATION.md).

This bounded source unit is implemented; broader phase/AAI/technology scope remains open.022 training,023 internal billing and Tauri DOI intake continue independently. Runtime acceptance, external dependency availability, activation and deployment remain separate. No tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Tauri DOI research parity · 2026-12-15

The native desktop Studio now reviews one exact DOI/local research request, submits it through the existing Rust-owned fixed session bridge, and presents confirmed citation evidence, partial-output status, local draft/export and retained connector activity. It reuses the authoritative Python context-chat, consent, workspace and resource contracts. This closes the concrete native DOI gap from019. Details: [DESKTOP_RESEARCH_INTAKE.md](migration/DESKTOP_RESEARCH_INTAKE.md).

No new migration or execution authority is introduced.022 managed training and023 invoice lifecycle source continue. Runtime acceptance, configured dependencies, external activation and deployment remain pending; no tests/builds/lint/format/type/browser/database validation, migration replay or manual CI operations were performed.


## Managed training and exact compute lifecycle · 2026-12-15

Prepared022 connects the existing offline PyTorch/Transformers trainer to the existing durable job and compute ledgers. Operator-pinned actor/workspace/model/data/runtime/device profiles require independent exact per-job review and consent. A durable preparation precedes the dispatch barrier; uncertain execution or missing storage retains its device hold and cannot be replayed. Bounded checkpoints, exact optimizer resume, process-reaping receipts, cancellation, retention/erasure and all retained application controls are integrated. Existing reviewed promotion, rollback and retirement remain separate operator actions.

Details and source paths: [MANAGED_TRAINING.md](migration/MANAGED_TRAINING.md). This bounded source unit is implemented; broad phase/AAI/technology source remains under reconciliation.023 invoice adjustments/audit and024 knowledge continuation are independent next units. Runtime acceptance, configured external dependencies, activation and deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay, manual CI, paid execution, hosted migrations or deployment occurred.


## Immutable internal invoice adjustments and audit · 2026-12-15

Prepared023 extends existing invoice/subscription/statement/quote records and the shared013 billing revision with append-only draft adjustments and reversals, exact content-bound issue/void decisions, owner-supplied tax information, integer currency precision, immutable snapshots and command receipts. All retained applications expose current review, older invoice and administrative-history pages, exact invoice selection and authenticated private exports. Legacy approval gaps remain explicit; no payment balance, commercial price or external receipt is invented.

Source paths and boundaries: [INTERNAL_INVOICE_LIFECYCLE.md](migration/INTERNAL_INVOICE_LIFECYCLE.md). This bounded source unit is implemented.024 knowledge lifecycle and broader source reconciliation continue. Runtime acceptance, migration application, external activation and production deployment remain pending. No tests/builds/lint/format/type/browser/database validation, migration replay, manual CI, hosted migrations, paid infrastructure or payments occurred.


## Local infrastructure frontend alignment · 2026-12-15

The local Terraform source now defaults to the approved Next.js application and
Python Core. Python UI retention requires its own explicit compatibility option
and image. Existing resource keys are preserved, public origins and invitation
links reflect the selected frontend, and worker/provider secrets remain outside
the Next container. Old Python-only inputs require an explicit image/profile
choice before any later authorized plan. No infrastructure state or live service
was changed.

Details: [LOCAL_FRONTEND_CONSOLIDATION.md](migration/LOCAL_FRONTEND_CONSOLIDATION.md). This bounded source unit adds no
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
[KNOWLEDGE_LIFECYCLE.md](migration/KNOWLEDGE_LIFECYCLE.md). This bounded source unit is implemented;025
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

Details: [SEMANTIC_ARTIFACT_ATTESTATION.md](migration/SEMANTIC_ARTIFACT_ATTESTATION.md). The same source increment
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
[NATIVE_AUDIT_ACTIVITY.md](migration/NATIVE_AUDIT_ACTIVITY.md).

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
[BACKUP_RECOVERY_SOURCE.md](migration/BACKUP_RECOVERY_SOURCE.md).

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
[SEMANTIC_PROCESS_LIFECYCLE.md](migration/SEMANTIC_PROCESS_LIFECYCLE.md).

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

### Confirmed continuation — workspace audit category parity, 2026-12-15

Remote PR #90 source commit `63ac6e02adc0f8a44792eb2f33fdca30f44874a5` (parent `96b52af6b32e39e4a6999b2883134edbb732ce1b`) adds scoped exact category filtering to the existing Python workspace audit endpoint, Next.js activity page/BFF, Tauri/Rust, SwiftUI and Compose. Existing workspace RLS, current owner/admin checks, category-bound paging and reviewed native export remain authoritative. See `docs/migration/NATIVE_AUDIT_ACTIVITY.md` and the integration implementation record for the changed files. No new migration, producer, permission, activation or runtime acceptance. Graph authorization/revision event production, broader audit reconciliation and the remaining roadmap work stay open. The previous prepared entitlement commit `5bbf72688c5699e587cc6305621d2d922b6513ae` was recovered at `2d0c9a32fbdcf46c9154da9985dc4c8171015d22`; knowledge/semantic worker source is confirmed at `d28c2624db6706ead719a733220b7945222c6179`; exact local planning at `96b52af6b32e39e4a6999b2883134edbb732ce1b`. Preserve all earlier migrations and concurrent work. No validation, CI inspection, migration application or deployment performed.

### Local recovery-status projection — 2026-12-15

Extend `infra/backup/backup_catalog.py` with an operator-invoked `recovery-status DIRECTORY [--limit 1..128] [--approved-sha256 DIGEST]` command. It reads the existing bounded catalog inventory under the catalog lock, distinguishes immutable catalog evidence, local member presence/size, invalid catalogs, unsealed ciphertext, incomplete temporary entries, historical archive receipts and interrupted retention intents. Optional exact digest selection measures only the selected local ciphertext and reports nonzero exit on missing/failed verification. No network, decryption, database access, restore, deletion, retention replay or service activation. The report labels source context operator-declared, never treats size checks as integrity proof or historical receipts as current remote durability, and leaves recovery approval and managed-platform acceptance separate. Scope: Phase 21 / AAI-09 / operational source; broad source and runtime acceptance remain open. `infra/backup/README.md`, `docs/operations/BACKUP_RECOVERY_RUNBOOK.md` and `docs/migration/BACKUP_RECOVERY_SOURCE.md` document the existing catalog extension. No command, backup, restore, migration or validation was executed.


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
Source contracts and concrete limits: [STREAMING_PCM_CAPTIONS.md](migration/STREAMING_PCM_CAPTIONS.md). This unit does not enable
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

Contract, affected files and remaining erased-proof limits: [GRAPH_OUTCOME_RECOVERY.md](migration/GRAPH_OUTCOME_RECOVERY.md).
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

Source paths, limits and receipt distinctions: [TAURI_PROJECT_BOARDS.md](migration/TAURI_PROJECT_BOARDS.md).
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
introduced. [Source contract and files](migration/TAURI_DATA_STUDIO.md).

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
files and retained limits: [PROJECT_TASK_DEPENDENCIES.md](migration/PROJECT_TASK_DEPENDENCIES.md).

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
[neural process lifecycle](operations/NEURAL_PROCESS_LIFECYCLE.md). Runtime acceptance, activation and deployment
remain pending. Unit 032 adds the durable single-invocation dispatch barrier,
uncertain-attempt retention and attempt-bound publication after confirmed local
process reaping. Reserved 029/030 are absent from
the fetched branch and no prepared source was present in this workspace. Their
recorded concurrent source still requires reconciliation.

## Unit 090 — attempt-bound neural compute holds (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. Forward migration `supabase/migrations/20261216002900_neural_compute_holds.sql` adds private dispatch-bound holds for the registered primary CPU/GPU allocation, including each streaming, long-form and video checkpoint. Admission and new dispatch refuse unresolved holds; expired leases, interruption, reconciliation and job erasure do not release them. Existing successful publication transitions release only their matching hold; independently authenticated release evidence still requires implementation. Historical surviving unresolved attempts are backfilled, but erased history is not reconstructed. Delegated speech device accounting, operator release reconciliation, UI/metrics coverage and runtime acceptance remain outstanding. This is cooperative admission accounting, not hardware utilization. Unit 089 (`6afe4b1`) prepared `20261216002800_neural_publication_boundary.sql` and tightened `apps/core-api/neural_worker.py` dispatch acknowledgements. Both original 66000 migrations and reserved 15000100 are untouched; reserved continuations 029/030 were delivered under 20261216000900 and 20261216000700 respectively, not recreated. No validation, migration replay, activation or deployment was performed.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](migration/BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](migration/BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](migration/BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 phase progress

Phases 06, 08, 09, 10, 13, 16 and 20 receive objective intake, review, capability observations and reviewed local execution source. Existing phase status and acceptance gates still apply.

[Batch 02 checklist and resume checkpoint](migration/BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

Phases 06, 08–10, 13, 16 and 20 gained governed routing, task coverage, mixed operations, source rechecks and identity-free observations. Existing acceptance gates remain open.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](migration/BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

Phases 06, 08–10, 13, 16 and 20 gained source review, admission and observability controls. Existing acceptance gates remain.

[AAI-02 and AAI-03 evidence](migration/BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.
