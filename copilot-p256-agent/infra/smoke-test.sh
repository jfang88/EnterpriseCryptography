#!/usr/bin/env bash
# Starts a check through the deployed API, waits for it, and prints the summary and download link.
#
#   HOST=<function host name> KEY=<function key> ./infra/smoke-test.sh example.com [host[:port] ...]
#
# The first argument is searched as a domain in the CT logs; any others are checked as hostnames.
# Needs curl and python3 (both in Azure Cloud Shell).
set -euo pipefail
: "${HOST:?set HOST to the function app host name}"
: "${KEY:?set KEY to the function key}"
[ "$#" -ge 1 ] || { echo "usage: HOST=... KEY=... $0 domain [host ...]" >&2; exit 2; }

domain="$1"; shift
hosts_json="$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@")"
body="{\"domains\": [\"$domain\"], \"hosts\": $hosts_json, \"requestedBy\": \"smoke-test\"}"

resp="$(curl -fsS -X POST "https://$HOST/api/checks" -H "x-functions-key: $KEY" \
        -H 'Content-Type: application/json' -d "$body")"
job="$(echo "$resp" | python3 -c 'import json,sys; print(json.load(sys.stdin)["jobId"])')"
echo "Started job $job"

while true; do
  st="$(curl -fsS "https://$HOST/api/checks/$job" -H "x-functions-key: $KEY")"
  state="$(echo "$st" | python3 -c 'import json,sys; print(json.load(sys.stdin)["state"])')"
  echo "  $(echo "$st" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("message",""))')"
  case "$state" in done|failed) break ;; esac
  sleep 20
done
echo "$st" | python3 -m json.tool
