# ThinkFrame product roadmap

Status values: Not Started / Planning / In Progress / Implemented / Testing / Verified / Blocked.

The [mandatory technology stack](architecture/TECH_STACK_FINAL.md) and [ADR-008](architecture/adr/ADR-008-mandatory-polyglot-stack.md) govern every phase. Phase numbers follow the [prompt-stage checklist](PROMPT-STAGE-CHECKLIST.md); both roadmap filename variants are synchronized. The former differently numbered outline is superseded.

## Phase 00–21 implementation requirements

Cross-phase requirement: [ADR-009](architecture/adr/ADR-009-autonomous-adaptive-intelligence.md) and the [autonomous intelligence design](architecture/AUTONOMOUS_INTELLIGENCE.md) govern objective execution. Track AAI-01 through AAI-09 in the [implementation follow-up register](AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md). Phase 10 establishes autonomous planning and single-agent execution; Phase 13 delivers dynamic specialist teams and bounded replanning; Phase 14 provides durable coordination. Integrate chat, tools, memory, productivity, clients and production in their assigned phases. Existing provider, approval, acceptance and rollout gates remain unchanged. The integration record identifies runtime source delivered to date.

- Phase 00 — Audit: Inventory actual Git branches, implementation, dependencies, security and test evidence; retain history.
- Phase 01 — Architecture: Adopt the mandatory stack and ADR-008, document interfaces and trust boundaries; no substitute technologies.
- Phase 02 — Foundation: Next.js/React/TypeScript/JavaScript, Python/FastAPI/Pydantic, shared contracts, pinned tooling, Docker and GitHub Actions.
- Phase 03 — Database: Supabase/PostgreSQL/SQL, Auth, RLS, Storage, migrations, generated types and pgvector ownership; test tenant isolation.
- Phase 04 — Authentication and workspaces: Python domain services, Supabase identity/RLS, Next.js session BFF; migrate legacy logic with contract and rollback parity.
- Phase 05 — Shell and dashboard: Next.js/React/TypeScript accessible UI, authenticated Python dashboard reads, real metrics and responsive/browser acceptance.
- Phase 06 — Provider gateway: Python Gemini-only BYOK, encrypted user-owned keys, strict-free eligibility, quota, discovery, streaming, health and usage; Go/gRPC ingress contract and implementation after Python parity. No 200+ model target or other hosted providers.
- Phase 07 — Model Hub: Python Gemini registry and TypeScript UI; only validated models available to the user's own connection; truthful capabilities.
- Phase 08 — Chat: Python conversation engine and streaming, Gemini BYOK, PostgreSQL persistence and Next.js UI; cancellation/reconnect.
- Phase 09 — Comparison and routing: Python routing and bounded comparison of eligible Gemini models; Go high-concurrency ingress; no alternate hosted provider.
- Phase 10 — Agent Studio: Python custom bounded agent engine and agent SDKs, persisted plans/steps, budgets, approvals, cancellation and workers.
- Phase 11 — Tools and approvals: Python policy and approval engine; Rust isolated execution with least privilege, resource/network/filesystem limits and escape tests.
- Phase 12 — Knowledge and memory: Python ingestion/embeddings and SQL/pgvector scoped retrieval, citations, retention/deletion and durable jobs.
- Phase 13 — Multi-agent teams: Python/LangGraph and custom orchestration, bounded DAG, independent authorization, budget and recovery tests.
- Phase 14 — Workflows: Python/Go workers, Redis cache/dispatch, PostgreSQL authoritative fenced queue/outbox; React editor and restart recovery.
- Phase 15 — Productivity: Python research/coding/document/data services, React/TypeScript UI and Rust isolation; reuse authorized tools and memory.
- Phase 16 — Media: Python capability-gated media jobs, Python/Go workers, Rust isolation; no unsupported Gemini functions or hidden provider fallback.
- Phase 17 — Local AI, training and GPU: C++/Python llama.cpp and PyTorch inference, Python PyTorch/Transformers training, C++/NVIDIA CUDA GPU execution; isolated CPU/GPU builds, data permissions and privacy.
- Phase 18 — Integrations and marketplace: Python integration services and workers, Go ingress, Rust sandbox, encrypted credentials and scoped OAuth.
- Phase 19 — Business and analytics: Python/SQL domain and usage services, Redis cache, Go ingress limits, Next.js dashboards; no payment without approval.
- Phase 20 — Native clients: Tauri/TypeScript/Rust desktop; Swift/SwiftUI Apple; Kotlin/Jetpack Compose Android; versioned API and actual platform builds.
- Phase 21 — Production and security: Docker, Terraform/HCL, Bash/YAML and GitHub Actions; all mandatory layers verified, security/performance/restore and approved rollout.

### Phase 03 · In Progress · 2026-12-27

The [isolated upgrade rehearsal](DATABASE_MIGRATIONS.md#isolated-upgrade-rehearsal)
on PR #90 reconstructed the 16 recorded migrations, applied the 354 pending
sources from the December 26 inventory and then applied graph receipts.
All 371 history rows reconciled after reopening the database. Hosted
acceptance and production rollout remain open.

### Phases 10, 11, 13 and 20 · In Progress · 2026-12-27

PR #90 shows the missing permissions or earliest permission expiry for
each dependency chain in the five existing review views. Queue and
permission confirmations now cover the full saved objective. Existing
reviews need a refresh. Dispatch and grants remain separate decisions.

## MVP and final target

Phases 01–10 establish the web and Python/Gemini core. Every named final-stack component is required in its assigned phase, not necessarily in the MVP. Preserve Phase 04/05 release gates and existing implementation evidence. Current source coverage and remaining work are recorded below.

## Integration status for Phases 04–21

**2026-12-27 · In Progress · Five-client conflict recovery.** After
a conflict on cancellation, publication or recovery draft save, each
client reads the same revision without repeating the write. Next.js
clears private intake state on workspace switches and checks the actor
on live updates.

**2026-12-27 · In Progress · Live tool review.** Active attempts and
linked recovery reviews show which pending steps lack a current grant.
The activity view separates queue wait from assignment time when both
transitions are available for the same attempt.

**2026-12-27 · In Progress · AAI-06–09.** Tool reviews keep readable
results when cancellation or contradictory completion records prevent
publication. The API rejects stale publication before the write.

**2026-12-27 · In Progress · Tool evidence.** Live sandbox replies
and restored JSON key lists now use the same strict decoder as worker
decisions, including numeric overflow rejection.

**2026-12-27 · In Progress · Windows desktop.** The Tauri launcher
now builds for Windows x64 with locked dependencies and the shared
ThinkFrame icon. [Build evidence](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--windows-desktop)
covers the development executable and remaining device checks.

**2026-12-27 · In Progress · AAI-03, AAI-06–09.** Owners can preview
which required and optional steps a permission change affects in all
five clients. A stale objective review cannot revoke a renewed grant.
[Migration 18800 and compatibility](DATABASE_MIGRATIONS.md#reviewed-tool-permissions)
remain subject to target approval.

**2026-12-27 · In Progress · AAI-02–09.** All five clients can save
a single text for required counts and an optional SHA-256 digest.
Planning, dispatch and artifact review reject ambiguous execution
replies. No rollout gate changed.

**2026-12-27 · In Progress · Workflow results.** The worker rejects
ambiguous tool replies and checks JSON fields and media details against
the input on restoration. See [verification limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--workflow-results).

**2026-12-27 · In Progress · Rust sandbox recovery.** Local tool
containers can restart after a crash. The listener checks ownership,
exclusivity and the previous socket before rebinding. See [worker
exchanges and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--rust-sandbox-recovery).

**2026-12-27 · In Progress · Planning decisions.** Workers reject a
positive validation with reported problems, malformed eligibility and
truncated planning receipts before binding an attempt. See [worker
evidence](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--planning-decisions).

**2026-12-27 · In Progress · Unconfirmed tool outcomes.** All five
review clients identify dispatched steps awaiting outcomes. The same
advice follows a recovery draft back to its original objective.
See [verification and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--unconfirmed-tool-outcomes).

**2026-12-27 · In Progress · Allocation receipts.** Workers verify
root reserves and specialist assignments against scoped receipts. The
[offline rehearsal](DATABASE_MIGRATIONS.md#isolated-upgrade-rehearsal)
now exercises four worker contracts after restoring 372 migrations.

**2026-12-27 · In Progress · Dependency graph receipts.** The staged
database repair checks the reviewed plan, returns separate node and edge
counts and reuses the receipt on an identical repeat. See [local worker
results and staging limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--dependency-graph-receipts).

**2026-12-27 · In Progress · Worker planning evidence.** Explicit
sandbox objectives use the requested operations and graph shape to
assess intent. Workers stop before tool dispatch on missing planning
evidence or incomplete assignment. See [worker checks](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--worker-planning-evidence).

**2026-12-27 · In Progress · Attempt timing.** The five objective
review screens show recorded time per agent and the longest completed
required path separately from elapsed time. See [evidence and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--attempt-timing).

**2026-12-27 · In Progress · Specialist scheduling.** Tasks that become
ready while an independent sibling runs can now use a separate identity
within the worker limit. Optional descendants no longer inflate required
path priority. See [scheduling checks](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--specialist-scheduling).

**2026-12-27 · In Progress · Tool review conflicts.** On a queue or
permission conflict, all five clients request a fresh review of the same
objective revision. No write is retried. See [checks and limitations](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--tool-review-conflicts).

**2026-12-27 · In Progress · Optional revision digests.** All five clients
offer a local revision report with optional SHA-256. Counts and line
changes remain required. Missing optional hashes no longer prevent this
report from showing a verified comparison. The existing mandatory digest
option retains all four prerequisites. See [scope and tests](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--optional-revision-digests).

**2026-12-27 · In Progress · Sandbox permission review.** Before queuing,
all five clients show dependency levels, blocked steps and required grant
expiry. Changes to relevant grants invalidate prior confirmations. Workers
check again at dispatch and distinguish optional permission denials from
unavailable tools in recovery. See [scope and tests](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--sandbox-permission-review).

**2026-12-27 · In Progress · Recovery review from either objective.**
All five clients can return from an unchanged recovery draft to its
verified original. Review distinguishes retained results, pending steps
and unconfirmed dispatches. Once both plans have matching final records,
the combined view includes measured step usage and dispatch counts.
See [checks and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--recovery-review-from-either-objective).

**2026-12-27 · In Progress · Revision reports with SHA-256.** All five
clients can request a separate digest for each version. The comparison
waits for both counts and both digests. Saving a draft leaves execution
and publication subject to separate review. See the
[implementation and checks](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--revision-reports-with-sha-256).

**2026-12-27 · In Progress · Text result verification.** Reviewed text
results and workflow checkpoints now require counts and digests that match
their inputs. Comparison summaries identify changed line ranges without
repeating source text. See the [checks and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--text-result-verification).

**2026-12-27 · In Progress · Dependency impact in run review.** All five
clients can show which required and optional steps depend on an unsuccessful
step or an unconfirmed dispatch. The report follows the current attempt's
recorded dependencies and keeps recovery results separate. See the
[local checks and limits](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--dependency-impact-in-run-review).

**2026-12-27 · In Progress · Offline database replay.** All 370 staged
sources loaded into disposable PostgreSQL 17.5 with local Supabase fixtures.
The reviewed tool queue and bound dispatch checks passed through draft
creation. See [scope and remaining checks](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--offline-database-replay).

**2026-12-27 · In Progress · Catalog response completion.** Private
catalog reads now finish when a body read and cancellation coincide.
A caller disconnect still stops discovery. See the
[local test record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--catalog-response-completion).

**2026-12-27 · In Progress · Recovery results.** On the original objective,
review can now show which steps succeeded in the first run and which came
from its confirmed recovery draft. The combined view is read-only. See
[scope and checks](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--recovery-results).

**2026-12-26 · In Progress · Local revision reports.** Five clients can save
a two-version report for review. The worker waits for both count receipts
before comparing lines. Review checks the linked evidence before showing
net changes. See the [test scope and remaining gates](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--local-revision-reports).

**2026-12-26 · In Progress · Reviewed tool execution and recovery drafts.**
The worker schedules each ready step against the current host limits and
records its draft output with its outcome. The dashboard and native clients
can follow assignments and see confirmed drafts as they arrive. All five
clients support separate review of text inputs, remaining work and publication.
The [implementation record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--reviewed-tool-execution-and-recovery-drafts)
covers the seven additional migrations after 17800. Runtime acceptance and
deployment remain open.

**2026-12-26 · In Progress · Objective review and sandbox recovery.**
The integration branch adds owner-controlled local notes, reuse of approved
excerpts, source links through released results, and reviewed sandbox operations
on five clients. A worker records each dispatch before writing to Rust and
each confirmed result before releasing dependent work. A recovery proposal
identifies blocked steps without authorizing another run.
[Implementation record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--objective-review-and-sandbox-recovery)
covers the source boundaries and eight pending migrations.

**2026-12-26 · In Progress · Local evidence and prompt usage.** PR #90
restores retained resource observations and links saved evidence revisions
to local prompt receipts across all five clients. Only settled prompts
contribute to totals. When ordered grouping fails, planning now looks
for a complete split among required outputs. Review and admission remain
separate. The new read function awaits database acceptance. See the
[verification record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--measured-local-evidence-execution).

**2026-12-26 · In Progress · Reviewed evidence revisions.** PR #90 lets
all five clients save a verified text excerpt or source split as a new
intake version. History links the proposal and edit. Local evidence groups
can include retained media observations and coexist with optional branches
when required results still reach synthesis. Both migrations await full
database acceptance. See the
[verification record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--conditional-evidence-and-reviewed-compaction-revisions).

**2026-12-26 · In Progress · Clarification and evidence review.** PR #90
preserves the original answer receipt across eligible edits. All five clients
can review prior answers, shortlist retained conversation turns, attach them
in a separate revision and record optional notes after release. Plan review
shows proposed group sizes and excerpt omissions. These actions grant no
execution authority. The two new migrations await database acceptance. See
the [verification record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--clarification-history-and-retained-answer-review).

**2026-12-26 · In Progress · Local evidence review.** PR #90 restores
thread references, citation receipts, capacity checks and node-specific
evidence reads. All five clients can assign exact document chunks and
memories to required local outputs through a versioned revision. Proposals
keep original source positions and exclude private inputs from the
coordinator. Launch review checks assignments, source revisions and current
policy again. Mixed media and conditional evidence remain open. See the
[verification record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--scoped-evidence-planning-and-review).

**2026-12-26 · In Progress · Reviewed tool outcomes.** PR #90 checks
retained requirements before queueing a tool run and before the worker
plans it. A lost sandbox reply or partial wave no longer triggers an
automatic whole-wave retry. Step artifacts carry the reviewed objective
revision. The five clients can show how many required steps succeeded
even when optional steps failed or were skipped. Two forward migrations
check worker ownership, receipt links, retention and publication.
See the [delivery record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--reviewed-execution-evidence-and-publication).
Live service and native device verification remain open.

**2026-12-26 · In Progress · Worker capacity.** PR #90 checks CPU and
memory limits across visible Linux cgroup ancestors before requesting
a lease. Five clients can inspect caller-scoped worker host counts without
starting an objective. See the [verification record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#worker-host-capacity).
Live multi-host and device acceptance remain open.

**2026-12-26 · In Progress · Adaptive execution.** PR #90 now reuses
specialists across dependency waves and accounts for assigned capacity.
Unavailable optional branches can be skipped while independent work
continues. All five clients distinguish skipped and failed steps when the
linked evidence supports it. Plain text AAI planning shares the existing
local route review and requires separate execution confirmation. See the
[delivery record](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--2026-12-26--adaptive-allocation-and-partial-evidence)
for checks and remaining limits. No phase or batch was promoted.

**2026-12-26 · In Progress · PR #90.** Queued autonomous runs now use the
reviewed objective revision through dispatch and worker authorization.
All five clients can distinguish run state from publication evidence.
Multi-input steps require recorded predecessor outcomes and a confirmed
join. Capability reservations follow the durable job lease. The
[stack checklist](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--2026-12-26--in-progress)
records local verification and the two forward migrations. Batch 02
still needs released evidence for mixed and conditional specialist work.
Existing phase and release gates remain open.

**2026-12-23 · In Progress · PR #90.** From `3a86cb29` through `0352361c`,
Core startup, scoped worker planning receipts, dependency release, strict-free
credential expiry checks and run-specific model handoff history advanced.
The [stack checklist](migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md#pr-90--2026-12-23--in-progress)
records local tests and remaining gates. Batch 02 still requires broader mixed
dependency and source handling. No phase or batch was promoted to Verified.

Implementation status describes source and integration coverage in [draft PR #90](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/pull/90). Historical acceptance evidence follows this table. The [integration record](migration/INTEGRATION_IMPLEMENTATION.md) lists commits, migrations, dependencies and rollback.

**Single frontend (implemented, pending verification).** The local launcher starts
the official Next.js dashboard and private Python core. Authentication, private
media and the migrated module BFFs are mapped in the [client architecture](architecture/CLIENT_ARCHITECTURE.md).

| Phase | Implementation status | Source delivered and open requirements                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ----- | --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 04    | Implemented           | Supabase identity, secure browser sessions, registration, confirmation and recovery, profiles and avatars, workspaces, membership and invitation lifecycle, audits and transactional email transport. Hosted SMTP, Resend sender and browser acceptance are pending.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| 05    | Implemented           | ThinkFrame responsive shell, navigation, dashboard reads and real workspace metrics, account appearance and workspace switching. Integrated accessibility and browser acceptance are pending.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| 06    | In Progress           | The chooser requires a live worker for the current credential revision, token evidence and four scoped quota windows. Private prompt admission binds the requested model. Dispatch rechecks the selected sources. Gemini-only BYOK, Vault, health, streaming, quota and receipts with Go/gRPC. Added file-backed worker and broker secrets and transactional connection binding for dependent requests. Extra Gemini models require time-limited grants, operator configuration and independent token evidence. Stream duration and first text latency are released only with independently verified usage. Alternate consent binds the current credential and grant profile. Released turns include a receipt reference and release delay. Operator reconciliation accepts file-backed credentials. Source migration 20261214018000 prepares an optional operator-only revisioned five-scope outstanding-effect gate, exact immutable request consent, capacity checks at quota claim and fenced dispatch, and read-only caller policy evidence. The gate defaults off and does not relax single-flight admission. Live activation requires independent eligibility, billing and receipt evidence.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| 07    | Implemented           | Python model discovery, detailed catalog/capability and eligibility views, and account-scoped preferences and recent models. Live model availability depends on the approved connection and fresh evidence. Registered local planning and reviewed execution use pinned context profiles and exact input admission (55000).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 08    | In Progress           | Chat offers direct route review, caller-owned run handoffs and separate review of serialized continuation, edit and regeneration requests across five clients. Python chat also supports reviewed local document attachments. Gemini and local history, cancellation, reconnectable snapshots, continuations, regeneration, edit-as-new, text attachments, retained history search, pinning, labels, archive and objective intake. Retained turns now group continuations, edits and regenerations. Web supports DOCX and ODT text previews and adaptive local streaming. Group-wide labels use a retained-turn revision stamp. Browser and native clients support stamped group deletion and text extraction from PDF, DOCX, ODT and English PNG scans. Web and mobile preview exact private context for adaptive Gemini plans. Encrypted browser, Apple and Android archives support text-only continuity after deletion or expiry. New plain objectives accept up to 2,400 UTF-8 bytes within the serialized budget. Expired jobs cannot be resumed. Retained child activity can be inspected by original objective ID after root expiry; exact terminal-group deletion requires separate confirmation.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| 09    | In Progress           | Desktop comparison includes saved answers, timing and reviewed rerouting. Route previews rank ready registered text models and eligible Gemini using caller preferences and resource visibility. Comparable released samples support first text, stream, token or truncation priorities on web and mobile. Comparison of released answers includes settled token totals, queue-to-answer time and optional local synthesis of authorized excerpts. Capability selection and ingress are bounded. The caller can authorize a separately approved text model for the same prompt after release or a known pre-dispatch failure. Both mobile clients expose released-answer comparison and explicit model rerouting. Same-account routing can break ties using released stream medians. Web and mobile review exact excerpts before local team synthesis. Released answer reads run concurrently. Independent provider/model/workspace/user/account outstanding-effect limits and uncertainty accounting are prepared, default off; concurrent hosted admission and automatic cross-account fallback remain open.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| 10    | In Progress           | Approved route decisions enter the existing autonomous intake and cancellation paths. Contextual plans can start with explicit deliverables from the user message. Explicit hosted lists can start directly with a specialist under separate per-call approval. Shared intent selection and validated plans, local fenced checkpoints, private versioned objective presets and hosted resume from settled request history. Agent presets constrain roles, supporting tokens and parallelism. Hosted roots support permanent stop and cancellation requests. The local SDK shares bound model execution. New intake distinguishes dependent transformations, separate deliverables and simple data lists. Team prompts reserve separate space for untrusted references. New plans distinguish attached evidence, collapse duplicated work and preserve direct execution requests. Python Agent Studio also uses adaptive intake. Hosted plan checkpoints are digest-bound and append-only; they are re-derived from independently released evidence, not treated as authority. Expired/deleted root content is not reconstructed. Registered local planning and reviewed execution use pinned context profiles and exact input admission (55000).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 11    | In Progress           | The Python web client supports exact-payload approval and separate author release. Research Studio also supports a separately scoped DataCite metadata grant. Rust sandbox, document sharing approvals and one-use grants for a selected local role to measure or hash the original prompt, with a caller-scoped activity journal. An exact saved artifact can be released to a configured destination with distinct admin approval, author confirmation and one fenced delivery attempt. A capability catalog and bounded line comparison support studios and conditional workflows. Mobile reviewers can inspect exact delivery JSON and approve or revoke. Research grants include a single fixed-origin Crossref DOI read. Durable team runs can bind a single Rust inspection to the original prompt and one allowed role. The lease protects consumption across retries. More external tool types remain open. Durable Rust grants now bind the actual assigned task, root objective, caller, workspace, exact original input digest and worker fence; the grant has a one-use dispatch boundary and can be revoked before dispatch. The existing artifact approval ledger supports exact retained local objective/task output, a full action binding, independent administrator and author decisions and authenticated offline receiver receipts without replay. Migration 20261214014000 and 20261214015000 are prepared only. Explicit human-authored local model/tool graphs now have up to three prerequisite nodes plus synthesis, per-task one-use pure-tool permissions over the original input, fenced dispatch and durable receipt recovery, and individual revocation in Next.js, Python web, SwiftUI and Compose. Migration 20261214021000 is prepared only; acceptance and broader external effects remain open. Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| 12    | In Progress           | Mixed pages and selected embedded Office PNGs can use isolated OCR with review. Private retrieval ranks matching documents before secondary excerpts. Gemini preview supports optional local vector retrieval and personal collection filters. Python UI supports collection filing and durable retrieval. CSV, JSON, text and Markdown ingestion, embeddings, pgvector retrieval, memory and durable document and memory references with repeated authorization. Native clients can select saved retrieval and see citations. Personal collections filter text, vector and local agent retrieval. DOCX and ODT body text can be previewed before saving. Optional isolated PDF text extraction supports review before ingestion. Native clients manage private text, filing, reindexing, vector search and expiring memory. Optional isolated English OCR handles static PNG. Optional English OCR also handles pages without text in PDFs up to three pages. XLSX cell and PPTX slide previews support mobile and web import. Embedded executable objects and unreferenced images remain excluded.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| 13    | In Progress           | Local synthesis can join released siblings under the same root. Root stop closes transfer admission and propagates cancellation to linked jobs. Local and Gemini jobs share a versioned root and bounded allocations across reviewed transfers. Automated cross-engine assignment remains open. Explicit joins can consume two sibling outputs. Local siblings checkpoint as they finish. Bounded local delegation, dependency waves, synthesis, reassignment, separate worker claims and recovery of committed child replies. Gemini supports bounded child delegation and advances serially with independent consent. Hosted adaptive plans retain three child slots including synthesis: a planner root permits two specialist children and a structured root can use its own specialist slot plus two dependent specialists. Each child has explicit caller consent, a deterministic identity, an atomic root-bound output reservation and retained source checks at dispatch. The existing one-in-flight actor/workspace queue is unchanged. An optional PostgreSQL plan ledger persists validated graph revisions separately from planner responses and remains disabled until its forward migration is accepted. A released truncation or unresolved assignment can use the remaining slot with new consent. Pre-dispatch evidence failure can trigger one consented local recovery. Unused identity reservations can transfer once before inference. New coordinators can adopt pending work. Measured unused specialist tokens can fund dependent calls within the original budget. Local partial evidence can trigger bounded reassessment. New Gemini roots use released finish reasons for reassessment. Explicit local deliverables can reuse the planner slot for a third specialist, including nested delegation. New checkpoints store workload-weighted token reservations. Hosted fan-in shares serialized capacity. The independent dispatch policy requires valid operator scope limits and exact per-request human consent when enabled; claimed and ambiguous reservations count until independent resolution. Root and support output ceilings reserve the full requested caps, including uncertain requests, and expose independently verified usage. Retained lineage supports metadata-only recovery without replay; ambiguous post-dispatch recovery remains restricted. A default-off, operator-configured two-sibling admission path now requires exact consent for both children, durable lineage, independent per-scope capacity, and a same-transaction batch; normal chat and objective admission remain one-in-flight. Existing sibling jobs are reconciled before another batch is offered. Explicit human-authored local model/tool graphs now have up to three prerequisite nodes plus synthesis, per-task one-use pure-tool permissions over the original input, fenced dispatch and durable receipt recovery, and individual revocation in Next.js, Python web, SwiftUI and Compose. Migration 20261214021000 is prepared only; acceptance and broader external effects remain open. Shared hosted input and total-token ceilings are anchored to the original root reservation and the existing bounded call count. Claim and fenced dispatch charge all unsettled reservations at their full bounds; only matching independent zero-cost receipts release unused capacity. Clients expose charged, verified and unsettled usage; a blocked budget prevents new dispatch. A pair that exceeds the budget can fall back to an individually affordable child with its own consent. Explicit mixed graphs can now send only saved model assignments to the existing opt-in distributed specialist workers, preserving the root fence, role/dependency checks and per-node output ceilings. Tool grants stay on the coordinator. Combined receipt recovery does not advance the wave revision until model adoption and tool observation finish. Separately retained, independently released hosted answers can be selected from the objective recovery view for a new local team run, with exact excerpt/receipt preview and fresh digest-bound consent. Source rows are locked and rechecked at local enqueue. No expired root is reconstructed, no hosted request is replayed, and the separate local copy has independent retention. Next.js, Python web, SwiftUI and Compose expose the copy workflow. Optional two-sibling admission now checks actual headroom across the five independent scopes, including queued/running work and unresolved claims without double-counting request IDs. It rechecks under the serialized policy write in the same enqueue transaction; later claims still independently enforce quota, consent, lease and budget. Ordinary single-flight admission remains unchanged. Registered local planning and reviewed execution use pinned context profiles and exact input admission (55000). Reviewed model-generated fan-out and local fan-in with durable plan and per-node approval (57000); arbitrary DAGs and recovery remain open. |
| 14    | In Progress           | Python web includes node progress, scheduled objectives, history and halt. Conditional workflow editor, scheduled plans, triggers, version history, JSON exchange and explicit handoff from a successful node to a durable local objective. Consented schedules can launch a terminal adaptive local objective from a successful result. A visual dependency map, move controls, typed conditions and parallel ready waves are integrated. A scheduled objective can feed a separately authorized Rust job by reference. Additional local objectives and Rust steps can branch from eligible predecessors within eight nodes. Local objective joins require every selected predecessor to succeed within one trigger occurrence. Mobile clients can authorize schedule JSON and act on receipts. Pure-node recovery under a fenced lease, private progress and schedule-wide cancellation requests are integrated. Guided mobile scheduling copies a reviewed private version. All three clients page through retained occurrences and child job states. A retained scheduled objective node can feed an individually reviewed hosted request with delayed release inside the existing five-minute consent window. Unattended recurring hosted consent remains excluded. Scheduled branches support a human-authored complete/partial condition on the primary retained local objective. The worker uses durable finish reason and incomplete-task metadata, not model-written instructions; an unmet condition records condition_skipped without creating work. Existing join, eight-node, authorization, retention, quota and cancellation bounds remain. The Next editor and JSON-based Python and native review surfaces carry the condition.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 15    | In Progress           | Saved revisions can enter an external delivery review from the Python project library. Python web now includes personal artifact revisions, board tasks and edit review. Five local studios, editable text assets, project grouping, private versions, import and export, task reuse and Rust tool grants. Shared project boards include membership, assigned tasks, due dates, states and revocable version links. Board members can suggest revisions for author approval. Native clients read shared versions and manage assignments. Both mobile platforms run all five studios and support private revisions and export. Research can cite public DOI records with an explicit role grant. Board administration, saved version sharing, suggestions and author-only acceptance extend to both mobile clients.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| 16    | In Progress           | Private jobs support CPU image edits, audio conversion, silent clips, sampled frames, reviewed diffusion edits and keyword search of authorized results. Approved BLIP deployments answer questions about private images and bounded MP4 frame samples. Neural jobs use scoped deployment admission, explicit seeds, fenced publication, private receipts, expiry and deletion. Python web includes the private library and local transcript lifecycle. Apple and Android can extract a local video frame into a private PNG draft. Queued Rust header sampling and PCM peak and RMS analysis, browser image resize, video frame capture, local voice playback and PNG export. Private storage includes upload, listing, frame persistence, download and deletion. On-device background WAV clipping, normalization, downmix and private export support files up to 32 MiB. WebM video clips, captions and title cards support local export and private upload. Queued private WAV transcription, cancellation and export use a separate offline PyTorch worker. Local creative agents can draft editable graphic layouts and scores for on-device PNG and WAV rendering. MP3 clips up to 150 seconds can be edited and exported to WAV on compatible browsers. Apple and Android offer local image and PCM clip editing with explicit export. Additional formats and eligible hosted generative endpoints remain open. Private media now accepts BMP, AIFF PCM and compatible ISO-BMFF MOV, using the original private slot, actor/workspace, storage-version and backup boundaries. Web and native editors can produce PNG from supported BMP/MOV decoders; AIFF is available for private upload/download and speech recognition, not the existing WAV clip editor. Offline speech accepts uncompressed 8/16/24/32-bit PCM WAV or AIFF, mono/stereo, 8–48 kHz, 0.25–20 seconds and at most 4 MiB. The original bounded speech job, source checks, consent, cancel, erase and retention remain. Reviewed local procedural graphics and melodies now have a dedicated private durable render operation on the existing workflow queue and Rust sandbox. The bounded renderer creates 128×128 indexed BMP or up to two seconds of 8-bit 8 kHz PCM WAV. Each submission requires explicit consent; the exact immutable design, actor/workspace, cancellation, fenced pure checkpoint recovery and private digest-validated artifact receipt are preserved. History omits artifact bytes, exact read allows export, erase removes design and result and the worker cleans expired records after 24 hours. Next, Python web, SwiftUI and Compose expose JSON design presets, submit, refresh, cancel, erase and download. Exported copies may be independently uploaded using existing private media. Separate offline neural generation supports approved VITS, MusicGen, Stable Diffusion and text-to-video artifacts. Hosted generation remains blocked. The composite video-understanding result also includes a bounded sampled visual evidence summary; it is not full temporal video reasoning. Restored private video-understanding, source-bound subtitle sidecars, bounded denoise/speech filtering/trim/clip, and CTC-derived SRT/VTT export across five clients (54000/56000); long-file and full timeline acceptance remain open. Decoder PTS and contiguous audio clock association; caption revision editing remains open.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| 17    | In Progress           | Model registration, grant reductions and retirement produce reviewed offline inventory revisions. Local route previews and workers use loaded context limits. CUDA training resumes bind physical UUID and memory budget. Reviewed chains can switch registered local deployments or transfer released evidence between local and hosted jobs. Worker sightings, exact registered route selection, device reservations and retained decision history support the [compute routing contract](architecture/COMPUTE_ROUTING.md). Isolated llama.cpp, C++, Transformers, PyTorch, training and promotion, CUDA admission and optional shared GPU lock. Reviewed transfers support both local-to-hosted objectives and hosted-to-local synthesis. Configured engine identity and opt-in pre-dispatch local recovery are integrated. An optional workspace registry pins artifact identity, engine, device and generation ceiling. Optional device UUID admission and final-block fine-tuning with exact optimizer layout binding are available. Broader hybrid routing and hardware acceptance remain open. Optional caller-selected aggregate hosted input and total-token ceilings are now bound to the immutable root manifest, preflighted against current token evidence and independently enforced by the existing shared-budget claim and dispatch barriers. These caps only narrow the original envelope; unresolved charges remain conservative, and local recovery is separately authorized. Next.js, Python web, SwiftUI and Compose expose the limits for new objectives. Older root manifests remain unchanged. Durable local workers now persist the registered artifact digest, immutable inventory digest and revision, engine, exact CPU/CUDA identity and profile output limit before first inference. A resumed objective must use the identical route; specialist reservation is restricted to the matching deployment and dispatch rechecks the root lease, exact specialist claim, live context and registered listener after waiting for capacity. Historical unbound work cannot be represented as a newly registered route. The registered llama.cpp/Transformers aliases encode device and artifact identity; registered CUDA additionally requires the same host GPU lease file and the approved physical UUID. The existing CPU service and explicitly unregistered legacy mode remain available. This is process admission, not hard VRAM partitioning. Local direct streams pin the route across planning and synthesis. Web, Python web and native saved-run views expose the bound identity. Upgrade registry-enabled listeners, readers and workers together; in-flight old registered work must drain before upgrade. This does not enable additional hosted calls, parallel arbitrary model selection or automatic context transfer. Registered local durable workers now inspect the pinned inventory and ready listener before claiming. The existing shared lease transition filters by approved workspace, output capacity, retained exact model/device route and first-attempt eligibility. It binds the registered route atomically with the claim; legacy workers cannot take already registered jobs. No new queue or hosted transfer is introduced. An offline operator utility prepares promotion and rollback handoffs for two approved Transformers bundles, verifies both model and registry manifests, requires digest-pinned exact transition approval, restricts the device and grants, and writes a new private selection.env plus a final receipt with activated:false. It does not activate, restart, train, download or overwrite artifacts. Registered local routes now publish advertised, configured, loaded and effective runtime context and slot counts through the existing listener registry. Reviewed route decisions bind the complete profile; the first registered claim records objective, route revision, artifact/device/inventory identity, worker/fence and generation ceiling in the existing local run. Replacement fences must retain that profile; specialists independently check their runtime. All five route clients display context state and conservative input/output allowance, distinct from exact template token counts at dispatch. Migration 20261214055000 is source-only. The existing 4096 platform ceiling remains; missing observations block execution.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 18    | In Progress           | Workspace agents and workflows now support digest-reviewed updates, detach, uninstall, history and search. ORCID public works now page through at most ten DOI records using signed, one-use actor-, workspace-, identity-revision- and public-snapshot-bound cursors with 15-minute expiry and replay/change rejection. Web, SwiftUI and Compose selectors support explicit continuation. The signing key is a dedicated file-backed secret in Compose and Terraform; migration 20261214012000 is prepared but not applied. Each page requires an explicit user request; no automatic ORCID synchronization or lookup runs. Crossref and DataCite remain independently consented. The Python client supports workspace template publication and installation. Opt-in GitHub public profile OAuth, leased opt-in synchronization, signed public push hints, Gemini credentials, workspace marketplace for agent presets and workflows, private installation and withdrawal. Connected users can select public repository metadata for local research. Signed outbound artifact delivery requires separate human approvals. A one-use role grant reads a digest-bound snapshot of public GitHub metadata. Apple and Android include private installation, editing, version history and publishing. Provider activation and broader integrations remain open. Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 19    | In Progress           | Admins see retained local compute attempts and reserved slot milliseconds by workload and device class. Internal subscriptions bind seat estimates to explicit rates, tax settings and draft, issue and void decisions. Workspace role policies now cover neural jobs. Admins can inspect daily admissions and remaining capacity with threshold warnings. Organization roles, audit and usage exports, retained job performance metrics, daily workspace limits and change history. Optional free reporting subscriptions provide monthly receipt records. Owners can issue immutable internal statements for closed periods. Monthly workspace and daily member ceilings and local role usage are integrated. Owners can save and void internal seat estimates against closed reporting statements. Owners can further restrict new durable admissions by member role. Native owner controls include restrictions, statement issuance and internal estimates. Commercial activation, tax invoices and broader enterprise administration remain open. Payments and paid inference stay disabled.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 20    | In Progress           | Native clients select private vision sources, export answers and stop linked branches. Native controls include reviewed allocations, internal invoices, OCR and template maintenance. SwiftUI and Compose provide native route approval and generation controls. The Tauri launcher also handles these actions through fixed Rust API targets and a separate native session. It supports secure session rotation, schedule and template controls, local approvals, knowledge, private text ingestion, direct resource review and activity alerts. The desktop launcher includes account, team and workspace selectors. Native clients also expose comparable model priorities, capacity trends and video frame export. Tauri approved workspace destinations, SwiftUI and Compose live specialist activity, session, chat, approvals and notifications. Apple and Android support hosted objective intake, review and advancement plus local knowledge selection. Both mobile clients support conversation browsing, edits, regeneration, continuation and objective stop. Tauri offers local browsing data removal. SwiftUI and Compose add attachment extraction, comparison, alternate routes, pre-dispatch recovery, history organization, local role and collection settings, project tasks and delivery review. Mobile Knowledge, projects, private Gemini context, evidence transfers and all five productivity studios share Python commands. Native workflow history, cancellation, schedule controls and marketplace operations use the shared API. Catalyst is configured. Mobile clients also expose governance and reporting, private media, speech jobs and browser-compatible encrypted conversation files. Workflow progress, schedule halt and private media editing use existing identities. Native file ingestion, durable role grants, guided schedules and run history are integrated. Broader parity, platform builds and signing remain open. SwiftUI and Compose include unused-grant revocation and objective-bound external review, consent and receipt display. Platform acceptance remains open. Explicit human-authored local model/tool graphs now have up to three prerequisite nodes plus synthesis, per-task one-use pure-tool permissions over the original input, fenced dispatch and durable receipt recovery, and individual revocation in Next.js, Python web, SwiftUI and Compose. Migration 20261214021000 is prepared only; acceptance and broader external effects remain open. Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only. Native private render submission and verified export now share the existing workflow operation. Tauri plays receipt-verified private MP4 results inline and releases temporary media URLs when playback panels close. All five route preview clients expose loaded context state and capacity; acceptance pending.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| 21    | In Progress           | Operator alerts now expose severity, actionable explanations, queue-delay and expired-lease conditions, specialist availability, ambiguous Gemini claims, and local CPU/GPU listener shortages; transitions are deduplicated and delivered to the local operator journal with bounded per-alert cooldown. Provider credential/quota readiness and physical utilization remain unavailable unless independently instrumented. Optional CPU and CUDA Compose overlays, Terraform CPU and GPU placement and a loopback neural worker exporter are defined. A separate Terraform delivery consumer mounts its own login and signing key. Optional Terraform local profiles add loopback HTTPS, research credentials and media without speech. Optional systemd status markers feed private backup freshness metrics and dashboard alerts. Docker, Terraform, TLS proxy, bounded production logs, private metrics, file-based secrets, encrypted backup timer and existing recovery tooling. Next standalone BFF packaging, a dedicated TLS listener and off-host encrypted replication definitions are prepared. Optional parser isolation and signed artifact delivery profiles are prepared. Terraform covers CPU registry, PDF and distributed specialist profiles. Compose and Terraform profiles isolate model-backed speech processing. The private operations dashboard covers the speech worker and Terraform can add the standalone browser. A separate production Terraform module wires read-only browser ingress through Go and mTLS with private metrics. Frozen media snapshot encryption and offline extraction can accompany PostgreSQL backups. Actual archive storage, environment provisioning, operational acceptance and rollout remain pending. Two opt-in external effects (create work item and publish private review notice) extend the existing objective-bound artifact ledger, with fixed receiver paths, an expiring operator registration revision, exact saved payload, independent administrator/author decisions, a one-use dispatch claim, separate receiver authentication, and no ambiguous replay. Next.js, Python web, SwiftUI and Compose expose action selection and review. An isolated reference receiver commits the actual work-item/inbox record with its receipt; no third-party account or public notification is enabled. Migration 20261214022000 is prepared only. Registered local claim filtering and bounded private-render expiry reuse the existing worker and deployment boundaries. Offline Transformers selection and rollback produce non-activating reviewed handoffs. Scoped provider readiness and optional measured host hardware exporter (58000); activation pending.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |

See the [resume checkpoint](migration/INTEGRATION_IMPLEMENTATION.md#private-processing-checkpoint) for remaining tasks and external dependencies.

Record implementation when integrated source exists. Record verification or production acceptance only with evidence for the applicable revision and environment. This branch used the owner's implementation-only process.

## Historical phase notes

These entries record the scope and evidence of earlier revisions.

00 Repository audit — Complete.
01 Architecture — Complete; approved 2026-11-28.
02 Application foundation — Complete; application CI passed.
03 Supabase DB/security — **Complete.** Hosted project ACTIVE_HEALTHY/Postgres 17.12; migrations 001–008 recorded/applied; six public tables RLS enabled and forced; grants/policies/constraints/indexes, private Storage and audit foundation verified. Remote synthetic tenant tests passed and rolled back; hosted types generated. See [Phase 03 hosted report](PHASE03_HOSTED_IMPLEMENTATION.md).
04 Authentication/workspaces — **Partially complete.** Hosted migrations 004 and 009–014 applied. Signup/sign-in/callback, verification resend, recovery/reset, profile/avatar, workspaces, settings, membership roles, invitation lifecycle, audit, digest-only tokens, rotation, durable expiry and DB resend cooldown implemented. Public privileged RPCs are SECURITY INVOKER wrappers; private SECURITY DEFINER implementations have empty search paths and constrained grants. Hosted RLS/RPC checks passed; security and health advisors have zero findings. Application CI and Database CI passed on source snapshot 6f28473 (runs 46139799192 and 46139799244). Application CI includes 38 unit tests and 5 Playwright browser smoke tests; Database CI includes migration replay, DB lint, pgTAP and generated-type/application type-check. Live hosted Auth/SMTP, real Resend delivery and account-to-account browser journeys remain unverified. Vercel deployment is deferred by owner for the final hosting pass.
05 App shell/design system — **Partially complete under owner-approved sequencing exception.** Shell implementation and 61 unit tests exist; on remediation commit `5cdbe84` format/lint/typecheck, 61 unit tests, build, and all 6 Playwright smoke tests passed; database CI also passed on that SHA (a parallel DB run had an environment port collision). Authenticated responsive checks at six widths and rendered accessibility/contrast verification remain outstanding. Authenticated responsive checks at six widths and rendered accessibility/contrast verification remain outstanding. See `docs/PHASE05_IMPLEMENTATION.md`.
06 Provider gateway — In Progress (see [consolidated report](PHASE06_CONSOLIDATED_IMPLEMENTATION.md)).
07 Model Hub — In Progress; read-only Python registry and authenticated browser verified, full product requirements remain.
08 Chat — In Progress; durable offline Chat accepted, full product requirements and live inference remain.
09 Compare/routing — In Progress; durable offline comparison accepted, full metrics/evaluation requirements remain.
10 Agent runtime — In Progress; bounded plan candidate exists, full runtime and Agent Studio remain.
11 Tools/approvals — Not Started.
12 Knowledge/memory — In Progress; durable knowledge application candidate under repair.
13 Multi-agent — Not Started.
14 Workflow automation — Not Started.
15 Productivity studios — Not Started.
16 Media — Not Started.
17 Local/hybrid AI — Not Started.
18 Integrations/marketplace — Not Started.
19 Org/analytics/billing — Not Started.
20 Desktop/mobile — Not Started.
21 Production readiness — Not Started.

Track detailed prompt status in [docs/PROMPT-STAGE-CHECKLIST.md](PROMPT-STAGE-CHECKLIST.md).

Phase 05 acceptance CI found a Prettier parse error in the axe test before browser tests. Fixed in `f1f4b0a80bcd405d18732371861d6005e6eb3f91`; final run pending.

CI security refinement: local Supabase startup output is suppressed to avoid printing generated service keys, and the ephemeral anon/service keys and generated E2E password are masked in GitHub Actions logs. No secrets are committed.

## Authenticated E2E remediation update

The first full CI browser execution exposed a real public-environment bundling defect: the client helper passed the complete `process.env` object to validation, preventing Next.js from statically replacing `NEXT_PUBLIC_*` variables in the client bundle. The authenticated browser therefore displayed a missing Supabase configuration alert and all login-dependent scenarios failed before authentication. Fixed in `env.ts` by referencing each public variable directly, with a regression unit test. Re-run CI on the fix commit is required before acceptance. Responsive and axe tests did not reach their intended authenticated states in the failed run; no responsive/accessibility pass is claimed.

Latest Application CI was blocked during Supabase CLI setup by a GitHub API rate limit. The workflows have been updated to use `supabase/setup-cli@v3` with `v2.stable` (fixed CLI major) to avoid the `latest` GitHub-release lookup. Re-run CI on the workflow-fix SHA remains pending.

## Python-first architecture transition

[PR #92](migration/INTEGRATION_IMPLEMENTATION.md#pr-92-replay-and-contract-repairs) is **In Progress** for phases 02, 06 and 12. It covers migration replay, Gemini consent and budget enforcement, the private API snapshot and confirmed knowledge deletion. The application, database, Python and Go workflows passed at `ec50803`. See the PR for verification of the subsequent SQL lint repairs.

The owner has approved Python/FastAPI as the target backend and Python as
the agent/runtime language. TypeScript remains the web UI/BFF and legacy
backend until migrated. Supabase, SQL migrations and security policies are
retained. The migration is a cross-cutting implementation track, not a
claim that existing phases passed.

See [migration stages and gates](architecture/PYTHON_FIRST_MIGRATION.md).
The first slice adds a private core API and opt-in read-only profile route.
Go, Rust, C++/CUDA, native clients and infrastructure are required, staged by the Phase 00–21 acceptance order.

Python migration slice two: opt-in authenticated workspace reads, shared
identity verification and disposable two-account Auth/RLS integration CI
are implemented in the draft. Verification remains in progress; Phase
04/05 release gates are unchanged and no AI execution or hosted schema
changes are included.

Python migration slice three: optional profile updates and atomic
organization/workspace provisioning using the existing RLS and RPC
contracts, with separate default-off write activation and disposable
two-user mutation acceptance tests. Implemented in draft; verification
pending. Phase 04/05 hosted and integrated release gates are unchanged.

Phase 05 consolidation remediation: PR #45 previously passed 19 of 21
browser tests; candidate fixes address the inert command trigger test
and accessible visible-label spacing. Exact-head application and database
CI must pass before merge consideration. Live acceptance remains open.

## Product requirements addendum

See the [competitor-gap requirements and existing issue crosswalk](product/COMPETITOR_GAP_REQUIREMENTS.md). Proposed requirements remain subject to owner review; phase statuses and implementation ownership are not changed by this link.

## Consolidated Phase 06 candidate

Phase 06 is in progress. See [6.1–6.12 crosswalk](PHASE06_CONSOLIDATED_IMPLEMENTATION.md)
for consolidated implementation and evidence. Phase 04/05 final acceptance
remains deferred until after Phase 21 implementation. Live strict-free
execution, complete CI and production release gates remain open.

Phase 06 scoped quota and bounded recovery follow-up: implementation
candidate on PR #72, with exact-head CI pending. No live execution,
hosted migration or scheduler activation is authorized. The provider
scope is not a claim of verified free model availability.

## ThinkFrame product name and visual identity

The ThinkFrame product rename and web branding are implemented in a dedicated
review branch. See
[ThinkFrame brand assets and acceptance criteria](product/THINKFRAME_BRAND.md).
Application CI and rendered visual acceptance are required before release. No
phase completion statuses or backend migration gates change.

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

## Phase 06 routing and health candidate

Remaining Phase 04/05 final acceptance is deferred until after Phase 21
implementation by owner direction. Phase 06 is in progress: compatible
strict-free routing and account health/cooldown logic are implemented in
stacked offline candidates. See [routing](PHASE06_ROUTING_PLAN.md) and
[health](PHASE06_PROVIDER_HEALTH.md). Production persistence, trusted
observations, live inference and release verification remain pending.

## Durable provider health storage

See [durable provider health](PHASE06_DURABLE_PROVIDER_HEALTH.md) for the
revision-checked store, concurrency and restart evidence. The combined
candidate preserves the #73 single-read reconciliation of ambiguous writes;
no replay or live probing is enabled.

## Exact loaded-tokenizer route preview · 2026-12-14

Source commits `741dc86f14f7c2209048e508d930540b8af69130` and `4992ed1444c3acd7e4e8dc3c646ceba4904e90b4`.

Registered route preview now uses the authenticated non-generative `/v1/chat/completions/input_tokens` endpoint with the exact reviewed user-message shape. It rechecks the exact active route and complete loaded `ContextProfile` before and after tokenization. Missing counts block eligibility; no UTF-8 byte estimate fallback is used. The exact count participates in the route decision digest and effective-context/output comparison. Existing migrations 49000 and 55000 remain authoritative; no migration was added. Existing clients already display context state and input/output/remaining capacity.

This closes route-preview byte estimation only. Later planner, knowledge, tool and specialist prompt compositions still require exact dispatch-time accounting. Broader adaptive graph expansion and cross-engine recovery remain open. No tests, builds, lint, type checks, manual CI inspection or validation were run.


## Exact local prompt accounting · 2026-12-14

Implementation commit `3645cd2d67e98cf1240ae602bab687e23d13a91f` adds exact local prompt measurement at the final serialized-message boundary. The loaded llama.cpp or Transformers listener's non-generative input-token endpoint measures the complete system/user message array using the same configured chat template as generation. The measurement includes a digest of the exact serialized completion payload, registered route, artifact/inventory revision, device identity and full loaded context profile. Dispatch repeats the count and rejects any changed payload, route or profile before generation. Planner, each model specialist, direct answer and final synthesis receive independent measurements; streamed synthesis is checked against the same measurement. Knowledge selection now measures the full composed prompt for each candidate excerpt and retains only excerpts that fit the actual loaded context; it does not use byte estimates as token counts. The route preview digest includes its exact input bound and explicitly labels that preview as objective-only, not a guarantee for later planner/evidence prompts.

Forward migration `20261214060000_local_prompt_token_reservations.sql` adds private, RLS-protected, immutable per-node input/output reservations over the existing local objective and route-root ledgers. Reservation admission is transactional, bound to actor/workspace, objective/root, worker/fence, route and context profile, and rejects changed retries. Reservations are conservative across interrupted attempts; no ambiguous generation is replayed or refunded. Existing 5,120 local-output route-tree ceiling remains authoritative; the additional local prompt ledger separately caps aggregate input and output. The migration is prepared only and has not been applied.

Changed source: `apps/core-api/local_inference.py`, `local_agent.py`, `local_run_worker.py`, `local_token_stream.py`, `local_api.py`, `hybrid_routes.py`, and the new migration. This is an implementation increment, not proof of runtime acceptance. The local durable reservation path is currently bound to registered local deployments; legacy unregistered paths still receive exact per-call tokenizer/context checks but do not receive the new durable per-objective reservation ledger. Distributed specialist replies are checked against the coordinator's measured prompt count, while a separate specialist-side durable reservation and exact digest handoff remain follow-up work. Tool nodes are non-model operations and do not reserve model tokens. Gemini retains its existing model-derived input upper-bound and quota reservation contract; exact provider tokenization of the final hosted wire payload is not claimed. All route previews remain non-executing. No tests, builds, formatting, lint, type checks, CI inspection, database replay, hosted migration, deployment or activation were performed. AAI-03/04/05/07/08/09 and Phases 08/10/12/13/17/20 remain in progress.


## Durable Gemini count evidence and coordinator local settlement · 2026-12-14

Source commits include `f6f240255f7ab8d69f0d163cfb3d912a0b3c7bf4`, `efe7fb0ffd7249adfc5e8386a80361aa1cfc194a`, `36959392e54ce293352375ba03e55f3c9ca2656c`, `8603cc11816545863bbac84ec01e3ebb55737ac4`, `1f48351de323fcd4f9f24dc88175ab271da0b103`, `a2caec4e10d11a3b57c2d4d0316c9a9488f979f3`, `77836d66e0dca57dae80f94db098161d9c242d54`, `f4f0485b891e03ec30badddebc3d201d6a23d714`, `eb213d5c3a86105d05b4d9d3af6dd076688cf233`, `c8ebf32084ff235de4648b5b75d890a5b27a0477` and `41ce0a9cd98ad62ddfc9e7d89dd1566ca216f8eb`. Forward migration `20261214062000_gemini_token_count_evidence.sql` adds immutable count-preflight evidence directly to the existing `public.ai_free_quota_reservations` rows; it does not create a second provider ledger. The service-only RPC binds evidence to the claimed quota reservation, durable worker/fence, actor, workspace, root, node, model, credential revision, model evidence revision and route digest. It stores request digest, count-response digest, method, timestamp, modality, coverage and exact count or an explicit unavailable status. Count evidence is persisted before the durable effect barrier and cannot authorize inference or settle a provider charge. The existing quota lifecycle continues to hold the provider request, actual usage and independent cost reconciliation. A forward wrapper records whether exact preflight input count matches provider-reported actual input usage; mismatches are explicitly surfaced while conservative settlement rules remain in force. The live Gemini worker now requires the evidence callback and moves the effect barrier after count preflight, preventing a count-only request from being recorded as inference dispatch.

The supported exact count remains the current text-only `prepare_text` GenerateContent request. Unsupported/failed count operations persist `unavailable` evidence and retain the model-derived conservative upper bound. Image, audio, video and arbitrary function-declaration payloads are not claimed to be exactly counted by this adapter. Provider-reported usage, count evidence and independently verified zero-cost evidence remain separate. No paid fallback or alternate provider was added.

The registered-local coordinator now invokes the existing SQL `dispatch_local_prompt_tokens`, `settle_local_prompt_tokens` and `mark_local_prompt_uncertain` lifecycle for non-distributed local model calls. Distributed specialist nodes continue using the same reservation and specialist preflight/dispatch/settlement row, avoiding double reservation. Coordinator recovery reads the existing `read_local_prompt_budget` projection before execution and reconciles again after completion, so retained reservations are not double-counted on resume and uncertain dispatched work remains charged. Local root totals are checked against actual successful usage without refunding unresolved reservations. Tool-only nodes remain outside model-token accounting.

Prepared migration only; no database replay or hosted migration was applied. No tests, builds, formatting, lint, type checks, browser checks, manual CI inspection, deployment or activation were performed. Runtime acceptance, provider API behavior, and external zero-cost evidence remain unverified. The reviewed objective graph is still bounded fan-out/fan-in, not arbitrary adaptive mixed DAG scheduling. Next source work is dependency-ready adaptive graph scheduling/recovery and the remaining Phase 16 media lifecycle, accelerator accounting, enterprise, connector/marketplace, native parity and infrastructure gaps. Phases 04–21, AAI-01–09 and the technology checklist remain in progress where source requirements are still open.


## Reviewed mixed-graph dependency scheduling · 2026-12-14

Prepared forward migration `20261214063000_adaptive_route_dependencies.sql` extends the existing `private.reviewable_graph` validator and `public.review_route_graph` projection without adding another queue or ledger. Reviewed graph plans can now express up to three bounded local/Gemini model nodes in topological order, with each non-final node having either no predecessor or one previously declared predecessor; the existing final local synthesis remains the bounded fan-in over all released nodes. A dependent node is not marked ready until its predecessor has a released, authorized source receipt. The returned node projection identifies the dependency and source job. Existing per-node consent, payload digest, model/route eligibility, quota, root-budget, worker lease and dispatch gates remain in the original route submission path. Parallel independent nodes remain possible under the existing single-flight/route capacity controls. The graph is still deliberately bounded: it does not yet support arbitrary multi-parent intermediate joins, conditional nodes, general Rust tool/knowledge/media nodes, automatic permission expansion or full adaptive reassignment after uncertain effects. Migration is prepared only; runtime acceptance and migration replay remain pending.


Graph refinement: migration `20261214063000_adaptive_route_dependencies.sql` now validates a topologically ordered bounded DAG in which each non-final node is independent or depends on one earlier node, and final synthesis depends on the graph's terminal nodes. This permits mixed sequential chains and independent branches while preserving exact released-source receipts. `route_siblings` resolves the actual terminal dependencies for fan-in rather than assuming all terminals share one parent. Intermediate multi-parent joins, conditional/tool/knowledge/media nodes and automatic uncertain-effect reassignment remain unsupported and must stay blocked rather than being silently dropped.

## Adaptive graph and media-client continuation · 2026-12-15

The existing bounded graph now has general multi-parent dependencies, conditional evaluation, intermediate joins, partial synthesis, exact pure-tool/knowledge/media operation review and dispatch-time uncertainty projection. Registered media route/source/caption selection and explicit approval are integrated in Next.js, Python-rendered web, Tauri, SwiftUI and Jetpack Compose. Python web renders the full bounded graph.

This is a source implementation increment, not phase completion. Phases 13, 16, 17, 18, 19, 20 and 21 remain in progress where requirements are open. Automatic graph advancement after authorized node completion, immutable adaptive plan revisions, specialist reassignment, complete cross-engine resource accounting, long-form media/caption lifecycle, enterprise entitlements, connector/marketplace completeness and remaining infrastructure source work are not yet complete. Runtime acceptance and external activation remain separate and pending.

## Graph cancellation continuation · 2026-12-15

Exact graph-node and specialist-branch cancellation now reuse the existing durable-job cancellation lifecycle. Dependent descendants are processed in reverse topological order, and final synthesis is preserved where partial released evidence remains eligible. All five client surfaces expose explicit confirmation and cancellation receipts. Root cancellation remains on the existing route-tree stop path.

This source increment does not complete autonomous orchestration, adaptive plan revision, cross-engine uncertain-effect reconciliation or native parity as a whole.


## Media capability discovery gate correction · 2026-12-15

Source implementation now separates registered neural-media discovery from the workflow and Rust tool feature flags. Private media storage, registered deployment, workspace authorization and resource admission remain required; procedural rendering still requires its workflow and Rust tool runtimes. This is a narrow Phase 16 / AAI-08 source correction, not phase completion. Long-form media, caption revision lifecycle, autonomous graph advancement, adaptive plan revisions, cross-engine accounting and runtime/native acceptance remain open. No tests, builds, CI inspection, migration replay, hosted migration, deployment or activation were performed.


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

[Authoritative Batch 01 checklist, exact files/commits, dependencies and Unit 102 resume](migration/BATCH_01_NEURAL_EXECUTION.md). Source status: 16/23 (69.6%) complete, 7 partial; graph-bound and multi-checkpoint replacement remain fail-closed, not completed. Runtime acceptance, activation and production deployment remain pending. No owner-prohibited validation, CI inspection, migration application or deployment performed.

## Units 102–103 — Batch 01 graph hold fencing and resume

Functional commit `440091e621029400143bcc1ffddcfb09544026b4`: forward migration `supabase/migrations/20261216003800_graph_neural_hold_fencing.sql` includes independently retained primary and delegated allocations in existing root/node uncertainty, including surviving signed lineage and attempt tombstones. Current active ownership is distinguished from uncertainty. The standalone replacement predicate excludes retained graph-bound receipts even if the route leg is absent. New receipt bindings use the current reviewed graph revision, not the route-leg ordinal; prior immutable receipts are preserved. Existing graph reservation accounting remains conservative; no graph successor, new grant or budget refund is inferred. At this checkpoint there are 223 tracked SQL files, both 66000 originals and the reserved staging identity remain untouched. Unit 103 updates the [authoritative Batch 01 checklist and exact resume](migration/BATCH_01_NEURAL_EXECUTION.md); next Unit 104. Source remains 16/23 complete and 7 partial. Runtime acceptance, migration application, external activation and deployment remain pending.


## Batch 01 source completion (17 December 2026)

Units 104–119 complete the Batch 01 source checklist on PR #90 through functional commit `dfed47ea3956c7a9e9d8e22c07ed64d2718a37bf`. The implementation extends reviewed graph successors, aggregate resource accounting and inherited checkpoint provenance. It adds independent receipt recovery, supervisor interruption classification, signed admission, exact source and publication fencing, and permanent evidence-loss classification. The five clients use the existing graph review interface for acceptance and rejection. Operations expose complete replacement blocker counts with unavailable evaluation reported separately.

Phases 16/17/20/21, AAI-06/07/09 and S5-07/S6-01/S6-03. Forward migrations 20261216003900–20261216005400 extend the existing neural dispatch and reviewed graph contracts. The source inventory now contains 239 SQL files. Historic migrations, both 66000 originals and reserved 15000100 are preserved. Runtime acceptance, external activation and production deployment remain separate. Historical attempts remain unresolved wherever exact evidence is unavailable.

The [authoritative Batch 01 checklist](migration/BATCH_01_NEURAL_EXECUTION.md) records the 23 source-complete items, confirmed functional SHAs, exact changed files, migration filenames, and activation dependencies. Unit 120 is the source completion record. Batch 02 is the next assignment and remains unstarted.

## Batch 02 objective intake and reviewed planning

Private intake and independently confirmed local execution now reuse the existing routes, durable local worker and LangGraph driver. Direct and reviewed text-team execution have source coverage. Broader graph planning, hosted execution from intake and general semantic clarification remain open.

[Batch 02 checklist and resume checkpoint](migration/BATCH_02_OBJECTIVE_PLANNING.md). Runtime acceptance, external activation and production deployment remain separate.

## Units 138–157 · AAI-02 and AAI-03

Autonomous planning now groups compatible tasks by scope and dependencies and rechecks original evidence before graph reuse. Direct work avoids a separate planner.

Batch 02 has 20/30 source-complete (66.7%) and 10 partial. Batch 01 remains 23/23. Historical reconciliation, runtime acceptance, activation and production deployment are separate. No migrations were applied.

[Source inventory and resume checkpoint](migration/BATCH_02_OBJECTIVE_PLANNING.md) through functional commit `06fcaf95e3b3b4dc3cb5c290d31ce477bc55013f`.

## Batch 02 · Units 158–170

Model-free deterministic operations, explicitly nominated strict-free specialists and scoped upload digest checks are connected to intake.

[AAI-02 and AAI-03 evidence](migration/BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.

## 2026-12-27 · PR #90 · Queued sandbox permissions

In Progress · Phases 10, 11, 13, 14, 20 and 21 · AAI-03–09.
All five clients distinguish workspace grants from permissions available
to a queued run. An owner can restrict work after submission. New and
renewed permissions need separate review. [Upgrade order and scope](DATABASE_MIGRATIONS.md#queued-sandbox-permissions).

## 2026-12-27 · PR #90 · Recovery of optional outputs

In Progress · AAI-04–09 · Phases 10, 11, 13–15 and 20. A completed
comparison can retain its counts and line changes while a separately
reviewed draft recovers omitted digests. The two objectives share a
read-only result view. [Database scope](DATABASE_MIGRATIONS.md#optional-tool-recovery).

## 2026-12-27 · PR #90 · Dispatch slot measurements

In Progress · AAI-04/05/07–09 · Phases 13, 14, 19 and 20. Run review
shows peak reservations and the range of observed slot limits. No
measurement is inferred from elapsed time or planned concurrency.
[Database scope](DATABASE_MIGRATIONS.md#dispatch-slot-measurements).

## 2026-12-27 · PR #90 · Verified knowledge excerpts

In Progress · AAI-02/03/06/08/09 · Phases 08, 10–12, 14 and 20. Local
evidence review can use a small range from a multibyte chunk whose
full text exceeds the context budget. All five clients use the same
proposal and confirmation path. [Scope](DATABASE_MIGRATIONS.md#verified-knowledge-excerpts).

## 2026-12-27 · PR #90 · Evidence sizing before execution

In Progress · AAI-02–04/06/08/09 · Phases 08, 10–12, 14 and 20.
The five review surfaces show measured local prompt bytes even when
text execution is unavailable. A busy worker alone no longer leads
to an excerpt recommendation. Repeating an identical save can recover
the committed version when a concurrent confirmation finishes first.

## 2026-12-27 · PR #90 · Per-operation evidence budgets

In Progress · AAI-02–06/08/09 · Phases 08, 10–14, 17 and 20.
Explicit local source groups retain their assigned outputs while the worker
is offline. Review shows the minimum size for each operation. Oversized
groups block launch and can propose smaller ranges without shortening
other groups. [Database scope](DATABASE_MIGRATIONS.md#assigned-evidence-measurements).

## 2026-12-27 · PR #90 · Required dependency space

In Progress · AAI-02–06/08/09 · Phases 08, 10–14, 17 and 20.
Local assignment review now includes the smallest possible released
input for every mandatory parent, including the planner for root work.
All five clients receive the remaining space in the shared review notes.
Actual excerpts still require an exact check before dispatch.

## 2026-12-27 · PR #90 · Oversized group recovery

In Progress · AAI-02–06/08/09 · Phases 08, 10–14, 17 and 20.
When text evidence exceeds the database envelope, the review lists
affected source positions. The owner can approve a smaller selection
without shortening other assignments. The reviewer must request a fresh
plan before launch. [Database scope](DATABASE_MIGRATIONS.md#group-limit-review).

## 2026-12-27 · PR #90 · Joint excerpt budgeting

In Progress · AAI-02–06/08/09 · Phases 08, 10–14, 17 and 20.
Review now estimates the size after a proposed edit, including range
metadata and escaped text. It preserves existing selections and leaves
whole references intact where smaller edits suffice. If no combination
fits, the owner can revise the assignment instead.

## 2026-12-27 · PR #90 · Current objective review

In Progress · AAI-01–05/07–09 · Phases 05, 08, 10–14, 20 and 21.
All five clients retain review history and hide stale actions. Blocked
plans remain available for rejection and eligible revisions. A single
sandbox operation requires a five-minute window. The server rechecks
the remaining time before showing or accepting an execution request.

## 2026-12-27 · PR #90 · Retained sandbox results

In Progress · AAI-01/04/06–09 · Phases 05, 08, 10, 11, 14–16 and 20.
The saved objective shows verified output for a single Rust tool and line
locations for comparisons. Reads reuse the workflow receipt. Missing
or inconsistent output leaves the successful job status visible without
dispatching again or exposing a different result.

## 2026-12-27 · PR #90 · Private answers on saved objectives

In Progress · AAI-02–09 · Phases 05, 08, 10, 13–16 and 20.
All five clients show retained final answers and distinguish partial output,
citation gaps and missing release records. Core checks each ordered part
against the continuation input and verifies the final job and graph revision.
Reading an answer does not authorize a successor or publish content.

## 2026-12-27 · PR #90 · Direct objective answers

In Progress · AAI-02/04/06–09 · Phases 05, 06, 08, 10, 12, 14–17 and 20.
The five saved-objective views also show the full text of eligible direct
model answers. The evidence excerpt limit stays in place. Missing releases
leave the job status readable and never trigger another model request.
See [database scope](DATABASE_MIGRATIONS.md#direct-objective-answers).

## 2026-12-27 · PR #90 · Reviewed office imports

In Progress · AAI-02/06/08/09 · Phases 08, 12, 15 and 20.
Knowledge and chat attachment pickers recognize OpenDocument spreadsheets
and presentations. Tauri adds a private Knowledge preview with a separate
editor step. Office reads share the isolated converter, retain the 32 KiB
upload limit and do not save, publish or start inference.

## 2026-12-27 · PR #90 · Saved Studio document exports

In Progress · AAI-06/08/09 · Phases 05, 08, 15 and 20.
Owners can download their current saved Studio artifact as DOCX, PDF,
XLSX or PPTX. Core renders locally after checking the workspace and exact
revision. The export creates no new version or publication. Data Studio
CSV cells remain literal, including leading equals signs. Use DOCX for
Unicode text outside the PDF font repertoire.

## 2026-12-27 · PR #90 · Save a released answer to Studio

In Progress · AAI-02/04/06–09 · Phases 05, 08, 10–15 and 20.
From a saved objective, review a direct answer, final synthesis or
single-tool result and choose **Save private copy to Studio**. The
Objectives project retains the text and any completion or citation
warning independently of the original result. The action cannot publish,
dispatch work or overwrite a later Studio edit.

## 2026-12-27 · PR #90 · Released graph input limits

In Progress · AAI-02–09 · Phases 05, 06, 08, 10–14, 17 and 20.
Plan review estimates the size of a final synthesis if each dependency
supplies a 240-byte excerpt. Once results arrive, the five clients show
the actual serialized size before extra context. An oversized input
blocks model preview without hiding the graph or cancellation controls.

## 2026-12-28 · PR #90 · Review smaller final inputs

In Progress · AAI-02–09 · Phases 05, 08, 10–14 and 20.
Eligible local tool and knowledge plans can propose one intermediate
summary when the estimated final input exceeds 2,000 bytes. All five
clients show the affected branches and projected size before saving a
revision. Saving starts no work. Each operation needs fresh review.

## 2026-12-28 · PR #90 · Review oversized intermediate inputs

In Progress · AAI-02–09 · Phases 05, 08, 10–14 and 20.
Plan review now flags oversized model inputs before the final step.
For eligible local plans, the proposed revision adds a summary before
the affected step. Other consumers retain their original dependencies.
Each revised plan needs a new review before execution.

## 2026-12-28 · PR #90 · Private copies from sandbox review

In Progress · AAI-04, 06–09 · Phases 05, 08, 11, 13–15 and 20.
All five clients now offer a separate confirmed Studio save for eligible
sandbox reports and individual results. Core reconstructs the document
from the current linked run. A save neither publishes nor queues work.
The private document persists beyond the source retention window.

## 2026-12-28 · PR #90 · Reduce inputs for several local steps

In Progress · AAI-02–05, 07–09 · Phases 05, 08, 10–14, 17 and 20.
One reviewed draft can now reduce multiple oversized inputs. Steps
can share a summary when their first dependencies match in order.
Different inputs can receive independent summaries. All five clients
show estimated sizes and the proposed changes before saving.

## 2026-12-28 · PR #90 · Keep a complete recovery report

In Progress · AAI-04, 06–09 · Phases 05, 08, 11, 13–15 and 20.
After recovery, review the original objective to save one private
report covering both sandbox runs. Core checks both linked results
and requires all steps to be complete. The report preserves the
source run for each step, usage totals and any verified comparison.
Partial reviews remain readable. Publication is a separate action.

## 2026-12-28 · PR #90 · Export comparison reports with arrows

In Progress · AAI-06/08/09 · Phases 12, 15 and 20.
Studio PDF export handles the line mapping arrows in saved comparisons
using the built-in symbol fonts. Text wraps to the measured page width
and retains repeated spaces. Choose DOCX for scripts outside the
supported fonts. No font download or external conversion is required.

## 2026-12-28 · PR #90 · Source references across continued answers

In Progress · AAI-04–09 · Phases 05, 08, 10, 12–14, 19–21.
Open Source references in objective or graph review to see the retained
parts that received each registered source ID. A missing reference from
an earlier part keeps the result partial. IDs may span parts. A match
checks the identifier only and cannot establish support for a claim.
No source text is fetched. Erased history gets no new reference list.

## 2026-12-28 · PR #90 · Keep an answer with source references

In Progress · AAI-04, 06–09 · Phases 05, 08, 10, 12–15 and 20.
All five clients offer a separate private Studio document for a released
answer with registered source IDs. The server rebuilds the answer, part
references and missing-ID warning before accepting confirmation. The
plain copy keeps its original identity and can be saved independently.
No source excerpts or prompts are appended.

## 2026-12-28 · PR #90 · Reopen private copy receipts

In Progress · AAI-04, 06–09 · Phases 05, 08, 10–15, 20–21.
Reviewing a released objective, sandbox step or linked recovery report
now checks private Studio copies again. Exact matches show as saved,
edits show a library notice and deletion permits a new confirmation.
A failed lookup cannot confirm a save. Graph review keeps missing IDs
visible even when the source list is collapsed.

## 2026-12-28 · PR #90 · Restore earlier Studio documents

In Progress · AAI-06, 08–09 · Phases 05, 12, 15, 20–21.
Open version history to restore an earlier private artifact as a new
revision. Review its project, title and content before confirming. The
editor draft and earlier revisions stay intact. The action is unavailable
for the current contents and at the 100-version limit. A changed or
recreated document requires a fresh review. No sharing or delivery runs.

## 2026-12-28 · PR #90 · Multilingual private PDFs

In Progress · AAI-06, 08–09 · Phases 05, 12, 15, 20–21.
Studio uses the local Pango and Cairo font stack when a report needs
glyphs beyond the built-in PDF fonts. Tamil and other supported scripts
remain selectable text. No fonts or document data are sent to a service.
Choose DOCX when the installed fonts cannot display the full text.

## 2026-12-28 · PR #90 · Consistent command review across transports

In Progress · AAI-01–09 · Phases 04, 06, 08, 10–21.
The Go gateway, Next.js request reader and Core reject duplicate fields,
including escaped keys in nested records, before dispatch. The gRPC
bridge accepts read-only tool review for a specific workspace, objective
and plan version (1–16) under the existing authorization checks.

## 2026-12-28 · PR #90 · Unambiguous plans and receipts

In Progress · AAI-02–09 · Phases 06, 08, 10–14, 16–17, 20–21.
Local and Gemini planners discard ambiguous assignments. A repeated
delegation field cannot request an extra specialist. Approval requests,
workflows and direct tools check JSON key limits before dispatch. The
worker treats malformed acknowledgements as an unknown outcome.

## 2026-12-28 · PR #90 · Conditional knowledge searches

In Progress · AAI-04, 06–09 · Phases 08, 11–15, 20–21.
In the workflow builder, add a fallback query for a search that finds no
matches. Python web offers an editable plan. Tauri, SwiftUI and Compose
can prepare a private template draft. Review both queries before saving
or running. A skipped or inaccessible search cannot trigger a fallback.
Excerpts use the existing 240-character limit for all supported scripts.

## 2026-12-28 · PR #90 · Workflow evidence at local admission

In Progress · AAI-04, 06–09 · Phases 08, 12–14, 17, 21.
Manual and scheduled objectives recheck knowledge behind both the selected
input and its run conditions while queuing the local job. A changed or
expired source blocks new dependent work. Unrelated branches and retained
historical results stay available.

## 2026-12-28 · PR #90 · Continue from a completed workflow step

In Progress · AAI-06–09 · Phases 08, 12–15, 17, 20–21.
Review a completed step and enter an objective to copy the result into a
local team run. Use the workflow details on web, Read results in Tauri,
or Read results under workflow templates on mobile. Skipped steps are
excluded. The combined prompt is limited to 2,000 bytes. If confirmation
is interrupted, check local activity before starting another request.

## 2026-12-28 · PR #90 · Select workflow citations for local agents

In Progress · AAI-04, AAI-06–09 · Phases 08, 11–15, 17, 20–21.
All five clients can pass one or two complete hits from a multi-hit
knowledge search into a new local team run. The prompt records the original
ranks and hit count. Users can still choose the whole step. Core and SQL
enforce the 2,000-byte limit and recheck every dependency, including sources
omitted from the copy. The new selection requires migration 20261216020100.

## 2026-12-28 · PR #90 · Local assignment identity

In Progress · AAI-02–05, AAI-07–09 · Phases 08, 10, 13–14, 17, 20.
Local semantic proposals cannot reuse the planner reservation or refer to
a later task. Combining identical independent work keeps both objective
anchors. Repeating the same assignment under the same role no longer
spends the last specialist slot. Direct prompts also check measurement
identity before reservation.

## 2026-12-28 · PR #90 · Local run accounting and parallel execution

In Progress · AAI-04, AAI-07–09 · Phases 08, 13–14, 17, 19–21.
Local history, reads and activity accept the existing registered-model
accounting projection. All clients distinguish shared token limits from
the current run's settled output. Uncertain work retains its reservation.
The coordinator orders database calls for one lease to avoid a route
check deadlocking with a sibling reservation during parallel execution.

## 2026-12-28 · PR #90 · Interrupted local answer recovery

In Progress · AAI-04/05/07/09 · Phases 08, 10, 13–14, 17, 19–21.
A replacement worker can finish a registered answer when the previous
lease reserved the exact prompt and stopped before dispatch. Recovery
keeps finished specialists and the original charge. It excludes tool grants,
unconfirmed dispatches and changed prompts. Graph-authorized work continues
to use its separate existing recovery rules. Requires 20261216020200.

## 2026-12-28 · PR #90 · Interrupted local planning and specialist work

In Progress · AAI-02–05, AAI-07/09 · Phases 08, 10, 13–14, 17, 19–21.
A replacement worker can reclaim an undispatched registered planner
or coordinator-owned specialist prompt. Finished siblings stay finished.
Work that reached dispatch cannot use this path. External specialist
assignments keep their separate claim and receipt protocol. Requires
20261216020300 after the answer recovery migration.

## 2026-12-28 · PR #90 · Atomic local results and usage

In Progress · AAI-02–05/07–09 · Phases 08, 10, 13–14, 17, 19–21.
Registered coordinator calls now settle token usage and save their exact
checkpoint together. A lost acknowledgement triggers a fenced read and
at most one repeat of the same database write. No inference is retried.
Replacement workers reproduce the evidence and conflict instructions
of registered plans with saved grants. All five clients distinguish
confirmed output from unresolved reservations for the selected run.
Apply 20261216020400 before starting the new worker in a local environment.
Distributed specialist ownership and the free-only policy are unchanged.

## 2026-12-28 · PR #90 · Interrupted model starts

In Progress · AAI-02–05/07/09 · Phases 08, 10, 13–14, 17, 19–21.
A new registered coordinator run records each start together with the
token reservation needed to recover it. A parallel task can finish
while a sibling is still preparing its input. Only the checkpoint writes
are serialized. Existing grants, externally owned tasks, graph operations
and replacement leases keep their own recovery rules. Requires local
migration 20261216020500 after 20261216020400.

## 2026-12-28 · PR #90 · Direct answers after planning

In Progress · AAI-02–05/07/09 · Phases 08, 10, 13, 17, 19.
A planner that chooses no specialists still has measurable token usage.
Migration 20261216020600 allows its empty task list to settle without
inventing a specialist grant. Plans with assignments must provide enough
grants. Use the three local migrations 20261216020400 through 20261216020600
in order before starting the updated coordinator.

## 2026-12-28 · PR #90 · Private structured document imports

In Progress · AAI-06/08/09 · Phases 11–12, 15, 19–21.
Knowledge editors on Next.js, Python web, Tauri, Android and SwiftUI
support reviewing UTF-8 text, Markdown, CSV and JSON before ingestion.
New uploads default to private even after a shared draft. Office extraction
continues through Core. Embedded picture recognition requires a separate
choice for each import. The structured text renderer stops at the 32 KiB
normalized limit while preserving existing revision bytes.
Native editors retain the request identity for explicit retries while the
editor remains open. Leaving the view can discard that local retry state.
Check ingestion jobs before resubmitting a document after reopening.

## 2026-12-28 · PR #90 · Repeatable local document indexing

In Progress · AAI-06/08/09 · Phases 12, 20–21.
Migration 20261216020700 permits a new index job after a terminal
document job and retains earlier receipts. Active jobs and reconciliation
holds still block competing rebuilds. Other job kinds retain their original
lifetime uniqueness. The request ID distinguishes an upload from a rebuild.

In Next.js semantic mode, open a live document you own in source review
to request local indexing. Check ingestion jobs before starting a new
request after an interruption. Next.js and native editors can retry an
unconfirmed rebuild while the view remains open. The Python compatibility
view shows the request and job IDs. No hosted change was applied.

## 2026-12-28 · PR #90 · Duplicate review and single-index invalidation

In Progress · AAI-06/08/09 · Phases 11–12, 15, 19–21 · Batch 02 item 18.
In semantic knowledge mode the five clients can review exact duplicate
documents and memories plus cosine matches between complete indexes made
with the same embedding version. Review compares up to 100 live documents
and 100 memories owned by the caller. It changes no source or visibility.

An author can explicitly clear one reviewed vector index while keeping
the document and keyword search. Confirmation binds the workspace, actor,
revision and publication. A prior acknowledgement cannot invalidate a
later rebuild. Missing or conflicting receipts require a fresh review.
Requires forward migration 20261216020800. Broad invalidation is disabled.

## 2026-12-28 · PR #90 · Objective citations after reindexing

In Progress · AAI-02–09 · Phases 08, 10–14, 17, 19–21.
Objective readiness, grouped retrieval and the citation ledger check the
latest completed publication and the ordered vector bytes. A pending
rebuild keeps the last valid publication available for existing citations.
Invalidation or replacement requires a new semantic citation. Earlier
receipts remain historical records. Hybrid results with no semantic hit
must independently pass keyword matching. Requires 20261216020900.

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
