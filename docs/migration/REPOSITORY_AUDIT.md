# Python-first migration baseline

Develop was inspected at `4690f5b4878013ce8160d445552f9811062464df`.
The isolated migration branch fast-forwards to draft #47 at
`c259bd1df4e81bbc3ef18f7cd2a3c9570a5148e8`. That head already contains
Develop and the Phase 06 registry from #46. Reusing its ancestry retains
review history, authorization checks and existing compatibility switches.
Draft #27 contains separate runtime work with outstanding lifecycle,
recovery and authorization gates. It is excluded. #28 is a requirements
proposal, and #25 overlaps earlier remediation already represented on Develop.

## Verification before local changes

| Commit  | GitHub Actions run                                                                   | Successful steps reviewed                                                                                                                              |
| ------- | ------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 4690f5b | [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47598687731) | X64 format, lint, types, units, production build and authenticated/responsive/accessibility browser suite. ARM64 format, lint, types, units and build. |
| 4690f5b | [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47598687738)    | Disposable migration replay, lint, pgTAP, database type generation and application type check.                                                         |
| c259bd1 | [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47598799961) | Both hosted architectures passed, including browser tests on X64.                                                                                      |
| c259bd1 | [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47598799989)    | Replay, lint, pgTAP, generated types and Python-to-disposable-Supabase Auth/RLS integration.                                                           |
| c259bd1 | [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47598799987)      | Pinned install, dependency check, compilation and unit tests. Local Python 3.13 reproduced 59 passing tests before edits.                              |

These runs apply to their listed commits. Hosted inbox journeys, screenshot
review, container verification and migration-head CI are separate gates.

## System and data boundaries

The pnpm/Turborepo workspace has a Next.js web app and contracts, shared,
UI and database packages. Cookie-aware route handlers call Supabase and its
RPCs. The optional server-only Python bridge authenticates the bearer with
Supabase Auth, then submits the same bearer to PostgREST. PostgreSQL filters
rows by the caller's RLS context. Profiles belong to Auth users, memberships
join users to workspaces, and organization workspaces reference organizations.
Invitation acceptance and role changes depend on database-side invariants.
Private avatars and audit history also depend on existing Storage and SQL
policies. The database CI owns replay and type generation.

The Phase 06 migration introduces catalog snapshots, model registry, free
accounts, free evidence and quota reservations. The TypeScript catalog,
registry, direct discovery and stream normalizer are candidate Python ports.
A zero-price catalog result alone grants no execution entitlement. No agent
worker or inference cutover is part of this checkpoint.

## Compatibility and rollback

| Web surface                                          | Current owner and boundary                                                                                 |
| ---------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| Health, readiness                                    | Existing Next.js probes. The Python service has independent private probes.                                |
| Profile read and update                              | Python bridge behind server configuration. User identity and returned record ID must agree.                |
| Workspaces list and create                           | Optional Python bridge. Reads filter active memberships. Creates use the existing atomic organization RPC. |
| Active workspace, members and settings               | Next.js and existing SQL authorization.                                                                    |
| Invitation create, resend, revoke, accept and reject | Next.js and existing SQL RPCs. Preserve token rotation, cooldown, expiry and membership checks.            |
| Avatar, auth callback and signout                    | Existing web, Auth and Storage boundaries.                                                                 |
| Model listing and internal catalog refresh           | TypeScript discovery and registry policy. Preserve authenticated workspace and internal access checks.     |

On validation, latency or authorization regression, disable Python writes on
the web first, then the service. Unset PYTHON_CORE_URL and restart the web
service to restore TypeScript reads. Check profile, workspace list and
organization creation using synthetic tenants. Inspect the durable result
before retrying an ambiguous mutation. This checkpoint adds no SQL migration.

## Phase impact

| Phase | Checklist scope                           | Migration status and dependency                                                            |
| ----- | ----------------------------------------- | ------------------------------------------------------------------------------------------ |
| 00    | Repository audit and product discovery    | Original audit complete. M01 rechecks Develop and pending drafts.                          |
| 01    | Technology and architecture decisions     | Original decisions complete. Python migration decisions extend ADRs 002, 004 and 006.      |
| 02    | Project foundation                        | Original foundation complete. Verify Python CI and contract changes on the migration head. |
| 03    | Supabase database foundation and security | Original DB foundation complete. Preserve SQL/RLS and replay the full chain.               |
| 04    | Authentication and workspace management   | Partial. Keep live email, recovery and invitations pending controlled hosted evidence.     |
| 05    | Application shell and design system       | Partial. Preserve shell and review browser artifacts and outstanding acceptance.           |
| 06    | Provider gateway                          | In progress on #46/#47. Python provider parity and verified execution remain open.         |
| 07    | Model registry and Model Hub              | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 08    | AI chat                                   | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 09    | Model comparison and AI routing           | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 10    | Agent runtime                             | Separate draft #27. Requires gateway, budgets, recovery and audit verification.            |
| 11    | Tool registry and approvals               | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 12    | Knowledge base and memory                 | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 13    | Multi-agent teams                         | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 14    | Workflow automation                       | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 15    | Productivity studios                      | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 16    | Creative media                            | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 17    | Local and hybrid AI                       | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 18    | Integrations and marketplace              | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 19    | Organization, analytics, and billing      | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 20    | Desktop and mobile clients                | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |
| 21    | Production readiness                      | Scheduled. Requires preceding product gates and phase-specific acceptance.                 |

## Migration checklist

- M01: Develop and #47 CI job steps checked. The migration head still needs hosted execution and review of browser artifacts.
- M02: Existing FastAPI factory, configuration checks, health/readiness and authenticated application reused. The new slice adds private version discovery, route-template logging, request IDs and a non-root container. Container execution and build remain hosted gates.
- M03: Checked-in OpenAPI and schema drift test added. A synthetic profile-read response is validated by both Python and the TypeScript consumer. Further operations require equivalent fixtures, error cases and consumer compatibility checks.
- M04 and M08: Opt-in profile and workspace operations inherited from #47. Public keys and caller tokens travel together to enforce RLS. Recheck disposable two-user integration before expanding to invitation, member or avatar operations.
- M05–M07: Existing TypeScript provider discovery remains the reference. Inference depends on verified free access, budgets and cancellation. Worker leases, durable replay, memory isolation and safe recovery require separate implementation and tests.
- M09: No measured requirement to extract Go/Rust services, add GPU dependencies or introduce native clients in this checkpoint.
- M10–M11: Cookie handling stays in the web app. Existing bridge validation, timeouts, redirect restrictions and write switches remain in place. Outstanding security work includes negative authorization tests for each new route and tenant-scoped retrieval before enabling memory.
- M12–M14: Hosted branch filters and Docker build verification added. Acceptance still requires hosted regression runs, security and performance evidence, rollback verification, review and owner approval.

The integrated tree contains 16 SQL migrations. The final two handle invitation
membership conflicts and the Phase 06 registry. Reuse both database suites in
supabase/tests/database. Local filesystem review also found tracked build caches
and documentation pairs that differ only by case. Use a case-sensitive checkout
until repository issue #38 is resolved.

### M05 discovery checkpoint

The opt-in Python direct Groq adapter lists account model metadata using a fixed
origin, bounded timeout and response size. The browser-facing response remains
validated by the direct catalog contract. Both service switches and the
operator credential are required. CI uses mocked provider transport. Live
entitlement, inference, streaming quota enforcement and the Phase 10 runtime
remain gated. See the private API README for switch order and rollback.

## Python provider gateway checkpoint

Checkpoint 02 is integrated at `0be496fe6122b858021f48f8299583f5e351db94`
with all four exact-head hosted workflows green, including the 16 dedicated
web-to-core discovery acceptance tests. See the
[checkpoint 03 candidate report](CHECKPOINT03_PROVIDER_GATEWAY.md) for follow-up status.
Checkpoint 03 adds provider-neutral contracts, a common discovery registry,
bounded text stream decoding and synthetic-only offline inference tests.
This is not a live execution grant or Phase 06 acceptance. Phase 04 hosted
Auth/email acceptance and Phase 05 release requirements remain open.

## Current accepted integration checkpoint — 2026-12-06

Develop `e6ee5b00f978eda1bfe4f2651cdb51d82e7048cd` is preserved, including
foundation PR #53. Reconciled PR #56, #57 and #59 were verified and then
fast-forwarded into the migration branch. The accepted migration head is
`54d6404a136b05b8dec1fa2cf094d951a7e44c27`, tree
`04e463172ccc80c79e531a4e88348ba922a1753a` (358 tracked paths).
See the updated [ownership matrix](CHECKPOINT05_BACKEND_PARITY.md) and
[verification report](VERIFICATION_REPORT.md). No new SQL migration was
needed for the workspace mutations, activity candidate or type repair.
The generated database type repair #60 and activity candidate #61 require
combined exact-head acceptance. Production, Phase 04 hosted inbox/Auth,
Phase 05 release, Model Hub application integration and later AI runtime
gates remain outstanding. PR #49 stays open and draft.

## Batch 02 · Units 158–170

The linked path inventory covers the changes since Unit 157. No new runtime or agent registry was introduced.

[AAI-02 and AAI-03 evidence](BATCH_02_OBJECTIVE_PLANNING.md) through `34b47520d7b337d80f120c4340e322697fda8aa9`. Source remains partial. No runtime acceptance, activation or deployment.

### Batch 02 · Unit 174 · AAI-02/03

Units 171–173 add opt-in interpretation for compound text, reviewed output suggestions and a digest-bound structural observation. The dedicated request consumes the objective. No automatic task launch, new telemetry dimensions or model authority. Resume with same-root continuation and semantic conflict review under 05/06 in docs/migration/BATCH_02_OBJECTIVE_PLANNING.md. Source remains 20/30. Runtime acceptance, activation and deployment remain separate.

273 tracked migration files. After 08600, stage 20261216008700_objective_interpretation_release.sql then 20261216008800_interpretation_structure.sql using the existing target history procedure. Neither applied here.

### Unit 183 · Batch 02 · AAI-02/03

21/30 source complete (70%). 05 now supports bounded local interpretation, conflict review and separately authorized work under the original graph budget. 06 remains partial. Resume at the hosted-root graph boundary and mixed media extraction. See docs/migration/BATCH_02_OBJECTIVE_PLANNING.md for the delivery ledger. No new monitoring payloads. Runtime acceptance, external activation and deployment remain separate.

277 tracked SQL files. After 08800, preserve target-specific history and stage 20261216008900_interpretation_graph_gate.sql, 20261216009000_interpretation_clarification.sql, 20261216009100_interpretation_review_state.sql and 20261216009200_interpretation_local_evidence.sql in order.
