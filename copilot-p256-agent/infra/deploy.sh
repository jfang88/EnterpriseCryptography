#!/usr/bin/env bash
# Deploys the P-256 checker Azure Function (Flex Consumption, Python 3.12) and prints the two values
# Copilot Studio needs: the host name and the function key.
#
# Run in Azure Cloud Shell (Bash), or anywhere with Azure CLI 2.60+ signed in (az login), from the
# copilot-p256-agent folder:
#
#   ./infra/deploy.sh
#
# Settings (environment variables, all optional):
#   LOCATION   Azure region with Flex Consumption (default australiaeast; list them with
#              az functionapp list-flexconsumption-locations -o table)
#   RG         resource group (default rg-p256-checker)
#   APP        function app name (default p256check-<random>)
#   ST         storage account name (default stp256<random>, 3-24 lower-case letters and digits)
#   KEEP_DAYS  days to keep result files before they are deleted (default 7)
#
# Re-running with the same RG, APP and ST redeploys the code.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
src="$here/../azure-function"
LOCATION="${LOCATION:-australiaeast}"
RG="${RG:-rg-p256-checker}"
SUFFIX="${SUFFIX:-$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 6)}"
APP="${APP:-p256check-$SUFFIX}"
ST="${ST:-stp256$SUFFIX}"
KEEP_DAYS="${KEEP_DAYS:-7}"

command -v az >/dev/null || { echo "error: Azure CLI (az) not found" >&2; exit 2; }
command -v zip >/dev/null || { echo "error: zip not found" >&2; exit 2; }
az account show -o none 2>/dev/null || { echo "error: run 'az login' first" >&2; exit 2; }
echo "Subscription: $(az account show --query name -o tsv)"
echo "Deploying $APP (storage $ST) in $RG, $LOCATION"

az group create -n "$RG" -l "$LOCATION" -o none

if ! az storage account show -n "$ST" -g "$RG" -o none 2>/dev/null; then
  echo "Creating storage account $ST ..."
  az storage account create -n "$ST" -g "$RG" -l "$LOCATION" --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 --allow-blob-public-access false --https-only true -o none
fi

# Result files (and job records) are deleted KEEP_DAYS days after they were last written.
policy="$(mktemp)"
cat > "$policy" <<JSON
{ "rules": [ { "enabled": true, "name": "delete-old-p256-results", "type": "Lifecycle",
  "definition": { "actions": { "baseBlob": { "delete": { "daysAfterModificationGreaterThan": $KEEP_DAYS } } },
                  "filters": { "blobTypes": [ "blockBlob" ], "prefixMatch": [ "p256-results/" ] } } } ] }
JSON
az storage account management-policy create --account-name "$ST" -g "$RG" --policy "@$policy" -o none
rm -f "$policy"

if ! az functionapp show -n "$APP" -g "$RG" -o none 2>/dev/null; then
  echo "Creating function app $APP ..."
  az functionapp create -g "$RG" -n "$APP" --storage-account "$ST" --flexconsumption-location "$LOCATION" \
    --runtime python --runtime-version 3.12 --instance-memory 2048 -o none
fi

az functionapp config appsettings set -g "$RG" -n "$APP" -o none --settings \
  RESULTS_CONTAINER=p256-results LINK_HOURS=72 MAX_DOMAINS=20 MAX_HOSTS=300 TIMEOUT=10 WORKERS=16 \
  "P256_ROOTS=Amazon Root CA 3|GlobalSign ECC Root CA - R4|e-Szigno Root CA 2017" P256_CAS=WE1

echo "Packaging and deploying the code (remote build installs requirements.txt) ..."
pkg="$(mktemp -d)/p256check.zip"
( cd "$src" && zip -qr "$pkg" function_app.py host.json requirements.txt p256check -x '*/__pycache__/*' '*.pyc' )
az functionapp deployment source config-zip -g "$RG" -n "$APP" --src "$pkg" -o none
rm -f "$pkg"

host="$(az functionapp show -g "$RG" -n "$APP" --query defaultHostName -o tsv)"
key=""
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  key="$(az functionapp keys list -g "$RG" -n "$APP" --query functionKeys.default -o tsv 2>/dev/null || true)"
  [ -n "$key" ] && break
  sleep 10
done

cat <<EOF

Done.
  Host name     $host
  Function key  ${key:-<not ready yet: run  az functionapp keys list -g $RG -n $APP --query functionKeys.default -o tsv>}

To redeploy later:  RG=$RG APP=$APP ST=$ST LOCATION=$LOCATION ./infra/deploy.sh

Next:
  1. Test it:  HOST=$host KEY=<function key> ./infra/smoke-test.sh example.com
  2. In copilot-studio/openapi.yaml, replace YOUR-FUNCTION-HOST with the host name above.
  3. Follow docs/INSTALL-AZURE.md from step 3 (Copilot Studio).
EOF
