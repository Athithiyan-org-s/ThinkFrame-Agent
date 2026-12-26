"""Encrypted distributed web sessions using an operator-owned PostgreSQL database.

No application schema, service-role credentials, runtime DDL, or network Auth
request is used in a transaction. SQL expiry and fenced refresh leases are
authoritative across workers; ciphertext is bound to origin and record ID.
"""
import asyncio
import hashlib
import json
import re
import secrets
import ssl
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from urllib.parse import unquote, urlsplit

import asyncpg
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


class PostgresSessionStore:
    @classmethod
    async def open(cls, dsn, key, binding, ca_file=None):
        pool = None
        try:
            uri = urlsplit(dsn)
            user = unquote(uri.username or "")
            password = unquote(uri.password or "")
            if (uri.scheme not in ("postgres", "postgresql") or not uri.hostname
                    or not re.fullmatch(r"[a-zA-Z0-9.-]{1,253}", uri.hostname)
                    or not re.fullmatch(r"thinkframe_session_login(?:_[a-z0-9_]+)?", user)
                    or not password or not re.fullmatch(r"/[a-zA-Z0-9_-]{1,63}", uri.path)
                    or uri.query or uri.fragment or not re.fullmatch(r"[0-9a-fA-F]{64}", key)):
                raise ValueError("Invalid session configuration")
            context = ssl.create_default_context(cafile=ca_file or None)
            context.minimum_version = ssl.TLSVersion.TLSv1_2
            pool = await asyncpg.create_pool(
                host=uri.hostname, port=uri.port or 5432, user=user, password=password,
                database=uri.path[1:], ssl=context, min_size=1, max_size=4,
                timeout=3, command_timeout=2, statement_cache_size=0,
                server_settings={"application_name": "thinkframe_web_sessions",
                                 "search_path": "pg_catalog",
                                 "statement_timeout": "2000", "lock_timeout": "500"})
            store = cls(pool, key, binding)
            async with store.connection() as db:
                await db.execute("""INSERT INTO thinkframe_sessions.meta(namespace, payload)
                    VALUES($1,$2) ON CONFLICT(namespace) DO NOTHING""",
                    store.namespace, store.seal("meta", "binding", {"version": 1}))
                payload = await db.fetchval(
                    "SELECT payload FROM thinkframe_sessions.meta WHERE namespace=$1", store.namespace)
                if store.unseal("meta", "binding", payload) != {"version": 1}:
                    raise ValueError("Session binding invalid")
            return store
        except BaseException as exc:
            if pool is not None:
                pool.terminate()
            if isinstance(exc, (asyncio.CancelledError, KeyboardInterrupt, SystemExit)):
                raise
            raise RuntimeError("Distributed session storage unavailable") from None

    def __init__(self, pool, key, binding):
        self.pool = pool
        self.binding = ("thinkframe-postgres-session-v1\0" + binding).encode()
        self.namespace = hashlib.sha256(self.binding).hexdigest()
        self.cipher = AESGCM(bytes.fromhex(key))

    def aad(self, kind, identifier):
        return self.binding + b"\0" + kind.encode("ascii") + b"\0" + identifier.encode("ascii")

    def seal(self, kind, identifier, record):
        raw = json.dumps(record, separators=(",", ":"), allow_nan=False).encode()
        if len(raw) > 48 * 1024:
            raise RuntimeError("Session record too large")
        nonce = secrets.token_bytes(12)
        return nonce + self.cipher.encrypt(nonce, raw, self.aad(kind, identifier))

    def unseal(self, kind, identifier, payload):
        try:
            if not isinstance(payload, bytes) or not 28 <= len(payload) <= 48 * 1024 + 28:
                raise ValueError
            value = json.loads(self.cipher.decrypt(payload[:12], payload[12:], self.aad(kind, identifier)))
            if not isinstance(value, dict):
                raise ValueError
            return value
        except (InvalidTag, ValueError, TypeError, UnicodeError):
            raise RuntimeError("Distributed session authentication failed") from None

    @asynccontextmanager
    async def connection(self):
        try:
            async with self.pool.acquire(timeout=2) as db:
                yield db
        except (asyncpg.PostgresError, asyncpg.InterfaceError, OSError, TimeoutError):
            raise RuntimeError("Distributed session storage unavailable") from None

    async def create(self, kind, identifier, record, expires, *, capacity):
        payload = self.seal(kind, identifier, record)
        expiry = datetime.fromtimestamp(expires, timezone.utc)
        async with self.connection() as db, db.transaction():
            # Serialize capacity admission without holding a lock across Auth.
            await db.fetchval("SELECT namespace FROM thinkframe_sessions.meta WHERE namespace=$1 FOR UPDATE",
                              self.namespace)
            await db.execute("""DELETE FROM thinkframe_sessions.records
                WHERE namespace=$1 AND kind=$2 AND expires<=clock_timestamp()""", self.namespace, kind)
            count = await db.fetchval("""SELECT count(*) FROM thinkframe_sessions.records
                WHERE namespace=$1 AND kind=$2""", self.namespace, kind)
            if count >= capacity:
                raise RuntimeError("Distributed session capacity reached")
            inserted = await db.fetchval("""INSERT INTO thinkframe_sessions.records
                (namespace,kind,identifier,expires,payload)
                SELECT $1,$2,$3,$4::timestamptz,$5 WHERE $4::timestamptz>clock_timestamp()
                RETURNING identifier""", self.namespace, kind, identifier, expiry, payload)
            if inserted is None:
                raise RuntimeError("Session expired")

    async def read(self, kind, identifier):
        async with self.connection() as db:
            payload = await db.fetchval("""SELECT payload FROM thinkframe_sessions.records
                WHERE namespace=$1 AND kind=$2 AND identifier=$3 AND expires>clock_timestamp()""",
                self.namespace, kind, identifier)
        return (payload, self.unseal(kind, identifier, payload)) if payload is not None else None

    async def pop(self, kind, identifier):
        async with self.connection() as db:
            payload = await db.fetchval("""DELETE FROM thinkframe_sessions.records
                WHERE namespace=$1 AND kind=$2 AND identifier=$3
                RETURNING CASE WHEN expires>clock_timestamp() THEN payload ELSE NULL END""",
                self.namespace, kind, identifier)
        return self.unseal(kind, identifier, payload) if payload is not None else None

    async def acquire(self, identifier, token, seconds=30):
        async with self.connection() as db, db.transaction():
            await db.execute("""DELETE FROM thinkframe_sessions.leases
                WHERE namespace=$1 AND expires<=clock_timestamp()""", self.namespace)
            acquired = await db.fetchval("""INSERT INTO thinkframe_sessions.leases AS l
                (namespace,identifier,token,expires)
                SELECT $1,$2,$3,clock_timestamp()+make_interval(secs=>$4::double precision)
                WHERE EXISTS (SELECT 1 FROM thinkframe_sessions.records
                    WHERE namespace=$1 AND kind='session' AND identifier=$2 AND expires>clock_timestamp())
                ON CONFLICT(namespace,identifier) DO UPDATE SET token=excluded.token,expires=excluded.expires
                WHERE l.expires<=clock_timestamp() RETURNING token""",
                self.namespace, identifier, token, float(seconds))
            return acquired == token

    async def release(self, identifier, token):
        async with self.connection() as db:
            await db.execute("""DELETE FROM thinkframe_sessions.leases
                WHERE namespace=$1 AND identifier=$2 AND token=$3""", self.namespace, identifier, token)

    async def replace(self, identifier, token, expected, record):
        payload = self.seal("session", identifier, record)
        async with self.connection() as db, db.transaction():
            lease = await db.fetchval("""SELECT token FROM thinkframe_sessions.leases
                WHERE namespace=$1 AND identifier=$2 AND token=$3
                AND expires>clock_timestamp() FOR UPDATE""", self.namespace, identifier, token)
            if lease != token:
                return None
            return await db.fetchval("""UPDATE thinkframe_sessions.records r SET payload=$4
                WHERE namespace=$1 AND kind='session' AND identifier=$2 AND payload=$3
                AND expires>clock_timestamp() AND EXISTS (SELECT 1 FROM thinkframe_sessions.leases l
                    WHERE l.namespace=r.namespace AND l.identifier=r.identifier AND l.token=$5
                    AND l.expires>clock_timestamp()) RETURNING payload""",
                self.namespace, identifier, expected, payload, token)

    async def valid(self, identifier, token, payload):
        async with self.connection() as db:
            return await db.fetchval("""SELECT EXISTS (SELECT 1 FROM thinkframe_sessions.records r
                JOIN thinkframe_sessions.leases l USING(namespace,identifier)
                WHERE r.namespace=$1 AND r.kind='session' AND r.identifier=$2 AND r.payload=$3
                AND r.expires>clock_timestamp() AND l.token=$4 AND l.expires>clock_timestamp())""",
                self.namespace, identifier, payload, token)

    async def invalidate(self, identifier, expected):
        async with self.connection() as db:
            await db.execute("""DELETE FROM thinkframe_sessions.records
                WHERE namespace=$1 AND kind='session' AND identifier=$2 AND payload=$3""",
                self.namespace, identifier, expected)

    async def close(self):
        try:
            async with asyncio.timeout(5):
                await self.pool.close()
        except TimeoutError:
            self.pool.terminate()
