# Approved Algorithms and PQC Path Summary (DOC-05)

**Version:** 0.4 | **Date:** 1 December 2026 | **Status:** Draft for approval  
**Owner:** Security Architecture | **Approval:** Security Steering Committee / CISO  
**Classification:** Internal Restricted | **Review:** Annual or material change  
**Audience:** Enterprise architects, engineers, operations and compliance (regulated commercial financial services).

Companions: DOC-01 Policy v1.1, DOC-02 Standards v1.5, DOC-03 Secrets Management Guide v1.1 and DOC-04 Cryptography Management Guide v1.1. DOC-05 is normative for algorithm selection once approved, under DOC-02 §9.5; policy, key custody, lifecycle and other controls still apply. The [enterprise visual reference](EnterpriseCryptoInfographic.svg) is explanatory, not normative.

## 1. How to use this standard

Use the preferred choice for each applicable function in section 2. Alternatives are approved without exception; a fallback requires a documented interoperability or platform reason in the design or cryptographic inventory. Prohibited choices require a formal exception under DOC-01 §7. Existing RSA-2048 keys may run to normal renewal; no new RSA-2048 keys. For critical RSA signatures use RSA-4096 (DOC-02); RSA-PSS is the signature scheme, RSA-OAEP is only for permitted key transport. Production modules must be FIPS 140-3 validated or approved equivalent per policy; a named algorithm alone does not establish validation. Outside-FIPS alternatives remain subject to that policy.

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
| HTTPS, APIs, mTLS, service mesh — TLS 1.3 (P) | P: ECDSA P-384; A: P-256; F: RSA 3072+ with PSS where ECC unsupported | P: X25519MLKEM768; A: SecP256r1MLKEM768, SecP384r1MLKEM1024 for longest-lived data; F: X25519, then P-256, then P-384 | P: TLS_AES_256_GCM_SHA384; A: TLS_AES_128_GCM_SHA256; F: TLS_CHACHA20_POLY1305_SHA256 (outside FIPS only) | Enable hybrid KEX now where supported; certificates remain classical, plan PQC signatures |
| Legacy HTTPS / APIs — TLS 1.2 (F) | Same certificate policy; certificate and suite must be compatible | ECDHE only | P: ECDHE_ECDSA or ECDHE_RSA with AES_256_GCM_SHA384; A: corresponding AES_128_GCM_SHA256 suites; see exact allowlist below | Upgrade as platforms allow; no hybrid KEX in this profile |
| SSH administration / SFTP | P: Ed25519 with short-lived SSH certificates; A: ECDSA P-384; F: RSA-4096 legacy devices, max 90 days | P: mlkem768x25519-sha256; A: sntrup761x25519-sha512 (outside FIPS); F: curve25519-sha256, then ecdh-sha2-nistp384 | P: aes256-gcm@openssh.com; A: aes128-gcm@openssh.com; F: chacha20-poly1305@openssh.com (outside FIPS) or aes256-ctr with ETM MAC (HMAC-SHA-256 or stronger) | Enable hybrid KEX now where supported; plan user, host and SSH CA signature migration |
| Site-to-site / remote access IPsec VPN — IKEv2 | Use approved certificate profile above if certificate-based; PSK custody per DOC-01/02; no new authentication profile specified | P: ECDH P-384; A: P-256 | P: AES-256-GCM; A: AES-128-GCM; F: AES-256-CBC with HMAC-SHA-384 | Plan hybrid ECDH + ML-KEM via RFC 9370; RFC 8784 PPK may be interim, subject to programme review |

**TLS 1.2 exact allowlist (DOC-02 §9):** TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256. No TLS 1.2 ChaCha fallback: DOC-02's explicit allowlist is retained to eliminate the earlier conflict.

**Prohibited transport settings:** SSL, TLS 1.0/1.1, RSA key exchange, static DH, TLS DHE suites, TLS CBC/non-AEAD/3DES/RC4/NULL/EXPORT; SSH diffie-hellman-group1/14-sha1, DH below 3072 bits, CBC, arcfour, HMAC-MD5/SHA-1, DSA, RSA below 3072 bits, static long-lived identity keys; IKEv1, DH below 3072 bits, 3DES, CBC with HMAC-SHA-1/MD5.

**FIPS boundary:** use validated implementations and approved modes. Classical TLS fallback inside FIPS is P-256 then P-384; SSH fallback is ecdh-sha2-nistp256 then ecdh-sha2-nistp384. Use the all-NIST hybrid TLS group when required by module validation. X25519 and sntrup761 alone are not NIST-approved key agreement; do not infer hybrid or Ed25519 module validation from algorithm names. Where a validated hybrid SSH mode is unavailable, retain an approved classical mode. Record negotiated groups where logging is supported; prefer hybrid over classical on capable peers.

### 2.3 Identity, signatures and trust

These functions sign or verify; they do not encrypt bulk data. Transport encryption is selected separately from §2.2.

| Use case | Preferred signature / identity | Approved alternative | Documented fallback | Do not use | PQC direction (planning only unless noted) |
|---|---|---|---|---|---|
| Internal PKI, server/client certificates | ECDSA P-384 | ECDSA P-256 | RSA-PSS 3072+ (4096 critical) where ECC unsupported | SHA-1 certificates, new RSA <3072, DSA | Parallel ML-DSA pilot: 65 leaf, 87 CA; public PKI waits for ecosystem |
| JWT / application signing | ES384 (ECDSA P-384) | ES256 or Ed25519 | RSA-PSS 3072+ (PS256/PS384) | RSA PKCS#1 v1.5 for new designs, alg=none, HS256 with weak shared secrets | ML-DSA-65; short token lifetimes |
| Code signing | ECDSA P-384 | ECDSA P-256 | RSA-PSS 4096 (critical use) | SHA-1, MD5, RSA PKCS#1 v1.5 | Dual classical + ML-DSA-65/87 when supported |
| Firmware / secure boot | ECDSA P-384 | RSA-PSS 4096 for critical use; 3072+ otherwise | — | SHA-1, MD5, RSA <3072 | Evaluate LMS/XMSS or SLH-DSA for new devices trusted beyond 2035; existing devices plan only |

Public TLS certificates must be automatically renewed (ACME or certificate-management platform); maximum validity 200 days from 15 March 2026, 100 days from 15 March 2027, 47 days from 15 March 2029. mTLS client certificates must come from private CA; public clientAuth EKU removal deadline 15 March 2027, with earlier vendor cutoffs possible (DigiCert 1 March 2027 per existing baseline).

**Additional enterprise dependencies — inventory and planning, not new algorithm approvals:** SAML signing/encryption, WebAuthn/passkeys, DNSSEC, DKIM, S/MIME signing/encryption, OpenPGP and non-IPsec VPNs where deployed. Record authentication/signing, key transport and bulk encryption separately where applicable. For S/MIME/CMS encryption, current classical RSA-OAEP/ECDH and future ML-KEM-768 are planning references, not a new approved profile. Track vendor and protocol interoperability before approving new profiles.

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

**Now:** enable hybrid TLS 1.3 and SSH key establishment on current capable software (e.g. OpenSSL 3.5+, Go 1.24+, OpenSSH 9.9+). No certificate/key identity replacement or platform upgrade is required solely for this purpose. Classical fallback is compliant with documented reason. Test large handshakes, middleboxes, performance and interoperability. Harvest-now-decrypt-later exposure is the reason to prioritise key establishment; classical signatures still need future migration against forgery. Approved symmetric/hash/password parameters retain adequate margin against known quantum attacks.

**Design now:** evaluate firmware signing for new devices whose trust must survive beyond 2035, especially immutable boot ROM. Other PQC changes are scheduled by the separate programme, not independently mandated on teams. Record RSA/ECDSA/EdDSA/ECDH usage, dependencies and crypto-agility (algorithm IDs, variable key/signature sizes); ask vendors for roadmaps.

| PQC family | Enterprise target / constraint |
|---|---|
| ML-KEM (FIPS 203) | 768 default hybrid; 1024 for confidentiality beyond roughly 15 years |
| ML-DSA (FIPS 204) | 65 default; 87 for root CAs and long-lived signing roots |
| SLH-DSA (FIPS 205) | Conservative stateless hash-based option for roots/firmware |
| LMS/XMSS (SP 800-208) | Firmware/boot only, HSM-enforced state management |
| FN-DSA / HQC | Monitor; do not adopt until standardised and enterprise-approved |

Category 3 is the enterprise-selected commercial default, not a universal NIST mandate. CNSA 2.0 national-security requirements are not mandatory for this enterprise.

**Programme anchors:** 2029 priority-system target per DOC-02; external 2030 deprecation and 2035 disallowance anchors remain subject to primary-source verification (see §5). These are programme planning dates, not independent team deadlines.

## 4. Traceability and references

| Area | Basis |
|---|---|
| AES/modes | FIPS 197; SP 800-38C/D/E/F |
| TLS and key establishment | SP 800-52 Rev. 2; SP 800-56B/C; SP 800-227; FIPS 203; IETF ECDHE-MLKEM specification |
| Signatures | FIPS 186-5, 204, 205; SP 800-208 |
| Hash/MAC/KDF | FIPS 180-4, 202, 198-1; SP 800-185, 56C, 108 |
| Passwords/randomness | SP 800-132, 63B, 90A/B/C; OWASP password storage guidance |
| IPsec/modules/retirement | SP 800-77 Rev. 1; FIPS 140-3; SP 800-131A; IR 8547 |

Primary references: [NIST PQC](https://csrc.nist.gov/projects/post-quantum-cryptography), [NIST publications](https://csrc.nist.gov/publications), [IETF hybrid TLS](https://datatracker.ietf.org/doc/draft-ietf-tls-ecdhe-mlkem/), [OpenSSH PQC](https://www.openssh.org/pq.html), [CISA quantum guidance](https://www.cisa.gov/quantum), [CA/B Forum SC-081](https://cabforum.org/2025/04/11/ballot-sc081v3-introduce-schedule-of-reducing-validity-and-data-reuse-periods/), [Chrome clientAuth](https://developers.google.com/public-key-infrastructure/updates/may2025-clientauth), [DigiCert clientAuth](https://knowledge.digicert.com/alerts/sunsetting-client-authentication-eku-from-digicert-public-tls-certificates), [OWASP password storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html).

## 5. Approval issues and change history

- Verify IR 8547 final status, precise retirement dates and federal 2030/2031 dates against primary texts before approval; federal dates are omitted from normative guidance. Verify current RFC/vendor/certificate dates and module-specific validation claims.
- DOC-02 lacks control IDs; define centrally if required. DOC-01–04 duplicate reference sections and need version updates at next formal approval.
- DOC-02 general-use signature preference (P-256/Ed25519) differs from DOC-05 P-384 preference; DOC-05 prevails for algorithm selection under §9.5. Align companion wording at approval. Confirm critical RSA-4096 interpretation and SSH FIPS constraints.
- Companion document registers still reference DOC-05 v0.3; update when v0.4 is approved.

| Version | Date | Change |
|---|---|---|
| 0.1–0.2 | 16 Nov 2026 | Initial algorithm baseline, ranked choices and PQC path |
| 0.3 | 23 Nov 2026 | Programme framing, TLS fallback, FIPS notes, certificate operations |
| 0.4 | 1 Dec 2026 | Consolidated current and future profiles; separate authentication, key establishment and bulk encryption; remove conflicting TLS 1.2 fallback; clarify critical RSA, FIPS and planning scope |
