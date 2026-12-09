"""Test PKI, TLS servers and a stand-in for crt.sh, all on 127.0.0.1."""
from __future__ import annotations

import datetime as dt
import http.server
import json
import socket
import socketserver
import ssl
import tempfile
import threading
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import AuthorityInformationAccessOID, NameOID

NOW = dt.datetime.now(dt.timezone.utc)


def new_key(kind: str):
    return {"P-256": lambda: ec.generate_private_key(ec.SECP256R1()),
            "P-384": lambda: ec.generate_private_key(ec.SECP384R1()),
            "RSA": lambda: rsa.generate_private_key(public_exponent=65537, key_size=2048)}[kind]()


class CA:
    def __init__(self, cn, org, kind, parent=None, aia=None):
        self.key = new_key(kind)
        self.name = x509.Name([x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
                               x509.NameAttribute(NameOID.ORGANIZATION_NAME, org),
                               x509.NameAttribute(NameOID.COMMON_NAME, cn)])
        signer = parent or self
        b = (x509.CertificateBuilder().subject_name(self.name).issuer_name(signer.name)
             .public_key(self.key.public_key()).serial_number(x509.random_serial_number())
             .not_valid_before(NOW - dt.timedelta(days=30)).not_valid_after(NOW + dt.timedelta(days=3650))
             .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
             .add_extension(x509.SubjectKeyIdentifier.from_public_key(self.key.public_key()), critical=False))
        if parent:
            b = b.add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(parent.key.public_key()),
                                critical=False)
        if aia:
            b = b.add_extension(x509.AuthorityInformationAccess([x509.AccessDescription(
                AuthorityInformationAccessOID.CA_ISSUERS, x509.UniformResourceIdentifier(aia))]), critical=False)
        self.cert = b.sign(signer.key, hashes.SHA256() if not isinstance(signer.key, ec.EllipticCurvePrivateKey)
                           else (hashes.SHA384() if signer.key.curve.key_size >= 384 else hashes.SHA256()))

    def issue(self, names, kind="P-256", aia=None, days=90):
        key = new_key(kind)
        b = (x509.CertificateBuilder()
             .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, names[0])]))
             .issuer_name(self.name).public_key(key.public_key()).serial_number(x509.random_serial_number())
             .not_valid_before(NOW - dt.timedelta(days=1)).not_valid_after(NOW + dt.timedelta(days=days))
             .add_extension(x509.SubjectAlternativeName([x509.DNSName(n) for n in names]), critical=False)
             .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(self.key.public_key()),
                            critical=False))
        if aia:
            b = b.add_extension(x509.AuthorityInformationAccess([x509.AccessDescription(
                AuthorityInformationAccessOID.CA_ISSUERS, x509.UniformResourceIdentifier(aia))]), critical=False)
        alg = hashes.SHA256()
        if isinstance(self.key, ec.EllipticCurvePrivateKey) and self.key.curve.key_size >= 384:
            alg = hashes.SHA384()
        return b.sign(self.key, alg), key


def pem(c):
    return c.public_bytes(serialization.Encoding.PEM)


def der(c):
    return c.public_bytes(serialization.Encoding.DER)


class FakeCrtSh:
    """Serves /?q=...&output=json, /?d=<id> and /aia/<file> like crt.sh and CA download sites."""

    def __init__(self):
        self.queries: dict[str, list] = {}
        self.failing: set[str] = set()
        self.certs: dict[int, bytes] = {}
        self.aia: dict[str, bytes] = {}
        self.refuse_d: set[int] = set()
        outer = self

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                u = urlsplit(self.path)
                q = parse_qs(u.query)
                if u.path.startswith("/aia/"):
                    body = outer.aia.get(u.path[5:])
                    return self._send(200 if body else 404, body or b"")
                if "q" in q:
                    query = q["q"][0]
                    if query in outer.failing:
                        return self._send(502, b"<html>busy</html>")
                    return self._send(200, json.dumps(outer.queries.get(query, [])).encode())
                if "d" in q:
                    cid = int(q["d"][0])
                    if cid in outer.refuse_d or cid not in outer.certs:
                        return self._send(429, b"")
                    return self._send(200, outer.certs[cid])
                self._send(404, b"")

            def _send(self, code, body):
                self.send_response(code)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.httpd = socketserver.ThreadingTCPServer(("127.0.0.1", 0), H)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        self.base = f"http://127.0.0.1:{self.port}/"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def aia_url(self, name):
        return f"{self.base}aia/{name}"

    def close(self):
        self.httpd.shutdown()


class SNIServer:
    """One TLS listener; the certificate chain sent depends on the SNI name."""

    def __init__(self):
        self.dir = Path(tempfile.mkdtemp())
        self.contexts: dict[str, ssl.SSLContext] = {}
        self.sock = socket.socket()
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(64)
        self.port = self.sock.getsockname()[1]
        threading.Thread(target=self._serve, daemon=True).start()

    def add(self, name, leaf, key, chain=()):
        f = self.dir / f"{name}.pem"
        k = self.dir / f"{name}.key"
        f.write_bytes(pem(leaf) + b"".join(pem(c) for c in chain))
        k.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                        serialization.NoEncryption()))
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(f, k)
        self.contexts[name] = ctx

    def _serve(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            threading.Thread(target=self._handle, args=(conn,), daemon=True).start()

    def _handle(self, conn):
        def sni(sslsock, name, ctx):
            if name in self.contexts:
                sslsock.context = self.contexts[name]

        base = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        base.load_cert_chain(*self._files(next(iter(self.contexts))))
        base.sni_callback = sni
        try:
            s = base.wrap_socket(conn, server_side=True)
            s.recv(1)
            s.close()
        except Exception:
            conn.close()

    def _files(self, name):
        return self.dir / f"{name}.pem", self.dir / f"{name}.key"


class SilentServer:
    """Accepts TCP connections and never answers (a TLS handshake times out)."""

    def __init__(self):
        self.sock = socket.socket()
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(16)
        self.port = self.sock.getsockname()[1]
        self.conns = []
        threading.Thread(target=self._serve, daemon=True).start()

    def _serve(self):
        while True:
            try:
                c, _ = self.sock.accept()
                self.conns.append(c)
            except OSError:
                return


def ct_entry(cid, ca: CA, names):
    issuer = ", ".join(f"{a.oid._name if a.oid._name != 'countryName' else 'C'}={a.value}" for a in ca.name)
    issuer = issuer.replace("organizationName", "O").replace("commonName", "CN")
    return {"issuer_ca_id": 1, "issuer_name": issuer, "common_name": names[0], "name_value": "\n".join(names),
            "id": cid, "entry_timestamp": "2026-12-01T00:00:00", "not_before": "2026-12-01T00:00:00",
            "not_after": "2027-03-01T00:00:00", "serial_number": "01", "result_count": 1}
