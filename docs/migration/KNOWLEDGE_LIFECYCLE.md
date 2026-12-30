# Exact retained knowledge lifecycle

Date: 2026-12-15. Source implementation; migration application and runtime
acceptance remain separately pending.

## Scope and source identity

Prepared `20261215002400_knowledge_lifecycle.sql` extends the existing private
documents, chunks and memories. It introduces no second ingestion queue, search
store, authorization service or execution grant. Each original has an immutable
source identity/digest and a monotonic lifecycle revision. Chunk text, ordinal and
Unicode offsets cannot change during vector reindexing. Full ordered source
integrity is independently checked in Python and PostgreSQL; changing embedding
vectors does not change or recreate original text.

The authenticated `POST /v1/knowledge-lifecycle` exposes list, exact read, exact
citation, retention change and forget commands. The original author alone can
change retention or erase a source. Current workspace membership and original
private/workspace visibility remain authoritative. This control path remains
available when ingestion, inference or new execution entitlements are disabled.

Lists return at most50 sources with a strict creation-time/kind/UUID cursor.
Expired sources expose metadata only to their owner until cleanup. Exact citation
lookup addresses document/revision/ordinal directly and is not limited to the
newest100 metadata rows. At most20 document references and2 memories are resolved
per context request. Citation evidence binds the full retained excerpt, its
SHA-256, source revision, original author, visibility, expiry and Unicode
codepoint range; no display snippet or model-generated text substitutes for it.

## Explicit lifecycle decisions

Each retention or forget mutation binds actor, workspace, command UUID, source
kind/UUID/digest, expected lifecycle revision and explicit consent. A retention
change supplies the exact timezone-aware expiry, within ninety days of original
creation. It cannot revive an expired source. The PostgreSQL command is atomic,
and an identical retry returns the original content-free audit receipt. Reusing
that UUID for different content is rejected. A replayed historical receipt is
shown separately from current source state, which may have advanced or been
deleted. No client displays optimistic acceptance.

Forget removes the original and its existing chunk/vector/filing data through
the established relationships. Queued ingestion is cancelled; a running ingest
retains its lease and resource history until normal worker acknowledgement.
Publication rechecks exact source integrity and refuses erased or stale data.
Deletion neither erases an unresolved execution receipt nor makes a worker
release or usage settlement claim.

Separately approved historical prompt/provider/model-output copies retain their
independent lifecycle. The API and all retained applications explicitly report
`historical_copies_retained=true`; original deletion never claims otherwise or
reconstructs erased content.

## Graph and workflow evidence

Knowledge workflows always use the existing durable progress path. Before a
knowledge result is checkpointed, read after interruption or released to another
graph node, SQL rechecks each document revision, ordinal, offset, current access
and exact excerpt against the retained original. Source locks protect that
decision against concurrent deletion. Expired/deleted/changed knowledge evidence
blocks new dependent execution; independent eligible graph branches remain under
the existing controller. These checks do not authorize model prompts or hosted
context transfer.

Fresh embedding ingestion rechecks current membership and execution policy.
Worker and database publication checks independently bind the reconstructed
source digest. Existing local/Gemini context confirmation now resolves exact
references outside the historical newest100 window; hosted private-only scope,
exact prompt consent and token accounting remain unchanged.

## Retention operation and infrastructure

The existing private maintenance application has a fixed opt-in
`POST /internal/knowledge/retention` operation. Its service-only PostgreSQL RPC
processes at most100 expired originals, with at most512 chunks per document.
Contended sources are left for a later bounded batch. Expiry is rechecked under
locks and physical body/vector removal retains content-free audit metadata,
job identities and outstanding holds. Reports contain aggregate counts and a
more-pending flag, with no tenant identifiers or content.

`compose.knowledge-retention.yaml` extends the existing maintenance profile with
separate read-only service-role and operator credential files. The operation is
off by default. The launcher accepts file-backed maintenance secrets and does
not forward the knowledge-retention credential to Next or Python compatibility.
The dedicated optional systemd timer calls the fixed loopback endpoint through
`infra/maintenance/knowledge-retention.py`. It reads only its independent operator
credential, has bounded request/response/process resources and emits aggregate
counts. No service, timer or cleanup was activated.

## Retained application integration

Next uses a same-origin authenticated BFF, request-size limits, an explicit
reviewed-actor header and strict server report/citation verification. Python
compatibility uses its existing session, workspace and CSRF-protected forms.
Tauri uses the existing Rust-owned fixed-origin session bridge; remote webviews
gain no native command. SwiftUI and Compose use the same backend DTOs with current
session/workspace fencing and explicit confirmation. Native citation checks
retain exact source and UTF-8 digest identity. Source lifecycle access remains
reachable without enabling new ingestion.

The retained controls distinguish live/expired originals, current revision,
ownership, immutable historical receipts and unconfirmed mutations. Unknown
outcomes retain the exact command identity for reconciliation; no automatic
different-command retry is generated.

## Source inventory

- `supabase/migrations/20261215002400_knowledge_lifecycle.sql`
- `apps/core-api/knowledge_lifecycle.py` and `knowledge_lifecycle_contracts.py`
- Existing knowledge context/worker, local/Gemini context and workflow runtime
- Existing private maintenance, core installer, fixed Go/gRPC/native bridges and
  core/compatibility/maintenance image source closures
- `web_knowledge_lifecycle.py` and the existing Python web installer
- Next lifecycle DTO/BFF/panel and existing Knowledge navigation
- Tauri, SwiftUI and Compose focused lifecycle controls and native API maps
- `compose.knowledge-retention.yaml`, timer client and systemd definitions
- `scripts/runtime_profiles.py` and maintenance credential examples

The preceding infrastructure frontend unit is confirmed at remote
`a10aea99d043c19d099cee8f45c79c2a507f9923`, source tree
`1cc0ecb3e6e3b0ead0577398f726ed7601a99506`, equivalent to preserved local checkpoint
`856b6014f7723d422211451bcb6138e98b14ab41`. Migration024 follows023 and preserves
all earlier SQL, both66000 originals and reserved staging identity15000100.
Use the existing history-aware staging procedure for a separately authorized
future migration operation.

Source implemented: this bounded lifecycle integration. Source incomplete:
semantic artifact attestation025 and the remaining broad phase/AAI/stack
requirements under reconciliation. External dependencies, runtime acceptance,
activation and production deployment retain separate statuses. No tests, builds,
lint, formatting/type checks, browser/database validation, migration replay,
manual CI, hosted database change or production operation was performed.
