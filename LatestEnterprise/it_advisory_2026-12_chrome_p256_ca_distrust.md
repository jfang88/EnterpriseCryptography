# IT Advisory: Chrome Distrust of P-256 Certificate Authorities

**Advisory ID:** ITA-2026-12-01  
**Date:** 5 December 2026 (updated 7 December 2026: CT log search guidance in Step 1; SSL VPN portals in scope; CA notification and unnamed CAs in section 4; check scripts now separate files, also check the root CA's key, PowerShell version added; script v2.1 lists every certificate with a plain status, one row per name and CA, checks unreachable hosts from the CT logs, and writes the results file as it goes with `-o`; v2.2 reads the issuing CA's key from the certificate's signature, so affected CAs such as WE1 are caught even when a CA certificate cannot be downloaded; updated 9 December 2026: the PowerShell script, v2.3, now does everything the bash script does, including the CT log search)  
**Owner:** Security Architecture  
**Audience:** IT operations, infrastructure, cloud, web and API teams  
**Status:** For action  
**Deadline:** 15 March 2027 (start reissuing from 15 December 2026)

---

## 1. Summary

Google Chrome will stop trusting **public TLS certificates whose chain includes a certificate authority (CA) with a P-256 key**, from **15 March 2027**. Microsoft Edge is reported to follow. After that date, users of an affected site get a full-page certificate error in Chrome, the same as for an untrusted certificate. It is not a passing warning: on sites that use HSTS, users cannot click through.

**Systems in scope:**

1. **Externally facing systems:** public websites, customer portals, login pages, and APIs called from browsers.
2. **Extranet systems** we provide to external users or partner systems, **including those reached over leased lines or private links**. The network path makes no difference; what matters is that the certificate comes from a public CA and the user opens it in Chrome or Edge.
3. **Internal sites that use a public CA certificate** instead of one from our internal PKI. Staff using Chrome are affected in the same way.

Easy to miss: **remote-access and SSL VPN web portals** (for example the browser login page of a Palo Alto GlobalProtect, Fortinet, Cisco AnyConnect / Secure Client, Ivanti or Citrix gateway) usually carry a public CA certificate and are opened in Chrome or Edge, so they are in scope. Other appliance web interfaces reached in a browser over a public certificate are in scope too.

**Priority:** sites used through a browser first. Extranet and partner connections that are system-to-system only (no browser) are not affected by Chrome's rule, but confirm with the partner: their software may use a trust store that later follows Chrome.

This is a decision by the Chrome Root Program, announced on 3 December 2026. It is not a CA/Browser Forum rule and it is not caused by a published break of P-256.

**What teams need to do:** find every public TLS certificate we use, check which CA issued it and whether that CA's chain uses P-256, check when it expires, and reissue affected certificates from a P-384 or RSA chain before 15 March 2027.

---

## 2. What is NOT affected

> **Most certificates and systems are not affected. Do not replace certificates unless the checks in section 5 show a P-256 CA in the chain.**
>
> | Not affected | Why |
> |---|---|
> | **Internal (private) CA certificates** | Chrome's rule covers only chains that end at a root in Chrome's public root store. Our internal PKI is not in it. |
> | **Website certificates that have a P-256 key themselves** | Only the CA keys in the chain matter. A P-256 server key under a P-384 or RSA CA keeps working. |
> | **Client certificates, code signing, S/MIME (email), document signing** | The rule covers TLS server certificates only. |
> | **SSH keys and SSH connections** | Not certificates in a public CA chain. |
> | **TLS key exchange settings** (for example `X25519MLKEM768`) | Key exchange is separate from the certificate chain. No change. |
> | **VPN tunnels (IPsec, and VPN client apps)** | The tunnel and the client app use their own trust settings, not Chrome's. **But the VPN gateway's web portal, if opened in a browser, is in scope** (section 1). |
> | **Encryption at rest, KMS and HSM keys** | Unrelated to TLS certificate chains. |
> | **Firefox and Safari** | No distrust date announced. Mozilla is evaluating. |
> | **Non-browser clients** (applications, Java, .NET, `curl`, partner B2B integrations) | They use their own or the operating system's trust store, not Chrome's. |
>
> Not affected **today** does not mean never: other browsers or trust stores may follow. Section 7 explains why.

---

## 3. What IS affected

A certificate is affected when **all** of these are true:

1. It is a **public TLS server certificate** (website, API, portal, login page, SSL VPN or remote-access web portal) issued by a public CA. This includes extranet and leased-line services and internal sites if they use a public CA certificate.
2. It is **opened in Chrome or Edge**, by staff, customers, or partner users.
3. **Any CA certificate in its chain** (intermediate, cross-certificate, or root) has a **P-256 key**.

### Key dates

| Date | What happens | What it means for us |
|---|---|---|
| **15 December 2026** | A 90-day certificate issued from a P-256 CA from this date onward will still be valid on 15 March 2027 | From now on, **do not issue new certificates from an affected CA**. They will fail before they expire. |
| **15 March 2027** | Chrome stops trusting chains with a P-256 CA key (reported as Chrome 164 onward) | Affected certificates show errors in Chrome and Edge. |
| **15 March 2027** | Public certificate maximum lifetime drops from 200 to 100 days, and public CAs stop issuing client-authentication certificates (Chrome deadline) | Same date, separate changes. Plan renewals together. |

---

## 4. Which CAs are affected (provisional)

Chrome has told the affected CAs but has **not published a list**. The table below comes from industry analysis of public certificate data and may change. Check your actual chain with section 5 rather than relying on this list.

| CA / product | Affected chain (reported) | Where we might be using it |
|---|---|---|
| **Google Trust Services** | ECDSA intermediates (WE1, possibly WE2). About 65% of affected certificates | Cloudflare-managed edge certificates; Google Cloud managed certificates; Firebase hosting |
| **Sectigo / ZeroSSL** | ZeroSSL ECC DV CA 2 and a Sectigo ECC intermediate. About 28% | Sectigo-issued ECC certificates; tools and hosting providers that use ZeroSSL |
| **SSL.com** | An intermediate operated for Cloudflare. About 5% | Cloudflare-managed edge certificates |
| **Amazon (AWS)** | Amazon Root CA 3 (P-256 root) | AWS Certificate Manager certificates with an ECDSA P-256 key (`EC_prime256v1`). ACM RSA certificates are not affected. |
| **GlobalSign** | GlobalSign ECC Root CA – R4 (P-256 root) | GlobalSign ECC certificates on that root |
| **e-Szigno** (Microsec) | e-Szigno Root CA 2017 | Unlikely, unless a Hungarian or EU supplier uses it |

Reported scale: 8 of 43 CA owners in Chrome's program, 3 roots, about 330 subordinate CA certificates, and roughly a quarter of all public TLS certificates trusted by Chrome.

**Only 6 of the 8 affected CA owners are named above.** The other two have not been identified publicly, so run the chain check in section 5 even if your CA is not in this table.

**Affected CAs will contact their subscribers** (the account holders who ordered the certificates). Make sure the contact email on each CA account reaches a monitored mailbox, but do not wait for that notice before checking.

**Reported as not affected:** Let's Encrypt (its ECDSA intermediates use P-384), and DigiCert (based on limited evidence; confirm with the chain check).

---

## 5. What teams need to check

> **ACTION FOR EVERY TEAM THAT OWNS A PUBLIC WEBSITE, API, OR DOMAIN**
>
> We do not have a complete central list of which public CAs we use or when our certificates expire. Each team must confirm both for the systems it owns, and record the result in the register in section 6.

### Step 1. List our public certificates

Find every public TLS certificate your team owns on externally facing systems, extranet services (including those reached over leased lines or private links), and internal sites that use a public CA certificate. Places to look:

- Certificate management platform or CMDB, where it exists.
- **Certificate Transparency (CT) logs** list every public certificate issued for our domains, including ones we have forgotten. Search by **registered domain, not hostname**: one wildcard search returns certificates for every host under that domain. For each domain (replace `example.com`):
  - `https://crt.sh/?q=%25.example.com&exclude=expired` finds all subdomains (`%25` is the `%` wildcard).
  - `https://crt.sh/?q=example.com&exclude=expired` finds the bare domain itself, which the wildcard search may not return.

  Search **every domain we own**, not just the main one: country domains (`.co.uk`, `.com.au`), brand and product domains, acquired companies' domains, and domains used only for extranet or partner services. Things to know about the results:
  - **Wildcard certificates hide hostnames.** A `*.example.com` certificate appears once; find which servers, load balancers and CDNs have it installed.
  - **The issuer column shows the CA.** Scan it for the CAs in section 4 to find likely-affected certificates first.
  - **CT shows what was issued, not what is deployed or the chain a server sends.** Still run the Step 2 check against each live host.
  - **Large domains can time out on crt.sh.** Search one level down (for example `%25.api.example.com`) or use the CT search in your CA's or CDN's console.
  - **Internal hostnames on public certificates show up here too,** which helps find in-scope internal sites. Those names are already public.
- Cloud consoles: AWS Certificate Manager, Azure Key Vault and App Service, Google Cloud Certificate Manager.
- CDN, WAF and edge providers: Cloudflare (SSL/TLS > Edge Certificates), Akamai, Azure Front Door, AWS CloudFront.
- Load balancers, API gateways and web servers that hold their own certificates.
- SaaS platforms that host our custom domains (for example marketing sites, status pages, support portals).

### Step 2. Check the issuing CA and the chain

Run the check script (section 8) against each public hostname. It reports the certificate expiry date, the issuing CA, the root CA, and whether any CA in the chain, **including the root**, has a P-256 key. It only reads the certificate; it changes nothing. Two versions do the same check:

- **Linux or macOS:** [`check-p256-chain.sh`](check-p256-chain.sh)
- **Windows:** [`Check-P256Chain.ps1`](Check-P256Chain.ps1)

For a single hostname:

```bash
./check-p256-chain.sh www.example.com
```

```powershell
.\Check-P256Chain.ps1 www.example.com
```

For every unexpired certificate under a domain (looks the hostnames up in the Certificate Transparency logs, then checks each one):

```bash
./check-p256-chain.sh --domain example.com -o p256-results.csv
```

```powershell
.\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv
```

For several domains, put them in a text file, one per line (blank lines and `#` comments are ignored), and pass the file:

```bash
./check-p256-chain.sh --domains-file domains.txt -o p256-results.csv
```

```powershell
.\Check-P256Chain.ps1 -DomainsFile domains.txt -OutFile p256-results.csv
```

crt.sh is often slow or busy for large domains. The script retries each lookup three times, waiting up to 5 minutes each time. If a lookup still fails, the CSV gets a **NOT CHECKED row saying which certificates are missing**: the results for that domain are incomplete, so re-run later. Alternatively, open `https://crt.sh/?q=%25.example.com&output=json&exclude=expired` in a browser, save the page, and check from the saved file:

```bash
./check-p256-chain.sh --ct-json saved.json -o p256-results.csv
```

```powershell
.\Check-P256Chain.ps1 -CtJson saved.json -OutFile p256-results.csv
```

`-o` (PowerShell: `-OutFile`) writes the results file sorted with `FIX NEEDED` first and **updates it after every row**, so you can open it while a large domain is still running, and a stopped run keeps what it has done. A domain with a few hundred hostnames can take 30 minutes or more, mostly waiting for hosts that do not answer. Without `-o`, rows go to the screen as they are checked; `> p256-results.csv` also works, but the rows are not sorted.

The results list **every** certificate found, OK and not OK. Nothing is merged away: a hostname with certificates from two CAs gets **one row per CA**, and so does a wildcard issued by two providers. Open the CSV in Excel and filter on the `status` column. The `checked_from` column says how each row was checked:

- **live server:** the script connected to the host and read the chain it sends.
- **CT log copy (server not reachable):** the host could not be reached from where the script ran (for example an internal, firewalled or retired host, or one on AWS or Google Cloud that only answers on a private network). The script checked the newest certificate for that name in the Certificate Transparency logs instead. The verdict is for the certificate as issued; confirm where it is deployed.
- **CT log copy (another CA for this name):** the host answered, but the CT logs also hold a certificate for the same name from a different CA. The script checks the newest one from that CA too, because it may be deployed on another server, region or CDN. Find where it is used, or confirm it is not.
- **CT log copy (wildcard):** wildcard certificates (`*.example.com`) have no single server to connect to, so the newest wildcard certificate from each CA is checked from the CT logs. A `FIX NEEDED` wildcard means the CA that issued it is affected: find the servers, load balancers and CDNs that use it and fix them all.

The `ct_log_cas` column lists every CA with an unexpired certificate for that name, so you can see when a hostname has certificates from more than one provider.

**Why crt.sh in a browser shows more names than the CSV:** the crt.sh web page includes **expired** certificates unless you add `&exclude=expired`; the script checks only unexpired ones. crt.sh also lists each certificate several times (precertificate and final certificate) and shows names from other domains when a certificate covers several. If a current hostname is missing from the CSV, check for a `NOT CHECKED` row saying the crt.sh lookup failed, and make sure you have script v2.1 or later.

For many hostnames from a file, one per line:

```bash
xargs ./check-p256-chain.sh < hostnames.txt > p256-results.csv
```

```powershell
Get-Content hostnames.txt | .\Check-P256Chain.ps1 -OutFile p256-results.csv
```

Run it from a machine that reaches the site directly. For extranet and leased-line services, run it from a host on that network path. A TLS-inspecting proxy shows the proxy's own certificate instead of the site's.

### Step 3. Check expiry and renewal

For each certificate, record:

- **Expiry date.** The script reports it.
- **Renewal method:** automatic (ACME, Cloudflare, ACM) or manual.
- **Who renews it** and whether the CA or key type can be changed.

An automatically renewed certificate from an affected CA will **keep being reissued from the same affected CA** unless someone changes the CA or key setting.

### Step 4. Fix affected certificates

| Situation | Action |
|---|---|
| Chain has a P-256 CA, you choose the CA | Reissue from an unaffected chain: a P-384 ECDSA chain, or RSA. Prefer a P-384 or RSA **CA chain**; the server key can stay P-256 or move to P-384 (enterprise standard DOC-05 prefers P-384). |
| AWS Certificate Manager, ECDSA P-256 key | Request a replacement certificate with key algorithm `EC_secp384r1` or RSA, then confirm the new chain with the script. |
| Cloudflare-managed edge certificate | Check which CA Cloudflare uses for the hostname. With Advanced Certificate Manager, select an unaffected CA. Otherwise confirm with Cloudflare how they will handle the change. |
| Google Cloud managed certificate, Firebase, other managed platforms | Confirm the provider's plan in writing. Most managed platforms are expected to switch CAs for you; verify the new chain once they do. |
| SaaS platform hosting our domain | Ask the vendor for their plan and date. |
| Chain is clean (`no` in the script) | No action. Record it in the register. |

**Target dates:** affected certificates moved to an unaffected chain by **31 January 2027**, leaving time for fixes before 15 March 2027. No new certificates from an affected CA after **15 December 2026**.

---

## 6. Register (to be completed by teams)

Copy this table into the team's tracker, or return it to CM/Security.

| Hostname | Owner team | Exposure (external / extranet / internal) | Browser users? (Y/N) | Public CA (issuer) | Issuing intermediate | P-256 CA in chain? | Expiry date | Renewal (auto / manual) | Action | Target date | Done |
|---|---|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | | | |
| | | | | | | | | | | | |
| | | | | | | | | | | | |

---

## 7. Background

- **Why Chrome is doing this:** Chrome cites the growing urgency of moving to post-quantum cryptography and, until then, to stronger classical algorithms. The announcement reportedly states that no break of P-256 is known.
- **Context:** on 2 December 2026 the US NSA advised national-security system owners to speed up post-quantum migration, citing undisclosed findings from AI companies. A joint NSA/CISA/White House statement said these "do not present an immediate and widespread threat". The advisory did not name P-256 as broken; some cryptographers infer that 256-bit curves may be weaker than thought. **No attack has been published.**
- **What this means for us:** treat this advisory as a certificate replacement task with a fixed date, not an emergency. The enterprise algorithm baseline (DOC-05) is under review in light of these events; any change will be communicated separately.

---

## 8. Check script

Both scripts are in the repository next to this advisory. Download the one for your platform; do not retype it.

| | Linux / macOS | Windows |
|---|---|---|
| **File** | [`check-p256-chain.sh`](check-p256-chain.sh) | [`Check-P256Chain.ps1`](Check-P256Chain.ps1) |
| **Needs** | `bash` 3.2 or later (the macOS default is fine), `openssl` (OpenSSL 1.1.1+, 3.x, or the LibreSSL that ships with macOS), and the standard `awk`, `sed`, `grep`, `mktemp` | Windows PowerShell 5.1 (built into Windows 10/11 and Server 2016+, with .NET Framework 4.7.2 or later) or PowerShell 7.2+. Nothing else: no modules, no `openssl`, `curl` or `awk`, no administrator rights. |
| **Optional** | `curl` (built into macOS), for `--domain`, the CT log copies of unreachable and wildcard hosts, and to download a root CA that the local trust store does not have | PowerShell 7, if you can install it: it reads exactly the chain the server sends, as the bash script does (see Limits) |
| **Setup** | `chmod +x check-p256-chain.sh` | Windows blocks scripts by default. Run it for this one session only: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Check-P256Chain.ps1 -Domain example.com -OutFile p256-results.csv`. If it was downloaded from a browser, `Unblock-File .\Check-P256Chain.ps1` first. It cannot run where an application control policy puts PowerShell in Constrained Language Mode; it says so if that happens. |
| **Network** | Outbound TCP to each host's TLS port (usually 443), plus HTTPS to crt.sh and HTTP to CA download addresses if `curl` is used. No TLS-inspecting proxy in the path. | Same. Downloads use the Windows proxy settings; the TLS checks connect directly. Windows itself may download missing CA certificates and roots. |

Both produce the same columns, one row per hostname or wildcard name and issuing CA, sorted `FIX NEEDED` first, then `CHECK BY HAND`, `NOT CHECKED` and `OK` (bash: with `-o`). With `-o` / `-OutFile` the two scripts write the same CSV format. A summary count is shown on screen at the end. Without `-OutFile`, the PowerShell script outputs the rows as objects at the end, for `Format-Table` or `Export-Csv`.

| Column | Meaning |
|---|---|
| `status` | **FIX NEEDED**: a CA in the chain has a P-256 key; reissue. **CHECK BY HAND**: the root CA could not be found, so check it against section 4. **NOT CHECKED**: could not connect and no CT log copy could be downloaded, or the crt.sh lookup failed. **OK**: no P-256 CA in the chain; no action |
| `name` | Hostname (with `:port` if not 443), or `*.` wildcard name |
| `checked_from` | `live server`, `CT log copy (server not reachable)`, `CT log copy (another CA for this name)` or `CT log copy (wildcard)` (see Step 2) |
| `expires` | Expiry date of the certificate checked (YYYY-MM-DD) |
| `server_key` | Server certificate key type (P-256 here is fine on its own) |
| `issuing_ca` | The CA that issued the server certificate, as "name (organisation)", e.g. `WE1 (Google Trust Services)` |
| `root_ca`, `root_key` | The root the chain ends at, and its key type. `(from signature)`: read from the root's signature on the CA certificate below it. `not checked`: only the server certificate was available |
| `p256_ca_found` | The CA certificate(s) with a P-256 key: the reason for `FIX NEEDED` |
| `ct_log_cas` | Every CA with an unexpired certificate for this name in the CT logs (`--domain` / `-Domain` only) |
| `notes` | What to do next |

Example output:

```
status,name,checked_from,expires,server_key,issuing_ca,root_ca,root_key,p256_ca_found,ct_log_cas,notes
"FIX NEEDED","shop.example.com","live server","2027-02-20","P-256","WE1 (Google Trust Services)","GTS Root R4 (Google Trust Services LLC)","P-384","WE1 (Google Trust Services)","WE1 (Google Trust Services)","Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA)."
"FIX NEEDED","app.example.com","CT log copy (server not reachable)","2027-01-30","P-256","Amazon ECDSA 256 M02 (Amazon)","Amazon Root CA 3 (Amazon)","P-256","Amazon ECDSA 256 M02 (Amazon); Amazon Root CA 3 (Amazon) (root)","Amazon ECDSA 256 M02 (Amazon)","Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA). Server not reachable from here (internal, firewalled or retired?). Checked its newest CT log certificate (crt.sh id 123456789): confirm where it is deployed."
"OK","api.example.com","live server","2027-03-02","P-256","E7 (Let's Encrypt)","ISRG Root X2 (Internet Security Research Group)","P-384","","E7 (Let's Encrypt); R13 (Let's Encrypt)",""
```

How the issuing CA is checked: as well as the key of each CA certificate in the chain, the script reads the **issuing CA's key from the server certificate's own signature** (an ECDSA signature made by a P-256 key has 32-byte values, P-384 has 48-byte values). This needs no other certificate, so a certificate from Google Trust Services WE1, for example, is reported as `FIX NEEDED` even when WE1's own certificate cannot be downloaded. The `p256_ca_found` column then says `(issuing CA; P-256 signature)`. If crt.sh refuses to supply a certificate (it limits how often it may be called), a certificate from an issuing CA known to be P-256 (`P256_CAS`, default `WE1`) is still flagged, by name.

How the root is checked: servers usually do not send the root CA, so the scripts look it up in the computer's trust store, or download it from the address in the certificate, and check the root's own key. If neither works, the root's key is read from its signature on the top CA certificate (`root_key` shows `(from signature)`). This catches any P-256 root, including roots of the two affected CA owners not yet named. As a fallback, a chain ending at one of the three known P-256 roots is flagged by name; if Chrome publishes more, add them to `P256_ROOTS` (both scripts read it) or `-P256Roots` (PowerShell).

Limits:

- The bash script and PowerShell 7 check the chain the server **sends** plus the root. Windows PowerShell 5.1 cannot see what the server sent, so it checks the chain **Windows builds** from it, which can differ slightly when CAs are cross-signed. On Windows, a root that is not yet in the certificate store is requested from Windows, as a browser would. Chrome builds its own path; with cross-signed chains it may not match any of these.
- It reports what one server returns. Behind a load balancer or CDN with several certificates, check each hostname and region.
- The bash script (v2.2) was tested on Linux against test chains with P-256, P-384 and RSA roots and intermediates, an unreachable host, a silent host, and `--domain` / `--domains-file` with wildcard certificates, unreachable hosts checked from the CT log copy, a host with certificates from two CAs, servers that send only their own certificate, no trust store and no downloads, a run stopped part-way, failed crt.sh lookups and a 400-certificate domain (against a stand-in for crt.sh), and run against the real crt.sh data for a large public domain (57 hostnames, 14 wildcard names), where every Google Trust Services WE1 certificate was reported `FIX NEEDED`; its trust-store reading was checked against a real system store, which holds exactly the three P-256 roots listed in section 4. It has since been used on macOS. The PowerShell script (v2.3) follows the bash script rule for rule and passes a PowerShell syntax check, but has not yet been run on Windows. Check the first results of each against a browser's certificate viewer.
- `--domain` relies on crt.sh. A failed lookup is reported as a NOT CHECKED row, never as "no certificates"; if you see one, re-run later or use `--ct-json`.

---

## 9. Open items

| # | Item | Status |
|---|---|---|
| 1 | The list of affected CAs is from secondary analysis. Confirm against the Chrome Root Program announcement on the CCADB public list, and against any list Chrome publishes. | Open |
| 2 | Whether Firefox, Safari, Microsoft or Java trust stores will follow. | Watch |
| 3 | Whether the NSA findings lead to changes to the enterprise algorithm baseline (DOC-05), for example for P-256 keys, Ed25519, or X25519. | Under review |

---

## 10. Sources

- Chrome Root Program announcement, CCADB public list: <https://groups.google.com/a/ccadb.org/g/public/c/E4M_IG6VT_o>
- The Hacker News, Chrome to distrust P-256 CA keys: <https://thehackernews.com/2026/12/google-chrome-to-distrust-p-256-ca-keys.html>
- Cloud Security Alliance, Chrome's P-256 CA distrust: <https://labs.cloudsecurityalliance.org/research/csa-research-note-chrome-p256-ca-distrust-pki-dependency-202/>
- ctlogs.dev, which CAs are affected: <https://ctlogs.dev/blog/post-quantum-tls-certificates>
- Unmitigated Risk, why your CA is about to have a busy December: <https://unmitigatedrisk.com/2026/12/why-your-ca-is-about-to-have-a-busy-december/>
- CA/Browser Forum Ballot SC-081v3 (certificate lifetimes): <https://cabforum.org/2025/04/11/ballot-sc081v3-introduce-schedule-of-reducing-validity-and-data-reuse-periods/>
- Cloud Security Alliance, the NSA immediate-PQC advisory: <https://labs.cloudsecurityalliance.org/research/csa-research-note-nsa-immediate-pqc-directive-private-disclo/>
- Enterprise algorithm baseline: [DOC-05, Approved Algorithms and PQC Path Summary](pqc_05_approved_algorithms_and_pqc_path_summary.md)
