# ThinkFrame Agent — cross-agent continuation checkpoint

Maintained per Master Mission v9.0 §32 so another coding agent can continue
without access to the previous conversation. Never store credentials or secrets.

## Current orientation

- Master mission version: **v9.0**
- Repository: `https://github.com/Athithiyan-org-s/ThinkFrame-Agent.git`
- Integration branch: `feat/thinkframe-autonomous-integration`
- Base branch: `Develop`
- Pull request: **#90** (continue exclusively; do not open another branch/PR,
  do not merge, do not force-push)
- Active track: **execution-integration repair** (Batch 03+ continuation).
  Batch 01 (23/23) and Batch 02 (30/30) were reported source-complete earlier;
  do not re-implement or re-announce them.
- Current phase focus: Phase 17 local/autonomous execution, touching Phases
  08/10/12/13 integration surfaces.
- Process: **implementation-only** (owner-approved). No tests, lint, format,
  type checks, CI, migration application, deployment, or runtime activation.

## Git state

- Unit 247 delivered at `ebb2adcb` (remote-verified).
- Unit 248 delivered at `b78527e7` (remote-verified).
- Unit 249 delivered at `94ebfb37` (remote-verified).
- Unit 250 delivered at `d77c9936` (remote-verified).
- Checkpoint `0e35b6f0` recorded the AAI service-role gating finding.
- Unit 251 delivered at `450fbbee`; Unit 252 at `3cfdbfc9`; Unit 253 at
  `003cc8b9` (all remote-verified).
- Unit 254 (part 1 execution-step artifacts `58d96132`, part 2
  deliverable-artifact publication `e86464b0`) delivered.
- RPC grant repair `d21e1380` (migration `20261216014900`): the 14200/14300/
  14400 worker-invoked wrappers were granted only to `authenticated` but the
  trusted worker calls them with a service-role JWT — added `service_role`
  EXECUTE to all 22; the 14700 owner-facing impls (auth.uid()-scoped) were
  granted only to `service_role` — added `authenticated` EXECUTE to the 3.
- Unit 250 persistence repair `6d888943`: 14500 `upsert_autonomous_execution`
  / `record_autonomous_execution_step` were single `security invoker` functions
  writing tables with no user grants (would fail at runtime); now `security
  definer` with explicit owner scoping (tables are RLS-enabled, not forced).
- Latest delivered HEAD: `6d888943` (remote-verified, in sync). Latest prepared
  migration: `20261216014900_aai_rpc_grant_repair.sql`.

## Completed units (this continuation)

### Unit 247 — `ebb2adcb`
Wired `aai_execution.py` into the autonomous executor import surface, added
`install_aai_execution_routes`, and added `redis` to `requirements.txt`.
(Several defects introduced/left by this unit were repaired in Unit 248.)

### Unit 248 — execution-integration repair (this checkpoint)
Replaced documentation-only and broken integration with operational source:

1. **Migrations repaired in place** (all are *prepared-only / unapplied* on
   this branch; ordering and contracts preserved; only defects corrected):
   - `20261216014200_autonomous_executor_rpc_functions.sql`
   - `20261216014300_aai_pipeline.sql`
   - `20261216014400_aai_execution.sql`
   - Defect: every `public.*` wrapper passed a leading `p_id uuid` argument to
     a `private.*_impl` that did not declare it (argument-count mismatch), and
     five `grant ... to authenticated.` statements ended with `.` instead of
     `;`. Fix: added `p_id uuid` as the first parameter of each private impl,
     updated the matching private `revoke`/`grant` type lists, and corrected
     the five semicolons. Public wrapper signatures are unchanged.

2. **`objective_intake.py`**: added `ObjectiveRecord` and operational
   `read_objective(upstream, headers, actor, workspace_id, objective_id)` that
   reads a retained objective through the authoritative `objective_intake`
   RPC (`p_operation="read"`), validates caller scope, and returns `None` for a
   missing objective. This fixes the `ImportError` that previously broke
   `autonomous_executor` and `aai_pipeline` (they imported
   `ObjectiveRecord`/`read_objective`, which did not exist).

3. **`autonomous_executor.py`**:
   - Fixed module-breaking defects: two orphaned duplicate code fragments
     (SyntaxErrors) in `_step_validate_permissions` and `_step_execute_action`;
     missing `import httpx` and `from offline_api import Bearer`; invalid
     `ExecutionState.persisting_evidence` (now `evaluating`); stale
     `record.objective_digest` references (field renamed to `objective_id`).
   - Added `ExecutionContext` (upstream client, headers, workspace UUID, actor
     UUID) and threaded it through `step_execution` → `_execute_step` → all 17
     step methods.
   - `ExecutionCommand`/`ExecutionRecord`: `objective_digest` → `objective_id`
     (`UUID | None`).
   - Operational step wiring (no fabricated receipts):
     - `understand_objective` reads the real retained objective via
       `read_objective`; blocks without context/objective.
     - `construct_plan` runs the authoritative `AAIOrchestrator.process_objective`
       pipeline via `ExecutorIntegrations`; blocks without context/objective.
     - `validate_dependencies` performs authoritative local structural
       validation (unique ids, resolvable predecessors, acyclic order) and
       invokes `validate_dependency_graph` RPC when context is present.
     - `validate_permissions` invokes `evaluate_capability_eligibility` and
       `check_permission_aware_discovery` RPCs per required capability.
     - `replan` records a concrete trigger and persists via
       `record_replan_trigger` RPC when context is present.
     - `execute_action` executes the plan's capability through the MCP tool
       server (approval-gated); no invented capability.
   - Route installer builds `ExecutionContext` for `step_execution`.

4. **`autonomous_executor_integrations.py`**:
   - Corrected RPC payloads for `validate_dependency_graph`,
     `evaluate_capability_eligibility`, `check_runtime_compatibility`,
     `check_resource_aware_discovery`, `check_permission_aware_discovery` to
     the real public-wrapper parameter names (`p_id`, `p_workspace`, `p_actor`,
     …) — previously they sent wrong key names and omitted `p_id`.
   - Added `rpc_record_replan_trigger` / `rpc_record_plan_revision` wrappers and
     matching `ExecutorIntegrations.record_replan_trigger` /
     `record_plan_revision` methods.

5. **`aai_pipeline.py`**:
   - `process_objective` now reads the objective through
     `read_objective(client, headers, actor, workspace, objective_id)`.
   - `CapabilityRegistry.get_all_capabilities` now enumerates the real
     in-process MCP tool server (`list_mcp_tools`) instead of calling phantom
     `discover_*_capabilities` RPCs that do not exist in the schema.
   - `PlanPersistence.save_plan` feasibility RPC call is fault-tolerant (a
     persistence rejection no longer aborts plan construction).

6. **`aai_execution.py`**:
   - Added missing `import json` (used by `RedisDispatcher`).
   - `redis` import made optional so a missing redis dependency cannot break
     the module import that `main.py` depends on; `RedisDispatcher` guards all
     module-level access and exposes `available`.
   - Fixed `SequentialExecutor` exec-time bug (`now - now` → `now - start_time`).
   - Fixed `DelegationManager` parallel branch that awaited `asyncio.gather`
     twice (double-dispatching every child) with broken result filtering — now
     a single dispatch with per-child exception binding.
   - Replaced the broken route installer (undefined `Security`, wrong auth
     type, placeholder `execute-plan-advanced` route that returned a fabricated
     "Awaiting plan data" receipt) with a single operational `/v1/aai/execute-plan`
     route using the established `Bearer` pattern and a
     `workspace_id + objective_id` command.

### Unit 249 — AAI plan-persistence rewiring (this checkpoint)
Replaced the remaining local-only / phantom AAI persistence with the real
14300/14400 RPCs (all fault-tolerant — a persistence rejection is recorded,
never raised, so it cannot abort planning or execution):

- `autonomous_executor_integrations.py`: added `_post_rpc` helper and wrappers
  `rpc_record_intent_assessment`, `rpc_record_structured_plan`,
  `rpc_record_agent_identity`, `rpc_record_dependency_graph`,
  `rpc_record_root_budget`, `rpc_record_plan_validation`,
  `rpc_record_execution_fence`, `rpc_release_execution_fence`, plus matching
  `ExecutorIntegrations` methods. All use the real `p_`-keyed public-wrapper
  contracts extracted from migrations 14300/14400.
- `aai_pipeline.PlanPersistence`: `save_plan` records the structured plan
  (with originating intent) + initial revision; `save_revision`,
  `save_agent_identities`, `save_dependency_graph`, `save_root_budget` persist
  through the authoritative RPCs. Removed the dead `_plan_digest` helper.
- `aai_pipeline.AAIOrchestrator.process_objective`: records the intent
  assessment and the plan-validation outcome; passes `intent` to `save_plan`.
- `aai_execution.ObservabilityManager._record_replan_trigger`: persists the
  replan trigger via `record_replan_trigger`.
- `aai_execution.ExecutionFence`: now takes an optional `ExecutorIntegrations`
  (supplied by `AAIExecutionEngine`) and records acquire/release through
  `record_execution_fence` / `release_execution_fence` while keeping in-memory
  isolation authoritative.

### Unit 250 — durable autonomous-execution persistence (this checkpoint)
The autonomous executor previously kept execution records only in process
memory (`self._executions`), so database records did not represent real
execution events. This unit closes that persistence gap on the reachable
executor path:

- **Migration `20261216013200` (defect fixed in place, unapplied):** the
  `autonomous_execution_steps` owner RLS policy referenced `actor_id` /
  `workspace_id` columns the table does not have, so it could not apply. The
  policy now derives ownership from the parent execution
  (`exists (... e.id = execution_id and e.actor_id = auth.uid())`).
- **New forward migration `20261216014500_autonomous_execution_lifecycle.sql`:**
  caller-scoped (security-invoker, RLS-respecting) RPCs
  `upsert_autonomous_execution` (register-then-update via UPDATE/`FOUND`/INSERT,
  with actor + workspace guards) and `record_autonomous_execution_step` (append
  one lifecycle step; parent RLS validates ownership). Granted to authenticated
  and service_role.
- **`offline_api.py`:** both RPC names added to the `RPC_NAMES` allowlist.
- **`autonomous_executor.py`:**
  - Execution identity reconciled from a slug to a **UUID** (`ExecutionCommand.id:
    UUID`) to match the authoritative `autonomous_executions.id` primary key. The
    `/v1/autonomous/execute` contract is new on this branch with no released
    clients, so this is a safe reconciliation; a `uuid5(slug)` map was rejected
    because slugs are not globally unique across workspaces.
  - `create_execution`, `step_execution`, `cancel_execution`, `retry_execution`
    now persist through new `_persist_execution` / `_persist_step` helpers
    (best-effort: a persistence rejection is recorded, never raised, so the
    in-memory execution is never aborted by the durable boundary). Each lifecycle
    step appends a real `autonomous_execution_steps` row with its evidence and
    per-step units/output.
  - The route installer builds one `ExecutionContext` and supplies it to the
    persisting operations.

### Unit 251 — trusted service-role worker for the AAI chain (Mission v10.0 Priority A)
Resolved the service-role execution boundary (the prior checkpoint's finding)
with actual source rather than documentation:

- **New migration `20261216014600_aai_worker_objective_read.sql`** (prepared,
  unapplied): `read_objective_for_worker(p_workspace, p_actor, p_objective_id)`
  — a `security definer` private impl gated to `service_role`, reading exactly
  the objective in the explicit (workspace, actor, objective) scope and
  returning null for missing/erased/expired rows, plus a `security invoker`
  public wrapper granted only to `service_role`. This is the dedicated worker
  objective read: the user-scoped `objective_intake` RPC derives its actor from
  `auth.uid()` (null for service-role), so it cannot serve the worker. No
  existing restriction is removed, no RLS disabled, no credentials exposed, no
  cross-tenant access.
- **`aai_pipeline.py`**: `process_objective` split into the user-scoped read +
  new `process_objective_with_intake(objective, workspace_id, actor_id)`. The
  worker and the user path now share one pipeline implementation (no
  duplication); the existing `process_objective` contract is preserved for the
  executor `construct_plan` step and the `/v1/aai/execute-plan` route.
- **New `apps/core-api/aai_worker.py`** (standalone worker entry point, like
  `workflow_worker.py`; not imported by `main.py`): fail-closed `worker_secret`
  auth + JWT `role == service_role` verification + validated origin; trusted
  service-role `httpx` client; reuses the shared `DurableWorker`/`WorkerStore`/
  `WorkerRPC` engine (claim/heartbeat/finish/fencing) rather than a competing
  system; handles the **`team_run`** durable job kind (already an accepted kind
  with no competing handler, so no job-schema migration is needed); handler
  reads the objective via the new service-role RPC, derives authority from the
  durable-record workspace/actor/objective fields (never client assertions),
  runs `process_objective_with_intake`, and converts trusted-record failures to
  terminal `JobFailure`s. Gated by `THINKFRAME_AAI_WORKER_ENABLED`. Secret
  env: `THINKFRAME_AAI_WORKER_SERVICE_ROLE_KEY` (+ `_FILE`), origin
  `THINKFRAME_AAI_WORKER_SUPABASE_URL`. Never logged.
- **`aai_execution.py`**: fixed `execute_plan` team allocation that discarded
  the `agents` argument (`allocate_team(plan, [])` → `allocate_team(plan, agents)`).

Effect: the AAI planning/validation/persistence chain (intent assessment →
capability discovery → plan building → `evaluate_capability_eligibility` /
`validate_dependency_graph` / `check_runtime_compatibility` validation →
`record_*` persistence) can now execute under the trusted worker's service-role
credentials. The user-scoped path is unchanged and still cannot run the
service-role-gated steps directly (by design).

### Unit 252 — user-request → durable-job dispatch (Mission v11.0 Priority A)
Connected authenticated objective submissions to the trusted AAI worker:

- **New migration `20261216014700_aai_execution_requests.sql`** (prepared,
  unapplied): `private.aai_execution_requests` (id, workspace, actor, objective,
  config jsonb ≤4096, status pending/dispatched/cancelled/failed, job_id,
  dispatched_at, dispatch_error, cancelled_at, timestamps; state-consistency
  checks; deny-by-default FORCE RLS + revoked grants, definer-RPC-only access —
  the proven `objective_intakes` pattern) plus four RPC pairs:
  - `submit_aai_execution_request` (authenticated; `security definer` impl with
    `actor := auth.uid()`; workspace membership via `job_actor_allowed`;
    objective ownership + not-erased/cancelled/expired; idempotent on `p_id`).
  - `read_aai_execution_request` (authenticated; caller's own rows only; single
    or bounded recent list ≤50).
  - `cancel_aai_execution_request` (authenticated; pending-only cancellation;
    explicit ALREADY_DISPATCHED / ALREADY_FAILED / ALREADY_CANCELLED /
    NOT_FOUND outcomes; no existence leakage).
  - `dispatch_aai_execution_requests` (**service_role-gated**); claims pending
    requests with `FOR UPDATE SKIP LOCKED` (bounded 1–20), revalidates current
    authority + objective availability, then enqueues the existing `team_run`
    durable job **through `enqueue_durable_job_impl`'s authorized boundary**
    (job insert + status transition commit atomically → interrupted dispatch
    rolls back and is retried; dispatched requests are never dispatched twice;
    actionable `failed` states AUTHORITY_REVOKED / OBJECTIVE_UNAVAILABLE).
- **`aai_execution.py`**: `POST /v1/aai/execution-requests` command route
  (submit/read/cancel) + `_aai_rpc_json` status mapper; actor from authenticated
  server context only.
- **`aai_worker.py`**: `AAIRPC` extended with `dispatch_aai_execution_requests`;
  new `dispatch_loop` (bounded ticks, redis `signal_job` on dispatch, PostgreSQL
  authoritative on uncertainty); `main()` now runs `worker.serve` +
  `dispatch_loop` in a TaskGroup. Unit 251 behavior preserved unchanged.
- **`offline_api.py`**: the four RPC names allowlisted.

Completion condition met at source level: an authenticated objective submission
path can create an authorized durable execution request, and the trusted
dispatcher can enqueue the corresponding `team_run` job for the Unit 251 worker.
No runtime activation claimed.

### Unit 253 — deliverable-driven planning + execute_plan wiring (Mission v11.0 Priority B)
Resolved the "worker plans but does not execute" gap and the empty-plan problem:

- **`aai_pipeline.PlanBuilder.build_plan`** now accepts `deliverables` and, when
  the retained objective carries requested deliverables, builds one plan step per
  deliverable (real decomposition; dependency graph from each deliverable's
  `after` ordering). Each step's capability is resolved by
  `_resolve_deliverable_capability` against the **real** capability registry: an
  operation tool is used only when it is a registered MCP tool identity;
  otherwise the step is explicitly `executable: false` with an actionable
  `unavailable_reason`. Capabilities are never fabricated. The prior
  intent-capability matching remains the no-deliverables fallback.
- **`AAIOrchestrator`**: new shared helpers (`_assess_intent`,
  `_record_plan_validation`, `_extract_deliverables`, `_plan_is_executable`,
  `_plan_limitation_detail`, `_build_execution_objects`) and new
  `prepare_execution(objective, workspace_id, actor_id)` returning a bundle:
  `planned` (validated plan + dependency graph + agents + budget, persisted),
  `limited` (explicit actionable capability-limitation detail), or `failed`
  (authoritative validation errors). `process_objective_with_intake` was
  refactored onto the same helpers and now returns an explicit `limited` state
  instead of a fake success for unsupported/empty plans.
- **`aai_worker.py` handler**: `prepare_execution` → on `planned`, executes via
  `AAIExecutionEngine.execute_plan` (results converted with `dataclasses.asdict`
  for durable serialization); `failed` → terminal `JobFailure`; `limited` →
  returned as an honest non-error outcome. Unvalidated plans are never executed.
- **`aai_execution.SequentialExecutor._execute_step`**: fixed a real defect — it
  used `agent.agent_id` as both workspace and actor; execution is now scoped to
  the originating objective's trusted workspace/actor from the durable record.

Honest boundary (documented, not hidden): deliverable operation tools
(`text_stats`/`sha256`/`json_keys`/`line_diff`/`media_info`) and neural-media
families are **not** registered MCP capabilities, so deliverables bound only to
those yield an explicit `limited` state rather than fabricated execution.
Exposing those backends (Rust tool registry / neural media / model reasoning) as
executable capabilities is the remaining coverage gap (next unit). The complete
source path dispatch → planning → validation → allocation → execution exists and
is exercised by the trusted worker; runtime acceptance remains pending.

## Actual connected execution paths (Unit 248)

- `POST /v1/autonomous/execute` (operation `step_execution`) →
  `AutonomousExecutor.step_execution(..., ExecutionContext)` →
  `_step_understand_objective` → `objective_intake.read_objective` →
  authoritative `objective_intake` RPC (caller-scoped, works with user token).
- `construct_plan` → `AAIOrchestrator.process_objective` → intent assessment →
  `CapabilityRegistry` (real MCP tools) → `PlanBuilder` → `PlanValidator` →
  `PlanPersistence`.
- `validate_dependencies` / `validate_permissions` / `replan` →
  `ExecutorIntegrations` → real `p_`-keyed Supabase RPCs (14200/14300/14400).
- `POST /v1/aai/execute-plan` → `AAIOrchestrator.process_objective`.
- `main.py` installs `install_aai_execution_routes`.

## Important architectural constraint (activation, not source)

The AAI `record_*` and capability-policy RPCs (migrations 14200/14300/14400)
are **service-role gated**: their `private.*_impl` functions raise `Forbidden`
unless `auth.role() = 'service_role'`. The public wrappers are granted to
`authenticated`, but the private impls reject user-role callers. The user-facing
core API holds only the public key + user token, so these RPCs **cannot succeed
under user-scoped credentials**; they require a service-role worker context
(like `workflow_worker.py` / `local_run_worker.py`, which load a service-role
key via `worker_secret(...)`). Executor steps therefore invoke them with
graceful degradation and record `persistence`/`rpc_validation` status honestly
instead of fabricating success. This is a runtime/activation gap, not a source
gap. Do not redesign the SQL authorization model without owner approval.

## Remaining source gaps / next precise tasks

1. **Unit 249 — AAI plan-persistence rewiring: DONE** (see above).
2. **Unit 250 — durable autonomous-execution persistence: DONE** (see above).
3. **Unit 251 — trusted service-role AAI worker: DONE** (see above). The AAI
   planning/validation/persistence chain is now executable under `aai_worker.py`;
   runtime acceptance and worker enablement remain pending.
4. **Unit 252 — user-request → durable-job dispatch: DONE** (see above).
   Authenticated request submission/cancellation + trusted service-role
   dispatcher + worker dispatch loop are connected at source level.
5. **Unit 253 — deliverable-driven planning + execution wiring: DONE** (see
   above). The worker now executes validated plans; unsupported plans yield
   explicit `limited` states.
   **Remaining coverage gap (Unit 255 candidate):** deliverable operation tools
   (Rust tool registry) and neural-media families are not registered executable
   capabilities, so those deliverables yield `limited`. Registering those
   backends as capabilities and routing execution to them (beyond MCP tools) is
   the next AAI coverage expansion. Also still open: `SequentialExecutor`
   partial-execution of independent branches after a failure (currently stops at
   first failure), and dynamic agent reassignment / context preservation.
6. **Unit 254 — execution artifacts + deliverable publication: DONE** (parts 1
   `58d96132`, 2 `e86464b0`). `record_execution_step` is wired into
   `execute_plan`; deliverable artifacts (intermediate per step + final
   synthesis) persist via `_synthesize_artifacts`; owner-authorized
   `/v1/aai/artifacts` read/publish with immutable receipts. Remaining artifact
   wiring: `record_delegation`/`record_fan_in_result` (DelegationManager),
   `record_tool_execution`/`record_knowledge_operation`
   (ToolIntegrationManager), `record_redis_dispatch` (RedisDispatcher) — these
   components are not yet on the `execute_plan` path and need plan/step context
   threading when they join execution.
   **Unit 255 (next): capability-backend coverage** — register the Rust tool
   registry + neural-media families as executable capabilities and route
   execution to them (beyond MCP tools), so deliverable-bound operations stop
   yielding `limited`. Then `trigger_replan` phantom-call cleanup.

   **Unit 255 implementation intelligence (gathered, verified by source):**
   - The deliverable operation tools live in `apps/core-api/tool_registry.py`:
     `ToolName = Literal["text_stats","sha256","json_keys","media_info",
     "line_diff","render_media","knowledge_search","graph_advance"]`; the
     `CAPABILITIES` table describes each. `ToolRegistry().execute(ToolRequest,
     *, authorize, on_dispatch=None, on_response=None)` runs them over a UNIX
     socket (`SOCKET`) to the Rust sandbox; `ToolResult.data` / `.error`;
     raises `ToolUnavailable` when `enabled()` is false or the sandbox is down.
     `knowledge_search`/`graph_advance` raise `ToolUnavailable` (fenced-workflow
     / internal only) — do NOT route those from AAI.
   - `ToolRequest(invocation_id: UUID, workspace_id: UUID, name: ToolName,
     input: str <=16384, payload_digest: hex64|None)`.
   - Proven usage pattern (`workflow_runtime.make_workflow_handler`):
     `registry.execute(ToolRequest(invocation_id=uuid5(job.id,node.id),
     workspace_id=job.workspace_id, name=node.tool, input=raw),
     authorize=authorize, on_dispatch=..., on_response=...)`; on
     `(ToolUnavailable, TimeoutError, WorkerUnavailable)` raise a retryable
     `JobFailure`.
   - **Security-critical `authorize` callback**: workflow's `authorize`
     (workflow_runtime.py:159) checks `workspace_id == job.workspace_id` AND
     re-reads + compares the immutable workflow context (lease/plan/cancellation)
     before each tool. For AAI there is no workflow context; the AAI
     `execute_plan` runs inside the durable job handler, where the DurableWorker
     already provides job-level lease/heartbeat/cancellation. A correct minimal
     AAI authorize must at least enforce workspace match to the job and must not
     be a no-op. Do NOT weaken it; if per-tool re-validation is desired, scope
     it to the AAI execution-request/durable-job state. The deliverable
     `operation` (ToolOutput) carries `tool` + `input` — feed `operation.input`
     as `ToolRequest.input`.
   - Wiring points: `aai_pipeline.CapabilityRegistry.get_all_capabilities`
     (add the Rust tool capabilities so `_resolve_deliverable_capability`
     resolves them) and a shared execution helper used by BOTH
     `TeamAllocator._execute_step` and `SequentialExecutor._execute_step`
     (route Rust-tool capabilities to `ToolRegistry.execute`, MCP capabilities
     to `execute_mcp_tool`; `ToolUnavailable` -> explicit unavailable
     `ExecutionResult`, never a fabricated success or a crash).
   - Neural-media families (`GeneratedOutput.family`: stable-diffusion, musicgen,
     vits, text-to-video, blip-vqa, ...) map to the neural-media worker /
     `neural_media` MCP tools (`image_analyze`, `image_generate`,
     `audio_transcribe`, `audio_synthesize`, `video_analyze` exist as MCP tools)
     — align those deliverables to the existing MCP media tools rather than a
     new backend where possible.
7. **`ObservabilityManager.trigger_replan` phantom calls**: replace
   `handle_dependency_cancellation` / `handle_dependency_recovery` /
   `replan_on_validation_failure` (absent from the schema; they degrade to
   `None`) with the real replan path or remove them.
8. Broader Phase 04–21, AAI-01–09 operational parity, mandatory technology
   coverage, and the five application surfaces remain open per
   `docs/ROADMAP.md` and
   `docs/migration/TECHNOLOGY_STACK_COMPLETION_CHECKLIST.md`.

### Architectural finding — the AAI chain is service-role gated (2026-12-18)

Source-level reconciliation established a hard boundary that redirects the next
units. Every `private.*` impl behind the AAI/executor RPCs — including
`evaluate_capability_eligibility`, `validate_dependency_graph`,
`check_runtime_compatibility`, and all 14300/14400 `record_*` impls — begins
with `if auth.role() is distinct from 'service_role' then raise Forbidden`.
The `public.*` wrappers are `security invoker` granted to `authenticated`, but
the private impls still reject user-role callers.

Consequences (verified by source inspection, not runtime):

- `AAIOrchestrator` → `PlanValidator.validate` calls
  `evaluate_capability_eligibility` for **every** plan step. Under user-scoped
  core-API credentials that RPC raises `Forbidden`, so **any non-empty AAI plan
  fails validation**; only an empty plan "validates". This is why the
  capability-mismatch "empty plan" symptom currently masks the validation wall.
- Therefore deliverable-driven planning, `AAIExecutionEngine` reachability, and
  the 14400 execution-artifact wiring are **blocked on the user-scoped path** —
  writing more user-scoped code against them cannot succeed at runtime.
- The **only** way to make the AAI planning/execution/persistence chain live is
  the service-role worker path. **Unit 251 implements that worker**
  (`aai_worker.py` + the `read_objective_for_worker` service-role read + the
  `process_objective_with_intake` split), so the AAI
  planning/validation/persistence chain is now executable under the trusted
  worker. It remains source-complete and worker-activated only; runtime
  acceptance and worker deployment/enablement stay pending. Do not mark it
  operationally live without runtime evidence.

What *is* operational under user credentials today: the autonomous executor
lifecycle — objective read (`objective_intake` RPC, allowlisted, user-scoped),
MCP tool execution, and the Unit 250 executor persistence RPCs
(`upsert_autonomous_execution`, `record_autonomous_execution_step`, deliberately
user-scoped/RLS-respecting). Further executor-path or user-scoped-surface work
remains actionable. Deeper AAI chain work is now actionable **via the trusted
worker** (Unit 251); the remaining AAI gaps — `AAIExecutionEngine` execution
wiring, deliverable-driven planning, and the user-request → durable-job dispatch
path — are follow-up units that build on the worker, not user-scoped dead ends.

## Unapplied migrations

All migrations remain **prepared only**; none applied by this work. The latest
identifier on the branch is `20261216014700_aai_execution_requests.sql`.
Recent additions: `20261216014500` (Unit 250 executor persistence),
`20261216014600` (Unit 251 worker objective read), `20261216014700` (Unit 252
execution requests + dispatch). Migrations 14200/14300/14400 were
defect-corrected in place (unapplied, same branch) — ordering preserved. Do not
auto-apply or reset any database.

## External dependencies

- Hosted Supabase (PostgreSQL/pgvector/Auth/Storage/RLS) — authoritative.
- Service-role worker keys for RPC-gated AAI persistence (activation).
- Hugging Face model weights (Ministral-3-3B GGUF, mmproj, SD 1.5,
  all-MiniLM-L6-v2) for local inference — not downloaded by this work.
- Optional `redis` for dispatch coordination (now optional, not required).

## Constraints carried forward

- No Ollama. Strict-free providers only; no paid fallback. RTX 3050 4GB VRAM.
- Preserve Batch 01/02 source, existing migrations, concurrent contributions,
  security controls, and public contracts.
- Implementation-only: no tests/lint/format/type checks/CI; do not claim runtime
  success or production readiness.