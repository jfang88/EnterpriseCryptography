# Install: full (Azure) edition

A Copilot Studio agent, published to Microsoft 365 Copilot and Teams, that calls a small Azure Function.
The Function runs the same check as `check-p256-chain.sh` v2.3 and writes a filterable Excel file.

About 45 minutes. You need someone who can create Azure resources and someone who can build and
publish agents in Copilot Studio (often two people).

```mermaid
flowchart LR
  U[User in M365 Copilot or Teams] --> A[Copilot Studio agent]
  A -- "REST API tool<br/>x-functions-key" --> F1["POST /api/checks"]
  A -- "REST API tool" --> F2["GET /api/checks/{id}"]
  F1 --> Q[(Queue p256-jobs)]
  Q --> W[Worker function]
  W -- "CT search, cert downloads" --> CT[crt.sh]
  W -- "TLS handshake (read chain only)" --> S[Public servers]
  W --> B[(Blob storage:<br/>status + .xlsx)]
  F2 --> B
  U -- "short link /api/d/{id}/{token}" --> D[Download function] -- "302 to 15-min SAS" --> B
```

## 1. Prerequisites

| Need | Why |
|---|---|
| An Azure subscription in (or trusted by) the tenant, with rights to create a resource group | Hosts the Function and its storage. Expected cost is a few dollars a month at most: Flex Consumption bills per execution, and storage holds a few small files for 7 days. |
| Azure Cloud Shell (Bash), or Azure CLI 2.60+ with `zip` | Runs `infra/deploy.sh`. |
| Copilot Studio access in a Power Platform environment | A Microsoft 365 Copilot licence lets you build agents for Microsoft 365 Copilot in Copilot Studio. Your admin may restrict who can create agents. |
| Permission to publish agents to Teams and Microsoft 365 Copilot | Org-wide availability needs approval by a Teams or Microsoft 365 admin. |
| Outbound internet from Azure to crt.sh and to your public servers on 443 (or the ports you check) | Default for a Flex Consumption app without VNet integration. |

Licensing note: use by people with a Microsoft 365 Copilot licence, in Microsoft 365 Copilot, Teams or
SharePoint, under their own identity, is included in that licence. People without one consume
Copilot Credits from your tenant's Copilot Studio capacity (pay-as-you-go or a credit pack). Check the
current Copilot Studio licensing guide for your agreement before publishing widely.

## 2. Deploy the Azure Function

In the Azure portal, open **Cloud Shell** (Bash), then:

```bash
git clone https://github.com/jfang88/EnterpriseCryptography.git
cd EnterpriseCryptography/copilot-p256-agent
chmod +x infra/*.sh

# optional: choose the region and names (defaults: australiaeast, rg-p256-checker, random suffix)
export LOCATION=australiaeast RG=rg-p256-checker

./infra/deploy.sh
```

The script creates the resource group, a storage account (TLS 1.2, no public blob access, results
deleted after 7 days), a Flex Consumption function app on Python 3.12, and deploys the code. At the end
it prints the **host name** and **function key**. Keep the key secret: anyone with it can start checks.

Test it (the first call can take 30 seconds while the app starts):

```bash
HOST=<host name> KEY=<function key> ./infra/smoke-test.sh example.com
```

You should see `Started job ...`, progress lines, then a JSON summary with `"state": "done"` and a
`downloadUrl`. Open the link in a browser: it downloads the Excel file.

> Deploying another way: the `azure-function` folder is a standard Python v2 Functions project, so
> **VS Code (Azure Functions extension) > Deploy to Function App** or
> `func azure functionapp publish <app>` also work. Use Python 3.12 (3.13 if your region offers it).

## 3. Put your host name in the API definition

Edit `copilot-studio/openapi.yaml` and replace `YOUR-FUNCTION-HOST` with the host name from step 2
(no `https://`, no path). Save the file somewhere you can upload it from, for example download it from
Cloud Shell with **Manage files > Download**.

## 4. Create the agent in Copilot Studio

1. Go to <https://copilotstudio.microsoft.com>, pick the environment (top right), and select
   **Create > New agent**. Select **Skip to configure** (or **Configure**) instead of describing it.
2. Fill in **Name**, **Description** and **Instructions** from `copilot-studio/agent-azure.md`.
3. Select **Create**.
4. In **Settings > Generative AI**, make sure **orchestration** is set to generative (the default for new
   agents), so the agent picks the tools from their descriptions.
5. In **Settings > Security > Authentication**, keep **Authenticate with Microsoft** (the default for Teams
   and Microsoft 365 Copilot), so `System.User.Email` is available.
6. On the **Overview** page, under **Suggested prompts**, add the prompts from `agent-azure.md`.

## 5. Add the API as tools

1. Open **Tools > Add a tool > New tool > REST API**.
2. Upload `openapi.yaml`. Check the description and select **Next**. Choose a solution if asked (the
   default solution is fine for a first install).
3. **Authentication: API key.**
   - Parameter label: `Function key`
   - Parameter name: `x-functions-key`
   - Parameter location: **Header**
4. Select both tools, **StartP256Check** and **GetP256CheckResults**, and finish the wizard.
5. When asked to create a connection, paste the **function key**.
6. Open each tool and set:
   - **Credentials to use** (under the tool's details or authentication settings): **Maker-provided
     credentials**. Otherwise every user is asked for the function key.
   - For **StartP256Check**, input **requestedBy**: fill using a **custom value**, formula
     `System.User.Email`. Leave **domains** and **hosts** to be filled dynamically by AI.
7. Save.

## 6. Test in Copilot Studio

In the **Test** pane:

1. `Check www.example.com` gives a check id.
2. After a minute, `Are the results ready?` gives counts and a download link.
3. Open the link: the Excel file has a **Results** table with filter buttons, a **Summary** sheet and an
   **About** sheet.

Then try one of your own domains, and compare a few rows with a browser's certificate viewer.

## 7. Publish to Microsoft 365 Copilot and Teams

1. Select **Publish**, then **Publish** again.
2. Go to **Channels > Teams and Microsoft 365 Copilot**, select **Add channel**, and make sure
   **Make agent available in Microsoft 365 Copilot** is ticked.
3. Select **Availability options**:
   - **Share with** specific users or security groups (for example the IT teams that own public sites), or
   - **Show to everyone in my org**, which sends the agent to your admin for approval in the
     Microsoft 365 admin center (**Agents** / **Integrated apps**) or Teams admin center.
4. Users then find **P-256 Certificate Checker** in Microsoft 365 Copilot (agents list) and in Teams.

After any later change in Copilot Studio, select **Publish** again.

## 8. Optional: email the results link

Microsoft 365 Copilot sometimes shows links from agents as plain text, or drops them when the agent is
@mentioned. Teams chat with the agent shows them normally. If your users hit this, add a small agent
flow that emails the link:

1. **Tools > Add a tool > New tool > Agent flow.**
2. Trigger **When an agent calls the flow**: add a text input `CheckId` and an email input `RequestedBy`.
3. Add the action **GetP256CheckResults** (it appears under the custom connector created in step 5),
   with `CheckId` as the job id.
4. Add **Office 365 Outlook > Send an email (V2)**: To = `RequestedBy`; Subject =
   `P-256 check results`; Body = the `message` and `downloadUrl` outputs of the previous action.
5. **Respond to the agent** with a text output `status` = `Sent`.
6. Publish the flow, name the tool `Email me the results`, set **RequestedBy** to the custom value
   `System.User.Email`, and add to the instructions: *"If the user asks for the results by email, call
   Email me the results with the check id."*

## 9. Operations and security

| Topic | Detail |
|---|---|
| What it touches | Read only. It opens a TLS handshake to each server to read the certificates, downloads public CA certificates (AIA) and searches crt.sh. It never sends credentials anywhere. |
| Internal addresses | Refused by default: names that resolve to private, loopback or link-local addresses are not connected to (they get CT log rows or NOT CHECKED). To check internal sites, integrate the function app with a VNet that reaches them and set `ALLOW_PRIVATE_TARGETS=true`. |
| Function key | Stored only in the Copilot Studio connection. Rotate it in the portal (**Function app > App keys**) and update the connection. For per-user access control, put Microsoft Entra authentication (Easy Auth) in front of `/api/checks` and switch the REST API tool to OAuth 2.0. |
| Result files | Private container `p256-results`. The download link carries a random token, works for 72 hours (`LINK_HOURS`) and redirects to a 15-minute read-only SAS URL. Files are deleted after 7 days (`KEEP_DAYS` in `deploy.sh`). |
| Storage access | `deploy.sh` uses the storage connection string that `az functionapp create` sets up. To move to managed identity: give the app's identity **Storage Blob Data Contributor** and **Storage Queue Data Contributor**, replace `AzureWebJobsStorage` with `AzureWebJobsStorage__accountName=<account>`, and the code switches to identity-based access and user delegation SAS automatically. |
| Logs | Application Insights (created with the app): each check logs its id, scope, requester and counts. |
| Limits | 20 domains and 300 hosts per check (`MAX_DOMAINS`, `MAX_HOSTS`); 16 hosts checked in parallel (`WORKERS`); at most 2 parallel downloads from crt.sh. A check stops after 1 hour (`host.json`). |
| Known P-256 names | `P256_ROOTS` and `P256_CAS` app settings, `|`-separated, same as the bash script. Add names if Chrome publishes its list. |

## 10. Troubleshooting

| Symptom | Fix |
|---|---|
| `deploy.sh`: region does not support Flex Consumption | `az functionapp list-flexconsumption-locations -o table`, then set `LOCATION`. |
| Smoke test: 401 | Wrong function key, or the header is not `x-functions-key`. |
| Smoke test: 404 on `/api/checks` | Deployment not finished or failed. Run `az functionapp function list -g <rg> -n <app> -o table`; redeploy with `deploy.sh`. |
| Check stays `queued` | The worker did not start: check **Function app > Functions > run_check** and Application Insights for errors. |
| Every row NOT CHECKED with "crt.sh lookup failed" | crt.sh was busy. Ask again later. Large domains: check one subdomain level at a time (for example `api.example.com`). |
| Agent asks users for an API key | Set the tools' **Credentials to use** to **Maker-provided credentials** (step 5.6) and publish again. |
| Agent says it cannot find the tool, or calls the wrong one | Check that generative orchestration is on and the tool descriptions came through from `openapi.yaml`. |
| The link shows as plain text in Microsoft 365 Copilot | Copy it, use the agent in Teams, or add the email flow (step 8). |
| Link says "not valid or has expired" | It is older than 72 hours, or the file was deleted after 7 days. Run the check again. |
| A row disagrees with the browser | The server may send a different chain to different clients or regions; Chrome builds its own path. The bash script's **Limits** in advisory section 8 apply here too. |

## 11. Updating

Pull the repository in Cloud Shell and run `./infra/deploy.sh` again with the same `RG`, `APP` and `ST`
values (printed by the first run). Copilot Studio needs no change unless `openapi.yaml` changed; if it
did, edit the REST API tool and upload the new file.
