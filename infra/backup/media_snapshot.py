"""Stream an operator-frozen private Storage export to age, or recover a copy.

Linux only. Version 1 media archives remain readable. Version 2 records its
bucket coverage and accepts the current three private bucket layouts. This is
an offline logical export, not a reader for a provider's internal filesystem.
"""
import argparse
from contextlib import contextmanager
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import unicodedata

MAGIC_V1 = b"ThinkFrame private media snapshot v1\n"
MAGIC = b"ThinkFrame private media snapshot v2\n"
HEADER = struct.Struct("!HI")
UUID = r"[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"
KEY = re.compile(rf"{UUID}/{UUID}/{UUID}\.(?:png|jpg|webp|bmp|wav|mp3|aiff|mp4|webm|mov|mkv|flac|ogg|m4a|srt|vtt)")
DIGEST = re.compile(r"[0-9a-f]{64}")
BUCKETS = {"thinkframe-media": 32 * 1024**2, "workspace-files": 25 * 1024**2,
           "profile-avatars": 2 * 1024**2}
MAX_OBJECTS = 20000
MAX_FILE = 32 * 1024**2
MAX_BYTES = 128 * 1024**3
MAX_CIPHERTEXT = MAX_BYTES + 256 * 1024**2


def require(condition):
    if not condition:
        raise ValueError("Private Storage recovery boundary refused")


def directory(path, private=True):
    require(path.is_absolute() and path.resolve(strict=True) == path)
    info = path.stat()
    require(stat.S_ISDIR(info.st_mode))
    if private:
        require(info.st_uid == os.getuid() and info.st_mode & 0o077 == 0)


@contextmanager
def regular(path, *, parent=None, private=False):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1)
        if private:
            require(info.st_uid == os.getuid() and info.st_mode & 0o077 == 0)
        yield stream, info


def signature(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink, info.st_size,
            info.st_mtime_ns, info.st_ctime_ns)


def source_permissions(info):
    # A root-owned export can grant the backup group read/execute access, while
    # remaining unavailable to other users and immutable by that group.
    require(info.st_mode & 0o027 == 0)


def safe_parts(parts):
    return (1 <= len(parts) <= 8 and all(
        part not in ("", ".", "..") and len(part.encode("utf-8")) <= 255
        and "\\" not in part and not any(unicodedata.category(char).startswith("C") for char in part)
        for part in parts))


def valid_key(bucket, key, *, folder=False):
    parts = key.split("/")
    if bucket not in BUCKETS or not safe_parts(parts) or len(key.encode("utf-8")) > 1024:
        return False
    prefixes = 1 if bucket == "profile-avatars" else 2
    if any(not re.fullmatch(UUID, part) for part in parts[:prefixes]):
        return False
    if bucket == "thinkframe-media":
        return (len(parts) <= 2 and all(re.fullmatch(UUID, part) for part in parts)) if folder else bool(KEY.fullmatch(key))
    return folder or len(parts) > prefixes


def scan(roots):
    """Record every directory and object; reject unsupported entries, never skip."""
    inventory = {}
    objects = total = folders = 0
    def fail(error):
        raise error
    for bucket, root in roots.items():
        directory(root, private=False)
        root_info = root.stat()
        source_permissions(root_info)
        inventory[bucket + "/"] = signature(root_info)
        for current, children, files, parent in os.fwalk(root, follow_symlinks=False, onerror=fail):
            relative = Path(current).relative_to(root)
            children.sort()
            for child in children:
                folders += 1
                key = (relative / child).as_posix()
                require(folders <= 2 * MAX_OBJECTS and valid_key(bucket, key, folder=True))
                info = os.stat(child, dir_fd=parent, follow_symlinks=False)
                source_permissions(info)
                require(stat.S_ISDIR(info.st_mode) and info.st_dev == root_info.st_dev)
                inventory[bucket + "/" + key + "/"] = signature(info)
            for name in sorted(files):
                key = (relative / name).as_posix()
                require(valid_key(bucket, key))
                info = os.stat(name, dir_fd=parent, follow_symlinks=False)
                source_permissions(info)
                require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_dev == root_info.st_dev)
                require(0 < info.st_size <= BUCKETS[bucket])
                objects += 1
                total += info.st_size
                require(objects <= MAX_OBJECTS and total <= MAX_BYTES)
                inventory[bucket + "/" + key] = signature(info)
    return inventory


@contextmanager
def rooted_file(root, key):
    """Walk each component through a pinned descriptor, refusing symlink swaps."""
    descriptor = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        parts = key.split("/")
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = child
        with regular(parts[-1], parent=descriptor) as value:
            yield value
    finally:
        os.close(descriptor)


def frames(roots, output, dump_hash):
    before = scan(roots)
    mask = sum(1 << list(BUCKETS).index(bucket) for bucket in roots)
    output.write(MAGIC + bytes.fromhex(dump_hash) + bytes([mask]))
    counts = {bucket: {"objects": 0, "bytes": 0} for bucket in roots}
    for item, expected in sorted(before.items()):
        if item.endswith("/"):
            continue
        bucket, key = item.split("/", 1)
        with rooted_file(roots[bucket], key) as (stream, info):
            require(signature(info) == expected)
            encoded = item.encode("utf-8")
            size = info.st_size
            output.write(HEADER.pack(len(encoded), size))
            output.write(encoded)
            digest = hashlib.sha256()
            while size:
                chunk = stream.read(min(size, 65536))
                require(chunk)
                digest.update(chunk)
                output.write(chunk)
                size -= len(chunk)
            require(not stream.read(1) and signature(os.fstat(stream.fileno())) == expected)
            output.write(digest.digest())
            counts[bucket]["objects"] += 1
            counts[bucket]["bytes"] += info.st_size
    require(scan(roots) == before)
    output.write(HEADER.pack(0, 0))
    return counts


def recover(stream, root, dump_hash):
    def read(size):
        data = bytearray()
        while len(data) < size:
            block = stream.read(size - len(data))
            require(block)
            data.extend(block)
        return bytes(data)
    magic = read(len(MAGIC))
    require(magic in (MAGIC_V1, MAGIC) and read(32).hex() == dump_hash)
    if magic == MAGIC_V1:
        buckets = ["thinkframe-media"]
    else:
        mask = read(1)[0]
        require(1 <= mask <= 7)
        buckets = [bucket for index, bucket in enumerate(BUCKETS) if mask & (1 << index)]
    counts = {bucket: {"objects": 0, "bytes": 0} for bucket in buckets}
    folders = set(buckets)
    for bucket in buckets:
        (root / bucket).mkdir(mode=0o700)
    count = total = 0
    while True:
        length, size = HEADER.unpack(read(HEADER.size))
        if not length and not size:
            require(not stream.read(1))
            for folder in sorted(folders, key=lambda value: value.count("/"), reverse=True):
                sync_directory(root / folder)
            sync_directory(root)
            return counts, 1 if magic == MAGIC_V1 else 2
        count += 1
        total += size
        require(count <= MAX_OBJECTS and total <= MAX_BYTES and 1 <= length <= 1060)
        item = read(length).decode("utf-8", errors="strict")
        bucket, key = ("thinkframe-media", item) if magic == MAGIC_V1 else item.split("/", 1)
        require(bucket in counts and valid_key(bucket, key) and 1 <= size <= BUCKETS[bucket])
        path = root / bucket / key
        parent_parts = (bucket + "/" + key).split("/")[:-1]
        folders.update("/".join(parent_parts[:index]) for index in range(1, len(parent_parts) + 1))
        require(len(folders) <= 2 * MAX_OBJECTS + len(BUCKETS))
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        counts[bucket]["objects"] += 1
        counts[bucket]["bytes"] += size
        digest = hashlib.sha256()
        with path.open("xb") as target:
            while size:
                chunk = read(min(size, 65536))
                target.write(chunk)
                digest.update(chunk)
                size -= len(chunk)
            require(read(32) == digest.digest())
            target.flush()
            os.fsync(target.fileno())


@contextmanager
def child(command, **options):
    parent = os.getpid()
    def contain():
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != parent:
            os._exit(125)
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        resource.setrlimit(resource.RLIMIT_FSIZE, (MAX_CIPHERTEXT, MAX_CIPHERTEXT))
        resource.setrlimit(resource.RLIMIT_AS, (4 * 1024**3, 4 * 1024**3))
        resource.setrlimit(resource.RLIMIT_NOFILE, (64, 64))
    process = subprocess.Popen(command, start_new_session=True, stderr=subprocess.DEVNULL,
                               env={"PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C", "GOMEMLIMIT": "256MiB"},
                               preexec_fn=contain, **options)
    try:
        yield process
        require(process.wait(timeout=30) == 0)
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait(timeout=10)


def publish_json(path, value):
    directory(path.parent)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".receipt-") as scratch:
        scratch.write(json.dumps(value, sort_keys=True, separators=(",", ":")).encode("utf-8") + b"\n")
        scratch.flush()
        os.fsync(scratch.fileno())
        os.link(scratch.name, path)
    sync_directory(path.parent)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def pack(args):
    if args.source:
        roots = {"thinkframe-media": args.source}
    else:
        directory(args.storage_root, private=False)
        names = set()
        for entry in args.storage_root.iterdir():
            require(len(names) < len(BUCKETS))
            names.add(entry.name)
        require(names == set(BUCKETS))
        roots = {bucket: args.storage_root / bucket for bucket in BUCKETS}
    directory(args.output.parent)
    require(all(not args.output.is_relative_to(root) for root in roots.values()))
    require(re.fullmatch(r"thinkframe-[A-Za-z0-9_-]{1,64}-[0-9]{8}T[0-9]{6}Z\.media\.age", args.output.name))
    require(re.fullmatch(r"age1[a-z0-9]{20,100}", args.recipient))
    with tempfile.NamedTemporaryFile(dir=args.output.parent, prefix=".encrypted-") as ciphertext:
        with child(["/usr/bin/age", "--encrypt", "--recipient", args.recipient],
                   stdin=subprocess.PIPE, stdout=ciphertext) as process:
            with process.stdin as stream:
                counts = frames(roots, stream, args.dump_sha256)
        ciphertext.flush()
        os.fsync(ciphertext.fileno())
        require(0 < os.fstat(ciphertext.fileno()).st_size <= MAX_CIPHERTEXT)
        ciphertext.seek(0)
        digest = hashlib.file_digest(ciphertext, "sha256").hexdigest()
        size = os.fstat(ciphertext.fileno()).st_size
        os.link(ciphertext.name, args.output)
    sync_directory(args.output.parent)
    receipt = {"schema": "thinkframe.storage-snapshot.v2", "dump_sha256": args.dump_sha256,
               "filename": args.output.name, "sha256": digest, "bytes": size, "buckets": counts}
    if args.receipt:
        publish_json(args.receipt, receipt)
    print(json.dumps(receipt, sort_keys=True, separators=(",", ":")))


def unpack(args):
    require(args.confirm_disposable and DIGEST.fullmatch(args.media_sha256))
    directory(args.destination)
    require(args.identity.is_absolute() and args.identity.resolve(strict=True) == args.identity)
    with regular(args.archive, private=True) as (ciphertext, info), regular(args.identity, private=True) as (key, key_info):
        require(0 < key_info.st_size <= 8192 and 0 < info.st_size <= MAX_CIPHERTEXT)
        keys = [line.strip() for line in key.read().decode("utf-8").splitlines()
                if line.strip() and not line.lstrip().startswith("#")]
        require(1 <= len(keys) <= 8 and all(re.fullmatch(r"AGE-SECRET-KEY-1[A-Z0-9]{40,100}", line) for line in keys))
        key.seek(0)
        require(hashlib.file_digest(ciphertext, "sha256").hexdigest() == args.media_sha256)
        ciphertext.seek(0)
        root = Path(tempfile.mkdtemp(prefix="thinkframe_restore_", dir=args.destination))
        with child(["/usr/bin/age", "--decrypt", "--identity", f"/proc/self/fd/{key.fileno()}"],
                   pass_fds=(key.fileno(),), stdin=ciphertext, stdout=subprocess.PIPE) as process:
            with process.stdout as stream:
                counts, version = recover(stream, root, args.dump_sha256)
        require(signature(os.fstat(ciphertext.fileno())) == signature(info))
        publish_json(root / "RECOVERED", {"schema": "thinkframe.storage-recovery.v2", "archive_version": version,
                     "dump_sha256": args.dump_sha256, "media_sha256": args.media_sha256, "buckets": counts})
        sync_directory(args.destination)
        print(root)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dump-sha256", required=True)
    parser.add_argument("--timeout-seconds", type=int, default=5400)
    commands = parser.add_subparsers(dest="command", required=True)
    create = commands.add_parser("pack")
    source = create.add_mutually_exclusive_group(required=True)
    source.add_argument("--source", type=Path)
    source.add_argument("--storage-root", type=Path)
    create.add_argument("--output", type=Path, required=True)
    create.add_argument("--recipient", required=True)
    create.add_argument("--receipt", type=Path)
    restore = commands.add_parser("unpack")
    restore.add_argument("--destination", type=Path, required=True)
    restore.add_argument("--identity", type=Path, required=True)
    restore.add_argument("--archive", type=Path, required=True)
    restore.add_argument("--media-sha256", required=True)
    restore.add_argument("--confirm-disposable", action="store_true", required=True)
    args = parser.parse_args()
    require(os.getuid() != 0 and DIGEST.fullmatch(args.dump_sha256) and 60 <= args.timeout_seconds <= 6600)
    def interrupted(_signal, _frame):
        raise TimeoutError("Storage snapshot interrupted")
    for name in (signal.SIGALRM, signal.SIGTERM, signal.SIGINT):
        signal.signal(name, interrupted)
    signal.alarm(args.timeout_seconds)
    try:
        (pack if args.command == "pack" else unpack)(args)
    finally:
        signal.alarm(0)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError):
        sys.exit("Storage snapshot unavailable. Never use a directory without its RECOVERED receipt.")
