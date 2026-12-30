# Workspace activity read candidate

## Ownership and scope

- Python: caller-scoped query orchestration, current role checks, response validation,
  bounded keyset pagination and explicit empty states.
- Next.js: browser session verification, request/response bridge, route and feature
  switch. No service-role credentials enter Python.
- PostgreSQL: immutable audit storage, tenant access and event producers. The
  existing audit RLS policy remains authoritative; there are no SQL or grant changes.

There was no existing user-facing audit API to replace. The new API returns
workspace events, including events of an organization's selected workspace.
Organization-wide aggregation across workspaces, dashboards and usage summaries
remain separate operations. Raw audit metadata is deliberately excluded because
it can contain invitee addresses or other private details.

## Contract

Private `GET /v1/workspaces/{workspace_id}/activity`; public same-origin
`GET /api/workspaces/{workspaceId}/activity`.

Query: `limit` (default 25, 1–100), optional paired `before_created_at` (ISO
timestamp with offset) and `before_id` (UUID). The response includes `events`
and `next_cursor` (null on the last page). Ordering is descending
`created_at,id`, with one lookahead record. Duplicate IDs, wrong workspace
scope, out-of-order or invalid upstream rows fail closed. An active owner/admin
is checked before and after the query; RLS protects the query itself.
No snapshot-consistent cross-page total is promised.

Both services require `PYTHON_ACTIVITY_READS_ENABLED=true`; default is false.
Disabled routes are not found; no legacy fallback or raw metadata endpoint is
introduced. Disable web then core and restart for rollback.

## Acceptance

Shared synthetic fixture and Python/TypeScript contract tests, disposable
two-account authorization including promotion/demotion/removal, cursor traversal,
and authenticated browser assertions for enabled and disabled paths. Application
CI requires a real private activity-route success log. All four exact-head
hosted checks must pass before integration. This candidate adds no migration,
dependency, inference, payment or production access.
