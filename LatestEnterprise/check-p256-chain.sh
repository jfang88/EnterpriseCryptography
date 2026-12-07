#!/usr/bin/env bash
# check-p256-chain.sh  v1.4  (IT Advisory ITA-2026-12-01)
#
# Checks public TLS certificate chains for CA certificates with a P-256 key
# (Chrome distrust from 15 March 2027) and reports certificate expiry.
# Read-only: it opens a TLS connection, reads the certificates, and changes nothing.
#
# Usage:
#   ./check-p256-chain.sh host[:port] [host[:port] ...]
#   ./check-p256-chain.sh --domain example.com [--domain example.org] > p256-results.csv
#   ./check-p256-chain.sh --domains-file domains.txt > p256-results.csv   (one domain per line)
#   ./check-p256-chain.sh --ct-json saved.json > p256-results.csv  (crt.sh JSON saved from a browser)
#   xargs ./check-p256-chain.sh < hostnames.txt > p256-results.csv
#
#   --domain D  looks up every unexpired public certificate issued for D and its subdomains
#               in the Certificate Transparency logs (crt.sh), then checks each hostname
#               found. Wildcard names (*.D) have no host to connect to, so the script checks
#               the copy of each wildcard certificate held in the CT logs instead, with its
#               issuing CA. Those rows say WILDCARD in the detail column: find the real
#               hostnames that use the wildcard and check them too.
#
# What it checks:
#   1. Every CA certificate the server sends (intermediates, cross-signs, a root if sent).
#   2. The root CA, which servers usually do NOT send. The script finds it in this
#      computer's trust store, or downloads it from the address in the certificate
#      (Authority Information Access), and checks the root's own key.
#   3. As a fallback, the root's name against the known P-256 roots in P256_ROOTS.
#
# Needs: bash 3.2+, openssl (OpenSSL 1.1.1+/3.x or LibreSSL), awk, sed, grep, mktemp.
#        All are built into macOS (Intel and Apple Silicon) and mainstream Linux.
# Optional: curl, for --domain and to download a root the trust store does not have.
#
# Settings (environment variables):
#   P256_ROOTS    names of known P-256 roots, separated by |
#   TRUST_BUNDLE  a PEM file of trusted roots, used instead of the system store
#   NO_DOWNLOAD=1 never download issuer certificates
#   TIMEOUT       seconds to wait for each connection or download (default 10)
#   QUIET=1       no progress messages
#   CT_TIMEOUT    seconds to wait for each crt.sh lookup (default 300; large domains are slow)
#
# Output: CSV on standard output, one line per host; progress messages go to the screen
# (standard error), so redirecting with > captures only the CSV.
#   host,leaf_expiry,leaf_key,issuing_ca,root_ca,root_key,p256_ca_in_chain,detail
#   p256_ca_in_chain: YES (fix needed), no, CHECK (root could not be verified),
#                     or ERROR (could not connect).

P256_ROOTS="${P256_ROOTS:-Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017}"
TIMEOUT="${TIMEOUT:-10}"

usage() { sed -n '8,20p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
say()   { [ "${QUIET:-0}" = "1" ] || echo "$*" >&2; }

command -v openssl >/dev/null 2>&1 || { echo "error: openssl not found" >&2; exit 2; }
HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
TARGETS="$WORK/targets"; : > "$TARGETS"; WILDCARDS="$WORK/wildcards"; : > "$WILDCARDS"

# ---- arguments ---------------------------------------------------------------
ct_parse() { # $1 = crt.sh JSON file; prints "issuer<TAB>name<TAB>crt.sh id", one name per line
  # Each certificate is one JSON object; splitting on "{" puts each on its own line.
  # Spaces around ":" are allowed, so a reformatted or browser-saved file parses the same.
  tr '{' '\n' < "$1" | awk '
    function str(key,   v) { # value of "key": "..." on this line, or "" if absent
      if (!match($0, "\"" key "\"[ \t]*:[ \t]*\"[^\"]*\"")) return ""
      v = substr($0, RSTART, RLENGTH); sub("^\"" key "\"[ \t]*:[ \t]*\"", "", v); sub(/"$/, "", v); return v
    }
    { iss = str("issuer_name"); nv = str("name_value")
      if (match($0, /"id"[ \t]*:[ \t]*[0-9]+/)) { id = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", id) } }
    nv != "" {
      # issuer as CN=...;O=...;C=..., the same order as the issuing_ca column of checked rows
      k = split(iss, p, /, /); r = ""
      for (j = k; j >= 1; j--) r = r (r == "" ? "" : ";") p[j]
      n = split(nv, a, /\\n/)
      for (i = 1; i <= n; i++) print r "\t" tolower(a[i]) "\t" id
    }'
}
ct_fetch() { # $1 = query, $2 = output file. crt.sh is often slow or busy for large domains:
             # retry, and succeed only when the reply is a complete JSON array.
  local try url="https://crt.sh/?q=$1&output=json&exclude=expired&deduplicate=Y"
  for try in 1 2 3; do
    if curl -fsSL --max-time "${CT_TIMEOUT:-300}" -o "$2" "$url" 2>/dev/null \
       && [ "$(head -c 1 "$2")" = "[" ] && [ "$(tail -c 2 "$2" | tr -d '\n' | tail -c 1)" = "]" ]; then
      return 0
    fi
    [ "$try" -lt 3 ] && { say "    crt.sh did not answer completely (try $try of 3); waiting $((try * ${CT_RETRY_WAIT:-15}))s..."; sleep $((try * ${CT_RETRY_WAIT:-15})); }
  done
  return 1
}
CT_FAILED="$WORK/ct-failed"; : > "$CT_FAILED"
add_ct_names() { # $1 = file of "issuer<TAB>name<TAB>id" lines, $2 = domain to keep (empty = keep all), $3 = label
  local raw="$1" d="$2" n w
  if [ -n "$d" ]; then  # keep names that are d or end in .d
    awk -F'\t' -v d="$d" 'length($2) && ($2 == d || substr($2, length($2) - length(d)) == "." d)' "$raw" | sort -u > "$raw.pairs"
  else
    awk -F'\t' 'length($2)' "$raw" | sort -u > "$raw.pairs"
  fi
  # hostnames to check
  cut -f2 "$raw.pairs" | grep -v '^\*' | grep -E '^[a-z0-9._-]+$' | sort -u >> "$TARGETS"
  # wildcard names: one line per (name, issuing CA), with that CA's newest certificate id
  awk -F'\t' '$2 ~ /^\*\./ { k = $2 "\t" $1; if (!(k in id) || $3 + 0 > id[k] + 0) { if (!(k in id)) order[++m] = k; id[k] = $3 } }
              END { for (i = 1; i <= m; i++) print order[i] "\t" id[order[i]] }' "$raw.pairs" >> "$WILDCARDS"
  n="$(cut -f2 "$raw.pairs" | grep -v '^\*' | grep -E '^[a-z0-9._-]+$' | sort -u | grep -c .)"
  w="$(cut -f2 "$raw.pairs" | grep '^\*\.' | sort -u | grep -c .)"
  say "  $3: $(grep -c . "$raw.pairs") certificate entries, $n hostnames to check, $w wildcard names"
}
add_domain() {
  local d raw ok=1
  d="$(echo "$1" | tr 'A-Z' 'a-z' | sed 's/^\*\.//; s/^\.//; s/\.$//')"
  [ "$HAVE_CURL" = "1" ] || { echo "error: --domain needs curl" >&2; exit 2; }
  say "Looking up unexpired certificates for $d in Certificate Transparency logs (crt.sh)..."
  raw="$WORK/ct-$d"; : > "$raw"
  say "  subdomains (%.$d)..."
  if ct_fetch "%25.$d" "$raw.sub.json"; then ct_parse "$raw.sub.json" >> "$raw"
  else ok=0; echo "*.$d" >> "$CT_FAILED"; fi
  say "  bare domain ($d)..."
  if ct_fetch "$d" "$raw.apex.json"; then ct_parse "$raw.apex.json" >> "$raw"
  else ok=0; echo "$d" >> "$CT_FAILED"; fi
  [ "$ok" = "1" ] || echo "WARNING: crt.sh lookup failed for part of $d, so its results are INCOMPLETE (see the ERROR row in the CSV). Try again later, or save the JSON from your browser and use --ct-json." >&2
  add_ct_names "$raw" "$d" "$d"
}
add_ct_json() { # a crt.sh JSON file saved from a browser
  local f="$1" raw
  [ -r "$f" ] || { echo "error: cannot read $f" >&2; exit 2; }
  [ "$(head -c 1 "$f")" = "[" ] || { echo "error: $f is not crt.sh JSON (open the crt.sh URL with &output=json and save the page)" >&2; exit 2; }
  raw="$WORK/ctjson-$RANDOM"; ct_parse "$f" > "$raw"
  add_ct_names "$raw" "" "$f"
}

[ "$#" -eq 0 ] && usage
while [ "$#" -gt 0 ]; do
  case "$1" in
    --domain|-d) [ -n "${2:-}" ] || usage; add_domain "$2"; shift 2 ;;
    --domain=*)  add_domain "${1#--domain=}"; shift ;;
    --domains-file|-f)
                 [ -r "${2:-}" ] || { echo "error: cannot read domains file '${2:-}'" >&2; exit 2; }
                 while read -r line || [ -n "$line" ]; do
                   line="$(echo "$line" | tr -d '\r' | sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//')"
                   [ -n "$line" ] || continue
                   add_domain "$line"; sleep 2   # be gentle with crt.sh
                 done < "$2"
                 shift 2 ;;
    --ct-json)   add_ct_json "${2:-}"; shift 2 ;;
    -h|--help)   usage ;;
    -*)          echo "unknown option: $1" >&2; usage ;;
    *)           echo "$1" >> "$TARGETS"; shift ;;
  esac
done
[ "${NO_DOWNLOAD:-0}" = "1" ] && HAVE_CURL=0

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
with_timeout() { # run a command, killing it after TIMEOUT seconds (no `timeout` on macOS)
  "$@" &
  local pid=$!
  ( sleep "$TIMEOUT"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  local watcher=$!
  wait "$pid" 2>/dev/null; local rc=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  return $rc
}
fetch_chain() { # $1 host, $2 port, $3 output file
  openssl s_client -connect "$1:$2" -servername "$1" -showcerts </dev/null >"$3" 2>/dev/null
}

# ---- load the trust store once ---------------------------------------------
echo "host,leaf_expiry,leaf_key,issuing_ca,root_ca,root_key,p256_ca_in_chain,detail"
while read -r q; do
  echo "$q,,,,,,ERROR,crt.sh lookup failed after 3 tries: certificates for $q are MISSING from these results; re-run later or use --ct-json"
done < "$CT_FAILED"
sort -u -o "$TARGETS" "$TARGETS"
total="$(grep -c . "$TARGETS")"; nwild="$(grep -c . "$WILDCARDS")"
[ "$total" -gt 0 ] || [ "$nwild" -gt 0 ] || { say "Nothing to check."; exit 0; }

INDEX="$WORK/index"; : > "$INDEX"   # one line per trusted root: subject <tab> key id <tab> key type
if [ -z "${TRUST_BUNDLE:-}" ]; then
  ossldir="$(openssl version -d 2>/dev/null | sed 's/^[^"]*"\(.*\)"/\1/')"
  for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt \
           /etc/ssl/cert.pem /etc/ssl/ca-bundle.pem "$ossldir/cert.pem"; do
    [ -s "$f" ] && { TRUST_BUNDLE="$f"; break; }
  done
fi
if [ -n "${TRUST_BUNDLE:-}" ] && [ -s "$TRUST_BUNDLE" ]; then
  say "Loading trust store $TRUST_BUNDLE ..."
  openssl crl2pkcs7 -nocrl -certfile "$TRUST_BUNDLE" 2>/dev/null \
    | openssl pkcs7 -print_certs -text -noout 2>/dev/null | awk '
      function flush() {
        if (s != "") print s "\t" ski "\t" ((curve != "") ? curve : ((alg ~ /rsa/) ? "RSA-" bits : "other"))
        s = ""; ski = ""; curve = ""; bits = ""; alg = ""; want = 0
      }
      /^Certificate:/          { flush() }
      want                     { g = $0; gsub(/keyid:|[ \t]/, "", g); ski = toupper(g); want = 0 }
      /^ *Subject: /           { s = $0; sub(/^ *Subject: /, "", s) }
      /Public Key Algorithm:/  { alg = $0 }
      /Public-Key: \(/         { match($0, /[0-9]+ bit/); bits = substr($0, RSTART, RLENGTH - 4) }
      /ASN1 OID: /             { c = $0; sub(/.*ASN1 OID: /, "", c)
                                 curve = (c == "prime256v1") ? "P-256" : (c == "secp384r1") ? "P-384" : (c == "secp521r1") ? "P-521" : c }
      /X509v3 Subject Key Identifier:/ { want = 1 }
      END { flush() }' > "$INDEX"
  say "  $(grep -c . "$INDEX") root certificates loaded"
else
  say "warning: no trust store found; roots are checked by download or by name only (set TRUST_BUNDLE)"
fi

root_keytype() { # $1 = top certificate of the sent chain; prints its issuer's key type, or nothing
  local top="$1" text want aki line file url
  text="$(openssl x509 -in "$top" -noout -text 2>/dev/null)"
  want="$(echo "$text" | sed -n 's/^ *Issuer: //p' | head -1)"   # same format as the index
  aki="$(keyid "$top" "Authority Key Identifier")"
  if [ -n "$aki" ]; then
    line="$(awk -F'\t' -v k="$aki" '$2==k{print $3; exit}' "$INDEX")"
    [ -n "$line" ] && { echo "$line"; return; }
  fi
  line="$(awk -F'\t' -v s="$want" '$1==s{print $3; exit}' "$INDEX")"
  [ -n "$line" ] && { echo "$line"; return; }
  if [ "$HAVE_CURL" = "1" ]; then
    url="$(echo "$text" | grep -m1 -oE 'CA Issuers - URI:[^ ]+' | sed 's/CA Issuers - URI://')"
    if [ -n "$url" ]; then
      file="$WORK/dl-$RANDOM"
      if curl -fsSL --max-time "$TIMEOUT" -o "$file.raw" "$url" 2>/dev/null && to_pem "$file.raw" "$file.pem"; then
        keytype "$file.pem"; return
      fi
    fi
  fi
}

# ---- evaluate a chain -------------------------------------------------------
evaluate() { # $1 = label for the host column, $2 = text to put first in detail; uses the certs array
  local label="$1" leaf top expiry leafkey issuer flag detail i ca rootname rootkey known
  leaf="${certs[0]}"; top="${certs[${#certs[@]}-1]}"
  expiry="$(openssl x509 -in "$leaf" -noout -enddate | cut -d= -f2)"
  leafkey="$(keytype "$leaf")"
  issuer="$(iss "$leaf")"
  flag="no"; detail="$2"

  # 1. CA certificates in the chain (sent by the server, or downloaded for a wildcard)
  i=1
  while [ "$i" -lt "${#certs[@]}" ]; do
    ca="${certs[$i]}"
    if [ "$(keytype "$ca")" = "P-256" ]; then
      flag="YES"; detail+="P-256 CA: $(cn "$(subj "$ca")") | "
    fi
    i=$((i + 1))
  done

  # 2. The root (unless the chain already ends in a self-signed root)
  if [ "$(subj "$top")" = "$(iss "$top")" ] && [ "${#certs[@]}" -gt 1 ]; then
    rootname="$(subj "$top")"; rootkey="$(keytype "$top")"
  else
    rootname="$(iss "$top")"
    rootkey="$(root_keytype "$top")"
    if [ -n "$rootkey" ]; then
      if [ "$rootkey" = "P-256" ]; then flag="YES"; detail+="P-256 root: $(cn "$rootname") | "; fi
    else
      rootkey="not found"
    fi
  fi

  # 3. Fallback: known P-256 root names
  known="$(echo "$rootname" | grep -oE "(CN|OU)=($P256_ROOTS)(,|$)" | head -1 | sed 's/^[A-Z]*=//; s/,$//')"
  if [ -n "$known" ] && [ "$flag" != "YES" ]; then
    flag="YES"; detail+="known P-256 root: $known | "
  fi
  if [ "$rootkey" = "not found" ] && [ "$flag" = "no" ]; then
    flag="CHECK"; detail+="root not in trust store and not downloadable; check manually | "
  fi

  echo "$label,$expiry,$leafkey,$(csv "$issuer"),$(csv "$rootname"),$rootkey,$flag,$(csv "${detail% | }")"
}
split_pem() { # $1 = input file, $2 = output directory
  awk -v d="$2" '/-----BEGIN CERTIFICATE-----/{n++; f=sprintf("%s/%02d.pem", d, n)} f{print > f} /-----END CERTIFICATE-----/{close(f); f=""}' "$1"
}

# ---- wildcard certificates from --domain -------------------------------------
# A wildcard name has no host to connect to, so check the newest certificate each CA issued
# for it: download that certificate from crt.sh, download its issuing CA from the address in
# the certificate, and evaluate the chain exactly as for a host.
wcount=0
while IFS="$(printf '\t')" read -r w wca wid; do
  [ -n "$w" ] || continue
  wcount=$((wcount + 1))
  say "[wildcard $wcount/$nwild] $w ($wca)"
  tmp="$WORK/w"; rm -rf "$tmp"; mkdir -p "$tmp"
  note="WILDCARD: checked from the CT log copy (crt.sh id $wid); find the hosts that use it | "
  if [ "$HAVE_CURL" = "1" ] && curl -fsSL --max-time "$TIMEOUT" -o "$tmp/leaf.raw" "https://crt.sh/?d=$wid" 2>/dev/null \
     && to_pem "$tmp/leaf.raw" "$tmp/01.pem"; then
    url="$(openssl x509 -in "$tmp/01.pem" -noout -text 2>/dev/null | grep -m1 -oE 'CA Issuers - URI:[^ ]+' | sed 's/CA Issuers - URI://')"
    if [ -n "$url" ] && curl -fsSL --max-time "$TIMEOUT" -o "$tmp/ca.raw" "$url" 2>/dev/null && to_pem "$tmp/ca.raw" "$tmp/02.pem"; then
      certs=("$tmp/01.pem" "$tmp/02.pem")
      evaluate "$w" "$note"
      continue
    fi
  fi
  echo "$w,,,$(csv "$wca"),,,CHECK,WILDCARD: could not download the certificate or its issuing CA; check the CA against advisory section 4 and find the hosts that use it"
done < "$WILDCARDS"

# ---- check each host -------------------------------------------------------
count=0
while read -r target; do
  [ -n "$target" ] || continue
  count=$((count + 1))
  host="${target%%:*}"; port="${target##*:}"; [ "$port" = "$target" ] && port=443
  say "[$count/$total] $host:$port"
  tmp="$WORK/h"; rm -rf "$tmp"; mkdir -p "$tmp"
  with_timeout fetch_chain "$host" "$port" "$tmp/raw"
  split_pem "$tmp/raw" "$tmp"
  certs=(); for f in "$tmp"/*.pem; do [ -s "$f" ] && certs+=("$f"); done
  if [ "${#certs[@]}" -eq 0 ]; then
    echo "$host:$port,ERROR,,,,,ERROR,could not connect within ${TIMEOUT}s or no certificate returned"; continue
  fi
  evaluate "$host:$port" ""
done < "$TARGETS"
say "Done: $count hosts and $wcount wildcard names checked."
