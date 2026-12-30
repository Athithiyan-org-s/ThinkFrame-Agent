# System Design

Status: Binding target under [ADR-008](adr/ADR-008-mandatory-polyglot-stack.md); implementation in progress.

[ADR-009](adr/ADR-009-autonomous-adaptive-intelligence.md) records the owner-directed autonomous adaptive execution requirement. Eligible objectives use the [core intelligence engine](AUTONOMOUS_INTELLIGENCE.md): one execution agent when sufficient, dynamic specialist delegation when justified, versioned plans and bounded replanning, with a shared authoritative PostgreSQL run ledger and existing gateway/approval controls. Track implementation in the [AAI follow-up register](../AUTONOMOUS_INTELLIGENCE_FOLLOW_UPS.md). No runtime completion is implied.

Clients (Next.js web, Tauri desktop, SwiftUI Apple, Jetpack Compose Android) use HTTPS via the browser BFF when needed. Go ingress handles authentication/routing and rate limits; internal gRPC connects to the private Python FastAPI core. Python owns domain authorization, Gemini BYOK provider policy, custom agents, LangGraph orchestration and durable workers. Rust isolates tool execution. Python/Go workers coordinate via Redis; PostgreSQL remains authoritative. Supabase Auth/RLS/Storage/Realtime and pgvector are retained. Isolated Python/PyTorch/Transformers training and C++/llama.cpp/CUDA inference are explicit local routes. Docker/Terraform/GitHub Actions govern infrastructure.

Keep legacy TypeScript paths until parity and rollback tests pass. Go and Rust are mandatory at their roadmap phases, not optional alternatives.

Modules: workspaces, providers/models, chat, compare, agents, tools/approvals, usage, later knowledge/workflows/integrations.

Auth and workspace membership validated server-side; files/model outputs/tools are untrusted; secrets stay server-only. Realtime is not source of truth.

Chat flow: auth → validation → workspace auth → model/capability → budget reservation → persist → stream → persist usage/result → settle. Durable agent: validated policy/run → dispatch → worker reauthorize → model/tool policy → approval → idempotent action → trace → limits/cancel → settle.

Supabase Postgres authoritative; RLS required; direct client only safe RLS data, sensitive operations server-side. Edge Functions short glue only.

Reliability: idempotency/outbox, leases, recovery, bounded retry, atomic budgets, concurrency limits, cancellation and redacted correlation logs.

MVP: foundation, Supabase/auth/RLS, providers/catalog, chat, compare, bounded agents/tools/approvals, usage and tests.

## Local frontend source alignment · 2026-12-15

The approved Next.js frontend and authoritative Python Core also define the
local Terraform default. Python web is an explicit retained compatibility option,
independently imaged and separately identified in outputs. Existing resource
identities, fixed origins and public-only browser configuration are retained.
See [LOCAL_FRONTEND_CONSOLIDATION.md](../migration/LOCAL_FRONTEND_CONSOLIDATION.md).
No infrastructure activation or runtime acceptance is implied.


## Native audit activity continuation · 2026-12-15

Tauri, SwiftUI and Compose now consume the existing authenticated workspace and
organization audit reads with current owner/admin scope, precise timestamp/UUID
pagination, bounded filters and explicit private page export. Scope is checked
again before display/export; stale-session and foreground changes discard
responses. The page is content-free event metadata and is not a complete audit
archive or a new execution receipt. Details and source paths:
[NATIVE_AUDIT_ACTIVITY.md](../migration/NATIVE_AUDIT_ACTIVITY.md).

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
[BACKUP_RECOVERY_SOURCE.md](../migration/BACKUP_RECOVERY_SOURCE.md).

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
[SEMANTIC_PROCESS_LIFECYCLE.md](../migration/SEMANTIC_PROCESS_LIFECYCLE.md).

No migration or model artifact is added. Runtime acceptance, actual approved
artifacts, external activation and deployment remain pending. Streamed PCM026
and controller outcome/recovery027 are independent unfinished source increments.
Broad completion is not asserted. No prohibited validation, manual CI or runtime
activation occurred.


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
Source contracts and concrete limits: [STREAMING_PCM_CAPTIONS.md](../migration/STREAMING_PCM_CAPTIONS.md). This unit does not enable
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

Contract, affected files and remaining erased-proof limits: [GRAPH_OUTCOME_RECOVERY.md](../migration/GRAPH_OUTCOME_RECOVERY.md).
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

Source paths, limits and receipt distinctions: [TAURI_PROJECT_BOARDS.md](../migration/TAURI_PROJECT_BOARDS.md).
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
introduced. [Source contract and files](../migration/TAURI_DATA_STUDIO.md).

This source increment adds no migration or model artifact. Actual model
availability, runtime acceptance, native build/distribution, activation and
production deployment remain pending. Task dependency028, synthesis successor029,
governance audit030 and remaining source reconciliation continue independently.
No prohibited validation, CI activity, model request or operational action ran.
