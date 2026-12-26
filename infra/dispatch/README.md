# Local transactional dispatch outbox

The durable job transaction creates or replaces a small wake receipt in
private.dispatch_outbox. A new event UUID and per-claim random lease token
fence acknowledgement. Jobs remain exclusively owned by the existing
PostgreSQL queue, authorization, effect and lease logic. A relay never
executes a job, changes a job's state, or sends job IDs, actor IDs, prompts,
credentials or tenant information to Redis. Redis failure, duplicate hints,
relay restart, lease expiry, or an ambiguous acknowledgement do not authorize
a second execution. The existing polling workers remain authoritative.

## Source-only installation boundary

The SQL source is not an applied or generated migration. From a checkout
with the repository-approved Supabase CLI, run:

    python scripts/materialize_dispatch_migration.py

This creates the forward migration file using the CLI and copies the SQL
source. It does not apply any migration or check CI. Review the generated
migration, commit it in order and install it in the approved disposable
local database separately. Do not enable the relay before that schema is
present. No hosted database use is authorized.

## Optional Go relay

The standard-library Go relay uses exactly two service-only RPCs over a
fixed loopback HTTP origin, with a bounded worker-token file, no redirects,
no proxy, and a private Redis Unix socket. Use the existing Redis namespace
and enable the polling workers' Redis hints. Mount the local service-role
JWT file separately from the core, web, gateway and other workers. This is
a privileged local-only identity, not a hosted or narrowly scoped JWT.
The public and authenticated roles have no execution or table privileges.
Provision the secret file and socket directory with appropriate ownership
and permissions. Do not use a tunnel to any hosted database.

For Compose, add compose.dispatch.yaml to compose.yaml and
compose.coordination.yaml and explicitly select coordination and dispatch.
For Terraform, enable_coordination and enable_dispatch require an immutable
dispatch-worker image and worker_secret_files["dispatch-worker"]. Terraform
stores only the file path. No image build, service start, migration
application, or acceptance check is performed by this source delivery.

Rollback: stop the relay. Existing direct hints and durable polling continue.
Keep the forward schema in place until a separately reviewed removal
migration is authorized. Redis is disposable and must not be restored as a
source of job authority.
