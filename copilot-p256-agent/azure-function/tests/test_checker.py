"""End-to-end tests of the checker against generated P-256 / P-384 / RSA chains on 127.0.0.1."""
from __future__ import annotations

import io
import os
import sys
import tempfile

import pytest
from openpyxl import load_workbook

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from p256check import certs as C  # noqa: E402
from p256check.checker import CHECK, FIX, NOTCHK, OK, Checker, Config, normalise_domain, normalise_host  # noqa: E402
from p256check.net import NetPolicy  # noqa: E402
from p256check.report import build_csv, build_workbook  # noqa: E402


def run(world, domains=(), hosts=(), allow_private=True):
    cfg = Config(timeout=2, dl_timeout=5, ct_timeout=5, dl_retry_wait=0, ct_retry_wait=0, workers=8,
                 allow_private=allow_private, ct_base_url=world["crt"].base)
    pol = NetPolicy(allow_private=allow_private, overrides=dict(world["hosts"]))
    return Checker(cfg, policy=pol, trust=world["trust"], sleep=lambda s: None).run(domains, hosts)


def by(rows, name, frm=None):
    out = [r for r in rows if r.name == name and (frm is None or r.checked_from == frm)]
    assert out, f"no row for {name} {frm or ''}: {[(r.name, r.checked_from) for r in rows]}"
    return out


def test_live_hosts(world):
    names = ["a.example.test", "b.example.test", "c.example.test", "d.example.test", "e.example.test",
             "f.example.test", "g.example.test", "h.example.test", "silent.example.test"]
    res = run(world, hosts=names)
    rows = res.rows
    a = by(rows, "a.example.test")[0]
    assert a.status == FIX and "WE1 (Google Trust Services)" in a.p256_ca_found and a.root_key == "P-384"
    assert a.valid_on_distrust == "Yes"
    b = by(rows, "b.example.test")[0]
    assert b.status == OK and b.root_ca == "Test Root R4 (Test Trust)" and b.root_key == "P-384"
    c = by(rows, "c.example.test")[0]
    assert c.status == FIX and "Amazon Root CA 3 (Amazon) (root)" in c.p256_ca_found and c.server_key == "RSA-2048"
    d = by(rows, "d.example.test")[0]
    assert d.status == FIX and d.p256_ca_found.startswith("WE1")
    e = by(rows, "e.example.test")[0]
    assert e.status == CHECK and "Issuing CA key is RSA-2048" in e.notes and e.root_ca == "not checked"
    f = by(rows, "f.example.test")[0]
    assert f.status == FIX and "(issuing CA; P-256 signature)" in f.p256_ca_found
    g = by(rows, "g.example.test")[0]
    assert g.status == FIX and g.root_key == "P-256 (from signature)" and "Hidden P256 Root" in g.p256_ca_found
    h = by(rows, "h.example.test")[0]
    assert h.status == OK and h.root_key == "RSA-2048"
    s = by(rows, "silent.example.test")[0]
    assert s.status == NOTCHK and s.checked_from == "server not reachable"
    for r in rows:
        if r.status == FIX:
            assert r.notes.startswith("Reissue from a P-384 or RSA CA chain")


def test_domain_search(world):
    res = run(world, domains=["*.Example.TEST."])
    rows = res.rows
    assert res.domains == ["example.test"]
    # live server plus another CA seen in the CT logs
    a = by(rows, "a.example.test")
    assert {r.checked_from for r in a} == {"live server", "CT log copy (another CA for this name)"}
    assert all(r.ct_log_cas == "E7 (Let's Encrypt)" for r in a)
    # unreachable host: one row per CA from the CT log copies
    down = by(rows, "down.example.test", "CT log copy (server not reachable)")
    assert sorted(r.status for r in down) == [FIX, OK]
    # wildcard checked from the CT log copy
    w = by(rows, "*.example.test")[0]
    assert w.status == FIX and w.checked_from == "CT log copy (wildcard)" and "crt.sh id 103" in w.notes
    # certificate that crt.sh will not supply: WE1 by name, unknown CA by hand
    gone = by(rows, "gone.example.test")[0]
    assert gone.status == FIX and "known P-256 issuing CA, by name" in gone.p256_ca_found
    gone2 = by(rows, "gone2.example.test")[0]
    assert gone2.status == CHECK and "crt.sh id 106" in gone2.notes
    assert not [r for r in rows if "notours" in r.name]
    assert all(r.domain == "example.test" for r in rows)


def test_failed_ct_lookup_is_not_empty(world):
    res = run(world, domains=["broken.test"])
    nc = by(res.rows, "*.broken.test")[0]
    assert nc.status == NOTCHK and nc.checked_from == "crt.sh lookup failed" and "MISSING" in nc.notes


def test_private_addresses_blocked(world):
    res = run(world, hosts=["b.example.test"], allow_private=False)
    r = by(res.rows, "b.example.test")[0]
    assert r.status == NOTCHK and "non-public address" in r.notes
    with pytest.raises(Exception):
        NetPolicy().resolve("localhost", 443)


def test_excel_and_csv(world):
    res = run(world, domains=["example.test"], hosts=["b.example.test:443"])
    data = build_workbook(res, requested_by="james@example.test")
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Results"]
    assert ws.tables["P256Results"].ref == f"A1:M{len(res.rows) + 1}"
    header = [c.value for c in ws[1]]
    assert header[0] == "Status" and header[-1] == "Notes"
    statuses = [ws.cell(i, 1).value for i in range(2, ws.max_row + 1)]
    order = {FIX: 1, CHECK: 2, NOTCHK: 3, OK: 4}
    assert statuses == sorted(statuses, key=order.get), "worst first"
    summ = {r[0].value: r[1].value for r in wb["Summary"].iter_rows() if r[0].value}
    assert summ["Requested by"] == "james@example.test"
    assert summ[FIX] == sum(1 for r in res.rows if r.status == FIX)
    csv_text = build_csv(res)
    assert csv_text.splitlines()[0].startswith('"status","name","checked_from","expires"')
    with tempfile.NamedTemporaryFile(suffix=".xlsx", delete=False) as f:
        f.write(data)
        print("workbook:", f.name)


def test_names():
    assert normalise_domain("https://WWW.Example.com/x") == "www.example.com"
    assert normalise_host("Portal.example.com:8443") == ("portal.example.com", 8443)
    with pytest.raises(ValueError):
        normalise_domain("not a domain")
    with pytest.raises(ValueError):
        normalise_host("*.example.com")
    assert C.label_from_dn('C=US, O="Example, Inc.", CN=Example CA 1') == "Example CA 1 (Example, Inc.)"
    assert C.label_from_dn("CN=WE1,O=Google Trust Services,C=US") == "WE1 (Google Trust Services)"
    assert C.label_from_dn("C=US, O=Amazon, CN=Amazon RSA 2048 M01") == "Amazon RSA 2048 M01 (Amazon)"
    assert C.label_from_dn("C=GB, O=Org, OU=Org Root, CN=Org") == "Org Root (Org)"
