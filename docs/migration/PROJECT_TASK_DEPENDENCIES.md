# Project task dependencies

## Source implementation

Prepared on 2026-12-15 for the existing integration branch and PR #90. Migration `20261215002800_project_task_dependencies.sql` extends the retained project board, task rows, board revision and audit history. The original project board and artifact proposal migrations remain unchanged.

Affected source:

- `supabase/migrations/20261215002800_project_task_dependencies.sql`
- `apps/core-api/library_api.py`
- `apps/core-api/project_dependency_contracts.py`

The pure contract module imports only Pydantic, standard typing, dates and UUIDs. Retained public transports can validate task and receipt shapes without importing privileged backend dependencies. The backend continues to use `/v1/library`, operation `board`, kind `artifact`, and the existing authenticated `project_board` RPC. No new service, table, scheduler or execution permission is introduced.

Source implementation and runtime acceptance remain separate. The migration has not been applied or replayed. No tests, builds, lint, formatting checks, type checks, browser validation, database validation or CI inspection were performed under the implementation-only policy. Client integration and acceptance status are recorded by the parent implementation checkpoint.

## Authoritative dependency policy

The existing limit of 100 tasks per board remains. Each task has up to 16 distinct prerequisite task UUIDs. A task cannot depend on itself or on a task from another board. Dependencies use canonical UUID order. A recursive `UNION` walks distinct identities rather than enumerating paths; it rejects new cycles without an exponential path expansion.

Only the board owner or the assigned member can edit a task's dependencies. The task must be planned, and it cannot have active or completed descendants. Adding or removing prerequisites requires explicit consent and the exact current board revision.

The server derives readiness from the entire prerequisite ancestry. Every required predecessor must still exist and be done, and no reachable cycle may exist. A direct prerequisite that is done but has an unavailable ancestor remains a blocker. Dependencies are planning records and do not establish that an AI operation ran or authorize any future AI, tool, media or external action.

Existing move and discard actions retain their actor, member and assignee checks. Their new dependency conditions are:

- Moving to active or done requires satisfied prerequisite ancestry. Direct planned-to-done marking remains available when prerequisites are satisfied, preserving the existing manual task workflow.
- Moving back to planned remains possible for authorized members. Reopening a completed task is blocked while any descendant is active or done.
- A task cannot be discarded while another task directly references it. Those edges must first be explicitly removed by their authorized editors.
- Current state is omitted from `allowed_states`; a same-state request is rejected instead of consuming a revision without a transition.

All admission checks hold the existing board row lock and a shared lock on the bounded task set through the mutation. Account-retention foreign-key deletions cannot remove a checked prerequisite between readiness inspection and task mutation. Board deletion retains its existing owner-controlled behavior. Membership removal retains the existing reassignment to the board owner.

If account retention removes a prerequisite outside the board API, dependent UUID references are not silently dropped. The server reports missing prerequisites and blocks advancement. It does not silently downgrade a task's manually recorded state. An authorized member can reopen affected work and explicitly repair its dependency set.

## New command

Send the following fields through the existing board operation:

| Field | Meaning |
| --- | --- |
| `action` | `set_dependencies` |
| `workspace_id`, `board` | Current authenticated workspace and board |
| `item` | Task UUID whose prerequisite set is being changed |
| `revision` | Exact reviewed board revision |
| `dependencies` | Complete desired set of distinct prerequisite UUIDs, at most 16 |
| `command_id` | New UUID identifying this exact command |
| `consent` | Explicit boolean `true` |

An empty dependency array explicitly removes all prerequisites. The command does not accept task title, assignee, due date, state or artifact mutation fields. Other actions reject dependency command fields.

The existing append-only `audit_events` row uses `command_id` as its immutable event ID. Its metadata binds actor, workspace, board, task, reviewed revision, canonical dependency set and explicit consent. Reusing that ID with a different command conflicts. Replaying the same command requires current board access and returns the original mutation receipt plus a fresh board snapshot. It does not reapply the mutation.

Changing the set advances the shared board revision once. An exact no-op still records its command receipt, with `changed:false` and the same revision. No dedicated idempotency table or duplicate task ledger is created.

## Task projection and receipts

Every board view includes `dependency_limit:16` and `execution_authorized:false`. Task rows retain their existing fields and add:

| Field | Meaning |
| --- | --- |
| `dependencies` | Direct prerequisite IDs |
| `blocked_by` | Direct prerequisites that are missing, not done, or have blocked ancestry |
| `missing_dependencies` | Direct prerequisites whose task rows no longer exist |
| `dependents` | Direct task IDs that reference this task |
| `reopen_blocked_by` | Active or completed descendants that prevent reopening or dependency editing |
| `readiness` | `ready` or `blocked` |
| `dependency_reason` | `dependencies_incomplete`, `dependency_unavailable`, `dependency_cycle`, or absent/null |
| `allowed_states` | Exact different states currently available to the caller |
| `can_edit_dependencies` | Whether the caller can edit the prerequisite set now |
| `can_discard` | Whether the caller can discard this task now |

Clients use these server facts. They do not implement their own role, cycle, completion or dependency policy. Missing UUIDs can be presented as unavailable prerequisites without inventing task names or prior content.

A dependency mutation additionally returns `command_id`, `reused` and `dependency_receipt`. The receipt contains `id`, `board`, `task`, `previous_revision`, `revision`, `dependencies`, `changed` and `created_at`. Its revision equals the previous revision plus one when changed, or the same revision for an exact no-op. The backend checks exact request identity, response scope, bounded task identities and receipt consistency before returning it.

On a first successful mutation the fresh board revision and selected task's dependencies must match the receipt. On an idempotent replay the fresh board may have advanced, and the task may have subsequently been removed. The historical receipt does not overwrite that newer state. Clients refresh from the returned board and must not optimistically apply the old dependency set.

The existing response serialization omits null fields, including an unset due date or dependency reason. Client parsers accept those fields as absent or null.

## Boundaries

Project dependencies do not schedule work, change agent permissions, transfer private context, grant model inference, reserve resources or create external effects. Artifact sharing, author-owned edits, template installation, project membership and all prior board actions continue through their existing contracts.

This unit completes the identified missing task-edge backend and lifecycle behavior. It does not claim overall Phase 15 completion, client runtime acceptance or production readiness. Retained client controls are integrated separately by the client owners on the same branch.


## Retained client and packaging integration

The same source unit now includes all retained project-board clients:

- `apps/web/src/lib/library.ts`, `apps/web/src/app/api/ai/library/route.ts`,
  `apps/web/src/components/app-shell/project-board.tsx` and
  `apps/web/src/components/app-shell/project-task-dependencies.tsx` validate scope,
  bounded snapshots, exact dependency receipts and explicit reviewed changes.
  The mutation bridge requires the current authenticated actor; private drafts
  and pending requests are invalidated on workspace or visibility changes.
- `apps/core-api/web_library.py` uses the shared pure contract module, bounded
  CSRF-protected forms, current-user binding and a receipt-confirmation page.
  An empty textarea explicitly removes all prerequisites. No unknown receipt is
  presented as success.
- `native/desktop/src/project-board-contracts.ts` and
  `native/desktop/src/workspace-projects.ts` validate and display current server
  projections, then review the exact sorted set, board revision and command UUID.
- `native/apple/Sources/Boards.swift` and the scoped artifact request in
  `native/apple/Sources/NativeAPI.swift` retain one bearer/session generation
  through identity and mutation, invalidate stale scopes and present receipts.
- `native/android/app/src/main/java/com/thinkframe/mobile/Boards.kt` and its
  foreground binding in `MainActivity.kt` clear private state and cancel requests
  on lifecycle changes, with exact reviewed command and receipt handling.
- `apps/core-api/Dockerfile` and `Dockerfile.public-web` copy the pure shared
  `project_dependency_contracts.py` module into both retained Python transports.

Clients use `allowed_states`, `can_discard` and `can_edit_dependencies` from the
backend. They do not recreate cycle, role or completion policy. Missing
prerequisites are shown by retained ID and can only be removed by an explicit
reviewed change. No client automatically replays an unconfirmed mutation or
optimistically applies a historical receipt to a newer board. Source integration
is complete for this unit; runtime acceptance remains pending.
