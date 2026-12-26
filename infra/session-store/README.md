# Distributed Python web sessions

The default local preview and explicitly selected SQLite stores remain unchanged.
For replicas sharing one HTTPS public origin, use the optional PostgreSQL store.
It is independent of the Supabase application database and must not use its
service-role key, schema owner, or privileged connection.

An operator provisions a dedicated database with verified TLS, installs
`schema.sql` once as its administrative owner, and creates a restricted
INHERIT login named `thinkframe_session_login` (or a suffixed login of that
form) with membership in `thinkframe_session_client`. Restrict network access
to the Python web hosts, remove unnecessary database privileges, and keep the
administrative connection outside the application. Use a different database
and credentials for each trust boundary.

Supply the web process only with:

- `PYTHON_WEB_HTTPS_ENABLED=true` and its existing canonical HTTPS web and Supabase origins.
- `PYTHON_WEB_SESSION_POSTGRES_DSN`: dedicated login connection URI with no query or fragment.
- `PYTHON_WEB_SESSION_KEY`: shared, privately generated 256-bit hex key.
- `PYTHON_WEB_SESSION_POSTGRES_CA_FILE`: optional trusted CA file; certificate and hostname verification are mandatory.

Do not configure either SQLite path at the same time. All replicas must use the
same canonical origins and key, synchronized clocks, and a single authoritative
writable PostgreSQL primary. A key mismatch fails startup. Session expiry is
bounded; refresh uses a committed pending marker and fenced compare-and-swap.
An interrupted or ambiguous refresh is never replayed. A lost storage
connection fails closed, without silently switching backend. A fresh login is
required when changing storage or keys. Do not restore stale session snapshots
or fail over to a replica missing acknowledged writes; invalidate sessions and
rotate the session key after such an incident. The database contains encrypted
authentication material and still requires private backups, retention and access
controls. Expired records and leases are pruned during admissions.

No provisioning, database application, service activation, or runtime
verification is implied by these source files.
