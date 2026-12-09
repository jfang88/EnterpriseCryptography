# P-256 Certificate Checker: Copilot agent

A Microsoft 365 Copilot agent, built in Copilot Studio, that runs the check from
[`check-p256-chain.sh`](../LatestEnterprise/check-p256-chain.sh) for anyone in the organisation and returns
the results as a **filterable Excel file**.

It supports [IT Advisory ITA-2026-12-01](../LatestEnterprise/it_advisory_2026-12_chrome_p256_ca_distrust.md):
from **15 March 2027** Chrome stops trusting public TLS certificates whose chain includes a certificate
authority (CA) with a **P-256** key.

> **"Check all public certificates for example.com"**
> *Started check 3f9c2a7d01be. A large domain takes 10-30 minutes...*
> **"Are the results ready?"**
> *Done: 71 rows. FIX NEEDED 12, CHECK BY HAND 3, NOT CHECKED 1, OK 55. shop.example.com (WE1, Google
> Trust Services, expires 2027-04-20) ... [Download the Excel results](#)*

## Two editions

| | **Full edition** (recommended) | **CT-only edition** |
|---|---|---|
| Needs | Microsoft 365 Copilot + Copilot Studio, **and an Azure subscription** | Microsoft 365 Copilot + Copilot Studio only |
| Finds certificates | CT logs (crt.sh) for whole domains, plus hostnames you name | CT logs (crt.sh), one domain per request |
| Checks the live server's chain | Yes, every public hostname | No |
| Checks intermediate CAs | Yes, by key and by the server certificate's signature | Issuing CA only, from the signature on one certificate per CA |
| Checks the root CA | Yes (trust store, download, or the root's signature) | No |
| Same results as `check-p256-chain.sh` v2.3 | Yes: same rules, statuses and columns | Subset |
| Results | Excel file, short download link in the chat (works 3 days) | Excel file in OneDrive, link sent as a Teams message |
| Install guide | [docs/INSTALL-AZURE.md](docs/INSTALL-AZURE.md) | [docs/INSTALL-CT-ONLY.md](docs/INSTALL-CT-ONLY.md) |

Both run in the cloud, so they reach **public** servers only. Internal or firewalled sites appear from
their CT log copy (full edition) or not at all; check those with `check-p256-chain.sh` or
`Check-P256Chain.ps1` from inside the network.

## The Excel file

**Results** sheet: one Excel table (`P256Results`) with filter buttons, sorted worst first, one row per
name and issuing CA. Status cells are coloured.

| Column | Meaning |
|---|---|
| Status | **FIX NEEDED**: a CA in the chain has a P-256 key; reissue from a P-384 or RSA chain. **CHECK BY HAND**: the root CA could not be checked. **NOT CHECKED**: could not connect and no CT log copy, or the crt.sh search failed. **OK**: no P-256 CA in the chain. |
| Name | Hostname (with `:port` if not 443) or `*.` wildcard name |
| Domain | The domain searched that this name belongs to (filter by domain when you check several) |
| Checked from | `live server`, `CT log copy (server not reachable)`, `CT log copy (another CA for this name)`, `CT log copy (wildcard)` |
| Expires | Expiry date of the certificate checked |
| Still valid on 15 Mar 2027 | **Yes** + FIX NEEDED = reissue early, it will fail in Chrome before it expires |
| Server key, Issuing CA, Root CA, Root key | As in the bash script (full edition); the CT-only edition has *Issuing CA key* and *crt.sh id* instead of the root columns |
| P-256 CA found | The CA(s) with a P-256 key: the reason for FIX NEEDED |
| CT log CAs | Every CA with an unexpired certificate for this name in the CT logs |
| Notes | What to do next |

**Summary** sheet: who asked, what was searched, counts by status, FIX NEEDED by issuing CA.
**About** sheet: what each status and column means, and the limits.

## How the full edition works

```mermaid
sequenceDiagram
  actor U as User (M365 Copilot / Teams)
  participant A as Copilot Studio agent
  participant F as Azure Function
  participant W as Worker (queue)
  participant CT as crt.sh
  participant S as Public servers
  U->>A: Check example.com
  A->>F: StartP256Check {domains, requestedBy}
  F-->>A: jobId (at once)
  F->>W: queue message
  W->>CT: search %.example.com, example.com
  W->>S: TLS handshake, read chain (16 in parallel)
  W->>CT: CT log copies for unreachable / wildcard names
  W->>W: build Excel, store in Blob
  U->>A: Are the results ready?
  A->>F: GetP256CheckResults {jobId}
  F-->>A: counts, FIX NEEDED list, short link
  U->>F: open link -> 302 to 15-minute SAS -> .xlsx
```

Copilot Studio tool calls must answer within about 100 seconds, and a domain can take far longer, so the
check runs as a background job and the agent fetches the result when asked.

## Folder layout

```
copilot-p256-agent/
  README.md                      this file
  docs/
    INSTALL-AZURE.md             full edition: deploy, Copilot Studio, publish, operate
    INSTALL-CT-ONLY.md           CT-only edition: Office Scripts, agent flow, publish
  azure-function/                Python 3.12 Azure Functions app (v2 programming model)
    function_app.py              POST /api/checks, GET /api/checks/{id}, GET /api/d/{id}/{token}, queue worker
    p256check/                   the check: Python port of check-p256-chain.sh v2.3, Excel report, job store
    tests/                       end-to-end tests with generated P-256 / P-384 / RSA chains and a fake crt.sh
    host.json, requirements.txt, local.settings.example.json
  infra/
    deploy.sh                    creates the Azure resources and deploys (run in Azure Cloud Shell)
    smoke-test.sh                starts a check through the API and prints the result
  copilot-studio/
    openapi.yaml                 the API for the Copilot Studio REST API tool (OpenAPI 2.0)
    agent-azure.md               name, description, instructions, prompts: full edition
    agent-ct-only.md             the same for the CT-only edition
  ct-only/
    office-scripts/              P256-CT-Plan.ts, P256-CT-Report.ts (paste into Excel > Automate)
    template/P256-CT-Template.xlsx
    tests/                       type-check and run the scripts in Node against a mock of Excel
```

## Run the check without Copilot

The Python package is also a command-line tool with Excel output (Python 3.10+, inside or outside your
network):

```bash
cd azure-function
pip install -r requirements.txt
python -m p256check --domain example.com -o p256-results.xlsx
python -m p256check www.example.com portal.example.com:8443 --allow-private -o internal.xlsx
python -m p256check --domains-file domains.txt --csv p256-results.csv   # same CSV columns as the bash script
```

Run it from a network without a TLS-inspecting proxy: behind one, every server appears to be signed by the
proxy's CA.

## Tests

```bash
# from the copilot-p256-agent folder

# full edition: checker, Excel output, HTTP and queue functions (the last need Azurite)
pip install -r azure-function/requirements.txt pytest
npm install -g azurite && azurite-blob --silent --location /tmp/azurite &
(cd azure-function && python -m pytest -q tests)

# CT-only edition: type-check the Office Scripts with tsc --strict and run them in Node
npm install -g typescript
./ct-only/tests/run.sh
```

The tests build CA hierarchies with P-256, P-384 and RSA roots and intermediates, serve them from local
TLS servers, and stand in for crt.sh and CA download sites. They cover: a P-256 intermediate sent by the
server; a P-256 root in the trust store under an RSA intermediate; a server that sends only its own
certificate (issuing CA downloaded, not downloadable, or found from the signature); a P-256 root found only
from its signature; unreachable and silent hosts; names with certificates from two CAs; wildcard names;
certificates crt.sh will not supply (known P-256 CA by name, or check by hand); failed crt.sh searches;
refusal of private addresses; job queueing, polling, the download redirect, an invalid token and a
repeated queue message; and the Excel table, sort order and summary.

**Not yet tested:** a deployment to Azure, the Copilot Studio agent itself, and the agent flow (these need a
tenant). The Office Scripts were checked against a mock of the Excel API, not in Excel. Check the first
results against a browser's certificate viewer, as advisory section 8 says for the scripts.
