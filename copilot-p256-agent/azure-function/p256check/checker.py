"""The P-256 chain check: Python port of check-p256-chain.sh v2.3 (IT Advisory ITA-2026-12-01).

Same decisions, same statuses, same columns; one row per name and issuing CA:
  FIX NEEDED     a CA in the chain (intermediate, cross-certificate or root) has a P-256 key
  CHECK BY HAND  the root CA could not be found, so check it against advisory section 4
  NOT CHECKED    could not connect and no CT log copy was available, or the crt.sh lookup failed
  OK             no P-256 CA in the chain
"""
from __future__ import annotations

import datetime as _dt
import os
import re
import threading
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from typing import Callable, Iterable, Optional

from cryptography import x509

from . import certs as C
from .net import Blocked, CTClient, Downloader, NetPolicy, fetch_chain

VERSION = "1.0 (port of check-p256-chain.sh v2.3)"
FIX, CHECK, NOTCHK, OK = "FIX NEEDED", "CHECK BY HAND", "NOT CHECKED", "OK"
RANK = {FIX: 1, CHECK: 2, NOTCHK: 3, OK: 4}
DISTRUST_DATE = _dt.date(2027, 3, 15)
REISSUE = "Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA)."

DEFAULT_P256_ROOTS = ["Amazon Root CA 3", "GlobalSign ECC Root CA - R4", "e-Szigno Root CA 2017"]
DEFAULT_P256_CAS = ["WE1"]

_DOMAIN_RE = re.compile(r"^(?=.{1,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}$")
_HOSTNAME_RE = re.compile(r"^[a-z0-9._-]+$")


def _env_list(name: str, default: list[str]) -> list[str]:
    v = os.environ.get(name, "")
    return [s.strip() for s in v.split("|") if s.strip()] if v.strip() else list(default)


def _env_num(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, "") or default)
    except ValueError:
        return default


@dataclass
class Config:
    timeout: float = 10            # seconds for each TLS connection
    dl_timeout: float = 60         # seconds for each certificate download (crt.sh is slow)
    ct_timeout: float = 300        # seconds for each crt.sh domain search
    dl_retry_wait: float = 10
    ct_retry_wait: float = 15
    workers: int = 16              # hosts checked in parallel
    crtsh_parallel: int = 2        # parallel downloads from crt.sh (it rate-limits)
    p256_roots: list = field(default_factory=lambda: list(DEFAULT_P256_ROOTS))
    p256_cas: list = field(default_factory=lambda: list(DEFAULT_P256_CAS))
    allow_private: bool = False
    downloads: bool = True
    ct_base_url: str = "https://crt.sh/"
    trust_bundle: Optional[str] = None

    @classmethod
    def from_env(cls) -> "Config":
        return cls(
            timeout=_env_num("TIMEOUT", 10), dl_timeout=_env_num("DL_TIMEOUT", 60),
            ct_timeout=_env_num("CT_TIMEOUT", 300), dl_retry_wait=_env_num("DL_RETRY_WAIT", 10),
            ct_retry_wait=_env_num("CT_RETRY_WAIT", 15), workers=int(_env_num("WORKERS", 16)),
            crtsh_parallel=int(_env_num("CRTSH_PARALLEL", 2)),
            p256_roots=_env_list("P256_ROOTS", DEFAULT_P256_ROOTS),
            p256_cas=_env_list("P256_CAS", DEFAULT_P256_CAS),
            allow_private=os.environ.get("ALLOW_PRIVATE_TARGETS", "").lower() in ("1", "true", "yes"),
            downloads=os.environ.get("NO_DOWNLOAD", "") not in ("1", "true", "yes"),
            ct_base_url=os.environ.get("CT_BASE_URL", "https://crt.sh/"),
            trust_bundle=os.environ.get("TRUST_BUNDLE") or None,
        )


@dataclass
class Row:
    status: str
    name: str
    checked_from: str
    expires: Optional[_dt.date] = None
    server_key: str = ""
    issuing_ca: str = ""
    root_ca: str = ""
    root_key: str = ""
    p256_ca_found: str = ""
    ct_log_cas: str = ""
    notes: str = ""
    domain: str = ""

    @property
    def rank(self) -> int:
        return RANK.get(self.status, 4)

    @property
    def valid_on_distrust(self) -> str:
        if self.expires is None:
            return ""
        return "Yes" if self.expires >= DISTRUST_DATE else "No"

    def as_dict(self) -> dict:
        d = {k: getattr(self, k) for k in ("status", "name", "checked_from", "server_key", "issuing_ca",
                                           "root_ca", "root_key", "p256_ca_found", "ct_log_cas",
                                           "notes", "domain")}
        d["expires"] = self.expires.isoformat() if self.expires else ""
        return d


@dataclass
class Result:
    rows: list
    domains: list
    hosts: list
    ct_failed: list
    started: _dt.datetime
    finished: _dt.datetime
    host_count: int = 0
    wildcard_count: int = 0
    trust_roots: int = 0

    def sorted_rows(self) -> list:
        return sorted(self.rows, key=lambda r: (r.rank, r.name, r.issuing_ca))

    def counts(self) -> dict:
        out = {FIX: 0, CHECK: 0, NOTCHK: 0, OK: 0}
        for r in self.rows:
            out[r.status] = out.get(r.status, 0) + 1
        return out


def normalise_domain(d: str) -> str:
    d = (d or "").strip().lower()
    for p in ("https://", "http://"):
        if d.startswith(p):
            d = d[len(p):]
    d = d.split("/")[0]
    while d.startswith("*.") or d.startswith("."):
        d = d[2:] if d.startswith("*.") else d[1:]
    d = d.rstrip(".")
    if not _DOMAIN_RE.match(d):
        raise ValueError(f"not a domain name: {d!r}")
    return d


def normalise_host(t: str) -> tuple[str, int]:
    t = (t or "").strip().lower()
    for p in ("https://", "http://"):
        if t.startswith(p):
            t = t[len(p):]
    t = t.split("/")[0]
    host, port = t, 443
    if t.count(":") == 1:
        host, p = t.split(":")
        if not p.isdigit() or not 0 < int(p) < 65536:
            raise ValueError(f"bad port in {t!r}")
        port = int(p)
    host = host.rstrip(".")
    if not host or not _HOSTNAME_RE.match(host) or host.startswith("*"):
        raise ValueError(f"not a host name: {t!r}")
    return host, port


class Checker:
    def __init__(self, config: Optional[Config] = None, policy: Optional[NetPolicy] = None,
                 trust: Optional[C.TrustStore] = None, sleep=None):
        self.cfg = config or Config.from_env()
        self.policy = policy or NetPolicy(allow_private=self.cfg.allow_private)
        kw = {"sleep": sleep} if sleep else {}
        self.dl = Downloader(self.policy, timeout=self.cfg.dl_timeout, retry_wait=self.cfg.dl_retry_wait,
                             crtsh_parallel=self.cfg.crtsh_parallel, enabled=self.cfg.downloads, **kw)
        self.ct = CTClient(self.dl, base_url=self.cfg.ct_base_url, timeout=self.cfg.ct_timeout,
                           retry_wait=self.cfg.ct_retry_wait)
        self.trust = trust if trust is not None else C.TrustStore.load(self.cfg.trust_bundle)
        self._rows: list[Row] = []
        self._lock = threading.Lock()
        self._allpairs: set[tuple[str, str, int]] = set()     # (issuing CA, name, crt.sh id)
        self._wildcards: dict[tuple[str, str], int] = {}      # (name, CA) -> newest crt.sh id
        self._targets: dict[str, tuple[str, int]] = {}         # label -> (host, port)
        self._ct_failed: list[str] = []
        self._domains: list[str] = []

    # ---- Certificate Transparency ----------------------------------------------------
    @staticmethod
    def ct_parse(items: Iterable[dict]) -> list[tuple[str, str, int]]:
        out = []
        for it in items or []:
            if not isinstance(it, dict):
                continue
            nv = str(it.get("name_value") or "")
            if not nv:
                continue
            ca = C.label_from_dn(str(it.get("issuer_name") or ""))
            try:
                cid = int(it.get("id") or 0)
            except (TypeError, ValueError):
                cid = 0
            for n in nv.split("\n"):
                n = n.strip().lower()
                if n:
                    out.append((ca, n, cid))
        return out

    def add_ct_names(self, pairs: list[tuple[str, str, int]], domain: str = "") -> None:
        if domain:
            pairs = [p for p in pairs if p[1] == domain or p[1].endswith("." + domain)]
        for ca, name, cid in set(pairs):
            self._allpairs.add((ca, name, cid))
            if name.startswith("*."):
                k = (name, ca)
                if cid > self._wildcards.get(k, -1):
                    self._wildcards[k] = cid
            elif not name.startswith("*") and _HOSTNAME_RE.match(name):
                self._targets.setdefault(name, (name, 443))

    def add_domain(self, domain: str, progress: Callable[[str], None] = lambda s: None) -> None:
        d = normalise_domain(domain)
        if d not in self._domains:
            self._domains.append(d)
        progress(f"Looking up unexpired certificates for {d} in the CT logs (crt.sh)")
        pairs = []
        for query, failed_name in ((f"%.{d}", f"*.{d}"), (d, d)):
            data = self.ct.search(query)
            if data is None:
                self._ct_failed.append(failed_name)
            else:
                pairs += self.ct_parse(data)
        self.add_ct_names(pairs, d)

    def add_host(self, target: str) -> None:
        host, port = normalise_host(target)
        lbl = host if port == 443 else f"{host}:{port}"
        self._targets[lbl] = (host, port)

    def ct_cas(self, name: str) -> str:
        return "; ".join(sorted({ca for ca, n, _ in self._allpairs if n == name}))

    def ct_by_ca(self, name: str) -> list[tuple[str, int]]:
        newest: dict[str, int] = {}
        for ca, n, cid in self._allpairs:
            if n == name and cid > newest.get(ca, -1):
                newest[ca] = cid
        return sorted(newest.items())

    def domain_of(self, name: str) -> str:
        n = name.split(":")[0]
        if n.startswith("*."):
            n = n[2:]
        best = ""
        for d in self._domains:
            if (n == d or n.endswith("." + d)) and len(d) > len(best):
                best = d
        return best

    # ---- rows ------------------------------------------------------------------------
    def emit(self, row: Row) -> None:
        row.notes = row.notes.strip()
        row.domain = self.domain_of(row.name)
        with self._lock:
            self._rows.append(row)

    def root_keytype(self, top: x509.Certificate) -> str:
        kt = self.trust.issuer_keytype(top)
        if kt:
            return kt
        url = C.aia_url(top)
        if url:
            got = self.dl.certs(url)
            if got:
                return C.key_type(got[0])
        return ""

    def evaluate(self, name: str, checked_from: str, notes: str, chain: list) -> None:
        cfg = self.cfg
        leaf, top = chain[0], chain[-1]
        issuer = C.label(leaf.issuer)
        status, p256 = OK, []
        notes_l = [notes] if notes else []

        # 1. CA certificates in the chain (sent by the server, or downloaded)
        for ca in chain[1:]:
            if C.key_type(ca) == "P-256":
                status = FIX
                p256.append(C.label(ca.subject))

        # 2. The issuing CA's key, read from the server certificate's own signature
        ikey = C.sig_key(leaf)
        if ikey == "P-256" and status != FIX:
            status, p256 = FIX, [f"{issuer} (issuing CA; P-256 signature)"]

        # 3. The root
        if len(chain) == 1 and not C.is_self_issued(leaf):
            rootkey = self.trust.issuer_keytype(leaf)
            if rootkey:
                rootname = C.label(leaf.issuer)
                if rootkey.startswith("P-256") and status != FIX:
                    status, p256 = FIX, [f"{rootname} (root)"]
            else:
                rootname = "not checked"
            if not rootkey and status != FIX:
                status = CHECK
                notes_l.append(f"Issuing CA key is {ikey or 'unknown'} (read from the certificate signature), "
                               "but its CA certificate could not be downloaded, so the root was not checked: "
                               "check the root against advisory section 4.")
        else:
            if C.is_self_issued(top) and len(chain) > 1:
                rootname, rootkey = C.label(top.subject), C.key_type(top)
            else:
                rootname = C.label(top.issuer)
                rootkey = self.root_keytype(top)
                if not rootkey:
                    k = C.sig_key(top)   # the root's signature on the top CA certificate
                    rootkey = f"{k} (from signature)" if k else ""
                if rootkey.startswith("P-256"):
                    status = FIX
                    p256.append(f"{rootname} (root)")
                if not rootkey:
                    rootkey = "not found"

        # 4. Fallback: known P-256 root names
        known = next((v for v in C.name_values(top.issuer) if v in cfg.p256_roots), "")
        if known and status != FIX:
            status, p256 = FIX, [f"{known} (root, known by name)"]
        if rootkey == "not found" and status == OK:
            status = CHECK
            notes_l.append("Root CA not in the checker's trust store and could not be downloaded: "
                           "check it against advisory section 4.")
        if status == FIX:
            notes_l.insert(0, REISSUE)

        self.emit(Row(status, name, checked_from, C.expiry(leaf), C.key_type(leaf), issuer, rootname,
                      rootkey, "; ".join(p256), self.ct_cas(name.split(":")[0]), " ".join(notes_l)))

    def not_downloaded(self, name: str, checked_from: str, ca: str, cid: int, extra: str) -> None:
        cn = ca.split(" (")[0]
        if cn in self.cfg.p256_cas:
            self.emit(Row(FIX, name, checked_from, issuing_ca=ca,
                          p256_ca_found=f"{cn} (known P-256 issuing CA, by name)",
                          ct_log_cas=self.ct_cas(name.split(":")[0]),
                          notes=f"{REISSUE} Certificate (crt.sh id {cid}) could not be downloaded, so this is "
                                f"from the CA's name. {extra}"))
        else:
            self.emit(Row(CHECK, name, checked_from, issuing_ca=ca, ct_log_cas=self.ct_cas(name.split(":")[0]),
                          notes=f"Could not download this certificate (crt.sh id {cid}) from crt.sh after 3 tries: "
                                f"re-run later, or check this CA against advisory section 4. {extra}"))

    def ct_copy(self, cid: int) -> Optional[list]:
        """The certificate from crt.sh and, if it can be downloaded, its issuing CA."""
        if not cid:
            return None
        got = self.dl.certs(self.ct.cert_url(cid))
        if not got:
            return None
        chain = [got[0]]
        url = C.aia_url(got[0])
        if url:
            ca = self.dl.certs(url)
            if ca:
                chain.append(ca[0])
        return chain

    # ---- the checks --------------------------------------------------------------------
    def check_wildcard(self, w: str, ca: str, cid: int) -> None:
        chain = self.ct_copy(cid)
        if chain:
            self.evaluate(w, "CT log copy (wildcard)",
                          f"Find the servers that use this wildcard certificate (crt.sh id {cid}).", chain)
        else:
            self.not_downloaded(w, "CT log copy (wildcard)", ca, cid,
                                "Find the servers that use this wildcard certificate.")

    def check_host(self, lbl: str, host: str, port: int) -> None:
        chain, blocked = [], ""
        try:
            chain = fetch_chain(host, port, self.cfg.timeout, self.policy)
        except Blocked as e:
            blocked = str(e)
        except Exception:
            chain = []
        # a server that sends only its own certificate: download its issuing CA, as browsers do
        if len(chain) == 1 and not C.is_self_issued(chain[0]) and not self.trust.issuer_keytype(chain[0]):
            url = C.aia_url(chain[0])
            if url:
                ca = self.dl.certs(url)
                if ca:
                    chain.append(ca[0])
        cas = self.ct_by_ca(host)
        served = ""
        if chain:
            served = C.label(chain[0].issuer)
            self.evaluate(lbl, "live server", "", chain)
            frm = "CT log copy (another CA for this name)"
            why = ("This name also has a certificate from this CA in the CT logs; it is not the one this server "
                   "sent. It may be on another server, region or CDN, or unused: find where it is deployed.")
        elif cas:
            frm = "CT log copy (server not reachable)"
            if blocked:
                why = ("Name resolves to an internal address, which the checker does not connect to. Checked the "
                       "newest certificate from this CA in the CT logs: confirm where it is deployed.")
            else:
                why = ("Server not reachable from here (internal, firewalled or retired?). Checked the newest "
                       "certificate from this CA in the CT logs: confirm where it is deployed.")
        else:
            if blocked:
                note = (f"{blocked}: the checker does not connect to internal addresses. Check it with "
                        "check-p256-chain.sh from inside the network.")
            else:
                note = (f"Could not connect within {self.cfg.timeout:g}s or no certificate returned. Check the name "
                        "and port; internal or firewalled sites need check-p256-chain.sh run from inside the network.")
            self.emit(Row(NOTCHK, lbl, "server not reachable", notes=note))
            return
        for ca, cid in cas:
            if ca == served:
                continue
            ct_chain = self.ct_copy(cid)
            if ct_chain:
                self.evaluate(lbl, frm, f"{why} (crt.sh id {cid})", ct_chain)
            else:
                self.not_downloaded(lbl, frm, ca, cid, why)

    def run(self, domains: Iterable[str] = (), hosts: Iterable[str] = (),
            progress: Callable[[str], None] = lambda s: None,
            on_progress: Callable[[int, int], None] = lambda done, total: None) -> Result:
        started = _dt.datetime.now(_dt.timezone.utc)
        for d in domains:
            self.add_domain(d, progress)
        for h in hosts:
            self.add_host(h)

        for qn in self._ct_failed:
            self.emit(Row(NOTCHK, qn, "crt.sh lookup failed",
                          notes=f"crt.sh did not answer after 3 tries, so certificates for {qn} are MISSING from "
                                "these results. Re-run later, or save the crt.sh JSON from a browser and use "
                                "check-p256-chain.sh --ct-json."))

        jobs = [("w", w, ca, cid) for (w, ca), cid in sorted(self._wildcards.items())]
        jobs += [("h", lbl, h, p) for lbl, (h, p) in sorted(self._targets.items())]
        total, done = len(jobs), 0
        progress(f"Checking {len(self._targets)} hosts and {len(self._wildcards)} wildcard names")
        on_progress(0, total)

        def work(j):
            try:
                if j[0] == "w":
                    self.check_wildcard(j[1], j[2], j[3])
                else:
                    self.check_host(j[1], j[2], j[3])
            except Exception as e:  # never lose a name because of one bad certificate
                self.emit(Row(NOTCHK, j[1], "checker error",
                              notes=f"The checker could not read this certificate ({type(e).__name__}: {e}). "
                                    "Check it by hand or with check-p256-chain.sh."))

        with ThreadPoolExecutor(max_workers=max(1, self.cfg.workers)) as ex:
            for fut in [ex.submit(work, j) for j in jobs]:
                fut.result()
                done += 1
                on_progress(done, total)

        return Result(rows=self._rows, domains=list(self._domains), hosts=sorted(self._targets),
                      ct_failed=list(self._ct_failed), started=started,
                      finished=_dt.datetime.now(_dt.timezone.utc), host_count=len(self._targets),
                      wildcard_count=len(self._wildcards), trust_roots=self.trust.count)
