"""Azure Functions app behind the P-256 Copilot agent (Python v2 programming model).

  POST /api/checks           start a check: {"domains": [...], "hosts": [...], "requestedBy": "..."}
  GET  /api/checks/{jobId}   progress, then the summary and a download link to the Excel file
  GET  /api/d/{jobId}/{token} the download link: redirects to a 15-minute read-only SAS URL for the file
  queue p256-jobs            runs the check in the background (a domain can take many minutes)

The two /api/checks functions need the function key (header x-functions-key). The download link
needs no key: it carries a random token, is short enough for the agent to repeat without mangling
it, and stops working LINK_HOURS after the check finished (the file itself is deleted after KEEP_DAYS). Copilot Studio calls them
through the REST API tool defined in ../copilot-studio/openapi.yaml.
"""
from __future__ import annotations

import datetime as _dt
import hmac
import json
import logging
import os
import secrets
import time
import uuid
from urllib.parse import urlsplit

import azure.functions as func

from p256check import FIX, Checker, Config, build_workbook, file_name
from p256check.checker import VERSION, normalise_domain, normalise_host
from p256check.jobs import JobStore, iso

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)

QUEUE = "p256-jobs"
MAX_DOMAINS = int(os.environ.get("MAX_DOMAINS", "20"))
MAX_HOSTS = int(os.environ.get("MAX_HOSTS", "300"))
LINK_HOURS = float(os.environ.get("LINK_HOURS", "72"))   # how long the short download link works
STALE_MINUTES = 120   # a job still "running" after this long has died (e.g. host restart)
_store = None


def store() -> JobStore:
    global _store
    if _store is None:
        _store = JobStore()
    return _store


def _now() -> _dt.datetime:
    return _dt.datetime.now(_dt.timezone.utc)


def _json(obj: dict, code: int = 200) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(obj), status_code=code, mimetype="application/json")


def _list(v) -> list[str]:
    """Accept a JSON list or a comma/space/newline separated string (agents send both)."""
    if v is None:
        return []
    if isinstance(v, str):
        v = v.replace(",", " ").replace(";", " ").split()
    if not isinstance(v, list):
        raise ValueError("domains and hosts must be lists of names")
    return [str(x).strip() for x in v if str(x).strip()]


# ---- POST /api/checks ---------------------------------------------------------------
@app.route(route="checks", methods=["POST"])
@app.queue_output(arg_name="msg", queue_name=QUEUE, connection="AzureWebJobsStorage")
def start_check(req: func.HttpRequest, msg: func.Out[str]) -> func.HttpResponse:
    try:
        body = req.get_json()
    except ValueError:
        return _json({"error": "Send a JSON body such as {\"domains\": [\"example.com\"]}."}, 400)
    if not isinstance(body, dict):
        return _json({"error": "The body must be a JSON object."}, 400)
    try:
        domains = list(dict.fromkeys(normalise_domain(d) for d in _list(body.get("domains"))))
        hosts = []
        for h in _list(body.get("hosts")):
            host, port = normalise_host(h)
            hosts.append(host if port == 443 else f"{host}:{port}")
        hosts = list(dict.fromkeys(hosts))
    except ValueError as e:
        return _json({"error": str(e)}, 400)
    if not domains and not hosts:
        return _json({"error": "Give at least one domain (searched in the CT logs) or hostname."}, 400)
    if len(domains) > MAX_DOMAINS or len(hosts) > MAX_HOSTS:
        return _json({"error": f"At most {MAX_DOMAINS} domains and {MAX_HOSTS} hostnames per check; "
                               "split the list into several checks."}, 400)

    job_id = uuid.uuid4().hex[:12]
    requested_by = str(body.get("requestedBy") or "")[:200]
    status = {"jobId": job_id, "state": "queued", "createdUtc": iso(_now()), "version": VERSION,
              "request": {"domains": domains, "hosts": hosts, "requestedBy": requested_by},
              "progress": {"done": 0, "total": 0, "message": "Waiting to start"}}
    store().put_status(job_id, status)
    msg.set(json.dumps({"jobId": job_id}))
    scope = ", ".join(domains + hosts)
    logging.info("P-256 check %s queued: %s (by %s)", job_id, scope, requested_by or "unknown")
    return _json({"jobId": job_id, "state": "queued",
                  "message": f"Started P-256 check {job_id} for {scope}. A few hostnames take under a minute; "
                             "a large domain can take 10-30 minutes because crt.sh is slow. Ask for the results "
                             f"of check {job_id}."})


# ---- GET /api/checks/{jobId} ----------------------------------------------------------
@app.route(route="checks/{job_id}", methods=["GET"])
def get_check(req: func.HttpRequest) -> func.HttpResponse:
    job_id = (req.route_params.get("job_id") or "").strip().lower()
    if not job_id.isalnum() or len(job_id) > 40:
        return _json({"error": "Unknown check id."}, 404)
    st = store().get_status(job_id)
    if st is None:
        return _json({"error": f"No check with id {job_id}."}, 404)
    out = {k: st.get(k) for k in ("jobId", "state", "createdUtc", "startedUtc", "finishedUtc", "request",
                                  "progress", "counts", "fixNeeded", "fileName", "error")}
    c = out.get("counts") or {}
    if c:  # names without spaces, for Copilot Studio
        out["counts"] = {"fixNeeded": c.get("FIX NEEDED", 0), "checkByHand": c.get("CHECK BY HAND", 0),
                         "notChecked": c.get("NOT CHECKED", 0), "ok": c.get("OK", 0)}
    if st.get("state") == "running":
        started = st.get("startedUtc") or st.get("createdUtc")
        try:
            age = _now() - _dt.datetime.strptime(started, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=_dt.timezone.utc)
            if age > _dt.timedelta(minutes=STALE_MINUTES):
                out["state"] = "failed"
                out["error"] = "The check stopped without finishing. Start it again."
        except (TypeError, ValueError):
            pass
    if out["state"] == "done" and st.get("fileName") and st.get("downloadToken"):
        u = urlsplit(req.url)
        out["downloadUrl"] = f"https://{u.netloc}/api/d/{job_id}/{st['downloadToken']}"
        out["downloadExpiresUtc"] = iso(_link_expiry(st))
    out["message"] = _message(out)
    return _json({k: v for k, v in out.items() if v not in (None, "")})


def _link_expiry(st: dict) -> _dt.datetime:
    done = _dt.datetime.strptime(st["finishedUtc"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=_dt.timezone.utc)
    return done + _dt.timedelta(hours=LINK_HOURS)


# ---- GET /api/d/{jobId}/{token}: the download link --------------------------------------
@app.route(route="d/{job_id}/{token}", methods=["GET"], auth_level=func.AuthLevel.ANONYMOUS)
def download(req: func.HttpRequest) -> func.HttpResponse:
    job_id = (req.route_params.get("job_id") or "").strip().lower()
    token = req.route_params.get("token") or ""
    gone = func.HttpResponse("This download link is not valid or has expired. Ask the agent for the "
                             "results again, or run the check again.", status_code=404, mimetype="text/plain")
    if not job_id.isalnum() or len(job_id) > 40 or not token:
        return gone
    st = store().get_status(job_id)
    if not st or st.get("state") != "done" or not st.get("downloadToken") or not st.get("fileName"):
        return gone
    if not hmac.compare_digest(str(st["downloadToken"]), token) or _now() > _link_expiry(st):
        return gone
    url, _ = store().download_url(job_id, st["fileName"], 0.25)
    return func.HttpResponse(status_code=302, headers={"Location": url, "Cache-Control": "no-store",
                                                       "Referrer-Policy": "no-referrer"})


def _message(st: dict) -> str:
    state, p = st.get("state"), st.get("progress") or {}
    if state == "queued":
        return "The check is waiting to start. Ask again in a minute."
    if state == "running":
        if p.get("total"):
            return f"Still running: {p.get('done', 0)} of {p['total']} names checked. Ask again in a few minutes."
        return f"Still running: {p.get('message') or 'searching the CT logs'}. Ask again in a few minutes."
    if state == "failed":
        return f"The check failed: {st.get('error') or 'unknown error'}"
    c = st.get("counts") or {}
    total = sum(c.values())
    text = (f"Done: {total} rows. FIX NEEDED {c.get('fixNeeded', 0)}, CHECK BY HAND {c.get('checkByHand', 0)}, "
            f"NOT CHECKED {c.get('notChecked', 0)}, OK {c.get('ok', 0)}.")
    if st.get("downloadUrl"):
        text += f" Download the Excel file (link valid {LINK_HOURS:g} hours)."
    return text


# ---- queue worker ------------------------------------------------------------------------
@app.queue_trigger(arg_name="msg", queue_name=QUEUE, connection="AzureWebJobsStorage")
def run_check(msg: func.QueueMessage) -> None:
    job_id = json.loads(msg.get_body().decode("utf-8"))["jobId"]
    st = store().get_status(job_id)
    if st is None or st.get("state") in ("done", "failed"):
        return                                    # unknown, or a repeated message for a finished job
    st["state"] = "running"
    st["startedUtc"] = iso(_now())
    store().put_status(job_id, st)
    req = st["request"]
    last = [0.0]

    def on_progress(done: int, total: int) -> None:
        if time.monotonic() - last[0] > 10 or done == total:
            last[0] = time.monotonic()
            st["progress"] = {"done": done, "total": total, "message": "Checking names"}
            store().put_status(job_id, st)

    def progress(text: str) -> None:
        logging.info("P-256 check %s: %s", job_id, text)
        if text.startswith("Looking up"):
            st["progress"] = {"done": 0, "total": 0, "message": text}
            store().put_status(job_id, st)

    try:
        result = Checker(Config.from_env()).run(req.get("domains", []), req.get("hosts", []),
                                                progress=progress, on_progress=on_progress)
        name = file_name(result)
        store().put_file(job_id, name, build_workbook(result, requested_by=req.get("requestedBy", "")))
        rows = result.sorted_rows()
        st.update({
            "state": "done", "finishedUtc": iso(_now()), "fileName": name, "counts": result.counts(),
            "downloadToken": secrets.token_urlsafe(16),
            "fixNeeded": [{"name": r.name, "issuingCa": r.issuing_ca, "p256CaFound": r.p256_ca_found,
                           "expires": r.expires.isoformat() if r.expires else "", "checkedFrom": r.checked_from}
                          for r in rows if r.status == FIX][:25],
            "progress": {"done": result.host_count + result.wildcard_count,
                         "total": result.host_count + result.wildcard_count, "message": "Finished"},
        })
        store().put_status(job_id, st)
        logging.info("P-256 check %s done: %s", job_id, result.counts())
    except Exception as e:  # record the failure so the agent can say so
        logging.exception("P-256 check %s failed", job_id)
        st.update({"state": "failed", "finishedUtc": iso(_now()), "error": f"{type(e).__name__}: {e}"})
        store().put_status(job_id, st)
