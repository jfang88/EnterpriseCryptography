# Approved Algorithms and PQC Path Summary (DOC-05)

**Version:** 0.5 | **Date:** 6 December 2026 | **Status:** Draft for approval  
**Owner:** Security Architecture | **Approval:** Security Steering Committee / CISO  
**Classification:** Internal Restricted | **Review:** Annual or material change  
**Audience:** Enterprise architects, engineers, operations and compliance (regulated commercial financial services).

Companions: DOC-01 Policy v1.1, DOC-02 Standards v1.5, DOC-03 Secrets Management Guide v1.1 and DOC-04 Cryptography Management Guide v1.1. DOC-05 is normative for algorithm selection once approved, under DOC-02 §9.5; policy, key custody, lifecycle and other controls still apply. The [enterprise visual reference](EnterpriseCryptoInfographic.svg) is explanatory, not normative.

## 1. How to use this standard

Use the preferred choice for each applicable function in section 2. Alternatives are approved without exception; a fallback requires a documented interoperability or platform reason in the design or cryptographic inventory. Prohibited choices require a formal exception under DOC-01 §7. Existing RSA-2048 keys may run to normal renewal; no new RSA-2048 keys. **No ECDSA P-256 (`secp256r1`) root or intermediate CA keys:** Google Chrome and Microsoft Edge will distrust TLS certificate chains containing P-256 CA keys from **15 March 2027**; do not issue new P-256 keys where P-384 or Ed25519 is supported, and treat P-256 as a documented legacy fallback only. For critical RSA signatures use RSA-4096 (DOC-02); RSA-PSS is the signature scheme, RSA-OAEP is only for permitted key transport. Production modules must be FIPS 140-3 validated or approved equivalent per policy; a named algorithm alone does not establish validation. Outside-FIPS alternatives remain subject to that policy.

A protocol normally needs several independent cryptographic functions: authentication/signatures establish identity, key establishment derives session keys, and symmetric encryption protects bulk data. Do not treat those algorithms as interchangeable. AEAD provides confidentiality and integrity together; no separate MAC is needed for AEAD. Dash means not applicable or not separately specified, not blanket approval.

## 2. Approved algorithms by enterprise use case

### 2.1 Data protection and key custody

| Use case | Cryptographic function | Preferred | Approved alternative | Documented fallback | Do not use | PQC direction |
|---|---|---|---|---|---|---|
| Files, databases, object storage | Bulk authenticated encryption | AES-256-GCM | AES-256-CCM | AES-128-GCM | DES, 3DES, RC4, ECB, unauthenticated CBC | Retain |
| Disk / volume | Sector encryption | AES-256-XTS | — | AES-128-XTS (platform default only) | AES-CBC without integrity | Retain; XTS itself does not authenticate data |
| Envelope encryption | Symmetric DEK wrapping by KEK | AES-256-KW/KWP | AES-256-GCM inside KMS/HSM | — | RSA PKCS#1 v1.5 | Retain |
| Key import / BYOK | Asymmetric key transport | Use symmetric wrap when supported | — | RSA-OAEP 3072+ for import/transport only | RSA PKCS#1 v1.5 | Plan ML-KEM-768/1024 with approved KDF and authenticated wrapping; hybrid transport channel is interim protection, not a replacement for wrap security |
| Key custody | Protect key material | FIPS 140-3 validated HSM (Tier 1) | Validated cloud KMS (Tiers 2–3) | Provider-managed keys (Tier 4 only) | Software-held root/CA keys | Retain custody controls; plan PQC module capability |

### 2.2 Data in transit

Each protocol row is a complete profile across functions. Within each cell, P = preferred, A = approved alternative, F = documented fallback. Use one compatible choice per applicable function, respecting FIPS and platform constraints. TLS 1.2 is a protocol fallback only.

| Enterprise use case / protocol | Authentication / signing | Key establishment | Bulk encryption / integrity | PQC action |
|---|---|---|---|---|
| HTTPS, APIs, mTLS, service mesh — TLS 1.3 (P) | P: ECDSA P-384 (CA and leaf); A: RSA 3072+ with PSS (4096 critical) where P-384 unsupported; F: ECDSA P-256 leaf only (legacy interop; **no P-256 CA keys**) | P: X25519MLKEM768; A: SecP384r1MLKEM1024 (all-NIST / FIPS hybrid and longest-lived data), SecP256r1MLKEM768 (interim where P-384 hybrid unavailable); F: P-384, then X25519 (P-256 legacy fallback only) | P: TLS_AES_256_GCM_SHA384; A: TLS_AES_128_GCM_SHA256; F: TLS_CHACHA20_POLY1305_SHA256 (outside FIPS only) | Enable hybrid KEX now where supported (prioritise internet-facing workloads); replace any TLS chains with P-256 CA keys before **15 March 2027**; plan PQC signatures / Merkle Tree Certificates (MTC) |
| Legacy HTTPS / APIs — TLS 1.2 (F) | Same certificate policy (no P-256 CA keys); certificate and suite must be compatible | ECDHE only (prefer P-384; P-256 legacy fallback only) | P: ECDHE_ECDSA or ECDHE_RSA with AES_256_GCM_SHA384; A: corresponding AES_128_GCM_SHA256 suites; see exact allowlist below | Upgrade as platforms allow; no hybrid KEX in this profile |
| SSH administration / SFTP | P: Ed25519 with short-lived SSH certificates; A: ECDSA P-384; F: RSA-4096 legacy devices, max 90 days | P: mlkem768x25519-sha256; A: sntrup761x25519-sha512 (outside FIPS); F: ecdh-sha2-nistp384, then curve25519-sha256 (nistp256 legacy only) | P: aes256-gcm@openssh.com; A: aes128-gcm@openssh.com; F: chacha20-poly1305@openssh.com (outside FIPS) or aes256-ctr with ETM MAC (HMAC-SHA-256 or stronger) | Enable hybrid KEX now where supported (prioritise internet-facing bastions); plan user, host and SSH CA signature migration |
| Site-to-site / remote access IPsec VPN — IKEv2 | Use approved certificate profile above if certificate-based (no P-256 CA keys); PSK custody per DOC-01/02; no new authentication profile specified | P: ECDH P-384; F: ECDH P-256 (legacy interop only) | P: AES-256-GCM; A: AES-128-GCM; F: AES-256-CBC with HMAC-SHA-384 | Plan hybrid ECDH + ML-KEM via RFC 9370; RFC 8784 PPK may be interim, subject to programme review |

**TLS 1.2 exact allowlist (DOC-02 §9):** TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256. No TLS 1.2 ChaCha fallback: DOC-02's explicit allowlist is retained to eliminate the earlier conflict.

**Prohibited transport settings:** SSL, TLS 1.0/1.1, RSA key exchange, static DH, TLS DHE suites, TLS CBC/non-AEAD/3DES/RC4/NULL/EXPORT, **ECDSA P-256 root/intermediate CA keys in TLS chains**; SSH diffie-hellman-group1/14-sha1, DH below 3072 bits, CBC, arcfour, HMAC-MD5/SHA-1, DSA, RSA below 3072 bits, static long-lived identity keys; IKEv1, DH below 3072 bits, 3DES, CBC with HMAC-SHA-1/MD5.

**FIPS boundary:** use validated implementations and approved modes. Classical TLS fallback inside FIPS is **P-384** (P-256 legacy fallback only); SSH fallback is **ecdh-sha2-nistp384** (`ecdh-sha2-nistp256` legacy fallback only). Use `SecP384r1MLKEM1024` (or `SecP256r1MLKEM768` as an interim where P-384 hybrid is unavailable) when an all-NIST hybrid TLS group is required by module validation. X25519 and sntrup761 alone are not NIST-approved key agreement; do not infer hybrid or Ed25519 module validation from algorithm names. Where a validated hybrid SSH mode is unavailable, retain an approved classical mode. Record negotiated groups where logging is supported; prefer hybrid over classical on capable peers.

### 2.3 Identity, signatures and trust

These functions sign or verify; they do not encrypt bulk data. Transport encryption is selected separately from §2.2.

| Use case | Preferred signature / identity | Approved alternative | Documented fallback | Do not use | PQC direction (planning only unless noted) |
|---|---|---|---|---|---|
| Internal PKI, server/client certificates | ECDSA P-384 | RSA-PSS 3072+ (4096 for CAs/critical) where P-384 unsupported | ECDSA P-256 **leaf only** (legacy interop; migrate to P-384) | SHA-1 certificates, **ECDSA P-256 root/intermediate CA keys**, new RSA <3072, DSA | Parallel ML-DSA pilot: 65 leaf, 87 CA; public PKI: track Merkle Tree Certificates (early 2027) and CA/B Forum |
| JWT / application signing | ES384 (ECDSA P-384) | Ed25519 | ES256 (ECDSA P-256, legacy interop only); RSA-PSS 3072+ (PS384/PS256) | RSA PKCS#1 v1.5 for new designs, alg=none, HS256 with weak shared secrets | ML-DSA-65; short token lifetimes |
| Code signing | ECDSA P-384 | RSA-PSS 4096 (critical use; 3072+ minimum) | ECDSA P-256 leaf/tooling only (no P-256 signing CAs) | SHA-1, MD5, RSA PKCS#1 v1.5, **ECDSA P-256 signing CA keys** | Dual classical + ML-DSA-65/87 when supported |
| Firmware / secure boot | ECDSA P-384 | RSA-PSS 4096 for critical use; 3072+ otherwise | — | SHA-1, MD5, ECDSA P-256, RSA <3072 | Evaluate LMS/XMSS or SLH-DSA for new devices trusted beyond 2035; existing devices plan only |

**Public TLS certificate deadlines and P-256 CA distrust:**
- **15 March 2027 — Chrome & Edge P-256 CA distrust:** Following December 2026 U.S. government advisories (NSA/CISA/ONCD) on accelerated cryptographic risks, **Google Chrome and Microsoft Edge (including WebView2) will stop trusting TLS certificate chains that include any Root or Intermediate CA key using ECDSA P-256 (`secp256r1`) starting 15 March 2027**, displaying full-page warnings. Teams must audit all external TLS certificate chains now (including intermediates such as Google Trust Services `WE1` or ZeroSSL ECC intermediates) and replace any affected certificates with chains using **ECDSA P-384** or **RSA 3072+/4096** (CNSA 1.0 aligned) CAs before 15 March 2027. Migrate leaf server keys off P-256 at renewal.
- **Validity reduction & automation:** Public TLS certificates must be automatically renewed (ACME or certificate-management platform); maximum validity 200 days from 15 March 2026, 100 days from 15 March 2027, 47 days from 15 March 2029.
- **Public `clientAuth` EKU removal:** mTLS client certificates must come from a private CA; public `clientAuth` EKU removal deadline is 15 March 2027, with earlier vendor cutoffs possible (DigiCert 1 March 2027 per existing baseline).

**Additional enterprise dependencies — inventory and planning, not new algorithm approvals:** SAML signing/encryption, WebAuthn/passkeys, DNSSEC, DKIM, S/MIME signing/encryption, OpenPGP and non-IPsec VPNs where deployed. Record authentication/signing, key transport and bulk encryption separately where applicable (flagging P-256 dependencies for priority review). For S/MIME/CMS encryption, current classical RSA-OAEP/ECDH and future ML-KEM-768 are planning references, not a new approved profile. Track vendor and protocol interoperability before approving new profiles.

### 2.4 Shared primitives

| Function | Preferred | Approved alternative | Documented fallback | Do not use | PQC action |
|---|---|---|---|---|---|
| Hashing | SHA-384 | SHA-256 minimum, SHA-512 | SHA-3 where protocol requires | MD5, SHA-1 | Retain |
| MAC | HMAC-SHA-384 | HMAC-SHA-256 | KMAC256 | HMAC-MD5/SHA-1 | Retain |
| KDF | HKDF-SHA-384 | HKDF-SHA-256 | SP 800-108 counter-mode | Ad hoc hash derivation | Retain |
| Password storage outside FIPS | Argon2id (19 MiB, t=2, p=1 minimum) | PBKDF2-HMAC-SHA-256 (600,000 iterations minimum) | scrypt (N=2^17, r=8, p=1 minimum) | Unsalted/fast hashes, reversible encryption | Retain |
| Password storage inside FIPS | PBKDF2-HMAC-SHA-256 (600,000 minimum) | PBKDF2-HMAC-SHA-512 (210,000 minimum) | — | Argon2id, scrypt, unsalted/fast hashes, reversible encryption | Retain |
| Key generation | HSM/KMS; non-exportable where required | FIPS 140-3 validated software module | — | Application-generated Tier 1/2 keys | Retain custody; plan PQC types |
| Random generation | OS CSPRNG via standard library | getrandom() or /dev/urandom | — | random, Math.random, rand(), java.util.Random, time-seeded generators | Retain |

## 3. PQC implementation and planning

**Now (immediate actions):**
1. **Audit and remediate ECDSA P-256 CA chains before 15 March 2027:** Inspect all public-facing TLS certificate chains (root and intermediate CAs) and internal PKI hierarchies. Replace any public certificates chaining to a P-256 CA key before 15 March 2027 (Chrome/Edge distrust deadline) and stop issuing new P-256 CA keys or P-256 leaf keys where P-384 is supported.
2. **Enable hybrid TLS 1.3 and SSH key establishment on current capable software** (e.g. OpenSSL 3.5+, Go 1.24+, OpenSSH 9.9+), **prioritising internet-facing and external boundary workloads first** (CDNs, public load balancers, external API gateways, external SSH bastions, cloud KMS endpoints). No certificate/key identity replacement or platform upgrade is required solely for hybrid KEX. Classical fallback (preferring P-384 over P-256) is compliant with documented reason. Test large handshakes, middleboxes, performance and interoperability.

Harvest-now-decrypt-later exposure and December 2026 elliptic-curve risk advisories are the reasons to prioritise hybrid key establishment and move off P-256 now; remaining classical signatures still need future migration against forgery. Approved symmetric/hash/password parameters retain adequate margin against known quantum attacks.

**Design now:** evaluate firmware signing for new devices whose trust must survive beyond 2035, especially immutable boot ROM, and track Chrome/Edge **Merkle Tree Certificates (MTC)** targeting early 2027 for public HTTPS. Other PQC changes are scheduled by the separate programme, not independently mandated on teams. Record RSA/ECDSA/EdDSA/ECDH usage (explicitly distinguishing P-256 vs P-384), dependencies and crypto-agility (algorithm IDs, variable key/signature sizes); ask vendors for roadmaps.

| PQC family | Enterprise target / constraint |
|---|---|
| ML-KEM (FIPS 203) | 768 default hybrid (`X25519MLKEM768`); 1024 (`SecP384r1MLKEM1024`) for all-NIST FIPS hybrid and confidentiality beyond roughly 15 years |
| ML-DSA (FIPS 204) | 65 default; 87 for root CAs and long-lived signing roots |
| SLH-DSA (FIPS 205) | Conservative stateless hash-based option for roots/firmware |
| LMS/XMSS (SP 800-208) | Firmware/boot only, HSM-enforced state management |
| FN-DSA / HQC | Monitor; do not adopt until standardised and enterprise-approved |

Category 3 is the enterprise-selected commercial default, not a universal NIST mandate. CNSA 2.0 national-security requirements are not mandatory for this enterprise, though CNSA 1.0 classical parameters (ECDSA P-384, RSA 3072+/4096) are now used as the interim CA baseline ahead of PQC certificates.

**Programme anchors:** **15 March 2027** hard browser deadline for P-256 CA distrust, 100-day public cert validity, and public `clientAuth` EKU removal; early 2027 Merkle Tree Certificate pilots; **2029** enterprise priority-system PQC target per DOC-02; external 2030 deprecation and 2035 disallowance anchors remain subject to primary-source verification (see §5).

## 4. Traceability and references

| Area | Basis |
|---|---|
| AES/modes | FIPS 197; SP 800-38C/D/E/F |
| TLS and key establishment | SP 800-52 Rev. 2; SP 800-56B/C; SP 800-227; FIPS 203; IETF ECDHE-MLKEM specification (RFC 10024) |
| Signatures & CA trust | FIPS 186-5, 204, 205; SP 800-208; Chrome & Edge March 2027 P-256 CA distrust policy |
| Hash/MAC/KDF | FIPS 180-4, 202, 198-1; SP 800-185, 56C, 108 |
| Passwords/randomness | SP 800-132, 63B, 90A/B/C; OWASP password storage guidance |
| IPsec/modules/retirement | SP 800-77 Rev. 1; FIPS 140-3; SP 800-131A; IR 8547; Dec 2026 NSA/CISA/ONCD PQC advisory |

Primary references: [NIST PQC](https://csrc.nist.gov/projects/post-quantum-cryptography), [NIST publications](https://csrc.nist.gov/publications), [IETF hybrid TLS](https://datatracker.ietf.org/doc/draft-ietf-tls-ecdhe-mlkem/), [OpenSSH PQC](https://www.openssh.org/pq.html), [CISA quantum guidance](https://www.cisa.gov/quantum), [Google Chrome P-256 CA distrust (Dec 2026)](https://blog.google/security/keeping-https-connections-safe-in-chrome/), [CA/B Forum SC-081](https://cabforum.org/2025/04/11/ballot-sc081v3-introduce-schedule-of-reducing-validity-and-data-reuse-periods/), [Chrome clientAuth](https://developers.google.com/public-key-infrastructure/updates/may2025-clientauth), [DigiCert clientAuth](https://knowledge.digicert.com/alerts/sunsetting-client-authentication-eku-from-digicert-public-tls-certificates), [OWASP password storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html).

## 5. Approval issues and change history

- Verify IR 8547 final status, precise retirement dates and federal 2030/2031 dates against primary texts before approval; federal dates are omitted from normative guidance. Verify current RFC/vendor/certificate dates, Mozilla/Apple follow-on P-256 timelines, and module-specific validation claims.
- DOC-02 lacks control IDs; define centrally if required. DOC-01–04 duplicate reference sections and need version updates at next formal approval.
- Confirm critical RSA-4096 interpretation, SSH FIPS constraints, and FIPS 140-3 module availability for `SecP384r1MLKEM1024`.

| Version | Date | Change |
|---|---|---|
| 0.1–0.2 | 16 Nov 2026 | Initial algorithm baseline, ranked choices and PQC path |
| 0.3 | 23 Nov 2026 | Programme framing, TLS fallback, FIPS notes, certificate operations |
| 0.4 | 1 Dec 2026 | Consolidated current and future profiles; separate authentication, key establishment and bulk encryption; remove conflicting TLS 1.2 fallback; clarify critical RSA, FIPS and planning scope |
| 0.5 | 6 Dec 2026 | Prohibited ECDSA P-256 root/intermediate CA keys ahead of Chrome/Edge 15 March 2027 distrust; demoted P-256 to legacy fallback across TLS/SSH/IPsec/PKI/JWT/code signing; elevated P-384 as primary classical ECC curve and FIPS fallback; prioritised internet-facing hybrid KEX; added Dec 2026 NSA/CISA/ONCD advisory and early-2027 MTC references |
