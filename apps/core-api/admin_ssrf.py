"""DNS-pinned SSRF protection for administrative outbound probes."""

from __future__ import annotations

import ipaddress
import socket
from dataclasses import dataclass
from urllib.parse import urlsplit

import httpx


_BLOCKED_NETS = (
    ipaddress.ip_network("0.0.0.0/8"),
    ipaddress.ip_network("10.0.0.0/8"),
    ipaddress.ip_network("100.64.0.0/10"),
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("169.254.0.0/16"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.0.0.0/24"),
    ipaddress.ip_network("192.168.0.0/16"),
    ipaddress.ip_network("198.18.0.0/15"),
    ipaddress.ip_network("224.0.0.0/4"),
    ipaddress.ip_network("240.0.0.0/4"),
    ipaddress.ip_network("::/128"),
    ipaddress.ip_network("::1/128"),
    ipaddress.ip_network("fc00::/7"),
    ipaddress.ip_network("fe80::/10"),
    ipaddress.ip_network("ff00::/8"),
)

_ALLOWED_LOCAL_INFERENCE_PORTS = frozenset({8080, 8081, 8088, 8090, 18080, 18088})


class SSRFBlockedError(ValueError):
    """Raised when an outbound URL violates SSRF or pinning policy."""


@dataclass(frozen=True)
class PinnedTarget:
    scheme: str
    hostname: str
    port: int
    pinned_ip: str
    path_and_query: str


def _is_blocked_ip(ip_str: str) -> bool:
    addr = ipaddress.ip_address(ip_str)
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
        addr = addr.ipv4_mapped
    return any(addr in net for net in _BLOCKED_NETS) or not addr.is_global


def resolve_and_pin_url(
    raw_url: str,
    *,
    allow_local_inference: bool = False,
    allowed_local_ports: frozenset[int] = _ALLOWED_LOCAL_INFERENCE_PORTS,
) -> PinnedTarget:
    """Validate URL scheme/host, resolve DNS once, and pin a safe IP."""
    parsed = urlsplit((raw_url or "").strip())
    scheme = parsed.scheme.lower()
    if scheme not in {"http", "https"}:
        raise SSRFBlockedError("Only http and https URLs are permitted")
    if parsed.username or parsed.password:
        raise SSRFBlockedError("Embedded URL credentials are not permitted")
    hostname = (parsed.hostname or "").strip().lower()
    if not hostname:
        raise SSRFBlockedError("Target hostname is required")
    port = parsed.port or (443 if scheme == "https" else 80)

    is_local_host = hostname in {"localhost", "127.0.0.1", "::1"}
    if allow_local_inference and is_local_host and port in allowed_local_ports and scheme == "http":
        pinned_ip = "::1" if hostname == "::1" else "127.0.0.1"
        path_q = parsed.path or "/"
        if parsed.query:
            path_q = f"{path_q}?{parsed.query}"
        return PinnedTarget(scheme=scheme, hostname=hostname, port=port, pinned_ip=pinned_ip, path_and_query=path_q)

    if scheme != "https":
        raise SSRFBlockedError("External outbound probes must use HTTPS")

    try:
        infos = socket.getaddrinfo(hostname, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise SSRFBlockedError(f"DNS resolution failed: {exc}") from exc

    resolved_ips: list[str] = []
    for _, _, _, _, sockaddr in infos:
        ip = sockaddr[0]
        if _is_blocked_ip(ip):
            raise SSRFBlockedError(f"Blocked non-public IP destination: {ip}")
        if ip not in resolved_ips:
            resolved_ips.append(ip)

    if not resolved_ips:
        raise SSRFBlockedError("No valid IP addresses resolved")

    path_q = parsed.path or "/"
    if parsed.query:
        path_q = f"{path_q}?{parsed.query}"
    return PinnedTarget(
        scheme=scheme,
        hostname=hostname,
        port=port,
        pinned_ip=resolved_ips[0],
        path_and_query=path_q,
    )


async def pinned_http_probe(
    raw_url: str,
    *,
    allow_local_inference: bool = False,
    timeout_seconds: float = 5.0,
    max_bytes: int = 65536,
) -> dict[str, object]:
    """Perform a DNS-pinned GET probe with redirects disabled and bounded body read."""
    target = resolve_and_pin_url(raw_url, allow_local_inference=allow_local_inference)
    host_literal = f"[{target.pinned_ip}]" if ":" in target.pinned_ip else target.pinned_ip
    connect_url = f"{target.scheme}://{host_literal}:{target.port}{target.path_and_query}"
    headers = {"Host": target.hostname}
    extensions = {"sni_hostname": target.hostname} if target.scheme == "https" else {}

    async with httpx.AsyncClient(
        timeout=httpx.Timeout(timeout_seconds),
        follow_redirects=False,
        trust_env=False,
        verify=True,
    ) as client:
        async with client.stream("GET", connect_url, headers=headers, extensions=extensions) as resp:
            if 300 <= resp.status_code < 400:
                raise SSRFBlockedError("Redirects are blocked for administrative probes")
            chunks: list[bytes] = []
            total = 0
            async for chunk in resp.aiter_bytes():
                total += len(chunk)
                if total > max_bytes:
                    raise SSRFBlockedError("Response exceeded maximum allowed probe size")
                chunks.append(chunk)
            return {
                "ok": 200 <= resp.status_code < 400,
                "status_code": resp.status_code,
                "pinned_ip": target.pinned_ip,
                "hostname": target.hostname,
                "bytes_read": total,
            }
