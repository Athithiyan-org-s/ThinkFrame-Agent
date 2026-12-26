# Workspace mutation parity

Candidate after Checkpoints 05 and 06 reconciliation. Preserve the existing
Next.js routes and use PostgreSQL authorization rather than recreating role
or name/slug business rules in Python.

| Operation          | Public contract                    | Private Python operation          | Database authority                                               |
| ------------------ | ---------------------------------- | --------------------------------- | ---------------------------------------------------------------- |
| Workspace settings | PATCH /api/workspaces/:id          | PATCH /v1/workspaces/:id          | Existing atomic update_workspace_settings RPC and audit triggers |
| Member role        | PATCH /api/workspaces/:id/members  | PATCH /v1/workspaces/:id/members  | Existing RLS, role guard and audit trigger                       |
| Member removal     | DELETE /api/workspaces/:id/members | DELETE /v1/workspaces/:id/members | Existing RLS, protected-owner guard and audit trigger            |

The caller's verified Supabase token and public key remain the only
production data credentials. The settings operation validates workspace
identity, reads its kind under RLS, and delegates normalized names and slug
to the existing SECURITY INVOKER function. Member writes are scoped by
both workspace and target user. Only a returned matching affected row is
success. Extra input fields cannot change identity or status. Zero-row
RLS-filtered writes are denied. Unknown transport or malformed success
responses are ambiguous; never retry via the legacy BFF. Reload the
authoritative state before a further mutation.

The new switch is `PYTHON_WORKSPACE_MUTATIONS_ENABLED=false` by default.
Enable it on web and private core only after acceptance; the core also
requires `PYTHON_CORE_WRITES_ENABLED=true`. A configured bridge failure
does not fall back. Roll back by disabling the new web switch first and
then the service switch; inspect durable data before retrying. The
existing profile and organization-create switches are unchanged.

## Acceptance

- Shared fixture: `packages/contracts/fixtures/workspace-mutations.json`.
- Python tests cover exact RPC payload, user scope, allowed fields,
  duplicate slugs, invalid requests, stale/invalid responses, denial,
  timeout and feature switches.
- Web tests cover response parity, session binding, explicit rollback,
  allowlisted errors and no retry/fallback.
- Disposable integration uses real caller tokens and invitation
  acceptance, settings rollback on duplicate slug, protected owners,
  member/admin privileges, role demotion with the old JWT, concurrent
  duplicate removal, and audit records. No new SQL or elevated grants.
- Browser CI exercises the existing two-account invitation lifecycle and
  settings update both with and without the Python bridge. Method-specific
  private route logs are required for settings PATCH, member PATCH and
  DELETE. Audit logs contain route templates, methods and status only.
- Full exact-head Python, application, database and runner CI are required.
  No claim of production cutover or hosted email acceptance.

Concurrent duplicate deletion is intentionally tested as one success and
one denial. It is not a proof of every possible concurrent authorization
change; broader mutation serialization and stale-write/version semantics
remain explicit follow-up review items. Existing SQL invariants and
retention behavior are preserved. No migration is applied to hosted data.
