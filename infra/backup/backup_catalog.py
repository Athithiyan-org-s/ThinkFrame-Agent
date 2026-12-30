"""Bounded orchestration for ThinkFrame's existing age/pg_dump/rclone tools.

All commands are operator-invoked. A catalog commits an encrypted artifact set;
retention requires an independently reviewed plan and fresh archive readback.
No command provisions a database, activates a restored service or deletes a
remote object. The disposable restore command never targets a service alias.
"""
import argparse
import configparser
import ctypes
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import signal
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

DIGEST = re.compile(r"[0-9a-f]{64}")
TAG = re.compile(r"[A-Za-z0-9_-]{1,64}")
SET_ID = re.compile(r"thinkframe-([A-Za-z0-9_-]{1,64})-([0-9]{8}T[0-9]{6}Z)")
BUCKETS = {"thinkframe-media", "workspace-files", "profile-avatars"}
MAX_DUMP = 32 * 1024**3
MAX_PLAINTEXT = 64 * 1024**3
MAX_STORAGE = 128 * 1024**3 + 256 * 1024**2
MAX_JSON = 2 * 1024**2
MAX_SETS = 2048
MAX_ADDRESS_SPACE = 4 * 1024**3
HERE = Path(__file__).resolve().parent


class BoundaryRefused(ValueError):
    """A fixed, non-sensitive operator-facing boundary explanation."""


def require(condition, message="Recovery boundary refused"):
    if not condition:
        raise BoundaryRefused(message)


def now():
    return datetime.now(timezone.utc)


def timestamp(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", value))
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def iso(value):
    return value.strftime("%Y-%m-%dT%H:%M:%SZ")


def encoded(value):
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("ascii") + b"\n"


def digest(value):
    return hashlib.sha256(encoded(value)).hexdigest()


def object_keys(value, required, optional=()):
    require(isinstance(value, dict) and set(required) <= set(value) <= set(required) | set(optional))


def integer(value, low, high):
    require(type(value) is int and low <= value <= high)


def secure_directory(path):
    require(path.is_absolute() and path.resolve(strict=True) == path)
    info = path.stat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0)


def identity(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


@contextmanager
def private_file(path, limit, *, private=True):
    require(path.is_absolute() and path.resolve(strict=True) == path)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        before = os.fstat(stream.fileno())
        require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1 and 0 < before.st_size <= limit)
        if private:
            require(before.st_uid == os.getuid() and before.st_mode & 0o077 == 0)
        yield stream, before
        require(identity(os.fstat(stream.fileno())) == identity(before))


def load_json(path):
    def pairs(items):
        result = {}
        for key, value in items:
            require(key not in result)
            result[key] = value
        return result
    with private_file(path, MAX_JSON) as (stream, _):
        return json.loads(stream.read(), object_pairs_hook=pairs,
                          parse_constant=lambda _value: require(False))


def file_record(path, limit):
    with private_file(path, limit) as (stream, info):
        return {"filename": path.name, "bytes": info.st_size,
                "sha256": hashlib.file_digest(stream, "sha256").hexdigest()}


def native_age_identity(stream):
    lines = [line.strip() for line in stream.read(8193).decode("utf-8").splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    require(1 <= len(lines) <= 8 and all(re.fullmatch(r"AGE-SECRET-KEY-1[A-Z0-9]{40,100}", line) for line in lines),
            "Recovery requires a noninteractive native age identity; plugins are unavailable")
    stream.seek(0)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def publish(path, value):
    secure_directory(path.parent)
    data = encoded(value)
    require(len(data) <= MAX_JSON)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".catalog-") as scratch:
        scratch.write(data)
        scratch.flush()
        os.fsync(scratch.fileno())
        os.link(scratch.name, path)
    sync_directory(path.parent)


def entries(directory):
    result = []
    with os.scandir(directory) as stream:
        for entry in stream:
            require(len(result) < 12000, "Backup directory inventory exceeds its source bound")
            result.append(entry.name)
    return result


@contextmanager
def locked(directory, *, resume=False):
    secure_directory(directory)
    descriptor = os.open(directory / ".catalog.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(descriptor)
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        pending = [name for name in entries(directory) if re.fullmatch(r"\.retention-[a-f0-9]{64}\.intent\.json", name)]
        require(resume or not pending, "An interrupted retention plan requires explicit same-plan recovery")
        yield pending
    finally:
        os.close(descriptor)


def limits(max_file):
    parent = os.getpid()
    def apply():
        # A hard-killed orchestrator must not orphan pg_dump, age or rclone.
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
            os._exit(125)
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        resource.setrlimit(resource.RLIMIT_NOFILE, (128, 128))
        resource.setrlimit(resource.RLIMIT_FSIZE, (max_file, max_file))
        # Go-based age/rclone reserve virtual arenas beyond their resident heap.
        # The systemd memory limit separately constrains actual resident usage.
        resource.setrlimit(resource.RLIMIT_AS, (MAX_ADDRESS_SPACE, MAX_ADDRESS_SPACE))
        resource.setrlimit(resource.RLIMIT_CPU, (6600, 6600))
    return apply


def clean_environment():
    # Do not inherit libpq, proxy, cloud, rclone, loader or credential overrides.
    return {"PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C", "GOMEMLIMIT": "256MiB"}


@contextmanager
def child(command, *, env=None, max_file=MAX_DUMP, **options):
    process = subprocess.Popen(command, start_new_session=True, env=env or clean_environment(),
                               stderr=subprocess.DEVNULL, preexec_fn=limits(max_file), **options)
    try:
        yield process
        require(process.wait(timeout=30) == 0, "Recovery subprocess did not complete")
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait(timeout=10)


def run(command, *, env=None, max_file=MAX_DUMP):
    with child(command, env=env, max_file=max_file, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as process:
        require(process.wait(timeout=6300) == 0, "Recovery subprocess did not complete")


def metadata(path):
    value = load_json(path)
    object_keys(value, {"environment", "recovery_point", "schema_revision", "migration_inventory_sha256",
                        "migration_reconciliation_reference", "images", "write_freeze_reference", "storage_snapshot"})
    for name in ("environment", "recovery_point", "write_freeze_reference"):
        require(isinstance(value[name], str) and TAG.fullmatch(value[name]))
    require(isinstance(value["schema_revision"], str) and re.fullmatch(r"[0-9]{14}", value["schema_revision"]))
    require(DIGEST.fullmatch(value["migration_inventory_sha256"]) and TAG.fullmatch(value["migration_reconciliation_reference"]))
    images = value["images"]
    require(isinstance(images, dict) and 1 <= len(images) <= 32)
    require(all(TAG.fullmatch(key) and isinstance(image, str) and re.fullmatch(r"sha256:[a-f0-9]{64}", image)
                for key, image in images.items()))
    require(value["storage_snapshot"] is None or (isinstance(value["storage_snapshot"], str) and TAG.fullmatch(value["storage_snapshot"])))
    return value


def pg_environment(service):
    require(TAG.fullmatch(service))
    config = Path(os.environ["PGSERVICEFILE"])
    password = Path(os.environ["PGPASSFILE"])
    with private_file(config, 65536) as (stream, _):
        parser = configparser.ConfigParser(interpolation=None, strict=True)
        parser.read_string(stream.read().decode("utf-8"))
    with private_file(password, 65536):
        pass
    require(service in parser and not parser.defaults())
    selected = dict(parser[service])
    require(set(selected) <= {"host", "hostaddr", "port", "dbname", "user", "sslmode", "sslrootcert", "sslcert", "sslkey",
                              "connect_timeout", "application_name", "target_session_attrs"})
    require({"host", "dbname", "user", "sslrootcert"} <= set(selected))
    require(re.fullmatch(r"[A-Za-z0-9.-]{1,253}", selected["host"]))
    require(selected.get("sslmode", "verify-full") == "verify-full")
    with private_file(Path(selected["sslrootcert"]), 1024**2, private=False):
        pass
    for name in ("sslcert", "sslkey"):
        if name in selected:
            with private_file(Path(selected[name]), 65536, private=name == "sslkey"):
                pass
    environment = clean_environment()
    environment.update(PGSERVICEFILE=str(config), PGPASSFILE=str(password), PGSSLMODE="verify-full",
                       PGGSSENCMODE="disable",
                       PGCONNECT_TIMEOUT="10", PGAPPNAME="thinkframe-encrypted-backup",
                       PGOPTIONS="-c default_transaction_read_only=on -c statement_timeout=6300000 -c lock_timeout=30000")
    return environment


def artifact(value, set_id):
    object_keys(value, {"kind", "filename", "sha256", "bytes"})
    require(value["kind"] in ("database", "storage") and DIGEST.fullmatch(value["sha256"]))
    suffix = ".dump.age" if value["kind"] == "database" else ".media.age"
    require(value["filename"] == set_id + suffix)
    integer(value["bytes"], 1, MAX_DUMP if value["kind"] == "database" else MAX_STORAGE)


def catalog(value):
    object_keys(value, {"schema", "id", "service", "created_at", "context", "context_evidence", "storage_buckets", "storage_counts",
                        "artifacts", "managed_platform_complete"})
    require(value["schema"] == "thinkframe.backup-catalog.v1" and value["context_evidence"] == "operator_declared"
            and value["managed_platform_complete"] is False)
    matched = SET_ID.fullmatch(value["id"])
    require(matched and value["service"] == matched[1])
    created = timestamp(value["created_at"])
    require(created.strftime("%Y%m%dT%H%M%SZ") == matched[2] and created <= now() + timedelta(minutes=5))
    # Validate the same context without reading another source file.
    context = value["context"]
    object_keys(context, {"environment", "recovery_point", "schema_revision", "migration_inventory_sha256",
                          "migration_reconciliation_reference", "images", "write_freeze_reference", "storage_snapshot"})
    require(all(isinstance(context[key], str) and TAG.fullmatch(context[key]) for key in
                ("environment", "recovery_point", "write_freeze_reference")))
    require(isinstance(context["schema_revision"], str) and re.fullmatch(r"[0-9]{14}", context["schema_revision"]))
    require(DIGEST.fullmatch(context["migration_inventory_sha256"]) and TAG.fullmatch(context["migration_reconciliation_reference"]))
    require(isinstance(context["images"], dict) and 1 <= len(context["images"]) <= 32 and all(
        TAG.fullmatch(key) and isinstance(image, str) and re.fullmatch(r"sha256:[a-f0-9]{64}", image)
        for key, image in context["images"].items()))
    buckets = value["storage_buckets"]
    require(isinstance(buckets, list) and buckets == sorted(set(buckets)) and set(buckets) <= BUCKETS)
    require((not buckets and context["storage_snapshot"] is None) or (buckets and isinstance(context["storage_snapshot"], str)
            and TAG.fullmatch(context["storage_snapshot"])))
    require(isinstance(value["storage_counts"], dict) and set(value["storage_counts"]) == set(buckets))
    objects = size = 0
    for count in value["storage_counts"].values():
        object_keys(count, {"objects", "bytes"})
        integer(count["objects"], 0, 20000)
        integer(count["bytes"], 0, 128 * 1024**3)
        require((count["objects"] == 0) == (count["bytes"] == 0))
        objects += count["objects"]
        size += count["bytes"]
    require(objects <= 20000 and size <= 128 * 1024**3)
    require(isinstance(value["artifacts"], list) and len(value["artifacts"]) == (2 if buckets else 1))
    for item in value["artifacts"]:
        artifact(item, value["id"])
    require([item["kind"] for item in value["artifacts"]] == (["database", "storage"] if buckets else ["database"]))
    return value


def create(args):
    require(TAG.fullmatch(args.service) and re.fullmatch(r"age1[a-z0-9]{20,100}", args.recipient))
    context = metadata(Path(os.environ["THINKFRAME_BACKUP_CONTEXT_FILE"]))
    storage = os.environ.get("THINKFRAME_STORAGE_SNAPSHOT_DIR")
    media = os.environ.get("THINKFRAME_MEDIA_SNAPSHOT_DIR")
    require(not (storage and media) and bool(storage or media) == bool(context["storage_snapshot"]))
    environment = pg_environment(args.service)
    with locked(args.directory):
        require(len(inventory(args.directory)) < MAX_SETS, "Review retention before the catalog inventory reaches its limit")
        created = now()
        set_id = "thinkframe-" + args.service + "-" + created.strftime("%Y%m%dT%H%M%SZ")
        target = args.directory / (set_id + ".dump.age")
        with tempfile.NamedTemporaryFile(dir=args.directory, prefix=".backup-") as encrypted:
            with child(["/usr/bin/pg_dump", "--dbname=service=" + args.service, "--format=custom", "--no-password"],
                       env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as dump:
                with child(["/usr/bin/age", "--encrypt", "--recipient", args.recipient], stdin=dump.stdout, stdout=encrypted) as encrypt:
                    dump.stdout.close()
                    require(encrypt.wait(timeout=6300) == 0 and dump.wait(timeout=30) == 0)
            os.fsync(encrypted.fileno())
            require(0 < os.fstat(encrypted.fileno()).st_size <= MAX_DUMP)
            encrypted.seek(0)
            dump_sha = hashlib.file_digest(encrypted, "sha256").hexdigest()
            dump_size = os.fstat(encrypted.fileno()).st_size
            os.link(encrypted.name, target)
        sync_directory(args.directory)
        counts = {}
        artifacts = [{"kind": "database", "filename": target.name, "sha256": dump_sha, "bytes": dump_size}]
        if storage or media:
            receipt_path = args.directory / ("." + set_id + ".storage-receipt.json")
            output = args.directory / (set_id + ".media.age")
            command = ["/usr/bin/python3", "-I", str(HERE / "media_snapshot.py"), "--dump-sha256", dump_sha,
                       "pack", "--storage-root" if storage else "--source", storage or media,
                       "--output", str(output), "--recipient", args.recipient, "--receipt", str(receipt_path)]
            run(command, max_file=MAX_STORAGE)
            receipt = load_json(receipt_path)
            require(receipt.get("schema") == "thinkframe.storage-snapshot.v2" and receipt.get("dump_sha256") == dump_sha)
            measured = file_record(output, MAX_STORAGE)
            require(all(receipt.get(key) == measured[key] for key in measured))
            counts = receipt["buckets"]
            artifacts.append({"kind": "storage", **measured})
        value = catalog({"schema": "thinkframe.backup-catalog.v1", "id": set_id, "service": args.service,
                         "created_at": iso(created), "context": context, "context_evidence": "operator_declared",
                         "storage_buckets": sorted(counts), "storage_counts": counts, "artifacts": artifacts,
                         "managed_platform_complete": False})
        # Final immutable catalog is the only completion marker. Orphan ciphertext
        # from an interrupted run is preserved and never silently enrolled.
        verify_local(args.directory, value)
        publish(args.directory / (set_id + ".catalog.json"), value)
        if storage or media:
            receipt_path.unlink()
            sync_directory(args.directory)
        print(json.dumps({"catalog": set_id + ".catalog.json", "sha256": digest(value),
                          "storage_buckets": sorted(counts), "managed_platform_complete": False}))


def inventory(directory):
    result = []
    for name in sorted(entries(directory)):
        if not name.endswith(".catalog.json") or not SET_ID.fullmatch(name[:-13]):
            continue
        require(len(result) < MAX_SETS)
        value = catalog(load_json(directory / name))
        require(name == value["id"] + ".catalog.json")
        measured = file_record(directory / name, MAX_JSON)
        require(measured["sha256"] == digest(value), "Catalog encoding differs from the immutable publication")
        result.append(value)
    return result


def verify_local(directory, value, *, missing=False):
    for item in value["artifacts"]:
        path = directory / item["filename"]
        if missing and not path.exists() and not path.is_symlink():
            continue
        measured = file_record(path, MAX_DUMP if item["kind"] == "database" else MAX_STORAGE)
        require(all(item[key] == measured[key] for key in measured), "Encrypted artifact differs from its catalog")


def archive_config():
    config = Path(os.environ["RCLONE_CONFIG"])
    prefix = os.environ["THINKFRAME_ARCHIVE_PREFIX"]
    require(TAG.fullmatch(prefix))
    with private_file(config, 65536) as (stream, _):
        parser = configparser.ConfigParser(interpolation=None, strict=True)
        parser.read_string(stream.read().decode("utf-8"))
    require(parser.sections() == ["archive"] and not parser.defaults())
    values = dict(parser["archive"])
    require(values.get("type") in ("s3", "sftp") and values.get("no_check_certificate", "false").lower() == "false")
    if values["type"] == "s3":
        require(values.get("env_auth", "false").lower() == "false")
        require(values.get("access_key_id") and values.get("secret_access_key"))
        endpoint = values.get("endpoint", "")
        if endpoint:
            parsed = urlsplit(endpoint)
            require(parsed.scheme == "https" and parsed.hostname and not parsed.username and not parsed.password
                    and not parsed.query and not parsed.fragment)
        selected = {key: values.get(key, "") for key in ("type", "provider", "endpoint", "region")}
    else:
        require(re.fullmatch(r"[A-Za-z0-9.-]{1,253}", values.get("host", "")))
        require(values.get("disable_hashcheck", "false").lower() == "true"
                and values.get("key_use_agent", "false").lower() == "false"
                and not any(values.get(key) for key in ("ssh", "server_command")))
        require(values.get("key_file") or values.get("pass"))
        with private_file(Path(values.get("known_hosts_file", "")), 1024**2):
            pass
        if values.get("key_file"):
            with private_file(Path(values["key_file"]), 65536):
                pass
        selected = {key: values.get(key, "") for key in ("type", "host", "port", "user", "path_override")}
    selected.update(remote="archive", prefix=prefix)
    return config, prefix, digest(selected)


def rclone(config, verb, *arguments):
    return ["/usr/bin/rclone", "--config", str(config), verb, *map(str, arguments), "--retries", "1",
            "--low-level-retries", "1", "--timeout", "2m", "--contimeout", "15s", "--log-level", "ERROR"]


def remote_read(config, prefix, item, *, output=None):
    expected = item["bytes"]
    received = 0
    measured = hashlib.sha256()
    with child(rclone(config, "cat", "archive:" + prefix + "/" + item["filename"]),
               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as process:
        with process.stdout as stream:
            while True:
                block = stream.read(min(65536, expected - received + 1))
                if not block:
                    break
                received += len(block)
                require(received <= expected, "Archive object exceeds reviewed ciphertext size")
                measured.update(block)
                if output is not None:
                    output.write(block)
        require(received == expected and measured.hexdigest() == item["sha256"], "Archive ciphertext readback differs")


def catalog_record(value):
    return {"filename": value["id"] + ".catalog.json", "bytes": len(encoded(value)), "sha256": digest(value)}


def retrieve(args):
    value = catalog(load_json(args.catalog))
    require(DIGEST.fullmatch(args.approved_sha256) and digest(value) == args.approved_sha256)
    config, prefix, destination = archive_config()
    with locked(args.destination):
        approved_names = {item["filename"] for item in value["artifacts"]} | {value["id"] + ".catalog.json", ".catalog.lock"}
        require(set(entries(args.destination)) <= approved_names, "Retrieval requires a dedicated private destination")
        remote_read(config, prefix, catalog_record(value))
        for item in value["artifacts"]:
            target = args.destination / item["filename"]
            if target.exists() or target.is_symlink():
                measured = file_record(target, item["bytes"])
                require(measured == {key: item[key] for key in measured})
                continue
            with tempfile.NamedTemporaryFile(dir=args.destination, prefix=".retrieving-") as scratch:
                remote_read(config, prefix, item, output=scratch)
                scratch.flush()
                os.fsync(scratch.fileno())
                os.link(scratch.name, target)
            sync_directory(args.destination)
        destination_catalog = args.destination / (value["id"] + ".catalog.json")
        if destination_catalog.exists():
            require(file_record(destination_catalog, MAX_JSON)["sha256"] == args.approved_sha256)
        else:
            publish(destination_catalog, value)
        print(json.dumps({"retrieved_catalog_sha256": args.approved_sha256, "destination_sha256": destination,
                          "plaintext_recovered": False, "services_activated": False}))


def replicate(args):
    config, prefix, destination = archive_config()
    with locked(args.directory):
        values = inventory(args.directory)
        require(values, "No complete catalog is available; legacy unsealed artifacts remain untouched")
        pending = []
        for value in values:
            path = args.directory / (value["id"] + ".archive.json")
            if path.exists():
                receipt = load_json(path)
                object_keys(receipt, {"schema", "id", "catalog_sha256", "destination_sha256", "verified_at", "verification"})
                require(receipt["schema"] == "thinkframe.archive-readback.v1" and receipt["id"] == value["id"]
                        and receipt["catalog_sha256"] == digest(value) and receipt["destination_sha256"] == destination
                        and receipt["verification"] == "complete_ciphertext_readback")
                timestamp(receipt["verified_at"])
            else:
                pending.append(value)
        selected = sorted(pending, key=lambda value: value["created_at"], reverse=True)[:args.maximum_sets]
        for value in selected:
            verify_local(args.directory, value)
            items = value["artifacts"] + [catalog_record(value)]
            for item in items:
                run(rclone(config, "copyto", args.directory / item["filename"],
                           "archive:" + prefix + "/" + item["filename"], "--immutable", "--no-traverse"))
                remote_read(config, prefix, item)
            path = args.directory / (value["id"] + ".archive.json")
            if not path.exists():
                publish(path, {"schema": "thinkframe.archive-readback.v1", "id": value["id"],
                               "catalog_sha256": digest(value), "destination_sha256": destination,
                               "verified_at": iso(now()), "verification": "complete_ciphertext_readback"})
        remaining = len(pending) - len(selected)
        print(json.dumps({"catalogs_read_back": len(selected), "previous_readback_receipts": len(values) - len(pending),
                          "remaining_catalogs": remaining, "destination_sha256": destination,
                          "continuous_remote_durability_verified": False}))
        require(remaining == 0, "Archive backlog remains; the next invocation continues unrecorded catalogs")


def policy(value):
    object_keys(value, {"minimum_age_days", "minimum_sets_per_scope", "maximum_remove_sets", "maximum_remove_bytes"})
    integer(value["minimum_age_days"], 1, 36500)
    integer(value["minimum_sets_per_scope"], 1, MAX_SETS)
    integer(value["maximum_remove_sets"], 1, 32)
    integer(value["maximum_remove_bytes"], 1, 1024**4)
    return value


def scope(value):
    return (value["context"]["environment"], value["service"], tuple(value["storage_buckets"]))


def set_bytes(value):
    return sum(item["bytes"] for item in value["artifacts"]) + len(encoded(value))


def select_removals(values, rules, at):
    groups = {}
    for value in values:
        groups.setdefault(scope(value), []).append(value)
    eligible = []
    for members in groups.values():
        ordered = sorted(members, key=lambda value: (value["created_at"], value["id"]), reverse=True)
        eligible.extend(value for value in ordered[rules["minimum_sets_per_scope"]:]
                        if timestamp(value["created_at"]) < at - timedelta(days=rules["minimum_age_days"]))
    selected = []
    total = 0
    for value in sorted(eligible, key=lambda value: (value["created_at"], value["id"])):
        size = set_bytes(value)
        if len(selected) == rules["maximum_remove_sets"] or total + size > rules["maximum_remove_bytes"]:
            break
        selected.append(value)
        total += size
    return selected


def retention_plan(args):
    _, _, destination = archive_config()
    rules = policy(load_json(args.policy))
    with locked(args.directory):
        values = inventory(args.directory)
        at = now().replace(microsecond=0)
        selected = select_removals(values, rules, at)
        require(selected, "No complete artifact set is eligible under the supplied policy")
        for value in values:
            verify_local(args.directory, value)
        plan = {"schema": "thinkframe.local-retention-plan.v1", "created_at": iso(at), "expires_at": iso(at + timedelta(hours=24)),
                "directory": str(args.directory), "policy": rules, "destination_sha256": destination,
                "inventory": [{"id": value["id"], "sha256": digest(value)} for value in values],
                "remove": selected, "remote_deletion": False}
        publish(args.output, plan)
        print(json.dumps({"plan": str(args.output), "sha256": digest(plan), "sets": len(selected),
                          "bytes": sum(set_bytes(value) for value in selected)}))


def retention_apply(args):
    plan = load_json(args.plan)
    require(DIGEST.fullmatch(args.approved_sha256) and digest(plan) == args.approved_sha256)
    object_keys(plan, {"schema", "created_at", "expires_at", "directory", "policy", "destination_sha256", "inventory", "remove", "remote_deletion"})
    require(plan["schema"] == "thinkframe.local-retention-plan.v1" and plan["remote_deletion"] is False)
    directory = Path(plan["directory"])
    require(directory == args.directory)
    rules = policy(plan["policy"])
    require(isinstance(plan["inventory"], list) and 1 <= len(plan["inventory"]) <= MAX_SETS)
    require(isinstance(plan["remove"], list) and 1 <= len(plan["remove"]) <= rules["maximum_remove_sets"])
    inventory_map = {}
    for item in plan["inventory"]:
        object_keys(item, {"id", "sha256"})
        require(SET_ID.fullmatch(item["id"]) and DIGEST.fullmatch(item["sha256"]) and item["id"] not in inventory_map)
        inventory_map[item["id"]] = item["sha256"]
    removed = {}
    for value in plan["remove"]:
        catalog(value)
        require(value["id"] not in removed and inventory_map.get(value["id"]) == digest(value))
        removed[value["id"]] = value
    require(sum(set_bytes(value) for value in removed.values()) <= rules["maximum_remove_bytes"])
    config, prefix, destination = archive_config()
    require(destination == plan["destination_sha256"])
    key = args.approved_sha256
    intent = directory / (".retention-" + key + ".intent.json")
    completed = directory / (".retention-" + key + ".completed.json")
    with locked(directory, resume=True) as pending:
        require(not pending or pending == [intent.name], "Another interrupted plan must be reconciled first")
        if completed.exists():
            receipt = load_json(completed)
            require(receipt.get("plan_sha256") == key and receipt.get("destination_sha256") == destination)
            if intent.exists():
                require(load_json(intent).get("plan_sha256") == key)
                intent.unlink()
                sync_directory(directory)
            print(json.dumps({"already_completed": True, "plan_sha256": key}))
            return
        resume = intent.exists()
        if resume:
            require(load_json(intent) == {"schema": "thinkframe.retention-intent.v1", "plan_sha256": key,
                                         "destination_sha256": destination})
        else:
            require(timestamp(plan["created_at"]) <= now() < timestamp(plan["expires_at"])
                    and timestamp(plan["expires_at"]) - timestamp(plan["created_at"]) == timedelta(hours=24))
        values = inventory(directory)
        current = {value["id"]: digest(value) for value in values}
        require(set(current) <= set(inventory_map) and all(inventory_map[key] == value for key, value in current.items()))
        require(set(inventory_map) - set(current) <= (set(removed) if resume else set()))
        full = {value["id"]: value for value in values}
        full.update(removed)
        require([value["id"] for value in select_removals(list(full.values()), rules, timestamp(plan["created_at"]))]
                == [value["id"] for value in plan["remove"]], "Reviewed retention selection changed")
        for value in values:
            verify_local(directory, value, missing=resume and value["id"] in removed)
        for value in removed.values():
            verify_local(directory, value, missing=resume)
        # Every resumed run re-reads the complete remote catalog and ciphertext.
        # Initial readback failure leaves no intent and performs no deletion.
        for value in plan["remove"]:
            for item in value["artifacts"] + [catalog_record(value)]:
                remote_read(config, prefix, item)
        if not resume:
            publish(intent, {"schema": "thinkframe.retention-intent.v1", "plan_sha256": key, "destination_sha256": destination})
        for value in plan["remove"]:
            for item in value["artifacts"] + [catalog_record(value)]:
                path = directory / item["filename"]
                if path.exists() or path.is_symlink():
                    measured = file_record(path, max(MAX_JSON, item["bytes"]))
                    require(measured == {key: item[key] for key in measured})
                    path.unlink()
                    sync_directory(directory)
        publish(completed, {"schema": "thinkframe.retention-completed.v1", "plan_sha256": key,
                            "destination_sha256": destination, "completed_at": iso(now()),
                            "removed": [{"id": value["id"], "catalog_sha256": digest(value)} for value in plan["remove"]],
                            "remote_deletion": False})
        intent.unlink()
        sync_directory(directory)
        print(json.dumps({"completed": True, "plan_sha256": key, "sets": len(removed)}))


def recovery_status(args):
    """Inspect local recovery evidence without decrypting or contacting an archive."""
    integer(args.limit, 1, 128)
    requested = args.approved_sha256
    require(requested is None or DIGEST.fullmatch(requested))
    directory = args.directory
    problems = (ValueError, OSError, KeyError, TypeError, OverflowError, RecursionError)
    with locked(directory, resume=True) as pending:
        names = set(entries(directory))
        catalog_names = sorted(name for name in names
                               if name.endswith(".catalog.json") and SET_ID.fullmatch(name[:-13]))
        require(len(catalog_names) <= MAX_SETS)
        rows = []
        invalid = []
        referenced = set()
        local_complete = 0
        historical_receipts = 0
        selected = "not_found" if requested else "not_requested"
        for name in catalog_names:
            try:
                value = catalog(load_json(directory / name))
                expected = digest(value)
                require(name == value["id"] + ".catalog.json")
                require(file_record(directory / name, MAX_JSON)["sha256"] == expected)
            except problems:
                invalid.append(name)
                continue
            items = []
            for item in value["artifacts"]:
                filename = item["filename"]
                referenced.add(filename)
                path = directory / filename
                state = "missing"
                if filename in names:
                    try:
                        with private_file(path, MAX_DUMP if item["kind"] == "database" else MAX_STORAGE) as (_, info):
                            state = "size_matches" if info.st_size == item["bytes"] else "size_mismatch"
                    except problems:
                        state = "unsafe_or_unavailable"
                items.append({"kind": item["kind"], "expected_bytes": item["bytes"], "state": state})
            available = all(item["state"] == "size_matches" for item in items)
            local_complete += int(available)
            local_check = "not_requested"
            if requested == expected:
                try:
                    verify_local(directory, value)
                    selected = local_check = "verified"
                except problems:
                    selected = local_check = "verification_failed"
            receipt_name = value["id"] + ".archive.json"
            receipt_state = "not_recorded"
            receipt_time = None
            if receipt_name in names:
                referenced.add(receipt_name)
                try:
                    receipt = load_json(directory / receipt_name)
                    object_keys(receipt, {"schema", "id", "catalog_sha256", "destination_sha256",
                                          "verified_at", "verification"})
                    require(receipt["schema"] == "thinkframe.archive-readback.v1"
                            and receipt["id"] == value["id"] and receipt["catalog_sha256"] == expected
                            and DIGEST.fullmatch(receipt["destination_sha256"])
                            and receipt["verification"] == "complete_ciphertext_readback")
                    require(timestamp(receipt["verified_at"]) <= now() + timedelta(minutes=5))
                    receipt_state = "historical_readback"
                    receipt_time = receipt["verified_at"]
                    historical_receipts += 1
                except problems:
                    receipt_state = "invalid_or_unavailable"
            context = value["context"]
            rows.append({"id": value["id"], "catalog_sha256": expected, "created_at": value["created_at"],
                         "environment": context["environment"], "recovery_point": context["recovery_point"],
                         "schema_revision": context["schema_revision"],
                         "migration_inventory_sha256": context["migration_inventory_sha256"],
                         "context_evidence": "operator_declared",
                         "storage_buckets": value["storage_buckets"], "members": items,
                         "local_ciphertext_check": local_check, "archive_receipt": receipt_state,
                         "archive_receipt_at": receipt_time})
        unsealed = sorted(name for name in names - referenced
                          if ((name.endswith(".dump.age") and SET_ID.fullmatch(name[:-9]))
                              or (name.endswith(".media.age") and SET_ID.fullmatch(name[:-10]))))
        temporary = sum(name.startswith((".backup-", ".retrieving-", ".catalog-"))
                        or (name.startswith(".thinkframe-") and name.endswith(".storage-receipt.json"))
                        for name in names)
        rows.sort(key=lambda row: (row["created_at"], row["id"]), reverse=True)
        page = rows[:args.limit]
        # A requested exact digest must remain visible even if it is older than
        # the bounded recent-set list. No other set's hash is read for this check.
        matched = next((row for row in rows if row["catalog_sha256"] == requested), None)
        if matched is not None and matched not in page:
            page = page[:-1] + [matched]
        report = {"schema": "thinkframe.recovery-status.v1", "observed_at": iso(now()),
                  "catalog_count": len(rows), "invalid_catalog_count": len(invalid),
                  "invalid_catalogs": invalid[:128],
                  "local_members_size_matched_count": local_complete,
                  "historical_archive_receipt_count": historical_receipts,
                  "unsealed_ciphertext_count": len(unsealed), "unsealed_ciphertext": unsealed[:128],
                  "temporary_entry_count": temporary,
                  "interrupted_retention_count": len(pending), "interrupted_retention_intents": sorted(pending)[:128],
                  "catalogs": page, "omitted_catalog_count": len(rows) - len(page),
                  "requested_catalog_sha256": requested, "requested_local_verification": selected,
                  "continuous_remote_durability_verified": False, "managed_platform_complete": False,
                  "restore_authorized": False, "services_activated": False}
        data = encoded(report)
        require(len(data) <= MAX_JSON)
        sys.stdout.write(data.decode("ascii"))
        require(requested is None or selected == "verified",
                "Selected catalog was not locally verified; preserve the current evidence")


def restore(args):
    require(DIGEST.fullmatch(args.expected) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,62}", args.user))
    require(re.fullmatch(r"thinkframe_restore_[a-z0-9_]{8,40}", args.database) and 1024 <= args.port <= 65535)
    require(args.confirmation == f"RESTORE-127.0.0.1:{args.port}/{args.database}")
    secure_directory(args.root)
    password = Path(os.environ["PGPASSFILE"])
    with private_file(password, 65536):
        pass
    environment = clean_environment()
    environment.update(PGPASSFILE=str(password), PGCONNECT_TIMEOUT="5", PGAPPNAME="thinkframe-disposable-restore",
                       PGSSLMODE="disable", PGGSSENCMODE="disable", PGOPTIONS="-c statement_timeout=6300000 -c lock_timeout=30000")
    # Loopback is a fixed address, but only the operator can establish that it
    # is an isolated local cluster rather than a tunnel to another environment.
    with tempfile.TemporaryDirectory(dir=args.root, prefix=".restore-") as temporary:
        scratch = Path(temporary)
        copy = scratch / "archive.age"
        with private_file(args.archive, MAX_DUMP) as (source, _), copy.open("xb") as output:
            measured = hashlib.sha256()
            count = 0
            while block := source.read(65536):
                count += len(block)
                require(count <= MAX_DUMP)
                output.write(block)
                measured.update(block)
            output.flush()
            os.fsync(output.fileno())
            require(measured.hexdigest() == args.expected)
        plaintext = scratch / "archive.dump"
        with private_file(args.identity, 8192) as (key, _), copy.open("rb") as encrypted, plaintext.open("xb") as output:
            native_age_identity(key)
            with child(["/usr/bin/age", "--decrypt", "--identity", f"/proc/self/fd/{key.fileno()}"], pass_fds=(key.fileno(),),
                       stdin=encrypted, stdout=output, max_file=MAX_PLAINTEXT) as process:
                require(process.wait(timeout=6300) == 0)
        with private_file(plaintext, MAX_PLAINTEXT):
            pass
        with (scratch / "toc").open("xb") as toc:
            with child(["/usr/bin/pg_restore", "--list", str(plaintext)], stdin=subprocess.DEVNULL, stdout=toc,
                       max_file=16 * 1024**2) as process:
                require(process.wait(timeout=120) == 0)
        require((scratch / "toc").stat().st_size > 0)
        connection = ["--host=127.0.0.1", f"--port={args.port}", "--username=" + args.user,
                      "--dbname=" + args.database, "--no-password"]
        query = f"""select case when current_database() = '{args.database}' and not exists (
            select 1 from pg_namespace where nspname not in ('public','pg_catalog','information_schema','pg_toast')
              and nspname not like 'pg_temp_%' and nspname not like 'pg_toast_temp_%')
          and not exists (select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
            where n.nspname='public' and c.relkind in ('r','p','v','m','S','f'))
          and not exists (select 1 from pg_stat_activity where datname=current_database() and pid<>pg_backend_pid())
          then 'EMPTY_DISPOSABLE' else 'REFUSE' end"""
        with child(["/usr/bin/psql", *connection, "-X", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-c", query],
                   env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as process:
            with process.stdout as stream:
                result = stream.read(128)
                require(len(result) < 128 and result.strip() == b"EMPTY_DISPOSABLE")
        run(["/usr/bin/pg_restore", *connection, "--single-transaction", "--exit-on-error", "--no-owner", "--no-privileges", str(plaintext)],
            env=environment, max_file=MAX_PLAINTEXT)
    receipt = {"schema": "thinkframe.disposable-database-recovery.v1", "dump_sha256": args.expected,
               "target": {"host": "127.0.0.1", "port": args.port, "database": args.database},
               "completed_at": iso(now()), "original_ownership_restored": False,
               "original_privileges_restored": False, "services_activated": False}
    publish(args.root / (args.database + "-" + now().strftime("%Y%m%dT%H%M%SZ") + ".recovery.json"), receipt)
    print("Logical restore completed only in the selected disposable database. Production activation remains separately authorized.")


def main():
    os.umask(0o077)
    require(os.getuid() != 0)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    create_parser = commands.add_parser("create")
    create_parser.add_argument("service")
    create_parser.add_argument("directory", type=Path)
    create_parser.add_argument("recipient")
    archive_parser = commands.add_parser("replicate")
    archive_parser.add_argument("directory", type=Path)
    archive_parser.add_argument("--maximum-sets", type=int, default=8)
    retrieve_parser = commands.add_parser("retrieve")
    retrieve_parser.add_argument("catalog", type=Path)
    retrieve_parser.add_argument("--approved-sha256", required=True)
    retrieve_parser.add_argument("--destination", type=Path, required=True)
    plan_parser = commands.add_parser("retention-plan")
    plan_parser.add_argument("directory", type=Path)
    plan_parser.add_argument("--policy", type=Path, required=True)
    plan_parser.add_argument("--output", type=Path, required=True)
    apply_parser = commands.add_parser("retention-apply")
    apply_parser.add_argument("directory", type=Path)
    apply_parser.add_argument("--plan", type=Path, required=True)
    apply_parser.add_argument("--approved-sha256", required=True)
    status_parser = commands.add_parser("recovery-status")
    status_parser.add_argument("directory", type=Path)
    status_parser.add_argument("--limit", type=int, default=25)
    status_parser.add_argument("--approved-sha256")
    restore_parser = commands.add_parser("restore-disposable")
    for name in ("archive", "expected", "identity", "root", "port", "user", "database", "confirmation"):
        restore_parser.add_argument(name, type=Path if name in ("archive", "identity", "root") else int if name == "port" else str)
    args = parser.parse_args()
    if args.command == "replicate":
        integer(args.maximum_sets, 1, 32)
    def interrupted(_signal, _frame):
        raise TimeoutError("Recovery operation interrupted")
    for name in (signal.SIGTERM, signal.SIGINT, signal.SIGALRM):
        signal.signal(name, interrupted)
    signal.alarm(6600)
    try:
        {"create": create, "replicate": replicate, "retrieve": retrieve, "retention-plan": retention_plan,
         "retention-apply": retention_apply, "recovery-status": recovery_status,
         "restore-disposable": restore}[args.command](args)
    finally:
        signal.alarm(0)


if __name__ == "__main__":
    try:
        main()
    except BoundaryRefused as error:
        sys.exit("Backup/recovery refused: " + str(error) + ". No automatic replay was started.")
    except (ValueError, OSError, KeyError, TypeError, configparser.Error, subprocess.SubprocessError):
        sys.exit("Backup/recovery operation refused or interrupted. Preserve incomplete ciphertext and retention intents; no automatic replay occurred.")
