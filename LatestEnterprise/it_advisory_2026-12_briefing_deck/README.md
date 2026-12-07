# IT leads briefing deck: Chrome P-256 CA distrust

11-slide briefing for IT leads summarising [IT Advisory ITA-2026-12-01](../it_advisory_2026-12_chrome_p256_ca_distrust.md): the issue, scope, key dates, what each team must confirm, how to check and fix, and the actions asked of IT leads.

| File | Use |
|---|---|
| `one_slide_summary_chrome_p256.pptx` | One-slide summary as an editable **PowerPoint** file. |
| `one_page_brief_chrome_p256.docx` | One-page brief as an editable **Word** file (A4). |
| `one_slide_summary_chrome_p256.pdf` | **One dense slide**: problem, what each team confirms, actions and dates. For people who won't read the full deck. |
| `one_page_brief_chrome_p256.pdf` | **One-page A4 text brief** with the same content, for email or print. |
| `it_leads_briefing_chrome_p256.pdf` | Present or circulate (one slide per page, 1920×1080). |
| `it_leads_briefing_chrome_p256.html` | Same slides as a standalone web page. |
| `source/` | Editable source. One-slide: `source/one_slide/`; one-page brief: `source/one_page_brief_chrome_p256.html`. Word/PowerPoint generators: `source/office/` (Node, `docx` and `pptxgenjs`). Full deck: `deck.json` (slide order), `deck.css` (styles), `slides/*.html` (one slide each, speaker notes in `<aside>`). |

**Before presenting:** set the register return date — it is a `[date]` placeholder on the *Key dates*, *What we need each team to confirm* and *Five actions* slides, the one-slide summary and the one-page brief. The affected-CA list (slide 5) is provisional; confirm it against Chrome's announcement.

Status: draft for approval, 7 December 2026.
