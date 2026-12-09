"""Shared test world: generated CAs, TLS servers and a stand-in for crt.sh."""
import os
import sys

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from p256check import certs as C  # noqa: E402
from tests.pki import CA, FakeCrtSh, SNIServer, SilentServer, ct_entry, der, pem  # noqa: E402


@pytest.fixture(scope="session")
def world():
    crt = FakeCrtSh()
    tls = SNIServer()
    silent = SilentServer()

    # roots: in the trust store unless stated
    r384 = CA("Test Root R4", "Test Trust", "P-384")
    r256 = CA("Amazon Root CA 3", "Amazon", "P-256")                  # a known P-256 root name
    rrsa = CA("Test RSA Root", "Test Trust", "RSA")
    r256_hidden = CA("Hidden P256 Root", "Unnamed CA", "P-256")         # NOT in the store, not downloadable

    # intermediates
    we1 = CA("WE1", "Google Trust Services", "P-256", parent=r384, aia=crt.aia_url("r384.cer"))
    e7 = CA("E7", "Let's Encrypt", "P-384", parent=r384)
    rsa_under_256 = CA("Amazon RSA 2048 M01", "Amazon", "RSA", parent=r256)
    p384_under_hidden = CA("Unnamed ECC CA", "Unnamed CA", "P-384", parent=r256_hidden,
                           aia=crt.aia_url("missing-root.cer"))
    rsa_int = CA("R13", "Let's Encrypt", "RSA", parent=rrsa)
    rsa_int_nodl = CA("Unknown RSA CA", "Nowhere", "RSA", parent=rrsa)
    crt.aia["we1.cer"] = der(we1.cert)
    crt.aia["r384.cer"] = der(r384.cert)
    crt.aia["e7.cer"] = der(e7.cert)

    trust = C.TrustStore([r384.cert, r256.cert, rrsa.cert])
    hosts = {}

    def serve(name, ca, chain, kind="P-256", aia=None, days=90):
        leaf, key = ca.issue([name], kind=kind, aia=aia, days=days)
        tls.add(name, leaf, key, chain)
        hosts[name] = ("127.0.0.1", tls.port)
        return leaf

    serve("a.example.test", we1, [we1.cert], days=200)                         # P-256 intermediate sent
    serve("b.example.test", e7, [e7.cert])                                     # P-384 + P-384 root: OK
    serve("c.example.test", rsa_under_256, [rsa_under_256.cert], kind="RSA")   # RSA int, P-256 root in store
    serve("d.example.test", we1, [], aia=crt.aia_url("we1.cer"))               # only leaf; AIA gives WE1
    serve("e.example.test", rsa_int_nodl, [], kind="RSA", aia=crt.aia_url("nope.cer"))  # only leaf; no CA
    serve("f.example.test", we1, [])                                           # only leaf; no AIA; P-256 sig
    serve("g.example.test", p384_under_hidden, [p384_under_hidden.cert])       # P-256 root from signature
    serve("h.example.test", rsa_int, [rsa_int.cert], kind="RSA")               # RSA all the way: OK
    hosts["silent.example.test"] = ("127.0.0.1", silent.port)
    hosts["down.example.test"] = ("127.0.0.1", 1)                              # connection refused

    # CT log data for example.test
    down_we1, _ = we1.issue(["down.example.test"], aia=crt.aia_url("we1.cer"))
    down_e7, _ = e7.issue(["down.example.test"], aia=crt.aia_url("e7.cer"))
    wild, _ = we1.issue(["*.example.test", "example.test"], aia=crt.aia_url("we1.cer"))
    a_other, _ = e7.issue(["a.example.test"])
    crt.certs.update({101: pem(down_we1), 102: pem(down_e7), 103: pem(wild), 104: pem(a_other)})
    entries = [ct_entry(101, we1, ["down.example.test"]), ct_entry(102, e7, ["down.example.test"]),
               ct_entry(103, we1, ["*.example.test", "example.test"]), ct_entry(104, e7, ["a.example.test"]),
               ct_entry(105, we1, ["gone.example.test"]),          # not downloadable, WE1 known by name
               ct_entry(106, rsa_int, ["gone2.example.test"]),     # not downloadable, unknown CA
               ct_entry(107, we1, ["other.notours.test"])]         # outside the domain: ignored
    crt.queries["%.example.test"] = entries
    crt.queries["example.test"] = [ct_entry(103, we1, ["*.example.test", "example.test"])]
    hosts["gone.example.test"] = ("127.0.0.1", 1)
    hosts["gone2.example.test"] = ("127.0.0.1", 1)
    hosts["example.test"] = ("127.0.0.1", 1)
    crt.failing.add("%.broken.test")

    yield dict(crt=crt, hosts=hosts, trust=trust)
    crt.close()


