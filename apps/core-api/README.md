# Python core API

The first incremental backend migration. Python 3.13 and FastAPI, with
Supabase Auth and row-level security remaining authoritative.

## Local development

From this directory, create and activate a Python 3.13 virtual environment:

```sh
python -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python -m pip check
python -m pytest -q
```

Set SUPABASE_URL to the development Supabase origin and SUPABASE_PUBLIC_KEY
to its publishable (or legacy anon) key using your local secret configuration.
Never use a service-role key. Start the private service:

```sh
python -m uvicorn main:app --host 127.0.0.1 --port 8000
```

For local testing, set PYTHON_CORE_URL to http://127.0.0.1:8000 in the
Next.js server environment and restart it. The profile page will use the
Python profile read through the existing BFF. Leave the setting empty to
continue using the TypeScript implementation.

- GET /health: process liveness.
- GET /ready: checks public-key Data API availability.
- GET /v1/profile: validates the user token and reads only that user's
  profile, returning the existing profile response contract.

There are no public provider or agent execution endpoints yet. No hosted
database modifications are required. See the
[architecture migration plan](../../docs/architecture/PYTHON_FIRST_MIGRATION.md).

## Workspace read migration

GET /v1/workspaces returns the same active membership list as the existing
web API. PYTHON_CORE_URL enables both profile and workspace reads; writes,
invitations, avatar operations and session callbacks remain in TypeScript.
The service uses the verified caller's JWT and RLS, validates the embedded
workspace relation, strips upstream user IDs and rejects partial lists
rather than silently truncating above 1,000 memberships.

The database CI workflow runs integration_check.py against disposable
Supabase with two synthetic accounts. This script must never run against
hosted data; it checks the GitHub-hosted runner and loopback API origin.

## Opt-in mutations

PATCH /v1/profile and POST /v1/workspaces use the authenticated caller's
token and existing RLS / organization provisioning RPC. The latter creates
an organization, workspace and owner membership atomically through the
existing database function. The core never receives a privileged key.

Set PYTHON_CORE_WRITES_ENABLED=true on both the web server and the private
Python service to enable this candidate after acceptance. Otherwise the
web continues using TypeScript for mutations. The Python endpoints reject
writes when disabled. Enabled writes never retry or fall back to another
backend after a failure, because an upstream commit may already have occurred.

Only display name and preferences may be updated. Body size is capped at
64 KiB in Python; invalid JSON and non-finite numbers fail closed. Workspace
settings, invitation and avatar mutations remain on their legacy paths.

## Contract and container verification

Use Python 3.13 and the committed requirements. On Windows, activate the
virtual environment with `.venv\Scripts\Activate.ps1`. Regenerate the private
service description with `python export_openapi.py` after an intentional API
change, then run the repository Prettier on openapi.json. Pytest compares the committed JSON with the application schema.
The public Next.js response envelopes and the browser's cookie session remain
owned by the web routes. The version endpoint is `GET /api/v1/version`.
Each completed private HTTP response carries a server-generated X-Request-ID.
The structured completion log contains the matched route template, status and
request ID. The container disables raw access logs.

Build from this directory with `docker build -t ai-agent-core .`. For a
liveness check run `docker run --rm -p 127.0.0.1:8000:8000 ai-agent-core`
and request /health. Supply a reachable development Supabase origin and public
key for readiness and authenticated operations. Container loopback refers to
the container itself.

## Direct Groq catalog migration

Enable AI_DIRECT_DISCOVERY_ENABLED and PYTHON_GROQ_DISCOVERY_ENABLED in both
services, configure their matching operator refresh secret, and keep the Groq
key in the private core. The existing internal web route still authenticates
the operator and requires an explicit provider selection. It sends only the
operator credential to the validated private core origin. Python lists
metadata from Groq's fixed HTTPS models endpoint, bounds elapsed time and
response size, rejects redirects and excludes duplicate model IDs. Account
metadata grants no inference, payment or free eligibility. Disable the Python
switch to return to the existing adapter and configure its server-side key
before routing traffic back. Offline tests use synthetic credentials and
mock transport. Live account acceptance remains open.

## Additional discovery candidates

The OpenRouter and Gemini adapters use the same private operator boundary as
Groq. Set `PYTHON_OPENROUTER_DISCOVERY_ENABLED=true` or
`PYTHON_GEMINI_DISCOVERY_ENABLED=true` on both the web and core services only
after acceptance. The core requires the matching `AI_CATALOG_REFRESH_SECRET`;
Gemini also requires `AI_DIRECT_DISCOVERY_ENABLED=true` and its server-owned
`GOOGLE_GENERATIVE_AI_API_KEY` in the core. OpenRouter retains the existing
public metadata-only behavior, without provider or user credentials.

The web continues to enforce authenticated active workspace membership for
public model listing and operator authentication for direct discovery and
registry refresh. The registry's PostgreSQL RPC boundary is unchanged. The
OpenRouter cache is separated by selected backend; errors never cause
automatic fallback. Keep the Python core private. To roll back, disable the
affected switch on the web and core, restore the legacy server-only
credential if needed, and restart both processes. No inference is enabled.

Shared synthetic fixtures are in
`packages/contracts/fixtures/provider-catalog.json`. These are not evidence
of live free-tier access. See the
[checkpoint audit](../../docs/migration/CHECKPOINT02_PROVIDER_AUDIT.md) for
the historical candidate and subsequent verification gates.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](../../docs/migration/CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.

## Strict-free quota lifecycle candidate

Checkpoint 03 passed all four exact-head hosted workflows at `4a3b286f`.
Checkpoint 04 extends the existing PostgreSQL reservation lifecycle and
adds a fail-closed Python policy boundary. See the
[checkpoint 04 report](../../docs/migration/CHECKPOINT04_EXECUTION_POLICY.md) for implementation and verification status.
No live inference is authorized; durable recovery scheduling and verified
credential provenance remain separate acceptance gates.

## Dashboard summary candidate

Set `PYTHON_DASHBOARD_READS_ENABLED=true` on both services only after
exact-head acceptance. The private GET /v1/dashboard/summary takes an
optional workspace_id. The caller's token and existing RLS protect the
selected workspace, counts and recent audit activity. Non-administrators
receive null for restricted counts and events. The Next.js server component
retains session and active-workspace selection. An enabled bridge failure
is shown as unavailable; it never triggers a legacy dashboard query.
Disable the web switch first, then the core switch, to roll back.

## Shared Python account service

`account_data.py` owns the avatar lifecycle for the Python web and the
retained Next.js client. On the retained client, set
`PYTHON_AVATAR_MUTATIONS_ENABLED=true` and
`PYTHON_CORE_WRITES_ENABLED=true` in both servers, with
`PYTHON_CORE_URL` configured on the Next.js server. POST and DELETE
`/internal/profile/avatar` are private compatibility endpoints; POST
accepts bounded raw image bytes. The caller is authenticated with the
existing bearer-token boundary. No privileged key is used. The original
multipart browser API and signed URL read remain available; rollback is
selected before operations, never after uncertain writes.

The Python web directly uses the same account service. Reservation,
immutable generated object paths, conditional profile updates and
ledger-authorized cleanup preserve the existing lifecycle. A failed or
uncertain profile transition does not delete either candidate.

Under ADR-010, this migration is implementation-only. No tests or
manual validation checks were run for this change.

## Shared invitation service

`invitation_service.py` moves token issuance, hashing, expiry, rotation,
listing, revocation, acceptance and decline to Python. The loopback
Python web continues to issue manual links without sending email.
The retained Next.js UI can use the private POST
`/internal/invitations` compatibility endpoint by enabling
`PYTHON_INVITATIONS_ENABLED=true` and `PYTHON_CORE_WRITES_ENABLED=true`
on both servers. Keep the existing `PYTHON_CORE_URL` configuration.

The private core owns delivery configuration. Required mode uses
`PYTHON_INVITATION_EMAIL_MODE=required`,
`PYTHON_INVITATION_APP_URL` (trusted HTTPS origin), `RESEND_API_KEY` and
`INVITATION_FROM_EMAIL`. Missing required configuration fails before
issuing or rotating an invitation. The provider URL is fixed; credentials
stay server-side, and failed delivery attempts revoke the issued revision.

For local manual links only, configure `PYTHON_INVITATION_EMAIL_MODE=preview`
with a loopback HTTP app origin and loopback Supabase. No email is sent
in preview mode. The retained client refuses to expose preview links
in production. Keep the private core inaccessible to public clients.
Do not switch backends or resend automatically after a transport failure.

Existing RLS, token RPCs and browser session integration are unchanged.
The legacy routes remain available when the switch is disabled.
Implementation-only migration under ADR-010; no test, live email,
hosted database operation or manual validation was performed.

## Private Python maintenance process

Under ADR-010, avatar lifecycle cleanup, expired AI execution recovery,
and bounded durable-job reaping are implemented in
`maintenance_api.py` and use the existing service-only SQL RPCs.
`api_contracts.py` owns Python request IDs, response envelopes and bounded
report models. Do not place a service-role key in the user-facing core.

Run the maintenance process separately in its own environment:

```sh
python -m uvicorn maintenance_api:app --host 127.0.0.1 --port 8020 --no-access-log --no-proxy-headers
```

Supply the existing project's server-side legacy service-role JWT only
to this privileged process as `PYTHON_MAINTENANCE_SERVICE_ROLE_KEY`;
use `PYTHON_MAINTENANCE_SUPABASE_URL` for its trusted HTTPS or loopback
Supabase origin. Never use a public key, browser token, or another
project's credentials. Keep this listener private; for containers use
`Dockerfile.maintenance` on an isolated internal network without a
public port mapping. No new database grants are required.

Existing scheduler URLs can remain unchanged. Set
`PYTHON_MAINTENANCE_URL` on the retained Next.js server and set
`PYTHON_AVATAR_CLEANUP_ENABLED=true` and/or
`PYTHON_AI_RECOVERY_ENABLED=true` on both the web and maintenance
processes, with their original matching operator secrets. AI recovery
also requires `AI_GATEWAY_RECOVERY_ENABLED=true` on both processes.
The BFF authenticates before forwarding; the maintenance process
independently authenticates again. Switches off retain legacy paths.
Never automatically fall back or replay an uncertain mutation.

The optional private `POST /internal/durable/reap` route requires
`PYTHON_DURABLE_REAPER_ENABLED=true`, `WORKER_ENABLED=true`, and a
matching `WORKER_SECRET` bearer credential. It only calls the existing
bounded reaper RPC; SQL remains authoritative for cancellation, lease
expiry and ambiguous external effects. No provider request, job
dispatch, background scheduler or automatic production startup is
enabled. Operators may configure their existing scheduler to invoke
one batch at a time when authorized.

All operations accept no caller-supplied parameters. Cleanup uses the
existing SQL lifecycle claim (maximum 20 paths) and Storage API; the
database acknowledges deletion only after confirming absence.
Recovery and reaping are bounded to 100 rows per call. Reports contain
counts only. Uncertain outcomes remain recoverable through the
existing database lifecycle. These implementation changes have not
been verified; no maintenance job was invoked and no tests or manual
CI checks were performed.

## Active workspace selection

`resolve_active_workspace` in `workspaces.py` owns active-membership
resolution for the retained client. Enable
`PYTHON_ACTIVE_WORKSPACE_ENABLED=true` and
`PYTHON_WORKSPACE_READS_ENABLED=true` on both the core and retained web,
with the existing private `PYTHON_CORE_URL`. Both the active-workspace
API and server-side workspace helper delegate to
`POST /internal/workspaces/active` when enabled. The requested workspace
is a hint for reads; the core confirms the current caller's active
membership or selects the earliest active membership. Explicit switches
require membership and never fall back to a different workspace.
Database failures are reported as unavailable, not a valid selection.

The retained Next.js client still owns its secure HTTP-only cookie and
server-component redirect behavior. The standalone Python web already
performs caller-scoped membership selection; its existing session
selection behavior remains intact. No database grants or schema changes
are required. Existing fallback routes remain when the flag is off.
No manual checks or tests were run under ADR-010.

## Legacy catalog maintenance consolidation

The old metadata-only catalog refresh and direct publication jobs can
now delegate to the private Python maintenance process. The new
`catalog_publication.py` obtains bounded metadata from fixed existing
Python core discovery paths, applies the existing Python Model Hub
snapshot validator, then uses the original service-only atomic
publication RPC. No provider key is passed to the maintenance service,
and it cannot accept arbitrary catalog payloads, provider endpoints or
execute inference.

This preserves disabled legacy capabilities without making them part
of the active Gemini-only BYOK product. All new switches default off.
The Python publication endpoints refuse operation in BYOK mode. Only
an authorized legacy deployment may opt in by setting
`PYTHON_CATALOG_MAINTENANCE_ENABLED=true` and the original
`AI_PERSISTENT_CATALOG_ENABLED=true` on the retained web and
maintenance processes, the matching catalog operator secret, and
`PYTHON_CATALOG_CORE_URL` on maintenance. The private core still
requires the existing per-provider discovery switches; direct
publication also requires the existing direct-discovery flag. Do not
enable these legacy switches for the Gemini BYOK application.

The scheduler-facing TypeScript URLs and result contracts are retained.
Cooldown and uncertain publication outcomes do not trigger a second
publisher. No live catalog refresh or provider request was made during
implementation, and no tests or validation checks were run.

## Python chat and comparison command routing

The retained browser command API can delegate to the private
`POST /internal/offline/command` with
`PYTHON_OFFLINE_COMMANDS_ENABLED=true` on both web and core. The
Python discriminated command models own thread listing/creation,
run listing/submission/read and cancellation. They reuse the existing
caller-authenticated resource handlers and RPCs. Python enforces
workspace and resource identity, thread-history scope, bounded results
and durable stream budgets. The original resource routes remain
available. The retained client keeps its response envelope, session
integration, same-origin protection and defensive client schemas.
Flag-off rollback is chosen before a request, never after an uncertain
mutation. This remains disposable-only synthetic execution; no live
Gemini or other provider invocation is enabled.

Implementation only under ADR-010; no manual tests, validation builds,
CI inspection or live database/provider operations were performed.

## Local semantic knowledge in retained clients

The existing Python semantic knowledge service can now be used by the
retained React knowledge screen as well as the Python web UI. The
server-only `knowledgeMode` helper distinguishes disposable fixtures
from explicitly enabled semantic knowledge. The retained adapter only
accepts the semantic mode when `PYTHON_SEMANTIC_KNOWLEDGE_ENABLED=true`,
offline fixture execution is not enabled, and the app, Supabase and core
origins are explicit loopback HTTP origins with ports. Configure the
same semantic feature flag on the Python core, provision the approved
local model revision, start its private embedding service and its
separately credentialed durable worker. These services are not started
automatically by the browser. No service-role credential is needed by
the React app.

The existing `/v1/knowledge` endpoint remains the owner of document
ingestion, search, memory, visibility and retention operations. The
browser retains local file selection, session transport and response
contracts. Semantic requests require the configured same origin.
The model revision and execution mode are selected on the Python side,
never by user request. Other AI modules retain their existing guards;
no Gemini live invocation or hosted provider is enabled by this change.
Flag-off behavior remains unchanged.

Implementation only under ADR-010. No model files downloaded, worker
started, database operation invoked or manual checks/tests run.

## Local startup

From the repository root, activate the Python environment containing
`apps/core-api/requirements-web.txt`, install the pinned frontend dependencies
with `pnpm install --frozen-lockfile`, and start local Supabase. Export its API
URL and anon/publishable key in the parent shell as `SUPABASE_URL` and
`SUPABASE_PUBLIC_KEY`. The launcher also accepts their existing
`NEXT_PUBLIC_SUPABASE_*` aliases.

```bash
pnpm dev
```

Open the **Official ThinkFrame Next.js frontend** address printed by the
launcher (port 3000). The sidebar dashboard and all browser pages are in
`apps/web`. FastAPI listens on loopback port 8000 for the Next.js server.
Port 8010 can already be occupied. Only explicitly selected backend services
or workers are started alongside this pair.

`pnpm dev` enables local workspace writes and manual invitations. To also
manage a Gemini connection, supply the existing dedicated
`AI_GEMINI_BYOK_DSN` and `AI_GEMINI_MODEL_ID` to the parent shell and run:

```bash
python scripts/start_thinkframe.py --client next --enable-workspace-writes --enable-invitations --gemini-connection
```

The BYOK writer DSN reaches only the private core. Credential management and
inference have separate gates. Keep local dotenv files out of `apps/web`.
Use `--semantic`, `--local-model`, `--local-durable`, `--workflows`,
`--workflow-schedules`, `--approvals` and `--maintenance` only with their
existing prerequisites. Private media requires the workflow profile and the
explicit `THINKFRAME_MEDIA_STORAGE_ENABLED=true` setting.

For the temporary Python UI, select `--client python` or `pnpm dev:python`.
It uses its own sessions and port 8010. Local Compose also starts Next.js by default. To select the Python client
use `docker compose -f compose.yaml -f compose.python-compat.yaml up web`. Existing hosted TLS and
landing-only profiles retain their separate compatibility entry points.
`pnpm dev:legacy` selects the historical backend rollback before startup.

## Retained-client data-access consolidation

When the existing active-workspace and workspace-read flags are enabled,
the AI module page obtains its membership and role from the private
Python module-membership endpoint. The original UUID-ordered fallback
is retained for this view. The dashboard uses the Python selection and
profile API in migrated mode. The Model Hub's Python path relies on
its own existing caller-bound membership authorization rather than
duplicating that query in Next.js. Browser authentication and rendering
remain in the retained client. Explicit flag-off rollback remains
available; no failed call switches backends.

Synthetic agent submission and cancellation now enforce the returned
resource and version binding in Python. These changes do not enable
live agent execution or relax the free-only policy. Implementation only;
no tests, validation builds or manual CI checks were executed.

## Governed worker health and local knowledge context

The private Gemini dispatch adapter reads the existing durable account
health RPC, uses that snapshot for the route decision, and records
bounded health observations with the existing revision/CAS protocol.
A supplied trusted snapshot cannot override current durable health.
Rate limits, credential failures, cost review and transient failures
remain separate. An unknown health write is not grounds to replay a
provider request. Actual private dispatch results are labelled
non-simulated, while the rehearsal path remains simulated. This does
not change the strict free-only accounting decision: Gemini answer
text is still withheld while monetary cost is unknown.

The explicitly enabled local model and semantic knowledge service may
be combined through `POST /v1/local/context-chat`. It accepts the
existing local-chat fields and explicit `use_documents` / `use_memories`
choices. The Python core uses the caller's JWT for all retrievals,
limits document hits and saved preferences, reserves a bounded context
budget, and returns document revision/ordinal references and memory IDs
alongside the existing local result. It rechecks membership, identity
and source visibility before returning; no private content is sent to a
hosted provider, no tool authorization is inferred from retrieved text,
and no automatic retry occurs. The original local-chat response shape
remains unchanged. This is a synchronous local-model integration;
durable hosted conversation/agent persistence is not supplied by it.

No provider request, worker execution, database operation, test or manual
verification was performed during implementation.

## Unified native Python services and durable local updates

The native Python launcher now starts the existing local chat/team and
workflow workers with isolated credentials, in addition to knowledge
and maintenance. Use the explicit options below with the activated
Python environment and existing local database. These options do not
apply schema migrations, download models or start hosted inference.

- `--local-model`: connects the existing fixed loopback model listener
  at 8040, with its operator-provisioned token file. Start the approved
  model listener separately.
- `--local-durable`: requires the local model option and separate
  `THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY`. Starts the durable
  chat/team worker. `--langgraph` opts into the already-pinned graph
  scheduler; install its existing requirements first.
- `--workflows`: starts the isolated pure-tool worker with its separate
  `THINKFRAME_WORKFLOW_WORKER_SERVICE_ROLE_KEY`. Requires the existing
  Rust Unix socket and Linux/WSL, or use the documented Compose overlay.
- `--approvals`: enables the existing exact-content sharing API and
  Python web UI. It does not request, approve or execute any approval.
- `--redis-wakeup`: optional existing Unix socket hint for selected
  workers, with PostgreSQL retaining queue, lease and authorization
  authority. Install the existing Redis requirements first.
- `--maintenance`: supports the existing local retention operator flag
  and dedicated secret, without invoking cleanup.

The compatibility client exposes these modules on port 8010 only when explicitly selected.
The Next.js launcher runs the dashboard with its own Supabase session.
Local chat and workflow detail pages now subscribe to bounded durable
state snapshots with caller authorization on every poll. They never
replay submissions. Optional document/memory context in direct local chat
uses the existing caller-authorized context API and displays its source
identities. Only explicit local selection uses the local model; this is
not a fallback from Gemini and does not supply hosted answer delivery.
The direct local API remains available without retrieval.

Container build context now explicitly includes the three existing
workflow modules already referenced by the core Dockerfile. Source-only
implementation; no services, jobs, builds, tests, CI, migrations, model
downloads, approval actions or provider requests were executed.

## Authoritative Python-primary mode

The native Python launcher now sets the server-only
`THINKFRAME_PYTHON_PRIMARY=true` flag on the retained interactive client.
Profile, avatar, workspace creation/read/update, member changes, active
workspace selection, dashboard, invitations, readiness and catalog and
maintenance adapters may no longer select their old direct database or
provider implementations in this mode. A missing migration flag or
backend configuration reports unavailability instead of silently using
the old backend. The legacy rollback command remains available only
when the primary-mode flag is unset. Existing Supabase browser identity
and cookie integration stays in TypeScript, as approved by ADR-010.

This completes the explicit local primary-mode routing boundary for the
listed existing features; it is not a claim of complete hosted deployment
or live provider functionality. No tests or validation were run.

## Gemini chat and saved-answer comparison in both web clients

The retained interactive Chat and Compare screens now delegate to the
same governed Python Gemini command endpoint as the standalone Python
web. Enable the existing `THINKFRAME_GEMINI_CHAT_ENABLED` and
`PYTHON_GEMINI_BYOK_ENABLED` switches only for the explicitly authorized
deployment. Browser requests use their existing authenticated session
and exact-origin protection. Neither frontend receives worker credentials.

Python owns regeneration and comparison. Regeneration requires fresh
consent and a new request UUID, reads the caller's settled source run,
and submits its prompt and output limit through the existing queue and
connection/billing checks. The original remains intact; regeneration
uses the currently authorized configured model and is not a linked
conversation branch. Comparison reads two or three independently
released answers from the same caller/workspace, without invoking any
model. It does not introduce multiple hosted models or providers.
Both clients retain synthetic comparison when its separate disposable
mode is explicitly enabled. Accounting-pending answers remain private;
there is no speculative token streaming or automatic mutation retry.

No new database grants, provider calls, tests, validation builds,
manual CI inspection or deployments were performed. No verified
checklist counts change.

## Shared Python agent planning and local context execution

The durable local chat/team worker now delegates to the reusable
`execute_local_plan` service. Both this service and the existing
synthetic agent engine use the same validated DAG driver. Local
execution retains the existing fixed chat/draft/review/finalize roles,
per-step token limits, bounded text, local-only model selection,
caller/lease authorization and terminal database fencing. The worker
retains its persisted result format. The local team never receives a
hosted provider, credential selector or tool permission from a model.

The existing `POST /v1/local/context-chat` endpoint additionally accepts
an explicit `mode: "team"` on the local database. It supports the same
document and saved-memory selections as direct context chat. The caller
JWT and current source revision/visibility are rechecked before and
after every team step and before the result is released. The direct
team operation is bounded by the existing 120-second request deadline.
It does not persist retrieved private excerpts or automatically retry
inference. Saved local teams continue to use the existing durable
queue without private retrieved context. The Python web Local AI
screen offers the explicit choice, and Agent Studio links to it and to
saved local runs without changing synthetic behavior.

No new schema, privilege, provider or dependency is introduced.
No tests, manual verification, live calls or deployment performed.

## Retained client local Chat and Agent Studio

The retained Chat, Agents, Agent Teams and explicit Local AI screens now
use the Python local model and durable run APIs when their existing
local profile is enabled. The native launcher forwards only feature
availability flags to Next.js; the private listener token and worker
service credential stay isolated. The thin same-origin API adapter
uses the caller's session token and never executes model or planning
logic in TypeScript. The standalone Python web remains available.

Use the existing `--local-model` option; add `--local-durable` for
saved history, single-turn continuation, cancellation and removal.
An optional `--semantic` profile allows direct caller-authorized
context chat and agent teams. Direct context responses are not saved.
Local and Gemini selection are explicit and independent, never a
fallback after a failed request. Synthetic agent definitions and
comparison remain unchanged in their disposable environment.

Python binds the durable terminal result to its mode, step order,
output limit and usage totals before returning it. This is an additive
client integration, without database schema changes or provider
requests. No tests, verification builds, manual CI or deployment.

## Receipt-gated hosted agent stages and conversation continuation

The existing Gemini queue now supports explicit continuation of a
released answer and caller-driven draft/review/finalize plans. Python
owns the canonical prompt, 4 KiB input bounds, stage IDs, allowed
dependency graph, per-stage token caps and released-answer checks.
Both Python web and the retained client expose these operations.

An agent root and each stage are existing durable Gemini run records;
no schema change or new service privilege is needed. Subsequent stages
use deterministic request IDs and the existing reservation and quota
idempotency boundary. Each stage requires a separate explicit user
confirmation and independently verified zero-cost prerequisite answers.
No background provider calls, autonomous tool execution, alternate
provider, or unverified result release is introduced. A stage is not
automatically retried; inaccessible or deleted dependencies can make
a plan nonresumable. Recent plans use the existing bounded history.

Continuation and later stages include bounded excerpts of previously
released prompts/answers in the next saved request. This is not a
separate conversation-tree schema: removing a prior run does not
remove excerpts stored with a later one. Private local knowledge is
not automatically sent to Gemini. The explicitly enabled local agent
path remains the context-assisted execution path.

Implementation only; no tests, build, CI inspection, migration
application, provider calls, hosted operations, merge or deployment.

## Explicit hosted Gemini native runtime

The default local launcher remains unchanged and never enables hosted
execution. A separately operator-provisioned profile uses the same
Python launcher and supervises the private FastAPI core, the direct-TLS
Python web and the existing isolated Gemini queue worker.

To select that profile after the existing hosted prerequisites and
owner approval are in place, run:

```sh
python scripts/start_thinkframe.py --hosted-gemini --tls-cert /private/web-cert.pem --tls-key /private/web-key.pem --tls-ca /private/ca.pem
```

This is an explicit execution command: once running, the worker can
claim eligible queued Gemini jobs. It is not a provisioning command.
The owner must provide all four existing switches
(`THINKFRAME_GEMINI_CHAT_ENABLED`, `PYTHON_GEMINI_BYOK_ENABLED`,
`PYTHON_GEMINI_LIVE_EXECUTION_ENABLED`, `PYTHON_VAULT_RUNTIME_ENABLED`),
matching HTTPS caller and worker Supabase origins, public Auth key,
worker service-role credential, dedicated runtime broker DSN, exact
authorized user/workspace/account/credential IDs, model ID and approved
token profile file. These settings do not replace the database's
authorization, free-only evidence and independent cost receipt gates.

The listener is loopback only. Its HTTPS origin must match the provided
certificate and the Auth redirect configuration. The launcher verifies
its TLS connection with the supplied CA, never disables certificate
verification, and requires an absolute private encrypted session
database and its existing 256-bit key. Optional `--web-workers 2` uses
the existing same-host shared session store, not a network filesystem.
Only the core may receive the optional BYOK writer DSN when
`--gemini-connection` is explicitly selected. The web receives only the
caller Auth configuration and its own session key; the worker receives
the privileged dispatch settings. The profile rejects local inference,
semantic knowledge, workflows, maintenance and workspace-mutation
options. The retained interactive client's existing independent
configuration remains supported; the native hosted launcher deliberately
uses direct-TLS Python web.

This is implementation only. No hosted configuration was provisioned,
no service was started and no inference, migration, validation, CI
inspection, merge or deployment was performed.

### Python-primary offline command boundary

The retained Next.js offline command adapter honors
`THINKFRAME_PYTHON_PRIMARY=true`: if the separate
`PYTHON_OFFLINE_COMMANDS_ENABLED` switch is not enabled, it returns
unavailable instead of using the legacy resource dispatcher. The
existing disposable hosted-CI restrictions remain mandatory. No
production or local fixture execution is enabled by this change.
The old dispatcher remains available in non-primary rollback mode.

## Python-owned durable run event delivery

The private core now serves read-only SSE at `GET /v1/gemini/chats/{id}/events?workspace_id={workspace}` and `GET /v1/local/runs/{id}/events?workspace_id={workspace}`. Each bounded connection delivers changed typed durable snapshots, heartbeats and a reconnect or unavailable control frame. The caller JWT and run scope are rechecked for every snapshot. Gemini output is still unavailable until independent receipt reconciliation, including on these streams. A stream never submits, retries or cancels an execution. Local storage stays loopback-only. Go HTTP and mTLS gRPC apply the existing feature and stream switches to these paths. No tests, service startup, hosted calls or schema changes performed.

The retained web clients now consume these event streams through their authenticated same-origin API adapters. The adapters and browser independently bound frames and bind their scope to the selected run and workspace. While active, history refreshes between bounded streams; failed or unavailable streams stop with a refresh action, rather than retrying any mutation. Existing native clients may continue their read-only history requests.

## Explicit hosted context copy (default off)

The Python Gemini command endpoint now supports `context_preview` and `context_submit` for chat or a fixed agent draft. Both require the existing authorized caller/workspace and the additional `THINKFRAME_GEMINI_CONTEXT_ENABLED=true` switch. A preview performs caller-scoped text search and private memory reads only; it selects bounded excerpts from private author-owned records. Shared workspace content is excluded. The exact provider prompt, source revisions, model and output limit are returned with a SHA-256 binding to the caller, workspace and fresh request ID. Confirmation requires that digest and explicit consent, recomputes the preview and rejects changed content before using the existing durable Gemini queue. The same Python knowledge visibility helpers serve local context execution. No provider or embedding call occurs during preview. Confirmed excerpts become copies in the saved Gemini prompt; deleting the original source does not erase the copied prompt or any provider-side data. Each later agent stage retains its existing separate consent and independently verified cost release. No hosted activation, schema changes, testing or deployment were performed.

Both web clients expose the opt-in private-context page. The first operation previews the exact prompt; confirmation is separate, and a changed digest is rejected. An uncertain retained-client submission displays its original request ID and prevents automatic retry. Previewed private records are rechecked for private visibility as well as revision before copying.

## Independent hosted HTTPS web profile and distributed sessions

The default development command remains Python-primary with the retained
interactive client. The environment template also explicitly selects
Python; legacy startup is a separate `pnpm dev:legacy` command, which
permits the historical compatibility paths for operations not separately
configured to use Python. It does not retry a failed Python request.

For an operator-configured HTTPS staging listener that does not enable
hosted AI dispatch, select `--hosted-web` instead of `--hosted-gemini`.
It starts the private Python core and Python-rendered web over direct
TLS on loopback; it requires HTTPS Supabase/public Auth configuration,
certificate/key/CA files, and exactly one encrypted session backend.
It does not start the Gemini worker or local workers. Account data
writes are disabled unless the operator explicitly selects
`--enable-workspace-writes` and provides all existing write switches.
Loopback invitation preview remains disabled in hosted modes.

The optional PostgreSQL session implementation uses encrypted records,
database-clock expiry, fenced refresh leases and atomic one-time PKCE
consumption across hosts. For operator installation and security
configuration, see [distributed sessions](../../infra/session-store/README.md).
SQLite remains the default local and same-host option. The dedicated
session DSN and key reach only the Python web process.

The retained local inference command transport now delegates chat,
team and productivity-task selection, input bounds, context selection,
and result binding to Python's private `/internal/local/command`.
Existing versioned core and device routes stay compatible. Browser
schemas remain defensive transport contracts.

Source implementation only: no hosted setup, migration application,
runtime activation, testing, manual CI inspection, merge or deployment.

## Shared activity and agent-team views

The retained Next.js Activity route now renders the Python workspace activity API, with caller-bound workspace selection, workspace-pinned cursor links and the existing owner/administrator authorization. The standalone Python web includes an Agent Teams route for explicitly selected local or receipt-gated Gemini plans, with direct and durable local team forms. No provider fallback is introduced. Both Python-rendered local AI and productivity task forms now use the same private Python command dispatcher as the retained client, preserving the versioned device endpoints and making the backend own request dispatch and result limits. Source implementation only; no tests, checks, hosted changes or deployment.

## Hosted invitation activation and Python-primary deployment configuration

All ordinary retained web runtimes default to the Python backend, including
direct Next.js and production builds. Set `THINKFRAME_PYTHON_PRIMARY=false`
only for deliberate rollback; the existing isolated unit-test environment
retains its historical unset-switch behavior. An unavailable Python backend
never triggers automatic legacy dispatch. Set the private core URL and
the six caller-authorized read switches on both the core and the retained
client. The environment template and local Compose services now select
those read switches by default. Existing write, worker, inference and
maintenance switches remain explicit; do not copy privileged credentials
into either web client.

For separately approved hosted email invitations, use the independent
`--hosted-web --hosted-invitations --enable-workspace-writes` profile,
with an explicit assigned non-loopback IPv4 `--web-bind`, selected
`--web-port`, and the existing certificate, private key and CA options.
Set `PYTHON_WEB_ORIGIN` and `PYTHON_INVITATION_APP_URL` to the same
canonical, recipient-reachable HTTPS DNS origin including that port.
Provide the existing HTTPS Auth and encrypted session configuration,
all three write switches, `PYTHON_WEB_INVITATIONS_ENABLED=true`,
`PYTHON_INVITATIONS_ENABLED=true`, `PYTHON_INVITATION_EMAIL_MODE=required`,
and the configured `RESEND_API_KEY` and `INVITATION_FROM_EMAIL`.
The operator provisions DNS, the assigned interface, network admission,
certificates, Auth redirects and email sender authorization independently.
The launcher never binds to a wildcard, configures a firewall, provisions
hosted services or starts model inference in this profile.

Hosted Python web invitation list/create/resend/revoke/accept/reject now
delegates to the existing caller-bound private core invitation command.
Only the core receives the mail credential. Create/resend additionally
compare the canonical web origin against the configured delivery origin
before creating or rotating a token. No token is rendered in hosted
mode, no preview-mode fallback occurs, and a failed or ambiguous send
preserves the existing revision-bound cleanup behavior. Provider
acceptance is not proof of inbox delivery. Existing local manual links
and retained-client invitation contracts remain available. For direct
TLS setups previously configured with mail secrets on the web process,
move those settings to the private core and enable its existing write
and invitation gates; keep the web's invitation switch enabled.
No provisioning, message delivery, runtime startup, tests, validation
checks, merge or deployment was performed.

### Python-owned account and workspace mutation contracts

The retained profile, organization, workspace and member mutation routes select Python before legacy business validation. Their shared transport bounds input to the core's 64 KiB ceiling and forwards the caller's JSON object; Python owns validation, normalization and editable-field selection. Bounded responses retain identity and allowlisted error mapping. Legacy normalization is confined to explicit rollback. No schema changes or verification performed.

### Avatar runtime boundary

Hosted Python web avatar upload/removal now delegates to the same private core operation and explicit write gates as the retained client. The Python core owns image-format validation, lifecycle reservations, atomic profile transition and cleanup. The hosted profile hides mutation forms while its write switches are disabled. Configured local core writes also use this operation; the historical isolated loopback preview may still call the same Python AccountData service directly before any core attempt. No automatic fallback, schema change, hosted activation or verification was performed.
