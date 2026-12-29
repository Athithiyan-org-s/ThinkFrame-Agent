"""Optional Redis wake hints and display observations, never execution authority."""
import asyncio
import hashlib
import os
import re
from contextlib import asynccontextmanager, suppress
from time import monotonic, time_ns

SOCKET = "/run/thinkframe/redis/redis.sock"


def enabled():
    return os.getenv("THINKFRAME_REDIS_ENABLED") == "true"


def _namespace():
    namespace = os.getenv("THINKFRAME_REDIS_NAMESPACE", "local")
    if not re.fullmatch(r"[a-z0-9-]{1,40}", namespace):
        raise ValueError("Invalid coordination namespace")
    return namespace


def _channel():
    return f"thinkframe:{_namespace()}:job-wakeup:v1"


@asynccontextmanager
async def _connection():
    from redis.asyncio import Redis
    client = Redis(unix_socket_path=SOCKET, socket_connect_timeout=0.2,
                   socket_timeout=6, max_connections=2, decode_responses=False)
    try:
        yield client
    finally:
        with suppress(Exception):
            await client.aclose()


class _RetryWindow:
    """Bound repeated socket failures without ever delaying a SQL claim."""

    def __init__(self):
        self.retry_at = 0.0
        self.delay = 0.25

    def available(self):
        return monotonic() >= self.retry_at

    def failed(self):
        # Count concurrent failures during one outage as one retry window.
        now = monotonic()
        if now >= self.retry_at:
            self.retry_at = now + self.delay
            self.delay = min(5.0, self.delay * 2)

    def connected(self):
        self.retry_at = 0.0
        self.delay = 0.25


# A denied publish must not disable an independently authorized consumer.
_publisher = _RetryWindow()
_consumer = _RetryWindow()


async def signal_job():
    """After a confirmed database commit, signal without payload or authority."""
    if not enabled() or not _publisher.available():
        return
    try:
        async with asyncio.timeout(0.2), _connection() as client:
            # One bounded item. TTL prevents a stale hint after service restart.
            async with client.pipeline(transaction=True) as pipe:
                pipe.lpush(_channel(), b"wake")
                pipe.ltrim(_channel(), 0, 0)
                pipe.expire(_channel(), 10)
                await pipe.execute()
        _publisher.connected()
    except Exception:
        # A missed signal never makes a committed SQL operation fail.
        _publisher.failed()


async def wait_for_job(stop: asyncio.Event, delay: float):
    """Always return to the authoritative PostgreSQL claim within delay."""
    if not 0.1 <= delay <= 5:
        raise ValueError("Invalid poll delay")
    if stop.is_set():
        return
    started = monotonic()

    async def wait_redis():
        try:
            async with asyncio.timeout(delay), _connection() as client:
                channel = _channel()
                reply = await client.blpop(channel, timeout=delay)
                _consumer.connected()
                # Only a recognized hint may shorten the normal poll interval.
                return (isinstance(reply, (tuple, list)) and len(reply) == 2
                        and reply[0] == channel.encode("ascii") and reply[1] == b"wake")
        except TimeoutError:
            # BLPOP reaching its poll deadline is expected on an idle queue.
            return False
        except Exception:
            _consumer.failed()
            return False

    if enabled() and _consumer.available():
        signal = asyncio.create_task(wait_redis())
        stopping = asyncio.create_task(stop.wait())
        try:
            done, _ = await asyncio.wait((signal, stopping), timeout=delay,
                                         return_when=asyncio.FIRST_COMPLETED)
            if stopping in done or (signal in done and signal.result()):
                return
        finally:
            for task in (signal, stopping):
                if not task.done():
                    task.cancel()
            await asyncio.gather(signal, stopping, return_exceptions=True)
    remaining = delay - (monotonic() - started)
    if remaining > 0 and not stop.is_set():
        with suppress(TimeoutError):
            await asyncio.wait_for(stop.wait(), timeout=remaining)


DISPLAY_HEALTH_TTL = 5

def _display_key(origin, workspace):
    # Do not use this cache for authorization, routing, quota or dispatch.
    # The deployment generation must change when the local model/config changes.
    revision = os.getenv("THINKFRAME_REDIS_CACHE_REVISION", "")
    if not enabled() or not re.fullmatch(r"[a-f0-9]{64}",revision):
        return None
    scope = hashlib.sha256((origin+"\x00"+str(workspace)).encode("utf-8")).hexdigest()
    return f"thinkframe:{_namespace()}:display-health:v1:{revision}:{scope}"


async def display_health(origin, workspace, probe, *, fresh=False):
    """An optional five-second UI-only observation, called after live auth.

    No prompt, credential, model output, membership or entitlement is cached.
    Redis errors and malformed/expired entries always return to the live probe.
    """
    try:
        key = _display_key(origin,workspace)
    except ValueError:
        key = None
    if key and not fresh:
        try:
            async with asyncio.timeout(0.15), _connection() as client:
                # Read one extra byte to detect oversized entries without fetching them.
                value = await client.getrange(key, 0, 48)
                if isinstance(value,bytes) and len(value)<=48:
                    status,stamp = value.decode("ascii").split(":")
                    if status in ("ready","unavailable") and re.fullmatch(r"[0-9]{13}",stamp):
                        observed = int(stamp)
                        age = time_ns()//1_000_000-observed
                        if 0<=age<DISPLAY_HEALTH_TTL*1000:
                            return status,observed,True
        except Exception:
            pass
    state = await probe()
    observed = time_ns()//1_000_000
    if key and state in ("ready","unavailable"):
        try:
            async with asyncio.timeout(0.15), _connection() as client:
                await client.set(key,f"{state}:{observed}".encode("ascii"),ex=DISPLAY_HEALTH_TTL)
        except Exception:
            pass
    return state,observed,False
