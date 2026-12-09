"""The HTTP and queue functions, against Azurite (local Azure Storage emulator).

Run Azurite first:  azurite-blob --silent --location /tmp/azurite &
Skipped when Azurite is not listening on 127.0.0.1:10000.
"""
from __future__ import annotations

import json
import os
import socket
import sys

import pytest
import requests

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))


def _azurite() -> bool:
    try:
        socket.create_connection(("127.0.0.1", 10000), timeout=1).close()
        return True
    except OSError:
        return False


pytestmark = pytest.mark.skipif(not _azurite(), reason="Azurite not running")


@pytest.fixture(scope="module")
def fa(world):
    os.environ["AzureWebJobsStorage"] = "UseDevelopmentStorage=true"
    os.environ["RESULTS_CONTAINER"] = "p256-test"
    import function_app
    from p256check import checker
    # point the checker at the test PKI and the stand-in for crt.sh
    real_init = checker.Checker.__init__

    def init(self, config=None, policy=None, trust=None, sleep=None):
        cfg = checker.Config(timeout=2, dl_timeout=5, ct_timeout=5, dl_retry_wait=0, ct_retry_wait=0,
                             allow_private=True, ct_base_url=world["crt"].base)
        from p256check.net import NetPolicy
        real_init(self, cfg, NetPolicy(allow_private=True, overrides=dict(world["hosts"])),
                  world["trust"], lambda s: None)

    checker.Checker.__init__ = init
    function_app.Checker = checker.Checker
    yield function_app
    checker.Checker.__init__ = real_init


class Out:
    def set(self, v):
        self.value = v


def test_start_poll_download(fa):
    import azure.functions as func
    body = {"domains": "example.test", "hosts": ["b.example.test", "portal.example.test:8443"],
            "requestedBy": "james@example.test"}
    out = Out()
    r = fa.start_check(func.HttpRequest("POST", "/api/checks", body=json.dumps(body).encode()), out)
    assert r.status_code == 200, r.get_body()
    started = json.loads(r.get_body())
    job = started["jobId"]
    assert json.loads(out.value) == {"jobId": job}

    def get():
        resp = fa.get_check(func.HttpRequest("GET", f"https://fn.example/api/checks/{job}", body=b"",
                                             route_params={"job_id": job}))
        return json.loads(resp.get_body())

    assert get()["state"] == "queued"
    fa.run_check(func.QueueMessage(body=out.value.encode()))
    st = get()
    assert st["state"] == "done", st
    assert st["counts"]["fixNeeded"] >= 4 and "Done:" in st["message"] and st["fixNeeded"][0]["name"]
    assert st["request"]["hosts"] == ["b.example.test", "portal.example.test:8443"]
    assert "Download the Excel file" in st["message"]
    assert "downloadToken" not in st
    path = st["downloadUrl"].split("/api/", 1)[1]
    job_part, token = path.split("/")[1:3]
    d = fa.download(func.HttpRequest("GET", "https://fn.example/api/" + path, body=b"",
                                     route_params={"job_id": job_part, "token": token}))
    assert d.status_code == 302
    x = requests.get(d.headers["Location"], timeout=10)
    assert x.status_code == 200 and x.content[:2] == b"PK"
    assert "attachment" in x.headers.get("Content-Disposition", "")
    bad = fa.download(func.HttpRequest("GET", "https://fn.example/api/d/x", body=b"",
                                       route_params={"job_id": job_part, "token": token + "x"}))
    assert bad.status_code == 404
    # the queue may deliver a message twice: a finished job is left alone
    fa.run_check(func.QueueMessage(body=out.value.encode()))
    assert get()["state"] == "done"


def test_bad_requests(fa):
    import azure.functions as func

    def post(body):
        r = fa.start_check(func.HttpRequest("POST", "/api/checks", body=body), Out())
        return r.status_code, json.loads(r.get_body())

    assert post(b"not json")[0] == 400
    assert post(json.dumps({"domains": []}).encode())[0] == 400
    code, b = post(json.dumps({"domains": ["bad domain!"]}).encode())
    assert code == 400 and "not a domain" in b["error"]
    r = fa.get_check(func.HttpRequest("GET", "/api/checks/nope", body=b"", route_params={"job_id": "nope"}))
    assert r.status_code == 404
