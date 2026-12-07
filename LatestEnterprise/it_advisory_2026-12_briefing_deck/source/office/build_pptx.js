const pptxgen = require("pptxgenjs");
const { applyTheme } = require("/root/.claude/skills/synced/6ed691ce-482e-4beb-9ebb-dae8d75ebddc_d78a0338-b636-441b-bb4e-541b50aeeafe/pptx/scripts/apply_theme.js");

const THEME = {
  name: "ITA P-256",
  headFontFace: "Calibri",
  bodyFontFace: "Calibri",
  colors: {
    dk1: "14213D", lt1: "FFFFFF", dk2: "3E4A5E", lt2: "F6F5F1",
    accent1: "B8460B", accent2: "0F6B5C", accent3: "E1EFEA", accent4: "F7E6DA",
    accent5: "BFC8D9", accent6: "6B7487", hlink: "0F6B5C", folHlink: "3E4A5E",
  },
};

(async () => {
  const pres = new pptxgen();
  pres.layout = "LAYOUT_WIDE"; // 13.333 x 7.5 in
  pres.title = "Chrome P-256 CA Distrust: One-Slide Summary";
  pres.author = "Security Architecture";
  pres.theme = { headFontFace: THEME.headFontFace, bodyFontFace: THEME.bodyFontFace };
  const C = pres.SchemeColor;

  const BODY = 13, HEAD = 17, LBL = 13;

  pres.defineSlideMaster({
    title: "SUMMARY",
    background: { color: C.background2 },
    objects: [
      { text: { text: "ACTION REQUIRED · IT ADVISORY ITA-2026-12-01",
        options: { x: 0.6, y: 0.32, w: 9, h: 0.3, fontSize: 13, bold: true, color: C.accent1, charSpacing: 2, margin: 0 } } },
      { placeholder: { options: { name: "title", type: "title", x: 0.6, y: 0.62, w: 12.1, h: 0.62,
        fontSize: 32, bold: true, color: C.text1, margin: 0, valign: "top", align: "left" }, text: "" } },
      { text: { text: "Full detail, script and register: IT Advisory ITA-2026-12-01",
        options: { x: 0.6, y: 6.98, w: 7, h: 0.3, fontSize: 11, color: C.accent6, margin: 0 } } },
      { text: { text: "Security Architecture · Draft, 7 Dec 2026",
        options: { x: 7.7, y: 6.98, w: 5.0, h: 0.3, fontSize: 11, color: C.accent6, margin: 0, align: "right" } } },
    ],
  });

  pres.addSection({ title: "Summary" });
  const s = pres.addSlide({ masterName: "SUMMARY", sectionTitle: "Summary" });
  s.addText("Chrome distrusts P-256 CA chains from 15 March 2027", { placeholder: "title" });

  const top = 1.42, bottom = 6.8, H = bottom - top;
  const cols = [{ x: 0.6, w: 4.45 }, { x: 5.25, w: 3.85 }, { x: 9.3, w: 3.43 }];
  const pad = 0.2;
  cols.forEach((c, i) => s.addShape(pres.shapes.ROUNDED_RECTANGLE, {
    x: c.x, y: top, w: c.w, h: H, fill: { color: C.background1 }, rectRadius: 0.08,
    line: { color: "E0DDD3", width: 0.75 }, objectName: `Column ${i + 1} card`,
  }));

  const head = (t, color) => ({ text: t, options: { bold: true, fontSize: HEAD, color: color || C.text1, breakLine: true, paraSpaceAfter: 4 } });
  const lbl = (t) => ({ text: t, options: { bold: true, fontSize: LBL, color: C.text1, breakLine: true } });
  const txt = (t, last) => ({ text: t, options: { fontSize: BODY, color: C.text2, breakLine: !last, paraSpaceAfter: 5 } });

  // Column 1: the problem
  const c1 = cols[0];
  s.addText([
    head("The problem", C.accent1),
    lbl("What changes"),
    txt("Chrome (Edge reported to follow) rejects public TLS certificates with a P-256 CA in the chain: full-page error, no click-through on HSTS sites."),
    lbl("Our systems in scope"),
    txt("External sites and APIs; extranet services (including over leased lines); SSL VPN web portals; internal sites on public certificates."),
    lbl("Likely affected CAs (provisional)"),
    txt("Google Trust Services, ZeroSSL / Sectigo, SSL.com, GlobalSign ECC R4, e-Szigno. AWS: only ACM certificates with an ECDSA P-256 key (Amazon Root CA 3); ACM RSA is fine. About 25% of public certificates."),
    { text: "Let’s Encrypt and DigiCert: reported not affected. ", options: { fontSize: BODY, bold: true, color: C.text1 } },
    { text: "Affected CAs will contact subscribers, but don’t wait: run the check.", options: { fontSize: BODY, color: C.text2 } },
  ], { x: c1.x + pad, y: top + 0.15, w: c1.w - 2 * pad, h: 3.95, valign: "top", margin: 0, isTextBox: true, objectName: "Problem text" });

  s.addShape(pres.shapes.ROUNDED_RECTANGLE, { x: c1.x + pad, y: top + 4.33, w: c1.w - 2 * pad, h: 0.95,
    fill: { color: C.accent3 }, rectRadius: 0.06, line: { type: "none" }, objectName: "Not affected box" });
  s.addText([
    { text: "Not affected: ", options: { bold: true, color: C.text1 } },
    { text: "internal PKI, client and code-signing certificates, S/MIME, SSH, non-browser clients, and P-256 server keys under a P-384 or RSA CA.", options: { color: C.text1 } },
  ], { x: c1.x + pad + 0.12, y: top + 4.36, w: c1.w - 2 * pad - 0.24, h: 0.89, fontSize: BODY, valign: "middle", margin: 0, isTextBox: true, objectName: "Not affected text" });

  // Column 2: confirm
  const c2 = cols[1];
  s.addText([head("What each team must confirm")], { x: c2.x + pad, y: top + 0.15, w: c2.w - 2 * pad, h: 0.4, margin: 0, valign: "top", isTextBox: true, objectName: "Confirm heading" });
  const items = [
    "Every public certificate it owns, including forgotten ones.",
    "The public CA and issuing intermediate for each.",
    "Whether the chain contains a P-256 CA.",
    "When each expires and renews.",
    "How it renews (auto or manual) and who can change the CA.",
    "The written plan from any platform or vendor (Cloudflare, AWS, Google, SaaS).",
  ];
  s.addText(items.map((t, i) => ({ text: t, options: { bullet: { type: "number" }, fontSize: BODY, color: C.text2, paraSpaceAfter: 5, breakLine: i < items.length - 1 } })),
    { x: c2.x + pad, y: top + 0.6, w: c2.w - 2 * pad, h: 3.1, valign: "top", margin: 0, isTextBox: true, objectName: "Confirm list" });
  s.addShape(pres.shapes.ROUNDED_RECTANGLE, { x: c2.x + pad, y: top + 3.85, w: c2.w - 2 * pad, h: 1.25,
    fill: { color: C.text1 }, rectRadius: 0.06, line: { type: "none" }, objectName: "Commands box" });
  s.addText([
    { text: "# Find: per registered domain", options: { color: C.accent5, breakLine: true } },
    { text: "crt.sh/?q=%25.example.com", options: { color: C.background1, breakLine: true } },
    { text: "# Check: per live host", options: { color: C.accent5, breakLine: true } },
    { text: "./check-p256-chain.sh host", options: { color: C.background1 } },
  ], { x: c2.x + pad + 0.12, y: top + 3.9, w: c2.w - 2 * pad - 0.24, h: 1.15, fontFace: "Courier New", fontSize: 12, valign: "middle", margin: 0, isTextBox: true, objectName: "Commands" });

  // Column 3: actions and dates
  const c3 = cols[2];
  s.addText([head("Actions and dates", C.accent2)], { x: c3.x + pad, y: top + 0.15, w: c3.w - 2 * pad, h: 0.4, margin: 0, valign: "top", isTextBox: true, objectName: "Actions heading" });
  const d = (date, hot) => ({ text: date, options: { bold: true, color: hot ? C.accent1 : C.text1, fontSize: BODY } });
  const a = (b, t) => [{ text: b, options: { bold: true, color: C.text1 } }, { text: t, options: { color: C.text2 } }];
  const rows = [
    [d("15 Dec 2026", true), { text: a("Stop ", "issuing or renewing from affected CAs, including auto-renewals."), options: {} }],
    [d("[date]"), { text: a("Return ", "the certificate register to CM/Security."), options: {} }],
    [d("31 Jan 2027"), { text: a("Fix: ", "reissue from a P-384 or RSA CA chain; re-run the check."), options: {} }],
    [d("15 Mar 2027", true), { text: a("Cut-off. ", "Same day: 100-day maximum lifetime; no client-auth certificates from public CAs."), options: {} }],
  ];
  s.addTable(rows, { x: c3.x + pad, y: top + 0.6, w: c3.w - 2 * pad, colW: [1.08, c3.w - 2 * pad - 1.08],
    fontSize: BODY, fontFace: "Calibri", valign: "top", margin: [0.03, 0.05, 0.1, 0], border: { type: "none" }, objectName: "Dates table" });
  s.addText([
    { text: "Each IT lead: ", options: { bold: true, color: C.text1 } },
    { text: "name an owner per team today; escalate vendor blockers early.", options: { color: C.text2 } },
  ], { x: c3.x + pad, y: top + 4.35, w: c3.w - 2 * pad, h: 0.75, fontSize: BODY, valign: "top", margin: 0, isTextBox: true, objectName: "IT lead ask" });

  s.addNotes("One-slide summary of IT Advisory ITA-2026-12-01 for people who won’t read the full briefing. Set the register return date before circulating. The affected-CA list is provisional: reports say 8 CA owners are affected but only 6 are named, so teams must run the chain check even if their CA is not listed. Affected CAs will contact their subscribers, but don’t wait for that.");

  const out = process.argv[2];
  await pres.writeFile({ fileName: out });
  await applyTheme(out, THEME);
})();
