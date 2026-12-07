# IT Advisory: Chrome Distrust of P-256 Certificate Authorities

**Advisory ID:** ITA-2026-12-01  
**Date:** 5 December 2026 (updated 7 December 2026: CT log search guidance in Step 1; SSL VPN portals in scope; CA notification and unnamed CAs in section 4)  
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

Run the script in section 8 against each public hostname. It reports the certificate expiry date, the issuing CA, and whether any CA in the chain has a P-256 key. It only reads the certificate; it changes nothing.

For a single hostname:

```bash
./check-p256-chain.sh www.example.com
```

For many hostnames from a file, one per line:

```bash
xargs ./check-p256-chain.sh < hostnames.txt > p256-results.csv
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

Save as `check-p256-chain.sh`, then run `chmod +x check-p256-chain.sh`. Needs only `bash` and `openssl` (Linux or macOS). Output is CSV: hostname, leaf expiry, leaf key type, issuing CA, whether a P-256 CA is in the chain, and which one.

```bash
#!/usr/bin/env bash
# Check public TLS certificate chains for P-256 CA keys (Chrome distrust, 15 March 2027)
# and report certificate expiry. Usage: ./check-p256-chain.sh host[:port] [host[:port] ...]
# Needs: bash, openssl. Read-only: it only opens a TLS connection and reads the certificates.

# Roots with P-256 keys that servers do not usually send in the chain.
P256_ROOTS="${P256_ROOTS:-Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017}"

echo "host,leaf_expiry,leaf_key,issuing_ca,p256_ca_in_chain,detail"
for target in "$@"; do
  host="${target%%:*}"; port="${target##*:}"; [ "$port" = "$target" ] && port=443
  tmp="$(mktemp -d)"
  openssl s_client -connect "$host:$port" -servername "$host" -showcerts </dev/null 2>/dev/null \
    | awk -v d="$tmp" '/-----BEGIN CERTIFICATE-----/{n++; f=sprintf("%s/%02d.pem", d, n)} f{print > f} /-----END CERTIFICATE-----/{f=""}'
  certs=("$tmp"/*.pem)
  if [ ! -s "${certs[0]}" ]; then echo "$host:$port,ERROR,,,,could not connect or no certificate returned"; rm -rf "$tmp"; continue; fi

  leaf="${certs[0]}"
  expiry="$(openssl x509 -in "$leaf" -noout -enddate | cut -d= -f2)"
  leaftext="$(openssl x509 -in "$leaf" -noout -text)"
  leafkey="$(echo "$leaftext" | grep -m1 -oE 'ASN1 OID: [a-z0-9]+' | sed 's/ASN1 OID: //')"
  [ -z "$leafkey" ] && leafkey="RSA $(echo "$leaftext" | grep -m1 -oE '[0-9]+ bit')"
  issuer="$(openssl x509 -in "$leaf" -noout -issuer -nameopt RFC2253 | sed 's/^issuer=//; s/,/;/g')"

  flag="no"; detail=""
  for ca in "${certs[@]:1}"; do
    if openssl x509 -in "$ca" -noout -text | grep -q 'ASN1 OID: prime256v1'; then
      flag="YES"; detail+="P-256 CA: $(openssl x509 -in "$ca" -noout -subject -nameopt RFC2253 | sed 's/^subject=//; s/,/;/g') | "
    fi
  done
  top="${certs[-1]}"
  topissuer="$(openssl x509 -in "$top" -noout -issuer -nameopt RFC2253)"
  if echo "$topissuer" | grep -qE "CN=($P256_ROOTS)(,|$)"; then
    flag="YES"; detail+="chains to P-256 root: $(echo "$topissuer" | grep -oE "CN=($P256_ROOTS)")"
  fi
  echo "$host:$port,$expiry,$leafkey,$issuer,$flag,${detail% | }"
  rm -rf "$tmp"
done
```

Example output:

```
host,leaf_expiry,leaf_key,issuing_ca,p256_ca_in_chain,detail
shop.example.com:443,Feb 20 10:11:12 2027 GMT,prime256v1,CN=WE1;O=Google Trust Services;C=US,YES,P-256 CA: CN=WE1;O=Google Trust Services;C=US
api.example.com:443,Mar 2 08:00:00 2027 GMT,prime256v1,CN=E7;O=Let's Encrypt;C=US,no,
```

Limits:

- It checks the chain the server **sends**. Most servers do not send the root, so the script also flags chains that end at one of the three known P-256 roots. If Chrome publishes more, add them to `P256_ROOTS`.
- It reports what one server returns. Behind a load balancer or CDN with several certificates, check each hostname and region.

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
