/**
 * P256 CT - Plan  (Office Script, CT-only edition of the P-256 Copilot agent, ITA-2026-12-01)
 *
 * Step 1 of 2, run by the agent flow on a fresh copy of the template workbook.
 * Reads the two crt.sh searches the flow made for one domain, keeps the names under that domain,
 * stores them on a hidden sheet "_ct", and returns one sample certificate (crt.sh id) per issuing CA.
 * The flow downloads those samples and passes them to "P256 CT - Report".
 *
 * Parameters (all text; pass the HTTP action bodies with string(...), or '' if the action failed):
 *   domain        the domain searched, e.g. example.com
 *   subdomainsJson  body of https://crt.sh/?q=%25.<domain>&output=json&exclude=expired&deduplicate=Y
 *   apexJson        body of https://crt.sh/?q=<domain>&output=json&exclude=expired&deduplicate=Y
 */

interface CtEntry {
  id?: number;
  issuer_ca_id?: number;
  issuer_name?: string;
  name_value?: string;
  not_after?: string;
}

interface Sample {
  caId: number;
  caName: string;
  crtshId: number;
}

function main(workbook: ExcelScript.Workbook, domain: string, subdomainsJson: string, apexJson: string): Sample[] {
  const d = normaliseDomain(domain);
  // rows for the hidden sheet: kind, name, CA label, CA id, crt.sh id, not_after
  const rows: (string | number)[][] = [["kind", "name", "ca", "caId", "crtshId", "notAfter"]];
  const seen: Set<string> = new Set();
  const newestByCa: Map<number, Sample> = new Map();

  const searches: string[][] = [["*." + d, subdomainsJson], [d, apexJson]];
  for (const s of searches) {
    const entries = parseCt(s[1]);
    if (entries === null) {
      rows.push(["failed", s[0], "", 0, 0, ""]);
      continue;
    }
    for (const e of entries) {
      const ca = labelFromDn(e.issuer_name ? e.issuer_name : "");
      const caId = e.issuer_ca_id ? Number(e.issuer_ca_id) : 0;
      const id = e.id ? Number(e.id) : 0;
      const notAfter = e.not_after ? String(e.not_after).substring(0, 10) : "";
      const names = (e.name_value ? String(e.name_value) : "").split("\n");
      for (let n of names) {
        n = n.trim().toLowerCase();
        if (n === "" || !(n === d || endsWith(n, "." + d))) {
          continue;
        }
        const key = n + "\t" + ca + "\t" + id;
        if (seen.has(key)) {
          continue;
        }
        seen.add(key);
        rows.push(["name", n, ca, caId, id, notAfter]);
        const best = newestByCa.get(caId);
        if (id > 0 && (best === undefined || id > best.crtshId)) {
          newestByCa.set(caId, { caId: caId, caName: ca, crtshId: id });
        }
      }
    }
  }

  let ws = workbook.getWorksheet("_ct");
  if (ws) {
    ws.delete();
  }
  ws = workbook.addWorksheet("_ct");
  ws.getRangeByIndexes(0, 0, rows.length, 6).setValues(rows);
  ws.getRange("H1").setValue(d);   // the domain, read back by the report script
  ws.setVisibility(ExcelScript.SheetVisibility.hidden);

  const out: Sample[] = [];
  newestByCa.forEach((v: Sample) => { out.push(v); });
  out.sort((a: Sample, b: Sample) => a.caName < b.caName ? -1 : (a.caName > b.caName ? 1 : 0));
  return out;
}

/** A complete crt.sh JSON array, or null if the search failed (never an empty list for a failure). */
function parseCt(body: string): CtEntry[] | null {
  const t = (body ? body : "").trim();
  if (t.length < 2 || t.charAt(0) !== "[" || t.charAt(t.length - 1) !== "]") {
    return null;
  }
  try {
    const parsed = JSON.parse(t) as CtEntry[];
    return Array.isArray(parsed) ? parsed : null;
  } catch (e) {
    return null;
  }
}

function normaliseDomain(v: string): string {
  let d = (v ? v : "").trim().toLowerCase();
  d = d.replace(/^https?:\/\//, "").split("/")[0];
  while (d.indexOf("*.") === 0 || d.indexOf(".") === 0) {
    d = d.indexOf("*.") === 0 ? d.substring(2) : d.substring(1);
  }
  while (d.length > 0 && d.charAt(d.length - 1) === ".") {
    d = d.substring(0, d.length - 1);
  }
  return d;
}

function endsWith(s: string, suffix: string): boolean {
  return s.length >= suffix.length && s.substring(s.length - suffix.length) === suffix;
}

/** "C=US, O=Google Trust Services, CN=WE1" -> "WE1 (Google Trust Services)" (same rule as the bash script). */
function labelFromDn(dnIn: string): string {
  let dn = dnIn.split("\\,").join("%2C");
  let m = dn.match(/"[^"]*"/);
  while (m !== null && m.index !== undefined) {
    const v = m[0].substring(1, m[0].length - 1).split(",").join("%2C");
    dn = dn.substring(0, m.index) + v + dn.substring(m.index + m[0].length);
    m = dn.match(/"[^"]*"/);
  }
  let cn = "";
  let o = "";
  let ou = "";
  for (let kv of dn.split(",")) {
    kv = kv.replace(/^ +/, "");
    if (kv.indexOf("CN=") === 0 && cn === "") {
      cn = kv.substring(3);
    } else if (kv.indexOf("O=") === 0 && o === "") {
      o = kv.substring(2);
    } else if (kv.indexOf("OU=") === 0 && ou === "") {
      ou = kv.substring(3);
    }
  }
  let name = cn;
  if (name === "" || (ou !== "" && cn === o)) {
    name = ou !== "" ? ou : cn;
  }
  if (name === "") {
    name = o;
  }
  if (o !== "" && o !== name) {
    name = name + " (" + o + ")";
  }
  return name.split("%2C").join(",");
}
