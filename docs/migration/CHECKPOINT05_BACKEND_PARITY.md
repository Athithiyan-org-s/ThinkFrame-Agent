# Checkpoint 05: backend ownership and read parity

Candidate slice, 2026-12-06. Reuse the existing FastAPI service and
PostgreSQL authorization. Do not migrate browser sessions, cookies,
frontend rendering or SQL invariants merely to change the language mix.

## Ownership matrix (2026-12-06)

| Operation                                   | Owner and migration status                                                                                 |
| ------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| Profile / preferences                       | Python bridge implemented and verified; Next.js owns Auth/session/forms                                    |
| Workspace list / organization create        | Python bridge verified; existing PostgreSQL creation RPC                                                   |
| Workspace and organization detail           | Python read bridge integrated (#56), opt-in; RLS authoritative                                             |
| Membership list and role evaluation         | Python read bridge integrated (#56), opt-in; RLS authoritative                                             |
| Workspace settings and member mutations     | Python orchestration integrated (#59), default-off; SQL RPC/RLS/guards                                     |
| Workspace / organization-workspace activity | Python integrated (#61), default-off; no raw metadata                                                      |
| Dashboard summary                           | Python API/BFF/UI integrated (#63), scoped counts and recent activity, default-off                         |
| Organization-wide activity                  | Python API/BFF/UI candidate (#66), scoped activity; combined acceptance pending                            |
| Scoped usage summaries                      | Pending; PostgreSQL durable accounting retained                                                            |
| Provider catalog and streaming              | Python discovery, stream and policy foundations integrated; actual execution disabled                      |
| Model Hub                                   | Read-only Python domain integrated (#57); trusted registry transport, HTTP/BFF/UI pending                  |
| Usage accounting                            | PostgreSQL quota lifecycle and Python coordination integrated (#55); receipt verification/recovery pending |
| Invitations and avatar lifecycle            | Intentionally retained in Next.js, Auth, Storage and SQL; preserve #53                                     |
| Browser sessions, cookies, active workspace | Intentionally retained in Next.js                                                                          |
| AI chat, agent runtime, tools and memory    | Pending; historical #27 reviewed but excluded from integration                                             |

## First implementation slice

Add private workspace detail and member-list reads to the existing
`workspaces.py` module and FastAPI application. Preserve the public
response keys and existing 404/403/500 domain errors. Unexpected or
inconsistent upstream data fails closed. The member list checks the
caller is an active owner/admin, validates all returned workspace
identities, rejects duplicates and incomplete lists, and checks the
returned actor still has an active owner/admin role.

No new credentials, schema, grants, dependencies or execution endpoint.
Only the caller's verified Supabase token and existing public key reach
the Data API. The list is bounded to 1000 records; larger or truncated
results fail rather than silently returning incomplete membership data.

## Acceptance and rollback

- Shared fixture: `packages/contracts/fixtures/workspace-reads.json`.
- Python route and negative authorization tests exercise injected transport.
- TypeScript bridge tests exercise real route handlers, explicit rollback,
  identity mismatches, errors and no silent fallback.
- Disposable database integration tests exercise two real caller tokens.
- Browser parity tests run against both web paths; CI requires private
  route-template success logs to prove Python handling.
- OpenAPI drift, Python, application, database and runner CI must pass on
  the exact candidate head before integration.

Enable `PYTHON_WORKSPACE_READS_ENABLED=true` on both private core and web
only after acceptance. Set the private web `PYTHON_CORE_URL`; a failed or
misconfigured enabled bridge never retries through legacy TypeScript.
To roll back, disable the flag on the web, then on the core, and restart
the services. Existing profile/list/write switches are unchanged.

Develop's merged #53 foundation is preserved in the reconciled migration.
PR #50 remains independent. Checkpoints 03–06 and the workspace mutation
slice are integrated; live-execution gates remain closed. Activity, dashboard,
registry application integration, chat, agent runtime and durable workers
require further acceptance. Phase 04 hosted email/Auth and Phase 05 release
gates remain open.

## Reconciliation candidate: Develop foundation

The prior exact-head candidate `45419aa8fc732ff8186f8a9a8d7d2ca0a6f32cc4`
passed all four workflows, including 289 Python tests, real disposable
Auth/RLS and browser bridge evidence:

- [Python](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47614349912)
- [Application](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47614349846)
- [Database](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47614349861)
- [Runner](https://github.com/Athithiyan-org-s/AI-Agent/actions/runs/47614349899)

Develop `e6ee5b00f978eda1bfe4f2651cdb51d82e7048cd` was merged into the
candidate without rewriting either history. PR #53's avatar lifecycle, help, shell,
workspace forms, generated types and acceptance tests are preserved. The
three overlapping files are resolved by retaining both environment flag
sets, both CI test paths and the deterministic avatar race barrier with
the durable reservation/cleanup tests. Avatar migration 20261206050149
precedes quota lifecycle 20261206051900 during disposable replay.
The combined head passed all four exact-head checks and was integrated.
No hosted migration, deployment or Python cutover is approved.

## Subsequent workspace mutation slice

See [workspace mutation parity](WORKSPACE_MUTATIONS.md) for the next
slice, using the existing RPC, RLS and protected-owner guards. PR #59
passed all four exact-head checks at `54d6404a136b05b8dec1fa2cf094d951a7e44c27`
and was integrated only into the migration branch. Its production switch
remains default-off. See [activity reads](WORKSPACE_ACTIVITY.md) for the
next candidate.
