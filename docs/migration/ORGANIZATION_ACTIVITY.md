# Organization activity candidate

The private GET /v1/organizations/{organization_id}/activity extends the
accepted workspace audit service. It shares the response models and
timestamp/ID keyset validation, and uses the caller's verified Supabase JWT.
The new default-off switch is PYTHON_ORG_ACTIVITY_READS_ENABLED.

- Require explicit timezone-aware from_created_at and to_created_at,
  covering at most 31 days. Bounds are inclusive start, exclusive end.
- Limit each page to 100 rows, with one extra row to compute the cursor.
- Optional exact workspace selection must be among the caller's active
  owner/admin workspaces in the requested organization.
- Optional category is a bounded literal event prefix; no arbitrary
  PostgREST expression or user-defined wildcard is accepted.
- The scope is derived from existing caller-RLS membership reads and
  rechecked before any results are returned. Organization identity is
  independently checked. Only minimized audit fields are selected.
- Bound aggregation to 100 authorized workspaces; request an explicit
  workspace for larger scopes. No truncation or silent fallback.

The current schema enforces one organization workspace with the
workspaces_one_org_workspace unique index. Preserve this invariant.
Synthetic tests exercise multiple authorized and unauthorized workspace
relations; real disposable database tests exercise two organizations,
owner/admin/member and removed-member boundaries, category and pagination.
Do not describe synthetic multi-workspace fixtures as actual database
support for multiple workspaces in one organization.

The combined candidate preserves the accepted dashboard API and UI (#63)
and adds a caller-bound Next.js activity route and dashboard control.
The browser must provide the selected workspace UUID, so the bridge can
independently reject mismatched events. The private API retains optional
workspace selection for its bounded aggregation contract. The existing
single-organization-workspace invariant is unchanged. The UI supports UTC
date filtering, category filtering, next-page cursors and accessible loading,
empty and restricted states. It never uses an admin client or retries with
another backend after failure. The bridge checks timestamp microseconds,
cursor ordering, event scope, category and metadata minimization.

The previous #66 X64 startup failed because port 55432 was in use;
Python and database tests passed independently. A failed-job retry was
requested. The combined candidate also requires fresh Python, application,
database and runner CI, including real browser-to-core route evidence.
No new migration, grant, service-role credential or hosted modification.
Rollback: disable PYTHON_ORG_ACTIVITY_READS_ENABLED on web and core; the
browser route returns 404, the new control is hidden, and accepted dashboard
and workspace activity paths remain available.
