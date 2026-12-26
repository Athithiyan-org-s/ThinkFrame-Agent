"""Single-process sessions: local HTTP preview or explicitly configured direct TLS."""

import asyncio
import base64
import binascii
import hashlib
import inspect
import json
import math
import os
import re
import secrets
import time
from contextlib import suppress
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID

import httpx
from fastapi import HTTPException, Request
from fastapi.responses import Response

from web_session_store import SessionStore, SharedSessionStore

SESSION_COOKIE = "tf-preview-session"
CSRF_COOKIE = "tf-preview-csrf"
FLOW_COOKIE = "tf-preview-flow"
SESSION_SECONDS = 8 * 3600
FLOW_SECONDS = 15 * 60
MAX_SESSIONS = 512
LOOPBACK = {"127.0.0.1", "localhost"}


def local_origin(value: str) -> str:
    try:
        url = urlsplit(value)
        if (url.scheme == "http" and url.hostname in LOOPBACK and url.port
                and not (url.username or url.password or url.path or url.query or url.fragment)):
            return value
    except ValueError:
        pass
    raise HTTPException(503, "Preview requires an explicit loopback HTTP origin")


def https_enabled() -> bool:
    return os.getenv("PYTHON_WEB_HTTPS_ENABLED") == "true"


def https_origin(value: str) -> str:
    # Require a canonical origin, not a path, wildcard, forwarded host or
    # user-controlled redirect. Default HTTPS port is omitted in Origin.
    try:
        url = urlsplit(value)
        host = url.hostname
        port = url.port
        if (url.scheme == "https" and host
                and re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?", host)
                and all(label and not label.startswith("-") and not label.endswith("-")
                        and len(label) <= 63 for label in host.split("."))
                and not (url.username or url.password or url.path or url.query or url.fragment)
                and (port is None or 1 <= port <= 65535)):
            origin = "https://" + host + (f":{port}" if port not in (None, 443) else "")
            if value == origin or (port == 443 and value == origin + ":443"):
                return origin
    except ValueError:
        pass
    raise HTTPException(503, "Direct TLS requires an explicit HTTPS origin")


def web_origin() -> str:
    value = os.getenv("PYTHON_WEB_ORIGIN", "http://127.0.0.1:8010")
    return https_origin(value) if https_enabled() else local_origin(value)


def supabase_origin() -> str:
    value = os.getenv("SUPABASE_URL", "").rstrip("/")
    return https_origin(value) if https_enabled() else local_origin(value)


def public_key(key: str) -> bool:
    if key.startswith("sb_publishable_") and len(key) > 15:
        return True
    try:
        _, payload, _ = key.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        return isinstance(claims, dict) and claims.get("role") == "anon"
    except (ValueError, UnicodeError, binascii.Error):
        return False


def token(value: object) -> str:
    if not isinstance(value, str) or not 1 <= len(value) <= 16384 or not value.isascii() or any(c.isspace() for c in value):
        raise HTTPException(502, "Invalid authentication response")
    return value


def random_id() -> str:
    return secrets.token_urlsafe(32)


def session_key() -> str | None:
    value = os.getenv("PYTHON_WEB_SESSION_KEY")
    filename = os.getenv("PYTHON_WEB_SESSION_KEY_FILE")
    if not filename:
        return value
    if value is not None:
        raise RuntimeError("Configure one session key source")
    try:
        with Path(filename).open("rb") as stream:
            raw = stream.read(67)
        key = raw.decode("ascii").rstrip("\r\n")
        if len(raw) > 66 or not re.fullmatch(r"[0-9a-fA-F]{64}", key):
            raise ValueError
        return key
    except (OSError, ValueError):
        raise RuntimeError("Session key file is unavailable") from None


def required_session_key() -> str:
    key = session_key()
    if not key:
        raise RuntimeError("Encrypted session storage requires a key")
    return key


def valid_id(value: str | None) -> bool:
    return bool(value and len(value) == 43 and value.isascii() and all(c.isalnum() or c in "-_" for c in value))


def set_cookie(response: Response, name: str, value: str, age: int) -> None:
    # Host-only cookies; never downgrade TLS-mode cookies to insecure ones.
    response.set_cookie(name, value, httponly=True, secure=https_enabled(), samesite="lax", max_age=age, path="/")


def clear_cookie(response: Response, name: str) -> None:
    response.delete_cookie(name, httponly=True, secure=https_enabled(), samesite="lax", path="/")


@dataclass
class Session:
    access: str = field(repr=False)
    refresh: str = field(repr=False)
    refresh_at: float
    expires: float
    user_id: UUID
    recovery: bool = False
    active_workspace: UUID | None = None
    lock: asyncio.Lock = field(default_factory=asyncio.Lock, repr=False)
    identifier: str | None = field(default=None, repr=False)


@dataclass
class Flow:
    verifier: str = field(repr=False)
    recovery: bool
    expires: float


class Auth:
    def __init__(self, transport: httpx.AsyncBaseTransport | None = None):
        self.transport = transport
        self.sessions: dict[str, Session] = {}
        self.flows: dict[str, Flow] = {}
        self.store: SessionStore | None = None

    def open_store(self) -> None:
        path, key = os.getenv("PYTHON_WEB_SESSION_DB"), session_key()
        if https_enabled():
            web_origin()
            supabase_origin()
            if not public_key(os.getenv("SUPABASE_PUBLIC_KEY", "")):
                raise RuntimeError("Direct TLS requires configured public Auth credentials")
            if not path or not key:
                raise RuntimeError("Direct TLS requires encrypted session storage")
        if not path and not key:
            return
        if not path or not key:
            raise RuntimeError("Both session database and key must be configured")
        try:
            self.store = SessionStore(path, key, web_origin() + "|" + supabase_origin())
            saved = self.store.load()
            for name in ("sessions", "flows"):
                if not isinstance(saved[name], dict) or len(saved[name]) > MAX_SESSIONS:
                    raise ValueError("Invalid session snapshot")
                for identifier, row in saved[name].items():
                    if not valid_id(identifier) or not isinstance(row, dict) or type(row.get("expires")) not in (int, float) or not math.isfinite(row["expires"]):
                        raise ValueError("Invalid session snapshot")
                    if row["expires"] <= time.time():
                        continue
                    if type(row.get("recovery")) is not bool:
                        raise ValueError("Invalid session snapshot")
                    if name == "flows":
                        if not valid_id(row.get("verifier")) or row["expires"] > time.time() + FLOW_SECONDS:
                            raise ValueError("Invalid verification flow")
                        self.flows[identifier] = Flow(row["verifier"], row["recovery"], row["expires"])
                    else:
                        if type(row.get("refresh_at")) not in (int, float) or not math.isfinite(row["refresh_at"]) or row["expires"] > time.time() + SESSION_SECONDS:
                            raise ValueError("Invalid session expiry")
                        self.sessions[identifier] = Session(token(row["access"]), token(row["refresh"]), row["refresh_at"], row["expires"], UUID(row["user_id"]), row["recovery"], UUID(row["active_workspace"]) if row["active_workspace"] else None)
            self.persist()
        except Exception:
            self.close_store()
            raise RuntimeError("Encrypted session storage could not be opened") from None

    def close_store(self) -> None:
        if self.store is not None:
            self.store.close()
            self.store = None
        self.sessions.clear()
        self.flows.clear()

    async def open_store_async(self):
        self.open_store()

    async def close_store_async(self):
        self.close_store()

    async def drop_session_async(self, identifier):
        return self.drop_session(identifier)

    async def drop_flow_async(self, identifier):
        return self.drop_flow(identifier)

    async def begin_flow_async(self, recovery):
        return self.begin_flow(recovery)

    async def select_workspace_async(self, session, workspace):
        self.select_workspace(session, workspace)

    def require_store(self) -> None:
        if self.store is not None and self.store.failed:
            raise HTTPException(503, "Session storage unavailable")

    def persist(self) -> None:
        self.require_store()
        if self.store is None:
            return
        try:
            self.store.save({"sessions": {key: {"access": row.access, "refresh": row.refresh, "refresh_at": row.refresh_at,
                "expires": row.expires, "user_id": str(row.user_id), "recovery": row.recovery,
                "active_workspace": str(row.active_workspace) if row.active_workspace else None} for key, row in self.sessions.items()},
                "flows": {key: {"verifier": row.verifier, "recovery": row.recovery, "expires": row.expires} for key, row in self.flows.items()}})
        except RuntimeError:
            self.sessions.clear()
            self.flows.clear()
            raise HTTPException(503, "Session storage unavailable") from None

    def drop_session(self, identifier: str):
        self.require_store()
        session = self.sessions.pop(identifier, None)
        if session is not None:
            self.persist()
        return session

    def drop_flow(self, identifier: str):
        self.require_store()
        flow = self.flows.pop(identifier, None)
        if flow is not None:
            self.persist()
        return flow

    def select_workspace(self, session: Session, workspace: UUID | None) -> None:
        self.require_store()
        if not any(row is session for row in self.sessions.values()):
            raise HTTPException(401, "Sign in required")
        if session.active_workspace != workspace:
            session.active_workspace = workspace
            self.persist()

    def prune(self, records: dict) -> None:
        self.require_store()
        now = time.time()
        expired = [key for key, row in records.items() if row.expires <= now]
        for key in expired:
            records.pop(key, None)
        if expired:
            self.persist()

    async def call(self, method: str, path: str, *, body=None, bearer=None, params=None) -> dict:
        origin = supabase_origin()
        key = os.getenv("SUPABASE_PUBLIC_KEY", "")
        if not public_key(key):
            raise HTTPException(503, "Preview Auth not configured")
        headers = {"apikey": key, "Authorization": "Bearer " + (bearer or key)}
        try:
            async with httpx.AsyncClient(base_url=origin, transport=self.transport, timeout=10,
                                         follow_redirects=False, trust_env=False) as client:
                async with client.stream(method, "/auth/v1" + path, headers=headers, json=body, params=params) as response:
                    if response.status_code in (400, 401, 403, 422):
                        raise HTTPException(401, "Authentication request rejected")
                    if response.status_code == 429:
                        raise HTTPException(429, "Try again later")
                    if not response.is_success:
                        raise HTTPException(503, "Authentication unavailable")
                    data = bytearray()
                    async for chunk in response.aiter_bytes():
                        data.extend(chunk)
                        if len(data) > 128 * 1024:
                            raise HTTPException(502, "Invalid authentication response")
            result = json.loads(data) if data else {}
            if not isinstance(result, dict):
                raise ValueError("not an object")
            return result
        except (httpx.HTTPError, ValueError, UnicodeError):
            raise HTTPException(503, "Authentication unavailable") from None

    async def identity(self, access: str) -> UUID:
        user = await self.call("GET", "/user", bearer=access)
        if not user.get("email_confirmed_at") or user.get("is_anonymous") is True:
            raise HTTPException(401, "A verified account is required")
        try:
            return UUID(user["id"])
        except (KeyError, ValueError, TypeError, AttributeError):
            raise HTTPException(502, "Invalid authentication response") from None

    @staticmethod
    def credentials(data: dict) -> tuple[str, str, float]:
        access, refresh = token(data.get("access_token")), token(data.get("refresh_token"))
        expiry = data.get("expires_in")
        if type(expiry) is not int or not 1 <= expiry <= 86400:
            raise HTTPException(502, "Invalid authentication response")
        return access, refresh, time.time() + max(0, expiry - 30)

    async def start(self, data: dict, *, recovery: bool = False) -> str:
        access, refresh, refresh_at = self.credentials(data)
        user = await self.identity(access)
        self.prune(self.sessions)
        if len(self.sessions) >= MAX_SESSIONS:
            raise HTTPException(503, "Preview session capacity reached")
        identifier = random_id()
        self.sessions[identifier] = Session(access, refresh, refresh_at, time.time() + SESSION_SECONDS, user, recovery)
        self.persist()
        return identifier

    async def current(self, request: Request, *, recovery: bool = False) -> Session:
        self.prune(self.sessions)
        identifier = request.cookies.get(SESSION_COOKIE, "")
        session = self.sessions.get(identifier)
        if session is None or session.recovery != recovery:
            raise HTTPException(401, "Sign in required")
        async with session.lock:
            if self.sessions.get(identifier) is not session or session.expires <= time.time():
                raise HTTPException(401, "Sign in required")
            refreshing = time.time() >= session.refresh_at
            try:
                if refreshing:
                    refreshed = await self.call("POST", "/token", params={"grant_type": "refresh_token"}, body={"refresh_token": session.refresh})
                    if self.sessions.get(identifier) is not session:
                        raise HTTPException(401, "Sign in required")
                    session.access, session.refresh, session.refresh_at = self.credentials(refreshed)
                    self.persist()
                if await self.identity(session.access) != session.user_id or self.sessions.get(identifier) is not session:
                    raise HTTPException(401, "Session identity changed")
            except HTTPException as exc:
                if refreshing or exc.status_code in (401, 502):
                    self.drop_session(identifier)
                raise
        return session

    def begin_flow(self, recovery: bool) -> tuple[str, dict]:
        self.prune(self.flows)
        if len(self.flows) >= MAX_SESSIONS:
            raise HTTPException(503, "Preview verification capacity reached")
        identifier, verifier = random_id(), random_id()
        self.flows[identifier] = Flow(verifier, recovery, time.time() + FLOW_SECONDS)
        self.persist()
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
        return identifier, {"code_challenge": challenge, "code_challenge_method": "s256"}

    async def exchange(self, request: Request, code: str) -> tuple[str, bool]:
        self.prune(self.flows)
        flow = await self.drop_flow_async(request.cookies.get(FLOW_COOKIE, ""))
        if flow is None or not 1 <= len(code) <= 1024:
            raise HTTPException(401, "Verification expired; request a new link")
        data = await self.call("POST", "/token", params={"grant_type": "pkce"}, body={"auth_code": code, "code_verifier": flow.verifier})
        return await self.start(data, recovery=flow.recovery), flow.recovery


class SharedAuth(Auth):
    """Direct TLS sessions shared by multiple Python workers on one host."""

    def __init__(self, transport=None):
        super().__init__(transport)
        self.shared: SharedSessionStore | None = None

    def open_store(self):
        if not https_enabled() or os.getenv("PYTHON_WEB_SESSION_DB"):
            raise RuntimeError("Shared sessions require direct TLS and a separate session database")
        if not public_key(os.getenv("SUPABASE_PUBLIC_KEY", "")):
            raise RuntimeError("Direct TLS requires public Auth credentials")
        try:
            self.shared = SharedSessionStore(
                os.environ["PYTHON_WEB_SESSION_SHARED_DB"],
                required_session_key(), web_origin() + "|" + supabase_origin())
        except Exception:
            raise RuntimeError("Shared session storage could not be opened") from None

    def close_store(self):
        if self.shared is not None:
            self.shared.close()
            self.shared = None

    def database(self):
        if self.shared is None:
            raise HTTPException(503, "Session storage unavailable")
        return self.shared

    async def store_call(self, method, *args, **kwargs):
        result = getattr(self.database(), method)(*args, **kwargs)
        return await result if inspect.isawaitable(result) else result

    @staticmethod
    def session_record(session, *, pending=False):
        return {"access": session.access, "refresh": session.refresh, "refresh_at": session.refresh_at,
                "expires": session.expires, "user_id": str(session.user_id), "recovery": session.recovery,
                "active_workspace": str(session.active_workspace) if session.active_workspace else None,
                "refresh_pending": pending}

    @staticmethod
    def decode_session(identifier, row):
        try:
            if (set(row) != {"access", "refresh", "refresh_at", "expires", "user_id", "recovery",
                             "active_workspace", "refresh_pending"}
                    or type(row["recovery"]) is not bool or type(row["refresh_pending"]) is not bool
                    or any(type(row[name]) not in (int, float) or not math.isfinite(row[name])
                           for name in ("expires", "refresh_at"))
                    or not time.time() < row["expires"] <= time.time() + SESSION_SECONDS):
                raise ValueError
            return Session(token(row["access"]), token(row["refresh"]), row["refresh_at"], row["expires"],
                           UUID(row["user_id"]), row["recovery"],
                           UUID(row["active_workspace"]) if row["active_workspace"] else None,
                           identifier=identifier)
        except (ValueError, TypeError, KeyError, AttributeError, HTTPException):
            raise HTTPException(401, "Sign in required") from None

    async def start(self, data, *, recovery=False):
        access, refresh, refresh_at = self.credentials(data)
        user = await self.identity(access)
        identifier = random_id()
        session = Session(access, refresh, refresh_at, time.time() + SESSION_SECONDS,
                          user, recovery, identifier=identifier)
        try:
            await self.store_call("create", "session", identifier, self.session_record(session),
                                   session.expires, capacity=MAX_SESSIONS)
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        return identifier

    async def current(self, request, *, recovery=False):
        identifier = request.cookies.get(SESSION_COOKIE, "")
        if not valid_id(identifier):
            raise HTTPException(401, "Sign in required")
        lease = random_id()
        expected, refreshing, acquired = None, False, False
        try:
            # Only one worker can rotate this session. Wait briefly for a
            # concurrent identity check; never retry a remote refresh.
            deadline = time.monotonic() + 2
            while not await self.store_call("acquire", identifier, lease):
                if await self.store_call("read", "session", identifier) is None:
                    raise HTTPException(401, "Sign in required")
                if time.monotonic() >= deadline:
                    raise HTTPException(503, "Session busy; try again")
                await asyncio.sleep(0.05)
            acquired = True
            stored = await self.store_call("read", "session", identifier)
            if stored is None:
                raise HTTPException(401, "Sign in required")
            expected, row = stored
            session = self.decode_session(identifier, row)
            if row["refresh_pending"]:
                await self.store_call("invalidate", identifier, expected)
                raise HTTPException(401, "Sign in required")
            if session.recovery != recovery:
                raise HTTPException(401, "Sign in required")
            async with asyncio.timeout(20):
                if time.time() >= session.refresh_at:
                    # Commit the pending marker before sending a refresh. A
                    # crashed/expired lease cannot cause a second worker to
                    # replay the old refresh token.
                    pending = await self.store_call("replace", identifier, lease, expected, self.session_record(session, pending=True))
                    if pending is None:
                        raise HTTPException(401, "Session changed")
                    expected, refreshing = pending, True
                    data = await self.call("POST", "/token", params={"grant_type": "refresh_token"},
                                           body={"refresh_token": session.refresh})
                    session.access, session.refresh, session.refresh_at = self.credentials(data)
                if await self.identity(session.access) != session.user_id:
                    raise HTTPException(401, "Session identity changed")
                if refreshing:
                    confirmed = await self.store_call("replace", identifier, lease, expected, self.session_record(session))
                    if confirmed is None:
                        raise HTTPException(401, "Session changed")
                    expected, refreshing = confirmed, False
                if not await self.store_call("valid", identifier, lease, expected):
                    raise HTTPException(401, "Session changed")
                return session
        except (RuntimeError, TimeoutError):
            if refreshing and expected is not None:
                with suppress(RuntimeError):
                    await self.store_call("invalidate", identifier, expected)
            raise HTTPException(503, "Session storage unavailable") from None
        except HTTPException as exc:
            if expected is not None and (refreshing or exc.status_code == 502):
                with suppress(RuntimeError):
                    await self.store_call("invalidate", identifier, expected)
            raise
        except asyncio.CancelledError:
            # A pending marker remains invalid on restart even if deletion
            # cannot be confirmed. Never replay an interrupted refresh.
            if refreshing and expected is not None:
                with suppress(RuntimeError):
                    await self.store_call("invalidate", identifier, expected)
            raise
        finally:
            if acquired:
                with suppress(RuntimeError):
                    await self.store_call("release", identifier, lease)

    def drop_session(self, identifier):
        if not valid_id(identifier):
            return None
        try:
            row = self.database().pop("session", identifier)
            return self.decode_session(identifier, row) if row is not None else None
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None

    def select_workspace(self, session, workspace):
        identifier = session.identifier
        if not valid_id(identifier):
            raise HTTPException(401, "Sign in required")
        db, lease = self.database(), random_id()
        acquired = False
        try:
            if not db.acquire(identifier, lease):
                raise HTTPException(503, "Session busy; try again")
            acquired = True
            stored = db.read("session", identifier)
            if stored is None:
                raise HTTPException(401, "Sign in required")
            expected, row = stored
            latest = self.decode_session(identifier, row)
            if row["refresh_pending"] or latest.user_id != session.user_id or latest.recovery != session.recovery:
                raise HTTPException(401, "Session changed")
            latest.active_workspace = workspace
            if db.replace(identifier, lease, expected, self.session_record(latest)) is None:
                raise HTTPException(401, "Session changed")
            session.active_workspace = workspace
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        finally:
            if acquired:
                with suppress(RuntimeError):
                    db.release(identifier, lease)

    def begin_flow(self, recovery):
        identifier, verifier = random_id(), random_id()
        expires = time.time() + FLOW_SECONDS
        try:
            self.database().create("flow", identifier,
                                   {"verifier": verifier, "recovery": recovery, "expires": expires},
                                   expires, capacity=MAX_SESSIONS)
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
        return identifier, {"code_challenge": challenge, "code_challenge_method": "s256"}

    def drop_flow(self, identifier):
        if not valid_id(identifier):
            return None
        try:
            row = self.database().pop("flow", identifier)
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        if row is None:
            return None
        if (set(row) != {"verifier", "recovery", "expires"} or not valid_id(row["verifier"])
                or type(row["recovery"]) is not bool or type(row["expires"]) not in (float, int)
                or not time.time() < row["expires"] <= time.time() + FLOW_SECONDS):
            raise HTTPException(401, "Verification expired; request a new link")
        return Flow(row["verifier"], row["recovery"], row["expires"])


class DistributedAuth(SharedAuth):
    """Multi-host TLS sessions; durable coordination in an isolated database."""

    async def open_store_async(self):
        if (not https_enabled() or os.getenv("PYTHON_WEB_SESSION_DB")
                or os.getenv("PYTHON_WEB_SESSION_SHARED_DB")
                or not public_key(os.getenv("SUPABASE_PUBLIC_KEY", ""))):
            raise RuntimeError("Distributed sessions require direct TLS and exclusive storage")
        from web_session_postgres import PostgresSessionStore
        try:
            self.shared = await PostgresSessionStore.open(
                os.environ["PYTHON_WEB_SESSION_POSTGRES_DSN"],
                required_session_key(), web_origin() + "|" + supabase_origin(),
                os.getenv("PYTHON_WEB_SESSION_POSTGRES_CA_FILE"))
        except Exception:
            raise RuntimeError("Distributed session storage could not be opened") from None

    async def close_store_async(self):
        if self.shared is not None:
            await self.shared.close()
            self.shared = None

    # The web lifecycle and routes use the asynchronous interface. Never
    # accidentally fall back to local session mutation in this configuration.
    def open_store(self):
        raise RuntimeError("Use asynchronous session storage")

    close_store = drop_session = drop_flow = begin_flow = select_workspace = open_store

    async def drop_session_async(self, identifier):
        if not valid_id(identifier):
            return None
        try:
            row = await self.store_call("pop", "session", identifier)
            return self.decode_session(identifier, row) if row is not None else None
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None

    async def select_workspace_async(self, session, workspace):
        identifier = session.identifier
        if not valid_id(identifier):
            raise HTTPException(401, "Sign in required")
        lease = random_id()
        acquired = False
        try:
            if not await self.store_call("acquire", identifier, lease):
                raise HTTPException(503, "Session busy; try again")
            acquired = True
            stored = await self.store_call("read", "session", identifier)
            if stored is None:
                raise HTTPException(401, "Sign in required")
            expected, row = stored
            latest = self.decode_session(identifier, row)
            if row["refresh_pending"] or latest.user_id != session.user_id or latest.recovery != session.recovery:
                raise HTTPException(401, "Session changed")
            latest.active_workspace = workspace
            if await self.store_call("replace", identifier, lease, expected, self.session_record(latest)) is None:
                raise HTTPException(401, "Session changed")
            session.active_workspace = workspace
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        finally:
            if acquired:
                with suppress(RuntimeError):
                    await self.store_call("release", identifier, lease)

    async def begin_flow_async(self, recovery):
        identifier, verifier = random_id(), random_id()
        expires = time.time() + FLOW_SECONDS
        try:
            await self.store_call("create", "flow", identifier,
                                   {"verifier": verifier, "recovery": recovery, "expires": expires},
                                   expires, capacity=MAX_SESSIONS)
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
        return identifier, {"code_challenge": challenge, "code_challenge_method": "s256"}

    async def drop_flow_async(self, identifier):
        if not valid_id(identifier):
            return None
        try:
            row = await self.store_call("pop", "flow", identifier)
        except RuntimeError:
            raise HTTPException(503, "Session storage unavailable") from None
        if row is None:
            return None
        if (set(row) != {"verifier", "recovery", "expires"} or not valid_id(row["verifier"])
                or type(row["recovery"]) is not bool or type(row["expires"]) not in (float, int)
                or not time.time() < row["expires"] <= time.time() + FLOW_SECONDS):
            raise HTTPException(401, "Verification expired; request a new link")
        return Flow(row["verifier"], row["recovery"], row["expires"])
