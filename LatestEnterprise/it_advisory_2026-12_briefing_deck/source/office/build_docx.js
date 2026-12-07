const fs = require("fs");
const { Document, Packer, Paragraph, TextRun, Table, TableRow, TableCell, WidthType, ShadingType,
  BorderStyle, LevelFormat, AlignmentType } = require("docx");

const BODY = 20; // half-points: 10pt
const DARK = "14213D", BODYC = "1F2733", ACC = "B8460B", OK = "0F6B5C";
const MARGIN = Number(process.env.MARGIN || 1080);
const PAGE_W = 11906, CONTENT_W = PAGE_W - 2 * MARGIN;

const r = (text, o = {}) => new TextRun({ text, ...o });
const b = (text, o = {}) => new TextRun({ text, bold: true, ...o });
const code = (text) => new TextRun({ text, font: "Courier New", size: BODY - 2 });
const p = (children, o = {}) => new Paragraph({ children, spacing: { after: 60 }, ...o });
const h = (text) => new Paragraph({ style: "Heading2", children: [r(text)] });
const bullet = (children) => new Paragraph({ numbering: { reference: "bul", level: 0 }, children, spacing: { after: 40 } });
const num = (children) => new Paragraph({ numbering: { reference: "num", level: 0 }, children, spacing: { after: 40 } });
const box = (children, fill, edge) => new Paragraph({
  children, spacing: { before: 60, after: 80 }, shading: { type: ShadingType.CLEAR, fill, color: "auto" },
  border: { left: { style: BorderStyle.SINGLE, size: 18, color: edge, space: 6 } }, indent: { left: 120, right: 60 },
});

const cellBorder = { style: BorderStyle.SINGLE, size: 4, color: "B9B6AC" };
const borders = { top: cellBorder, bottom: cellBorder, left: cellBorder, right: cellBorder };
const colW = [Math.round(CONTENT_W * 0.17), 0, Math.round(CONTENT_W * 0.2)];
colW[1] = CONTENT_W - colW[0] - colW[2];
const cell = (children, i, header) => new TableCell({
  width: { size: colW[i], type: WidthType.DXA }, borders,
  shading: header ? { type: ShadingType.CLEAR, fill: DARK, color: "auto" } : undefined,
  margins: { top: 30, bottom: 30, left: 80, right: 80 },
  children: [new Paragraph({ children })],
});
const row = (cells, header) => new TableRow({ tableHeader: header, children: cells.map((c, i) => cell(c, i, header)) });
const W = (t) => r(t, { color: "FFFFFF", bold: true });

const doc = new Document({
  creator: "Security Architecture",
  title: "Chrome P-256 CA Distrust: One-Page Brief",
  styles: {
    default: { document: { run: { font: "Arial", size: BODY, color: BODYC } } },
    paragraphStyles: [
      { id: "Title", name: "Title", basedOn: "Normal", run: { font: "Arial", size: 30, bold: true, color: DARK },
        paragraph: { spacing: { before: 0, after: 40 }, keepNext: true } },
      { id: "Heading2", name: "Heading 2", basedOn: "Normal", next: "Normal", quickFormat: true,
        run: { font: "Arial", size: 21, bold: true, color: DARK, allCaps: true },
        paragraph: { spacing: { before: 140, after: 50 }, keepNext: true, outlineLevel: 1 } },
    ],
  },
  numbering: { config: [
    { reference: "bul", levels: [{ level: 0, format: LevelFormat.BULLET, text: "•", alignment: AlignmentType.LEFT,
      style: { paragraph: { indent: { left: 300, hanging: 220 } } } }] },
    { reference: "num", levels: [{ level: 0, format: LevelFormat.DECIMAL, text: "%1.", alignment: AlignmentType.LEFT,
      style: { paragraph: { indent: { left: 300, hanging: 260 } } } }] },
  ] },
  sections: [{
    properties: { page: { size: { width: PAGE_W, height: 16838 }, margin: { top: MARGIN - 180, bottom: MARGIN - 180, left: MARGIN, right: MARGIN } } },
    children: [
      new Paragraph({ style: "Title", children: [r("Chrome distrust of P-256 certificate authorities: problem and actions")] }),
      new Paragraph({ children: [r("IT Advisory ITA-2026-12-01 · Security Architecture · Draft for approval, 7 December 2026 · Audience: IT leads and certificate owners", { size: 17, color: "555555" })],
        border: { bottom: { style: BorderStyle.SINGLE, size: 12, color: ACC, space: 4 } }, spacing: { after: 100 } }),
      box([b("Bottom line: "), r("from "), b("15 March 2027"), r(" Chrome will reject public TLS certificates whose chain includes a CA with a P-256 key. Because certificates last about 90 days, the practical deadline is "), b("15 December 2026"), r(": stop issuing or renewing from affected CAs from that date.")], "F7E6DA", ACC),

      h("The problem"),
      bullet([b("What changes: "), r("Chrome (Microsoft Edge is reported to follow) will stop trusting chains containing a P-256 CA key. Users get a full-page certificate error; on HSTS sites they cannot click through. A P-256 key on the server certificate itself is still fine if its CA chain is P-384 or RSA.")]),
      bullet([b("Our systems in scope: "), r("externally facing websites and browser-called APIs; extranet services we provide to external users or systems, including over leased lines or private links; internal sites that use a public CA certificate; and SSL VPN or remote-access web portals opened in a browser (the VPN tunnel itself is not affected).")]),
      bullet([b("Likely affected CAs (provisional, from industry analysis): "), r("Google Trust Services (WE1), ZeroSSL / Sectigo ECC intermediates, SSL.com (used by Cloudflare), GlobalSign ECC Root CA – R4 and e-Szigno Root CA 2017. "), b("AWS: "), r("only AWS Certificate Manager certificates with an ECDSA P-256 key (chained to Amazon Root CA 3); ACM RSA certificates are not affected. About 25% of all public certificates. "), b("Let’s Encrypt and DigiCert are reported not affected. "), r("Affected CAs will contact their subscribers, but don’t wait: reports say 8 CA owners are affected and only 6 are named, so run the chain check whatever your CA.")]),
      bullet([b("Why: "), r("Chrome cites the urgency of moving to post-quantum and stronger algorithms. No attack on P-256 has been published, and US agencies say recent private findings “do not present an immediate and widespread threat”. This is a fixed-date task, not an emergency.")]),
      box([b("Not affected — no change needed: "), r("certificates from our internal PKI; client certificates, code signing, S/MIME and document signing; SSH keys; TLS key exchange settings (e.g. X25519MLKEM768); encryption at rest, KMS and HSM keys; non-browser clients (Java, .NET, curl, B2B integrations), which use their own trust stores; Firefox and Safari (no date announced). Not affected today does not mean never.")], "E1EFEA", OK),

      h("What each team must confirm"),
      p([r("We have no complete central list of which public CAs we use or when certificates expire, so each team confirms these for the systems it owns and records them in the register (advisory section 6):")]),
      num([b("Every public certificate it owns, "), r("including forgotten ones. Search Certificate Transparency logs "), b("by registered domain, not hostname"), r(", for every domain we own: "), code("https://crt.sh/?q=%25.example.com&exclude=expired"), r(" and "), code("https://crt.sh/?q=example.com&exclude=expired"), r(". Also check cloud consoles, CDN/WAF, load balancers and SaaS hosts.")]),
      num([b("The public CA and issuing intermediate "), r("for each certificate.")]),
      num([b("Whether the chain contains a P-256 CA, "), r("using the read-only script "), code("./check-p256-chain.sh host[:port]"), r(", run from a host on the real network path.")]),
      num([b("When each certificate expires "), r("and when it next renews.")]),
      num([b("How it renews "), r("(automatic or manual) and who can change the CA or key type.")]),
      num([b("The written plan of any platform or vendor "), r("that chooses the CA for us (Cloudflare, AWS, Google Cloud, SaaS).")]),

      h("Actions and dates"),
      new Table({ width: { size: CONTENT_W, type: WidthType.DXA }, columnWidths: colW, rows: [
        row([[W("Date")], [W("Action")], [W("Who")]], true),
        row([[r("This week")], [r("Name one owner per team for the certificate register.")], [r("IT leads")]]),
        row([[b("15 Dec 2026")], [r("Stop issuing or renewing from affected CAs, including auto-renewals. Change the CA or key setting first.")], [r("Certificate owners")]]),
        row([[r("[date]")], [r("Return the completed register to CM/Security.")], [r("Each team")]]),
        row([[r("31 Jan 2027")], [r("Reissue affected certificates from a P-384 or RSA CA chain (P-384 preferred); re-run the check. Escalate vendor or platform blockers.")], [r("Certificate owners")]]),
        row([[b("15 Mar 2027")], [r("Chrome distrust begins. Same day: public certificate lifetime drops to 100 days and public CAs stop issuing client-authentication certificates.")], [r("—")]]),
      ] }),
      p([b("How to fix: "), r("where we choose the CA, reissue from a P-384 or RSA chain. AWS ACM (ECDSA P-256 only): request a replacement with EC_secp384r1 or RSA. Cloudflare: check the CA per hostname and pick an unaffected one where Advanced Certificate Manager allows; otherwise get Cloudflare’s plan. Managed platforms and SaaS: get the provider’s plan and date in writing, then verify the new chain.")], { spacing: { before: 80, after: 80 } }),
      new Paragraph({ children: [r("Full detail, check script and register template: IT Advisory ITA-2026-12-01 (LatestEnterprise/it_advisory_2026-12_chrome_p256_ca_distrust.md). Open items: affected-CA list is provisional; other browsers and trust stores may follow.", { size: 16, color: "666666" })],
        border: { top: { style: BorderStyle.SINGLE, size: 4, color: "CCCCCC", space: 3 } } }),
    ],
  }],
});

Packer.toBuffer(doc).then((buf) => fs.writeFileSync(process.argv[2], buf));
