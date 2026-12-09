declare const require: (m: string) => { readFileSync(p: string, e: string): string };
declare const process: { exit(c: number): void };
const fx = JSON.parse(require("fs").readFileSync("fixture.json", "utf8")) as { sub: string; apex: string; samples: string };
let failures = 0;
function check(cond: boolean, msg: string) { if (!cond) { failures++; console.log("FAIL: " + msg); } else { console.log("ok: " + msg); } }

const wb = new ExcelScript.Workbook();
const plan = Plan.run(wb, "https://Example.COM/", fx.sub, "");     // apex search failed
console.log(JSON.stringify(plan));
check(plan.length === 4, "plan returns one sample per CA");
check(plan.map((s) => s.caName).join("|") === "E7 (Let's Encrypt)|R13 (Let's Encrypt)|WE1 (Google Trust Services)|ZeroSSL ECC Domain Secure Site CA (ZeroSSL)", "CA names sorted");
const we1 = plan.filter((s) => s.caId === 1)[0];
check(we1.crtshId === 11, "newest WE1 certificate under the domain (other.example.org ignored)");
const sum = Report.run(wb, fx.samples, "james@example.com", "");
console.log(JSON.stringify(sum));
const ws = wb.getWorksheet("Results")!;
const vals = ws.getUsedRange()!.getValues();
vals.forEach((r) => console.log(r.slice(0, 11).join(" | ")));
check(wb.getWorksheets().map((s) => s.getName()).join(",") === "Results,Summary,About", "only the three sheets remain");
check(ws.tables.length === 1 && ws.tables[0].name === "P256Results" && ws.tables[0].address === "Results!A1:L7", "table covers header + 6 rows");
const row = (n: string, ca: string) => vals.filter((r) => r[1] === n && String(r[6]).indexOf(ca) === 0)[0];
check(row("shop.example.com", "WE1")[0] === "FIX NEEDED" && row("shop.example.com", "WE1")[4] === "2027-04-01", "WE1 by signature, newest expiry");
check(row("shop.example.com", "WE1")[5] === "Yes", "still valid on 15 Mar 2027");
check(row("shop.example.com", "E7")[0] === "OK" && row("shop.example.com", "E7")[7] === "P-384", "E7 OK from base64 PEM");
check(row("www.example.com", "R13")[0] === "OK" && row("www.example.com", "R13")[7] === "RSA-2048", "RSA from JSON text with DER");
check(row("*.example.com", "ZeroSSL")[0] === "CHECK BY HAND", "sample not downloadable and not known: by hand");
check(row("*.example.com", "NOT") === undefined && vals[1][0] === "FIX NEEDED", "worst first");
check(vals.filter((r) => r[0] === "NOT CHECKED" && r[1] === "example.com").length === 1, "failed apex search is NOT CHECKED");
check(row("shop.example.com", "WE1")[9] === "E7 (Let's Encrypt); WE1 (Google Trust Services)", "CT log CAs");
check(sum.fixNeeded === 1 && sum.checkByHand === 1 && sum.notChecked === 1 && sum.ok === 3, "summary counts");
// known-by-name fallback: WE1 sample missing
const wb2 = new ExcelScript.Workbook();
Plan.run(wb2, "example.com", fx.sub, fx.apex);
const s2 = Report.run(wb2, "[]", "", "");
const v2 = wb2.getWorksheet("Results")!.getUsedRange()!.getValues();
check(v2.filter((r) => r[1] === "example.com")[0][8] === "WE1 (known P-256 issuing CA, by name)", "WE1 known by name when no sample");
check(s2.notChecked === 0 && s2.fixNeeded === 2, "apex present: 2 WE1 rows by name");
// empty domain result
const wb3 = new ExcelScript.Workbook();
Plan.run(wb3, "nothing.test", "[]", "[]");
const s3 = Report.run(wb3, "[]", "", "");
check(s3.rows === 0 && wb3.getWorksheet("Results")!.tables[0].address === "Results!A1:L2", "no certificates: table with a note row");
process.exit(failures ? 1 : 0);
