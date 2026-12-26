# Backup, drain and recovery runbook

This runbook describes separately authorized operations against an identified
environment. The current implementation work does not run these procedures,
inspect production, install timers, transfer backups, stop services or restore a
database. Source implementation, runtime acceptance, external activation and
production deployment remain separate statuses.

The implementation is the existing encrypted backup tooling in
[`infra/backup`](../../infra/backup/README.md). PostgreSQL stays the durable
execution authority; Redis notifications and cached observations are not recovery
state. This procedure does not add a scheduler, recreate an authorization grant,
activate a model or switch a hosted provider.

## Recovery record and scope

Before an approved operation, identify the exact environment, immutable deployed
image set, target-specific applied migration inventory, current storage export,
private secret references and responsible operator. Record actual identities in
the protected operational record, not in public dashboards or repository files.
The backup context binds that record through its environment, recovery-point,
image, schema, migration-inventory and reconciliation references. The helper
labels these values as operator declarations; it cannot prove managed-platform
configuration or a cross-service transactional snapshot.

Record which result is intended:

| Intended result | Required separation |
| --- | --- |
| New encrypted backup | Read-only logical export, reviewed Storage snapshot when included, catalog published last. |
| Off-host copy | Exact ciphertext and catalog readback with a dedicated restricted archive credential. |
| Local retention | Concrete candidate plan, independently approved plan digest, fresh remote readback and durable intent. |
| Disposable recovery | Isolated exclusive database and fresh private object directory; no application consumers. |
| Application rollback | Previously reviewed immutable images compatible with the retained forward schema. |
| Production restoration | Separate owner-approved plan, control-plane/secret restoration, reconciliation and acceptance. |

No step may infer authorization for a later row in this table. Preserve the age
identity outside the backup host, with separately reviewed recovery access. Keep
archive access credentials distinct from database and application credentials.
Do not store private keys, passwords, JWTs, account identifiers or provider request
payloads in recovery notes, process command arguments or metrics.

## Closing admission and draining existing work

Use the deployment's existing maintenance and ingress controls to close new
mutations before attempting a coordinated database/Storage freeze. Include
Next.js BFF paths, explicitly retained compatibility paths, native API traffic,
Go HTTP/gRPC writes, direct Supabase RPC/Storage clients, signed callbacks,
webhooks and scheduled execution. A disabled frontend button or one core feature
flag is not proof that all write paths have stopped. Do not modify RLS, bypass
role checks or rewrite permission ledgers as a drain shortcut.

Preserve read-only operator access and the existing authenticated reconciliation
path while observing in-flight work. Stop new worker claims and new graph/schedule
admission through the existing service lifecycle. The durable Python worker's
stop event prevents subsequent claims; workflow, neural, speech and training
entrypoints install termination handlers. A currently executing handler is still
bounded by its stored deadline, authorization and lease. Keep its required
specialist, inference, neural, speech and training services available long enough
for approved completion or authenticated cancellation/reaping.

Review the deployed worker kind and current deadline before choosing the service
stop grace period. Default container stop timeouts do not establish that a neural
subprocess, a training process, a local GPU operation or an external request has
finished. Supply the environment's explicitly reviewed stop timeout when invoking
its existing Compose/service manager. Stop supervisors after their coordinators
have either settled or retained a conservative unresolved outcome. Do not launch
a replacement controller or specialist during this freeze.

The existing graph observations distinguish complete candidate counts from a
bounded detailed sample. Read
[`GRAPH_OBSERVABILITY.md`](GRAPH_OBSERVABILITY.md) before interpreting a quiet
dashboard. `unsettled_total` and the older-unsettled cohort are complete for their
retained-bound-graph scope; sampled node gauges can be truncated or unavailable.
Other durable work and erased-root provider reservations have their separate
pressure/accounting observations. No single sampled graph panel proves that all
work has drained. Unavailable telemetry is not zero work.

At the drain boundary retain the actual states of:

- Durable attempts, job deadlines, lease owners, execution fences and cancellation
  requests, including work that is still queued.
- Local prompt reservations and specialist handoffs, with complete actual usage
  receipts or conservative unresolved charges.
- Gemini quota reservations, independently received provider usage, zero-cost
  evidence and any ambiguous external effect. A token count is not an inference
  authorization or usage receipt.
- Media/source versions, per-chunk or per-interval checkpoints, private output
  receipts and the exact `process_release` state. A request timeout does not
  release an unresolved processing hold.
- Compute allocation intervals and replacement-fence occupancy. Cooperative
  allocations are not physical GPU utilization measurements.
- External-action destination, payload, credential revision, administrator/author
  decisions and authenticated action receipts. Uncertain dispatch is not a safe
  retry point.

A host interruption may prevent a fully settled drain. Preserve the unknown
outcome and reservation in the backup; record that the recovery point contains
unsettled work. Do not fabricate receipts, expire a lease manually to make a
screen green, refund unknown provider usage, or reassign an uncertain external
operation. Use the existing authenticated reconciliation contract when the
original outcome can be independently established.

Once the agreed work boundary is recorded, freeze object changes and create the
operator-controlled logical Storage export. Include the same database recovery
point and all required private buckets. Never assume a live directory copy is
consistent with a later `pg_dump`. PostgreSQL's consistent logical snapshot does
not automatically synchronize managed Storage object versions.

## Backup publication and archival evidence

The backup service uses a least-privilege PostgreSQL login over verified TLS and
streams directly into age. The encrypted artifact and filesystem snapshots must
fit the source bounds and the host's approved storage capacity. Inspecting or
expanding those operational limits is a separate environment decision; source
bounds do not create a paid storage resource.

Treat only the catalog as an artifact-set completion marker. Record its
independently protected digest and declared coverage. A database-only backup
cannot stand in for a full private-bucket recovery point. A legacy media-only
export remains accurately labeled. Unknown or unsupported bucket contents fail
capture; they are not silently excluded from a supposedly complete set.

The archive timer copies exact catalog members, verifies all remote ciphertext
bytes and publishes the remote catalog last. Historical `.archive.json` receipts
are retained. A later timer can rely on those historical receipts to continue
new sets within a bounded batch; this is not a continuous remote-integrity scan.
The local retention command performs its own fresh full readback before deleting
any reviewed local member.

Do not confuse local timer freshness, a successful upload response, independent
hash custody, later remote durability and successful isolated restoration. Each
is separate evidence. Archive retention, object locking, server-side access
controls and external billing remain separately configured by the owner. The
scripts never delete remote objects, provision an archive service or claim a
provider's durability guarantee.

## Interrupted publication and retention

An interrupted backup can leave orphan ciphertext, temporary encrypted files or
a hidden Storage receipt. These are not complete sets. Keep them quarantined;
new attempts use different immutable names. Do not infer missing catalog fields
or use one object's timestamp to manufacture a recovery point.

An interrupted retrieval may have exact published ciphertext members without its
local catalog. Repeat only the same approved catalog retrieval in its dedicated
private directory. Matching published members can be reused; mismatches and
unexpected files stop the operation. Decryption and database restore are separate
commands and are never triggered by retrieval.

Retention planning is read-only. Its policy preserves a minimum separately for
each environment/service/bucket-coverage scope, then bounds both deletion count
and bytes. Review the exact catalogs selected, the age cutoff, current incident
holds, rollback needs and post-backup erasure obligations before approving the
plan digest. No generic sample policy is a legal or enterprise retention rule.

A durable retention intent precedes the first local unlink. If interrupted,
backup and archive operations in that directory refuse to proceed until the same
plan is explicitly reconciled. On resume, already absent reviewed files are
accepted, remaining files must match their reviewed digests, and the full remote
copy is read again. The completion receipt is published only after all reviewed
local members are removed. Preserve intent and audit records when the remote is
unavailable. Never remove an intent, replace the plan or overwrite a changed
artifact to bypass this boundary. Legacy/unsealed files and archive receipt
history require their own explicitly reviewed lifecycle.

## Isolated restore sequence

1. Select the exact catalog and ciphertext hashes from independently protected
   records. Establish current deletion, retention, credential-revocation and
   authorization constraints before making historical private bytes available.
   A historical backup must not silently resurrect erased prompts or deleted
   private objects into an application. If current erasure obligations cannot be
   established, keep recovery quarantined and do not activate it.
2. Provision a separate local cluster/database with the required extension
   binaries and controlled roles, storage quota, memory limits and denied external
   egress. Keep all application clients, callback receivers, workers, schedulers,
   model services and Redis wakeup consumers disconnected. Do not reuse production
   connection settings or secrets. Confirm the loopback port is not a tunnel.
3. If necessary, retrieve exact ciphertext to the dedicated private destination.
   Retrieval checks the catalog/hash binding and never decrypts or activates.
4. Run the disposable database helper only under its separate authorization,
   exact loopback confirmation and independent dump hash. It refuses a nonempty
   or shared target and omits original ownership/ACL installation. A successful
   transaction produces a private `.recovery.json` receipt; failure does not
   authorize another restore attempt into the possibly changed target.
5. Recover private Storage into a new isolated directory with the separately
   approved media hash and matching database digest. Accept only a last-published
   `RECOVERED` receipt after all per-object hashes and age authentication succeed.
   A v1 archive covers only `thinkframe-media`; v2 retains exact bucket coverage.
   Do not upload recovered objects into an existing live bucket.
6. Restore the managed control plane, ownership, RLS/role grants, Auth/Vault key
   material, secrets, service identities and storage policies only through their
   separately reviewed recovery plan. The disposable helpers do not perform
   these operations and their success does not demonstrate that they are ready.
7. Through separately authorized acceptance, reconcile references, erasure
   tombstones, memberships, source versions, deployment/artifact registrations,
   credential revisions, authorizations, receipts and unresolved reservations.
   Preserve exact original request identities. Do not reconstruct erased prompt
   payloads, create fresh grants from an old graph or replay uncertain Gemini or
   external-action requests.
8. Keep recovered consumers inactive until the owner approves the concrete
   reconciled environment and its runtime acceptance evidence. Start only the
   reviewed image/configuration set, with model and external execution gates still
   governed by their independent activation decisions.

The initial empty-database inspection cannot prevent a separately privileged
client from connecting afterward; isolation and exclusive target control are
mandatory throughout the operation. Logical archive SQL and extension behavior
execute in that disposable server, so server-side quotas and denied egress remain
necessary even though the restore client has process bounds. Keep plaintext on
encrypted private storage. Normal helper cleanup does not certify secure physical
erasure after hard kills, snapshots or filesystem recovery.

## Forward schema and immutable-image rollback

An application rollback selects a previously reviewed immutable image set that
supports the actual retained schema and RPC contracts. Capture the affected flags,
registered artifact identities and service dependencies before choosing images.
Drain as above before replacing coordinators or worker processes. Preserve
PostgreSQL history, leases, attempts, receipts and conservative reservations; a
new image does not grant permission to resume an old external effect.

Never rename either historical `20261214066000` migration, reuse the reserved
staging identity for another purpose, skip a target's recorded migrations or
reverse an applied migration automatically. Use the existing history-aware
staging and reconciliation procedure when an explicitly authorized recovery
requires forward schema work. The source-only continuation has not applied any
of these migrations.

Restore the Go/gRPC mTLS and fixed-origin client boundaries, Rust isolation,
private worker service identities and registered CPU/GPU deployment contracts
from reviewed configuration. Keep the official Next.js frontend and any
explicitly selected compatibility service aligned with their matching backend
contracts. Do not re-enable an unavailable capability to make a rollback look
complete. Model activation, promotion, rollback and retirement remain
operator-controlled; no artifact download or activation belongs in this runbook.

Redis can be rebuilt for coordination after the durable state is reconciled. Do
not use cached readiness, lost wakeups or queue contents as proof of authorization,
settlement or a need to replay. Independently authorized PostgreSQL work remains
the source of truth.

## Evidence and remaining acceptance

The source now defines encrypted cataloged backups, all retained private-bucket
snapshot formats, exact off-host readback/retrieval, explicit local retention,
durable interruption records and bounded disposable recovery. No operational
success is claimed. Environment provisioning, actual credentials, managed export
consistency, recovery-key custody, current erasure evidence, external archive
retention, restore acceptance, service draining and production activation still
require their own independently authorized operational evidence.

### Local recovery-status projection — 2026-12-15

Extend `infra/backup/backup_catalog.py` with an operator-invoked `recovery-status DIRECTORY [--limit 1..128] [--approved-sha256 DIGEST]` command. It reads the existing bounded catalog inventory under the catalog lock, distinguishes immutable catalog evidence, local member presence/size, invalid catalogs, unsealed ciphertext, incomplete temporary entries, historical archive receipts and interrupted retention intents. Optional exact digest selection measures only the selected local ciphertext and reports nonzero exit on missing/failed verification. No network, decryption, database access, restore, deletion, retention replay or service activation. The report labels source context operator-declared, never treats size checks as integrity proof or historical receipts as current remote durability, and leaves recovery approval and managed-platform acceptance separate. Scope: Phase 21 / AAI-09 / operational source; broad source and runtime acceptance remain open. `infra/backup/README.md`, `docs/operations/BACKUP_RECOVERY_RUNBOOK.md` and `docs/migration/BACKUP_RECOVERY_SOURCE.md` document the existing catalog extension. No command, backup, restore, migration or validation was executed.
