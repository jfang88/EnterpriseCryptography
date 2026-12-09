"""Excel results: one filterable table (worst first), a summary sheet and a column guide."""
from __future__ import annotations

import csv
import datetime as _dt
import io
from collections import Counter
from typing import Optional

from openpyxl import Workbook
from openpyxl.formatting.rule import FormulaRule
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.table import Table, TableStyleInfo

from .checker import CHECK, FIX, NOTCHK, OK, VERSION, Result

ADVISORY = "IT Advisory ITA-2026-12-01: Chrome distrust of P-256 certificate authorities (15 March 2027)"

# (header, Row attribute or property, width)
COLUMNS = [
    ("Status", "status", 15),
    ("Name", "name", 34),
    ("Domain", "domain", 20),
    ("Checked from", "checked_from", 30),
    ("Expires", "expires", 12),
    ("Still valid on 15 Mar 2027", "valid_on_distrust", 14),
    ("Server key", "server_key", 11),
    ("Issuing CA", "issuing_ca", 34),
    ("Root CA", "root_ca", 40),
    ("Root key", "root_key", 20),
    ("P-256 CA found", "p256_ca_found", 40),
    ("CT log CAs", "ct_log_cas", 40),
    ("Notes", "notes", 90),
]

FILLS = {FIX: "F8CBAD", CHECK: "FFE699", NOTCHK: "D9D9D9", OK: "C6EFCE"}

STATUS_HELP = [
    (FIX, "A CA in the chain (intermediate, cross-certificate or root) has a P-256 key. Reissue from a "
          "P-384 or RSA CA chain; stop renewing from this CA."),
    (CHECK, "The root CA could not be found or a certificate could not be downloaded. Check this CA "
            "against advisory section 4."),
    (NOTCHK, "Could not connect and no CT log copy was available, or the crt.sh lookup failed. Results "
             "for this name are missing: see Notes."),
    (OK, "No P-256 CA in the chain. No action."),
]

COLUMN_HELP = [
    ("Status", "FIX NEEDED, CHECK BY HAND, NOT CHECKED or OK (see above)."),
    ("Name", "Hostname (with :port if not 443), or a *. wildcard name."),
    ("Domain", "The domain searched in the CT logs that this name belongs to (blank for hosts given directly)."),
    ("Checked from", "live server; CT log copy (server not reachable); CT log copy (another CA for this name); "
                     "CT log copy (wildcard); server not reachable; crt.sh lookup failed."),
    ("Expires", "Expiry date of the certificate checked."),
    ("Still valid on 15 Mar 2027", "Yes: if affected, it fails in Chrome before it expires, so reissue early. "
                                   "No: replace it at renewal, from a P-384 or RSA chain."),
    ("Server key", "Key of the server certificate. A P-256 key here is fine on its own."),
    ("Issuing CA", "The CA that signed the server certificate, as \"name (organisation)\"."),
    ("Root CA", "The root the chain ends at. \"not checked\": only the server certificate was available."),
    ("Root key", "The root's key type. \"(from signature)\": read from the root's signature on the CA "
                 "certificate below it."),
    ("P-256 CA found", "The CA certificate(s) with a P-256 key: the reason for FIX NEEDED."),
    ("CT log CAs", "Every CA with an unexpired certificate for this name in the CT logs."),
    ("Notes", "What to do next."),
]

LIMITS = [
    "The checker runs in the cloud: it reads the chain each public server sends, plus the root. Sites that "
    "are internal or firewalled are checked from their Certificate Transparency (CT) log copy instead, and "
    "you must confirm where those certificates are deployed.",
    "It reports what one server returns. Behind a load balancer or CDN with several certificates, check each "
    "hostname and region.",
    "Chrome builds its own path; with cross-signed chains it may differ from the chain the server sends.",
    "The domain search relies on crt.sh. A failed lookup is a NOT CHECKED row, never \"no certificates\".",
    "Check the first results against a browser's certificate viewer.",
]


def _cell_value(row, attr):
    v = getattr(row, attr)
    return v if v is not None else ""


def build_workbook(result: Result, requested_by: str = "", title: Optional[str] = None) -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "Results"
    rows = result.sorted_rows()

    ws.append([c[0] for c in COLUMNS])
    for r in rows:
        ws.append([_cell_value(r, c[1]) for c in COLUMNS])
    n = max(len(rows), 1)
    if not rows:  # a table needs at least one data row
        ws.append([""] * len(COLUMNS))
    last_col = get_column_letter(len(COLUMNS))
    ref = f"A1:{last_col}{n + 1}"
    table = Table(displayName="P256Results", ref=ref)
    table.tableStyleInfo = TableStyleInfo(name="TableStyleMedium2", showRowStripes=True)
    ws.add_table(table)

    for i, (_, attr, width) in enumerate(COLUMNS, start=1):
        ws.column_dimensions[get_column_letter(i)].width = width
    exp_col = get_column_letter([c[1] for c in COLUMNS].index("expires") + 1)
    for cell in ws[exp_col][1:]:
        cell.number_format = "yyyy-mm-dd"
    top, wrap = Alignment(vertical="top"), Alignment(wrap_text=True, vertical="top")
    for row in ws.iter_rows(min_row=2):
        for cell in row:
            cell.alignment = top
        row[-1].alignment = wrap          # Notes
    ws.freeze_panes = "C2"
    ws.page_setup.orientation = "landscape"
    ws.page_setup.fitToWidth, ws.page_setup.fitToHeight = 1, 0
    ws.sheet_properties.pageSetUpPr.fitToPage = True
    ws.print_title_rows = "1:1"
    for status, color in FILLS.items():
        ws.conditional_formatting.add(
            f"A2:A{n + 1}", FormulaRule(formula=[f'$A2="{status}"'], fill=PatternFill("solid", fgColor=color)))

    _summary(wb.create_sheet("Summary"), result, rows, requested_by, title)
    _about(wb.create_sheet("About"))
    wb.active = 0

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def _summary(ws, result: Result, rows, requested_by: str, title: Optional[str]):
    bold = Font(bold=True)
    ws.column_dimensions["A"].width = 34
    ws.column_dimensions["B"].width = 70
    ws.append([title or "P-256 CA chain check"])
    ws["A1"].font = Font(bold=True, size=14)
    ws.append([ADVISORY])
    ws.append([])
    meta = [
        ("Run started (UTC)", result.started.strftime("%Y-%m-%d %H:%M")),
        ("Run finished (UTC)", result.finished.strftime("%Y-%m-%d %H:%M")),
        ("Requested by", requested_by or ""),
        ("Domains searched in CT logs", ", ".join(result.domains) or "(none)"),
        ("Hostnames checked", result.host_count),
        ("Wildcard names checked", result.wildcard_count),
        ("crt.sh lookups that failed", ", ".join(result.ct_failed) or "none"),
        ("Root certificates in trust store", result.trust_roots),
        ("Checker version", VERSION),
    ]
    for k, v in meta:
        ws.append([k, v])
        ws.cell(ws.max_row, 1).font = bold
    ws.append([])
    ws.append(["Status", "Rows"])
    ws.cell(ws.max_row, 1).font = bold
    ws.cell(ws.max_row, 2).font = bold
    counts = result.counts()
    for s in (FIX, CHECK, NOTCHK, OK):
        ws.append([s, counts.get(s, 0)])
        ws.cell(ws.max_row, 1).fill = PatternFill("solid", fgColor=FILLS[s])
        ws.cell(ws.max_row, 2).alignment = Alignment(horizontal="left")
    ws.append(["Total", len(rows)])
    ws.cell(ws.max_row, 2).alignment = Alignment(horizontal="left")

    fix_by_ca = Counter(r.issuing_ca or "(unknown)" for r in rows if r.status == FIX)
    if fix_by_ca:
        ws.append([])
        ws.append(["FIX NEEDED by issuing CA", "Rows"])
        ws.cell(ws.max_row, 1).font = bold
        ws.cell(ws.max_row, 2).font = bold
        for ca, cnt in fix_by_ca.most_common():
            ws.append([ca, cnt])
            ws.cell(ws.max_row, 2).alignment = Alignment(horizontal="left")
    early = sum(1 for r in rows if r.status == FIX and r.valid_on_distrust == "Yes")
    if early:
        ws.append([])
        ws.append([f"{early} FIX NEEDED certificate(s) are still valid on 15 Mar 2027: reissue them early "
                   "(filter Results by Status and \"Still valid on 15 Mar 2027\")."])
        ws.cell(ws.max_row, 1).font = Font(bold=True, color="C00000")
    ws.append([])
    ws.append(["Use the filter arrows on the Results sheet to filter by status, domain, issuing CA or expiry."])


def _about(ws):
    bold = Font(bold=True)
    ws.column_dimensions["A"].width = 30
    ws.column_dimensions["B"].width = 110
    ws.append(["Statuses"])
    ws["A1"].font = Font(bold=True, size=12)
    for s, h in STATUS_HELP:
        ws.append([s, h])
        ws.cell(ws.max_row, 1).fill = PatternFill("solid", fgColor=FILLS[s])
        ws.cell(ws.max_row, 2).alignment = Alignment(wrap_text=True, vertical="top")
    ws.append([])
    ws.append(["Columns"])
    ws.cell(ws.max_row, 1).font = Font(bold=True, size=12)
    for c, h in COLUMN_HELP:
        ws.append([c, h])
        ws.cell(ws.max_row, 1).font = bold
        ws.cell(ws.max_row, 2).alignment = Alignment(wrap_text=True, vertical="top")
    ws.append([])
    ws.append(["Limits"])
    ws.cell(ws.max_row, 1).font = Font(bold=True, size=12)
    for t in LIMITS:
        ws.append(["", t])
        ws.cell(ws.max_row, 2).alignment = Alignment(wrap_text=True, vertical="top")


def build_csv(result: Result) -> str:
    """Same columns as check-p256-chain.sh, sorted worst first (plus domain)."""
    buf = io.StringIO()
    w = csv.writer(buf, quoting=csv.QUOTE_ALL, lineterminator="\n")
    w.writerow(["status", "name", "checked_from", "expires", "server_key", "issuing_ca", "root_ca", "root_key",
                "p256_ca_found", "ct_log_cas", "notes", "domain"])
    for r in result.sorted_rows():
        d = r.as_dict()
        w.writerow([d[k] for k in ("status", "name", "checked_from", "expires", "server_key", "issuing_ca",
                                   "root_ca", "root_key", "p256_ca_found", "ct_log_cas", "notes", "domain")])
    return buf.getvalue()


def file_name(result: Result, now: Optional[_dt.datetime] = None) -> str:
    now = now or result.finished
    scope = result.domains[0] if len(result.domains) == 1 else (
        f"{len(result.domains)}-domains" if result.domains else "hosts")
    safe = "".join(ch if ch.isalnum() or ch in "-." else "-" for ch in scope)
    return f"P256-check_{safe}_{now.strftime('%Y-%m-%d_%H%M')}.xlsx"
