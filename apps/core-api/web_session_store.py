"""Opt-in encrypted, single-process restart persistence for the loopback web."""

import json
import os
import re
import secrets
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path


class SessionStore:
    """An atomic authenticated snapshot. Never use this on a shared filesystem."""

    def __init__(self, path: str, key: str, binding: str):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM

        raw = Path(path)
        if not raw.is_absolute() or raw.is_symlink() or raw.parent.is_symlink():
            raise ValueError("Private absolute session database required")
        target = raw.resolve()
        code_dir = Path(__file__).resolve().parent
        # Source layout and container layout have different parent depths.
        repository = code_dir.parent.parent if code_dir.name == "core-api" and code_dir.parent.name == "apps" else code_dir
        if target.is_relative_to(repository):
            raise ValueError("Session database must be outside application code")
        if not target.parent.is_dir() or not re.fullmatch(r"[0-9a-fA-F]{64}", key):
            raise ValueError("Private directory and 256-bit key required")
        if os.name != "nt" and target.parent.stat().st_mode & 0o077:
            raise ValueError("Session directory must have mode 0700")
        self.cipher = AESGCM(bytes.fromhex(key))
        self.binding = ("thinkframe-session-v1\0" + binding).encode()
        self.failed = False
        self.lock = None
        self.db = None
        try:
            # A separate SQLite file provides a process-wide exclusive lease.
            lock = target.with_name(target.name + ".lock")
            for item in (target, lock):
                if item.is_symlink() or (item.exists() and not item.is_file()):
                    raise ValueError("Invalid session storage path")
                fd = os.open(item, os.O_CREAT | os.O_RDWR, 0o600)
                os.close(fd)
                if os.name != "nt" and item.stat().st_mode & 0o077:
                    raise ValueError("Session file must have mode 0600")
            self.lock = sqlite3.connect(lock, timeout=0, isolation_level=None)
            self.lock.execute("BEGIN EXCLUSIVE")
            self.db = sqlite3.connect(target, timeout=1)
            self.db.execute("PRAGMA synchronous=FULL")
            if self.db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='shared_meta'").fetchone():
                raise ValueError("Shared and single-process session stores must be separate")
            self.db.execute("CREATE TABLE IF NOT EXISTS snapshot (id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL)")
            self.db.commit()
        except Exception:
            self.close()
            raise RuntimeError("Session storage unavailable or already in use") from None

    def load(self) -> dict:
        from cryptography.exceptions import InvalidTag

        try:
            row = self.db.execute("SELECT payload FROM snapshot WHERE id=1").fetchone()
            if row is None:
                return {"sessions": {}, "flows": {}}
            payload = row[0]
            if not isinstance(payload, bytes) or not 28 <= len(payload) <= 40 * 1024 * 1024:
                raise ValueError("Invalid session snapshot")
            result = json.loads(self.cipher.decrypt(payload[:12], payload[12:], self.binding))
            if not isinstance(result, dict) or set(result) != {"sessions", "flows"}:
                raise ValueError("Invalid session snapshot")
            return result
        except (InvalidTag, sqlite3.Error, ValueError, TypeError):
            self.failed = True
            raise RuntimeError("Session storage authentication failed") from None

    def save(self, value: dict) -> None:
        if self.failed:
            raise RuntimeError("Session storage unavailable")
        try:
            raw = json.dumps(value, separators=(",", ":"), allow_nan=False).encode()
            if len(raw) > 32 * 1024 * 1024:
                raise ValueError("Session storage capacity reached")
            nonce = secrets.token_bytes(12)
            payload = nonce + self.cipher.encrypt(nonce, raw, self.binding)
            with self.db:
                self.db.execute("INSERT INTO snapshot(id,payload) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", (payload,))
        except (sqlite3.Error, ValueError, TypeError, OverflowError):
            self.failed = True
            raise RuntimeError("Session storage unavailable") from None

    def close(self) -> None:
        if self.db is not None:
            self.db.close()
            self.db = None
        if self.lock is not None:
            self.lock.close()
            self.lock = None


class SharedSessionStore:
    """Same-host process coordination, with per-record AEAD and fenced leases.

    No network call is made inside a SQLite transaction. A pending refresh
    is persisted before dispatch; an interrupted refresh cannot be replayed.
    This database must never be placed on a network/shared filesystem.
    """

    def __init__(self, path: str, key: str, binding: str):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM

        raw = Path(path)
        target = raw.resolve()
        code = Path(__file__).resolve().parent
        repository = code.parent.parent if code.name == "core-api" and code.parent.name == "apps" else code
        if (not raw.is_absolute() or raw.is_symlink() or raw.parent.is_symlink()
                or target.is_relative_to(repository) or not target.parent.is_dir()
                or not re.fullmatch(r"[0-9a-fA-F]{64}", key)):
            raise ValueError("Private shared session database and 256-bit key required")
        if os.name != "nt" and target.parent.stat().st_mode & 0o077:
            raise ValueError("Session directory must have mode 0700")
        if target.exists() and not target.is_file():
            raise ValueError("Invalid session database")
        fd = os.open(target, os.O_CREAT | os.O_RDWR, 0o600)
        os.close(fd)
        if os.name != "nt" and target.stat().st_mode & 0o077:
            raise ValueError("Session file must have mode 0600")
        self.cipher = AESGCM(bytes.fromhex(key))
        self.binding = ("thinkframe-shared-session-v1\0" + binding).encode()
        self.db = sqlite3.connect(target, timeout=0.5, isolation_level=None)
        try:
            # WAL supports multiple local processes; the OS file locks, not
            # an application process, serialize the short write transactions.
            self.db.execute("PRAGMA journal_mode=WAL")
            self.db.execute("PRAGMA synchronous=FULL")
            with self.transaction():
                if self.db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='snapshot'").fetchone():
                    raise ValueError("Shared and single-process session stores must be separate")
                self.db.execute("CREATE TABLE IF NOT EXISTS shared_meta (id INTEGER PRIMARY KEY CHECK(id=1), value BLOB NOT NULL)")
                self.db.execute("""CREATE TABLE IF NOT EXISTS shared_records (
                    kind TEXT NOT NULL CHECK(kind IN ('session','flow')), identifier TEXT NOT NULL,
                    expires REAL NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind,identifier))""")
                self.db.execute("CREATE INDEX IF NOT EXISTS shared_expiry ON shared_records(kind,expires)")
                self.db.execute("""CREATE TABLE IF NOT EXISTS shared_leases (
                    identifier TEXT PRIMARY KEY, token TEXT NOT NULL, expires REAL NOT NULL)""")
                sentinel = self.db.execute("SELECT value FROM shared_meta WHERE id=1").fetchone()
                if sentinel is None:
                    self.db.execute("INSERT INTO shared_meta VALUES(1,?)",
                                    (self.seal("meta", "binding", {"version": 1}),))
                elif self.unseal("meta", "binding", sentinel[0]) != {"version": 1}:
                    raise ValueError("Shared session binding invalid")
        except Exception:
            self.close()
            raise RuntimeError("Shared session storage unavailable") from None

    @contextmanager
    def transaction(self):
        try:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                yield
                self.db.execute("COMMIT")
            except BaseException:
                if self.db.in_transaction:
                    self.db.execute("ROLLBACK")
                raise
        except sqlite3.Error:
            raise RuntimeError("Shared session storage unavailable") from None

    def aad(self, kind, identifier):
        return self.binding + b"\0" + kind.encode("ascii") + b"\0" + identifier.encode("ascii")

    def seal(self, kind, identifier, record):
        raw = json.dumps(record, separators=(",", ":"), allow_nan=False).encode()
        if len(raw) > 48 * 1024:
            raise RuntimeError("Session record too large")
        nonce = secrets.token_bytes(12)
        return nonce + self.cipher.encrypt(nonce, raw, self.aad(kind, identifier))

    def unseal(self, kind, identifier, payload):
        from cryptography.exceptions import InvalidTag
        try:
            if not isinstance(payload, bytes) or not 28 <= len(payload) <= 48 * 1024 + 28:
                raise ValueError
            value = json.loads(self.cipher.decrypt(payload[:12], payload[12:], self.aad(kind, identifier)))
            if not isinstance(value, dict):
                raise ValueError
            return value
        except (InvalidTag, ValueError, TypeError, UnicodeError):
            raise RuntimeError("Shared session authentication failed") from None

    def create(self, kind, identifier, record, expires, *, capacity):
        payload = self.seal(kind, identifier, record)
        with self.transaction():
            now = time.time()
            self.db.execute("DELETE FROM shared_records WHERE kind=? AND expires<=?", (kind, now))
            if self.db.execute("SELECT count(*) FROM shared_records WHERE kind=?", (kind,)).fetchone()[0] >= capacity:
                raise RuntimeError("Shared session capacity reached")
            if expires <= now:
                raise RuntimeError("Session expired")
            self.db.execute("INSERT INTO shared_records VALUES(?,?,?,?)", (kind, identifier, expires, payload))

    def read(self, kind, identifier):
        try:
            row = self.db.execute("SELECT payload FROM shared_records WHERE kind=? AND identifier=? AND expires>?",
                                  (kind, identifier, time.time())).fetchone()
        except sqlite3.Error:
            raise RuntimeError("Shared session storage unavailable") from None
        if row is None:
            return None
        return row[0], self.unseal(kind, identifier, row[0])

    def pop(self, kind, identifier):
        with self.transaction():
            row = self.db.execute("SELECT payload FROM shared_records WHERE kind=? AND identifier=? AND expires>?",
                                  (kind, identifier, time.time())).fetchone()
            self.db.execute("DELETE FROM shared_records WHERE kind=? AND identifier=?", (kind, identifier))
        return self.unseal(kind, identifier, row[0]) if row else None

    def acquire(self, identifier, token, seconds=30):
        with self.transaction():
            now = time.time()
            self.db.execute("DELETE FROM shared_leases WHERE expires<=?", (now,))
            result = self.db.execute("INSERT OR IGNORE INTO shared_leases VALUES(?,?,?)",
                                     (identifier, token, now + seconds))
            return result.rowcount == 1

    def release(self, identifier, token):
        with self.transaction():
            self.db.execute("DELETE FROM shared_leases WHERE identifier=? AND token=?", (identifier, token))

    def replace(self, identifier, token, expected, record):
        payload = self.seal("session", identifier, record)
        with self.transaction():
            now = time.time()
            changed = self.db.execute("""UPDATE shared_records SET payload=?
                WHERE kind='session' AND identifier=? AND payload=? AND expires>?
                AND EXISTS (SELECT 1 FROM shared_leases WHERE identifier=? AND token=? AND expires>?)""",
                (payload, identifier, expected, now, identifier, token, now))
            if changed.rowcount != 1:
                return None
            return payload

    def valid(self, identifier, token, payload):
        try:
            now = time.time()
            row = self.db.execute("""SELECT 1 FROM shared_records r JOIN shared_leases l USING(identifier)
                WHERE r.kind='session' AND r.identifier=? AND r.payload=? AND r.expires>?
                AND l.token=? AND l.expires>?""", (identifier, payload, now, token, now)).fetchone()
            return row is not None
        except sqlite3.Error:
            raise RuntimeError("Shared session storage unavailable") from None

    def invalidate(self, identifier, expected):
        # Only the exact superseded/pending record can be removed. A concurrent
        # successful refresh or sign-in cannot be overwritten or resurrected.
        with self.transaction():
            self.db.execute("DELETE FROM shared_records WHERE kind='session' AND identifier=? AND payload=?",
                            (identifier, expected))

    def close(self):
        self.db.close()
