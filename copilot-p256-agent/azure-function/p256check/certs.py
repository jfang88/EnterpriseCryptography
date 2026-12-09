"""Certificate helpers: key types, CA names, signature key size, AIA, trust store.

Python port of the certificate helpers in check-p256-chain.sh v2.3 (IT Advisory ITA-2026-12-01).
"""
from __future__ import annotations

import datetime as _dt
import os
import re
from typing import Iterable, Optional

from cryptography import x509
from cryptography.hazmat.primitives.asymmetric import ec, ed448, ed25519, rsa
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.hazmat.primitives.serialization import pkcs7
from cryptography.x509.oid import AuthorityInformationAccessOID, ExtensionOID, NameOID

_CURVES = {"secp256r1": "P-256", "secp384r1": "P-384", "secp521r1": "P-521"}
_ECDSA_SIG_PREFIX = "1.2.840.10045.4."      # ecdsa-with-SHA256/384/512
_RSA_SIG_PREFIX = "1.2.840.113549.1.1."     # sha*WithRSAEncryption, RSASSA-PSS


def key_type(cert: x509.Certificate) -> str:
    """P-256, P-384, P-521, RSA-2048, ... for the certificate's own public key."""
    try:
        pk = cert.public_key()
    except Exception:  # unsupported key algorithm
        return "unknown"
    if isinstance(pk, ec.EllipticCurvePublicKey):
        return _CURVES.get(pk.curve.name, pk.curve.name)
    if isinstance(pk, rsa.RSAPublicKey):
        return f"RSA-{pk.key_size}"
    if isinstance(pk, ed25519.Ed25519PublicKey):
        return "Ed25519"
    if isinstance(pk, ed448.Ed448PublicKey):
        return "Ed448"
    return type(pk).__name__


def sig_key(cert: x509.Certificate) -> str:
    """Key type of the CA that SIGNED this certificate, read from the signature itself.

    ECDSA r and s are at most 32 bytes for P-256, 48 for P-384 and 66 for P-521; an RSA
    signature is as long as the key. Needs no CA certificate. Returns "" if it cannot tell.
    """
    try:
        oid = cert.signature_algorithm_oid.dotted_string
        sig = cert.signature
    except Exception:
        return ""
    if oid.startswith(_ECDSA_SIG_PREFIX):
        try:
            r, s = decode_dss_signature(sig)
        except Exception:
            return ""
        m = max((r.bit_length() + 7) // 8, (s.bit_length() + 7) // 8)
        if m <= 32:
            return "P-256"
        if m <= 48:
            return "P-384"
        if m <= 66:
            return "P-521"
        return ""
    if oid.startswith(_RSA_SIG_PREFIX):
        return f"RSA-{len(sig) * 8}"
    return ""


def _last_attr(name: x509.Name, oid) -> str:
    # The bash script reads the RFC 2253 form, which lists the most specific attribute first,
    # so "first CN" there is the last CN in encoding order here.
    vals = name.get_attributes_for_oid(oid)
    return str(vals[-1].value) if vals else ""


def _label_parts(cn: str, o: str, ou: str) -> str:
    name = cn
    if name == "" or (ou != "" and cn == o):
        name = ou if ou != "" else cn
    if name == "":
        name = o
    if o != "" and o != name:
        name = f"{name} ({o})"
    return name


def label(name: x509.Name) -> str:
    """A CA name as people read it: "WE1 (Google Trust Services)"."""
    return _label_parts(_last_attr(name, NameOID.COMMON_NAME),
                        _last_attr(name, NameOID.ORGANIZATION_NAME),
                        _last_attr(name, NameOID.ORGANIZATIONAL_UNIT_NAME))


_QUOTED = re.compile(r'"[^"]*"')


def label_from_dn(dn: str) -> str:
    """Same as label(), for a distinguished name string such as crt.sh's issuer_name
    ("C=US, O=Google Trust Services, CN=WE1" or "CN=WE1,O=Google Trust Services,C=US")."""
    dn = (dn or "").replace("\\,", "%2C")
    while True:  # a quoted value such as O="Example, Inc." keeps its comma
        m = _QUOTED.search(dn)
        if not m:
            break
        v = m.group(0)[1:-1].replace(",", "%2C")
        dn = dn[:m.start()] + v + dn[m.end():]
    cn = o = ou = ""
    for kv in dn.split(","):
        kv = kv.lstrip(" ")
        if kv.startswith("CN=") and cn == "":
            cn = kv[3:]
        elif kv.startswith("O=") and o == "":
            o = kv[2:]
        elif kv.startswith("OU=") and ou == "":
            ou = kv[3:]
    return _label_parts(cn, o, ou).replace("%2C", ",")


def name_values(name: x509.Name) -> list[str]:
    """CN and OU values of a name (used to match known P-256 roots by name)."""
    out = []
    for oid in (NameOID.COMMON_NAME, NameOID.ORGANIZATIONAL_UNIT_NAME):
        out += [str(a.value) for a in name.get_attributes_for_oid(oid)]
    return out


def is_self_issued(cert: x509.Certificate) -> bool:
    return cert.subject == cert.issuer


def expiry(cert: x509.Certificate) -> _dt.date:
    na = getattr(cert, "not_valid_after_utc", None) or cert.not_valid_after
    return na.date()


def aia_url(cert: x509.Certificate) -> str:
    """First "CA Issuers" URL in the Authority Information Access extension, or ""."""
    try:
        ext = cert.extensions.get_extension_for_oid(ExtensionOID.AUTHORITY_INFORMATION_ACCESS)
    except x509.ExtensionNotFound:
        return ""
    except Exception:
        return ""
    for desc in ext.value:
        if desc.access_method == AuthorityInformationAccessOID.CA_ISSUERS and \
                isinstance(desc.access_location, x509.UniformResourceIdentifier):
            return desc.access_location.value
    return ""


def aki(cert: x509.Certificate) -> Optional[bytes]:
    try:
        return cert.extensions.get_extension_for_oid(
            ExtensionOID.AUTHORITY_KEY_IDENTIFIER).value.key_identifier
    except Exception:
        return None


def ski(cert: x509.Certificate) -> Optional[bytes]:
    try:
        return cert.extensions.get_extension_for_oid(ExtensionOID.SUBJECT_KEY_IDENTIFIER).value.digest
    except Exception:
        return None


def parse_any(data: bytes) -> list[x509.Certificate]:
    """Certificates from downloaded bytes: PEM (one or more), DER, or PKCS#7 (DER or PEM)."""
    if not data:
        return []
    if b"-----BEGIN CERTIFICATE-----" in data:
        try:
            return x509.load_pem_x509_certificates(data)
        except Exception:
            return []
    if b"-----BEGIN PKCS7-----" in data:
        try:
            return pkcs7.load_pem_pkcs7_certificates(data)
        except Exception:
            return []
    try:
        return [x509.load_der_x509_certificate(data)]
    except Exception:
        pass
    try:
        return pkcs7.load_der_pkcs7_certificates(data)
    except Exception:
        return []


class TrustStore:
    """Root certificates indexed by Subject Key Identifier and by subject name -> key type."""

    def __init__(self, certs: Iterable[x509.Certificate] = ()):
        self.by_ski: dict[bytes, str] = {}
        self.by_subject: dict[x509.Name, str] = {}
        self.count = 0
        for c in certs:
            kt = key_type(c)
            k = ski(c)
            if k:
                self.by_ski.setdefault(k, kt)
            self.by_subject.setdefault(c.subject, kt)
            self.count += 1

    @classmethod
    def load(cls, path: Optional[str] = None) -> "TrustStore":
        """TRUST_BUNDLE if set, else the Mozilla root store shipped with certifi."""
        path = path or os.environ.get("TRUST_BUNDLE") or ""
        if not path:
            try:
                import certifi
                path = certifi.where()
            except Exception:
                return cls()
        try:
            with open(path, "rb") as f:
                return cls(x509.load_pem_x509_certificates(f.read()))
        except Exception:
            return cls()

    def issuer_keytype(self, cert: x509.Certificate) -> str:
        """Key type of this certificate's issuer if the issuer is in the store, else ""."""
        k = aki(cert)
        if k and k in self.by_ski:
            return self.by_ski[k]
        return self.by_subject.get(cert.issuer, "")
