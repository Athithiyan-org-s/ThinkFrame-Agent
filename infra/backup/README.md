# Encrypted backup and recovery boundary

These are source definitions for separately authorized operation. No backup,
restore, archive transfer, database validation or service activation was
performed while implementing them. Runtime acceptance and deployment remain
pending. The existing `pg_dump`, age and rclone tools are retained; the Python
standard-library helper supplies their bounded orchestration and local catalog.

A completed logical database backup is not a complete Supabase managed-platform
backup. Auth configuration, Vault key material, service identities, external
credentials, managed Storage exports, project settings and original database
ownership/grants need their own approved recovery procedures. The catalog
always records `managed_platform_complete: false`. A declared recovery point
or image digest is operator-supplied evidence, not a claim that this helper
inspected the hosted control plane.

## Completion, custody and process boundaries

The three existing shell entrypoints remain available. Install their sibling
`backup_catalog.py` and `media_snapshot.py` at the same trusted, operator-owned
location. The helpers require Linux Python 3.13 and the existing `/usr/bin`
executables: `pg_dump`, `pg_restore`, `psql`, `age` and, for archive operations,
`rclone`. Run as a dedicated unprivileged account. Backups, catalogs, plans,
receipts, password files and decryption identities must be regular, singly
linked files owned by that account with no group/other access. Directories must
be canonical absolute paths, private to that account; symlink paths are refused.
Keep a recovery copy of the age identity outside the backup host and outside its
archive credentials. Encryption keys never belong in source, catalogs or logs.
Recovery accepts bounded native age identity files; interactive encrypted keys
and executable identity plugins are unavailable on this path.

Each new artifact set uses the existing `thinkframe-SERVICE-TIMESTAMP` basename:

- `.dump.age` contains the encrypted custom-format logical dump.
- `.media.age`, when supplied, contains the encrypted offline Storage snapshot.
- `.catalog.json` contains the exact ciphertext filenames, sizes and SHA-256
  digests, bucket coverage/counts and reviewed environment/recovery metadata.
- `.archive.json` records the first complete ciphertext readback for the exact
  catalog and archive destination. It is historical evidence, not continuous
  remote monitoring.

The catalog is published last, exclusively and with file/directory sync. Its
absence means the set is incomplete even if one or both encrypted artifacts
exist. A crash can leave orphan ciphertext or temporary files; automatic
replication and retention never enroll or erase these. Existing unsealed dumps
and v1 media archives remain preserved and readable through the restore helpers.
They require their existing separately protected hashes and explicit operator
handling; they are not silently relabeled as a newly cataloged recovery point.

Capture each printed catalog digest in an independently protected operational
record. The catalog's canonical bytes are ASCII JSON with sorted keys, compact
separators and one trailing newline. SHA-256 detects a changed artifact when its
expected hash comes from that separate record. Age and a local JSON catalog do
not, by themselves, establish the original operator's identity or an independent
signature. Restrict catalog custody and retain approved recovery records outside
the backup host.

The orchestration deadline is 6,600 seconds. Child processes have separate
process groups, parent-death termination, a 4 GiB address-space ceiling, bounded
open files, no core dumps and bounded regular-file output. Errors or termination
kill and reap the active group. The systemd units add control-group termination,
a two-hour service limit, resident-memory/task limits and private credentials.
The Go heap target is advisory; the address-space and service limits are distinct
hard boundaries. A hard kill
can still leave files on disk. Never infer a completed set or successful restore
from process disappearance or an orphan file.

## Creating a cataloged database backup

`create-encrypted-pg-backup.sh` keeps its three arguments: approved PostgreSQL
service name, existing private output directory and public age recipient. Supply
these file-backed environment references:

| Variable | Required content |
| --- | --- |
| `PGSERVICEFILE` | Private libpq service file containing the selected named service. |
| `PGPASSFILE` | Private libpq password file for the least-privilege backup identity. |
| `THINKFRAME_BACKUP_CONTEXT_FILE` | Private JSON context reviewed for this recovery point. |
| `THINKFRAME_STORAGE_SNAPSHOT_DIR` | Optional frozen export containing all three private bucket directories. |
| `THINKFRAME_MEDIA_SNAPSHOT_DIR` | Compatibility alternative containing only the `thinkframe-media` logical tree. |

The two snapshot variables are mutually exclusive. The selected PostgreSQL
service must name `host`, `dbname`, `user` and an absolute `sslrootcert`. The
backup path requires `sslmode=verify-full`; an omitted mode is forced to that
value. Client certificate/key paths are supported when explicitly configured.
Inline passwords, service recursion, arbitrary connection options and other
unreviewed service keys are refused. Environment-supplied libpq, proxy, loader,
cloud and credential overrides are not passed to children. GSS encryption is
disabled on this path so it cannot bypass the required TLS certificate check.
The session is read-only with bounded connection, lock and statement times.

The context JSON contains exactly the following fields; operators supply actual
values rather than placeholders:

| Field | Contract |
| --- | --- |
| `environment` | Non-sensitive environment label, 1–64 letters, digits, `_` or `-`. |
| `recovery_point` | Reviewed recovery-point reference using the same label grammar. |
| `schema_revision` | Actual target's recorded 14-digit migration revision. |
| `migration_inventory_sha256` | Digest of that target's independently retained migration inventory. |
| `migration_reconciliation_reference` | Reference to the reviewed migration-history reconciliation record. |
| `images` | 1–32 service labels mapped to actual `sha256:` image digests. |
| `write_freeze_reference` | Reference to the operator's recovery consistency/drain record. |
| `storage_snapshot` | Frozen export reference, or JSON `null` for a database-only set. |

These fields are explicitly labeled `operator_declared` in the catalog. They
must be updated by the authorized recovery procedure. Do not use the repository's
last SQL filename as proof of a target's applied schema. Preserve the historical
66000 identities and the target-specific staging/reconciliation procedure in
[`MIGRATION_66000_RECONCILIATION.md`](../../docs/migration/MIGRATION_66000_RECONCILIATION.md).
This helper neither renames migrations nor applies them.

The dump streams directly into age; plaintext database dumps are not written
on the backup host. A database ciphertext is capped at 32 GiB. Exceeding a bound
fails the set rather than truncating it into a completed catalog. The dedicated
filesystem must have enough capacity for the whole selected set and incomplete
attempts; source bounds are not a replacement for host storage quotas.

## Private Storage snapshot coverage

For full current private-bucket coverage, the frozen export root must contain
exactly these directories, including an empty directory for an empty bucket:

| Bucket | Logical key boundary | Per-object ceiling |
| --- | --- | --- |
| `thinkframe-media` | Workspace UUID / actor UUID / file UUID with the original approved extension. | 32 MiB |
| `workspace-files` | Workspace UUID / actor UUID / bounded safe nested object key. | 25 MiB |
| `profile-avatars` | Actor UUID / bounded safe object key. | 2 MiB |

The media grammar includes PNG, JPG, WebP, BMP, WAV, MP3, AIFF, MP4, WebM, MOV,
MKV, FLAC, OGG, M4A, SRT and VTT. Storage recovery preserves the bytes and logical
names; it does not reinterpret an object as an approved model, caption or neural
receipt. Source-linked artifacts and caption/job ledgers inside PostgreSQL remain
subject to their original access, retention and erasure rules after a separately
approved restoration.

Version 2 encrypts bucket coverage, exact UTF-8 names, object lengths, per-object
SHA-256 digests and the paired database ciphertext digest. The entire snapshot is
bounded to 20,000 objects, 40,000 logical directories and 128 GiB of source bytes.
Names reject traversal, control characters, backslashes, oversized segments and
unsupported scope prefixes. Symlinks, hard links, nonregular files and cross-
filesystem entries are refused. Export objects and directories must deny access
to other users and group writes; a restricted backup group may retain read and
directory traversal access. Pre/post inventories and per-file descriptor
checks detect source changes during capture; the helper does not silently skip a
changed or unsupported object.

Supply a separately frozen, read-only logical export with object writes quiesced
at the agreed database recovery point. Do not use an active store or a provider's
internal on-disk layout. Stable filesystem metadata cannot prove that database
metadata and remote object bytes came from one transaction. That consistency
boundary remains the responsibility of the approved export/drain procedure.

`THINKFRAME_MEDIA_SNAPSHOT_DIR` remains a supported compatibility path. Its v2
catalog explicitly lists only `thinkframe-media`, so absence of the other private
buckets is visible. A database-only set lists no Storage coverage.

## Off-host archive and retrieval

The existing archive service invokes `replicate-encrypted.sh`. Its private rclone
configuration must contain only the `archive` remote and use a concrete supported
transport:

- S3-compatible storage with explicit file-backed access credentials and HTTPS
  endpoint validation when an endpoint is supplied. Ambient cloud credentials
  and disabled certificate checks are refused.
- SFTP with a restricted account, explicit private `known_hosts_file`, an explicit
  key file or stored password, and `disable_hashcheck=true`. External SSH/server
  commands and ambient SSH-agent access are refused. Ciphertext verification uses
  readback, so no remote shell checksum command is required.

`THINKFRAME_ARCHIVE_PREFIX` selects the existing restricted destination label.
Give the archive identity only the required object read/create/list permissions;
remote delete is not used. Independently configure storage retention, legal holds,
versioning or object locking when the owner requires them. This source neither
creates a paid storage service nor invents an off-host retention period.

For each unrecorded catalog, replication copies its exact ciphertext objects with
rclone's immutable behavior, hashes the complete remote bytes, then publishes and
reads back the catalog last. It records completion only after every byte and size
matches. A matching historical receipt avoids re-transferring old sets on every
timer invocation. A run prioritizes the newest unrecorded sets, handles at most
eight by default, and returns a failure status when an older backlog remains. An
operator-invoked `replicate --maximum-sets` can select 1–32 sets within the same
wall deadline. No partial readback is reported as success.

A local archive receipt does not prove later remote durability or restorability.
Retention performs fresh full readback. Changing the archive destination does not
silently reinterpret old receipts; use an explicitly reviewed archive-migration
procedure and separate private catalog location.

For separately authorized recovery from an archive, `backup_catalog.py retrieve`
accepts a private catalog, its independently approved SHA-256 and a dedicated
private destination. It verifies the remote catalog, downloads exact ciphertext
with size/hash bounds, and publishes the local catalog last. The destination may
contain only this same set and its lock. Repeating an interrupted retrieval can
reuse only exact matching published artifacts; it never overwrites changed bytes.
It performs no decryption, bucket upload or database activation.

```bash
python3 -I backup_catalog.py retrieve "$PRIVATE_CATALOG" \
  --approved-sha256 "$APPROVED_CATALOG_HASH" --destination "$PRIVATE_RECOVERY_DIRECTORY"
```

The command above is an invocation example for later explicit authorization; it
was not executed during source implementation.

## Reviewed local retention

There is no automatic deletion timer. A private policy file contains exactly
`minimum_age_days` (1–36,500), `minimum_sets_per_scope` (1–2,048),
`maximum_remove_sets` (1–32) and `maximum_remove_bytes` (1–1 TiB). The owner chooses
these values for the actual environment. No default commercial or legal retention
rule is supplied.

A scope is the exact environment, PostgreSQL service and Storage bucket coverage.
A database-only set cannot replace a full-bucket set for the retained minimum.
`retention-plan` records the complete catalog inventory, policy, destination
binding, selected immutable catalogs, exact bytes and a 24-hour approval window.
It checks local artifacts but makes no network call and deletes nothing. Approve
its canonical SHA-256 only after reviewing the concrete candidates and required
recovery points. `retention-apply` requires that exact digest and rechecks the
inventory, minimums, local hashes and complete remote ciphertext/catalog readback.

```bash
python3 -I backup_catalog.py retention-plan "$PRIVATE_BACKUP_DIRECTORY" \
  --policy "$PRIVATE_APPROVED_POLICY" --output "$PRIVATE_REVIEW_PLAN"
# Separate owner review and approval of the printed plan digest precedes apply.
python3 -I backup_catalog.py retention-apply "$PRIVATE_BACKUP_DIRECTORY" \
  --plan "$PRIVATE_REVIEW_PLAN" --approved-sha256 "$APPROVED_RETENTION_PLAN_HASH"
```

Before the first unlink, a durable intent records the exact plan. Each deletion
is limited to the catalog's reviewed filenames and matching digests; catalogs
are removed after their ciphertext objects. The completion receipt retains set
and catalog identities. Remote objects, archive receipts, unknown files, legacy
unsealed backups and incomplete sets are never deleted by this path.

An interruption after intent creation blocks new backup/archive/retention plans
in that directory. Explicitly repeat the same approved plan to finish; the helper
re-reads remote bytes and permits only already absent or still exact local files.
It does not substitute a new plan when the old approval window expires during
recovery. Preserve the intent and review records if remote bytes become
unavailable. Do not remove the intent to bypass the reconciliation boundary.

## Disposable database and Storage recovery

`restore-disposable-pg-backup.sh` retains its eight positional arguments and
requires the exact `RESTORE-127.0.0.1:PORT/DATABASE` confirmation, the independently
recorded dump ciphertext SHA-256, private age identity and private temporary root.
Only loopback ports 1024–65535 and names beginning `thinkframe_restore_` with the
bounded suffix are accepted. The helper scrubs libpq defaults and fixes the host;
it never follows the backup service's DSN. A loopback port could still be a tunnel:
the operator must establish that it reaches the authorized isolated cluster.

Provision the empty exclusive disposable database, required roles and extension
binaries separately, with no other clients and with server disk/memory/network
limits. The encrypted input is privately copied and hash checked before
decryption. Plaintext custom archives are capped at 64 GiB; archive TOC output is
bounded. The helper refuses nonempty/shared databases, restores in one transaction
without create, clean, ownership or ACL changes, and records a private recovery
receipt only after successful completion. Transaction failure or receipt-write
failure does not authorize a replay; quarantine and independently inspect the
selected disposable target through the separately approved acceptance procedure.
Database-side expansion and extension behavior need the disposable server's own
resource and egress limits.

For offline Storage recovery, the original command remains available:

```bash
python3 -I media_snapshot.py --dump-sha256 "$APPROVED_DUMP_HASH" unpack \
  --archive "$MEDIA_CIPHERTEXT" --media-sha256 "$APPROVED_MEDIA_HASH" \
  --identity "$PRIVATE_AGE_KEY_PATH" --destination "$DISPOSABLE_DIRECTORY" --confirm-disposable
```

Both v1 and v2 archives recover into a new private directory. Each object digest
and the encrypted database binding must match; only a directory containing its
last-published `RECOVERED` receipt is complete. No object is uploaded or restored
into an existing bucket. An error leaves partial plaintext quarantined in that
fresh directory, without a completion receipt. Normal database helper exit
removes its private scratch files, but hard kills, snapshots and recoverable
filesystem blocks may retain bytes. Use encrypted private storage and an approved
secure-disposal procedure. Neither helper restores original grants, service
credentials, Vault decryptability, hosted control-plane settings or production
execution permissions.

## Existing timer visibility and recovery runbook

The optional freshness drop-ins and `thinkframe-backup-status.conf` still use only
empty marker files in a separate private status directory. Core metrics do not
receive backups, catalogs, bucket paths, credentials or keys. Install the rules
and selected drop-ins only through separately authorized operations. The archive
completion marker now means all current catalogs have historical verified
readback receipts at the configured destination, with this invocation completing
any newly selected readbacks; it does not attest continuing remote durability.
The backup and archive markers remain separate so an idle archive cannot hide a
stale database backup. Missing, failed, stale and overdue states remain visible.

Follow [`BACKUP_RECOVERY_RUNBOOK.md`](../../docs/operations/BACKUP_RECOVERY_RUNBOOK.md)
for write admission closure, worker draining, uncertain effects, isolated restore,
forward migration preservation and reviewed immutable-image rollback. No timer,
credential, archive target or recovery service is activated by these source files.

### Local recovery-status projection — 2026-12-15

Extend `infra/backup/backup_catalog.py` with an operator-invoked `recovery-status DIRECTORY [--limit 1..128] [--approved-sha256 DIGEST]` command. It reads the existing bounded catalog inventory under the catalog lock, distinguishes immutable catalog evidence, local member presence/size, invalid catalogs, unsealed ciphertext, incomplete temporary entries, historical archive receipts and interrupted retention intents. Optional exact digest selection measures only the selected local ciphertext and reports nonzero exit on missing/failed verification. No network, decryption, database access, restore, deletion, retention replay or service activation. The report labels source context operator-declared, never treats size checks as integrity proof or historical receipts as current remote durability, and leaves recovery approval and managed-platform acceptance separate. Scope: Phase 21 / AAI-09 / operational source; broad source and runtime acceptance remain open. `infra/backup/README.md`, `docs/operations/BACKUP_RECOVERY_RUNBOOK.md` and `docs/migration/BACKUP_RECOVERY_SOURCE.md` document the existing catalog extension. No command, backup, restore, migration or validation was executed.
