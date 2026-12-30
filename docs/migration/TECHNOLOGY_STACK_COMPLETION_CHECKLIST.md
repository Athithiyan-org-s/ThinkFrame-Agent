# ThinkFrame — Technology stack completion checklist

S2-01, S2-02 and S3-04 source update (2026-12-15): the official launcher selects
one web frontend. The [client inventory](../architecture/CLIENT_ARCHITECTURE.md)
maps the Python compatibility screens to the existing Next.js dashboard, session
BFF and fixed private core operations, including caller-scoped media transfer.
Runtime parity and phase acceptance remain pending verification.


Status: In progress. Baseline inspected 2026-12-06. This is the cross-sprint tracker for the owner's exact proposed Python-first polyglot stack, not a replacement for the phase roadmap or migration evidence.

- Target integration branch: `develop-python-first-polyglot`.
- Central migration PR: [#49](https://github.com/Athithiyan-org-s/AI-Agent/pull/49).
- Binding stack change: [PR #83](https://github.com/Athithiyan-org-s/AI-Agent/pull/83) (merged on 2026-12-07; integrated CI passed; see S1-03).
- Related records: [phase checklist](../PROMPT-STAGE-CHECKLIST.md), [execution ledger](EXECUTION_LEDGER.md), [acceptance matrix](ACCEPTANCE_MATRIX.md), [roadmap](../ROADMAP.md).
- Current progress: 3/59 tasks verified; 0/8 sprints complete. Count the task boxes below, not the number of source files or merged PRs. Update these derived counts whenever a task changes.

## PR 90 implementation coverage

The [current continuation](INTEGRATION_IMPLEMENTATION.md#continuation-from-967fa29) is on feat/thinkframe-autonomous-integration targeting Develop. Python and LangGraph own policy and adaptive execution. PostgreSQL owns dispatch receipts, grants, boards and reporting documents. Next and both native clients share the Gemini chat command family. The web image targets Node 22 and pnpm 10.22.0. Existing Go, gRPC, Rust, Tauri, Supabase, Redis, pgvector and isolated inference and training components remain in scope. No historical acceptance box or count changes from these source edits.

[PR #92](INTEGRATION_IMPLEMENTATION.md#pr-92-replay-and-contract-repairs) updates the private OpenAPI snapshot (S1-07), repairs ordered Supabase replay and Gemini dispatch guards (S2-03, S2-04, AAI-07), and separates personal collection reads from confirmed deletion (S5-04). The integration log records CI evidence for `ec50803` and the subsequent database lint repairs. Phase acceptance counts remain unchanged.

### S2-03 · Existing database migration staging

2026-12-26 · PR #90 · In Progress. `scripts/read_migration_history.sql`
exports a read-only digest inventory. `scripts/stage_migrations.py` accepts
`--pending-for` with a matching v2 snapshot. It requires an uninterrupted
history, preserves both 66000 identities and omits confirmed records and seeds.
See the [procedure and observed prerequisites](../DATABASE_MIGRATIONS.md#preparing-pending-migrations-for-an-existing-project).
Hosted rehearsal, tenant isolation acceptance and rollout remain open.

### S2-03 and S8-06 · Isolated upgrade rehearsal

2026-12-27 · PR #90 · In Progress. [Rehearsal procedure and results](../DATABASE_MIGRATIONS.md#isolated-upgrade-rehearsal).
`scripts/rehearsal/replay.mjs` upgraded an in-memory PostgreSQL 17.5
snapshot from 16 to 370 records, then applied graph receipts. All 371
versions, names and SQL digests reconciled after reopening. Two synthetic
owners retained their separate workspaces. Managed services used fixtures.
Hosted acceptance, real data recovery and rollout remain open.

### Worker host capacity

2026-12-26 · PR #90 · In Progress · AAI-03/05/07/08/09

- S5-01/05 — `75f3e957` resolves v1 and v2 controller mounts and applies
  visible ancestor limits to CPU affinity and available memory. A worker
  with no whole slot, less than 128 MiB available, unreadable limits or
  an unavailable sandbox refreshes its observation without asking for a
  lease. The existing database claim gate remains authoritative.
- S2-03, S3-04, S7-01–04 — `3edc234b` validates counts and observation
  times and binds the response to the authenticated actor and workspace.
  Next.js, Python web, Tauri, SwiftUI and Compose show host groups. A
  status read neither starts work nor reserves a slot.
- Local checks on this change set included simulated Linux hierarchies and
  PostgREST responses. Core passed 1,247 tests and 34 subtests. The opt-in
  Chromium test passed separately. Web passed 383 tests with 16 hosted
  catalog fixture cases skipped. Go tests and vet, web and desktop
  TypeScript and the desktop Vite build passed. Next.js built 61 pages
  with local fixture settings and existing warnings. The Python gRPC
  route predicate passed 60 cases without a live transport.
- Swift and Kotlin checks covered syntax only. The Kotlin parser reported
  three unchanged regions in NativeApi.kt outside the edited method, which
  parsed separately. Native compilation, real controller hierarchies,
  live gRPC, multi-host claims and device acceptance remain open. No schema
  change, provider call, deployment or phase promotion.

## Python-first functional migration extension

The current owner direction in [ADR-010](../architecture/adr/ADR-010-python-first-functional-migration.md) supersedes ADR-009's zero-TypeScript target. Retain necessary TypeScript and Next.js UI, browser integration and adapter code. Keep the other approved layers and historical evidence. The Python web candidate
advances S2-01, S2-02 and S2-03, but none is newly complete: the protected
preview is not production session, email, workspace or feature parity.
The previous web preview checkpoint `ecb293d5479cceafec94b5eef3393762801fdac9`
passed all five PR workflows (see the preview guide). The next S2-01/S2-02
candidate adds workspace selection, scoped settings and team mutations
through the existing private Python core. Twelve isolated HTTP tests
passed; new exact-head pinned CI and feature parity are pending. The
Windows path collision guard and canonical documentation cleanup were
committed in `928c04d7c07581357c8ee60bdad68cae702d6efc`. The workspace checkpoint `dd82376ea3e0a65ad0d69d721c48eae421689473` passed all five PR workflows.
The AI web extension advances S2-01/S2-02/S2-04/S2-07 using fixed core
contracts for synthetic Chat/Compare/Agent/Knowledge, legacy read-only
Model Hub, Gemini credential status/save/verify/disconnect, and scoped usage.
The new Gemini verification operation checks the saved key against the fixed
Models API and requires the configured model to advertise generateContent;
this is credential validity only, not Free Tier proof or inference approval.
Nineteen isolated HTTP tests passed at the AI UI checkpoint. The subsequent
account checkpoint passed all five PR workflows. The next candidate adds
optional encrypted restart persistence, native SSE run snapshots, a
Python-only launcher and a Python browser CI job (S2-01/S2-02/S2-07).
Thirty-two isolated HTTP tests passed and landing startup/shutdown worked.
Local Chromium was blocked by policy; exact-head CI and production session,
full browser, contract and tooling parity remain outstanding. The zero-TypeScript gate is retired. No new tests or manual validation checks are part of the migration implementation. Existing CI and historical verification records remain unchanged. Report implementation progress without changing verified completion counts.

## Partial-stack implementation increments

See [implementation-only progress](PARTIAL_STACK_IMPLEMENTATION.md) for S2-04/S2-05/S2-06, S3-02/S3-03/S3-04/S3-05, S5-01/S5-03/S5-04 and S8-01. New source advances read routing, revision-bound local semantic retrieval, a separate durable knowledge worker, a default-off claim-bound Gemini transport, custom plan executor, governed SDK bridge and local container packaging; verified counts are unchanged.

## Completion and change-control rules

This checklist covers the mandatory final stack as amended by ADR-010: Python-rendered web/HTML/CSS/browser-native JavaScript plus necessary TypeScript/React/Next.js clients, Python/FastAPI/Pydantic, Go/gRPC, Rust, custom Python agent engine and agent SDKs, LangGraph, PyTorch/Transformers, C++/llama.cpp/CUDA, Supabase/PostgreSQL/SQL/pgvector, Python/Go/Redis workers, Tauri, Swift/SwiftUI, Kotlin/Jetpack Compose, Bash/HCL/YAML/Docker/Terraform/GitHub Actions. Gemini-only user-owned API keys remain the initial hosted-provider scope. No 200+ model goal, unapproved alternative provider, paid fallback or substitute core stack.

Every implementation PR must name the applicable task IDs and update this checklist in the same PR when evidence supports a state change. Keep incomplete, failed, skipped, externally blocked and merely implemented tasks unchecked. An integrated offline fixture is not proof of live or production functionality.

For each checked task, append its acceptance evidence: verification date, branch/PR, exact tested commit SHA, relevant test counts/results and CI links, integration location, plus any remaining limitations. A check is valid only for the claimed scope. Mark a sprint complete only after every task in it is checked and its dependencies and integrated regression gates pass. Reopen affected items if later changes invalidate evidence. Record blockers and the next action rather than checking them off.

Use statuses Open, In progress, Implemented (unverified), Verified (candidate), Integrated, Blocked and Complete in task notes. Do not confuse verified candidate with integrated acceptance. Retain all accepted earlier work and test history; do not force-push, close unrelated PRs, merge, deploy, apply hosted migrations, spend money or execute live AI without explicit authorization.

Implementation complete means all applicable technical tasks have integrated evidence; production complete additionally requires authorized hosted/live/device/GPU checks, the final release gates and owner-approved deployment. Do not claim the entire stack is complete while any required task remains unchecked. If external approval is absent, record the gate as blocked and keep the final completion open.

## Verified starting point

Migration head `eaba01c51f1160af0790e2350b6b4c30e750b73f` has all four exact-head PR workflows successful: [Python Core CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652190406), [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652190476), [Supabase Database CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652190360), [Hosted Runner Verification](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652190364). This validates the current integrated offline scope only.

Existing PostgreSQL durable workers, offline Chat/Compare, Model Hub read-only foundation and knowledge/pgvector ingestion must be reused rather than reimplemented. Remaining real inference and production gates are not waived.

Initial blockers:

- PR [#83](https://github.com/Athithiyan-org-s/AI-Agent/pull/83): reconciliation and single-Gemini correction passed candidate CI and were merged with explicit owner approval on 2026-12-07. Fresh integrated regression passed; the checklist candidate remains reviewable; see S1-03.
- PR [#72](https://github.com/Athithiyan-org-s/AI-Agent/pull/72): [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47649706174) failed formatting; separate database push failed local Supabase startup; live Gemini transport remains disabled.
- PR [#74](https://github.com/Athithiyan-org-s/AI-Agent/pull/74): head `a50a223c577ee70ad275248ce03b43c1e8b26b24`; [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652953276) failed; database PR run pending at inspection.
- PR [#82](https://github.com/Athithiyan-org-s/AI-Agent/pull/82): [Application CI](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47652721546) failed; Python and database push checks passed.
- Remaining Go/gRPC, Rust, Redis, LangGraph, training/inference/GPU, native clients and Terraform implementations require new verified work. Re-audit each item before starting.

## Sprint 1 — Branch consolidation

**Scope:** Phases 00–21, integration prerequisite.

**Status:** In progress (3/8).

- [x] **S1-01** — Audit the current repository and branch inventory; establish the exact-head migration baseline. Evidence: 33 branch names and 31 distinct head snapshots audited; PR #49 baseline `eaba01c5` has all four PR workflows green (links below).
- [x] **S1-02** — Reconcile ThinkFrame branding and knowledge ingestion into the migration branch while preserving history. Evidence: PR [#81](https://github.com/Athithiyan-org-s/AI-Agent/pull/81) and [#75](https://github.com/Athithiyan-org-s/AI-Agent/pull/75) are merged; #81 head is an ancestor of the verified migration baseline.
- [x] **S1-03** — Reconcile PR #83 with the latest migration head; fix formatting, retain ADR-008, phase prompts and single-Gemini acceptance; verify and integrate only with approval. **Integrated and verified (2026-12-07):** Reconciliation commit `c75995983d23614ae03ccc31879611e6c1f4f32e` contained migration head `eaba01c51f1160af0790e2350b6b4c30e750b73f`; all four exact-head PR checks passed: [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47661008693), [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47661008836), [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47661008837), [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47661008751). Final source `86ebf54f8821a15858224ccfdcdc93b71eb34390` reconciles single-model Gemini acceptance and active references; all four [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47665231220), [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47665231228), [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47665231214) and [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47665231258) workflows passed (747 Python tests, 11 subtests, 321 web tests, 8 other package tests, 16 dedicated HTTP tests, 41 browser tests, 368 pgTAP assertions). Three browser tests skipped; Python-bridge browser artifact absent, results available in logs. Owner explicitly authorized integration of this exact source; PR #83 merged as `41ba34ad168af25ce5cd72266b3824c2eca6bd34` on `develop-python-first-polyglot`, retaining both parents and the exact source tree `78018bd04979f180047f83644e01877da58cf054`. Fresh integration [Python push](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723912534) passed (747 tests, 11 subtests, 1 warning), and central PR #49 [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723920831) and [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723920677) passed. All remaining integrated checks subsequently passed: [Application push](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723912535), [Database push](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723912564), central [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723920600) and [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47723920634). Checklist PR #84 must preserve both histories and receive fresh applicable CI and separate integration approval. Rollback: retain the previous migration and approved source SHAs; use a reviewed merge revert if required, never rewrite history. No production cutover, hosted schema changes, live inference or credentials authorized. Keep S1-03 unchecked and do not advance until all applicable combined checks and checklist integration are accepted.
- [ ] **S1-04** — Reconcile PR #72 Gemini BYOK, credential broker, quota and transport against current worker, knowledge and migration ancestry; reuse validated SQL and resolve generated artifacts.
- [ ] **S1-05** — Reconcile PR #74 agent runtime and PR #82 Model Hub preferences; fix their CI failures; preserve existing accepted tests.
- [ ] **S1-06** — Review PRs #58, #64, #65, #68, #70, #50, #78 and #27; reuse non-duplicated work, document superseded scope, and keep independent fixes intact. Do not close PRs without approval.
- [ ] **S1-07** — Run pinned formatter, lint, typecheck, unit tests, production build, authenticated browser tests, Python CI, database CI and runner verification on the final combined SHA; reconcile exact generated types/OpenAPI.
- [ ] **S1-08** — Record accepted commit ancestry, migration order, rollback and CI links; obtain owner review before integration. Preserve draft PR #49 until final approval.

### Combined delivery candidate

PRs #72, #74, #82 and #84 are reconciled together on a review candidate based on accepted `41ba34ad168af25ce5cd72266b3824c2eca6bd34`. Existing feature source blobs are preserved; shared API routes, packaging, workflows, schema contracts and model UI are combined. Gemini changes use a new forward-only migration; original SQL is unchanged. S1-04 and S1-05 remain unchecked pending actual combined CI and integration. Do not represent this candidate as live Gemini, production agents, or completed later sprints. Other branches still require scope review.

## Sprint 2 — Python backend completion

**Scope:** Phases 02–09, 19.

**Status:** Open (0/8).

- [ ] **S2-01** — Inventory every TypeScript domain route and map its Python replacement, contract, auth boundary and server-only rollout/rollback switch.
- [ ] **S2-02** — Complete FastAPI/Pydantic identity, workspace, invitations, profile/avatar, dashboard, activity and usage parity; keep the browser-session BFF thin and prevent ambiguous-write fallback.
- [ ] **S2-03** — Preserve Supabase Auth, PostgreSQL, RLS, Storage and SQL migration authority; verify two-tenant isolation, live Auth/email, recovery and hosted migration rehearsal when separately authorized.
- [ ] **S2-04** — Finish a single eligible Gemini text model with user-provided API key: masked form, encrypted Vault reference, tenant ownership, isolated credential broker, validation, rotation, revocation and audit.
- [ ] **S2-05** — Enforce independently verified strict-free account/model eligibility, atomic user/workspace/account/model quotas, claim-bound streaming, cancellation, usage reconciliation and fail-closed paid/unknown routes; disable other hosted provider paths.
- [ ] **S2-06** — Wire real Gemini transport only behind explicit authorization; no fixture or global-key fallback. Verify bounded live inference without paid usage using approved test credentials.
- [ ] **S2-07** — Finish Model Hub, chat and comparison product requirements, including favorites, history, attachments where supported, durable streams, cancellation, reconnection and usage; no artificial model-count target.
- [ ] **S2-08** — Run parity, tenant denial, secrets, concurrency, browser and exact-head integration tests; retire superseded TypeScript business logic only after equivalent behavior and rollback are demonstrated.

## Sprint 3 — Go and gRPC

**Scope:** Phases 06–09, 14, 18–19.

**Status:** Open (0/6).

- [ ] **S3-01** — Create a buildable Go gateway with pinned go.mod, versioned protobuf/gRPC contracts and reproducible code generation; document public HTTPS and private gRPC boundaries. **Candidate progress (2026-12-07):** `services/api-gateway` is a real loopback-only read gateway with fixed upstream, caller-bearer forwarding, strict route allowlist, bounded concurrency/response size and request deadlines. Local Go 1.23.2 vet, race-enabled tests (five test functions) and build passed; source/test blob hashes match the locally verified files. Go Gateway CI added. gRPC dependencies could not be fetched in the execution environment (DNS blocked); gRPC, TLS, supported production toolchain, actual FastAPI/Supabase parity, streaming and production routing remain pending. Keep S3-01 and all other Sprint 3 tasks unchecked.
- [ ] **S3-02** — Implement authenticated ingress, trusted caller/workspace propagation, route authorization, request validation, limits and TLS/service identity; Python remains domain-policy authority.
- [ ] **S3-03** — Implement bounded concurrent routing, connection pooling, deadlines, cancellation, safe retries and backpressure; never retry uncertain side effects.
- [ ] **S3-04** — Preserve Next.js session handling and streaming semantics; prove HTTP/gRPC/SSE compatibility and client reconnect against the Python core.
- [ ] **S3-05** — Add health/readiness, redacted structured logs, request correlation, metrics, graceful shutdown and documented rollback to the accepted ingress.
- [ ] **S3-06** — Run Go build, vet, tests, race detection, integration/load tests and authentication/tenant-denial tests in CI; verify exact-head deployment artifact without activating production.

## Sprint 4 — Rust and Redis

**Scope:** Phases 11, 14–16, 18–19.

**Status:** Open (0/7).

- [ ] **S4-01** — Create the Rust secure-execution service with pinned Cargo dependencies, a typed narrow contract and audited operating-system isolation; no unrestricted shell.
- [ ] **S4-02** — Enforce per-action approval, least privilege, filesystem and network allowlists, resource/time/process limits and cancellation; treat model inputs as untrusted.
- [ ] **S4-03** — Verify sandbox isolation, escape/abuse resistance, output bounds, error handling and audit without enabling unapproved external effects.
- [ ] **S4-04** — Add Redis bounded cache and dispatch coordination with tenant-aware keys, TTLs, access restrictions and safe invalidation; do not cache raw credentials or authority decisions.
- [ ] **S4-05** — Extend existing Python/Go durable workers with transactional outbox, idempotent dispatch and PostgreSQL authoritative leases/fences; keep a single durable job ledger.
- [ ] **S4-06** — Prove Redis loss/reconnect, competing workers, stale-fence denial, duplicate delivery, restart, cancellation, budget integrity and ambiguous-effect recovery.
- [ ] **S4-07** — Add Rust build/test/clippy, Redis integration and worker fault-injection CI; document resource limits, operations and rollback.

## Sprint 5 — AI intelligence engine

**Scope:** Phases 10–16, 18–19.

**Status:** Open (0/9).

- [ ] **S5-01** — Complete custom Python agent engine and approved agent SDK interfaces: versioned agents, bounded plans, steps, traces, budgets, timeouts and durable cancellation.
- [ ] **S5-02** — Complete typed tool registry, risk policies, exact-action approval binding, expiry, replay protection and authorized Rust execution; enforce policy independently of model output.
- [ ] **S5-03** — Replace offline hashed embeddings with approved production semantic embeddings; version dimensions/models, preserve citations, enforce pgvector tenant filtering and safe reindex/rollback.
- [ ] **S5-04** — Complete knowledge ingestion for approved formats, collections, retention, deletion, memory consent and authenticated Chat/agent retrieval; sandbox untrusted parsing.
- [ ] **S5-05** — Implement Python/LangGraph multi-agent orchestration with custom policy, DAG dependencies, persistent checkpoints, concurrency, loop prevention, reauthorization and recovery.
- [ ] **S5-06** — Implement React workflow builder and Python/Go durable execution with Redis coordination: validated triggers, schedules, webhooks, approvals, idempotency, pause/resume and cancellation.
- [ ] **S5-07** — Complete research/coding/doc/data and supported media verticals using the same governed runtime; unsupported Gemini capabilities remain unavailable.
- [ ] **S5-08** — Complete secure integration/marketplace foundations and business governance, usage, budgets and audit; no arbitrary extension execution or real billing without approval.
- [ ] **S5-09** — Verify end-to-end agent, tool approval, retrieval, team and workflow journeys, including prompt injection, tenant denial, budget bypass, recovery and browser tests.

## Sprint 6 — Local AI and GPU

**Scope:** Phase 17.

**Status:** Open (0/6).

- [ ] **S6-01** — Create isolated Python/PyTorch and Transformers training/model tooling, with pinned dependencies, dataset consent, model provenance, checkpoints and resource budgets.
- [ ] **S6-02** — Implement buildable C++/llama.cpp inference adapter and Python/PyTorch local execution; normalize capabilities, streaming, errors, cancellation and usage.
- [ ] **S6-03** — Implement C++/NVIDIA CUDA acceleration with validated GPU prerequisites, bounded VRAM/resource use, compatible CPU fallback and separate workload isolation.
- [ ] **S6-04** — Implement explicit local/hybrid routing, health, model management and privacy-only policies; never silently send local-only content to cloud providers.
- [ ] **S6-05** — Verify model licensing, CPU/GPU builds, representative inference and training, failure recovery, resource pressure and privacy boundaries on actual applicable hardware.
- [ ] **S6-06** — Add platform-specific build/test gates, reproducible artifacts and documentation; record any unavailable GPU hardware as blocked, not complete.

## Sprint 7 — Native applications

**Scope:** Phase 20.

**Status:** Open (0/6).

- [ ] **S7-01** — Create buildable Tauri desktop app with TypeScript UI and narrow Rust bridge; enforce file dialogs, permissions, secure settings, update and local-AI boundaries.
- [ ] **S7-02** — Create buildable Swift/SwiftUI Apple client with secure session/keychain, navigation, chat, approvals and native permissions.
- [ ] **S7-03** — Create buildable Kotlin/Jetpack Compose Android client with secure storage, navigation, chat, approvals and native permissions.
- [ ] **S7-04** — Reuse versioned Go/Python API contracts for authenticated sessions, model access, history, streaming/reconnect, files, notifications and offline drafts where supported.
- [ ] **S7-05** — Verify accessibility, permission denial, session expiry, cross-tenant denial, cancellation and unsupported-capability states across the three native clients.
- [ ] **S7-06** — Run platform-specific build and smoke CI, real applicable device/platform checks and artifact verification; signing/store publication requires approval.

## Sprint 8 — Infrastructure and production

**Scope:** Phases 02–03, 21 and final acceptance.

**Status:** Open (0/9).

- [ ] **S8-01** — Complete Docker images and reproducible multi-service local environment for web, Python, Go, Rust, Redis and isolated AI workloads; pin dependencies and use least privilege.
- [ ] **S8-02** — Implement Terraform/HCL and Bash/YAML infrastructure definitions with environment isolation, private networks, secrets references, backups and safe plan review; no apply without approval.
- [ ] **S8-03** — Extend GitHub Actions to every required language/platform, contracts, dependency/security scanning, artifact provenance and exact-head combined CI.
- [ ] **S8-04** — Implement redacted observability, health dashboards, latency/error/quota/worker metrics, alerts, incident response and recovery procedures.
- [ ] **S8-05** — Complete threat-model tests for RLS, credential leakage, OAuth, SSRF, prompt injection, sandbox escapes, replay, budget abuse and destructive actions; fix critical/high findings or record explicit owner acceptance.
- [ ] **S8-06** — Verify database backup/restore, migration rehearsal, load and failure recovery, rollback, accessibility and resource/cost boundaries.
- [ ] **S8-07** — Complete outstanding hosted Phase 04/05 acceptance, approved real Gemini free-only testing, native/GPU platform acceptance and every mandatory final-stack component; record environment-specific evidence.
- [ ] **S8-08** — Verify all Phase 01–21 exit criteria and all eight sprint checklists on the integrated release candidate; obtain explicit owner release approval.
- [ ] **S8-09** — Only after separate approval, integrate into Develop and perform controlled production deployment, smoke verification and rollback readiness. Record the release SHA, environment and owner acceptance.

## Evidence log template

For each status update, append an entry or attach the evidence to its task.

- Date:
- Task ID(s):
- Status and accepted scope:
- PR, branch and exact commit:
- Tests, CI links and target-environment evidence:
- Integration location and rollback:
- Blockers, limitations and next action:

The completion report must list completed and remaining IDs, the eight sprint statuses, exact-head CI, external gates, and any owner approval required. A green CI run alone is insufficient to mark a full sprint or production release complete.

## ADR-010 maintenance migration checkpoint (2026-12-08)

Implementation progress for S2-01, S2-02, S2-05 and S4-05: shared
Python avatar/invitation lifecycle and fixed, private Python maintenance
operations for avatar cleanup, expired AI execution recovery and durable
job reaping. The retained client provides compatibility transport.
Existing SQL lifecycle and service-only grants are preserved. The
privileged maintenance process is isolated from caller-scoped services;
rollout switches remain default-off. Python response envelopes and
bounded reports are defined in `api_contracts.py`. No provider
execution, hosted changes, manual validation or tests were performed.
No verified completion count changes.

S2-01/S2-02 continuation: active-workspace resolution and explicit
selection for the retained web now delegate to a Python caller-scoped
service under an independent rollout flag. Browser cookie transport
remains in TypeScript. Implementation is not verification; historical
verified task counts remain unchanged.

S2-01/S2-05/S2-07: migrated the dormant legacy catalog refresh and
atomic snapshot publication path to the isolated Python maintenance
process. It reuses existing Python discovery and snapshot contracts,
preserves the scheduler-facing client adapter, and rejects BYOK-mode
publication. No legacy provider was enabled. Implementation-only;
no verified checklist counts change.

## ADR-010 chat and comparison continuation

S2-01/S2-02/S2-07: Python owns the retained-client offline command
dispatcher and scope checks. Existing resource routes and caller RLS
remain authoritative. Enforce event stream budgets at the Python source
and retain browser schemas, UI and flag-off transport. The new switch
defaults off and preserves all disposable execution guards. No manual
validation or tests run; no verified checklist counts change.

S2-01/S2-02/S2-07/S5-03 continuation: connect the retained knowledge
UI to the existing Python semantic service under a separate local-only
availability gate. Keep document processing and embeddings Python-owned,
preserve disposable fixtures, retain browser file selection and session
transport. No live provider calls, model installation or validation
performed. Existing verification counts are unchanged.

## ADR-010 runtime profile consolidation

S2-02/S2-05/S5-03/S8-01 implementation: native launcher supports retained client,
optional local embeddings and knowledge worker, and isolated maintenance profiles.
Separate allowlisted child environments; explicit local mutation switches. Keep
legacy startup available. No live inference or tests/checks run. No verified
checklist count changes.

## Polyglot continuation (implementation-only)

See [polyglot continuation ledger](POLYGLOT_COMPLETION_IMPLEMENTATION.md) for source delivery and remaining requirements, including S3-01 through S3-04. Checked acceptance counts remain unchanged.

S2-01/S2-02/S2-07: migrate retained-client AI module membership,
dashboard workspace selection and dashboard profile reads to Python.
Remove redundant catalog membership access in Python mode. Preserve
existing client response contracts and rollback paths. Bind synthetic
agent submission and cancellation to workspace/resource/version in the
Python API. No live execution enabled or verification performed.

- S4-01 through S4-05 and S5-02: optional Redis wake hints and isolated typed Rust tools, see continuation ledger. No acceptance boxes changed.

- S5-05 and S6-01 through S6-05: LangGraph scheduling, local C++/llama.cpp CPU and CUDA build, local Python API and PyTorch/Transformers training source delivered; see continuation ledger. Acceptance unchanged.

S2-02/S8-01 implementation: standalone Python web has explicit direct
TLS mode, canonical origins, transport scheme enforcement, secure
cookies, HSTS and mandatory encrypted restart persistence. Shared
invitation email delivery is used in TLS mode; local manual links are
preserved. Container-compatible session storage path handling. No
distributed Python session claim or production acceptance. No tests or
manual validation performed.

- S7-01 through S7-04: native source projects with real workspace/session flows and optional local chat, see continuation ledger. No acceptance boxes changed.

- S8-01/S8-02/S8-04: local Docker Terraform module, private gRPC/metrics overlays, encrypted logical backup and redacted operational instrumentation. No acceptance boxes changed.

## ADR-010 primary local runtime cutover

S2-01/S2-02/S2-07/S8-01: root development command selects Python core
with retained interactive client and existing local mutation adapters.
Explicit legacy rollback remains. Readiness and signed avatar preview
are Python-owned in migrated mode; Gemini-only mode and isolated broker
configuration are preserved. Implementation only; no verification counts
change, no tests/checks/hosted operations performed.

- S5-03/S5-05/S5-06: caller-owned semantic reindex and durable pure Rust tool DAG execution, cancellation, bounded replay and isolated worker packaging. Implementation only; acceptance boxes unchanged.

- S5-03/S5-06/S6-04: Python web controls for semantic reindex, pure workflow composition/history/cancellation and explicit local inference. No verified acceptance change.

S2-05/S5-01/S5-03: private Gemini worker uses durable account-health
read/CAS and distinguishes actual dispatch metadata from rehearsal.
Strict unknown-cost withholding remains. Explicit local context chat
reuses caller-scoped semantic retrieval and memory access with source
revision/visibility reauthorization. No new provider or grant, no
automatic retry, no verification counts changed.

S2-02/S8-01 implementation: add opt-in same-host shared encrypted
session/PKCE records, per-session lease fencing, persisted pre-refresh
pending state and atomic logout. Preserve single-process snapshot and
browser-auth compatibility; no multi-host claim. No tests, builds or
manual CI inspection; verified counts unchanged.

- S5-01/S5-05/S5-07/S6-02/S6-04: durable local inference queue, bounded previous-turn chat and fixed local agent team execution with LangGraph scheduling, scoped retention and cancellation. Source only; no acceptance boxes changed.

- S5-07/S6-04/S7-02/S7-03/S7-04/S8-04: local chat/team history, continuation/cancellation/removal in Python and native clients, isolated operator-only retention. No acceptance boxes changed.

- S5-02/S5-08: exact-content independent approval, revocation/expiry, atomic publication and redacted audit for existing private document sharing, with Python web and gateway integration. No acceptance boxes changed.

S2-02/S5-03/S5-05/S5-07/S6-02/S8-01: extend native Python runtime
profiles to durable local chat/team, pure-tool workflow worker, approval
UI and Redis wakeup hints. Local direct chat gains explicit semantic
context integration; local durable and workflow pages use bounded SSE
snapshots. Preserve separate worker credentials, existing Docker
profiles and existing hosted/Gemini restrictions. No verified task
count changes; no tests or validation executed.

- S2-04/S2-05/S5-04: durable Gemini chat queue and exact receipt-gated answer/usage reconciliation migration; distinct independent zero verification contracts. Source only; no acceptance boxes changed.

S2-01/S2-02/S2-07/S8-01: establish a server-only Python-primary routing
boundary for the retained client under the default local launcher.
Disable direct legacy profile, avatar, workspace/member, invitation,
dashboard, catalog, readiness and administrative fallback paths in this
mode. Retain flag-off compatibility for explicit rollback; no unverified
functionality is removed. No test or verification count changes.

- Implementation: durable Gemini submission, fenced worker, withheld answer, independently attested zero-cost receipt, caller-scoped Python web and gateway, default-off Compose profile. Acceptance remains pending independently authorized provider evidence, provisioned roles and runtime verification.

- S3-02/S3-03/S3-04/S3-05/S7-03/S7-04/S8-01: explicit private HTTPS device ingress, bounded peer admission, gateway-generated correlation across HTTP/gRPC, context-chat deadline and feature-gated Gemini connection mutations. No acceptance boxes changed.

- S2-04/S2-05/S7-03/S7-04: native SwiftUI and Compose Gemini connection, explicit prompt consent, durable chat/history/cancel/forget, verified answer boundary and same-ID uncertainty handling. Source only; no acceptance boxes changed.

- S6-01/S6-03/S8-01: digest-pinned training provenance and consent, bounded steps/time and PyTorch allocator, safe epoch weights, isolated CPU/cu128 training image/profile. Runtime hardware, licensing evidence, exact optimizer resume and build acceptance remain separate; no acceptance boxes changed.

- S6-03: native C++ CUDA admission guard, one-device reservation, explicit GPU layer/memory budget, fail-closed startup and isolated CPU path. Actual GPU capacity/driver/inference acceptance remains pending; no acceptance boxes changed.

S2-01/S2-02/S2-07/S5-04/S5-07: retained Chat/Compare now use the
existing Python governed Gemini command API. Python-owned explicit
regeneration and read-only saved-answer comparison are shared with
the standalone Python web. The queue, caller scope and independently
verified zero-cost release policy remain authoritative. No live
provider operation or manual verification was performed.

- S4-05/S5-06: source-only forward migration, immutable pure-tool schedules with interval/webhook event IDs, pause/resume/revoke, bounded expiry and run counts, transactional job dispatch, caller ownership recheck, shared quotas and audit. Dedicated worker tick and gateway contracts wired; default off. No public anonymous webhook or arbitrary external action. UI integration follows. No acceptance boxes changed.

S2-02/S5-03/S5-05/S5-07/S6-04: shared validated Python DAG driver
for existing agent and local team execution; local durable worker
delegates to the common bounded plan service. Caller-bound context
team execution reuses explicit semantic retrieval and reauthorizes
all sources at every step, without persisting private retrieved
content. Existing local results, queue fences and synthetic mode
remain available. No hosted agent inference or acceptance claimed.

S2-01/S2-02/S2-07/S5-03/S5-05/S5-07/S6-04: retained Chat/Agents/
Agent Teams route to existing Python local execution when explicitly
enabled. Caller-scoped same-origin transport, saved run controls,
bounded durable updates and optional nonpersisted knowledge-context
team execution. Python validates terminal local result binding. No
new credential exposure, hosted execution or verification.

S2-02/S5-01/S5-05/S5-07: existing governed Gemini durable queue
supports explicit released-answer continuation and bounded staged
agent execution in Python and both web clients. Three fixed stages,
deterministic IDs, separate consent and receipt-gated dependency
release. No new database grants or automatic hosted dispatch.
No production verification or acceptance counts changed.

S2-02/S2-05/S5-01/S5-07: explicit native hosted Gemini profile
supervises the existing private Python core, direct-TLS web and
receipt-gated queue worker using isolated allowlisted environments.
Local runtime defaults remain unchanged; encrypted single-process
or same-host shared sessions are supported. No hosted provisioning,
runtime start, testing, validation or release acceptance performed.

S2-01/S2-02/S2-07: retained offline command transport now honors the
Python-primary deployment boundary. The legacy resource dispatcher is
available only in explicit non-primary mode; a disabled Python command
gate fails closed instead of selecting rollback. Disposable-only
execution safeguards remain unchanged. No verification performed.

S2-02/S2-07/S3-03/S5-07: shared bounded Python durable run event delivery for Gemini and local AI. Existing caller-scoped read handlers reauthorize each snapshot; held answers remain private. Explicit feature and stream allowlists extend both HTTP and mTLS gRPC transport. No provider dispatch, schema changes or verification performed.

S2-02/S2-07/S5-07: retained Gemini and local Chat/Agent Team run views now consume Python durable snapshots via shared same-origin, identity-bound SSE relays. Live answer release remains receipt-gated. No verification performed.

S2-02/S5-03/S5-05/S5-07: reusable caller-bound knowledge visibility service plus default-off Gemini context preview and exact digest confirmation for chat and agent drafts. Private author-owned sources only; no shared workspace content, automatic transfer or new provider permissions. Source implementation only.

- S5-07: local-only research, coding, document drafting and CSV analysis in Python and retained React clients, fixed server task directives, optional caller-visible retrieval and deterministic bounded numeric profiles. No remote research, arbitrary code execution, external publishing or hosted fallback. Source implementation only; acceptance unchanged.

S2-01/S2-02/S2-07/S5-07: Python and retained web private-context preview/confirmation screens for authorized Gemini chat and agent drafts. Exact outgoing payload and scope are visible before consent, and uncertain writes retain the original request identity. No hosted activation or verification.

- S5-02/S5-08: React exact-content document-sharing approval requests, independent review, revoke and explicit publication through the existing Python authorization boundary. No raw document disclosure to reviewers or automatic replay. Acceptance unchecked.
- S6-04/S8-02/S8-04/S8-06: caller-scoped local-model listener health over Python/Go/gRPC and both web clients; explicit integration settings without arbitrary connectors or provider fallback; encrypted-digest-bound local disposable PostgreSQL restore helper. No generation, restore, hosted change or acceptance performed.
- S7-01: Tauri bundled launcher now has explicit OS-backed file selection and bounded local text draft editing, selection and clearing, without remote filesystem IPC or automatic upload. Platform packaging, signing, persistent secure settings and runtime acceptance remain open.

## ADR-010 implementation closeout

The existing backend functionality covered by the migration branch is now routed to the Python core and worker implementations in the default launcher. Explicit rollback and browser-specific Auth/session SDK integration remain under ADR-010. Added durable receipt-gated Gemini/local event streams, explicit private-context preview/confirmation, PostgreSQL encrypted distributed web sessions, a unified Python local command dispatcher, independent HTTPS web startup, and PKCE verification resend. Existing CI verification counts are unchanged. Hosted database provisioning, authorization and independent cost evidence, runtime/feature acceptance, broader roadmap implementation, merge and deployment are separate gates. No verification is claimed for this source-only increment.

- S7-02/S7-03/S7-04: native foreground caller/run-bound SSE, bounded reconnect including accounting-pending Gemini answers, separate device-encrypted draft storage, explicit local file import and local prompt handoff. No automatic upload or mutation replay. Platform build, permissions, device and release acceptance remain open.
- S4-04/S4-05/S8-01/S8-02: transactional durable-job outbox SQL source, per-event and per-claim fencing, Go relay, Redis atomic bounded wake hints, isolated Compose/Terraform profile and CLI-only migration materializer. Supabase CLI unavailable in the execution environment; generated migration file, installation and runtime acceptance remain separate. Existing polling is unchanged. No verification performed.

S2-01/S2-02/S2-07/S5-05/S5-07: close retained Activity page and Python Agent Teams navigation/routing gaps. Reuse caller-bound Python activity and local command contracts in both web clients. Preserve existing authorization, explicit execution modes, local task behavior and versioned external endpoints. No verification performed.

- S4-04/S6-04/S8-04: optional tenant/deployment-scoped five-second Redis display-only health cache, current membership on each request, fresh bypass, expiry and live-probe fallback. No credential/authorization/dispatch/cost decision caching. Source-only; no acceptance checks.
- S6-01/S8-01: optional safe epoch resume through digest-approved weights, bounded AdamW accumulator and CPU/CUDA RNG safetensors, runtime/layout/configuration binding, deterministic data ordering, cumulative step budget, separate read-only resume mount and atomic final manifest. No training, dependency build or acceptance performed.

S2-01/S2-02/S2-03/S2-07/S8-01: complete hosted Python invitation transport and explicit runtime profile, core-only email credentials, exact HTTPS origin binding, and Python-primary retained runtime default. Local Compose and example configuration align caller-authorized read switches; mutation and live-execution gates remain explicit. Existing local manual links, browser Auth and explicit rollback are preserved. No verification or hosted activation performed.

S2-02/S2-07: preserve hosted invitation expiry, existing-membership conflict, retry throttling and confirmed or uncertain mail cleanup outcomes through the shared Python command transport. Bounded error bodies and allowlisted public messages prevent arbitrary upstream details from reaching the browser. No verification performed.

- S4-01/S4-02: Rust pure-tool listener now enforces canonical invocation UUIDs and a single monotonic deadline across partial reads, computation and writes, while preserving container isolation and the fixed allowlist. Source only; no build or security acceptance.

- S1-06/S2-02/S2-07: reconcile retained-web landing/auth implementation from #78 and #64 (remove the foundation card, responsive viewport layout, retain ThinkFrame branding, preserve browser Auth and prevent submit before hydration). #65 retry and #70 durable health source already present; #68 superseded by the current provider health implementation; #50 catalog source retained and extended by Model Hub. #27 legacy DeepSeek execution remains superseded by the single-Gemini scope. #58 hosted legacy schema grant repair remains separate until the actual legacy credential accessor privileges can be reviewed in the authorized environment. Existing tests and workflows untouched; no acceptance checks or PR merges.
- S7-01/S7-04: launcher-only OS secure appearance preferences, default-off Rust signed updater with build-time release origin/key, bounded same-origin manifest and package transfer, signed-version verification and explicit installation. Platform dependencies, real signing keys and release artifacts remain external. No tests, builds or release activation.

S2-01/S2-02/S2-07: migrate remaining primary-mode account/workspace mutation normalization into Python, retaining bounded JSON transport and existing response identity/error contracts. No verification performed.

S2-01/S2-02/S2-07: consolidate hosted and configured local avatar mutations behind the existing private Python core write gates. Retain loopback-only Python preview and browser multipart parsing; remove primary-mode TypeScript image policy. Preserve bounded error outcomes and lifecycle cleanup semantics. No verification performed.

- S3-03/S3-04/S6-02/S6-04: actual text-delta streaming through the local llama.cpp and Transformers adapters; bounded UTF-8 SSE parser, terminal token accounting, authenticated local-only core POST stream, shared admission/cancellation, HTTP and mTLS gRPC relay. No provider fallback, auto-retry, build or runtime verification.

S2-01/S2-03/S8-01: align Terraform Python web/core read and write gates, including explicitly enabled avatar mutations and local-only invitation preview. Bound retained multipart request parsing and avatar response transport while keeping image validation in Python. No Terraform plan/apply, tests, checks, hosted activation or deployment performed.

- S2-07/S3-04/S6-02: both web clients consume caller-bound local text deltas with byte/frame/sequence bounds, terminal text and token validation, explicit cancellation and no automatic replay. Saved/context/team/Gemini flows remain separate. No manual validation.
- S6-02/S7-02/S7-03/S7-04: actual native local text stream submission, sequence/workspace/request and terminal-token validation, foreground cancellation, partial-output discard, preserved synchronous and durable modes. No native build or live inference.

### Implementation-only continuation — S7-04, S8-04

Added permission-gated, generic on-device run alerts in the SwiftUI and
Compose clients, plus bounded authenticated worker metrics and a local
operator dashboard with interval-based alerts. These do not authorize
background push, hosted execution, production monitoring or deployment.
No builds, tests or manual CI inspection; verified task counts unchanged.

### Implementation-only continuation — S6-06, S7-06, S8-03

Added a separate, manual-dispatch-only artifact-build definition for all
server/runtime image families, CPU/CUDA workloads, desktop targets, iOS
simulator, Android and tracked infrastructure. Existing automatic workflows
are untouched. No execution, explicit test suite, CI inspection, signing,
publication, hardware verification or production activation was performed.
The source/checksum artifacts do not substitute for signed provenance,
security scanning or platform acceptance.

- S6-01/S6-02/S6-04/S8-01: isolated approved training-to-Transformers inference promotion, digest-bound license/data review, safe artifact copying, serving metadata checks, manifest-last publication and separate no-network container. No training, promotion, activation or acceptance performed.

### PR 90 source continuation after 03703f7

S2, S4, S5, S6, S7 and S8 source work includes Python SDK binding and local recovery, PostgreSQL delivery authorization, isolated Rust PDF extraction, local compute identity, native attachments and comparison, desktop browser storage controls and optional Compose services. The [commit and migration record](INTEGRATION_IMPLEMENTATION.md#continuation-after-03703f7) contains activation requirements. No additional acceptance checkboxes or verified counts are claimed.

[Subsequent source increments](INTEGRATION_IMPLEMENTATION.md#continuation-after-d92c96a) extend S3 through S8 with receipt-scoped Gemini stream measurements, multi-worker handover, governed sandbox continuation, CPU and GPU model inventory binding, native timing views and private Terraform service profiles. Historical verified counts remain unchanged.

[Source after 94efabb](INTEGRATION_IMPLEMENTATION.md#continuation-after-94efabb) connects the SwiftUI and Compose clients to project tasks, isolated document parsing, delivery authorization and retained Gemini history. Python and PostgreSQL changes add adaptive private-context intake and job lifetime restrictions. Platform builds and acceptance remain outstanding.

[Source after 5bafc69](INTEGRATION_IMPLEMENTATION.md#continuation-after-5bafc69) extends Python, Next, PostgreSQL and Redis workflows and adds a dedicated PyTorch and Transformers CPU speech service behind a private Unix socket. The separately contributed Codespaces and Actions changes at 164ae94 remain intact. No build or acceptance is implied.

[Source after 8950ab5](INTEGRATION_IMPLEMENTATION.md#continuation-after-8950ab5) adds private Terraform speech and browser profiles, mobile Knowledge and studio clients, billing estimates, reservation fencing and scoped intake. Existing acceptance counts remain unchanged.

[Source after 299e136](INTEGRATION_IMPLEMENTATION.md#continuation-after-299e136) extends Python, Next, PostgreSQL, SwiftUI and Compose with joined schedule inputs, admission rules, routing observations, native board collaboration and private evidence confirmation. No platform build or deployment is recorded.

[Source after 1bf0620](INTEGRATION_IMPLEMENTATION.md#continuation-after-1bf0620) adds Rust-isolated English OCR, Python structural scheduling, browser media composition, SwiftUI and Compose template and schedule management. Activation and acceptance remain separate.

[Source after 36d7cf5](INTEGRATION_IMPLEMENTATION.md#continuation-after-36d7cf5) includes dedicated production Terraform, scoped Go and gRPC workspace reads, encrypted browser archives and Crossref citations across Python, Next, SwiftUI and Compose. Existing CI and acceptance counts remain unchanged.

### Implementation evidence after cf10913

- S2-05 through S2-07 and S5-01, S5-04, S5-05 cover scoped Gemini context, released comparisons, adaptive intake, specialist reservations, delegation and scan preview in ae4d0dc, 3982a96, 0e4b03c, fbe0d5c and aee377c.
- S3-02, S4-01, S5-07, S5-08 and S8-01 through S8-02 cover the Rust parser, on-device MP3 worker, ORCID broker and gated ingress in ae4d0dc, 84e9838 and add421b.
- S7-02 through S7-04 include new mobile objective limits, DOI selection, role editing and internal reporting in fbe0d5c, 2e7cd5c and 8e94ab8.

[Source and activation requirements](INTEGRATION_IMPLEMENTATION.md#continuation-after-cf10913). Verification counts remain unchanged.

### Additional source evidence · 2026-12-14

S4-05 and S5-06/07 include mixed PDF page OCR and PostgreSQL recovery of pure nodes (1d04a55, 4edc08e). S7-02/03/04 include SwiftUI and Compose activity, schedule halt and local media editing (4da6d0d, 8a4cca5, b41b93a). S8-01/02/06 include the worker rollout setting and paired backup tooling (4edc08e, a24a3c0). [Activation dependencies](INTEGRATION_IMPLEMENTATION.md#workflow-migration-order) remain open. These additions do not establish acceptance.

See [the latest integration record](INTEGRATION_IMPLEMENTATION.md#continuation-after-da74a5f) for CUDA UUID binding, partial PyTorch fine-tuning, consumer and worker deployment order, durable Rust grants, schedule receipts and mobile Knowledge import. No platform acceptance is recorded.

S4-05, S5-06 and S5-07 include comparable Gemini evidence, explicit task joins and local sibling recovery. S7-02/03/04 include native video extraction, objective consent and capacity readers. S8-01/02/06 add optional private timer telemetry. See [source references and reader order](INTEGRATION_IMPLEMENTATION.md#continuation-after-9b7b6d4). Acceptance remains open.

[Source after e13836a](INTEGRATION_IMPLEMENTATION.md#continuation-after-e13836a) covers private Gemini dispatch, scoped pgvector retrieval, Python media and project interfaces, DataCite grants, native selectors and local TLS. Two further SQL files are prepared through 20261214010000. External acceptance remains open.

[Source after c930df4](INTEGRATION_IMPLEMENTATION.md#continuation-after-c930df4) adds Python approval controls, an opt-in Terraform consumer and private SQL ranking (20261214011000). No acceptance or infrastructure activation is recorded.

### Source continuation — ORCID public works pagination · 2026-12-14

S3-02/S5-08/S7-02/S7-03/S8-01: add ORCID public works pagination across the Python broker, Next.js BFF, SwiftUI and Compose selectors. The one-use HMAC cursor ledger is bound to actor, workspace, identity revision and public snapshot; file-backed signing remains fail-closed. The forward migration is prepared only. No tests, builds, CI inspection, native platform acceptance or hosted migration apply were performed. Existing verified task counts remain unchanged.

### Source continuation — bounded hosted adaptive delegation · 2026-12-14

S5-06/S5-07: hosted Gemini objective plans can now accept one nested dependent specialist and a maximum of three child slots, with explicit caller advancement. Assignment validation rejects duplicate work and constrains model-generated task text to the original objective and permissions. The existing serialized actor/workspace admission, child cap, provider consent and receipt gates remain unchanged. No tests, builds, CI inspection, migration apply or runtime acceptance were performed; verified counts remain unchanged.

### Source continuation — hosted objective plan revisions · 2026-12-14

S5-06/S5-07: the optional hosted plan ledger stores validated objective manifests, bounded specialist graphs and optimistic revisions independently of the planner answer. The ledger is bound to the root durable job and deletes with that job; it does not become a second execution ledger. The feature flag is default-off and migration 20261214013000 is prepared only. No tests, builds, CI inspection, migration apply or runtime acceptance were performed. Verified counts remain unchanged.

### Source continuation — AAI-06 durable authorization and external effects · 2026-12-14

S4/S5/S7/S8: bind a one-use durable local inspection to the first authorized active task and exact source bytes; require worker fencing, atomic dispatch, and separate revocation. The existing artifact ledger now supports local objective/task-bound export approval and separately authenticated offline receiver receipts with no replay. Python, Rust, web and both native clients carry these source contracts. Prepared migrations 20261214014000 and 20261214015000 remain unapplied; receiver receipt trust material and the destination protocol require operator setup. ORCID source and cursor migration were restored from the previous source commit. Verified task counts and acceptance remain unchanged. No validation commands or hosted changes were performed.

### Source continuation — hosted plan integrity and retained lineage · 2026-12-14

S5-06/S5-07/S7-02/S7-03: b16be3e prepares 20261214016000 and 20261214017000, repairs plan integrity against the durable root, binds each independently consented child to root/role/task/source/output ceiling, protects dispatch against unavailable evidence, and exposes metadata-only recovery after root expiry and explicit exact-group forget in Next, Python, SwiftUI and Compose. Old serialized admission remains unchanged; no concurrent hosted activation. The plan ledger remains opt-in. Both SQL files are prepared only. No acceptance checks were run; verified counts remain unchanged.

### Source continuation — independent hosted effect policy · 2026-12-14

S3/S5/S7: c12228c adds 20261214018000, operator-only time-limited capacity policy over provider, model, workspace, user and account, exact consent binding at submit, serialized quota-claim and fenced dispatch checks, and caller-scoped policy/uncertain-effect counters via the existing Go/gRPC route in Python, Next, SwiftUI and Compose. Capacity policy defaults off; current single-flight admission remains in force. No migration apply, operator activation, deployment, testing or acceptance was performed.

### Hosted effect consent and bounded sibling admission · 2026-12-14

Source now enforces exact user consent at submission and effect dispatch, independent provider/model/workspace/user quotas, operator-only capacity limits, and a default-off two-sibling batch with separate per-child consent and durable lineage. Normal one-in-flight admission remains unchanged. No migrations, tests, builds, CI or runtime acceptance were performed. Next source unit: append-only per-node pure-tool grants for interleaved local model/tool DAG execution.

### AAI-06/08 explicit local model/tool graph clients · 2026-12-14

S4/S5/S7: Explicit human-authored local model/tool graphs now have up to three prerequisite nodes plus synthesis, per-task one-use pure-tool permissions over the original input, fenced dispatch and durable receipt recovery, and individual revocation in Next.js, Python web, SwiftUI and Compose. Migration 20261214021000 is prepared only; acceptance and broader external effects remain open. Source commits 73c40f1, b7ea4d1, cf216bc, 9170781 and 2696b54. No checks or migration application performed; verified counts unchanged.

### AAI-06 concrete external effects · 2026-12-14

S4/S5/S7/S8: Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only. Source commits 500bff6, d0774a5, ccf6416 and 04e1e98. The receiver is separately operated and does not receive a database login. No validation commands, migration application or activation performed; verified counts unchanged. See [receiver protocol](../architecture/EXTERNAL_ACTION_RECEIVERS.md).

### AAI-04/07 shared hosted accounting · 2026-12-14

S4/S5/S7: Shared hosted input and total-token ceilings are anchored to the original root reservation and the existing bounded call count. Claim and fenced dispatch charge all unsettled reservations at their full bounds; only matching independent zero-cost receipts release unused capacity. Clients expose charged, verified and unsettled usage; a blocked budget prevents new dispatch. A pair that exceeds the budget can fall back to an individually affordable child with its own consent. Source 38e5bf4 and 0c82601; migration 23000 prepared only. The root-derived ceiling is not yet user-configurable. Cross-account capacity, deeper delegation and retention-aware recovery remain open. No verification, migration application or activation performed; verified counts unchanged.

### AAI-05/07/08 mixed specialists and retained recovery · 2026-12-14

Explicit mixed graphs can now send only saved model assignments to the existing opt-in distributed specialist workers, preserving the root fence, role/dependency checks and per-node output ceilings. Tool grants stay on the coordinator. Combined receipt recovery does not advance the wave revision until model adoption and tool observation finish. Separately retained, independently released hosted answers can be selected from the objective recovery view for a new local team run, with exact excerpt/receipt preview and fresh digest-bound consent. Source rows are locked and rechecked at local enqueue. No expired root is reconstructed, no hosted request is replayed, and the separate local copy has independent retention. Next.js, Python web, SwiftUI and Compose expose the copy workflow. Source cb8d667, 572a70c, 2ff2dc8; migrations 24000/25000 prepared only. The existing local model and optional specialist deployment remain unchanged. This does not broaden hosted parallel scheduling or permit a replay. Verified counts unchanged; no operational acceptance performed.

### Independent sibling headroom · 2026-12-14

S4/S5: Optional two-sibling admission now checks actual headroom across the five independent scopes, including queued/running work and unresolved claims without double-counting request IDs. It rechecks under the serialized policy write in the same enqueue transaction; later claims still independently enforce quota, consent, lease and budget. Ordinary single-flight admission remains unchanged. Source 3b10072 and f9d1a53. Existing migration history preserved; no application or verification performed.

### Scheduled outcome conditions · 2026-12-14

S5/S6/S7: Scheduled branches support a human-authored complete/partial condition on the primary retained local objective. The worker uses durable finish reason and incomplete-task metadata, not model-written instructions; an unmet condition records condition_skipped without creating work. Existing join, eight-node, authorization, retention, quota and cancellation bounds remain. The Next editor and JSON-based Python and native review surfaces carry the condition. Source 8ed4138. No validation or activation; verified counts unchanged.

### Phase 16/17 formats and shared ceilings · 2026-12-14

S4/S5/S6/S7/S8: Private media now accepts BMP, AIFF PCM and compatible ISO-BMFF MOV, using the original private slot, actor/workspace, storage-version and backup boundaries. Web and native editors can produce PNG from supported BMP/MOV decoders; AIFF is available for private upload/download and speech recognition, not the existing WAV clip editor. Offline speech accepts uncompressed 8/16/24/32-bit PCM WAV or AIFF, mono/stereo, 8–48 kHz, 0.25–20 seconds and at most 4 MiB. The original bounded speech job, source checks, consent, cancel, erase and retention remain. Optional caller-selected aggregate hosted input and total-token ceilings are now bound to the immutable root manifest, preflighted against current token evidence and independently enforced by the existing shared-budget claim and dispatch barriers. These caps only narrow the original envelope; unresolved charges remain conservative, and local recovery is separately authorized. Next.js, Python web, SwiftUI and Compose expose the limits for new objectives. Older root manifests remain unchanged. Source 7f7d14a, 15a358a and 6a4bff8. Migrations 28000 and 29000 prepared only. Hardware, codec and runtime acceptance remain open. Hosted media generation remains disabled; no independently approved strict-free media profile has been established. Verified counts unchanged; no validation or activation performed.

### Registered local identity and accelerator admission · 2026-12-14

S4/S5/S6/S7/S8: Durable local workers now persist the registered artifact digest, immutable inventory digest and revision, engine, exact CPU/CUDA identity and profile output limit before first inference. A resumed objective must use the identical route; specialist reservation is restricted to the matching deployment and dispatch rechecks the root lease, exact specialist claim, live context and registered listener after waiting for capacity. Historical unbound work cannot be represented as a newly registered route. The registered llama.cpp/Transformers aliases encode device and artifact identity; registered CUDA additionally requires the same host GPU lease file and the approved physical UUID. The existing CPU service and explicitly unregistered legacy mode remain available. This is process admission, not hard VRAM partitioning. Local direct streams pin the route across planning and synthesis. Web, Python web and native saved-run views expose the bound identity. Upgrade registry-enabled listeners, readers and workers together; in-flight old registered work must drain before upgrade. This does not enable additional hosted calls, parallel arbitrary model selection or automatic context transfer. Source 45b1043 and bd569a4; migrations 30000/31000 prepared only. Verified counts unchanged. No testing, activation or hardware acceptance.

### Private rendering and registered local claim selection · 2026-12-14

S4/S5/S6/S7/S8: Reviewed local procedural graphics and melodies now have a dedicated private durable render operation on the existing workflow queue and Rust sandbox. The bounded renderer creates 128×128 indexed BMP or up to two seconds of 8-bit 8 kHz PCM WAV. Each submission requires explicit consent; the exact immutable design, actor/workspace, cancellation, fenced pure checkpoint recovery and private digest-validated artifact receipt are preserved. History omits artifact bytes, exact read allows export, erase removes design and result and the worker cleans expired records after 24 hours. Next, Python web, SwiftUI and Compose expose JSON design presets, submit, refresh, cancel, erase and download. Exported copies may be independently uploaded using existing private media. This is deterministic local generation, not neural image/audio/video synthesis or a hosted media adapter. Registered local durable workers now inspect the pinned inventory and ready listener before claiming. The existing shared lease transition filters by approved workspace, output capacity, retained exact model/device route and first-attempt eligibility. It binds the registered route atomically with the claim; legacy workers cannot take already registered jobs. No new queue or hosted transfer is introduced. An offline operator utility prepares promotion and rollback handoffs for two approved Transformers bundles, verifies both model and registry manifests, requires digest-pinned exact transition approval, restricts the device and grants, and writes a new private selection.env plus a final receipt with activated:false. It does not activate, restart, train, download or overwrite artifacts. Source c370ee4, da8d9ff, c605cce, 846a398, 9201899. Migrations 32000 and 33000 prepared only. Verification counts unchanged. Hardware, generated artifact acceptance and rollout remain unverified. No tests, builds, lint, manual CI, merge, deployment, hosted migration, production writes or paid activation.

### Route and media source increments

S1 preserves the existing PR. S2–S5 extend Python policy, Go and gRPC ingress, Redis wakeups and the existing adaptive queues. S6 adds lease-based device selection and isolated PyTorch media generation. S7 extends SwiftUI, Compose and shared desktop surfaces. S8 adds Docker and Terraform profiles and metrics. See [commit evidence](INTEGRATION_IMPLEMENTATION.md#route-and-media-checkpoint). No change to verified counts or sprint acceptance.

### Shared route and administration changes

S2–S5 include the Python policy, gateway, Rust parser and shared PostgreSQL route allocations. S6–S7 include local deployment handoffs and native review. S8 includes billing gates and [offline migration staging](INTEGRATION_IMPLEMENTATION.md#shared-route-checkpoint). Prior sprint acceptance remains unchanged.

### Private vision and route cancellation

S2 and S5–S8 add shared stop, offline BLIP sampling, approved GPU routing and native private results. See the [checkpoint](INTEGRATION_IMPLEMENTATION.md#private-vision-checkpoint). No acceptance changes.

### Reviewed workflow release and compute history

Phases 13–14 and 19–21, AAI-04/06–09 and sprints 2, 4–8 include occurrence-level review, delayed release and retained slot reports. See [source and outstanding work](INTEGRATION_IMPLEMENTATION.md#workflow-and-capacity-checkpoint). No new acceptance evidence.

### Native desktop workspace

Phase 20, AAI-08/09 and S7 now include independent Tauri session management, route consent and activity controls. The remote workspace retains its isolated webview. See [implementation and remaining parity](INTEGRATION_IMPLEMENTATION.md#desktop-bridge-checkpoint). No platform acceptance recorded.

### Reviewed conversation transfers

Phases 06, 08, 09 and 20, AAI-02/06/08 and S2/S5/S7 include reviewed follow-ups in five clients. The existing queue, consent and receipt gates still apply. [Source and remaining work](INTEGRATION_IMPLEMENTATION.md#reviewed-conversation-checkpoint). Runtime acceptance pending.

### Loaded context and released evidence

Phases 06, 09, 13, 17 and 20, AAI-03/04/05/06/07/08 and S2/S5/S6/S7 now include context-bound local selection, reviewed inventory changes and local synthesis of retained sibling outputs. [Commit evidence and open work](INTEGRATION_IMPLEMENTATION.md#model-lifecycle-and-synthesis-checkpoint). No runtime acceptance recorded.

### Private media operations

Phases 12, 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 include scoped offline processing, source receipts and retained visual answer search in five clients. [Source records and open work](INTEGRATION_IMPLEMENTATION.md#private-processing-checkpoint). No runtime acceptance recorded.

## Registered loaded-context binding · 2026-12-14

Source commits `70f394e65e859d59349e7ad1b50cdfd28a8c04db` and `419816f078cddd2efcd8638647b165eef3cbadac`. AAI-03/04/05/07/08/09. Runtime profiles and exact input reservations extend the existing 49000 registry. Forward migration 20261214055000_context_profile_binding.sql is prepared. Updated local_run_worker.py, specialist_worker.py, hybrid_routes.py and all five route previews, including Next.js, Python web, desktop, SwiftUI and Compose. No validation or activation performed. The original remote head did not contain migration 54000 or the documented composite-media code; the missing media source is not complete. Existing 4,096 platform ceiling remains.

## Private media restoration and timed captions · 2026-12-14

Source commits `6f26e1b3fd13d24f61368e4868a1fc3295f06b19` and `d18e09275fa6303865586cc6bf1e28f1e622662b` supersede the earlier missing-media checkpoint. The existing 54000 migration name is now present on the remote integration branch; 56000 extends its source-bound ledger with SRT/VTT artifacts. Approved workspace-bound BLIP plus CPU speech routes combine bounded sampled-frame evidence, local transcription and optional private subtitle sidecars. Independent source versions and digests fence publication. Supported private media now includes FLAC, Ogg, M4A and Matroska, in addition to the earlier formats. Fixed offline audio presets add denoise, speech filtering, leading-silence removal and a three-second clip. The existing imageio-ffmpeg 0.6.0 pin is retained for the neural image and added to speech inference; no unapproved models were downloaded. Caption-only routes use a registered CPU recognizer's emitted CTC word offsets and actual convolutional stride, group bounded monotonic cues, and fail closed when offsets are unavailable. These are decoded-audio-relative timings, not verified dialogue or a guarantee of alignment to every container's video timeline. The five clients can select caption sidecars and preview/export receipt-verified SRT/VTT artifacts; source and output remain private with the existing expiry and erasure controls. Phases 16, 17 and 20, AAI-06/07/08 and S2/S6/S7 remain In Progress. No runtime validation, tests, CI inspection, hosted migration, deployment or activation performed. Next: automatic reviewed mixed-model graph scheduling; full timeline/long-file media processing and hardware/runtime acceptance remain open.

## Reviewed mixed-model objective graph · 2026-12-14

Source commit `0ce19ac7ccac26993da8a8f160b45282b7a9b45f` and prepared migration `20261214057000_reviewed_route_graph.sql` extend the existing route roots and legs. A reviewed local planner run produces a strictly validated JSON plan of one to three independent text specialists and one local final synthesis. The exact retained planner-release digest binds the plan. Each branch uses the existing credential, model, context, quota, output, shared-budget, lease and consent checks; the graph grants no authority, reserves nothing when read/bound, cannot add unreviewed branches, and never sends unrelated plan text to Gemini. Atomic per-node admission allows each node once and requires current released dependencies; local fan-in waits for all branch releases and retains transitive source authorization. Next.js, Python web, Tauri, SwiftUI and Compose can draft/review/bind the plan, refresh its durable node state and preview/approve a ready node. Local-only plans reject Gemini assignments. Failure/expiry/erasure leaves the affected graph unavailable or blocked; no automatic uncertain replay or automatic provider transfer. The current graph shape is deliberately bounded fan-out/fan-in, not arbitrary mixed DAGs, automatic dispatch without approval, general tool/media-node graphs or adaptive replanning of failed branches. AAI-03/04/05/07/08/09 and Phases 10/13/17/20 remain in progress. Runtime, model output compatibility, migration replay and client acceptance remain unverified under implementation-only scope.

### Provider readiness, measured hardware and temporal evidence (2026-12-14)

Implementation-only source increments: `6a9f72c01067cd7b6eb9f17bae3978e41f8a7aef` adds forward migration `20261214058000_provider_readiness_metrics.sql` and extends Gemini worker/pressure observations and the private operations dashboard with current credential and worker binding, independent account/free-model/billing/health evidence, and provider/model/user/workspace request and token window headroom. Absent, stale or incomplete evidence is unavailable; metrics do not authorize or dispatch inference. `18df720869accdfab83825b10b942e51bcf409b2` adds the optional authenticated loopback host exporter (8067) for measured CPU activity, memory and visible NVIDIA device utilization/VRAM, with no tenant or device UUID labels. The systemd service requires operator-configured credentials, host driver access and explicit activation; select `hardware` in the operations dashboard worker list. Measured values are distinct from allocation reservations.

`473212705b4ebd15a573fbdf716b774a1cfb22dd` adds decoder-observed frame presentation timestamps and bounded ordered visual samples, optional real tokenizer language metadata, and audio PTS association only when the resampled PCM clock and contiguous decoded sample count are verified. Subtitle sidecar alignment remains explicitly unverified; repeated sampled answers are not continuous scene recognition. Existing source, output, speech deployment and processor digests, 4 MiB input/20-second audio limits, private receipts and cancellation boundaries remain. Re-registration of the changed approved codec artifact is required for activation; no model or service was activated. Caption revision editing, broader mixed graph scheduling/recovery, complete compute/governance accounting and other outstanding phase source work remain open. No validation, migration replay, CI inspection, deployment or hosted calls were performed.

## Exact loaded-tokenizer route preview · 2026-12-14

Registered local route previews now obtain exact non-generative chat-template token counts from the loaded llama.cpp or Transformers listener. The exact route and full context profile are rechecked around tokenization; unavailable counts block eligibility instead of falling back to a byte estimate. This improves route selection but does not replace exact dispatch-time accounting for later planner, knowledge, tool and specialist prompts. Phase 17 and AAI-03/04/07 remain In Progress.


## Exact local prompt accounting · 2026-12-14

Implementation commit `3645cd2d67e98cf1240ae602bab687e23d13a91f` adds exact local prompt measurement at the final serialized-message boundary. The loaded llama.cpp or Transformers listener's non-generative input-token endpoint measures the complete system/user message array using the same configured chat template as generation. The measurement includes a digest of the exact serialized completion payload, registered route, artifact/inventory revision, device identity and full loaded context profile. Dispatch repeats the count and rejects any changed payload, route or profile before generation. Planner, each model specialist, direct answer and final synthesis receive independent measurements; streamed synthesis is checked against the same measurement. Knowledge selection now measures the full composed prompt for each candidate excerpt and retains only excerpts that fit the actual loaded context; it does not use byte estimates as token counts. The route preview digest includes its exact input bound and explicitly labels that preview as objective-only, not a guarantee for later planner/evidence prompts.

Forward migration `20261214060000_local_prompt_token_reservations.sql` adds private, RLS-protected, immutable per-node input/output reservations over the existing local objective and route-root ledgers. Reservation admission is transactional, bound to actor/workspace, objective/root, worker/fence, route and context profile, and rejects changed retries. Reservations are conservative across interrupted attempts; no ambiguous generation is replayed or refunded. Existing 5,120 local-output route-tree ceiling remains authoritative; the additional local prompt ledger separately caps aggregate input and output. The migration is prepared only and has not been applied.

Changed source: `apps/core-api/local_inference.py`, `local_agent.py`, `local_run_worker.py`, `local_token_stream.py`, `local_api.py`, `hybrid_routes.py`, and the new migration. This is an implementation increment, not proof of runtime acceptance. The local durable reservation path is currently bound to registered local deployments; legacy unregistered paths still receive exact per-call tokenizer/context checks but do not receive the new durable per-objective reservation ledger. Distributed specialist replies are checked against the coordinator's measured prompt count, while a separate specialist-side durable reservation and exact digest handoff remain follow-up work. Tool nodes are non-model operations and do not reserve model tokens. Gemini retains its existing model-derived input upper-bound and quota reservation contract; exact provider tokenization of the final hosted wire payload is not claimed. All route previews remain non-executing. No tests, builds, formatting, lint, type checks, CI inspection, database replay, hosted migration, deployment or activation were performed. AAI-03/04/05/07/08/09 and Phases 08/10/12/13/17/20 remain in progress.


## Exact provider evidence and local reservation lifecycle · 2026-12-14

Prepared forward migration `20261214062000_gemini_token_count_evidence.sql` attaches immutable Gemini count evidence and count-vs-actual-input reconciliation fields to the existing quota reservation row. The live worker records exact text-only `models.countTokens` evidence or explicit unavailable status before the effect barrier. Count evidence is not an execution grant, usage receipt or zero-cost proof. Unsupported media/tool request shapes retain conservative upper-bound reservations. Coordinator-side registered local calls now execute the existing durable dispatch, settle and uncertain transitions; the coordinator reads and reconciles the existing root budget across resumed work and distributed specialists without double-reserving specialist model calls. Source commits: `9cc140abf61f03198396badd3117800e1db00004`, `eb213d5c3a86105d05b4d9d3af6dd076688cf233`, `77836d66e0dca57dae80f94db098161d9c242d54`. Prepared migration is not applied. Runtime acceptance remains pending; no tests, builds, type checks, lint, formatting, CI inspection or database replay were performed. Adaptive arbitrary mixed DAG scheduling, remaining media, compute, enterprise, integrations, native parity and infrastructure source gaps remain open.


## Bounded dependency-aware mixed route graph · 2026-12-14

Prepared migration `20261214063000_adaptive_route_dependencies.sql` extends the existing reviewed local/Gemini route graph with topologically ordered dependencies for up to three model nodes and readiness based on released predecessor receipts. It reuses the existing route roots/legs, per-node consent, payload binding, quotas, shared budgets and dispatch authorization. It remains a bounded DAG increment, not arbitrary mixed execution or automatic recovery. Migration is not applied and runtime acceptance remains pending.


Graph refinement: the prepared `20261214063000_adaptive_route_dependencies.sql` migration supports a topologically ordered bounded DAG with independent or single-predecessor model nodes and fan-in over terminal dependencies. Mixed sequential chains and independent branches are supported in the existing route ledger; arbitrary intermediate multi-parent joins and conditional/tool/knowledge/media nodes remain incomplete. Not applied or runtime-verified.

## Source continuation — adaptive graph operation parity · 2026-12-15

Python core now separates workflow/knowledge execution availability from the isolated Rust pure-tool runtime. Knowledge graph jobs reuse the existing fenced workflow worker and SQL retrieval; pure Rust tools check runtime availability immediately before execution. Registered neural media operations retain the existing neural worker and private artifact lifecycle.

Next.js, Python-rendered web, Tauri, SwiftUI and Jetpack Compose now implement the reviewed media route/source/caption selection and exact approval flow. Existing Rust/Tauri, SwiftUI and Compose architecture is retained; no web-only substitute was introduced.

Sprint 5 (AI intelligence engine) and Sprint 7 (native applications) receive additional source implementation but remain incomplete. General autonomous advancement of already-authorized graph nodes, immutable adaptive revisions, replan/reassignment, long-form media, compute accounting, enterprise, marketplace/integrations and infrastructure remain open. No sprint is marked complete by this increment. No tests, builds, lint, formatting, type checks, database replay, CI inspection or runtime acceptance were performed.

## Graph cancellation continuation — 2026-12-15

The Python/FastAPI backend exposes graph node and dependent-branch cancellation through the existing PostgreSQL durable-job cancellation RPC. Next.js, Python-rendered web, Tauri, SwiftUI and Jetpack Compose provide explicit confirmation and receipt display. The existing worker effect barrier, fencing and reconciliation-required state remain authoritative. No new cancellation queue or schema was added.

Sprint 5 and Sprint 7 receive additional source integration but remain incomplete. No runtime acceptance or verification was performed.


## Retained graph authorization clients · 2026-12-15

Source implementation continues from confirmed PR #90 head `611196c0732a79f7cd5a8dbc2c1abf015b3cd4e4`; that commit's Next.js controls, exact manual decision binding and Redis worker wakeup are preserved. Python compatibility forms, the Rust-owned Tauri API bridge, SwiftUI and Jetpack Compose now expose explicit per-node fixed-input pure-tool/knowledge authorization and revocation. Requests retain caller, workspace, root, node, exact graph digest and explicit consent. The API checks node-specific RPC receipts and returns a freshly read graph. Clients display server authorization/execution states and reject stale workspace/session responses. Manual tool/media approval keeps the original reviewed payload and operation decision.

Applicable scope: AAI-06/08/09, Phases 11/13/20; S5-02/S5-05 and S7-01/S7-02/S7-03/S7-04. Next.js remains the only product web frontend; Python-rendered forms remain an explicitly selected compatibility surface. The existing SQL authorization functions and durable controller are reused. No migration is added by this client unit.

Source behavior and remaining boundaries are recorded in [graph continuation](GRAPH_OPERATION_CONTINUATION.md). Automatic operation-specific media/local/Gemini advancement, cancellation of unadmitted authorized descendants, fair bounded controller scans, immutable adaptive revisions, resource accounting and broader phase/stack work remain incomplete. No phase or sprint is marked complete. Runtime acceptance, external activation and production deployment remain separate pending activities. No tests, validation builds, lint, formatting checks, type checks, browser/database validation, migration replay or manual CI inspection/triggering were performed.


## Atomic graph cancellation and fair continuation · 2026-12-15

Source checkpoint: retained-client controls confirmed at `158cd67c422783c53103439e66d70afa788f45fc` (same tree as local `92557caaf77dfd0c3390e2decdfadd7b9fcfc22b`). Prepared `20261215000500_graph_control_lifecycle.sql` adds atomic cancellation of admitted and unadmitted nodes, append-only cancellation identity, cancellation-aware grants/dispatch, fair bounded controller polling, actual workflow resource blockers and private budget projection. All retained clients expose unadmitted cancellation; revocation is operation-neutral. The existing queue, workers and authorization RPCs remain authoritative.

See [the current implementation checkpoint](INTEGRATION_IMPLEMENTATION.md) for exact files, boundaries and delivery details. Source implementation of this unit is complete; runtime acceptance remains pending. No tests, builds, lint, type/format checks, browser/database validation, migration replay or manual CI operations were run. Broader phases, AAI requirements and technology sprints remain incomplete. Continue with typed media/model grants and existing-worker automatic advancement; no historical SQL or staging identity was rewritten.

## Exact grants, adaptive revisions and resources · 2026-12-15

The current source continuation adds independently bound media/local/Gemini grants, existing-worker automatic advancement, immutable caption edits, bounded adaptive revision proposals/acceptance, and root resource reporting/configuration. It preserves the existing controller, queues, receipts, strict-free Gemini policy, independent context-transfer consent and owner-approved Next.js frontend. A grant receipt is distinct from job admission. Changed payloads require renewed exact approval; uncertain hosted effects are not replayed.

The preceding cancellation/fairness unit is confirmed remotely at `05b12748dfd3fc5df46a7ad8e9a1f0af6cea78da`, equivalent to preserved local checkpoint `1f1047a6658bf8789cfc0b8c91ecd4b017503b88`. Prepared migrations15000600–15001200 extend existing contracts without changing original SQL. This checkpoint supersedes earlier statements that operation-specific grants, caption edit history and bounded graph revisions have no implementation.

No entire phase, AAI follow-up or technology sprint is marked complete. Runtime acceptance, external activation, platform builds and production deployment remain pending. No tests, verification builds, lint/format/type checks, browser/database validation, migration replay or manual CI operations were performed.

See [the exact operation and resource contracts](GRAPH_AUTHORIZATION_AND_RESOURCES.md) for implemented behavior, units, bounds and remaining source work. Continue with bounded long-form media, caption alignment/regeneration, remaining model/GPU lifecycle, integrations/marketplace/enterprise gaps and native/operational parity.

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

### Confirmed continuation — workspace audit category parity, 2026-12-15

Remote PR #90 source commit `63ac6e02adc0f8a44792eb2f33fdca30f44874a5` (parent `96b52af6b32e39e4a6999b2883134edbb732ce1b`) adds scoped exact category filtering to the existing Python workspace audit endpoint, Next.js activity page/BFF, Tauri/Rust, SwiftUI and Compose. Existing workspace RLS, current owner/admin checks, category-bound paging and reviewed native export remain authoritative. See `docs/migration/NATIVE_AUDIT_ACTIVITY.md` and the integration implementation record for the changed files. No new migration, producer, permission, activation or runtime acceptance. Graph authorization/revision event production, broader audit reconciliation and the remaining roadmap work stay open. The previous prepared entitlement commit `5bbf72688c5699e587cc6305621d2d922b6513ae` was recovered at `2d0c9a32fbdcf46c9154da9985dc4c8171015d22`; knowledge/semantic worker source is confirmed at `d28c2624db6706ead719a733220b7945222c6179`; exact local planning at `96b52af6b32e39e4a6999b2883134edbb732ce1b`. Preserve all earlier migrations and concurrent work. No validation, CI inspection, migration application or deployment performed.

### Local recovery-status projection — 2026-12-15

Extend `infra/backup/backup_catalog.py` with an operator-invoked `recovery-status DIRECTORY [--limit 1..128] [--approved-sha256 DIGEST]` command. It reads the existing bounded catalog inventory under the catalog lock, distinguishes immutable catalog evidence, local member presence/size, invalid catalogs, unsealed ciphertext, incomplete temporary entries, historical archive receipts and interrupted retention intents. Optional exact digest selection measures only the selected local ciphertext and reports nonzero exit on missing/failed verification. No network, decryption, database access, restore, deletion, retention replay or service activation. The report labels source context operator-declared, never treats size checks as integrity proof or historical receipts as current remote durability, and leaves recovery approval and managed-platform acceptance separate. Scope: Phase 21 / AAI-09 / operational source; broad source and runtime acceptance remain open. `infra/backup/README.md`, `docs/operations/BACKUP_RECOVERY_RUNBOOK.md` and `docs/migration/BACKUP_RECOVERY_SOURCE.md` document the existing catalog extension. No command, backup, restore, migration or validation was executed.

## Confirmed continuation checkpoint · 2026-12-15

PR #90 remote source HEAD was independently read as `b43717eb69f8755661f24ec78b2b8adf6a711727`, tree `eb8f69c3ab4e8f32ab4e7aa663aedc3b31d7ee59`. The recovery-status source unit adds no migration. Entitlement recovery `2d0c9a32fbdcf46c9154da9985dc4c8171015d22`, semantic worker fencing `d28c2624db6706ead719a733220b7945222c6179`, local planning `96b52af6b32e39e4a6999b2883134edbb732ce1b`, workspace audit filters `63ac6e02adc0f8a44792eb2f33fdca30f44874a5` and audit documentation `816a74666f87a7226a9adf048c0e1d8fd154a781` remain ancestors. Preserve all concurrent work. Source gaps: streamed PCM026 and graph outcome/recovery027 (separate recorded continuation units), graph authorization/revision audit-event production and the outstanding broader phase/AAI/technology requirements. Do not allocate conflicting migration identities, interpret prior source as runtime acceptance, or reconstruct erased data. Runtime, external dependencies, activation and production deployment remain independently pending. No prohibited validation, CI inspection, migrations or operational actions occurred.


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

## Unit 036 · failure-aware adaptive graph recovery

Source: `apps/core-api/graph_adaptation.py`. Applies to Phase 13/17/21, AAI-04/05/09 and S5-05/S6-01. The existing durable graph observer uses terminal error evidence before generic node-state labels, distinguishes quota/budget exhaustion and dependency failures, and avoids replacing a descendant with the same failed prerequisite. Local replacement proposals preserve other pending local output ceilings, can reduce only the replacement's output ceiling, and select larger known context capacity for explicit local context overflow (or a different registered model if the previous capacity is unknown). Candidate device identities are required and independent placements are preferred. PostgreSQL remains authoritative; suggestions neither reserve resources nor grant execution. Exact review, measurement, entitlement, fencing and revision activation still apply. No migration or client contract change. Source only; runtime acceptance remains pending. No tests, validation commands, CI inspection, activation or deployment performed. Unit 035 and all existing migration history remain unchanged.


## Unit 037 · uncertain graph admission and checkpoint acknowledgements

Source: `apps/core-api/workflow_runtime.py`. Applies to Phases 05/13/14/21, AAI-05/09 and S5-05/S5-06. The existing workflow controller now preserves the authoritative lease on invalid or malformed acknowledgements of graph admission and checkpoint writes, rather than classifying a potentially committed transaction as a definite failure. Invalid read-only checkpoint snapshots still fail closed. A confirmed nonempty graph admission sends the existing optional, payload-free Redis wake hint; PostgreSQL claim, fencing, authorization and resource checks remain authoritative. No new RPC, migration, external service, grant or client contract. Existing recovery and checkpoint policies remain in force. Source implementation only; runtime acceptance remains pending. No tests, validation commands, CI inspection, activation or deployment performed.


## Unit 038 · shared LangGraph workflow wave coordination

Sources: `apps/core-api/workflow_runtime.py`, `apps/core-api/agent_graph.py`, `scripts/start_thinkframe.py`, `scripts/runtime_profiles.py`, `compose.workflows.yaml`, `.env.example`, and `infra/terraform/local/{main.tf,variables.tf,README.md}`. Applies to Phases 05/13/14/21, AAI-02/05/09 and S5-05/S5-06/S8-01/S8-02. The existing bounded agent graph driver coordinates the workflow worker's dependency-ready waves, including internal graph advancement; existing per-node execution, two-wide concurrency, cancellation, authorization, checkpoint and unknown-acknowledgement logic remain authoritative. Only an integer progress count enters LangGraph state. The driver rejects noninteger progress, does not retry effects or fall back after an enabled driver fails. Default behavior remains the custom Python loop. Independent opt-in: launcher `--workflows --workflow-langgraph` with the existing pinned LangGraph dependency installed, Compose `THINKFRAME_WORKFLOW_LANGGRAPH_ENABLED=true` using the existing image build extra, or local Terraform `enable_workflows=true, workflow_langgraph=true` with an appropriately built operator-provisioned image. The local model flag remains separate. No service activated, migration added, client contract changed, tests run, or runtime acceptance claimed.


## Unit 039 · dependency-closed recovery and available alternatives

Source: `apps/core-api/graph_adaptation.py`. Phases 13/17/21; AAI-04/05/07/09; S5-05/S6-01. Existing graph observation/proposal RPCs now defer adaptation during any authoritative activation blocker; candidate local placements must be available in the observed snapshot. Model/placement failures require an alternative to the known failed placement, and Gemini quota refusals may propose a separately reviewed local replacement within remaining independent resources. Prerequisites must be retained, released and reconciled. Partial synthesis proposals omit only after independent productive work has no remaining path, and retain a dependency-closed subset of released, non-erased evidence without changing attempted definitions. No new grant, reservation, RPC, migration or client contract; existing reviewed exact payload, tokenizer, authorization and PostgreSQL fencing remain mandatory. This does not implement reserved Unit 029's already-attempted final-synthesis successor or Unit 030's audit producers. Runtime acceptance pending; no implementation validation or activation performed.


## Unit 040 · fenced worker outcome reconciliation

Source: `apps/core-api/durable_worker.py`. Phases 05/13/14/17/21; AAI-05/07/09; S4-06/S5-05/S5-06/S8-04. The shared worker no longer maps unacknowledged worker RPC failures to a definite handler failure. When a handler or finish acknowledgement is uncertain, one bounded read of the authoritative durable job can classify a terminal/queued state only at the exact original job, actor, workspace, resource, attempt and fence. Absent or advanced state remains unknown; no mutation is replayed and the existing lease/reaper governs recovery. Worker-duration receipts stay bound to the original attempt, with the existing bound and explicit stale-receipt logging; no synthetic zero or retry is emitted. All inherited worker handlers use the shared behavior. No migration or client/API schema change; no new activation or validation performed. Runtime acceptance pending.


## Unit 041 · response-bound workflow operation accounting

Sources: `apps/core-api/{operation_resources,workflow_runtime,tool_registry}.py`. Phases 11/12/13/14/19/21; AAI-06/07/09; S4-01/S4-06/S5-06/S8-04. The existing fenced operation ledger now distinguishes dispatch from a validated response. The isolated Rust registry marks the actual send boundary and validated receipt before the post-response authorization check; scoped SQL knowledge retrieval marks the equivalent boundaries. Interrupted dispatched calls without a validated response record `outcome_unknown` rather than a definite failure or zero usage. A response may be accounted for even when current authorization blocks publication. Pure-operation retry policy, exact input digests, original attempt/fence attribution, Rust isolation and PostgreSQL receipt immutability remain unchanged. Stale accounting acknowledgements are explicitly reported without replay. No new migration, endpoint, client contract, provider or activation; runtime acceptance pending. No validation performed.


## Unit 042 · current graph authorization projection across five clients

Sources: `apps/core-api/graph_routing.py`, `apps/core-api/web_ai.py`, `apps/web/src/components/app-shell/route-chooser.tsx`, `native/desktop/src/workspace.ts`, `native/apple/Sources/ObjectiveRouting.swift`, `native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`. Phases 13/20/21; AAI-07/08/09; S5-05/S7-01–S7-06/S8-04. The existing backend projection separates explicit expired/revoked media dispatch windows, changed model/media review contracts, workspace policy blockers and authorized resource waits using the authoritative database blocker codes. An additive pending-node authorization overview counts current grants and operations requiring exact review, exposes partial authorization and reconciliation, and excludes completed, cancelled or erased attempts from current grants. Next.js, Python compatibility, Tauri, SwiftUI and Compose render the overview from the shared API; older responses remain compatible. Existing exact decision review, grant revocation, admission, source retention, cancellation and revision fencing are unchanged. No schema migration or audit producer; reserved Unit 030 remains unresolved. Runtime acceptance and native distribution pending; no validation, activation or deployment performed.


## Unit 043 · reviewed final-synthesis budget continuation before admission

Source: `apps/core-api/graph_adaptation.py`. Phases 13/17/21; AAI-04/05/07/08/09; S5-05/S6-01. The existing controller can now propose a bounded revision of an unattempted `finish` node when the authoritative local objective token-capacity blocker and remaining output ledger prove the reviewed output ceiling no longer fits. The proposal preserves every specialist definition and its dependency identities, requires retained/released evidence, excludes unresolved dependencies and other activation blockers, preserves unrelated pending output reservations, and requires an available registered placement plus positive remaining input capacity. It does not lower output on input exhaustion alone and neither admits nor grants inference. Acceptance changes the graph digest and requires fresh exact review, measurement and authorization. No migration or new endpoint; already-attempted synthesis remains immutable and reserved Unit 029 remains unresolved. No activation or validation performed; runtime acceptance pending.


## Unit 044 · exact admission and adaptation acknowledgement reconciliation

Sources: `apps/core-api/{graph_adaptation,workflow_runtime,tool_registry}.py`. Phases 05/13/14/21; AAI-04/05/07/09; S5-05/S5-06/S8-04. The graph controller rejects contradictory or duplicate node/job admissions, oversized combined receipt identities and self/root admission IDs as uncertain acknowledgements, rather than checkpointing them as confirmed. A lost or malformed adaptive-observation/proposal acknowledgement now triggers one bounded read under the original controller lease; only the same revision, graph digest and observation digest explicitly recorded by PostgreSQL can confirm the prior write. The write is never repeated. Advice remains separate from confirmed child admissions and the fair scanner retains recovery responsibility. Existing schema, source retention, resource gates, LangGraph driver, authorization and fences remain unchanged. No migrations or client contract changes; no activation or validation performed. Runtime acceptance pending.


## Unit 045 · resize a budget-blocked specialist before partial synthesis

Phases 13/17/21, AAI-04/05/07/09, S5-05/S6-04. `apps/core-api/graph_adaptation.py` uses the existing revision proposal RPC to reduce the output ceiling of a local specialist with no bound attempt when PostgreSQL reports a token-capacity blocker and output headroom is demonstrably insufficient. The proposal retains prerequisites and unrelated reservations, recommends an available placement, and requires renewed exact tokenizer measurement and authorization. Independent recovery candidates are considered before a budget-driven partial plan. Runtime acceptance pending. Attempted final-synthesis lineage and graph audit producers remain reserved.


## Unit 046 · reconcile workflow checkpoints under the original lease

Phases 05/13/14/21, AAI-04/05/07/09, S5-05/S5-06. `apps/core-api/workflow_runtime.py` reads the existing fenced PostgreSQL checkpoint once after a missing, malformed or contradictory write acknowledgement. Only the expected validated snapshot allows dependants or job completion to proceed. An unresolved outcome flows through the existing durable worker without repeating the checkpoint write or dispatching the operation again. The shared LangGraph wave driver uses the same result. Runtime acceptance pending.


## Unit 047 · reconcile workflow operation usage receipts

Phases 05/11–14/19/21, AAI-04/06/07/09, S5-05/S5-06/S5-08. Migration `20261216000200_workflow_receipt_reconciliation.sql` adds the service-only `reconcile_workflow_operation_usage` RPC over the existing immutable PostgreSQL ledger. `apps/core-api/operation_resources.py` and `workflow_worker.py` use it once after an uncertain acknowledgement. The RPC locks the same job, matches the original worker, fence and accounting values, and returns the prior receipt or uses the existing fenced writer for a missing one. Accounting recovery does not repeat the tool or knowledge query. Migration application and runtime acceptance pending.


## Unit 048 · distinguish current model authorization from prior graph revisions

Phases 13/20/21, AAI-07/08/09, S5-05/S7-01–S7-04. Migration `20261216000300_model_grant_revision_projection.sql` scopes the existing model authorization projection to the reviewed graph digest and distinguishes a changed revision, a revoked current grant and a current grant whose authorization window expired. `apps/core-api/graph_routing.py` translates those database facts into review states. Next.js, Python compatibility, Tauri, SwiftUI and Compose show the current revision and the shared explanation. Admission and authorization writes still use the existing exact grant and fence. Runtime acceptance and native distribution pending. Reserved Unit 030 audit producers remain unresolved.


## Unit 049 · reconcile registered local prompt token settlement

Phases 08/13/17/19/21, AAI-04/05/07/09, S5-05/S6-02/S6-04. `local_agent.py` checks actual token counts and bounded output before settling a local result. `local_run_worker.py` uses the new service-only `reconcile_local_prompt_settlement` RPC from migration `20261216000400_local_prompt_settlement_reconciliation.sql` after an uncertain acknowledgement. PostgreSQL checks the original lease, reservation fence, exact prompt, route, context profile and measured input before returning the committed usage or settling the same dispatched reservation through the existing writer. Inference is never repeated by accounting recovery. Runtime acceptance pending.


## Unit 050 · reconcile local objective checkpoints without repeating inference

Phases 08/13/17/21, AAI-04/05/07/09, S5-05/S6-04. `apps/core-api/local_run_worker.py` reconciles both normal checkpoint writes and already-authorized, pre-dispatch graph recovery through one fenced read of the existing local objective checkpoint. The coordinator advances only after confirming the exact successor version and snapshot. The original exception path applies if durable evidence is missing, mismatched or fenced out. The shared LangGraph scheduler still delegates execution and checkpoint persistence to the existing local controller. Runtime acceptance pending.


## Unit 051 · retain Gemini answers when PostgreSQL confirms an uncertain settlement

Phases 06/08/13/17/19/21, AAI-04/06/07/09, S5-05/S6-04. `apps/core-api/gemini_runtime.py` lets the existing fenced Gemini worker attempt to retain a complete in-envelope answer after a lost quota-settlement acknowledgement. The existing hold RPC atomically checks the actual matching token ledger, credential scope, ambiguous cost status, charge rows and current lease before retention. Independent verified zero-cost evidence is still required to release the answer. Provider dispatch and quota settlement are never repeated. Runtime acceptance pending.


## Unit 052 · retain private operator alert history across restarts

Phases 19/21, AAI-09, S8-03/S8-04. The private `ops_dashboard.py` optionally persists active issues and 64 bounded, identity-free alert transitions using an atomic file replacement. It restores retained alerts at startup, indicates storage availability through the existing authenticated dashboard and API, and applies a per-alert journal cooldown while allowing a higher severity to notify immediately. The Compose history overlay and the existing local Terraform operations profile accept a private operator-provisioned directory. Execution decisions still use PostgreSQL. Runtime acceptance and infrastructure activation pending.


## Unit 053 · carry cancellation across unchanged graph definitions

Phases 11/13/17/20/21, AAI-04/06/07/08/09, S5-05/S6-04. Migration `20261216000500_graph_cancellation_revision_continuity.sql` extends the existing PostgreSQL cancellation predicate so an independent accepted revision cannot reopen an unchanged cancelled node. A new definition still requires its own exact revision review and authorization. The shared graph projection, authorization, controller and workers reuse that predicate. `apps/core-api/graph_adaptation.py` excludes cancelled and erased attempts from automatic replacement. Runtime acceptance and migration application pending.


## Unit 054 · propose partial synthesis with retained evidence and viable compute

Phases 13/17/21, AAI-04/05/07/08/09, S5-05/S6-04. `apps/core-api/graph_adaptation.py` proposes partial synthesis only when work was actually omitted, independent productive nodes cannot still contribute, retained released evidence forms a closed subgraph and an available registered local placement fits the output and context envelope. A cancelled, unavailable or already-attempted final node is excluded. Exhaustion of the exact hosted objective token envelope may instead surface an independently reviewed local alternative. PostgreSQL still controls exact review, authorization and dispatch. Runtime acceptance pending. Attempted-synthesis successors remain reserved under Unit 029.


## Unit 055 · reconcile media checkpoint publication without running the generator again

Phases 13/16/17/21, AAI-04/06/07/09, S5-05/S5-07/S6-02/S6-03. The long-form, streaming PCM and video interval workers reuse existing fenced checkpoint reads after an uncertain publication acknowledgement. Only a matching published attempt, fence, digest, size, duration and confirmed release let the current lease continue. Malformed admission acknowledgements remain unresolved. The three workers preserve their existing chunk and interval attempt limits, source validation, publication accounting and process-release contract. Runtime acceptance pending.


## Unit 056 · honor terminal neural publication and uncertain training dispatch

Phases 05/16/17/19/21, AAI-06/07/09, S5-07/S6-01/S6-03. `neural_worker.py` uses the durable worker's committed outcome when PostgreSQL has already finalized publication. It no longer sends another finish that can obscure the original media receipt in operator metrics. `training_worker.py` treats lost or malformed dispatch acknowledgements as uncertain from the moment the fenced admission request starts, and checks the exact fence and digest shape on settlement. Existing supervisor receipts and confirmed process release remain authoritative. Runtime acceptance pending.


## Unit 057 · reconcile cross-engine worker duration receipts

Phases 05/11–14/16/17/19/21, AAI-04/06/07/09, S5-05/S5-08/S8-04. `apps/core-api/durable_worker.py` keeps the exact elapsed duration and lease identity stable after an uncertain acknowledgement. Service-only migration `20261216000600_job_resource_receipt_reconciliation.sql` adds a locked read of the existing attempt ledger. A matching immutable receipt can be confirmed after a newer fence, while a missing receipt must pass the original writer's current fencing and duration checks. Related execution, settlement and resource release decisions remain in their existing paths. Runtime acceptance pending.

## Unit 058 · emit graph governance audit events

Phases 04/11/13/19/20/21, AAI-06/07/08/09, S2-03/S5-02/S5-05/S5-08/S7-04. Migration `20261216000700_graph_governance_audit_events.sql` adds `private.record_graph_audit_event` and wraps the existing graph plan binding, pure-node authorization, model authorization, media authorization, revocation, node/branch cancellation, immutable revision acceptance and root resource limit configuration RPCs to emit content-free `graph.*` rows into `public.audit_events` only when state actually mutates (preserving idempotent replays without duplicate audit rows, existing row locks, RLS and reserved `20261215003000` identity). Activity category filters/hints across Next.js (`apps/web/src/components/app-shell/organization-activity.tsx`, `apps/web/src/app/app/activity/page.tsx`), Tauri (`native/desktop/src/workspace-audit-activity.ts`), SwiftUI (`native/apple/Sources/AuditActivity.swift`) and Compose (`native/android/app/src/main/java/com/thinkframe/mobile/AuditActivity.kt`) surface `graph` and the existing audit categories. Migration application and runtime acceptance pending. Reserved Unit 029 final-synthesis successor lineage remains open.

## Unit 059 · integrate restricted hybrid retrieval across all five surfaces

Phases 12/15/20/21, AAI-06/08/09, S5-04/S7-01–S7-04. Migration `20261216000800_hybrid_knowledge_search.sql` ranks existing full-text and local pgvector results in one caller-scoped PostgreSQL statement. It deduplicates the same document revision and chunk ordinal, preserves citation offsets and collection scope, and keeps the existing 20-result ceiling. The Python API reuses its authorized local query embedding. Next.js, Python compatibility, Tauri, SwiftUI and Android expose the explicit hybrid option with the existing semantic deadline across Go/gRPC and native transports. No hosted embedding or ingestion policy change. Runtime acceptance and migration application pending.


## Unit 060 · ground explicitly enabled local objectives in hybrid retrieval

Phases 08/12/13/15/17/21, AAI-03/04/06/08/09, S5-04/S5-05/S6-04. `apps/core-api/local_api.py` reuses the caller-scoped hybrid ranking from Unit 059 when a local chat or durable local objective explicitly requests documents. It keeps the four-passage bound, current collection and document-revision checks, exact tokenizer packing and durable source digest references. The existing local semantic profile and workspace entitlement still control availability. Runtime acceptance pending.

## Unit 061 · add immutable final-synthesis successor lineage

Phases 13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-01–S7-04. Migration `20261216000900_final_synthesis_successor_lineage.sql` adds `private.graph_final_node_id`, `private.graph_historical_final_node_ids` and `private.reviewable_graph_revision` so a settled failed or cancelled terminal synthesis node can receive a new immutable successor identity through `propose_graph_revision`/`accept_graph_revision` (retaining prior attempted definitions as immutable, never replacing released/active/unresolved final work, keeping reserved `20261215002900` untouched, and requiring renewed exact tokenizer review and authorization). Updates `private.graph_revision_activation_blockers`, `cancel_reviewed_graph_nodes` and the `review_route_graph` projection chain to expose `final_node_id` and support successor terminal nodes. `apps/core-api/graph_adaptation.py`, `graph_routing.py`, `hybrid_routes.py`, Tauri (`native/desktop/src/workspace.ts`), SwiftUI (`native/apple/Sources/ObjectiveRouting.swift`) and Compose (`native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`) propose, validate and respect successor terminal node identities. Migration application and runtime acceptance pending.

## Unit 062 · reconcile final-synthesis migration order and hybrid desktop search

Phases 12/13/15/20/21, AAI-06/08/09, S5-04/S5-05/S7-01. Moves the unapplied final-synthesis successor migration from `20261216000800` to `20261216000900_final_synthesis_successor_lineage.sql` so `20261216000800_hybrid_knowledge_search.sql` remains the sole `000800` migration, and restores the Unit 059 `hybrid` knowledge search option in `native/desktop/src/workspace.ts` alongside the `final_node_id` cancellation guard. Migration application and runtime acceptance pending.

## Unit 063 · audit committed graph admission and expose the compatibility filter

Phases 05/11/13/14/17/19/20/21, AAI-04/06/07/08/09, S5-02/S5-05/S5-08/S7-04. Migration `20261216001000_graph_admission_audit.sql` extends the existing audit producer from concurrent Unit 058. It records one event at commit for each new graph route leg, after its durable job, exact decision, grant and available reservations are bound. Idempotent reads of an existing admission do not insert another leg. The Python compatibility activity view adds a current workspace-admin Graph governance filter using existing API pagination. Runtime acceptance and migration application pending. Reserved Unit 030 source was not recovered.


## Unit 064 · require material recovery headroom for final-synthesis successors

Phases 13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-04. `graph_adaptation.py` keeps the final-synthesis successor policy from Unit 061 on the existing immutable revision path. Placement and model failures must have an independent registered alternative when required. A recorded local output-limit failure requires strictly more eligible output headroom within the original objective ledger and current registered context. Next.js and Python compatibility identify the current synthesis node from the shared projection and use exact node cancellation for it. Runtime acceptance pending.


## Unit 065 · audit graph outcomes and controller recovery observations

Phases 05/13/14/17/19/20/21, AAI-04/06/07/08/09, S5-05/S5-08/S7-04. Migration `20261216001100_graph_outcome_recovery_audit.sql` adds audit events in the transactions that change a graph job to a terminal or reconciliation state and append a durable controller recovery observation. Events retain the job or controller identity, available revision and review proofs, fence, state and bounded reason. A held Gemini answer is marked accounting-pending. The existing authorized enterprise activity feed consumes these graph events. No historical events are fabricated. Runtime acceptance and migration application pending.


## Unit 066 · audit objective-bound external-effect reconciliation

Phases 11/13/15/18/19/21, AAI-04/06/07/09, S5-02/S5-08/S8-04. Migration `20261216001200_external_effect_audit.sql` records existing objective-bound external-action requests, state changes and first verified receipt attachment in the workspace-admin audit feed. Events carry the approval and action binding, previous and current states, and receipt evidence without disclosing the receiver or payload. Existing separate review, dispatch, idempotency and receipt authorization remain authoritative. Runtime acceptance and migration application pending.


## Unit 067 · report output-limited final synthesis as partial

Phases 08/13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-04. Migration `20261216001300_graph_synthesis_output_limit.sql` classifies a released current local synthesis with a durable length finish as a partial objective. It preserves the released job and receipt and adds the exact reason to the shared graph snapshot. Next.js, Python compatibility, Tauri, SwiftUI and Compose display that reason. The existing attempt and release guards still govern any continuation. Runtime acceptance and migration application pending.


## Unit 068 · align native final-synthesis labels and branch cancellation controls

Phases 13/17/20/21, AAI-04/05/07/08/09, S5-05/S6-04/S7-01–S7-04. Aligns Tauri (`native/desktop/src/workspace.ts`), SwiftUI (`native/apple/Sources/ObjectiveRouting.swift`, `GraphAdaptation.swift`) and Jetpack Compose (`native/android/app/src/main/java/com/thinkframe/mobile/ObjectiveRouting.kt`, `GraphAdaptation.kt`) plus Next.js (`apps/web/src/components/app-shell/graph-adaptation-panel.tsx`) and Python compatibility (`apps/core-api/web_ai.py`) with Unit 064's `final_node_id` projection: labels the current terminal synthesis node as `Final synthesis` across node cards and adaptive-target pickers, and suppresses branch-wide cancellation on that terminal synthesis node (preserving exact node cancellation and existing server-side guards). No migration added; runtime acceptance and native builds pending.


## Unit 069 · integrate hybrid private context retrieval for Gemini

Phases 12/15/20/21, AAI-06/08/09, S5-04/S7-01–S7-04. Migration `supabase/migrations/20261216001400_gemini_hybrid_private_context.sql` adds caller-private `public.private_context_search_hybrid` (`security invoker`) combining PostgreSQL lexical FTS and local 256-dim pgvector ranking via RRF with collection filtering and one-strong-hit-per-document prioritization. `apps/core-api/gemini_chat_contracts.py`, `gemini_context.py`, `gemini_chat_api.py`, `grpc_bridge.py`, `services/api-gateway/gateway.go`, Tauri `native/desktop/src-tauri/src/session.rs`, Next.js (`apps/web/src/lib/gemini-chat.ts`, `gemini-context-workspace.tsx`), Python compatibility (`web_ai.py`), SwiftUI (`NativeAPI.swift`, `PrivateContext.swift`) and Jetpack Compose (`NativeApi.kt`, `PrivateContext.kt`) expose `hybrid` retrieval with `knowledge` entitlement checks and the 70-80 s bounded semantic transport deadline. Runtime acceptance and migration application pending.


## Unit 070 · add native desktop artifact delivery and external action controls

Phases 11/18/20/21, AAI-06/08/09, S7-01. Adds `native/desktop/src/workspace-delivery.ts` and integrates it into `native/desktop/src/workspace.ts` (Approvals inbox review/approve/reject/queue/revoke and Studios saved-artifact external delivery/action request flows). Verifies returned workspace/actor scope, exact artifact/action binding metadata, client SHA-256 verification against `review` payloads and receiver receipt/uncertainty notices without retrying unconfirmed writes or adding Rust/desktop transport privilege. No migration added; runtime acceptance and native build pending.

## Unit 071 · Independently reviewed synthesis continuation

AAI-03/04/06/08/09, S5-04/S7-01–04. Migration 20261216001500 and graph_adaptation.py, graph_routing.py and hybrid_routes.py bind the prior release and receipt to a targeted revision. Five graph clients display ordered releases and usage. Acceptance requires exact prior evidence, no inherited approval, a fresh measured local grant, separate fenced admission and preserved original receipts. Full prompt must fit 2,000 bytes. Migration application and runtime acceptance pending.

## Unit 072 · Check prior releases at the worker boundary

AAI-06/08/09, S5-04. Migration 20261216001600 projects ordered release hashes from the fenced grant read and audits synthesis dispatch, interruption and actual settlement transitions. graph_model_contracts.py rejects missing, reordered or changed parts before inference. Deploy worker and SQL together. Runtime acceptance pending.

## Unit 073 · Register settled synthesis releases and check deliverables

AAI-04/06/08/09, S5-04/S7-01–04. Migration 20261216001700 registers a content-free immutable manifest on the retained route decision at successful settled publication. graph_routing.py checks answer and manifest hashes. Five graph clients expose the digest and missing source IDs. For registered releases completion requires a stop, retained required nodes and source IDs across parts. Citation presence does not establish factual support. Runtime acceptance pending.

## Unit 074 · Private synthesis telemetry

Phase 21, AAI-08/09, S7-04. Migration 20261216001800 extends the bounded workflow observer. graph_observability.py and ops_dashboard.py distinguish unavailable coverage from zero, report limited releases, missing history, citation gaps, registered parts and pending continuation without exporting content. Upgrade observer before SQL. Runtime acceptance pending.

## Unit 075 · Reconcile ambiguous resource changes

AAI-08/09, S5-04/S7-04. Migration 20261216001900 and root_resources.py recover only a matching latest budget revision, actor, previous digest and exact limits through the offline_api.py allowlist. All clients retain the existing response. No second mutation. Complete detail sets require per-resource counts to agree. Runtime acceptance pending.

## Unit 076 · Preserve signed action receipts across connection loss

Phases 18/19/21, AAI-08/09, S5-04. artifact_dispatch.py uses migration 20261216002000 to resolve a verified receipt through a fresh restricted database connection after a transport error. Either the exact receipt already exists or the original sending claim is still current. No claim acquisition or HTTP replay during recovery. Offline reconciliation retained. Runtime acceptance pending.

## Unit 077 · Resolve knowledge publication acknowledgements

Phase 12, AAI-06/08/09, S5-04. Migration 20261216002100 wraps existing offline and attested vector publication with an atomic digest over the exact batch, evidence, revision and worker fence. knowledge_worker.py, offline_handlers.py and semantic_worker.py use a service-only receipt comparison on uncertainty. No repeated embedding or publication in recovery. Apply SQL before upgrading workers. Runtime acceptance pending.

## Unit 078 · Bind continuation lifecycle and recover missing grant acknowledgements

Phases 08/19/21, AAI-06/08/09. Migration 20261216002200 audits creation, pending approval and observed expiry without answer text. Deletion follows prior parts even if an original grant was already erased. hybrid_routes.py blocks missing history before measurement and resolves uncertain exact approvals by reading the bound grant without another authorization. Runtime acceptance pending.

## Unit 079 · Bind actual local budget and source lineage to model review

AAI-04/06/08/09, S5-04. Migration 20261216002300 signs the graph revision, configured local limits, current dual-ledger reservations and continuation receipts into the exact review. hybrid_routes.py reports available input/output and blocks over-budget decisions for every graph client. SQL before API. Runtime acceptance pending.

## Unit 080 · Recover final neural publication across media modes

Phase 16, AAI-07/08/09, S5-04. Migration 20261216002400 and neural_worker.py retain the original publication and process settlement routines. Terminal recovery sends no artifact bytes and requires the same worker, attempt, dispatch, contract and stored artifact hash. Missing proof remains uncertain. Apply SQL before worker rollout. Runtime acceptance pending.


## Unit 081 · surface private-context provenance and delivery receipt history across clients

Phases 11/12/15/18/20/21, AAI-06/08/09, S7-01–S7-04. Displays attributed private document IDs, revisions, chunk ordinals, memory IDs and retrieval method (`text`/`vector`/`hybrid`) on Gemini private-context previews across Next.js (`gemini-context-workspace.tsx`), Python compatibility (`web_ai.py`), SwiftUI (`PrivateContext.swift`) and Compose (`PrivateContext.kt`) prior to transfer consent. Hardens Tauri `native/desktop/src/workspace-delivery.ts` receipt validation (all-or-nothing `receipt_id`/`receipt_digest`/`receipt_outcome`/`receipt_observed_at` invariants) and surfaces receipt digests and durable lifecycle timestamps across Tauri and Python compatibility (`web_library.py`). No migration added; runtime acceptance pending.

## Unit 082 · Read back exact billing and marketplace commands

Phases 18/19, AAI-08/09, S5-04. Migration 20261216002500 reads actor-scoped command hashes from billing and template events beyond the current page. billing.py and marketplace_governance.py use offline_api.py allowlisted reads after uncertain responses. Confirm the exact next revision and current authority without mutation replay, payment or execution grants. Runtime acceptance pending.

## Unit 083 · Confirm continuation plans across clients

AAI-03/04/06/09, S7-01–04. Five adaptation views show the source receipt and successor binding before consent. hybrid_routes.py resolves ambiguous acceptance only against the latest exact accepted proposal and graph history, preserving separate model authorization. No new migration. Runtime acceptance pending.

## Unit 084 · Distinguish declined continuation and fenced recovery

AAI-04/06/08/09, S7-01–04. All five clients label cancellation of an unapproved successor explicitly. Migration 20261216002600 records owner denial only before any grant or admission, and records pre-dispatch recovery only when the existing reservation history appends its recovery marker. No inferred denial from inactivity. Runtime acceptance pending.

## Unit 085 · Reconcile regenerated caption adoption

Phase 16, AAI-07/08/09. caption_regeneration.py and offline_api.py use migration 20261216002700 to resolve a lost adoption response against exact request, candidate, decision, parent hash and next revision. Current caption visibility and erasure rules remain authoritative. Runtime acceptance pending.

## Unit 086 · Recover exact private studio versions

Phases 10/13/15, AAI-08. library_api.py checks author, workspace, identity, next revision, private visibility, project, title and typed content for save responses across five studios, agent presets and workflow templates. Lost acknowledgements use the existing scoped history read, with no second save or publication. Runtime acceptance pending.

## Unit 087 · Admit structured tasks by their own measured prompts

AAI-02/03/04/05/08, Phases 08/10/13. local_agent.py bypasses unused planner byte estimates on new explicit deliverables, tries complete bounded evidence through exact measurement before shortening, and requests conflict reconciliation for multi-source synthesis. Existing checkpoint packing, role checks, delegation bounds, one-agent path and independent final reservations remain. Runtime acceptance pending.


## Unit 088 · add native desktop Gemini private-context and hybrid retrieval controls

Phases 06/12/15/20/21, AAI-06/08/09, S5-04/S7-01. Adds `native/desktop/src/workspace-gemini-context.ts` and integrates it into `native/desktop/src/workspace.ts` (Hosted chat tab). Exposes `context_preview` and `context_submit` with `objective`/`chat`/`agent` modes, optional collection filter, `text`/`vector`/`hybrid` retrieval selection, private memory inclusion, attributed source provenance (document IDs, revisions, chunk ordinals, memory IDs), explicit pre-transfer consent, unconfirmed-submission ID lookup without automatic retry, and visibility-change clearing. Runtime acceptance and native build pending.

## Unit 090 — attempt-bound neural compute holds (Batch 01)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. Forward migration `supabase/migrations/20261216002900_neural_compute_holds.sql` adds private dispatch-bound holds for the registered primary CPU/GPU allocation, including each streaming, long-form and video checkpoint. Admission and new dispatch refuse unresolved holds; expired leases, interruption, reconciliation and job erasure do not release them. Existing successful publication transitions release only their matching hold; independently authenticated release evidence still requires implementation. Historical surviving unresolved attempts are backfilled, but erased history is not reconstructed. Delegated speech device accounting, operator release reconciliation, UI/metrics coverage and runtime acceptance remain outstanding. This is cooperative admission accounting, not hardware utilization. Unit 089 (`6afe4b1`) prepared `20261216002800_neural_publication_boundary.sql` and tightened `apps/core-api/neural_worker.py` dispatch acknowledgements. Both original 66000 migrations and reserved 15000100 are untouched; reserved continuations 029/030 were delivered under 20261216000900 and 20261216000700 respectively, not recreated. No validation, migration replay, activation or deployment was performed.


## Batch 01 continuation — Units 093–101 (17 December 2026)

Phases 16/17/20/21; AAI-06/07/09; S5-07/S6-01/S6-03. The concurrent Unit 092 at `48ede16f320ce080fd786a2a1e442496f4d6bf24` was preserved. Delivered Units 093–100 through `2bb9456a93a745cc4d5d12001e3e65bcd7613d56`: authenticated checkpoint receipts, separately retained delegated CPU speech holds, restricted evidence-based operator reconciliation, common lifecycle/termination and erased-history facts, private complete hold counts, all five applications, and explicit new-job replacement only for eligible standalone execution. Unit 098 restores the complete Python source after connector truncation. Six new forward SQL files 20261216003200–20261216003700; no historical SQL changed.

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 source increment

AAI-02/03 and S5-05/S5-06/S6-01/S7 source advance with scoped Python intake, PostgreSQL planning fences, existing Redis execution signaling, reviewed LangGraph teams, and Next.js, Python compatibility, Tauri, SwiftUI and Compose planning controls. Preserve existing stack and runtime acceptance statuses.

[Batch 02 checklist and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

S5-05, S5-06, S6-01 and S7 receive Python, graph, shared resource and five-client source evidence. Existing verification statuses are unchanged.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

S5-05, S5-06, S6-01 and S7 gained FastAPI, PostgreSQL, Rust workflow and private observer integration. Runtime status unchanged.

[AAI-02 and AAI-03 evidence](BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.

S6-02, S6-04 source in PR #90 adds a registered llama.cpp pool sharing the Transformers selection, drain and rollback protocol. CPU and UUID-locked CUDA overlays use digest-named GGUF files. Native clients require confirmation and a fresh route preview. Hardware, runtime and client acceptance remain pending.

PR #90, units 316–348, in progress. S3-02/04 cover the local gateway routes. S5-01/02/04/05 cover dependency scheduling, scoped tool consent and retrieved context. S6-01–04 cover offline reviewed merges, GGUF and Transformers supervision, and CUDA readings before and after residency. S7-01–04 cover native model selection and cancellation. S8-01/02 cover optional Compose profiles and Terraform pool settings. Migrations 20261216015800 through 20261216016100 remain unapplied. No runtime acceptance is recorded.

PR #90 continuation from 3a86cb29 (S2, S5, S7, AAI-02/03/07/08/09).
Plan and acceptance criteria: restore importable objective planning, exercise
bounded dependency execution offline, and expose the existing actor-scoped
switch history alongside release receipts on all clients. Keep publication
and context binding distinct from physical memory release. Reject foreign
or stale results and preserve provider and migration gates.

### PR #90 · 2026-12-23 · In Progress

- S1-07, S2-02/04, S5-01 — `5d5b990b` restored Python planning and worker imports and removed duplicate or unawaited route registration calls. `08573654` checks the credential lease again after Gemini token evidence. Rehearsal uses a mock transport and requires an evidence recorder. No live provider was called.
- S5-01/02, AAI-02–08 — `e57c9271` requires matching step receipts before releasing descendants, records skipped dependencies and rejects duplicate or malformed draft receipts. `37e6042a` checks retained actor, objective, workspace, version and cancellation on worker reads. Required plan, revision, graph, budget and agent writes must return matching receipts. This does not make separate RPC calls transactional.
- S3-02/04, S7-01–04, AAI-08/09 — `58c63237` adds run-bound switch evidence, refreshes the Core OpenAPI snapshot and aligns the local gRPC route with Go. Next.js, Python compatibility, Tauri, SwiftUI and Compose distinguish selection publication, lease expiry and context binding. This depends on the existing residency history migration. A published selection does not prove physical memory reclamation.
- S2-02/04, S3-04 — `60bc88ad` repairs dashboard guards and exercises the same-origin auth handlers with synthetic sessions. `0352361c` preserves control-character filtering, fixes the post-build JSX test configuration and checks the authenticated Go handoff route.

Local evidence through `0352361c` used Python 3.12 and the pinned Core requirements.
942 Python tests passed, including the opt-in Chromium test, plus 34 subtests.
337 web tests passed. The hosted-only catalog fixture accounts for 16 skips.
The standard Go gateway suite, Python gRPC route checks, desktop TypeScript
and Vite build passed. Next.js built with synthetic local settings and warnings.
The native shells and device behavior, real database grants and recovery,
GPU execution, authorized live Gemini acceptance and external release gates
remain unverified. No SQL changes, hosted migration, merge or deployment.

PR #90 continuation from 5afa646f (S2, S3, S5, S7, AAI-07–09).
Plan and acceptance criteria — support read-only deliverable review from
each retained objective across the five clients. Bind evidence to the
caller, workspace, objective and plan. Distinguish saved steps, synthesis
and verified publication receipts. Reject stale or out-of-scope data, avoid
forwarding artifact contents through the native summary, and preserve
explicit publication consent and the existing transport gates.

### PR #90 · 2026-12-26 · In Progress

S2, S3, S5 and S7 · AAI-02/04/07/08/09 · continuation from 2c9fee59.
Pin a reviewed revision at submission and check it before dispatch and at
every worker read. Reject forged, superseded, unversioned and cancelled
work and lost leases. Preserve idempotency, existing capacity admission,
private authorization and the one-job-per-objective constraint. Surface
scoped run status on all five clients without exposing new write paths.
Exercise changed behavior offline and keep hosted migrations and rollout gated.

S1/S5 · offline staging follow-up. Reproduce the empty-database staging
failure, address historical workspace and RPC signature mismatches only
on recognized, unapplied sources, and test both staged replay and byte
preservation of already-recorded migrations.

S5 · AAI-03/04/05/06/07. Require durable, scoped predecessor evidence
before dispatching a multi-input join. Check unavailable conditional work,
duplicate inputs, resource totals and failed tool outcomes. A failed or
unconfirmed join must never authorize descendants or replay tool effects.

S5 · AAI-04/06/07. Bind durable capability reservations to the active job,
worker, lease generation and validated plan. Require confirmed validation
and acquisition before tool work. Reject conflicting owners and make stale
reservations recoverable without letting late releases evict their successors.

**Evidence on the existing integration branch.** The earlier delivery from
`5afa646f` through `2c9fee59` added reviewed artifact and publication receipts
(`a8058fe6`), read-only Go/gRPC ingress (`8a52889b`) and native plan-linked
summaries (`2c9fee59`). That work was present at the fetched starting point.

- `f5444bec` (S1-07, S2-03, S3-04, S5-01, S7-01–04) adds
  `20261216016200_reviewed_aai_execution.sql`, the private Core request
  contract and worker authorization. Next.js submits the reviewed revision.
  Next.js, Python compatibility, Tauri, SwiftUI and Compose display scoped
  status, including limited capability and unconfirmed outcomes.
- `cd047791` (S1-07/08, S2-03) repairs offline staging for recognized
  unapplied historical SQL. The original migration files are unchanged.
- `9eaae638` (S5-02/05/09) validates graph and budget consistency,
  suppresses conditional operations lacking released evidence, records
  predecessor receipts before joins and blocks descendants on failed
  or over-budget results. Tool exceptions stay out of saved drafts.
- `c85dfaf8` (S2-03, S5-05/06/09) adds
  `20261216016300_claimed_capability_fences.sql`. A worker must obtain a
  matching validation receipt and a reservation for each capability before
  dispatch. Only pre-dispatch contention is retryable at this boundary.
  Release requires the same token, job, worker, generation and plan.

**Local checks.** Core passed 1,028 tests and 34 subtests with the Chromium
check enabled (12 warnings). Web passed 345 tests with 16 skipped, plus
type checking and a production build with synthetic local settings and
warnings. The Go gateway tests and vet passed. Desktop TypeScript and Vite
passed. The changed Swift and Kotlin intake files parsed without errors.
No native shell, signing, simulator or hardware acceptance is implied.

Offline staging produced 348 distinct migration versions. Three staging
regressions passed, including exact preservation of recorded sources.
A disposable PGlite instance with fixture identity and workspace data
replayed 31 selected historical files plus the two forward migrations
against queue prerequisites. The SQL regression body covered stale
revisions, replacement of expired legacy reservations, generation changes
and late releases. A three-step worker exercise used 80 RPC calls through
a local SQL adapter, simulated capacity and in-memory Rust tool frames.
It produced three persisted step outcomes, one join, four drafts, an
owner-visible successful run and the same publication receipt on replay.
This did not exercise a real Rust socket, PostgREST, full Supabase replay
or the pgTAP runner.

**Pending.** Coordinate Core and worker upgrades with migrations 16200 then
16300 after checking actual migration history. Legacy unversioned requests
cannot authorize execution. Preserve the one-job-per-objective constraint.
No hosted change was made. Batch 02 still needs mixed-source and conditional
specialist release evidence, broader capability coverage and recovery
acceptance. Real multi-host contention, native device journeys, GPU runs,
authorized strict-free Gemini and the existing phase 04–21 gates remain
open. This evidence advances the AAI-01–09 integration without changing
batch 01–25 or sprint completion counts.

### PR #90 · 2026-12-26 · Adaptive allocation and partial evidence

Continuation from `90252964` (S2-03, S3-04, S5-01/02/05/09, S7-01–05,
AAI-02–09). Reuse a specialist for sequential work with identical authority,
bound parallel identities to available slots and preserve per-step budgets.
Keep unsupported required work blocked. Allow independent reviewed work
to proceed when optional branches cannot start. Never treat a draft
as released evidence. Verify skipped, failed and successful outcomes
against linked receipts before showing counts on the five clients.

S2-01, S3-04 · Next.js intake follow-up. Preserve the first operation
selector when adding outputs. Prevent hidden hosted selections and flag
invalid optional dependency combinations before a save. Check the outgoing
request in the rendered component, keeping server validation authoritative.

S5-01, S2-03 · AAI-02/03. Replace the nonexistent simple_execution
tool call in caller-scoped AAI planning with a measured local model
preview. Require a retained, ready objective and reuse the exact existing
review token and dispatch checks. Never execute a prompt, consume a
provider quota or bypass proposal review from the planning call.

**Branch evidence from `90252964`.** The starting tree matched the previous
delivery, including the reviewed revision and capability fence migrations.
No SQL, grants, gateway routes or deployment configuration changed here.

- `a4b6b08b` groups steps by capability, backend and available parallel
  slots. Sequential work reuses a specialist. Token budgets add across
  assignments and device memory uses peak demand under the existing lock.
- `35eb7b09` checks the retained contract before planning. Optional work
  without a supported tool, an eligible grant or a released predicate
  stays out of the dispatch set. Descendants cannot acquire a reservation
  through an unavailable parent. Missing required capabilities remain
  blocking. A partial run never reports full execution success.
- `e5b3e66e` checks step status against linked artifact IDs, digests and
  success flags before showing failure and skip counts on Next.js,
  Python compatibility, Tauri, SwiftUI and Compose. Legacy evidence
  retains its original success count without fabricated classifications.
- `8e21c6ef` keeps the first operation editable in multi-output Next.js
  intake, clears hidden specialist selections and validates mandatory
  dependencies. Component tests inspect the submitted contract.
- `74ffc6ef` shares measured route selection, active catalog validation
  and caller-bound review tokens across the AAI text plan and local
  model endpoints. The planning call neither reserves capacity nor
  dispatches a job. Changed measurements and model recommendations
  require new review. The durable worker still has no implicit model grant.

**Local verification.** Python 3.12 with pinned dependencies passed 1,053
Core tests and 34 subtests with the Chromium check enabled (12 warnings).
The local review tests used fixture measurements and a mock transport.
Web passed 358 tests with 16 skipped, TypeScript checking and a Next.js
production build using synthetic local settings. Existing warnings remain.
Go 1.26.12 gateway tests and vet passed. Tauri frontend TypeScript and
Vite passed. The two edited native intake sources parsed without syntax
errors. The Apple and Android builds and device journeys remain unverified.

**Remaining gates.** A conditional operation still requires an authoritative
released specialist outcome. Draft tool results cannot supply it. Continue
Batch 02 mixed-source work, multi-host recovery and real sandbox, database,
GPU and authorized strict-free Gemini acceptance. Prior migration history
and phase 04–21 gates remain in effect. No batch 01–25, AAI or sprint
completion status changed. No provider call, hosted migration or deployment.

### PR #90 · Reviewed execution evidence and publication

Plan and acceptance (AAI-01–09, S2-03, S3-04, S5-01/02/05/09, S7-01–05).
Carry the worker's reviewed revision through saved evidence, distinguish required
from optional outcomes using linked receipts, and surface that distinction in
all five clients. Reject stale draft publication at both Core and the database,
check retention and membership at access, and preserve historical receipts.
Check interrupted tool waves for unsafe retries. Exercise these paths locally
before delivery. Keep phase and batch gates and free-only routing unchanged.

**Delivered on the existing draft from `7bf22c80`.** GitHub and a fresh fetch
agreed on the functional head `29bc1e6a` and its tree. The changes extend the
prior allocation, partial evidence and revision checks.

- `4d4e33f8` binds saved results to the reviewed intake revision. Forward
  migration `20261216016400` checks the worker's live claim, capability
  reservation and plan. Scoped reads omit storage references and worker
  provenance. Membership and retention are checked again at publication.
  Older unversioned results remain identifiable as unconfirmed and retain
  their previous exact-artifact publication contract.
- `a738a3f1` shows revision and linked required counts in Next.js, Python
  compatibility, Tauri, SwiftUI and Compose. Missing, mixed or contradictory
  evidence cannot establish required progress. Next.js hides publication
  for drafts known to belong to an earlier revision.
- `2954da28` checks whether the reviewed requirements fit a self-contained
  tool run at submission and claim. Text and mixed-source work stay on
  their review paths. The conservative artifact allowance covers one
  8 KiB body per step plus synthesis. CPU time caps still need metering.
  Automatic transient retries require a pre-dispatch failure with no
  successful siblings. The worker checks deadlines before sandbox writes
  and when revalidating ownership.
- `29bc1e6a` carries each execution receipt into private provenance. Forward
  migration `20261216016500` verifies step status, output and error against
  that receipt, then checks the synthesis against the same attempt's
  visible intermediate digests and outcome counts.

Both migrations are forward-only source changes. The updated worker supplies
the required metadata. Older workers cannot save new drafts with the new
checks active. Keep execution disabled during a mismatched rollout.

**Local checks.** The owner requested verification for this continuation.
The Core suite passed 1,078 tests and 34 subtests with the Chromium check
enabled (12 warnings). A focused run of the receipt and tool-wave tests
passed 50 tests after the final receipt link was added. The tool-wave
tests exercise the real worker with simulated PostgREST and framed
sandbox connections. Go gateway tests and vet passed. The Tauri frontend
passed TypeScript and Vite. The edited Swift and Kotlin files passed
syntax parsing only. Web TypeScript and a Next.js production build passed
with local settings. Existing warnings remain. Web passed 368 tests
with 16 skipped using two workers and a 20-second per-test timeout.
Earlier runs hit five-second timeouts in Model Hub and signup. The
repository test settings were unchanged.

The empty-database staging command prepared 350 migration sources and
all three staging tests passed. A local PGlite fixture ran the artifact
migrations, claim read, execution-step recording and new SQL assertions
with fixture membership and queue rows. It rejected stale attempts,
unbound revisions, altered required flags, changed results, digest
mismatches, stale publication, cancelled objectives and inactive members.
Replaying worker payloads with database-issued IDs and digests confirmed
two, one and zero successes for complete, partial and lost-reply cases.
This did not exercise the full Supabase migration chain or pgTAP suite.

**Remaining work.** Keep the gates for AAI-01–09, phases 04–21 and
batches 01–25 open where previously pending. Batch 02 still needs mixed
source and released conditional evidence. Recovery after process loss,
multi-host fencing, full native builds and device journeys, real database
and Rust sandbox execution, GPU capacity and authorized strict-free Gemini
acceptance remain unverified. No hosted migration, deployment, provider
request or merge was performed.

### PR #90 · Scoped evidence planning and review

Starting from `6de3f84d` (AAI-01–09, Batch 02, S2-03, S3-04,
S5-01/02/05/09 and S7-01–05). Verify the four existing authenticated RPC
contracts for thread choices, citation receipts, specialist capacity and
local group inputs. Keep SQL authority and deny unknown calls. Preserve
explicit source isolation even for similar outputs, offer reviewed revisions
on five clients and test source identity, scope, budgets and fallback behavior.
Do not authorize execution, hosted transfer or quota use from a suggestion.

**Implementation evidence**

- `0e3f6a11` restores four caller-scoped RPCs from existing migrations
  09700, 09800, 10100 and 10200. Core rejects mismatched receipts,
  invalid conversation anchors and inconsistent available capacity.
- `57823408` adds reviewed source assignments to Next.js, Python
  compatibility, Tauri, SwiftUI and Compose. Saving uses the existing
  revision contract, preserves history and requires renewed clarification.
  Similar outputs retain distinct evidence scopes.
- `5bbc033a` preserves original positions across ordered and weighted
  grouping. A suggested split requires full coverage within estimated
  byte limits and real required destinations. Measurement still applies.
- `17b0db65` rejects an expanded coordinator prompt even when its digest
  matches the returned text. Launch preview checks source versions, chunk
  positions, citations and destinations against the retained intake.
  Current policy and local capacity remain mandatory.

**Local verification requested by the owner**

Core passed 1,108 tests plus 34 subtests with the Chromium check enabled
and 12 warnings. The 30 focused evidence tests include proposal and launch
preview with simulated PostgREST, reference reads and local measurements.
Web passed 369 tests with 16 skipped using two workers and a 20-second
test timeout. TypeScript and Next.js production build passed with local
settings and existing warnings. Desktop TypeScript and Vite passed.
Swift and Kotlin passed syntax parsing only. Go gateway tests and vet passed.

Isolated PGlite checks used fixture tables and dependencies for thread
scope and redaction, cancellation, fresh, held and stale capacity, exact
node inputs, coordinator isolation, optional destinations and stale graph
rejection. Text citation checks covered receipt reuse and invalidation after
a lifecycle change. The unused vector variable was declared as text in
that fixture. Vector and hybrid retrieval, the full Supabase chain and
live tenant isolation remain unverified.

**Open gates**

No phase, batch or AAI completion status changed. Mixed and conditional
evidence, durable clarification and compaction RPCs, multi-host recovery,
native builds and device tests, real Rust sandbox and GPU execution and
authorized strict-free provider checks remain open. No new migration,
hosted database change, deployment, provider call or merge was made.

### PR #90 · Clarification history and retained answer review

Starting at `0bfb87cf`, continue Batch 02 and AAI-02/03/04/06/07/08/09
(S2-03, S3-04, S5-01/02/05/09 and S7-01–05). Read versioned answers
through the existing caller-scoped intake, distinguish objective IDs from
request IDs and make matching earlier answers reviewable on all five
clients. Check stale, malformed and foreign responses, cancellation,
scope changes and explicit submission. Reconcile the conversation
candidate path with the metadata that SQL actually releases. Preserve the
separate execution and strict-free review gates.

Extend the same review path for Batch 02 source compaction. Reconstruct
stage measurements from retained proposals in caller scope. Check proposal
version, original positions and digests, preserve the reviewed plan, hide
invalid suggestions and keep grouped estimates separate from measured usage.

**Implementation evidence**

- `e87e9936` reconstructs intake answers from scoped version receipts and
  makes matching prior answers available for explicit local review.
- `37e2b107` reconciles the AAI-01 turn contract with the SQL projection.
  Comparison and ranking can use retained answer text only after permission,
  current identity and strict-free settlement checks. Otherwise the review
  uses metadata or reports missing evidence.
- `f3dad4fa` adds caller-scoped candidate review in migration
  `20261216016600_objective_candidate_review.sql`. Selection, correction
  and withdrawal bind to a version, anchor and request. The ledger stores
  references. Replanning prepares a draft from current references.
- `bcf14d79` adds shortlists, removal and separate attachment as a new
  revision in Next.js, Python compatibility, Tauri, SwiftUI and Compose.
  Individual attachment stays available without the new review function.
- `fc59fd20` adds optional work notes in all five clients and migration
  `20261216016700_optional_release_clarifications.sql`. Each note needs
  the current proposal, graph and release digest and an eligible unstarted
  node. Notes confer no grant and leave the bound graph intact.
- `ec4f81f9` preserves the origin of each unchanged answer carried by the
  existing continuity trigger. The 32-event shortlist limit reserves enough
  space to withdraw every active selection.
- `baa06d9c` reconstructs proposed group sizes and omitted character counts
  from visible plan revisions. Core verifies the original grouping, positions
  and digest before displaying revision suggestions. Derived summaries stay
  outside the reviewed plan. They measure proposed inputs only.

**Local verification requested by the owner**

Core passed 1,173 tests plus 34 subtests with the Chromium check enabled
and 12 warnings. Web passed 372 tests with 16 skipped. Web TypeScript,
the local Next.js production build (61 static pages), desktop TypeScript
and Vite passed. Swift and Kotlin passed syntax parsing only. Go gateway
tests and vet passed. Migration staging prepared 352 SQL sources for a
local empty database and its three tests passed.

Isolated PGlite checks exercised original intake and continuity functions,
shortlist replay and conflicts, stale references, final withdrawal at event
32, optional release eligibility, duplicate and stale requests, readback
and erasure. The fixtures substitute surrounding authorization, job and
routing dependencies. The full Supabase chain, pgTAP and live tenant
isolation still require acceptance.

**Open gates**

AAI-01–09, Phases 04–21 and Batches 01–25 retain their prior completion
statuses. Mixed and conditional evidence, automatic post-release replanning,
executed compaction history, multi-host recovery, native builds and devices,
real Rust sandbox and GPU runs and authorized strict-free Gemini checks
remain open. No hosted migration, provider request, deployment or merge
was performed.

### PR #90 · Conditional evidence and reviewed compaction revisions

From `17110d3d`, reconcile the AAI-01 admission contracts and advance
AAI-02–09 in Batch 02 (S2-03, S3-04, S5-01/02/05/09 and S7-01–05).
Allow optional predicates alongside isolated local evidence only if
required outputs can reach synthesis when the optional path is skipped.
Verify predicate identity, source isolation and SQL admission. Turn
retained compaction advice into an explicit versioned edit in all five
clients. Reject stale measurements, protect original source identity and
instructions, and keep execution and hosted transfer separately authorized.

Follow the retained extraction boundary in migrations 09600, 09700 and
10100. Extend this PR's new 16800 group validation to allow exact retained
image, audio and video observations alongside text. Verify that fresh
processing, stale or foreign releases, restricted media and wrong output
assignments remain unavailable. Keep raw uploads outside the text graph.

**Implementation evidence**

- `50dd1e5d` reconciles the Python validator and migration
  `20261216016800_conditional_evidence_groups.sql` with the released
  predicate mapping in 09900. Each required specialist that feeds optional
  work must also reach synthesis through required work. Optional, root and
  synthesis nodes receive no assigned private sources.
- `9f814c57` implements `apply_compaction` in Core and migration
  `20261216016900_objective_compaction_revision.sql`. Core checks the
  latest measurements and reconstructs the proposed edit. SQL locks the
  intake, compares every position, rejects newer plans and links the
  proposal to the normal revision receipt. Replay cannot consume a second
  revision. History identifies the saved version. Execution needs a new
  proposal and separate authorization.
- `5ce383b2` exposes the reviewed edit in Next.js, Python compatibility,
  Tauri, SwiftUI and Compose. Confirmation sends only identities, version,
  digest and consent. The web panel uses separate revision keys for
  assignment, local routing, execution and results.
- `c076b1eb` extends 16800 and Core to resolve retained image, audio and
  sampled video evidence through the existing catalog and local context
  checks. Assignment metadata stays separate from release identity.
  Proposal and launch review check current media policy. Raw uploads,
  new media generation and hosted transfer remain outside this flow.
- `16e5806c` bounds each proposed group to six references, including at
  most four document chunks and two memories. A manual assignment beyond
  those limits fails before a revision is written.

**Local verification requested by the owner**

Core passed 1,194 tests and 34 subtests with the Chromium check enabled
and 12 warnings. The 56 evidence tests include authority, conditional
branches, source changes, retained media, grouping limits and idempotency.
Web passed 375 tests with 16 skipped, including confirmation, cancellation,
stale version and edited draft cases. Web TypeScript and the local Next.js
production build passed with 61 pages and existing warnings. Desktop
TypeScript and Vite passed. Swift and Kotlin passed syntax parsing only.
Go gateway tests and vet passed. Offline staging prepared 354 migrations
and all three staging tests passed.

Local PGlite runs submitted actual Core proposals to the staged planning
attempt, graph validation, coverage and review functions. The conditional
mixed proposal was accepted for review. The group proposal produced the
expected versioned edit. Additional fixtures covered prefix edits, replay,
stale references, request conflict, isolation, cancellation and erasure.
These runs substituted surrounding membership, entitlement, storage or
media dependencies. They do not establish full Supabase or RLS acceptance.

**Open gates**

Keep the current AAI-01–09, Phase 04–21 and Batch 01–25 statuses.
Fresh media operations, general conditional reassignment, automatic
post-release replanning, executed multi-stage compaction with measured
usage, multi-host recovery and full migration and pgTAP acceptance remain
open. Native builds and device checks, real Rust isolation, GPU execution
and authorized strict-free Gemini acceptance also remain open. No hosted
migration, deployment, provider request or merge was performed.

### PR #90 · Measured local evidence execution

Starting at `2cbb592d` on the existing integration draft. Continue Batch 02 (18, 20–27) into Batch 03 execution review across AAI-01–09, phases 04/05/10/12/13/14/16/17/19/20/21, S2-03, S3-04, S5-01/02/05/09 and S7-01–05. Restore caller-scoped retained observations, then connect reviewed evidence to actual local prompt accounting across all five clients. Accept only current matching receipts, preserve unknown measurements and distinguish unsettled reservations from observed tokens. Check stale, malformed, cancelled, erased and cross-scope reads and verify that review cannot trigger work, extend permissions or select a paid route.

Extend the Batch 02 evidence proposal check to mixed source sizes and all required local graph destinations. Keep already valid digests stable. When the original order leaves references behind, look for a complete assignment under the existing size and item caps. Exclude optional recipients, preserve source positions and require the same explicit revision, replanning and admission as before.

**Delivered on the integration draft**

- `d18199dd` restores the blocked retained-usage RPC in Core. The read
  validates ownership, proposal identity, counts and nullable times.
  Lease durations and worker receipts remain separate from CPU and GPU
  measurements.
- `078edf37` adds the caller-only read in
  `20261216017000_objective_evidence_usage.sql`. It rechecks the current
  accepted plan and retained references. It follows verified revision
  digests and the matching local answer reservation for each assigned
  output or the root. A manual source change breaks prior attribution.
  Prompt totals exclude unsettled rows and cover whole calls. They cannot
  establish per-source cost, savings or successful release.
- `9cbf4cee` displays the current settlement summary in Next.js, Python
  compatibility, Tauri, SwiftUI and Compose. Review remains read-only.
- `3734e5c7` adds a complete split search for up to twelve sources across
  required local graph outputs when the earlier grouping misses a source.
  It preserves earlier complete suggestions and the original position
  numbers. Incomplete alternatives cannot be applied.
- `6685a805` adds a transactional regression for caller privileges,
  cross-workspace denial and pre-admission reads.

**Local verification requested by the owner**

Core passed 1,235 tests and 34 subtests with Chromium enabled and 12
warnings. Web passed 378 tests with 16 skipped. Web TypeScript, Next.js
production build (61 pages with existing warnings), desktop TypeScript
and Vite passed. Swift and Kotlin passed syntax parsing only. Go gateway
tests and vet passed. Offline staging prepared 355 migrations and all
three staging tests passed. The split search matched exhaustive assignment
checks on 700 seeded examples and completed 10,000 twelve-source examples.

Disposable PGlite fixtures exercised the staged reads with mixed groups,
a saved split, a changed revision digest, cancelled nodes, grant changes,
stale graphs, workspace denial, erasure and repeated reads. The SQL test
body ran with fixture signup and authentication. These runs substituted
surrounding dependencies including knowledge lookup and worker ledgers.

**Open gates**

Keep AAI-01–09, phases 04–21 and batches 01–25 open at their existing
levels. Full Supabase migration, RLS and pgTAP acceptance, live multi-stage
execution and release, general conditional replanning, multi-host recovery,
real Rust isolation, native builds and device testing, GPU workloads and
authorized strict-free Gemini validation still require evidence. No hosted
migration, deployment, provider call or merge was performed.

## PR #90 · Objective review and sandbox recovery

2026-12-26 · In Progress · AAI-02–09 · Source changes based on `bb868379`
on `feat/thinkframe-autonomous-integration`, targeting `Develop`.

The acceptance criteria are independent consent for each pending operation,
retention of prior results, exact actor and revision binding, and no replay
when a worker loses an acknowledgement. The existing workflow, local model
and strict-free hosted authorization paths remain separate.

| Tasks | Implementation evidence |
| --- | --- |
| S2-03, S5-01, S5-04 | `348a22b1`, `360059a6`, `a72b3d50` update objective intake, hybrid route composition, evidence grouping and usage. They bind reviewed optional notes to one local prompt, retain approved ranges and trace released dependency inputs to synthesis. |
| S2-03, S5-01, S5-02 | `95bef9da`, `210f3c90` add objective tool review, live owner permissions, one-time admission, existing request lookup and cancellation. Required grants are checked before consuming a new request. |
| S3-02, S3-04 | `46fdabba` extends the read-only Go objective lookup to versioned tool reviews. Duplicate fields, trailing documents and mutation operations are rejected. |
| S4-01, S4-02, S8-01 | `e6c01906`, `3a8d36b5` enable the Rust resource API, preserve stricter process limits, refuse socket startup on failure and package missing Core and worker modules. The CPU limit applies to the process lifetime. |
| S4-05, S5-02, S5-05 | `1795c85d`, `139ebb29`, `e4214fac` bind each Rust dispatch to a current job attempt. Confirmed sibling steps receive independent receipts. The recovery projection links a terminal result to its precise audit record and returns only scoped step metadata. |
| S7-01–04 | `24ae0919`, `f150bc6d`, `e4214fac` connect Next.js, Python compatibility, Tauri, SwiftUI and Compose to note selection, tool review, request controls and recorded outcomes. |

**Forward migrations** follow the existing history through `20261216017000`
in this order. None were applied in this pass.

1. `20261216017100_reviewed_local_clarifications.sql`
2. `20261216017200_objective_tool_run_controls.sql`
3. `20261216017300_assign_reviewed_ranges.sql`
4. `20261216017400_evidence_release_chain.sql`
5. `20261216017500_aai_sandbox_dispatch_receipts.sql`
6. `20261216017600_aai_recovery_review.sql`
7. `20261216017700_aai_required_tool_permissions.sql`
8. `20261216017800_link_sandbox_outcomes.sql`

Keep the worker disabled during a future coordinated migration and upgrade.
An old worker lacks the pre-dispatch marker. The new reader leaves any
unlinked historical marker unconfirmed. Tool support remains limited to
text statistics, SHA-256 and line comparison. No provider calls or rollout
were performed. Verification counts and all existing release gates remain
unchanged, including S5-09, S7-05, database acceptance, native builds, GPU
workloads and recovery across multiple hosts.

## PR #90 · Reviewed tool execution and recovery drafts

2026-12-26 · In Progress · AAI-01, AAI-03–09. Local source includes
upstream capacity and worker availability changes `75f3e957` and `3edc234b` on `feat/thinkframe-autonomous-integration`.
The preceding table uses the local commit IDs after replaying the unpublished
work on that revision. The target remains `Develop`.

The worker must check the active lease and reviewed contract for each write.
A dependent step waits for all its required outcomes. Every successful tool
result must have an independent receipt. A reconnect can only read state.
A recovery draft and a publication each require their own confirmation.

| Tasks | Implementation evidence |
| --- | --- |
| S2-03, S5-01, S5-02 | `af48d045` binds the saved scope, dependency edges, root budget, plan validation, revision and agent assignments to the active attempt in `aai_worker.py` and PostgreSQL. |
| S4-05, S5-02, S5-05 | `de41c3dd` and `e400268e` update `aai_execution.py` and `aai_worker.py`. A ready task can start while an unrelated sibling finishes. Each agent has one active slot. CPU and memory readings can lower the original dispatch ceiling. A tool write holds its slot until the receipt is recorded. |
| S5-01, S5-05, S7-01–04 | `d6127879`, `828e5892` and `4b667827` expose job events, assigned agents, prerequisites and measured step usage through `objective_activity.py` and `objective_tools.py`. Next.js, Tauri, SwiftUI and Compose follow active requests. The Python compatibility page refreshes explicitly. |
| S5-01, S5-02, S7-01–04 | `6e5f116d` adds a local text form on five clients. `objective_intake.py` converts it to ordinary typed deliverables. `aai_pipeline.py` uses explicit operations and omits implicit personal memory retrieval. |
| S2-03, S5-05, S7-01–04 | `c10df1bf` permits one separate recovery draft from a current, confirmed proposal. The database removes completed steps, preserves remaining dependencies and refuses unresolved dispatches or a second generation. |
| S2-03, S5-02, S5-05, S8-04 | `25c541ee`, `84a0222a` and `8cb331fa` link each step to its exact draft and verify the final references. `aai_deliverables.py` renders typed answers. The existing publication route and the new reviewed command both require evidence on bound plans. |
| S8-01 | The Core image includes the activity projection and reviewed result modules. The worker still requires the isolated Linux socket, an enabled local profile and server-only credentials. |

**Forward order** after `20261216017800_link_sandbox_outcomes.sql`

1. `20261216017900_aai_bound_attempts.sql`
2. `20261216018000_aai_preflight_recovery.sql`
3. `20261216018100_aai_attempt_activity.sql`
4. `20261216018200_aai_result_release.sql`
5. `20261216018300_aai_recovery_drafts.sql`
6. `20261216018400_aai_atomic_step_outputs.sql`
7. `20261216018500_aai_dispatch_capacity.sql`

The coordinated upgrade requires the established migration staging procedure
and a drained worker. The updated worker expects a draft receipt from
`record_execution_step`. Older workers would try to write the same draft
again. Keep these versions together. Preserve prior migration history.

No database changes were applied. No verification tasks were run. The
existing release gates and historical counts are unchanged. Mixed-provider
replanning, recovery across hosts after uncertain effects, operation beyond
the three approved sandbox tools and release acceptance remain open.

### PR #90 · Local revision reports

2026-12-26 · In Progress · S5-01, S5-02, S5-05, S7-01–04.
AAI-01/03/05–09, Phases 10, 11, 13, 14, 15 and 20.

The goal is to compare two local texts through the existing reviewed
workflow. Saving must create only an intake. Both count receipts must
precede the comparison, and disputed evidence must block publication.

- Next.js, Tauri, SwiftUI, Compose and the Python compatibility page
  submit the same revision report command. The two texts share a limit
  of 495 characters after CRLF normalization. Ambiguous splits are rejected.
- Core creates two independent counts and a dependent line comparison.
  The worker uses the existing permission, capacity, retry and receipt
  contracts. No model, new permission, schema change or paid service is needed.
- Review checks each dispatch against its attempt before acting. The final
  view computes signed differences only for matching current inputs and
  linked results whose line totals agree. Publication still requires confirmation.
- Focused local checks passed on Python 3.12 (362 tests including the agent,
  objective, AAI and compatibility suites, plus 23 subtests), Vitest (15
  objective panel tests) and TypeScript (desktop and the web panel). Worker
  tests simulate RPCs and framed sandbox I/O. Python 3.13, live database and
  Rust worker integration, mobile builds and device acceptance remain open.
  No release or batch status advances from these checks.

### PR #90 · Recovery results

2026-12-27 · In Progress · S5-01, S5-05, S7-01–04.
AAI-05–09, Phases 10, 11, 13, 14, 15 and 20.

The goal is to review a recovered objective without resending completed
steps. Only the first revision of the linked recovery draft can contribute
results. It must contain exactly the previously unsent steps with the
retained prerequisites removed. Both final records must reference their
own step artifacts. A partial outcome must keep its incomplete status.

- Core checks caller, workspace, objective, plan, attempt, dispatch history
  and artifact links. A separate read has a four-second limit. If the
  draft has changed or its results cannot be confirmed, the original
  plan and its artifacts remain available for review.
- Next.js, Tauri, SwiftUI, Compose and Python compatibility show the
  recovery status on the original sandbox review. The combined answer
  identifies both plans, counts each original step once and labels the
  source of each outcome. A complete revision report can show net changes.
  This creates no publishable artifact and grants no authority to rerun.
- Local checks passed for 19 recovery cases, the compatibility form,
  16 objective panel tests and desktop and panel TypeScript. The database
  and workers were simulated. Mobile builds and live two-run acceptance
  remain open. No migration or provider change is required.

### PR #90 · Catalog response completion

2026-12-27 · In Progress · S2-01, S2-07 · Phases 06 and 07.

A completed catalog request must return even when the middleware finishes
a body read during cancellation. The disconnect watcher now checks for
shutdown before receiving again. On a real disconnect the route still
cancels and drains discovery. Operator authorization, disabled adapters
and strict-free inference eligibility are unchanged.

The two new cancellation cases and the existing catalog routes passed.
After the recovery changes in `b7d3f5c7` and this fix, the full Core API
suite passed locally on Python 3.12 with 1,283 tests and 34 subtests,
including the opt-in Chromium chat test. The suite reported 11 warnings.
All 43 web objective tests passed across the panel and run and results
routes. The tests used synthetic credentials and fixtures. No hosted
database, live provider or production release was exercised.

## PR #90 · Offline database replay

2026-12-27 · In Progress · S2-03, S5-02, S5-05 · AAI-03–09

The acceptance goal was to load the complete staged sequence and exercise
reviewed tool admission and dispatch without changing source migrations or
contacting a hosted project. The staging script now checks the original Git
blob before repairing 15 additional offline copies. It groups conditional
expressions, renames reserved local variables, disambiguates graph revisions
and dispatch IDs, and replaces the public neural wrapper while preserving
its existing private base and grants.

Six staging tests passed, including a synthetic 16-row prefix, refusal of
unrecognized SQL and preservation of applied files. A clean local replay
loaded 370 files using PGlite with PostgreSQL 17.5 and vector. Local fixtures
provided the Supabase roles, auth, storage, Vault tables and SHA-256 digest
functions. The test environment omitted the Vault and pgcrypto extension
installation statements. Both reviewed and bound AAI transaction bodies
passed with the pgTAP reporting statements omitted. They cover missing owner
permission, stale claims and capacity, changed input and outcome arguments,
duplicate outcomes, atomic draft creation and the review projection.

The dispatch test supplies a synthetic Rust result. Actual sandbox execution,
the full Supabase policy suite, target history reconciliation and native builds
remain separate checks. No target snapshot was refreshed or migration applied
to a hosted database.

## PR #90 · Dependency impact in run review

2026-12-27 · In Progress · S5-01, S5-05, S7-01–04 · AAI-03–09

The goal was to explain indirect blockers without exposing inputs or
initiating a retry. After validating the attempt, Core API follows dependency
edges in plan order. A shared prerequisite appears once for each affected
step even when two paths meet again. A dispatch without an outcome stays
unconfirmed. The summary separates required from optional work and appears
in Next.js, Python web, Tauri, SwiftUI and Compose. Older responses without
the field remain readable. Count labels also handle singular results in
both the original and combined views.

Local integration used the staged PostgreSQL sequence from `f440193f`.
A temporary adapter sent Python worker RPC arguments to local SQL functions
by name. Synthetic framed tool replies exercised a successful revision
report, an invalid input, a partial run and a run interrupted before the
first write. A simulated caller confirmed workspace publication in a rolled
back transaction. For both recoverable cases a separately confirmed draft
finished the remaining work and the original review showed all three steps
with three tool writes across the two attempts. The objective evidence usage
transaction passed separately. No live Rust socket, provider or hosted
database was involved.

The final local Core API suite passed 1,289 tests and 34 subtests, including
the Chromium chat check, with 11 warnings. All 43 web objective tests passed.
TypeScript checks covered the objective panel and desktop project. An isolated
desktop DOM check with simulated Tauri IPC rendered escaped text and cleared
the impact summary on refresh. SwiftUI and Compose changes received source
review only. Native build and device acceptance, real sandbox execution,
GPU workloads, multi-host recovery and rollout remain open.

## PR #90 · Text result verification

2026-12-27 · In Progress · S5-01, S5-02, S5-05, S5-06 · AAI-04–09

The goal was to reject plausible but incorrect results before accounting,
checkpoint reuse or reviewed publication. Core API checks UTF-8 counts,
Unicode whitespace, Rust line boundaries, SHA-256 and longest common
subsequence totals for the exact inputs. It uses the same serialization for
derived workflow inputs during execution and restoration. A disputed reply
after dispatch stays unconfirmed and cannot trigger another write.

Original and recovered comparisons show up to six groups of changed line
numbers. Repeated lines can have multiple optimal alignments. Historical
versions without matching inputs retain read-only counts without inferred
ranges. The existing text projections carry the result to the five clients.

51 targeted tests passed, including an exhaustive comparison with the
sandbox recurrence over 3,969 pairs of short sequences, 512-line cases,
workflow restoration and rejection of disputed publication. Worker tests
used framed synthetic responses. Live Rust sandbox acceptance remains open.

## PR #90 · Revision reports with SHA-256

2026-12-27 · In Progress · AAI-02–09 · S2-01, S5-01, S5-02, S5-05, S7-01–04

The goal was to distinguish two versions even when their counts agree.
The new opt-in draft requests two text counts and two SHA-256 digests over
the LF-normalized UTF-8 versions. Line comparison depends on all four
receipts. The existing report still requests only counts and line comparison.
The tool registry, permission policy, request limits and publication process
are unchanged. Next.js, Python web, Tauri, SwiftUI and Compose use the same
Core API contract. Supplementary Unicode characters count once toward the
495-character combined limit.

After the receipt checks in `702d70d9`, the Core API image needs
`text_evidence.py`. This update adds it to both explicit build lists. A
regression test checks the local imports of all copied Core API modules.
Both Core API and Python web started locally from isolated copies of their
listed Python files. No container image was built.

The local Core API suite passed 1,305 tests and 34 subtests including the
Chromium check, with 10 warnings. All 44 web objective tests passed. TypeScript
checks covered the Next.js panel and Tauri project. An isolated desktop UI
test used simulated IPC to check ambiguous separators, emoji limits, and
saving without dispatch. SwiftUI and Compose received source review only.

A disposable PostgreSQL run replayed the 370 staged sources with the local
fixtures described in [offline database replay](#pr-90--offline-database-replay).
The worker used synthetic framed tool replies and local SQL functions through
a temporary adapter. A five-step report reached workspace publication inside
a rolled-back transaction. An interruption after both counts produced a
separately reviewed recovery draft. Recovery requested only the two digests
and the comparison, and the combined view confirmed five results across
five writes. No hosted changes, external model calls or live Rust execution.
Native builds, device checks, GPU, multi-host recovery and release gates remain open.

## PR #90 · Recovery review from either objective

2026-12-27 · In Progress · AAI-04–09 · S2-01, S5-01, S5-02, S5-05, S7-01–04

A user reopening a recovery draft should be able to review retained work
without finding the original ID elsewhere. Core API checks the original's
stored link, actor, workspace, plan, revision and exact residual inputs.
A matching instruction alone gives no access. Missing evidence leaves the
draft's own history available. The additional reads have a four-second
timeout and follow one link only. They cannot queue, cancel or publish.

Next.js, compatibility web, Tauri, SwiftUI and Compose display the shared
review. The original shows the recovery attempt as of the last refresh.
Combined results require both linked finals. Reported step time includes
failed work, while dispatch counts use markers and VRAM uses the highest
individual reading. Each objective keeps its own publication controls.

Local checks passed for 1,321 Core API tests plus 34 subtests (10 warnings,
Chromium enabled), 45 web objective tests and both panel and desktop
TypeScript checks. A desktop UI exercise with simulated IPC confirmed
round-trip navigation used only read, plans and review_tools. SwiftUI and
Compose received source review only. No migrations, hosted operations,
live sandbox or device verification.

## PR #90 · Sandbox permission review

2026-12-27 · In Progress · AAI-03–09 · S2-01, S5-01, S5-02, S5-05, S7-01–04

The acceptance criteria were to explain dependency impact before queueing,
reject a confirmation after a relevant grant changes and keep worker
authorization independent. Core API compares expiry against the later of
the database observation and API clock. The confirmation covers grant
expiry in UTC and the saved operations. A grant or revocation receipt must
agree with the refreshed permission state. Previously open reviews need
one refresh before queueing.

Next.js, Python web, Tauri, SwiftUI and Compose show permission coverage,
dependency levels, blocked steps, the earliest required grant expiry and
any objective deadline. The preview makes no capacity reservation. Optional
steps remain part of the reviewed contract and can become eligible before
planning. The worker now preserves explicit permission denials as a reason
to review permissions when it records recovery. Its existing dispatch checks
and PostgreSQL remain authoritative.

Local checks passed for 1,338 Core API tests and 34 subtests with Chromium
enabled (10 warnings), 46 web objective tests, and TypeScript checks for
the panel and desktop. A Tauri UI exercise with simulated IPC checked
blocked controls, cancellation and exactly one confirmed request. Worker
tests used simulated SQL responses and framed sandbox replies. SwiftUI
and Compose received source review. No migrations or hosted changes.

## PR #90 · Optional revision digests

2026-12-27 · In Progress · AAI-02–09 · S2-01, S5-01, S5-02, S5-05, S7-01–04

Users can choose whether an unavailable digest should block their local
comparison. Next.js, Python web, Tauri, SwiftUI and Compose offer an
explicit optional SHA-256 variant. Both counts remain prerequisites for
the required line comparison. The two hash steps can run independently.
Existing drafts and the mandatory digest option keep their original
dependency graphs. No new permissions, providers or migrations.

A partial report distinguishes required completion from full success. A
verified net change requires matching count and line receipts. Both hashes
must be verified before the report says whether the normalized versions
match. Even a skipped output needs a linked record. The same rules apply
when reading an original plan and a recovery draft together. Such a combined
view stays read-only.

Local verification passed 1,343 Core API tests and 34 subtests with Chromium
enabled (10 warnings). Web passed 389 tests including all 47 objective
cases. The 16 catalog HTTP tests require the dedicated hosted fixture
and were skipped. Web and desktop TypeScript checks passed. A desktop UI
test used simulated IPC for draft saving, Unicode bounds and separator
handling. Simulated worker checks observed three sends when hashes were
denied and five when permitted. Recovery checks covered skipped and missing
receipts. Live Rust execution and SwiftUI and Compose builds remain open.

## PR #90 · Tool review conflicts

2026-12-27 · In Progress · AAI-06–09 · S2-01, S5-02, S5-05, S7-01–04

When permissions change during review, users should be able to see the
latest state without repeating a write. Next.js, Python web, Tauri, SwiftUI
and Compose handle HTTP 409 for queue and permission actions with one
read-only tool review for the same actor, workspace, objective and revision.
The refresh sends no consent, grant or digest. Users must confirm any
further change. Other failures retain the existing manual recovery path.

Local checks passed for 1,349 Core API tests and 34 subtests (Chromium
enabled, 10 warnings), 394 web tests, both TypeScript projects and six
offline migration staging tests. The dedicated hosted catalog suite
accounts for 16 skipped web tests. A narrow-screen Chromium exercise used
the React panel with a local Core API test client, simulated BFF transport
and simulated storage. A changed grant caused a conflict, one fresh review
and zero writes. Only a second confirmation queued work. Desktop UI checks
used simulated IPC. Tree-sitter parsed the edited Rust, Swift and Kotlin
sources. Native compilation and device verification remain open.
No hosted services, deployments or database changes were required.

## PR #90 · Specialist scheduling

2026-12-27 · In Progress · AAI-03, AAI-05, AAI-07, AAI-09 · S5-01, S5-02, S5-05

A ready successor must be able to overlap an unrelated sibling when
capacity permits. Python now finds a minimum chain cover per source and
capability, following dependencies through other specialists. Extra chains
share slots over the worker limit. GPU-only assignments retain one identity
per scope and all GPU work retains the shared device lock. The scheduler
prioritizes required paths independently of optional tails. Elapsed step
measurements use a monotonic clock.

All 157 local AAI tests passed with 10 warnings. The receipt tests cover
actual overlap with a simulated tool, indirect dependencies, tie ordering
and duration rounding. An exhaustive local check compared identity counts
to independent sets across 126,976 combinations of five-node ordered DAGs,
nonempty specialist subsets and slot limits 1–4. Live worker capacity and
end-to-end performance remain unverified.

## PR #90 · Attempt timing

2026-12-27 · In Progress · AAI-05, AAI-07–09 · S5-01, S5-02, S5-05, S7-01–04

The assignment view should distinguish elapsed job time from summed step
time. Core API uses the bound attempt and job finish timestamps when ordered.
It computes a longest required path after every required step completes,
counts shared prerequisites once and groups recorded usage by assigned
agent. This measures neither speedup nor queue latency. No new telemetry
or user inputs leave the scoped review. Next.js, Python web, Tauri, SwiftUI
and Compose all accept older reviews without the new measurements.

Local checks passed 1,359 Core API tests and 34 subtests with Chromium
enabled and 10 warnings, 394 web tests, both TypeScript checks and six
migration staging tests. The 16 hosted catalog tests remained skipped.
Chromium rendered a completed recovery and incomplete original in both
the narrow React panel and desktop controls using Core API output with
simulated storage and transport. Each exercise made three objective reads
and no writes. Tree-sitter parsed Swift, Kotlin and Rust. Native builds,
device checks and live measurements remain open.

## PR #90 · Worker planning evidence

2026-12-27 · In Progress · AAI-02–07 · S5-01, S5-02, S5-05

Worker preparation checks the retained objective and integration scope,
then requires a recorded intent assessment for the same workspace, actor,
objective, complexity and step count. A preview still works without the
privileged write. A single explicit operation is simple. A fork or join
is complex. Other multi-step plans are moderate. These labels confer no
permission or extra slots. Unsupported optional outputs do not turn
instruction keywords into new required capabilities.

Empty plans and repeated dependencies fail local validation. Execution
checks every runnable assignment and the supplied topological order
before acquiring any capability fence. Simulated worker cases cover
missing, malformed, rejected, foreign and mistyped assessment responses
with no tool writes. Core API passed 1,381 tests and 34 subtests with
Chromium enabled and 10 warnings. Hosted worker acceptance remains open.

## PR #90 · Dependency graph receipts

2026-12-27 · In Progress · AAI-03–07, AAI-09 · S2-03, S5-01, S5-02, S5-05

A single node with zero edges reproduced the original node count of zero.
Stage `20261216018600_aai_graph_receipts.sql` after 18500 with the existing
history procedure. It checks nodes, edges and order against the actor's
validated plan and serializes repeated writes on that plan. An identical
repeat returns the original graph. Conflicting records are left intact.
The Python worker checks scoped counts and recognizes the exact legacy
receipt shape where the node field counted edges. No existing migration
changed. No hosted migration or activation occurred.

All 371 staged sources replayed in disposable PGlite with vector, fixture
Supabase roles and tables, auth and digest functions. Vault and pgcrypto
extension installs and pgTAP reporting were omitted. The reviewed
execution, bound dispatch and graph receipt test bodies passed. Python
planning RPCs ran through a local transport against the staged SQL under
the service role. Three worker runs exercised claim, plan, dispatch,
persistence, finish and caller review with simulated capacity and Rust
replies. The full report completed 5/5 required steps. Denied optional
hashes left 3/3 required steps complete. Two failed prerequisites blocked
the comparison with 2/5 required steps complete.

Local checks passed 1,390 Core API tests and 34 subtests with Chromium
enabled (10 warnings), 394 web tests, both TypeScript checks and six
migration staging tests. The 16 hosted catalog tests stayed skipped.
Native builds, live sandbox verification and hosted acceptance remain open.

## PR #90 · Allocation receipts

2026-12-27 · In Progress · AAI-04–07, AAI-09 · S2-03, S5-01, S5-02, S8-06

Require the validated graph before allocating the root budget and
verify each specialist against the same plan. Token estimates add across
assigned work. VRAM uses the peak under the shared device lock. Exact
repeats recover the original row. Changed budgets, overlapping assignments
and foreign scope fail without replacing records. Core API checks the
logical budget key separately from the row ID and accepts only the exact
14300 legacy field set when scoped fields are absent.

The isolated 372-migration rehearsal passed four SQL assertion blocks.
205 focused AAI tests and six migration staging tests passed. Hosted
concurrency and real sandbox acceptance remain open. No release gate changed.

## PR #90 · Unconfirmed tool outcomes

2026-12-27 · In Progress · AAI-06–09 · S5-01, S5-05, S7-01–04

Use checked dispatch history to identify unconfirmed steps, including a
leaf with no dependents. Running jobs advise waiting. Cancellation and
terminal states advise verification before any retry. Older history
without step identities stays generic. Contradictory success and missing
receipts stop the review. The linked original shows the recovery warning.
No review grants permission or resubmits a job.

76 focused Python tests and 394 web tests passed. The 16 hosted catalog
tests remained skipped. Web and desktop type checks passed. In Chromium,
the React and Tauri panels showed an unresolved result and cleared the
notice after refresh. Each used four reads with simulated transport
and no writes. Swift and Kotlin parsed. Native builds remain open.

## PR #90 · Planning decisions

2026-12-27 · In Progress · AAI-03–07 · S5-01, S5-02, S5-05

Require explicit Boolean decisions for dependency validation, eligibility
and runtime compatibility. A positive decision cannot also report errors
or incompatibilities. Only an explicit denial can drop an optional tool.
Malformed permission checks before dispatch prevent the write. A malformed
check after a write leaves the outcome unconfirmed and prevents replay.

13 simulated planning cases reproduced failures before the change. All
passed after the repair with no bound attempt or tool writes. Two further
cases covered permission changes around a write. All 220 focused AAI tests
passed. A local Python worker used the 372 staged migrations in PGlite
with simulated Auth, PostgREST transport, capacity and Rust replies.
Repeating graph, budget and agent calls with new request IDs returned
identical receipts. A complete report finished 5/5 required steps. Denied
optional hashes left 3/3 required steps complete. Two failed prerequisites
blocked the comparison with 2/5 required steps complete. Live sandbox
and hosted acceptance remain open.

## PR #90 · Rust sandbox recovery

2026-12-27 · In Progress · S4-01–03, S4-06–07, S5-02, S8-01 · AAI-06–09

The sandbox locks its dedicated directory while serving. Provision the
local bind mount with mode 0700 and owner UID 65532. Give clients read-only
mounts. Only a single-link, same-owner 0600 socket at the fixed address
that refuses a connection is eligible for removal. Other files, symlinks,
active listeners and lock conflicts stop startup. No request selects a
path. Compose and local Terraform allow three failure restarts. The
five-second CPU limit still covers the process lifetime. A restart neither
authorizes nor resubmits a job. Keep unresolved dispatches under review.

The locked Rust 1.92 release build and Clippy passed. Three Rust tests
passed, including framed exchanges and file preservation. The named
listener restart test stopped at socket creation with EPERM in this
environment. Five Python worker cases completed 34 exchanges with compiled
Rust over connected Unix socket pairs, including probes. SQL and capacity
were simulated. To repeat against a dedicated named sandbox, run
`THINKFRAME_TEST_SANDBOX=true python -m pytest -q tests/test_aai_tool_wave.py -k live_rust`
in apps/core-api. Container restart and hosted acceptance remain open.

## PR #90 · Workflow results

2026-12-27 · In Progress · S4-03, S5-02, S5-06 · AAI-06–09

Reject duplicate reply fields, mismatched invocation IDs and errors from
unrelated tools before recording a result. When a marker already exists,
an ambiguous reply remains unconfirmed. Check JSON keys against the
literal or derived source and compare inspected media with its byte count,
digest and header. Rendered graphics must match the requested palette and
audio must match the duration. These checks do not reconstruct every pixel
or audio sample.

The local suite passed 1,432 cases and 34 subtests with six skips. The
expanded evidence file then passed 14 cases. Five worker scenarios passed
against the compiled Rust exchange over paired sockets with simulated SQL
and capacity. Additional direct exchanges covered JSON, MP4, PNG, PCM WAV
and a rendered graphic. Named listener and hosted acceptance remain open.

## PR #90 · Single-text summary and execution receipts

2026-12-27 · In Progress · AAI-02–09 · S5-01, S5-02, S5-05, S7-01–04

Next.js, Python compatibility, Tauri, SwiftUI and Compose offer counts
with optional SHA-256. Saving creates a local-only draft. The worker
retained counts and requested permission review when hashing was denied.
With both grants it recorded both results. The original summary still
requires both. Planning, dispatch and review reject duplicate JSON fields
and non-finite numbers. Three ambiguous artifact responses stopped before
publication. An uncertain dispatch did not trigger a replay.

Rechecked against 391110e1. Core API passed 1,445 tests with eight
skipped and 34 subtests passed. Web passed 395 tests with 16 skipped.
Web and desktop TypeScript checks passed. Swift and Kotlin parsed.
Three locked Rust tests passed. A temporary harness ran all seven worker
scenarios through 42 compiled Rust exchanges over paired Unix sockets,
including probes, with simulated SQL and capacity. The environment
denied named listener binding. Native builds, listener restart and hosted
acceptance remain open. No migration or rollout.

## PR #90 · Windows desktop

2026-12-27 · In Progress · S7-01, S7-04

The previous tauri-build 2.5.3 conflicted with Tauri 2.13.0. The new
2.8.1 pin and Cargo lock resolve the Windows dependency graph, including
cargo-platform 0.3.3 for compatibility with the build toolchain. npm ci
and the TypeScript/Vite build passed. Tauri CLI converted the existing
brand SVG to ICO and PNG. The launcher reports the configured workspace
address without implying connectivity.

Rust 1.92 on Linux produced a Windows x64 GNU development executable
with embedded assets and WebView2Loader.dll. The optional signed-updates
feature passed cargo check without a signing key or release operation.
Chromium with simulated native commands exercised all 24 destinations,
appearance loading, disabled update and clear controls and local draft
handling. Windows execution, real secure storage, signing, installer,
other platforms and device acceptance remain open.

## PR #90 · Shared execution decoder

2026-12-27 · In Progress · S4-03, S5-02, S5-06 · AAI-06–09

Use the execution decoder introduced in aefd2d34 for sandbox replies
and the source of restored JSON field lists. Reject overflowing numbers
and duplicate keys at every nesting level. The focused worker and
evidence suite passed 250 tests. The seven opt-in cases passed separately
through 42 paired-socket Rust exchanges with simulated SQL and capacity.
Named listener restart remains unverified.

## PR #90 · Reviewed tool permissions

2026-12-27 · In Progress · S2-03, S5-02, S5-05, S7-01–04 · AAI-03, AAI-06–09

Show owners which required and optional steps would gain or lose access,
including indirect dependencies, in Next.js, Python compatibility, Tauri,
SwiftUI and Compose. Confirm the selected tool and direction against the
reviewed operations and relevant grant expiries. Core API rejects a stale
decision before the write. SQL rechecks the target under lock. A conflict
refreshes the review without resubmission. Queue authorization remains
separate.

Core API passed 1,462 cases and 34 subtests with eight skips. The final
permission and recovery selection passed 103 cases. Web passed 397 tests
with 16 skips. Web type checking and the desktop TypeScript/Vite build
passed. Swift and Kotlin parsed. Six staging tests and five rollback
groups passed through migration 18800 in disposable PostgreSQL 17.5.
See [activation order](../DATABASE_MIGRATIONS.md#reviewed-tool-permissions).
No hosted migration, device build or deployment.

## PR #90 · Permission coverage across dependencies

2026-12-27 · In Progress · S5-02, S5-05, S7-01–04 · AAI-02–03, AAI-06–09

Show missing grants across joins and identify the earliest permission
expiry or objective deadline. Exclude paths needing non-sandbox work.
Reject queue or permission changes after a change to the reviewed
intake, including ceilings or intent. Equivalent UTC offsets remain
valid. All 31 admission tests passed using simulated caller storage.
The five clients render the existing permission review list. No schema
or deployment changes. Platform acceptance remains open.

## PR #90 · Publication after cancellation

2026-12-27 · In Progress · S5-01, S5-02, S5-05 · AAI-06–09

Require a completed execution with no cancellation and a boolean outcome
matching all step receipts. Preserve read-only results, block disputed
recovery joins and retain support for confirmed optional omissions.
Admission, revision, recovery and deliverable tests passed 123 cases
using simulated storage. The SQL release check remains authoritative.

## PR #90 · Live permission and timing evidence

2026-12-27 · In Progress · S5-01, S5-02, S5-05 · AAI-04–09

Trace missing grants through pending dependencies on each active read
without inferring a failure or reclassifying previous dispatches. Suppress
the warning on cancellation. Only report queue and assignment intervals
for a unique, ordered queue-to-claim pair on the current attempt.
Activity and recovery passed 57 tests. Core API passed 1,471 tests and
34 subtests with eight skips. No migration or new authority.

## PR #90 · Review after conflicting writes

2026-12-27 · In Progress · S5-02, S5-05, S7-01–04 · AAI-06–09

Extend the same-revision conflict read to tool cancellation, publication
and recovery draft save across all five clients. No confirmation or
mutation data is forwarded to the read. Clear the Next.js intake when
switching workspaces and pause polling on actor mismatch.

Core API passed 1,480 tests and 34 subtests with eight skips. The opt-in
Chromium case passed separately with synthetic services. Seven cases
require a dedicated live Rust sandbox. The isolated Next.js intake panel
passed 33 tests and strict TypeScript checking. Desktop TypeScript and
Vite built. Swift, Kotlin and the Rust bridge parsed with tree-sitter.
Native builds, device acceptance and hosted verification remain open.
No migration or deployment.

## PR #90 · Queued sandbox permissions

2026-12-27 · In Progress · S2-03, S4-03, S5-01/02/05, S7-01–04, S8-06 · AAI-03–09

Migration 18900 records the permission set with the existing durable
request. Core compares the reviewed set on submission and permission
changes. The worker intersects that set with live permissions before
planning and authorization. The SQL marker checks the original expiry
and issuing membership under lock. All clients display scope changes.

Isolated PostgreSQL 17.12 and PostgREST 13.0.7 ran all eight shortcuts
with five concurrent queue submissions and four publication requests
per objective. Each produced one job and one publication receipt identity.
A grant added after queueing no longer dispatched the optional hash.
The harness used synthetic identities, fixed CPU/RAM evidence and Rust
socket pairs. A named listener, hosted services and devices remain pending.

## PR #90 · Unsent optional work

2026-12-27 · In Progress · AAI-04–09 · S2-03, S5-01/02/05, S7-01–04, S8-06

Migration 19000 and Core now agree on a separate draft for optional
outputs that were never dispatched. A missing or disputed original
synthesis blocks a new draft in Core. All five clients show the change
in requirements before confirmation. A new run requires its own review.
Isolated PostgreSQL, PostgREST, Python and paired Rust exchanges exercised
a summary and a revision report. Three simultaneous saves per case
returned one draft. Separate authorization produced two and five total
dispatches respectively. Both review directions returned the same results.
The isolated 375-migration rehearsal passed five rollback groups.
Physical device checks and hosted acceptance remain open.

## PR #90 · Measured dispatch capacity

2026-12-27 · In Progress · AAI-04/05/07–09 · S2-03, S5-01/02, S7-01–04, S8-06

Migration 19100 captures occupied slots under the job lock, including
the new marker until an outcome is recorded. Core omits partial or
inconsistent samples from the shared performance view. Five clients
already render this list. The 376-migration rehearsal passed five
rollback groups. Isolated PostgreSQL and PostgREST with paired Rust
exchanges ran the same five-step revision report six times. Alternating
synthetic capacity of one and two CPUs at 512 MiB gave peaks of one
and two reservations respectively. All six answer sets matched.
Assignment-to-finish samples in milliseconds were 541, 372, 650 at
width one and 404, 374, 473 at width two. Reservation overlap does
not establish simultaneous CPU work or a general speed improvement.
Physical hardware, listener and operational acceptance remain open.

## PR #90 · Verified knowledge excerpts

2026-12-27 · In Progress · AAI-02/03/06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Migration 19200 preserves full-reference caps and the 2,000-byte assembled
prompt limit. Only a validated excerpt enters the reviewed context. The
Core planner counts escaped JSON bytes and retains Unicode boundaries.
The 377-migration rehearsal passed six rollback groups. PostgreSQL rejected
a changed source digest, altered span, private read by another member,
expired memory and oversized prompt. Three isolated FastAPI and PostgREST
cases with Tamil, emoji and quotation marks each returned version two from
three concurrent saves of the same revision. Each next proposal confirmed
the retained reference. No job started. Model availability and physical
device acceptance remain open.

## PR #90 · Evidence sizing and concurrent revision requests

2026-12-27 · In Progress · AAI-02–04/06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Core checks the private text envelope separately from inference capacity
and reports measured bytes in shared plan review. Only recognized database
size errors and measured byte or token pressure can suggest omissions.
The revision reader requires an exact matching request and revision
before asking SQL to confirm a concurrent save without mutation.

In isolated Core, PostgreSQL and PostgREST, a 1,395-byte input stayed
intact while the text worker was offline. Emoji, escaped quotation marks
and Tamil yielded revised inputs of 1,472, 1,474 and 1,474 bytes. Repeated
parallel saves recovered one revision. Two complete chunks and two
reviewed ranges each reached separate assignments without starting jobs.
The Windows x64 desktop debug build cross-compiled. Launch on Windows,
the named Rust listener, mobile builds and hosted acceptance remain open.

## PR #90 · Per-operation evidence budgets

2026-12-27 · In Progress · AAI-02–06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Migration 19300 measures each serialized group by source position in the
same private resolver used for authorization. Core combines that size with
the graph prompt fields. The preview exposes only sizes and destinations
through shared review notes. Missing, reordered or changed measurements
for a previously measured launch require review. Older unmeasured plans
still receive fresh checks when the resolver is available.

Isolated PostgreSQL, PostgREST and Core preserved a 616-byte coordinator
and a 1,373-byte specialist while an independent 2,432-byte specialist
was reduced to 1,357 bytes by a confirmed revision. A second case retained
two full chunks. A third retained both reviewed excerpts through separate
group assignment. No job started. The 378-migration rehearsal passed all
six rollback groups. These figures exclude future dependency releases.
Final joins, native devices, GPU workers and hosted acceptance remain open.

2026-12-27 · In Progress · AAI-02–06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Core records fixed and minimum joined input sizes. It checks older reviews
against their original fixed measurements and enforces the current lower
bound at launch. Isolated checks covered the 2,000-byte boundary and
multi-parent serialization. Local PostgreSQL and PostgREST rejected a
1,962-byte fixed assignment requiring at least 59 more bytes. A reviewed
revision reduced its minimum to 1,416 bytes, preserved the other 1,432-byte
minimum and queued no work. Real release lengths remain unknown at planning.

2026-12-27 · In Progress · AAI-02–06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Migration 19400 and Core let the five review surfaces identify oversized
groups even when no full context can be serialized. Local PostgreSQL and
PostgREST rejected a different actor, a stale version and a missing later
document. Three confirmations with the same request ID saved one revision,
kept the second source intact and queued no jobs. The 379-migration replay
passed six rollback groups. Hosted and device acceptance remain open.

2026-12-27 · In Progress · AAI-02–06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Core projects the full cost of an assigned text revision in shared review
notes. Its nested JSON estimates matched the next local PostgreSQL preview
for escaped inputs, plain documents, a mixed memory group and a retained
24-character excerpt. Two escaped references previously produced a
2,621-byte revision. The new review predicted 1,755 bytes, and the saved
revision measured 1,755 bytes. A separate 2,179-byte group retained one
whole reference and fit at 1,759 bytes. No provider or device was used.

2026-12-27 · In Progress · AAI-01–05/07–09 · S2-03, S5-01/02, S7-01–04, S8-06

Next.js, Python compatibility, desktop, Apple and Android now gate review
actions on the current intake revision and plan blockers. The web and
desktop clients recheck the saved proposal after an execution preview.
Local tests covered 14 web and desktop interactions and five Python
review cases. A direct sandbox workflow rejected a late preview, and a
separate run admitted one job after three concurrent confirmations.
One Rust exchange produced a successful result. Replaying the request
did not start another job. Mobile parsing passed, device acceptance remains open.

2026-12-27 · In Progress · AAI-01/04/06–09 · S2-03, S5-01/02, S7-01–04, S8-06

Core checks a successful workflow against caller, workspace, objective,
deadline, single result node and original tool input. Five clients display
the resulting text as data. Local PostgreSQL, PostgREST and the durable
workflow worker executed text counts, SHA-256, JSON keys, line comparison
and media metadata once each through the Rust handler on socket pairs.
Repeated reads and confirmations did not execute again. Missing access,
mismatched inputs, foreign jobs, malformed outputs and HTML-like keys
were checked separately. Native devices and named-socket integration
remain unverified.

### 2026-12-27 · AAI-02–09 · S2-03, S5-01/02, S7-01–04, S8-06

Saved objectives use a caller-scoped, non-binding graph read after active
jobs finish. The answer preserves exact text boundaries, flags missing
citations and excludes private prompts. Local PostgreSQL release functions
with a synthetic graph and source fixture verified two retained parts and
their manifests. Core and client checks covered altered history, stale
revisions, failed reads and escaped rendering. Native device and model
execution acceptance remains open.

### 2026-12-27 · AAI-02/04/06–09 · S2-03, S5-01/02, S7-01–04, S8-06

A separate authenticated read checks the accepted direct plan, current
input authority and release digest before returning an answer to Core.
PostgreSQL and PostgREST with synthetic jobs verified 918-character
local results, partial output, expiry, owner and revision isolation,
cancellation and withholding of unsettled hosted output. No inference
provider was contacted. Hosted acceptance remains open.

### 2026-12-27 · AAI-02/06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

Core reads displayed ODS cell text with bounded range labels and ODP
slide text without executing formulas or importing notes. Local converter
and API checks covered ODS, ODP, ODT, DOCX, XLSX, PPTX and denied access.
Desktop preview requires explicit insertion, checks session scope and
protects unsaved edits. Android and Apple pickers use the existing private
preview endpoint. Native device acceptance remains pending.

### 2026-12-27 · AAI-06/08/09 · S2-03, S5-01/02, S7-01–04, S8-06

All five clients use the authenticated library for a private saved
version. Core produces a bounded file in memory and returns the owner,
revision, format and SHA-256 digest. Local PostgreSQL and PostgREST
checks exercised real saves and rejected stale and foreign reads.
Independent readers opened all four formats. Small DOCX, XLSX and PPTX
files round-tripped through the isolated previewer. PDF uses a limited
font and rejects unsupported text. Device file pickers, the Python 3.13
container build and release acceptance remain unverified.

## PR #90 · Private Studio copies from saved objectives

2026-12-27 · In Progress · AAI-02/04/06–09 · S2-03, S5-01/02, S7-01–04, S8-06

All five intake screens submit a reviewed digest and revision. Core
rechecks the authenticated scope, current release and byte budget.
The library creates a private document at revision one. A duplicate
confirmation succeeds only for the same unmodified version. No new RPC,
provider request or hosted migration is required.

Local PostgreSQL and PostgREST checks exercised complete and limited
answers and five Rust operations. Concurrent confirmations produced one
version. Edited documents, expired sources and false confirmations
blocked reuse. Mocked graph tests covered continuation receipts and
citation warnings. Device acceptance remains open.

## PR #90 · Released graph input limits

2026-12-27 · In Progress · AAI-02–09 · S2-03, S5-01/02/05, S7-01–04, S8-06

Core measures the same JSON used for route admission after validating
the dependency receipts, omission lists and any prior synthesis. This
measurement cannot authorize work. Additional evidence, optional notes
and restored instructions still require the existing exact route checks.
An oversized released input is rejected before model discovery. The
readiness flag continues to describe dependency state.

Isolated API checks covered 1,999, 2,000 and 2,001 bytes, Unicode, escaped
characters, partial results, continuation and up to fourteen sources.
Next.js and compatibility view checks retained cancellation. No migration
or provider call. Device, GPU and full deployment acceptance remain open.

## PR #90 · Review smaller final inputs

2026-12-28 · In Progress · AAI-02–09 · S2-03, S5-01/02, S7-01–04, S8-06

Core compares serialized costs with 240 plain ASCII bytes per release
and offers the smallest prefix of terminal branches that fits a single
summary and final synthesis. The five intake screens use the existing
revision contract. Earlier approvals cannot start the revised plan.
Extra context and non-ASCII releases still need exact measurement.

Local PostgreSQL and PostgREST preserved all original steps across
six to nine parallel tool results. Replays kept one revision and created
no jobs. Core and web suites, client interaction checks, TypeScript and
the Windows desktop build passed. Swift and Kotlin were parsed only.
No eligible local model was present for live inference.

## PR #90 · Intermediate graph input review

2026-12-28 · In Progress · AAI-02–09 · S2-03, S5-01/02/05, S7-01–04, S8-06

The planning projection measures intermediate local and Gemini prompts
using the same 240-byte excerpt scenario as the final answer. Fixed
tool arguments are excluded. Only one oversized local join is eligible
for the revision. The replacement keeps the caller's dependency order,
all original operations and the original final consumer.

Local PostgREST tests exercised six, seven and eight inputs in reverse
order, fresh proposals, idempotent revision replay and stale edit denial.
There was no eligible local model for inference. Multiple oversized joins,
native device acceptance and actual release sizes need separate review.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Private tool results

Local PostgREST and Rust worker runs exercised concurrent private saves
of six results and rejected stale or unconfirmed copies. Browser checks
covered conflict refresh and mismatched receipts. Core and web suites,
TypeScript and desktop builds passed. Mobile syntax passed. Device
acceptance and live platform verification remain open.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04 · Shared summaries

Local PostgREST accepted 13 revisions with six to eight inputs and
withheld two that exceeded the deliverable limit. Ordered dependency
expansion, replay, stale writes and zero dispatch were checked. The
existing seven single-step cases also passed. Core and web suites,
desktop builds and mobile syntax checks passed. Projected sizes still
require exact release checks and model and device acceptance.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Two-run reports

PostgREST and local Rust workers verified a two-step recovery and
a five-step comparison. Three simultaneous confirmations produced
one private revision per report. Cross-run requests, substituted
digests, missing consent and replay after a Studio edit failed.
All five clients have controls. Core, web, focused browser checks,
desktop builds and mobile syntax checks passed. Native device
acceptance remains open.

## 2026-12-28 · S2-03, S7-01–04, S8-06 · Report exports

Two private recovered reports were downloaded from local PostgREST-backed
Core in all four formats. The PDF text matched each report after removing
layout whitespace, including line change arrows. Tests covered measured
widths, literal spacing, page limits, foreign workspace denial, stale
revisions and the Tamil DOCX fallback. Desktop builds, Core, web and
Swift/Kotlin syntax checks passed. Native file pickers need device checks.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Continuation citations

Forward migration 20261216019600 extends private graph review. Core
also checks the IDs against the verified parts before presenting them.
Six local PostgreSQL scenarios used fixture upstream graph data and
actual retained release receipts. They covered earlier and later gaps,
embedded and split IDs, both missing, and erased history. Local Core,
web, TypeScript, desktop and mobile syntax checks passed. No hosted
migration was applied. Device and live inference acceptance remain open.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Private reference copies

In Progress. Core and all five clients distinguish plain and referenced
Studio copies. A local PostgREST fixture with partial coverage yielded
two private documents from eight concurrent confirmations. Both PDF
exports, size limits, replay and edited document conflicts were checked.
Core and web suites, TypeScript, desktop build and Windows cross-build
passed. Swift and Kotlin syntax checked. Device validation remains open.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Reopen private copies

In Progress. Forward migration 20261216019700 adds a bounded author-only
metadata read and skips extra tool lookups for empty libraries. No hosted
change. Disposable Postgres and PostgREST verified ownership, revision
conflicts, deletion, five Rust tools and both two-run recovery cases.
Invalid and unavailable status responses did not acknowledge new copies.
Core and web suites, TypeScript and desktop builds passed. Native mobile
syntax checked. Hardware and device acceptance remains open.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Restore Studio revisions

In Progress. Forward migration 20261216019800 binds review to the source
and current private versions and uses the library lock for the append.
Core, OpenAPI, Next.js, Python compatibility, Tauri, SwiftUI and Compose
support review and explicit restoration. A local 100-version PostgREST
exercise covered deep history, actor mismatch, changed and recreated
documents, Unicode and six racing confirmations with one append. Core,
web, focused browser-component and form checks, TypeScript and desktop
builds passed. Mobile syntax checked. No hosted migration or device run.

## 2026-12-28 · S2-03, S5-01/02, S7-01–04, S8-06 · Shaped PDF text

In Progress. The Core image includes local Noto fonts and a bounded
one-shot PDF helper. Other Linux installations need libpangocairo,
fontconfig and fonts covering the requested scripts. The five clients
explain the DOCX fallback. Local PostgREST export, Tamil and Telugu
text extraction, Arabic layout, long-line and page bounds, absent glyphs,
Core, web and desktop checks passed. No Docker image or mobile device run.

## 2026-12-28 · S2-03, S3-02/04/06, S5-01/02, S8-06 · Unambiguous commands

In Progress. Core checks JSON field uniqueness before typed validation.
The maintenance and bridge image manifests include the decoder and the
maintenance service includes receipt recovery. Local checks covered
isolated imports, HTTP commands, bridge fixtures, Next.js, Go build and
vet. Live gRPC remains open. One Go test still expects a duplicate
operation to be forwarded, which the scoped gateway rejects.

## 2026-12-28 · S2-03, S4-01, S5-01/02, S8-06 · Model decisions and worker receipts

In Progress. Shared strict decoding covers planner interpretation, delegation,
reassessment, embedded workflow commands, media designs and durable worker
responses. Offline checks covered the direct fallback, valid specialist
selection, nested duplicates, malformed Unicode and approval bounds.
All four local Python service import checks passed. Live inference remains open.

## 2026-12-28 · S2-03, S4-01, S5-01/02, S7-01–04, S8-06 · Conditional knowledge searches

In Progress. Migration 20261216019900 checks fixed queries against the
fenced workflow and its saved conditions. Counts and excerpts come from
one snapshot. Five clients can prepare a fallback search. Next.js reads
the full workflow catalog and prevents silently removing prerequisites.

A disposable PostgreSQL 17 and PostgREST run exercised seven steps through
Core, the worker and Rust, including both fallback outcomes, Tamil text,
checkpoint replay, expiry and stale lease denial. The released result
matched the saved output. All 384 staged migrations replayed locally.
Mobile syntax checks passed. Device acceptance and hosted rollout remain open.

## 2026-12-28 · S2-03, S4-01, S5-01/02, S8-06 · Local workflow handoff

In Progress. Migration 20261216020000 binds the reviewed manual prompt to
the selected workflow result and checks input and condition dependencies
in the same transaction as admission. The schedule dispatcher uses the same
source checks and existing node_unavailable receipt. Local PostgreSQL and
PostgREST runs covered racing confirmations, cross-actor denial, changed
prompts, expiry, independent branches and single-use trigger dispatch.
No hosted change or actual model inference was performed.

## 2026-12-28 · S5-01/02, S7-01–04, S8-06 · Reviewed workflow continuation

In Progress. The five clients use the workflow_objective command with
explicit user action and a caller-scoped local run. Checks covered the
Python form, Next.js type check and web tests, desktop identity and
uncertain receipt handling, a Windows cross-build and mobile syntax.
The source check requires 20261216020000. Mobile builds and live local
inference still require the corresponding SDKs and a registered model.

### 2026-12-28 · PR #90 · Reviewed workflow citations

In Progress · S2-03, S4-01, S5-01/02, S7-01–04, S8-06 · AAI-04/06–09.
The five clients submit ranks only. Core reconstructs the selection and
submit_workflow_citations verifies it against current authorized results.
Local PostgreSQL and PostgREST checks with the Rust worker covered large
Tamil excerpts, stale omitted hits, changed ranks, concurrent retries and
caller isolation. Web and desktop checks covered preview and retry identity.
Mobile syntax was checked. Device builds and real inference remain open.
No hosted migration was applied.

### 2026-12-28 · PR #90 · Local planner and reservation binding

In Progress · S2-03, S5-01/02, S8-06 · AAI-02–05, AAI-07–09.
Local planner, direct dispatch and durable replay checks covered aliases,
duplicate work, scoped delegation and prompt drift. Six runs used the worker,
PostgREST and a synthetic listener. Registered-model result reads still
need support for the database prompt_accounting projection.

### 2026-12-28 · PR #90 · Registered run history

In Progress · S2-03, S4-01, S5-01/02, S7-01–04, S8-06 · AAI-04/07–09.
Core and its OpenAPI description accept prompt_accounting with strict
settlement and balance validation. Core limits node details to the requested
run. All clients show reserved input and output separately from actual usage.
Eighteen registered-profile worker runs with a synthetic listener completed
through local PostgREST, including parallel fan-in, checkpoint replay,
history and Next.js decoding. Swift syntax and edited Kotlin fragments
were parsed. Native device builds and real model performance remain open.

### 2026-12-28 · PR #90 · Recover an undispatched answer

In Progress · S2-03, S4-01, S5-01/02, S8-06 · AAI-04/05/07/09.
The service-role proof checks the superseded fence, checkpoint version,
reserved node, current lease, route and loaded profile. Python checks the
reconstructed prompt digest before the existing atomic reservation and
dispatch. Local PostgreSQL and PostgREST rehearsals used lease reaping
and replacement workers for direct, semantic and fan-in answers. Stale
fences, cancellation, a changed digest and prior dispatch denied recovery.
The listener was synthetic. Live inference and rollout remain open.

### 2026-12-28 · PR #90 · Planner and specialist recovery

In Progress · S2-03, S4-01, S5-01/02, S8-06 · AAI-02–05/07/09.
The service-only proof and worker match a registered reservation to its
prior fence, exact prompt and expected checkpoint before reusing it.
Local lease replacement covered a planner, a first specialist, delegated
work, an interrupted sibling, a sequential assignment and a fan-in.
All six resumed without new charges for the interrupted step. The same
six interruptions after dispatch produced no repeated calls. Listener
responses were synthetic. No deployment or hosted migration was performed.

### 2026-12-28 · PR #90 · Registered local result recovery and token receipts

In Progress · S2-03, S4-01, S5-01/02, S7-01–04, S8-06 · AAI-02–05/07–09.
A service-only PostgreSQL transaction binds the dispatched reservation,
lease, route, profile, usage and expected checkpoint revision. Python
keeps sibling replies separate until that transaction completes. The
compatibility renderer shares Core's receipt validator. Next.js, Tauri,
SwiftUI and Android summarize confirmed output separately from pending
reservations and flag unresolved dispatches after a run ends.
Local checks used PostgreSQL, PostgREST and synthetic listener output.
The Windows desktop cross-build and client rendering checks are separate
from device acceptance. No hosted migration or deployment was performed.

### 2026-12-28 · PR #90 · Coordinator start recovery

In Progress · S2-03, S4-01, S5-01/02, S8-06 · AAI-02–05/07/09.
The local worker requires the exact returned snapshot and reservation
before dispatch. PostgreSQL rechecks the lease and prior version and
rejects altered starts. Local replacement leases recovered eight cases
on each side of the transaction using a synthetic model listener. Forced
checkpoint failures left no new reservation. Parallel completion order
was exercised separately. No hosted database was changed.

### 2026-12-28 · PR #90 · Direct planner settlement repair

In Progress · S2-03, S4-01, S5-01/02, S8-06 · AAI-02–05/07/09.
A forward migration corrects the empty-plan case in 20261216020400.
PostgreSQL and PostgREST exercises with a synthetic model recovered
the planner usage and a direct answer for invalid task identifiers,
an empty proposal and malformed planner output without repeating calls.

### 2026-12-28 · PR #90 · Reviewed imports and private ingestion retries

In Progress · S2-03, S4-01, S7-01–04, S8-06 · AAI-06/08/09.
Five editors use the existing knowledge command and input bounds. The
Python renderer and Next.js clear prior sharing choices on replacement.
Tauri, Android and SwiftUI carry the chosen media type and keep the
pending request identity until confirmation or explicit abandonment.
Local checks exercised UTF-8, malformed data, exact limits, repeated
headers, deep JSON, mismatched confirmations and workspace changes.
Native device and release acceptance remain open.

### 2026-12-28 · PR #90 · Document index rebuilds

In Progress · S2-03, S4-01, S7-01–04, S8-06 · AAI-06/08/09.
The Next.js contract and caller-bound route use Core's semantic reindex
command. The five clients retain or display request identity. The forward
migration keeps prior terminal jobs and rejects ambiguous cross-operation
acknowledgements. A disposable replay of 392 staged migrations exercised
repeated offline publication, five concurrent same-ID requests, competing
IDs, foreign access, held jobs and unchanged workflow uniqueness. Local
checks covered the mounted Next.js editor, Python web, Tauri retries and
the Windows cross-build. SwiftUI and Compose device checks and live local
semantic model acceptance remain open.

### 2026-12-28 · PR #90 · Reviewed knowledge maintenance

In Progress · S2-03, S4-01, S5-01/02, S7-01–04, S8-06 · AAI-06/08/09.
The Core command, RPC allowlist, OpenAPI export, compatibility renderer,
Next.js route, Tauri, Android and SwiftUI use scoped review and publication
receipts. Local PostgreSQL and PostgREST checks exercised exact and cosine
matches, authorization, concurrent confirmation, rebuilds and retained
keyword search using synthetic vectors. Next.js, compatibility and Tauri
checks covered confirmation and incorrect receipts. Device builds and a
live semantic model remain unverified. No hosted migrations were applied.

### 2026-12-28 · PR #90 · Current objective index evidence

In Progress · S2-03, S4-01, S8-06 · AAI-02–09.
Core retains keyword-only hits in mixed rankings. PostgreSQL checks current
worker scope, version, revision, evidence digest and pgvector bytes for
semantic references. A local PostgreSQL and PostgREST simulation reproduced
stale acceptance before the change and rejection afterward, including
same-version replacement, new model revisions, explicit invalidation and
vector drift. Synthetic embedding fixtures exercised the real publication
and receipt RPCs. Operator model and multi-host acceptance are outstanding.

### PR #90 · Explicit consent at Python request boundaries

In Progress · S2-03, S4-01, S8-06 · AAI-02–09.
Objective review and discovery, Gemini, local runs, artifact dispatch,
workflow scheduling, team execution, usage and training reject numeric
consent. Both Python images include explicit_consent.py. Local Python 3.12
checks passed for 303 existing cases and 22 direct input cases. Pinned
runtime and device acceptance remain open.

### PR #90 · AAI planner assignments in the step executor

In Progress · S2-03, S4-01, S8-06 · AAI-02–05, AAI-07–09.
The step executor requests persisted plan structure and specialist assignments
without tool arguments. It checks assignment coverage and explicit policy
decisions before resource review. Repeated advances cannot cross a blocked
dispatch gate. Review still grants no execution authority. The durable worker
retains its separate execution path. Local AAI checks passed 268 cases and
a direct planner handoff exercise with simulated receipts. Live deployment
reservation and full client acceptance remain outstanding.

### PR #90 · Local model dispatch and release receipts

In Progress · S2-03, S4-01, S8-06 · AAI-06–09.
Core checks dispatch IDs and states, rejects ambiguous JSON and binds ordered
reservation receipts to the requested run. Physical cleanup remains unknown.
Local model review and history passed 19 cases plus 10 release API exercises
with simulated PostgREST. The eight previously skipped AAI cases passed with
the Rust 1.92 sandbox on a temporary socket. Four Rust unit tests also passed.
Live GPU reclamation and device acceptance remain open.

### PR #90 · Objective release history across clients

In Progress · S2-03, S4-01, S8-06 · AAI-06–09.
Next.js, Python Web, Android and Tauri now check the objective revision as
iOS does. All five clients enforce bounded attempt numbers. Tauri preserves
the objective through run refresh. Next.js checks ambiguous fields in both
commands and receipts. Desktop TypeScript and Vite build passed along with
four isolated proxy exercises. Android and iOS device acceptance is pending.

### PR #90 · Permission and host discovery before AAI admission

In Progress · S2-03, S4-01, S8-06 · AAI-02–09.
Migration 20261216021000 replaces unconditional discovery decisions with
current capability grants and fresh sandbox samples. Dispatch counts each
host once, excludes occupied hosts and accounts for queued or unbound work.
Isolated PostgreSQL exercised scoped RPCs, grant expiry, owner demotion,
duplicate hosts, stale samples, fences, retries and single admission using
minimal local tables and a fixture enqueue function. Full Supabase replay
and multi-host contention remain open. Core passed 1546 tests including
Chromium and the local Rust sandbox. Web passed 402 tests with 16 hosted
fixture cases skipped.

### PR #90 · Ordered and optional objective clauses

In Progress · S2-03, S4-01, S8-06 · AAI-02–05, AAI-08.
Intake preserves comma-separated sequencing and optional modifiers. Final
reports collect required inputs. A required clause depending on optional
work prompts revision. Local checks passed for 19 clause scenarios and 221
objective and route tests. Isolated PostgreSQL 17.5 rehearsal also reconciled
395 migration identities through 20261216021000 with six SQL assertion
suites. Auth, Storage, Vault and pgcrypto used fixtures.

### PR #90 · Capability cleanup after cancellation

In Progress · S4-01, S8-06 · AAI-05–07.
The worker drains each owned release once, even when cancellation interrupts
cleanup or another capability release fails. Actions remain cancellable.
Repeated cancellation and partial release failure passed local exercises
alongside 144 worker and receipt tests. Multi-host acceptance remains open.

### PR #90 · Go relay and PostgreSQL outbox

In Progress · S4-01, S8-06 · AAI-07, AAI-09.
Supabase CLI 2.122.1 generated 20261228113554 from the existing outbox source.
The Go relay requires exact receipt keys and distinct job, event and lease
identities. Isolated PostgreSQL, a loopback HTTP fixture, Go and Redis
processed batches of 16 and 1. Stale acknowledgements left newer events
intact and all jobs stayed queued. PostgreSQL 17.5 fixture replay reconciled
396 identities with six worker assertion suites. Multi-host failure recovery
and a real PostgREST deployment remain unverified.

### PR #90 · Saved clarification answers

In Progress · S2-03, S3-04, S4-01, S8-06 · AAI-02, AAI-08–09.
All five clients can review earlier clarification answers and identify
answers still in use. Core reconstructs receipt origins and suppresses
unverified history. Go and gRPC admit scoped versioned history reads.
Local checks passed for 60 clarification tests, 33 Next.js panel tests,
the desktop frontend build and five Go to Core mTLS cases with fixture
data. The Go review test still expects an ambiguous duplicate operation
to pass. Both transports reject it. Device acceptance remains open.

### PR #90 · Review exact document matches before revising an objective

In Progress · S2-03, S4-01, S7-01–04, S8-06 · AAI-02/03/06/08/09.
Core returns up to six new chunk references with the current objective
revision and retrieval receipts. All five clients separate confirmed search
from saving a revision. Local PostgreSQL and PostgREST replayed 396 staged
migrations and exercised mixed retrieval with fixture embeddings, revision
retry, stale searches and six fresh matches after two attachments.
Python compatibility forms and the desktop build passed. Chromium exercised
desktop and web handlers with simulated requests and React hooks. Full web
suite and mobile device acceptance remain open for these changes.

### PR #90 · Confirm delivery against the saved worker attempt

In Progress · S2-03, S4-01, S8-06 · AAI-02/03/06–09.
Core review links the current revision, execution outcome, step artifacts
and publication receipt. The unmounted executor now observes that evidence,
bounds polling and reads only saved source references. It cannot dispatch
or publish. Local checks passed 112 targeted tests and four observer cases.
Three report variants covered stale revisions and disputed outcomes.

### PR #90 · Local artifact access and version history

In Progress · S2-03, S4-01, S8-06 · AAI-03/06/08/09.
The process-local draft helper restricts history and changes to the owner.
Workspace reads require an injected membership verifier. Edits and restores
return drafts to private visibility. Local checks exercised revocation,
deletion and 23 versions including concurrent updates. Six ingestion tests
and five subtests passed. The durable publication ledger remains separate.

### PR #90 · Phase 15 local audio processing

In Progress · S2-03, S8-06 · AAI-06/08/09 · Batch 02 item 28.
The offline helper accepts up to five minutes of mono 16 kHz PCM16 WAV.
Flite synthesis, Silero VAD, silence, normalization and invalid input checks
passed locally. Whisper uses THINKFRAME_FASTER_WHISPER_DIR with local-only
loading. Weights, language recognition, diarization and client integration
remain unverified. The authenticated speech worker keeps its existing socket.

### PR #90 · Local still-image evidence

In Progress · S2-03, S8-06 · AAI-03/06/08/09.
The vision helper now imports and discovers installed English OCR and
pixel analysis. Tesseract read three words with box coordinates. WebP
metadata, identical and changed pixels, invalid data and unavailable
inference checks passed. Other model tasks need approved backends.
No client or hosted inference route was enabled.

### PR #90 · Measure local video operations

In Progress · S2-03, S8-06 · AAI-03/06/08/09.
The optional media helper uses FFmpeg, ffprobe and PyAV for local clips
up to five minutes. A four-second fixture yielded 64,000 audio samples,
four interval frames and two scenes with a cut at frame 20. Missing audio,
missing weights and invalid inputs failed closed. Three subtitle formats
passed with fixture transcripts. Real Whisper and device checks remain open.

### PR #90 · Bounded context compression and source verification

In Progress · S2-03, S8-06 · AAI-02/03/05/08.
Context previews count the returned text, preserve required sections and
verify original sources by digest before reporting reconstruction.
Resident tokenizer tables are used when available. Offline byte bounds
remain estimates. Local checks covered 138 compression and 175 allocation
cases. Abstractive compression requires an authorized summarizer.

### PR #90 · Explain confirmed delivery in all five run reviews

In Progress · S2-03, S7-01–04, S8-06 · AAI-06/08/09.
The shared run summary distinguishes optional gaps, unmet requirements,
disputed outcomes and verified final publication. Local checks passed 144
cases plus receipt probes. Native presentation still needs device review.

### PR #90 · Verify the private gateway module graph

In Progress · S3-01–04/06 · AAI-07/09.
Pinned the indirect Go dependencies and checksums for gRPC. Module
verification, vet, read-only offline compilation and five local mutual TLS
cases passed. The race suite still fails the duplicate-operation expectation
in TestObjectiveReviewAllowsOnlyScopedLookups. Core passed 1,546 tests and
34 subtests in the accompanying local run. Container acceptance remains open.

### PR #90 · Resume interrupted offline run reviews

In Progress · S2-07/08, S3-04 · AAI-07/08/09.
Next.js retries interrupted offline event reads up to three times without
resending commands. It checks thread identity, rejects duplicate JSON fields
and incomplete frames, and keeps completed runs from reverting to active.
TypeScript and 14 local stream/reconnect cases passed. The web suite passed
402 tests with 16 skipped. The fixture-only environment gate is unchanged.

### PR #90 · Recover interrupted authenticated run reads

In Progress · S2-05/07, S3-04 · AAI-07/08/09.
Local and Gemini snapshots use the shared duplicate-field guard before
JSON decoding. Transport failures trigger bounded read retries. Access
denials and mismatched identities stop the watch. TypeScript, 12 fixture
checks, nine offline stream checks and 402 web tests passed with 16 skipped.
No provider was contacted.

### PR #90 · Bound browser mutations and Core receipts

In Progress · S2-02/04/05/08 · AAI-07/09.
Invitation, profile, workspace, maintenance, catalog and Gemini connection
transports reject repeated fields before parsing. Browser writes and Core
reads use byte limits and strict UTF-8. TypeScript, 14 mutation cases,
30 activity tests and 402 web tests passed with 16 skipped. Live credentials
and hosted services were not used.

### PR #90 · Native receipt validation

In Progress · S2-08, S7-01–04 · AAI-07/08/09.
Desktop, Android and Apple clients reject repeated receipt fields before
decoding snapshots and run events. Mobile explicit plans get the same
checks. Fixed the Swift connector confirmation expression. Swift 6 parsed
the Apple sources. Isolated checks passed for Rust (7), Kotlin (6) and
Swift (5). Device, signing and full native application builds remain open.

### PR #90 · Verify hosted answer release in native clients

In Progress · S2-05, S7-01–04 · AAI-06/07/08/09.
Desktop validates nested and streamed answers against caller scope, release
state, token ceilings and verified zero cost. Mobile clients reject invalid
usage or timing fields. Offline release cases passed in Rust (15), Kotlin
(10) and Swift (7). Windows GNU cargo check passed with the locked Tauri
graph. Kotlin 2.1.20 compiled all Android sources using Compose, API 35
framework classes and fixture BuildConfig. Swift 6 parsed all app sources.
Packaging, signing, Xcode and device acceptance remain open.

### PR #90 · Bind desktop confirmation to one release offer

In Progress · S7-01, S8-06 · AAI-07/09.
Desktop rejects duplicate manifest fields and invalidates previous approval
after each new check, including same-version replacements. Pending offers
expire during transfer as well as before it. Five launcher checks, the
frontend build and a locked Windows GNU check with signed-updates passed.
No release was downloaded or installed.

### PR #90 · Validate caller identity before workspace operations

In Progress · S2-02/03/05/08 · AAI-03/07/09.
Core bounds identity, workspace, profile and catalog membership reads.
Knowledge and administration verify the exact active caller, workspace
and allowed role. All shared RPC results reject ambiguous JSON fields.
Local checks passed 87 cases, five subtests and 15 identity, membership
and release probes using isolated fixtures.

### PR #90 · Keep uncertain provider decisions closed

In Progress · S2-04–06, S8-06 · AAI-06/07/09.
The private Gemini quota and health clients reject redirects, duplicate
fields, invalid numbers and oversized replies without retrying writes.
Graph dispatch checks the exact manifest before use. Local checks passed
374 provider tests and 14 fixture transport cases. No live provider calls.

AAI-01 · S2-02/03/05/08 · In Progress — Profile timeouts again return HTTP 502. All 23 main route tests and 15 isolated identity, membership and release checks passed.

AAI-01 · S3-02/04 · In Progress — 1,546 Core tests and 34 subtests passed. Local gateway checks passed 11 JSON cases, five pre-dispatch denials and five mTLS exchanges. The Go race suite still has one conflicting expectation for duplicate objective operations (403 instead of 200).

AAI-05 · S4-04/06 · In Progress — Redis 7.4.7 socket checks passed scoped command denials, transactional wake and consume, workspace separation, refresh, expiry and malformed entry fallback. GETRANGE limits display reads to 49 bytes. Compose config and local HCL parsing passed.

AAI-05 · S3-01/S5-01/05/S8-01 · In Progress — Network-disabled UID 65532 image imports passed for Core (87 routes), Python Web (174 routes and five assets) and the generated gRPC bridge. Installed package sets match pins. Python 3.13 dependency resolution passed with optional integrations. Pydantic AI and LangGraph executed three isolated steps and denied tracing without network calls. Maintenance and semantic image builds remain unverified.

AAI-05 · S5-01/05 · In Progress — Runtime checks with pinned LangGraph and Pydantic AI passed three steps, one failed invocation without replay, tracing refusal via both environment flags and inherited context, and no network calls. Agent suite passed 10 tests and 23 subtests.

AAI-01 · S3-01/04 · S8-01 · In Progress — Local Linux gateway image built with verified modules and offline linking. Its extracted binary passed five mTLS gRPC exchanges against isolated Core fixtures.

AAI-07 · S5-07/S7-01 · In Progress — Desktop now supports reviewed submission, history, cancellation, erase and verified private downloads. TypeScript and Vite passed. Isolated Chromium checks exercised consent, altered content, actor mismatch and stale workspace protection through a fixture bridge. Native OS execution remains open.

AAI-07 · S4-01/02/S5-07/S8-01 · In Progress — Rust release image started offline as UID 65532 with a mode 0600 socket. Four Rust tests and Clippy passed. Sixteen real renders matched, sixteen altered receipts and a missing input digest were refused. All 18 evidence tests passed after allowing omitted BI_RGB size. Local replay reconciled 396 migrations and passed eight render lifecycle cases.

AAI-07 · S5-07/S7-01 · In Progress — Next.js rejects ambiguous designs, stale or mismatched responses and altered download bytes. Desktop accepts the standard optional BI_RGB size. Web TypeScript and desktop production frontend builds passed. Web tests passed 402 with 16 skipped. Chromium desktop fixture checks passed.

AAI-07 · S2-02/S5-04/S7-04 · In Progress — Core and Python Web recheck private file availability after download. Ambiguous Storage receipts and partial binary responses fail closed. Passed 17 account and invitation tests, 12 transport checks and four ASGI cases including revoked membership and removed files.

AAI-06/07 · S7-02/04 · In Progress — Apple transfers reject mismatched object keys, session changes and incomplete files. Render review rejects duplicate fields and expired artifacts. Swift parsed all sources, type-checked the transfer method with an isolated transport shim and passed five JSON checks. Apple SDK execution is pending.

AAI-09 · S4-03/S5-09 · In Progress — python -m aai_comparison --approve-local-tools runs fixed offline cases. Three local rounds passed 96/96 exact tool results with zero model calls. Median single/adaptive µs under shared build load were text chain 32200/11562, text fork 17326/7996, diff chain 12635/16458 and diff fork 15509/11516. Peak in-flight requests reached two only for adaptive forks. This measures scheduler behavior with a debug sandbox. Model quality and rollout acceptance remain open.

AAI-06/08 · S5-07 · In Progress — Python Web forwards confirmed erasure consent to Core. Shared speech contracts enforce exact action fields, scoped jobs and expiry. Local command and ASGI checks passed including erasure confirmation and rejection of a retained target.

AAI-06/08 · S5-07/S7-01/04 · In Progress — Desktop uses Core reservations and caller-authorized Storage paths for bounded private transfers. Added explicit upload, deletion, local speech and transcript controls. Windows-target Cargo check, TypeScript/Vite, eight loopback Rust cases and isolated Chromium UI checks passed. Live service and OS execution remain pending.

AAI-05 · S6-02 · In Progress — Core rejects duplicate fields, invalid Unicode, nonfinite numbers, partial responses, boolean choice indices and inconsistent token totals. Fourteen loopback checks passed across streaming and synchronous execution.

AAI-07 · S7-03 · In Progress — Android validates private media receipts, lengths and expiry before release. Full Kotlin Compose source compilation passed against API 35 framework classes and six Kotlin wire checks passed. APK and device verification remain open.

AAI-08 · S8-01 · In Progress — BuildKit verified all 30 module copies across five model image contexts including local import dependencies and read-only modes. Promotion modules imported offline under UID 65532. Full Torch builds remain unverified.

AAI-06 · S6-01 · In Progress — CPU Torch 2.9.1 and Transformers 4.57.1 trained a synthetic local two-layer fixture for six steps. Epoch-one resume reproduced all 20 tensors and the holdout loss exactly. Blank and duplicate dataset fields were rejected.

AAI-06 · S6-02 · In Progress — Reproduced rejection of tokenizer segment IDs on a local Llama fixture. With unsupported IDs omitted, Core and the CPU Transformers server agreed on sync and streaming text, four prompt tokens and eight generated tokens. Authorization and malformed request checks passed.

AAI-07 · S5-07 · In Progress — Pinned Wav2Vec2 now preserves repeated letters, leading silence and integral NumPy offsets. CPU inference on synthetic weights and one second of PCM verified both transcript and timed output. Speech accuracy on approved weights remains open.

AAI-06 · S6-01 · In Progress — An isolated Unix socket supervisor ran a real CPU epoch on synthetic data, returned a resumable checkpoint and refused replay. Broker checks with local RPC fixtures rejected malformed scope, mismatched settlement digest and numeric release flags. Erasure refused stale tombstones with output still present.

AAI-06 · S6-02 · In Progress — Built the verified b11199 CPU source with UI, subprocess and TLS disabled. Core matched measured prompt counts for one and two slots, sync and SSE. Isolated pool checks covered guard, auth, malformed inputs, drain and generation with synthetic GGUF. Transformers clean EOF and 16 loopback checks passed. Docker build checks passed. CUDA and approved weights remain open.

AAI-06 · S6-04 · In Progress — Isolated supervisor switched twice between local GGUF fixtures, retained the verified listener after a digest mismatch and drained on malformed selection. Core rejected oversized and duplicate state records. Single and dual slot generation passed again.

AAI-07 · S5-07 · In Progress — Bounded CSV exports include exact column summaries and stacked cell counts. Workbook inspection covered formula and URL safety, decimal precision, literal fallback and chart structure. Six export checks covered scope revocation and changed or deleted revisions.

AAI-07 · S5-07 · S7-04 · In Progress — Added CSV and first visible XLSX worksheet import with explicit private parsing, no automatic inference and access revalidation. Ten workbook and five ASGI checks passed. Chromium covered three UI components with fixture transport. Next typecheck, Tauri frontend build, Kotlin source compile, Swift parse and six extracted Swift checks passed. Native device checks remain open.

AAI-07 · S5-07 · In Progress — The chart sheet includes a read-only SQL example using quoted headers and no input cell values. Isolated PGlite verified counts and means with a quoted identifier, blanks, text and signed numbers. Workbook round trip and authorization checks passed.

AAI-07 · S7-04 · In Progress — Mobile and browser profiles verify counts and decimal receipts. Python Web recomputes the exact CSV profile and renders an accessible table. Web suite passed 402 with 16 skipped. Tauri and Android source builds, seven checks each for Swift and Kotlin, eight Python checks and a network-disabled Python Web image smoke passed.

AAI-06 · S6-03 · In Progress — Neural and speech supervisors validate the entire hex key with an optional single line ending. 22 isolated file checks passed.

AAI-05 · S5-06 · In Progress — Public draft, schedule and submit paths reject internal jobs. Next expands fixed text lines into reviewable nodes within the eight-step cap. Refreshed API contract including XLSX. Core 1546 passed plus 34 subtests, web 402 passed and 16 skipped, focused Chromium and 16 workflow checks passed.

AAI-07 · S7-04 · In Progress — Prepare text statistics, SHA-256 or JSON keys for 2–8 lines before explicit submission or template save. Eight actual sandbox digests and simulated checkpoint replay matched. Python Web 42 tests and 8 ASGI checks, Chromium, TypeScript, desktop build, Android Kotlin compile, Swift parse and 5 extracted Swift cases passed.

AAI-04 · S4-01 · In Progress — Bind resource receipts to worker, attempt, scope, fence and measured values. Both migration digest expressions matched isolated PostgreSQL. Eleven receipt cases, 12 worker and image checks, eight Rust operations and restored checkpoints passed.

AAI-05 · S5-06 · In Progress — Desktop review binds scope, objective and optional answer tool or branches. Edits invalidate review. Core verifies action state and revision, rejects ambiguous schedule bodies. Chromium with isolated transport, desktop build, 11 ASGI cases and Core 1546 plus 34 subtests passed.

AAI-03 · S3-01 · In Progress — Shared byte and header checks now guard objective, local, routed, Gemini and MCP commands. FastAPI typed bodies are bounded before parsing. Ten ingress cases and 1546 Core tests plus 34 subtests passed.

AAI-05 · S5-07 · In Progress — Number authorized pasted excerpts without accessing or modifying files. Tested Chromium on three surfaces, 42 Python Web tests, Next 402 passed and 16 skipped, TypeScript, desktop build, Kotlin compile, Swift parse and 4 extracted cases. Synthetic Transformers CPU coding request used 98 input and 8 output tokens, with no quality claim.

AAI-07 · S7-04 · In Progress — Concurrent read-only comparison preserves order, checks scope and release, and flags unequal prompts or output limits. Synthesis remains capped at three. Eight isolated Core cases, Python comparison form, 185 focused tests, web 402 passed and 16 skipped, TypeScript, desktop build, Kotlin compile and Swift parse passed. No provider requests.

AAI-07 · S7-04 · In Progress — Session-only comparison ratings, preferred answer and reset without provider traffic. Chromium checked three surfaces. Python Web 45 tests, Next 402 passed and 16 skipped, TypeScript, desktop build, Kotlin compile and Swift parse passed.

AAI-07 · S7-04 · In Progress — Compare 2–3 released excerpts locally with exact preview, explicit approval and shared byte budget. Verified changed evidence rejection, Python forms and isolated Chromium desktop transfer, Python Web image offline as UID 65532, Core 1546 plus 34 subtests, web 402 passed and 16 skipped, TypeScript, desktop build, Kotlin compile and Swift parse.

Phase 20 · S7-02/S7-03 · In Progress — Android system camera thumbnail and iOS camera permission flow prepare resized PNG pixels locally. Require separate upload confirmation under the active workspace and actor. Keep file selection available on denial. Owner validation pending.

Phase 20 · S2-02 · In Progress — authenticated control APIs, platform scope enforcement and packaged routes. Owner validation pending.

Phase 20 · S2-05 · In Progress — authenticated BYOK envelopes, explicit routes and server-controlled destinations. Owner validation pending.

Phase 20 · S2-05 · In Progress — explicit per-request paid consent, expiring model rates, serialized spend reservations and receipt states. Migration pending. Owner validation pending.

Phase 20 · S2-02 · In Progress — rank and permission ceilings, self-change denial and audited administrative grants. Owner validation pending.

Phase 20 · S2-05 · In Progress — authenticated Next.js provider transport, active workspace chat, explicit ceiling and usage states. Owner validation pending.

Phase 20 · S2-05 · In Progress — iOS personal provider reads, revocation, model cost confirmation and receipts. Owner validation pending.

Phase 20 · S2-05 · In Progress — Android masked key input, personal policy retrieval, revocation, scoped message consent and receipts. Owner validation pending.

Phase 20 · S2-05 · In Progress — Tauri personal provider panel, native bearer handling, paid ceiling confirmation and receipt refresh. Owner validation pending.

Phase 20 · S2-05 · In Progress — Python compatibility forms for personal policy, encrypted credentials, paid cost confirmation, messages and receipts. Owner validation pending.

Phase 20 · S2-02 · In Progress — in-memory Admin sign-in, TOTP challenge, expiry cleanup and explicit disconnect. Owner validation pending.

Phase 20 · AAI-07 · In Progress — Admin intake cancellation, cooperative job cancellation, audit events and scoped operational metadata. Owner validation pending.

Phase 20 · S8-01 · In Progress — pause new workload admission during maintenance and draining, expose pending counts and audit flag edits. Migration pending. Owner validation pending.

Phase 20 · S7-04 · In Progress — serialized model lifecycle, approved GGUF resolution, Linux memory telemetry and active port routing. Owner validation pending.

Phase 20 · S8-01 · In Progress — repaired function definitions blocking fresh local development database initialization. Owner validation pending.

Phase 20 · S2-02 · In Progress — confirmed account eligibility, TOTP enrollment and challenges, AAL2 session refresh, scoped Admin navigation and dashboard counts. Owner validation pending.

Phase 20 · AAI-01–09 · In Progress — corrected workspace references, service RPC identity ordering, role grants, artifact versions and neural reconciliation function chaining. Owner validation pending.

Phase 20 · S2-02 · In Progress — role and scope selection, assignment history state, suspension reasons and protected revocation. Owner validation pending.

Phase 20 · S7-04 · In Progress — administrative inventory and audited publication, authorized model metadata for users. Owner validation pending.

Phase 20 · S2-05 · In Progress — Model selection, local streaming, response comparison, explicit spend consent and conversation branches. Owner validation pending.

Phase 20 · S2-05 · In Progress — Workspace editors reuse versioned library and objective APIs independently of inference, workflow execution and storage gates. Owner validation pending.

Phase 20 · S2-05 · In Progress — Local provider streaming with admission, disconnect propagation and usage receipts on completion. Owner validation pending.

Phase 09 · In Progress — Authenticated table summaries reuse the local decimal profiler and validated column contract. Owner validation pending.

Phase 20 · In Progress — Permission-scoped administration uses live telemetry, visible-tab refresh, themes, sorting and filtering. Owner validation pending.

Phase 20 · In Progress — Server-derived workspace labels distinguish editing, analysis and disabled execution. Provider discovery handles failures separately. Owner validation pending.

Phase 20 · In Progress — Loopback development only session recovery rechecks Supabase AAL2, verified identity and platform permissions. Production persistence unchanged. Owner validation pending.

Phase 20 · In Progress — Dedicated objective and project pages expose their primary controls, with correct Agent Studio intake attribution. Owner validation pending.

Phase 20 · In Progress — Python Web exposes bounded table analysis, artifact editing and versioned workflow and team presets without requiring an inference worker. Owner validation pending.

Phase 20 · In Progress — Transient read failures clear stale telemetry and retry visible read-only views. Permission failures and mutations are excluded. Owner validation pending.

Phase 09 · In Progress — Native clients reuse authenticated bounded CSV profiling and existing column validators without initiating inference. Owner validation pending.

AAI-08 · S2-05 · In Progress — Chat can open and resume objective intake without model consent transfer. Only completed chat replies and released synthesis enter the explicit artifact editor. Owner validation pending.

AAI-08 · S2-05 · In Progress — Next.js and Python Web reopen up to 32 retained objectives through fresh authorized reads. Index excludes erased and expired rows and reveals no prompts or outputs. Owner validation pending.

AAI-08 · AAI-09 · In Progress — Native clients validate caller, workspace and correlation before offering retained objective IDs for authorized history reads. Owner validation pending.

Phase 06 · S2-05 · In Progress — Explicit encrypted history, deletion and scoped archive recovery reuse the conversation format. Restored messages grant no execution authority and are excluded from automatic context. Owner validation pending.

Phase 20 · In Progress — GGUF startup and diagnostics enforce CPU allocation, free RAM threshold and estimated VRAM reserve under the server lock. GPU-only policy preserved. Owner validation pending.

Phase 06 · In Progress — Personal policy, BYOK and usage use the authenticated gateway. Provider selection requires fresh consent. Atomic reservation checks credential revocation and settlement requires a matched receipt. Owner validation pending.

Phase 20 · AAI-07 · In Progress — Admission controls present server-enforced job keys separately from client configuration and reject stale administrator changes. Owner validation pending.

Phase 20 · In Progress — Scoped provider edits check current versions, individual provider choices and exact USD precision. Reservations serialize against policy creation. Automatic paid fallback remains disabled. Owner validation pending.

Phase 20 · In Progress — Prioritize new chat and productivity, move caller-owned training to personal requests, separate model discovery and comparison, and group permission-filtered Admin tools under ThinkFrame branding. Owner validation pending.

Phase 20 · S2-05 · In Progress — Admin reviews immutable training requests under training.manage with audited cancellation and database dispatch enforcement across clients. Owner validation pending.

Phase 20 · S2-05 · In Progress — Operator allowlisted GGUF installation and removal require global model permission, AAL2, immutable revision and digest with audit and separate publication. Owner validation pending.

Phase 20 · S2-05 · In Progress — Optional isolated MergeKit control mount supports reviewed queue dispatch, cancellation and candidate status without container privileges or direct serving activation. Owner validation pending.

Phase 20 · S2-05 · In Progress — Platform controls apply at template writes, GitHub authorization and scheduling, knowledge promotion and artifact delivery. Python Web moves personal training to account settings. Owner validation pending.

Phase 20 · S2-05 · In Progress — Next Models shares live chat discovery, distinguishes local routes from paid ceilings and rejects stale selections before sending. Owner validation pending.

Phase 20 · S2-05 · In Progress — All clients supply workspace context and respect output ceilings. Discovery shares the scoped consent and remaining budget calculation with locked reservations. Owner validation pending.

Phase 20 · S2-05 · In Progress — Core handles key material, rotation retains existing authority and expiry limits, and Admin supports explicit copy and revocation without rendering secrets. Owner validation pending.

Phase 20 · S2-05 · In Progress — Admin checks live grants and exact maintenance revision before changing drain state, requires audit reason and discards obsolete dashboard reads. Owner validation pending.

Phase 20 · S2-05 · In Progress — Native navigation separates productivity, requests and workspace activity. Tauri adds allowlisted Projects, Library, Objectives and Templates destinations. Owner validation pending.

Phase 20 · S2-05 · In Progress — Usage permission gates 30-day UTC aggregates, reported token charts, outstanding liability, account inventory and provider health without exposing caller prompts or keys. Owner validation pending.

Phase 20 · AAI-07 · In Progress — Read active durable jobs and schedules with no payloads, guard cancellation by grant, workspace, kind and attempt fence, and retain worker reconciliation. Owner validation pending.

Phase 20 · S2-05 · In Progress — Reject inactive administrator identities and ineligible assignees. Require independent queue read access and fresh review after a grant interruption. Owner validation pending.

Phase 20 · AAI-06 · In Progress — Enforce policy during direct execution, owner grants and agent capability evaluation. Direct local chat respects workspace membership and registered compute requirements. Owner validation pending.

Phase 20 · AAI-08 · In Progress — Chat and Compare preview the actual selected exchanges, omit excluded or unconfirmed output, and send structured local history within the stream contract. Owner validation pending.

Phase 20 · S2-05 · In Progress — Admin selects an allowed GPU UUID and offload layers, reads per-device telemetry, enforces GPU and model permissions, and isolates native process environments. Owner validation pending.

Phase 20 · S2-05 · In Progress — Managed llama.cpp uses authenticated loopback, pinned catalog publication and actor checks. Loading alone no longer exposes a private model to users. Owner validation pending.

Phase 20 · S2-05 · In Progress — Scoped training receipts distinguish waiting, approved, paused, expired, dispatched and closed requests without exposing administrator identities. Owner validation pending.

Phase 08 · AAI-08 · In Progress — Reuse browser encryption for private PostgreSQL copies with caller-bound retrieval, quota, deletion and default-off Admin policy. Imported content carries no execution authority. Owner validation pending.

Phase 20 · S2-05 · In Progress — Preserve the previous envelope until replacement, bound Admin requests and reconnect through fresh MFA assurance and permission checks without replaying mutations. Owner validation pending.

Phase 20 · S2-05 · In Progress — Restrictive RLS excludes platform actions from workspace activity. Permission-gated account, workspace and audit searches use bound queries, stable cursors and separate key inventory. Owner validation pending.

Phase 20 · S2-05 · In Progress — permission-scoped listing search and audited revision-bound restrictions gate publication and installation. Owner validation pending.

Phase 16 · In Progress — page-local drafts survive switching, branching and regeneration, stale attachment reads are discarded and unavailable local AI routes lead to Models. Owner validation pending.

Phase 07 · In Progress — explicit model IDs must match the active endpoint, while implicit local routing records its resolved model. Owner validation pending.

Phase 06 · In Progress — correct the discovery guard to inspect each tariff key before price lookup. Owner validation pending.

Phase 20 · S2-05 · In Progress — paged flag history and privileged state restoration preserve other settings, check the current version and record provenance. Owner validation pending.

Phase 18 · In Progress — authenticated Android copy browsing, decryption, consented saves from settled history, deletion and manual reference selection reuse the conversation archive. Owner validation pending.

Phase 19 · In Progress — iOS validates copy receipts, encrypts settled exports before upload and opens scoped copies for user-selected references or deletion. Owner validation pending.

Phase 16 · In Progress — Python Web verifies encrypted archive scope locally before upload and provides authenticated download and deletion. Navigation exposes existing projects, library, team and objectives. Owner validation pending.

Phase 20 · In Progress — Tauri exports settled conversations, validates scoped copy receipts, opens device and workspace archives and accepts selected references into local drafts. Owner validation pending.

Phase 20 · In Progress — stale grant sets fail closed, restoration requires an active confirmed target and audit records identify changed grants. Owner validation pending.

Phase 20 · In Progress — scoped five-minute resource charts use measured samples, preserve gaps, coalesce GPU reads and keep admission probes fresh. Owner validation pending.

Phase 06 · In Progress — personal provider choices, consent renewal and timestamp checks prevent stale paid reactivation across Next.js, Python Web, Android, iOS and Tauri. Revocation stays available. Owner validation pending.

Phase 06 · In Progress — optional paid dispatch uses bounded HTTPS reads, pinned addresses with TLS host verification, strict JSON and independent settlement of reported usage. Owner validation pending.

Phase 06 · In Progress — five clients surface the configured compatible origin. Changed and unbound compatible credentials require re-entry without modifying existing ciphertext. Owner validation pending.

Phase 21 · In Progress — explicit image inputs include admin controls and chat copies. Local Vite HMR uses a separate session envelope and Core-only loopback DSN file. MergeKit control is shared with Core. Owner validation pending.

Phase 06 · In Progress — Admin can inspect current and unavailable rates. Bounded file-backed catalogs, Core-only key mounts and exact rate rechecks preserve opt-in execution. Owner validation pending.

Phase 20 · AAI-08/09 · In Progress — searchable scoped intake metadata and local job status, audited cancellation with locked RBAC and linked job reconciliation. Owner validation pending.

Phase 08 · In Progress — verified account and active workspace bindings reject stale model and provider requests. User module state resets across identities and direct vision respects its deployment gate. Owner validation pending.

Phase 20 · S2-05 · In Progress — authenticated table summaries reuse bounded parsing for exact totals and medians. Owner validation pending.

Phase 20 · S2-05 · In Progress — desktop private data analysis supports grouped statistics with scoped response validation. Owner validation pending.

Phase 20 · S2-05 · In Progress — mobile private CSV summaries bind group names, measures and row counts. Owner validation pending.

Phase 20 · S2-05 · In Progress — Admin admission and workspace CPU restrictions cover analysis paths across clients. Owner validation pending.

Phase 18 · In Progress — recent activity uses the existing private feed with active workspace and caller checks. Owner validation pending.

Phase 04 · In Progress — scoped local logout, authenticated factor status and TOTP verification, explicit AAL2 revocation of other sessions. Owner validation pending.

Phase 04 · In Progress — Python Web uses verified GoTrue factors, fresh session cookies and guarded other-session revocation. Owner validation pending.

Phase 04 · In Progress — Android and iOS rotate secure credentials after MFA with authenticated subject and assurance checks. Owner validation pending.

Phase 04 · In Progress — Tauri session verification and explicit other-device logout reuse the existing OS keyring and actor checks. Owner validation pending.

Phase 19 · In Progress — directory actions preselect scoped rules and sensitive Admin writes recheck platform grants inside the transaction. Owner validation pending.

AAI-08 · Phase 13 · In Progress — older pages bind the cursor to an unexpired retained objective owned by the caller in the current workspace. Owner validation pending.

Phase 08 · In Progress — history supports answer search and quoted drafts, clears passphrases on hide and rejects changed archive selections. Owner validation pending.

Phase 08 · AAI-07 · In Progress — local releases recheck the published endpoint and membership while paid releases follow committed settlement and current policy. Owner validation pending.

Phase 19 · AAI-07 · In Progress — local usage references, active membership filtering for workspace identifiers and receipt details across five clients. Owner validation pending.

Phase 19 · In Progress — live delegation catalog filters rank and permissions, and role assignment rejects changed permission sets and ambiguous scopes. Owner validation pending.

Phase 17 · AAI-07 · In Progress — searchable training history, profile resource ceilings and state, fence and approval checks for audited decisions. Owner validation pending.

AAI-06 · Phase 12 · In Progress — gated local retrieval, source references, memory-only policy enforcement and exclusion of retrieved turns from automatic chat history. Owner validation pending.

AAI-06 · Phase 12 · In Progress — current scoped admission for local and Gemini context and shared relevance ranking of caller-private memories. Owner validation pending.

AAI-03 · AAI-05 · In Progress — recompute media contract totals and levels before admission and derive per-device overlap and path ceilings for all review clients. Owner validation pending.

AAI-03 · AAI-05 · In Progress — review dependency levels and shared support budgets and align recommendations with the launch concurrency requirement. Owner validation pending.

AAI-02 · AAI-08 · In Progress — expose plan and step accounting, isolate attachments from planning intent and omit partial replies from future context. Owner validation pending.

Phase 20 · S2-05 · In Progress — Shared local stream validation, bounded prompts, paid settlement before finish filtering, partial answer isolation and mobile chat deadlines. Owner validation pending.

Phase 20 · S2-05 · In Progress — Workspace and actor scoped discovery, active route pinning, projector and knowledge availability, output limits and retained explicit choices. Owner validation pending.

Phase 20 · S2-05 · In Progress — Permission-specific agent and workflow directories, durable run metadata and checkpoint counts, transaction-bound cancellation grants. Owner validation pending.

Phase 13 · S2-05 · In Progress — Schedule pause requires platform workflow management, exact workspace, revision and occurrence count. Owner retains resumption and existing work continues. Owner validation pending.

Phase 19 · S2-05 · In Progress — Owner-scoped receipt keysets, workspace redaction and native session change guards. Index applied only to isolated preview. Owner validation pending.

Phase 13 · AAI-03–07 · In Progress — Validate grouped instructions and dependency edges, exact tool and media inputs, approved synthesis and aggregate hosted and local ceilings across review boundaries. Owner validation pending.

Phase 09 · S2-05 · In Progress — Stop either response independently, show observed first text and elapsed time, exclude image-derived replies from automatic follow-ups. Owner validation pending.

Phase 08–09 · AAI-08 · In Progress — Reuse workspace provider discovery and local streams, bind per-model paid selections to reviewed ceilings, expose independent results, receipt references and measured local step usage. Owner validation pending.

Phase 09 · AAI-09 · In Progress — Two separately accounted provider calls, named ceilings and consent, independent failure handling, elapsed time and receipt lookup on Android, Apple and Tauri. Owner validation pending.

Phase 20 · AAI-06 · In Progress — Check workspace entitlements and operator pauses for comparison requests, local specialist execution and chat, including paid reservation and answer release. Owner validation pending.

Phase 19 · AAI-09 · In Progress — UTC daily and monthly token caps in Admin and all personal clients, conservative outstanding holds, overrun protection and reported usage settlement. Schema applied only to isolated development. Owner validation pending.
