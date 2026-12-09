"""Network access: read a server's certificate chain, download certificates, query crt.sh.

Every connection is checked against an address policy first. By default the checker refuses
private, loopback, link-local and other non-public addresses, so a name in a request cannot be
used to reach the cloud host's own network (set ALLOW_PRIVATE_TARGETS=true only when the
function app is VNet-integrated on purpose to check internal sites).
"""
from __future__ import annotations

import ipaddress
import json
import select
import socket
import threading
import time
from dataclasses import dataclass, field
from typing import Callable, Optional
from urllib.parse import urlencode, urlsplit

import requests
from cryptography import x509
from OpenSSL import SSL

from .certs import parse_any

USER_AGENT = "p256-chain-check/1.0 (+ITA-2026-12-01)"
MAX_DOWNLOAD = 2 * 1024 * 1024          # a CA certificate is a few KB
MAX_CT_JSON = 200 * 1024 * 1024         # crt.sh JSON for a very large domain


class Blocked(Exception):
    """The target resolves to an address the policy does not allow."""


@dataclass
class NetPolicy:
    allow_private: bool = False
    # test hook: hostname -> (ip, port) to connect to instead of DNS
    overrides: dict = field(default_factory=dict)

    def resolve(self, host: str, port: int) -> tuple[str, int]:
        if host in self.overrides:
            ip, oport = self.overrides[host]
            if not self.allow_private and not _public(ip):
                raise Blocked(f"{host} resolves to a non-public address ({ip})")
            return ip, oport
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        except socket.gaierror as e:
            raise OSError(f"DNS lookup failed: {e}") from e
        allowed, refused = [], []
        for info in infos:
            ip = info[4][0]
            (allowed if self.allow_private or _public(ip) else refused).append(ip)
        if not allowed:
            raise Blocked(f"{host} resolves to a non-public address ({', '.join(sorted(set(refused)))})")
        return allowed[0], port


def _public(ip: str) -> bool:
    a = ipaddress.ip_address(ip.split("%")[0])
    if getattr(a, "ipv4_mapped", None):
        a = a.ipv4_mapped
    return not (a.is_private or a.is_loopback or a.is_link_local or a.is_multicast
                or a.is_reserved or a.is_unspecified or getattr(a, "is_site_local", False))


def fetch_chain(host: str, port: int, timeout: float, policy: NetPolicy) -> list[x509.Certificate]:
    """The certificates the server sends in the TLS handshake (no validation: we only read them)."""
    ip, cport = policy.resolve(host, port)
    deadline = time.monotonic() + timeout
    sock = socket.create_connection((ip, cport), timeout=timeout)
    try:
        sock.setblocking(False)
        ctx = SSL.Context(SSL.TLS_CLIENT_METHOD)
        ctx.set_verify(SSL.VERIFY_NONE, lambda *a: True)
        conn = SSL.Connection(ctx, sock)
        try:
            conn.set_tlsext_host_name(host.encode("idna"))
        except Exception:
            pass
        conn.set_connect_state()
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError("TLS handshake timed out")
            try:
                conn.do_handshake()
                break
            except SSL.WantReadError:
                select.select([sock], [], [], left)
            except SSL.WantWriteError:
                select.select([], [sock], [], left)
        chain = conn.get_peer_cert_chain() or []
        out = [c.to_cryptography() for c in chain]
        try:
            conn.shutdown()
        except Exception:
            pass
        return out
    finally:
        sock.close()


class Downloader:
    """HTTP downloads with retries, a per-run cache, and a limit on parallel calls to crt.sh."""

    def __init__(self, policy: NetPolicy, timeout: float = 60, tries: int = 3, retry_wait: float = 10,
                 crtsh_parallel: int = 2, enabled: bool = True,
                 sleep: Callable[[float], None] = time.sleep):
        self.policy = policy
        self.timeout = timeout
        self.tries = tries
        self.retry_wait = retry_wait
        self.enabled = enabled
        self.sleep = sleep
        self.session = requests.Session()
        self.session.headers["User-Agent"] = USER_AGENT
        self._cache: dict[str, Optional[bytes]] = {}
        self._lock = threading.Lock()
        self._crtsh = threading.Semaphore(crtsh_parallel)
        self.ct_base = ""   # set by CTClient so a stand-in for crt.sh is rate-limited too

    def _check_url(self, url: str) -> None:
        u = urlsplit(url)
        if u.scheme not in ("http", "https") or not u.hostname:
            raise Blocked(f"unsupported URL {url!r}")
        self.policy.resolve(u.hostname, u.port or (443 if u.scheme == "https" else 80))

    def get(self, url: str, limit: int = MAX_DOWNLOAD, timeout: Optional[float] = None) -> Optional[bytes]:
        """Bytes at url, or None after `tries` failures (remembered for the rest of the run)."""
        if not self.enabled or not url:
            return None
        with self._lock:
            if url in self._cache:
                return self._cache[url]
        is_crtsh = (urlsplit(url).hostname or "") == "crt.sh" or bool(self.ct_base and url.startswith(self.ct_base))
        data = None
        for attempt in range(1, self.tries + 1):
            try:
                self._check_url(url)
                if is_crtsh:
                    with self._crtsh:
                        data = self._get_once(url, limit, timeout)
                else:
                    data = self._get_once(url, limit, timeout)
                if data:
                    break
            except Blocked:
                data = None
                break
            except Exception:
                data = None
            if attempt < self.tries:
                self.sleep(attempt * self.retry_wait)   # crt.sh limits how fast it may be called
        with self._lock:
            self._cache[url] = data
        return data

    def _get_once(self, url: str, limit: int, timeout: Optional[float]) -> Optional[bytes]:
        with self.session.get(url, timeout=timeout or self.timeout, stream=True, allow_redirects=True) as r:
            if r.status_code != 200:
                return None
            buf = bytearray()
            for chunk in r.iter_content(65536):
                buf += chunk
                if len(buf) > limit:
                    return None
            return bytes(buf)

    def certs(self, url: str) -> list[x509.Certificate]:
        return parse_any(self.get(url) or b"")


class CTClient:
    """Certificate Transparency search through crt.sh."""

    def __init__(self, dl: Downloader, base_url: str = "https://crt.sh/", timeout: float = 300,
                 tries: int = 3, retry_wait: float = 15):
        self.dl = dl
        self.base = base_url if base_url.endswith("/") else base_url + "/"
        dl.ct_base = self.base
        self.timeout = timeout
        self.tries = tries
        self.retry_wait = retry_wait

    def search(self, query: str) -> Optional[list]:
        """Unexpired certificates matching query (crt.sh JSON), or None if crt.sh did not answer
        with a complete JSON array after `tries` attempts. Never returns [] for a failure."""
        url = self.base + "?" + urlencode({"q": query, "output": "json", "exclude": "expired",
                                           "deduplicate": "Y"})
        for attempt in range(1, self.tries + 1):
            try:
                self.dl._check_url(url)
                data = self.dl._get_once(url, MAX_CT_JSON, self.timeout)
                if data is not None:
                    parsed = json.loads(data.decode("utf-8", "replace"))
                    if isinstance(parsed, list):
                        return parsed
            except Blocked:
                return None
            except Exception:
                pass
            if attempt < self.tries:
                self.dl.sleep(attempt * self.retry_wait)
        return None

    def cert_url(self, crtsh_id: int) -> str:
        return f"{self.base}?d={crtsh_id}"
