#!/usr/bin/env bash
# check-p256-chain.sh  v1.1  (IT Advisory ITA-2026-12-01)
#
# Checks public TLS certificate chains for CA certificates with a P-256 key
# (Chrome distrust from 15 March 2027) and reports certificate expiry.
# Read-only: it opens a TLS connection, reads the certificates, and changes nothing.
#
# Usage:   ./check-p256-chain.sh host[:port] [host[:port] ...]
#          xargs ./check-p256-chain.sh < hostnames.txt > p256-results.csv
#
# What it checks:
#   1. Every CA certificate the server sends (intermediates, cross-signs, a root if sent).
#   2. The root CA, which servers usually do NOT send. The script finds it in this
#      computer's trust store, or downloads it from the address in the certificate
#      (Authority Information Access), and checks the root's own key.
#   3. As a fallback, the root's name against the known P-256 roots in P256_ROOTS.
#
# Needs: bash 3.2+, openssl (OpenSSL 1.1.1+/3.x or LibreSSL), awk, sed, grep, mktemp.
# Optional: curl, to download a root the trust store does not have.
#
# Settings (environment variables):
#   P256_ROOTS    names of known P-256 roots, separated by |
#   TRUST_BUNDLE  a PEM file of trusted roots, used instead of the system store
#   NO_DOWNLOAD=1 never download issuer certificates
#   TIMEOUT       seconds to wait for each download (default 10)
#
# Output: CSV, one line per host:
#   host,leaf_expiry,leaf_key,issuing_ca,root_ca,root_key,p256_ca_in_chain,detail
#   p256_ca_in_chain is YES (fix needed), no, or CHECK (root could not be verified).

P256_ROOTS="${P256_ROOTS:-Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017}"
TIMEOUT="${TIMEOUT:-10}"

command -v openssl >/dev/null 2>&1 || { echo "error: openssl not found" >&2; exit 2; }
HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1
[ "${NO_DOWNLOAD:-0}" = "1" ] && HAVE_CURL=0

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# ---- helpers ---------------------------------------------------------------
keytype() {   # prints P-256, P-384, RSA-2048, ... for a PEM certificate
  local t c
  t="$(openssl x509 -in "$1" -noout -text 2>/dev/null)"
  c="$(echo "$t" | grep -m1 -oE 'ASN1 OID: [A-Za-z0-9-]+' | sed 's/ASN1 OID: //')"
  case "$c" in
    prime256v1) echo "P-256" ;;
    secp384r1)  echo "P-384" ;;
    secp521r1)  echo "P-521" ;;
    "")         echo "RSA-$(echo "$t" | grep -m1 -oE '[0-9]+ bit' | cut -d' ' -f1)" ;;
    *)          echo "$c" ;;
  esac
}
subj()   { openssl x509 -in "$1" -noout -subject -nameopt RFC2253 2>/dev/null | sed 's/^subject= *//'; }
iss()    { openssl x509 -in "$1" -noout -issuer  -nameopt RFC2253 2>/dev/null | sed 's/^issuer= *//'; }
cn()     { echo "$1" | sed -n 's/.*CN=\([^,]*\).*/\1/p'; }
csv()    { echo "$1" | sed 's/,/;/g'; }
keyid()  { # $1 file, $2 "Subject Key Identifier" or "Authority Key Identifier"
  openssl x509 -in "$1" -noout -text 2>/dev/null \
    | awk -v h="$2" 'f{gsub(/keyid:|[ \t]/,""); print toupper($0); exit} index($0,h){f=1}'
}
to_pem() {    # convert a downloaded issuer certificate (PEM, DER or PKCS#7) to PEM
  if grep -q 'BEGIN CERTIFICATE' "$1" 2>/dev/null; then cp "$1" "$2"
  elif openssl x509 -inform DER -in "$1" -out "$2" 2>/dev/null; then :
  else openssl pkcs7 -inform DER -in "$1" -print_certs 2>/dev/null \
         | awk '/BEGIN CERT/{f=1} f{print} /END CERT/{exit}' > "$2"
  fi
  [ -s "$2" ]
}

# ---- load the trust store once ---------------------------------------------
STORE="$WORK/store"; mkdir -p "$STORE"; INDEX="$WORK/index"; : > "$INDEX"
if [ -z "${TRUST_BUNDLE:-}" ]; then
  ossldir="$(openssl version -d 2>/dev/null | sed 's/^[^"]*"\(.*\)"/\1/')"
  for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt \
           /etc/ssl/cert.pem /etc/ssl/ca-bundle.pem "$ossldir/cert.pem"; do
    [ -s "$f" ] && { TRUST_BUNDLE="$f"; break; }
  done
fi
if [ -n "${TRUST_BUNDLE:-}" ] && [ -s "$TRUST_BUNDLE" ]; then
  awk -v d="$STORE" '/BEGIN CERTIFICATE/{n++; f=sprintf("%s/%04d.pem", d, n)} f{print > f} /END CERTIFICATE/{close(f); f=""}' "$TRUST_BUNDLE"
  for f in "$STORE"/*.pem; do
    [ -s "$f" ] && printf '%s\t%s\t%s\n' "$(subj "$f")" "$(keyid "$f" "Subject Key Identifier")" "$f" >> "$INDEX"
  done
else
  echo "warning: no trust store found; roots are checked by download or by name only (set TRUST_BUNDLE)" >&2
fi

find_root() { # $1 = top certificate of the sent chain; prints a PEM file of its issuer, or nothing
  local top="$1" want aki line file url
  want="$(iss "$top")"; aki="$(keyid "$top" "Authority Key Identifier")"
  if [ -n "$aki" ]; then
    line="$(awk -F'\t' -v k="$aki" '$2==k{print $3; exit}' "$INDEX")"
    [ -n "$line" ] && { echo "$line"; return; }
  fi
  line="$(awk -F'\t' -v s="$want" '$1==s{print $3; exit}' "$INDEX")"
  [ -n "$line" ] && { echo "$line"; return; }
  if [ "$HAVE_CURL" = "1" ]; then
    url="$(openssl x509 -in "$top" -noout -text 2>/dev/null | grep -m1 -oE 'CA Issuers - URI:[^ ]+' | sed 's/CA Issuers - URI://')"
    if [ -n "$url" ]; then
      file="$WORK/dl-$RANDOM"
      if curl -fsSL --max-time "$TIMEOUT" -o "$file.raw" "$url" 2>/dev/null && to_pem "$file.raw" "$file.pem"; then
        echo "$file.pem"; return
      fi
    fi
  fi
}

# ---- check each host -------------------------------------------------------
echo "host,leaf_expiry,leaf_key,issuing_ca,root_ca,root_key,p256_ca_in_chain,detail"
for target in "$@"; do
  host="${target%%:*}"; port="${target##*:}"; [ "$port" = "$target" ] && port=443
  tmp="$WORK/h"; rm -rf "$tmp"; mkdir -p "$tmp"
  openssl s_client -connect "$host:$port" -servername "$host" -showcerts </dev/null 2>/dev/null \
    | awk -v d="$tmp" '/-----BEGIN CERTIFICATE-----/{n++; f=sprintf("%s/%02d.pem", d, n)} f{print > f} /-----END CERTIFICATE-----/{close(f); f=""}'
  certs=(); for f in "$tmp"/*.pem; do [ -s "$f" ] && certs+=("$f"); done
  if [ "${#certs[@]}" -eq 0 ]; then
    echo "$host:$port,ERROR,,,,,,could not connect or no certificate returned"; continue
  fi
  leaf="${certs[0]}"; top="${certs[${#certs[@]}-1]}"
  expiry="$(openssl x509 -in "$leaf" -noout -enddate | cut -d= -f2)"
  leafkey="$(keytype "$leaf")"
  issuer="$(iss "$leaf")"
  flag="no"; detail=""

  # 1. CA certificates the server sent
  i=1
  while [ "$i" -lt "${#certs[@]}" ]; do
    ca="${certs[$i]}"
    if [ "$(keytype "$ca")" = "P-256" ]; then
      flag="YES"; detail+="P-256 CA sent: $(cn "$(subj "$ca")") | "
    fi
    i=$((i + 1))
  done

  # 2. The root (unless the server already sent a self-signed root)
  rootname=""; rootkey=""
  if [ "$(subj "$top")" = "$(iss "$top")" ] && [ "${#certs[@]}" -gt 1 ]; then
    rootname="$(subj "$top")"; rootkey="$(keytype "$top")"
  else
    rootname="$(iss "$top")"
    rootfile="$(find_root "$top")"
    if [ -n "$rootfile" ]; then
      rootkey="$(keytype "$rootfile")"
      if [ "$rootkey" = "P-256" ]; then flag="YES"; detail+="P-256 root: $(cn "$rootname") | "; fi
    else
      rootkey="not found"
    fi
  fi

  # 3. Fallback: known P-256 root names
  if echo "$rootname" | grep -qE "CN=($P256_ROOTS)(,|$)" && [ "$flag" != "YES" ]; then
    flag="YES"; detail+="known P-256 root: $(cn "$rootname") | "
  fi
  if [ "$rootkey" = "not found" ] && [ "$flag" = "no" ]; then
    flag="CHECK"; detail+="root not in trust store and not downloadable; check manually | "
  fi

  echo "$host:$port,$expiry,$leafkey,$(csv "$issuer"),$(csv "$rootname"),$rootkey,$flag,$(csv "${detail% | }")"
done
