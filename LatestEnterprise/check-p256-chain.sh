#!/usr/bin/env bash
# check-p256-chain.sh  v2.3  (IT Advisory ITA-2026-12-01)
#
# Checks public TLS certificates for a CA with a P-256 key in the chain (Chrome distrusts
# these from 15 March 2027). Lists EVERY certificate checked, OK and not OK, with the worst first.
# Read-only: it reads certificates and changes nothing.
#
# Usage:
#   ./check-p256-chain.sh --domain example.com -o p256-results.csv
#   ./check-p256-chain.sh --domains-file domains.txt -o p256-results.csv   (one domain per line)
#   ./check-p256-chain.sh host[:port] [host[:port] ...] -o p256-results.csv
#   ./check-p256-chain.sh --ct-json saved.json -o p256-results.csv  (crt.sh JSON saved from a browser)
#
#   -o FILE     writes the CSV to FILE, sorted worst first, and updates it after every row,
#               so it is usable while the check runs and if you stop it. Without -o, rows go
#               to standard output as they are checked (> file.csv works too, unsorted).
#
#   --domain D  finds every UNEXPIRED public certificate for D and its subdomains in the
#               Certificate Transparency logs (crt.sh), then checks each hostname on it.
#               If a hostname cannot be reached from this computer (internal, firewalled,
#               no longer in DNS), its certificates in the CT logs are checked instead.
#               Nothing is merged away: a name with certificates from several CAs gets one
#               row per CA (the newest certificate from each), and wildcard names (*.D) are
#               checked from the CT log copy, one row per CA.
#
# Output: a CSV that opens cleanly in Excel, one row per name and issuing CA. With -o it is sorted
# FIX NEEDED first, then CHECK BY HAND, NOT CHECKED, OK. A summary is printed on screen.
#   status          FIX NEEDED | CHECK BY HAND | NOT CHECKED | OK
#   name            hostname[:port], or *.wildcard name
#   checked_from    live server | CT log copy (server not reachable) | CT log copy (wildcard)
#                   | CT log copy (another CA for this name)
#   expires         expiry date of the certificate checked (YYYY-MM-DD)
#   server_key      key of the server certificate (a P-256 key here is fine on its own)
#   issuing_ca      CA that signed the server certificate
#   root_ca, root_key   the root CA the chain ends at, and its key
#   p256_ca_found   the CA certificate(s) with a P-256 key, if any (the reason for FIX NEEDED)
#   ct_log_cas      every CA with an unexpired certificate for this name in the CT logs
#   notes           what to do next
#
# Needs: bash 3.2+, openssl (OpenSSL 1.1.1+/3.x or LibreSSL), awk, sed, grep, sort, mktemp,
#        curl (for --domain, --ct-json and downloads). All are built into macOS (Intel and
#        Apple Silicon) and mainstream Linux.
#
# Settings (environment variables):
#   P256_ROOTS    names of known P-256 roots, separated by |
#   P256_CAS      names of known P-256 issuing CAs, separated by |; used only when a certificate
#                 from the CT logs cannot be downloaded (default: WE1, Google Trust Services)
#   TRUST_BUNDLE  a PEM file of trusted roots, used instead of the system store
#   NO_DOWNLOAD=1 never download certificates (no CT log copies, no issuer downloads)
#   TIMEOUT       seconds to wait for each connection or download (default 10)
#   QUIET=1       no progress messages
#   CT_TIMEOUT    seconds to wait for each crt.sh domain lookup (default 300; large domains are slow)
#   DL_TIMEOUT    seconds to wait for each certificate download from crt.sh or a CA (default 60;
#                 crt.sh often takes 15s or more). Each download is tried 3 times.

P256_ROOTS="${P256_ROOTS:-Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017}"
P256_CAS="${P256_CAS:-WE1}"
TIMEOUT="${TIMEOUT:-10}"
TAB="$(printf '\t')"

usage() { sed -n '8,25p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
say()   { [ "${QUIET:-0}" = "1" ] || echo "$*" >&2; }

command -v openssl >/dev/null 2>&1 || { echo "error: openssl not found" >&2; exit 2; }
HAVE_CURL=0; command -v curl >/dev/null 2>&1 && HAVE_CURL=1

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
TARGETS="$WORK/targets"; : > "$TARGETS"     # hostnames to connect to
WILDCARDS="$WORK/wildcards"; : > "$WILDCARDS" # *.name <tab> issuing CA <tab> newest crt.sh id
ALLPAIRS="$WORK/allpairs"; : > "$ALLPAIRS"   # issuing CA <tab> name <tab> crt.sh id, from the CT logs
ROWS="$WORK/rows"; : > "$ROWS"               # sort rank <tab> name <tab> CSV row
CT_FAILED="$WORK/ct-failed"; : > "$CT_FAILED"

# ---- names and CSV ------------------------------------------------------------
# awk function: distinguished name ("C=US, O=X, CN=Y" or "CN=Y,O=X,C=US") -> "Y (X)"
LABEL_AWK='
  function label(dn,   n, p, i, kv, v, cn, o, ou, name) {
    gsub(/\\,/, "%2C", dn)
    while (match(dn, /"[^"]*"/)) {   # a quoted value such as O="Example, Inc." keeps its comma
      v = substr(dn, RSTART + 1, RLENGTH - 2); gsub(/,/, "%2C", v)
      dn = substr(dn, 1, RSTART - 1) v substr(dn, RSTART + RLENGTH)
    }
    n = split(dn, p, /,/); cn = ""; o = ""; ou = ""
    for (i = 1; i <= n; i++) {
      kv = p[i]; sub(/^ +/, "", kv)
      if (kv ~ /^CN=/ && cn == "") cn = substr(kv, 4)
      else if (kv ~ /^O=/ && o == "") o = substr(kv, 3)
      else if (kv ~ /^OU=/ && ou == "") ou = substr(kv, 4)
    }
    name = cn; if (name == "" || (ou != "" && cn == o)) name = (ou != "") ? ou : cn
    if (name == "") name = o
    if (o != "" && o != name) name = name " (" o ")"
    gsub(/%2C/, ",", name); return name
  }'
ca_label() { echo "$1" | awk "$LABEL_AWK"' { print label($0) }'; }
q() { # quote a CSV field
  printf '"%s"' "$(echo "$1" | sed 's/"/""/g')"
}
emit() { # status name from expires serverkey issuing root rootkey p256 ctcas notes
  local rank line
  case "$1" in "FIX NEEDED") rank=1 ;; "CHECK BY HAND") rank=2 ;; "NOT CHECKED") rank=3 ;; *) rank=4 ;; esac
  line="$(q "$1"),$(q "$2"),$(q "$3"),$(q "$4"),$(q "$5"),$(q "$6"),$(q "$7"),$(q "$8"),$(q "$9"),$(q "${10}"),$(q "${11}")"
  printf '%s\t%s\t%s\n' "$rank" "$2" "$line" >> "$ROWS"
  if [ -n "$OUT" ]; then write_out; else echo "$line"; fi
}
HEADER="status,name,checked_from,expires,server_key,issuing_ca,root_ca,root_key,p256_ca_found,ct_log_cas,notes"
OUT=""
write_out() { # rewrite the -o file, sorted worst first (written to a temporary file, then moved)
  { echo "$HEADER"; sort -t "$TAB" -k1,1n -k2,2 "$ROWS" | cut -f3-; } > "$OUT.tmp" && mv -f "$OUT.tmp" "$OUT"
}
ct_cas() { # $1 = name; prints the CAs seen for it in the CT logs, separated by "; "
  awk -F'\t' -v n="$1" '$2 == n && !($1 in s) { s[$1] = 1; out = out (out == "" ? "" : "; ") $1 } END { print out }' "$ALLPAIRS"
}
ct_by_ca() { # $1 = name; prints "CA<TAB>newest crt.sh id" for each CA with a certificate for it
  awk -F'\t' -v n="$1" '$2 == n { if (!($1 in id)) order[++m] = $1; if ($3 + 0 > id[$1] + 0) id[$1] = $3 }
                        END { for (i = 1; i <= m; i++) print order[i] "\t" id[order[i]] }' "$ALLPAIRS"
}

# ---- Certificate Transparency (crt.sh) --------------------------------------
ct_parse() { # $1 = crt.sh JSON file; prints "issuing CA<TAB>name<TAB>crt.sh id", one name per line
  # Each certificate is one JSON object; splitting on "{" puts each on its own line.
  # Spaces around ":" are allowed, so a reformatted or browser-saved file parses the same.
  tr '{' '\n' < "$1" | awk "$LABEL_AWK"'
    function str(key,   v) { # value of "key": "..." on this line (escaped quotes allowed), or ""
      if (!match($0, "\"" key "\"[ \t]*:[ \t]*\"([^\"\\\\]|\\\\.)*\"")) return ""
      v = substr($0, RSTART, RLENGTH); sub("^\"" key "\"[ \t]*:[ \t]*\"", "", v); sub(/"$/, "", v)
      gsub(/\\"/, "\"", v); return v
    }
    { iss = str("issuer_name"); nv = str("name_value"); id = ""
      if (match($0, /"id"[ \t]*:[ \t]*[0-9]+/)) { id = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", id) } }
    nv != "" {
      ca = label(iss); n = split(nv, a, /\\n/)
      for (i = 1; i <= n; i++) print ca "\t" tolower(a[i]) "\t" id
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
add_ct_names() { # $1 = file of "CA<TAB>name<TAB>id" lines, $2 = domain to keep (empty = keep all), $3 = label
  local raw="$1" d="$2" n w
  if [ -n "$d" ]; then  # keep names that are d or end in .d
    awk -F'\t' -v d="$d" 'length($2) && ($2 == d || substr($2, length($2) - length(d)) == "." d)' "$raw" | sort -u > "$raw.pairs"
  else
    awk -F'\t' 'length($2)' "$raw" | sort -u > "$raw.pairs"
  fi
  cat "$raw.pairs" >> "$ALLPAIRS"
  cut -f2 "$raw.pairs" | grep -v '^\*' | grep -E '^[a-z0-9._-]+$' | sort -u >> "$TARGETS"
  # wildcard names: one line per (name, issuing CA), with that CA's newest certificate id
  awk -F'\t' '$2 ~ /^\*\./ { k = $2 "\t" $1; if (!(k in id) || $3 + 0 > id[k] + 0) { if (!(k in id)) order[++m] = k; id[k] = $3 } }
              END { for (i = 1; i <= m; i++) print order[i] "\t" id[order[i]] }' "$raw.pairs" >> "$WILDCARDS"
  n="$(cut -f2 "$raw.pairs" | grep -v '^\*' | grep -E '^[a-z0-9._-]+$' | sort -u | grep -c .)"
  w="$(cut -f2 "$raw.pairs" | grep '^\*\.' | sort -u | grep -c .)"
  say "  $3: $(cut -f3 "$raw.pairs" | sort -u | grep -c .) unexpired certificates, $n hostnames, $w wildcard names, from $(cut -f1 "$raw.pairs" | sort -u | grep -c .) CAs"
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
  [ "$ok" = "1" ] || echo "WARNING: crt.sh lookup failed for part of $d, so its results are INCOMPLETE (see the NOT CHECKED row). Try again later, or save the JSON from your browser and use --ct-json." >&2
  add_ct_names "$raw" "$d" "$d"
}
add_ct_json() { # a crt.sh JSON file saved from a browser
  local f="$1" raw
  [ -r "$f" ] || { echo "error: cannot read $f" >&2; exit 2; }
  [ "$(head -c 1 "$f")" = "[" ] || { echo "error: $f is not crt.sh JSON (open the crt.sh URL with &output=json and save the page)" >&2; exit 2; }
  raw="$WORK/ctjson-$RANDOM"; ct_parse "$f" > "$raw"
  add_ct_names "$raw" "" "$f"
}

# ---- arguments ---------------------------------------------------------------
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
    -o|--out)    [ -n "${2:-}" ] || usage; OUT="$2"; shift 2 ;;
    --out=*)     OUT="${1#--out=}"; shift ;;
    -h|--help)   usage ;;
    -*)          echo "unknown option: $1" >&2; usage ;;
    *)           echo "$1" | tr 'A-Z' 'a-z' >> "$TARGETS"; shift ;;
  esac
done
[ "${NO_DOWNLOAD:-0}" = "1" ] && HAVE_CURL=0
if [ -n "$OUT" ]; then
  : > "$OUT" 2>/dev/null || { echo "error: cannot write $OUT" >&2; exit 2; }
  write_out; say "Writing results to $OUT (updated after every row)"
else
  echo "$HEADER"
fi

# ---- certificate helpers ------------------------------------------------------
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
isodate() { # $1 = PEM certificate; prints its expiry as YYYY-MM-DD
  openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2 | awk '{
    m = index("JanFebMarAprMayJunJulAugSepOctNovDec", $1); printf "%s-%02d-%02d\n", $4, (m + 2) / 3, $2 }'
}
aia_url() { openssl x509 -in "$1" -noout -text 2>/dev/null | grep -m1 -oE 'CA Issuers - URI:[^ ]+' | sed 's/CA Issuers - URI://'; }
keyid()  { # $1 file, $2 "Subject Key Identifier" or "Authority Key Identifier"
  openssl x509 -in "$1" -noout -text 2>/dev/null \
    | awk -v h="$2" 'f{gsub(/keyid:|[ \t]/,""); print toupper($0); exit} index($0,h){f=1}'
}
to_pem() {    # convert a downloaded certificate (PEM, DER or PKCS#7) to PEM
  if grep -q 'BEGIN CERTIFICATE' "$1" 2>/dev/null; then
    awk '/BEGIN CERT/{f=1} f{print} /END CERT/{exit}' "$1" > "$2"
  elif openssl x509 -inform DER -in "$1" -out "$2" 2>/dev/null; then :
  else openssl pkcs7 -inform DER -in "$1" -print_certs 2>/dev/null \
         | awk '/BEGIN CERT/{f=1} f{print} /END CERT/{exit}' > "$2"
  fi
  [ -s "$2" ]
}
dl() { # $1 = URL, $2 = output file; 3 tries, results cached for the run (crt.sh is slow)
  local key try
  key="$WORK/cache/$(echo "$1" | cksum | tr -c '0-9' '_')"
  [ -s "$key" ] && { cp "$key" "$2"; return 0; }
  [ -e "$key.failed" ] && return 1        # already failed 3 times in this run
  [ "$HAVE_CURL" = "1" ] || return 1
  for try in 1 2 3; do
    if curl -fsSL --max-time "${DL_TIMEOUT:-60}" -o "$2" "$1" 2>/dev/null && [ -s "$2" ]; then
      mkdir -p "$WORK/cache"; cp "$2" "$key"; return 0
    fi
    [ "$try" -lt 3 ] && sleep $((try * 10))   # crt.sh limits how fast it may be called
  done
  mkdir -p "$WORK/cache"; : > "$key.failed"
  return 1
}
sig_key() { # $1 = PEM certificate; prints the key type of the CA that SIGNED it, read from the
            # signature itself: ECDSA r and s are at most 32 bytes for P-256, 48 for P-384, 66 for
            # P-521; an RSA signature is as long as the key. Works without the CA certificate.
  openssl x509 -in "$1" -noout -text 2>/dev/null | awk '
    function hexval(h,   i, v) { v = 0; for (i = 1; i <= length(h); i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1; return v }
    function byte(i) { return substr(hex, 2 * i - 1, 2) }
    /Signature Algorithm:/ { alg = tolower($0); hex = ""; on = 1; next }
    /Signature Value:/     { next }
    on && /^[ \t]+[0-9a-fA-F][0-9a-fA-F](:[0-9a-fA-F][0-9a-fA-F])*:?[ \t]*$/ { h = tolower($0); gsub(/[ \t:]/, "", h); hex = hex h; next }
    { on = 0 }
    END {
      if (hex == "") exit
      if (alg ~ /ecdsa/) {
        p = 2; if (byte(p) == "81") p++          # SEQUENCE header (long form for P-521)
        p++; if (byte(p) != "02") exit           # INTEGER r
        p++; rl = hexval(byte(p)); r0 = byte(p + 1); p += rl + 1
        if (byte(p) != "02") exit                # INTEGER s
        p++; sl = hexval(byte(p)); s0 = byte(p + 1)
        if (r0 == "00") rl--; if (s0 == "00") sl--
        m = (rl > sl) ? rl : sl
        print (m <= 32) ? "P-256" : (m <= 48) ? "P-384" : (m <= 66) ? "P-521" : ""
      } else if (alg ~ /rsa/) print "RSA-" length(hex) * 4
    }'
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
split_pem() { # $1 = input file, $2 = output directory
  awk -v d="$2" '/-----BEGIN CERTIFICATE-----/{n++; f=sprintf("%s/%02d.pem", d, n)} f{print > f} /-----END CERTIFICATE-----/{close(f); f=""}' "$1"
}

# ---- load the trust store once ---------------------------------------------
sort -u -o "$TARGETS" "$TARGETS"
total="$(grep -c . "$TARGETS")"; nwild="$(grep -c . "$WILDCARDS")"

INDEX="$WORK/index"; : > "$INDEX"   # one line per trusted root: subject <tab> key id <tab> key type
if [ -z "${TRUST_BUNDLE:-}" ]; then
  ossldir="$(openssl version -d 2>/dev/null | sed 's/^[^"]*"\(.*\)"/\1/')"
  for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt \
           /etc/ssl/cert.pem /etc/ssl/ca-bundle.pem "$ossldir/cert.pem"; do
    [ -s "$f" ] && { TRUST_BUNDLE="$f"; break; }
  done
fi
if [ "$total" -gt 0 ] || [ "$nwild" -gt 0 ]; then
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
fi

store_keytype() { # $1 = certificate; prints the key type of its issuer if that is in the trust store
  local want aki line
  want="$(openssl x509 -in "$1" -noout -text 2>/dev/null | sed -n 's/^ *Issuer: //p' | head -1)"   # same format as the index
  aki="$(keyid "$1" "Authority Key Identifier")"
  if [ -n "$aki" ]; then
    line="$(awk -F'\t' -v k="$aki" '$2==k{print $3; exit}' "$INDEX")"
    [ -n "$line" ] && { echo "$line"; return; }
  fi
  awk -F'\t' -v s="$want" '$1==s{print $3; exit}' "$INDEX"
}
root_keytype() { # $1 = top certificate of the chain; prints its issuer's key type, or nothing
  local top="$1" line file url
  line="$(store_keytype "$top")"
  [ -n "$line" ] && { echo "$line"; return; }
  if [ "$HAVE_CURL" = "1" ]; then
    url="$(aia_url "$top")"
    if [ -n "$url" ]; then
      file="$WORK/dl-$RANDOM"
      if dl "$url" "$file.raw" && to_pem "$file.raw" "$file.pem"; then
        keytype "$file.pem"; return
      fi
    fi
  fi
}

# ---- evaluate a chain -------------------------------------------------------
evaluate() { # $1 = name, $2 = checked_from, $3 = notes to start with; uses the certs array
  local name="$1" from="$2" notes="$3" leaf top i ca issuer ikey rootname rootkey known p256="" status
  leaf="${certs[0]}"; top="${certs[${#certs[@]}-1]}"
  issuer="$(ca_label "$(iss "$leaf")")"
  status="OK"

  # 1. CA certificates in the chain (sent by the server, or downloaded)
  i=1
  while [ "$i" -lt "${#certs[@]}" ]; do
    ca="${certs[$i]}"
    if [ "$(keytype "$ca")" = "P-256" ]; then
      status="FIX NEEDED"; p256="${p256:+$p256; }$(ca_label "$(subj "$ca")")"
    fi
    i=$((i + 1))
  done

  # 2. The issuing CA's key, read from the server certificate's own signature. This needs no
  #    other certificate, so it also works when the CA certificate was not sent or downloaded.
  ikey="$(sig_key "$leaf")"
  if [ "$ikey" = "P-256" ] && [ "$status" != "FIX NEEDED" ]; then
    status="FIX NEEDED"; p256="$issuer (issuing CA; P-256 signature)"
  fi

  # 3. The root
  if [ "${#certs[@]}" -eq 1 ] && [ "$(subj "$leaf")" != "$(iss "$leaf")" ]; then
    # only the server certificate is available. If its issuer is in the trust store, it is the root.
    rootkey="$(store_keytype "$leaf")"
    if [ -n "$rootkey" ]; then
      rootname="$(ca_label "$(iss "$leaf")")"
      case "$rootkey" in P-256*) [ "$status" = "FIX NEEDED" ] || { status="FIX NEEDED"; p256="$rootname (root)"; } ;; esac
    else
      rootname="not checked"
    fi
    if [ -z "$rootkey" ] && [ "$status" != "FIX NEEDED" ]; then
      status="CHECK BY HAND"
      notes="${notes:+$notes }Issuing CA key is ${ikey:-unknown} (read from the certificate signature), but its CA certificate could not be downloaded, so the root was not checked: check the root against advisory section 4."
    fi
  else
    if [ "$(subj "$top")" = "$(iss "$top")" ] && [ "${#certs[@]}" -gt 1 ]; then
      rootname="$(subj "$top")"; rootkey="$(keytype "$top")"
    else
      rootname="$(iss "$top")"
      rootkey="$(root_keytype "$top")"
      # not in the trust store and not downloadable: read the root's key from the signature on
      # the top CA certificate, which the root made
      [ -n "$rootkey" ] || { rootkey="$(sig_key "$top")"; [ -n "$rootkey" ] && rootkey="$rootkey (from signature)"; }
      case "$rootkey" in P-256*)
        status="FIX NEEDED"; p256="${p256:+$p256; }$(ca_label "$rootname") (root)" ;; esac
      [ -n "$rootkey" ] || rootkey="not found"
    fi
    rootname="$(ca_label "$rootname")"
  fi

  # 4. Fallback: known P-256 root names
  known="$(echo "$(iss "$top")" | grep -oE "(CN|OU)=($P256_ROOTS)(,|$)" | head -1 | sed 's/^[A-Z]*=//; s/,$//')"
  if [ -n "$known" ] && [ "$status" != "FIX NEEDED" ]; then
    status="FIX NEEDED"; p256="$known (root, known by name)"
  fi
  if [ "$rootkey" = "not found" ] && [ "$status" = "OK" ]; then
    status="CHECK BY HAND"; notes="${notes:+$notes }Root CA not in this computer's trust store and could not be downloaded: check it against advisory section 4."
  fi
  if [ "$status" = "FIX NEEDED" ]; then
    notes="Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA). ${notes}"
  fi

  emit "$status" "$name" "$from" "$(isodate "$leaf")" "$(keytype "$leaf")" "$issuer" \
       "$rootname" "$rootkey" "$p256" "$(ct_cas "${name%:*}")" "${notes% }"
}

not_downloaded() { # $1 name, $2 checked_from, $3 issuing CA label, $4 crt.sh id, $5 extra note
  # The certificate could not be downloaded from crt.sh, but the CT search gave its issuing CA's name.
  local cn="${3% (*}"
  if echo "$cn" | grep -qxE "$P256_CAS"; then
    emit "FIX NEEDED" "$1" "$2" "" "" "$3" "" "" "$cn (known P-256 issuing CA, by name)" "$(ct_cas "${1%:*}")" \
      "Reissue from a P-384 or RSA CA chain before 15 Dec 2026 (stop renewing from this CA). Certificate (crt.sh id $4) could not be downloaded, so this is from the CA's name. $5"
  else
    emit "CHECK BY HAND" "$1" "$2" "" "" "$3" "" "" "" "$(ct_cas "${1%:*}")" \
      "Could not download this certificate (crt.sh id $4) from crt.sh after 3 tries: re-run later, or check this CA against advisory section 4. $5"
  fi
}

ct_copy() { # $1 = crt.sh id, $2 = work dir; downloads that certificate and, if it can, its issuing
            # CA; sets certs. Fails only if the certificate itself cannot be downloaded.
  local id="$1" tmp="$2" url
  certs=()
  [ -n "$id" ] || return 1
  dl "https://crt.sh/?d=$id" "$tmp/leaf.raw" && to_pem "$tmp/leaf.raw" "$tmp/01.pem" || return 1
  certs=("$tmp/01.pem")
  url="$(aia_url "$tmp/01.pem")"
  [ -n "$url" ] && dl "$url" "$tmp/ca.raw" && to_pem "$tmp/ca.raw" "$tmp/02.pem" && certs+=("$tmp/02.pem")
  return 0
}

# ---- failed CT lookups ---------------------------------------------------------
while read -r qn; do
  [ -n "$qn" ] || continue
  emit "NOT CHECKED" "$qn" "crt.sh lookup failed" "" "" "" "" "" "" "" \
       "crt.sh did not answer after 3 tries, so certificates for $qn are MISSING from these results. Re-run later, or save the crt.sh JSON from a browser and use --ct-json."
done < "$CT_FAILED"

# ---- wildcard certificates ------------------------------------------------------
# A wildcard name has no host to connect to, so check the newest certificate each CA issued
# for it, from the CT log copy, with its issuing CA downloaded from the certificate.
wcount=0
while IFS="$TAB" read -r w wca wid; do
  [ -n "$w" ] || continue
  wcount=$((wcount + 1))
  say "[wildcard $wcount/$nwild] $w ($wca)"
  tmp="$WORK/w"; rm -rf "$tmp"; mkdir -p "$tmp"
  if ct_copy "$wid" "$tmp"; then
    evaluate "$w" "CT log copy (wildcard)" "Find the servers that use this wildcard certificate (crt.sh id $wid)."
  else
    not_downloaded "$w" "CT log copy (wildcard)" "$wca" "$wid" "Find the servers that use this wildcard certificate."
  fi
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
  # a server that sends only its own certificate: download its issuing CA, as browsers do
  if [ "${#certs[@]}" -eq 1 ] && [ "$(subj "${certs[0]}")" != "$(iss "${certs[0]}")" ] && [ -z "$(store_keytype "${certs[0]}")" ]; then
    url="$(aia_url "${certs[0]}")"
    [ -n "$url" ] && dl "$url" "$tmp/ca.raw" && to_pem "$tmp/ca.raw" "$tmp/99.pem" && certs+=("$tmp/99.pem")
  fi
  label="$host"; [ "$port" = "443" ] || label="$host:$port"
  ct_by_ca "$host" > "$tmp/cas"
  served=""
  if [ "${#certs[@]}" -gt 0 ]; then
    served="$(ca_label "$(iss "${certs[0]}")")"
    evaluate "$label" "live server" ""
    from="CT log copy (another CA for this name)"
    why="This name also has a certificate from this CA in the CT logs; it is not the one this server sent. It may be on another server, region or CDN, or unused: find where it is deployed."
  elif [ -s "$tmp/cas" ]; then
    from="CT log copy (server not reachable)"
    why="Server not reachable from here (internal, firewalled or retired?). Checked the newest certificate from this CA in the CT logs: confirm where it is deployed."
  else
    emit "NOT CHECKED" "$label" "server not reachable" "" "" "" "" "" "" "" \
      "Could not connect within ${TIMEOUT}s or no certificate returned. Check the name and port, or run from a network that reaches it."
    continue
  fi
  # One more row for each CA in the CT logs that is not the CA of the certificate the server sent.
  while IFS="$TAB" read -r ca id; do
    [ -n "$ca" ] && [ "$ca" != "$served" ] || continue
    rm -rf "$tmp/ct"; mkdir -p "$tmp/ct"
    if ct_copy "$id" "$tmp/ct"; then
      evaluate "$label" "$from" "${why} (crt.sh id $id)"
    else
      not_downloaded "$label" "$from" "$ca" "$id" "$why"
    fi
  done < "$tmp/cas"
done < "$TARGETS"

# ---- results: worst first, then a summary on screen ------------------------------
say ""
say "Done: $count hosts and $wcount wildcard names, $(grep -c . "$ROWS") rows${OUT:+ in $OUT}."
for s in "FIX NEEDED" "CHECK BY HAND" "NOT CHECKED" "OK"; do
  say "  $(printf '%-14s' "$s") $(grep -c "^[0-9]$TAB[^$TAB]*$TAB\"$s\"" "$ROWS")"
done
