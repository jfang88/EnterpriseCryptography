#!/usr/bin/env bash
# Type-checks the two Office Scripts with tsc --strict against a small mock of the Office Scripts
# API, then runs them in Node on fixture.json (made from generated P-256 / P-384 / RSA certificates).
# Needs node and typescript (npm install -g typescript).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
{
  cat "$here/excelscript-mock.ts"
  echo 'namespace Plan {';   cat "$here/../office-scripts/P256-CT-Plan.ts";   echo 'export const run = main; }'
  echo 'namespace Report {'; cat "$here/../office-scripts/P256-CT-Report.ts"; echo 'export const run = main; }'
  cat "$here/run-test.ts"
} > "$work/all.ts"
tsc --strict --noImplicitAny --target es2019 --lib es2019,dom "$work/all.ts"
cp "$here/fixture.json" "$work/"
cd "$work" && node all.js
