/**
 * P256 CT - Report  (Office Script, CT-only edition of the P-256 Copilot agent, ITA-2026-12-01)
 *
 * Step 2 of 2. Reads the hidden "_ct" sheet written by "P256 CT - Plan", reads the key of each
 * issuing CA from the signature on one sample certificate per CA (an ECDSA signature made by a
 * P-256 key has values of at most 32 bytes, P-384 48 bytes; an RSA signature is as long as the key),
 * and writes a filterable "Results" table, worst first, plus "Summary" and "About" sheets.
 *
 * Parameters:
 *   samplesJson  JSON array the flow built: [{"caId": 1, "crtshId": 2, "body": <body of https://crt.sh/?d=2>}]
 *                body may be PEM text, base64, or the {"$content-type","$content"} object Power Automate
 *                gives for binary responses. Missing or failed downloads are fine.
 *   requestedBy  shown on the Summary sheet
 *   p256CaNames  optional "|"-separated names of issuing CAs known to have P-256 keys, used only when a
 *                sample could not be downloaded (default "WE1")
 */

interface Sample {
  caId?: number;
  crtshId?: number;
  body?: string | BinaryBody;
}

interface BinaryBody {
  "$content"?: string;
  "$content-type"?: string;
}

interface CaVerdict {
  key: string;      // P-256, P-384, RSA-2048, ... or "" if unknown
  how: string;      // "signature" | "name" | ""
}

interface Pick {
  name: string;
  ca: string;
  caId: number;
  id: number;
  notAfter: string;
}

interface Summary {
  domain: string;
  rows: number;
  fixNeeded: number;
  checkByHand: number;
  notChecked: number;
  ok: number;
  fixNeededNames: string;
  message: string;
}

const FIX = "FIX NEEDED";
const CHECK = "CHECK BY HAND";
const NOTCHK = "NOT CHECKED";
const OK = "OK";
const REISSUE = "Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA).";
const HEADERS = ["Status", "Name", "Domain", "Checked from", "Expires", "Still valid on 15 Mar 2027",
  "Issuing CA", "Issuing CA key", "P-256 CA found", "CT log CAs", "crt.sh id", "Notes"];
const WIDTHS = [95, 200, 120, 190, 75, 85, 210, 85, 240, 240, 70, 520];
const FILLS: string[][] = [[FIX, "#F8CBAD"], [CHECK, "#FFE699"], [NOTCHK, "#D9D9D9"], [OK, "#C6EFCE"]];

function main(workbook: ExcelScript.Workbook, samplesJson: string, requestedBy: string, p256CaNames: string): Summary {
  const ct = workbook.getWorksheet("_ct");
  if (!ct) {
    throw new Error("Run 'P256 CT - Plan' on this workbook first.");
  }
  const domain = String(ct.getRange("H1").getValue());
  const used = ct.getUsedRange();
  const data = used ? used.getValues() : [];
  const knownP256 = (p256CaNames && p256CaNames.trim() !== "" ? p256CaNames : "WE1")
    .split("|").map((s: string) => s.trim()).filter((s: string) => s !== "");

  // 1. the key of each issuing CA, from its sample certificate
  const verdicts: Map<number, CaVerdict> = new Map();
  for (const s of parseSamples(samplesJson)) {
    const der = certBytes(s.body);
    const key = der ? signatureKey(der) : "";
    if (s.caId !== undefined && key !== "") {
      verdicts.set(Number(s.caId), { key: key, how: "signature" });
    }
  }

  // 2. one row per name and issuing CA (the newest certificate from that CA)
  const picks: Map<string, Pick> = new Map();
  const casByName: Map<string, string[]> = new Map();
  const failed: string[] = [];
  for (let i = 1; i < data.length; i++) {
    const r = data[i];
    if (String(r[0]) === "failed") {
      failed.push(String(r[1]));
      continue;
    }
    if (String(r[0]) !== "name") {
      continue;
    }
    const p: Pick = { name: String(r[1]), ca: String(r[2]), caId: Number(r[3]), id: Number(r[4]), notAfter: String(r[5]) };
    const k = p.name + "\t" + p.ca;
    const cur = picks.get(k);
    if (cur === undefined || p.id > cur.id) {
      picks.set(k, p);
    }
    const list = casByName.get(p.name) || [];
    if (list.indexOf(p.ca) < 0) {
      list.push(p.ca);
      casByName.set(p.name, list);
    }
  }

  const rows: (string | number)[][] = [];
  for (const q of failed) {
    rows.push([NOTCHK, q, domain, "crt.sh lookup failed", "", "", "", "", "", "", "",
      "crt.sh did not answer, so certificates for " + q + " are MISSING from these results. Ask the agent " +
      "to run the check again later."]);
  }
  picks.forEach((p: Pick) => {
    const cas = (casByName.get(p.name) || []).slice().sort().join("; ");
    const v = verdicts.get(p.caId);
    const cn = p.ca.split(" (")[0];
    const where = p.name.indexOf("*.") === 0 ? "Find the servers that use this wildcard certificate. "
      : "From the CT logs: confirm where this certificate is deployed. ";
    let status = OK;
    let found = "";
    let key = v ? v.key : "";
    let notes = "";
    if (v && v.key === "P-256") {
      status = FIX;
      found = p.ca + " (issuing CA; P-256 signature)";
      notes = REISSUE + " " + where;
    } else if (!v && knownP256.indexOf(cn) >= 0) {
      status = FIX;
      found = cn + " (known P-256 issuing CA, by name)";
      key = "P-256 (by name)";
      notes = REISSUE + " The sample certificate could not be downloaded from crt.sh, so this is from the CA's name. " + where;
    } else if (!v) {
      status = CHECK;
      notes = "The sample certificate for this CA could not be downloaded from crt.sh: check this CA against " +
        "advisory section 4, or run the check again later.";
    } else {
      notes = "Issuing CA key is " + v.key + ". The root CA is not checked in the CT-only edition.";
    }
    rows.push([status, p.name, domain, "CT log (issuing CA only)", p.notAfter,
      p.notAfter === "" ? "" : (p.notAfter >= "2027-03-15" ? "Yes" : "No"),
      p.ca, key, found, cas, p.id, notes.trim()]);
  });
  const rank = (s: string): number => s === FIX ? 1 : (s === CHECK ? 2 : (s === NOTCHK ? 3 : 4));
  rows.sort((a, b) => {
    const d = rank(String(a[0])) - rank(String(b[0]));
    if (d !== 0) {
      return d;
    }
    return String(a[1]) < String(b[1]) ? -1 : (String(a[1]) > String(b[1]) ? 1 : 0);
  });

  // 3. the workbook
  writeResults(workbook, rows);
  const summary = makeSummary(domain, rows);
  writeSummary(workbook, summary, requestedBy, failed);
  writeAbout(workbook);
  ct.delete();
  for (const w of workbook.getWorksheets()) {
    if (["Results", "Summary", "About"].indexOf(w.getName()) < 0) {
      w.delete();
    }
  }
  const results = workbook.getWorksheet("Results");
  if (results) {
    results.activate();
  }
  return summary;
}

// ---- workbook ---------------------------------------------------------------------------------
function freshSheet(workbook: ExcelScript.Workbook, name: string): ExcelScript.Worksheet {
  const old = workbook.getWorksheet(name);
  if (old) {
    old.delete();
  }
  return workbook.addWorksheet(name);
}

function writeResults(workbook: ExcelScript.Workbook, rows: (string | number)[][]) {
  const ws = freshSheet(workbook, "Results");
  const values: (string | number)[][] = [HEADERS];
  for (const r of rows) {
    values.push(r);
  }
  if (rows.length === 0) {
    values.push(["", "", "", "", "", "", "", "", "", "", "", "No certificates found for this domain in the CT logs."]);
  }
  const all = ws.getRangeByIndexes(0, 0, values.length, HEADERS.length);
  all.setValues(values);
  const table = ws.addTable(all.getAddress(), true);
  table.setName("P256Results");
  table.setPredefinedTableStyle("TableStyleMedium2");
  for (let c = 0; c < WIDTHS.length; c++) {
    ws.getRangeByIndexes(0, c, 1, 1).getFormat().setColumnWidth(WIDTHS[c]);
  }
  const body = ws.getRangeByIndexes(1, 0, values.length - 1, HEADERS.length);
  body.getFormat().setVerticalAlignment(ExcelScript.VerticalAlignment.top);
  ws.getRangeByIndexes(1, HEADERS.length - 1, values.length - 1, 1).getFormat().setWrapText(true);
  const status = ws.getRangeByIndexes(1, 0, values.length - 1, 1);
  for (const f of FILLS) {
    const custom = status.addConditionalFormat(ExcelScript.ConditionalFormatType.custom).getCustom();
    if (custom) {
      custom.getRule().setFormula("=$A2=\"" + f[0] + "\"");
      custom.getFormat().getFill().setColor(f[1]);
    }
  }
  ws.getFreezePanes().freezeRows(1);
}

function makeSummary(domain: string, rows: (string | number)[][]): Summary {
  const count = (s: string): number => rows.filter((r) => r[0] === s).length;
  const fixNames = rows.filter((r) => r[0] === FIX).map((r) => String(r[1]) + " (" + String(r[6]) + ")");
  const s: Summary = {
    domain: domain, rows: rows.length, fixNeeded: count(FIX), checkByHand: count(CHECK),
    notChecked: count(NOTCHK), ok: count(OK),
    fixNeededNames: fixNames.slice(0, 25).join("; ") + (fixNames.length > 25 ? "; ..." : ""),
    message: "",
  };
  s.message = "P-256 CA check (CT-only) for " + domain + ": " + s.rows + " rows. FIX NEEDED " + s.fixNeeded +
    ", CHECK BY HAND " + s.checkByHand + ", NOT CHECKED " + s.notChecked + ", OK " + s.ok + ".";
  return s;
}

function writeSummary(workbook: ExcelScript.Workbook, s: Summary, requestedBy: string, failed: string[]) {
  const ws = freshSheet(workbook, "Summary");
  const v: (string | number)[][] = [
    ["P-256 CA chain check (CT-only edition)", ""],
    ["IT Advisory ITA-2026-12-01: Chrome distrust of P-256 certificate authorities (15 March 2027)", ""],
    ["", ""],
    ["Domain searched in CT logs", s.domain],
    ["Generated (UTC)", new Date().toISOString().substring(0, 16).replace("T", " ")],
    ["Requested by", requestedBy ? requestedBy : ""],
    ["crt.sh lookups that failed", failed.length ? failed.join(", ") : "none"],
    ["", ""],
    ["Status", "Rows"],
    [FIX, s.fixNeeded],
    [CHECK, s.checkByHand],
    [NOTCHK, s.notChecked],
    [OK, s.ok],
    ["Total", s.rows],
    ["", ""],
    ["Use the filter arrows on the Results sheet to filter by status, issuing CA or expiry.", ""],
    ["This edition checks each issuing CA's key from the CT logs only. For the live chain and the root CA, " +
      "use the full (Azure) edition or check-p256-chain.sh.", ""],
  ];
  ws.getRangeByIndexes(0, 0, v.length, 2).setValues(v);
  ws.getRange("A1").getFormat().getFont().setBold(true);
  ws.getRange("A1").getFormat().getFont().setSize(14);
  ws.getRange("A4:A7").getFormat().getFont().setBold(true);
  ws.getRange("A9:B9").getFormat().getFont().setBold(true);
  for (let i = 0; i < FILLS.length; i++) {
    ws.getRangeByIndexes(9 + i, 0, 1, 1).getFormat().getFill().setColor(FILLS[i][1]);
  }
  ws.getRange("B10:B14").getFormat().setHorizontalAlignment(ExcelScript.HorizontalAlignment.left);
  ws.getRange("A:A").getFormat().setColumnWidth(190);
  ws.getRange("B:B").getFormat().setColumnWidth(380);
}

function writeAbout(workbook: ExcelScript.Workbook) {
  const ws = freshSheet(workbook, "About");
  const v: string[][] = [
    ["Statuses", ""],
    [FIX, "The issuing CA has a P-256 key (read from the signature on one of its certificates), or the CA is " +
      "known by name to have one. Reissue from a P-384 or RSA CA chain; stop renewing from this CA."],
    [CHECK, "No sample certificate for this CA could be downloaded from crt.sh. Check the CA against advisory " +
      "section 4, or run the check again later."],
    [NOTCHK, "The crt.sh search failed, so names are missing from the results."],
    [OK, "The issuing CA does not have a P-256 key. The root CA is not checked in this edition."],
    ["", ""],
    ["Columns", ""],
    ["Checked from", "Always the CT logs in this edition: the certificate that was issued, not necessarily what " +
      "a server sends today."],
    ["Expires", "Expiry date of the newest certificate from this CA for this name."],
    ["Still valid on 15 Mar 2027", "Yes: if affected, it fails in Chrome before it expires, so reissue early."],
    ["Issuing CA key", "Key type of the issuing CA, read from the signature on a sample certificate."],
    ["CT log CAs", "Every CA with an unexpired certificate for this name in the CT logs."],
    ["crt.sh id", "Open https://crt.sh/?id=<id> to see the certificate."],
    ["", ""],
    ["Limits", ""],
    ["", "CT logs show what was issued, not what is deployed: confirm where each certificate is installed."],
    ["", "The root CA is not checked. Almost all affected certificates come from P-256 issuing CAs (Google Trust " +
      "Services WE1, Sectigo/ZeroSSL ECC, SSL.com for Cloudflare, Amazon ECDSA 256), which this edition catches; " +
      "a P-384 or RSA CA under a P-256 root is not caught. Use the full edition or check-p256-chain.sh for that."],
    ["", "Large domains can time out on crt.sh; a failed search is a NOT CHECKED row, never 'no certificates'."],
  ];
  ws.getRangeByIndexes(0, 0, v.length, 2).setValues(v);
  ws.getRange("A:A").getFormat().setColumnWidth(170);
  ws.getRange("B:B").getFormat().setColumnWidth(620);
  ws.getRange("B:B").getFormat().setWrapText(true);
  ws.getRange("A1").getFormat().getFont().setBold(true);
  ws.getRange("A7").getFormat().getFont().setBold(true);
  ws.getRange("A15").getFormat().getFont().setBold(true);
}

// ---- certificates -----------------------------------------------------------------------------
function parseSamples(json: string): Sample[] {
  const t = (json ? json : "").trim();
  if (t === "") {
    return [];
  }
  try {
    const v = JSON.parse(t) as Sample[];
    return Array.isArray(v) ? v : [];
  } catch (e) {
    return [];
  }
}

/** DER bytes of the first certificate in a downloaded body, or null. */
function certBytes(body: string | BinaryBody | undefined): number[] | null {
  if (body === undefined || body === null) {
    return null;
  }
  let text = "";
  if (typeof body === "string") {
    text = body;
    const t = text.trim();
    if (t.charAt(0) === "{") {           // Power Automate's binary wrapper, as text
      try {
        const o = JSON.parse(t) as BinaryBody;
        if (o["$content"]) {
          return certBytes(o);
        }
      } catch (e) {
        return null;
      }
    }
  } else {
    const c = body["$content"];
    if (!c) {
      return null;
    }
    const raw = base64Decode(c);
    if (raw.length > 0 && raw[0] === 0x30) {
      return raw;                        // DER
    }
    text = "";
    for (let i = 0; i < raw.length && i < 20000; i++) {
      text += String.fromCharCode(raw[i]);
    }
  }
  const b = text.indexOf("-----BEGIN CERTIFICATE-----");
  if (b >= 0) {
    const e = text.indexOf("-----END CERTIFICATE-----", b);
    if (e < 0) {
      return null;
    }
    return base64Decode(text.substring(b + 27, e));
  }
  const raw = base64Decode(text);        // plain base64 of DER
  return raw.length > 0 && raw[0] === 0x30 ? raw : null;
}

function base64Decode(s: string): number[] {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const out: number[] = [];
  let buf = 0;
  let bits = 0;
  for (let i = 0; i < s.length; i++) {
    const ch = s.charAt(i);
    if (ch === "=") {
      break;
    }
    const v = alphabet.indexOf(ch === "-" ? "+" : (ch === "_" ? "/" : ch));
    if (v < 0) {
      continue;                          // whitespace and line breaks
    }
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push((buf >> bits) & 0xff);
    }
  }
  return out;
}

interface Tlv { tag: number; start: number; len: number; }   // start = first content byte

function tlv(b: number[], pos: number): Tlv {
  const tag = b[pos];
  let len = b[pos + 1];
  let start = pos + 2;
  if (len & 0x80) {
    const n = len & 0x7f;
    len = 0;
    for (let i = 0; i < n; i++) {
      len = len * 256 + b[pos + 2 + i];
    }
    start = pos + 2 + n;
  }
  if (tag === undefined || start + len > b.length) {
    throw new Error("bad DER");
  }
  return { tag: tag, start: start, len: len };
}

function kids(b: number[], t: Tlv): Tlv[] {
  const out: Tlv[] = [];
  let p = t.start;
  while (p < t.start + t.len) {
    const k = tlv(b, p);
    out.push(k);
    p = k.start + k.len;
  }
  return out;
}

function oid(b: number[], t: Tlv): string {
  const parts: number[] = [];
  let v = 0;
  for (let i = t.start; i < t.start + t.len; i++) {
    v = v * 128 + (b[i] & 0x7f);
    if (!(b[i] & 0x80)) {
      parts.push(v);
      v = 0;
    }
  }
  if (parts.length === 0) {
    return "";
  }
  const first = parts[0] < 40 ? 0 : (parts[0] < 80 ? 1 : 2);
  return [first, parts[0] - first * 40].concat(parts.slice(1)).join(".");
}

function intLen(b: number[], t: Tlv): number {
  let n = t.len;
  let p = t.start;
  while (n > 1 && b[p] === 0) {
    n--;
    p++;
  }
  return n;
}

/** Key type of the CA that signed this certificate, from the signature: P-256, P-384, P-521, RSA-n or "". */
function signatureKey(der: number[]): string {
  try {
    const cert = kids(der, tlv(der, 0));
    const alg = oid(der, kids(der, cert[1])[0]);
    const sig = cert[2];                         // BIT STRING: first byte = unused bits
    if (alg.indexOf("1.2.840.10045.4.") === 0) { // ecdsa-with-SHA*
      const seq = tlv(der, sig.start + 1);
      const rs = kids(der, seq);
      const m = Math.max(intLen(der, rs[0]), intLen(der, rs[1]));
      return m <= 32 ? "P-256" : (m <= 48 ? "P-384" : (m <= 66 ? "P-521" : ""));
    }
    if (alg.indexOf("1.2.840.113549.1.1.") === 0) {
      return "RSA-" + (sig.len - 1) * 8;
    }
    return "";
  } catch (e) {
    return "";
  }
}
