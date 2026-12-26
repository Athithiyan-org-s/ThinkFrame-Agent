# Dashboard summary candidate

PR #63 preserves the recovered caller-scoped domain from Git tree
`d982f559901687367adc8d04a1a139b879ce174d`. The original hosted Python
run 47623750522 passed 406 tests but failed Docker context packaging.
The allowlist now includes dashboard.py. This follow-up adds private API,
shared contract and server-rendered UI integration; fresh CI is required.

| Responsibility                            | Owner / boundary                                                       |
| ----------------------------------------- | ---------------------------------------------------------------------- |
| Active workspace cookie and session       | Next.js BFF, unchanged                                                 |
| Workspace and organization summary        | Python, verified caller JWT and existing RLS                           |
| Active member count                       | Python, owner/admin only, exact count with one projected row           |
| Recent activity                           | Existing Python activity service, owner/admin only, at most ten events |
| Membership, constraints and authorization | PostgreSQL and existing RLS                                            |
| Model catalog and usage                   | Pending scoped integration; no invented statistics                     |

The domain takes an explicit workspace UUID or no selection. A missing
selection reports visible workspace count without choosing another tenant.
A foreign selection is denied. Null workspace relations do not count as
visible. Non-administrators receive null for restricted statistics, not
zero. A known empty activity page is distinct from unavailable activity.
The service uses the existing caller-scoped workspace and activity readers.
It rechecks authorization before returning data. This is not a transactional
snapshot. No new grants, SQL, credentials, dependencies or production actions.

The private GET /v1/dashboard/summary validates the caller and rejects
unknown or duplicate query parameters, foreign selections and stale roles.
The total upstream deadline is ten seconds. The Next.js server component
uses a caller-bound session and the active workspace cookie or a bounded
membership selection. Enabled bridge failures produce the existing dashboard
error alert, never a second implementation's statistics. The separate
profile read and browser authentication remain unchanged.

The shared dashboard-summary fixture covers owner, member and empty
responses. The candidate includes negative private API and bridge tests,
real disposable two-account API checks, dashboard rendering tests,
browser workspace switching and responsive/accessibility CI with the
Python switch enabled. Existing root loading state remains in place.
The OpenAPI addition is generated using a local FastAPI/Pydantic schema
projection; the pinned runtime's contract equality check remains mandatory.

Rollback: disable PYTHON_DASHBOARD_READS_ENABLED on web first, then core.
The old dashboard remains intact and no schema or persistent data changes
are required. No claims of model execution, organization-wide activity
aggregation or settled usage acceptance.
