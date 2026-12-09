# Install: CT-only edition (no Azure)

For tenants without an Azure subscription. Everything runs in Microsoft 365 and Power Platform:
a Copilot Studio agent, one agent flow, two Office Scripts and an Excel template in OneDrive.

**What it checks, and what it does not.** For one domain at a time, it finds every unexpired public
certificate in the Certificate Transparency (CT) logs, downloads one certificate per issuing CA, and reads
the issuing CA's key from that certificate's signature. That catches the CAs behind almost all affected
certificates (Google Trust Services WE1, Sectigo/ZeroSSL ECC, SSL.com for Cloudflare, Amazon ECDSA 256).
It does **not** connect to your servers, so it does not see the chain they actually send, and it does
**not** check the root CA, so a P-384 or RSA intermediate under a P-256 root is not caught. Use the full
edition or `check-p256-chain.sh` where that matters.

About 60 minutes, mostly building the flow.

```mermaid
flowchart LR
  U[User in M365 Copilot or Teams] --> A[Copilot Studio agent]
  A -- "Domain, RequestedBy" --> F[Agent flow]
  F -- "responds at once" --> A
  F -- "HTTP: 2 searches" --> CT[crt.sh]
  F -- "copy template" --> X[(Excel file in OneDrive)]
  F -- "Run script: Plan" --> X
  F -- "HTTP: 1 certificate per CA" --> CT
  F -- "Run script: Report" --> X
  F -- "share link + Teams message" --> U
```

The flow answers the agent straight away and carries on in the background (agent flows must answer
within 100 seconds; a large domain takes longer). The results arrive as a Teams message from the
Workflows app (Flow bot) with a link to the Excel file.

## 1. Prerequisites

| Need | Why |
|---|---|
| Copilot Studio access in a Power Platform environment | Builds the agent and the agent flow. A Microsoft 365 Copilot licence lets you build agents for Microsoft 365 Copilot. |
| Connectors allowed by your data policy (DLP): **HTTP**, **OneDrive for Business**, **Excel Online (Business)**, **Microsoft Teams** | HTTP calls crt.sh; the others hold and share the file and send the message. HTTP is a premium connector: agent flows run under the Copilot Studio plan, and runs triggered by a user with a Microsoft 365 Copilot licence through the agent are included in that licence. Others consume Copilot Credits. |
| Office Scripts enabled for the tenant (Microsoft 365 admin center > Settings > Org settings > Office Scripts), including use in Power Automate | Builds the Excel file. |
| A OneDrive for Business for the account that owns the flow | Holds the template, the scripts and the result files. A service account is better than a person's account, because results are stored and shared from it. |

## 2. Put the template and the scripts in OneDrive

Sign in to Microsoft 365 as the account that will own the flow.

1. In OneDrive, create a folder `P256 Checks` and, inside it, a folder `Results`.
2. Upload `ct-only/template/P256-CT-Template.xlsx` to `P256 Checks`.
3. Open the template in **Excel for the web**. Select **Automate > New Script**.
4. Delete the sample code, paste the whole of `ct-only/office-scripts/P256-CT-Plan.ts`, rename the script
   (click its name) to **P256 CT - Plan**, and select **Save script**.
5. Again **Automate > New Script**: paste `ct-only/office-scripts/P256-CT-Report.ts`, rename it to
   **P256 CT - Report**, and save.
6. Close the template without making other changes. (Scripts are stored in OneDrive under
   `Documents/Office Scripts`; the template stays blank.)

## 3. Create the agent

1. Go to <https://copilotstudio.microsoft.com>, select **Create > New agent > Skip to configure**.
2. Fill in **Name**, **Description** and **Instructions** from `copilot-studio/agent-ct-only.md`, then
   **Create**.
3. Keep generative orchestration on and **Authenticate with Microsoft** (Settings), so
   `System.User.Email` is available.

## 4. Build the agent flow

In the agent, select **Tools > Add a tool > New tool > Agent flow**. The designer opens with the trigger
**When an agent calls the flow** and the action **Respond to the agent**. Build the steps below in this
order. Action names matter, because the expressions refer to them: rename each action (**...** > Rename)
exactly as shown in **bold**.

Tip: where a value below is an *expression*, select the field, choose **fx** (Insert expression), paste it
and select **Add**.

**a. Trigger: When an agent calls the flow.** Add two inputs:
- Text: `Domain`, description *The registered domain to search, for example example.com*
- Text: `RequestedBy`, description *Email of the person asking*

**b. Initialize variable**, rename **Init domain**: Name `domain`, Type String, Value (expression):
```
toLower(trim(triggerBody()?['text']))
```
(`text` is the first text input, `Domain`. If the designer named it differently, pick **Domain** from
the dynamic content list inside `toLower(trim(...))` instead.)

**c. Initialize variable**, rename **Init samples**: Name `samples`, Type Array, Value `[]`.

**d. Respond to the agent** (move it here, directly after the variables). Add a text output `message`:
```
Started a CT-only P-256 check for @{variables('domain')}. The Excel results will arrive as a Teams message from the Workflows app, usually within 10 minutes.
```
In its **Settings**, keep **Asynchronous response** off.

**e. HTTP**, rename **Search subdomains**: Method GET, URI:
```
https://crt.sh/?q=%25.@{variables('domain')}&output=json&exclude=expired&deduplicate=Y
```
Settings: **Action timeout** `PT5M`; **Retry policy** Exponential interval, Count `3`, Interval `PT20S`.

**f. HTTP**, rename **Search domain**: as above with URI
```
https://crt.sh/?q=@{variables('domain')}&output=json&exclude=expired&deduplicate=Y
```
Settings: same timeout and retries. **Configure run after**: tick *is successful*, *has failed* and
*has timed out* for **Search subdomains** (a failed search must not stop the flow; it becomes a
NOT CHECKED row).

**g. OneDrive for Business > Copy file using path**, rename **Copy template**:
- File Path: `/P256 Checks/P256-CT-Template.xlsx`
- Destination File Path (expression in the middle):
  `/P256 Checks/Results/P256-CT_@{variables('domain')}_@{formatDateTime(utcNow(),'yyyy-MM-dd_HHmm')}.xlsx`
- Overwrite: Yes
- **Configure run after**: *is successful*, *has failed*, *has timed out* for **Search domain**.

**h. Excel Online (Business) > Run script**, rename **Plan**:
- Location: OneDrive for Business; Document Library: OneDrive
- File (expression): `body('Copy_template')?['Id']`
- Script: **P256 CT - Plan**
- domain: `variables('domain')` (expression)
- subdomainsJson (expression): `if(empty(body('Search_subdomains')), '', string(body('Search_subdomains')))`
- apexJson (expression): `if(empty(body('Search_domain')), '', string(body('Search_domain')))`

**i. Apply to each**, rename **For each CA**: select output (expression)
`outputs('Plan')?['body/result']`. Settings: **Concurrency control** off (one at a time, to be gentle
with crt.sh). Inside it:

  1. **HTTP**, rename **Get sample**: Method GET, URI
     `https://crt.sh/?d=@{items('For_each_CA')?['crtshId']}`.
     Settings: Action timeout `PT2M`; Retry policy Exponential, Count `3`, Interval `PT15S`.
  2. **Append to array variable**: Name `samples`, Value (expression):
     ```
     addProperty(addProperty(addProperty(json('{}'), 'caId', items('For_each_CA')?['caId']), 'crtshId', items('For_each_CA')?['crtshId']), 'body', if(empty(body('Get_sample')), '', string(body('Get_sample'))))
     ```
     **Configure run after**: *is successful*, *has failed*, *has timed out* for **Get sample**.

**j. Excel Online (Business) > Run script**, rename **Report** (after the loop, not inside it):
- Location, Document Library: as in **Plan**; File (expression): `body('Copy_template')?['Id']`
- Script: **P256 CT - Report**
- samplesJson (expression): `string(variables('samples'))`
- requestedBy: **RequestedBy** (dynamic content from the trigger)
- p256CaNames: `WE1`

**k. OneDrive for Business > Create share link**, rename **Share link**:
- File (expression): `body('Copy_template')?['Id']`; Link type: View; Link scope: Organization.

**l. Microsoft Teams > Post message in a chat or channel**, rename **Send results**:
- Post as: Flow bot; Post in: Chat with Flow bot; Recipient: **RequestedBy** (dynamic content)
- Message:
  ```
  @{outputs('Report')?['body/result/message']}
  FIX NEEDED: @{outputs('Report')?['body/result/fixNeededNames']}
  Excel results (filter the Results table by status, issuing CA or expiry): @{body('Share_link')?['link/webUrl']}
  ```

**m. (Recommended) error message.** Add a second **Post message in a chat or channel** after **Send
results**, rename **Send failure**, same recipient, message
`The P-256 check for @{variables('domain')} did not finish. Ask the agent to run it again later.`, and
**Configure run after**: tick only *has failed* and *has timed out* for **Send results**. (If **Report**
or an earlier action fails, **Send results** is skipped, so also tick *is skipped*.)

Select **Save draft**, then **Publish**. In the flow's **Overview**, give it the name
**Check domain in CT logs** and the description:
*Searches the Certificate Transparency logs for every unexpired public certificate for one domain and its
subdomains, checks whether each issuing CA has a P-256 key, and sends the user a Teams message with a
link to a filterable Excel file. Takes one registered domain.*

## 5. Add the flow to the agent

1. Back in the agent, **Tools > Add a tool**, select **Check domain in CT logs** (under Flows), **Add and
   configure**.
2. Inputs: **Domain** dynamically filled by AI; **RequestedBy**: custom value `System.User.Email`.
3. Save. Add the suggested prompts from `agent-ct-only.md` on the Overview page.

## 6. Test and publish

1. In the **Test** pane: `Check example.com`. The agent answers at once; within a few minutes the Flow
   bot sends you a Teams message with the summary and a link.
2. Open the file: a **Results** table with filter buttons (worst first), **Summary** and **About**.
3. Check the flow run history in Copilot Studio (**Flows > Check domain in CT logs > Run history**) if
   nothing arrives.
4. Publish to **Teams and Microsoft 365 Copilot** as in INSTALL-AZURE.md step 7.

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| Agent says something went wrong when starting | **Respond to the agent** must come before the HTTP actions and have **Asynchronous response** off. |
| `Run script` cannot find the scripts | The scripts must be saved by the same account as the Excel Online connection in the flow. |
| Plan fails with a payload or size error | Very large domains (thousands of certificates) can exceed what Run script accepts. Check subdomains separately (for example `shop.example.com`) or use the full edition. |
| Every row NOT CHECKED | crt.sh did not answer. Run it again later. |
| Many CHECK BY HAND rows | crt.sh refused the certificate downloads (it limits request rates). Run it again later. |
| No Teams message | Check that the Microsoft Teams connector is allowed and `RequestedBy` holds the user's email (custom value `System.User.Email`). |
| Results folder fills up | Results are kept until deleted. Add a OneDrive retention rule, or a scheduled flow that deletes files older than 30 days from `/P256 Checks/Results`. |

## 8. How it decides (same rules as the bash script, CT data only)

| Status | When |
|---|---|
| FIX NEEDED | The sample certificate's signature was made with a P-256 key (ECDSA values of 32 bytes or less), or no sample could be downloaded and the CA's name is a known P-256 issuing CA (`p256CaNames`, default `WE1`). |
| CHECK BY HAND | No sample could be downloaded and the CA is not known by name. |
| NOT CHECKED | The crt.sh search for `*.domain` or `domain` failed: those names are missing. |
| OK | The issuing CA's key is P-384, P-521 or RSA. The root is not checked in this edition. |

One row per name and issuing CA, using the newest certificate from that CA; wildcard names are listed as
they appear in the certificates.
