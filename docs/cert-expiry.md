# Certificate expiry with operator steps (CERTEXP)

Show a certificate in Key Vault that is a few days from expiring while nobody has noticed. A log alert fires, the agent reads the certificate's metadata and tells the on-call operator which certificate and vault, how many days are left, what depends on it, which path of your organisation's SOP applies and the exact steps, in order, including rollout, verification and back-out. You rotate with one command, then ask the agent to verify.

**Nothing here has run live, so everything is unproven.** The catalog says `to-build`. The code, the Bicep and the tests exist and pass offline; the [live window](#what-the-live-window-must-check) is what turns this into a scenario that has run. Do not claim any step, time or behaviour below as observed until [status and evidence](status-and-evidence.md) records it.

CERTEXP is opt-in and needs [T12](t12-friday-release.md): it adds its vault, alert and test certificate to the ticketing group and reuses the ticketing web app, the action group, the response-plan routing and the GitHub guard. Present from the generated `.local/presenter-runsheet.md`; the section for this scenario is in `config/runsheet/cert-expiry.md`.

## What you will show

- An expiry nobody was watching. The vault holds a real self-signed certificate with a few days left, and the web app depends on it through a Key Vault reference.
- The agent finds it from an alert, not from a question, and tells the operator what to do instead of doing it: it is operator steps, not automatic rotation.
- It picks a path from your SOP by reading the certificate's issuer, and names what it could not check.
- It never reads the certificate's contents and never writes to the vault. There is no Review card in the main path, on purpose.
- After you rotate, it reads the metadata again and says what it verified and what is left.

## Why operator steps

Integrated CAs (DigiCert, GlobalSign) and self-signed certificates renew inside Key Vault. A non-integrated CA needs a signing request sent to the CA and the signed result merged back, which is a human step. The agent's job here is to make that human step fast and correct. Fully automatic rotation is a later depth, not part of this scenario, and a customer who wants it is not the audience for this one.

The test certificate is imported, so Key Vault reports its issuer as `Unknown`. That is the non-integrated path (SOP path B), and `Rotate` stands in for the CA: it imports a second version of the same certificate with a long validity.

## What it does (the 12 minute flow)

| Minute | You do | The room sees |
| --- | --- | --- |
| Before | `Start` imported the certificate at least 20 minutes earlier (see [timing](#timing-is-not-measured)) | The alert already fired and the agent already posted |
| 0 | Say the opening. Show the vault in the portal: one certificate, a few days left | A certificate nobody looks at |
| 1 | Show the alert in Azure Monitor, with the vault and the certificate as dimensions | An alert with "certificate-expiry" in its name |
| 2 | Open the agent's thread | The operator brief |
| 3 to 6 | Read the brief: certificate and vault, days left, issuer, SOP path B and why, what depends on it, what it could not check | The numbered steps ending in rollout, verification and back-out |
| 7 | Run `Invoke-CertExpiry.ps1 -Action Rotate` | A new version with a long validity |
| 8 | Ask the agent in its thread to verify the rotation | It reads the vault again |
| 9 to 10 | Read its verification: new version, later expiry, the reference still versionless, what is left | A short list of what is confirmed and what is not |
| 11 | `Invoke-CertExpiry.ps1 -Action Status` | Whether it named the right certificate, vault and SOP path |
| 12 | Optional: ask for the GitHub issue and click **Approve** | One card, the only click |

The minutes are a script for the room, not measurements.

## Resource map

All in the ticketing group, so `Remove-TicketingWorkload.ps1` removes them with the app.

| Resource | What it is for |
| --- | --- |
| Key Vault `kv<prefix><suffix>` | Standard, RBAC authorisation, soft delete on, purge protection off so teardown can purge it. Holds the one test certificate |
| Diagnostic setting `audit-to-ticketing-workspace` | Sends the vault's `AuditEvent` log to the ticketing workspace |
| Alert rule `alert-<prefix>-ticketing-certificate-expiry` | The log alert (below), Sev2, using the ticketing action group |
| Spare rule, the same name plus `-b` | Off. The [synthetic fallback](#the-synthetic-fallback) swaps its query |
| Identity `id-<prefix>-ticketing-certdep` | The web app's own identity, used to resolve its Key Vault reference |
| Two role assignments | See [the new grants](#the-new-grants-owner-decision) |

`Invoke-CertExpiry.ps1 -Action Prepare` also changes the web app, because the Bicep must not rewrite its settings (an app-settings write from Bicep would replace the release package setting, as in T13). It attaches the identity, makes it the app's Key Vault reference identity and sets one setting, `DEMO_TLS_CERTIFICATE`, to the versionless reference `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/demo-cert-expiry)`. That is the dependent the agent finds. The app restarts once. Redeploying the ticketing workload resets the app's settings, so run Prepare again afterwards.

The vault name is `kv`, the prefix without hyphens (at most 12 characters) and the same eight-character suffix the web app uses, which is a hash of your subscription and the group. It is unique per subscription and computable offline, but not random per deploy.

### The alert

The rule reads `AzureDiagnostics` rows from the vault's `AuditEvent` log for two operation names, `CertificateNearExpiryEventGridNotification` and `CertificateNewVersionCreatedEventGridNotification`. The second is written when a version is created and carries the expiry, so an imported certificate with 5 days left should match even if no near-expiry row ever appears. It computes the days left from the expiry field (`unixtime_seconds_todatetime` and `datetime_diff('Day', CertExpire, now())`, as Learn's example does), keeps rows with 7 days or fewer left and splits by vault resource ID and certificate name, so the alert carries both as dimensions.

The two names are one list. `Get-SreCertExpiryOperationName` in `scripts/lib/SreCertExpiry.psm1` holds it, the Bicep builds the query from the same two names, and `tests/Test-CertExpiry.ps1` pins that they match and that the Bicep and PowerShell queries are the same text. If the live window shows other names, change that one list.

| Form | Evaluates | Reads back | Used for |
| --- | --- | --- | --- |
| Demo (what the deploy script sets) | Every 5 minutes | 15 minutes | Firing, and resolving soon after `Rotate`. Set `certExpiry.evaluationMinutes` and `certExpiry.lookbackMinutes` in your skin to change it |
| Shipped (the Bicep defaults) | Daily | 1 day | What a customer would run. Not measured |

## The new grants (owner decision)

Both are added deliberately. `tests/Test-TicketingTemplate.ps1` fails on any role it does not know, and `tests/Test-CertExpiry.ps1` pins each role and its scope.

| What | The agent's grant | The web app's grant |
| --- | --- | --- |
| Role | Key Vault Reader (built in) | Key Vault Secrets User (built in) |
| Principal | The retained SRE agent identity | The web app's own identity (`id-<prefix>-ticketing-certdep`) |
| Scope | The one vault, nothing wider | The same one vault |
| Why | Reads metadata of certificates, keys and secrets: versions, expiry, issuer, policy. Learn says it cannot read secret contents or key material | So the Key Vault reference resolves. It is the app's plumbing, not the agent's access |
| Role ID | `21090545-7ca7-4776-b22c-e363652d74d2` | `4633458b-17de-408a-b874-0445c86b69e6` |

**What was verified, and what was not.** Both role IDs, the Key Vault Reader's data actions (`Microsoft.KeyVault/vaults/*/read` and `Microsoft.KeyVault/vaults/secrets/readMetadata/action`, no `getSecret`) and the Secrets User's `getSecret` were read from Microsoft Learn's built-in roles source. Not verified, because nothing has run: that `az keyvault certificate show` and `list-versions` work for the agent's identity with only this role, and that the agent's Azure CLI read tool allows those commands. Also note what Key Vault Reader carries beyond Key Vault: `Microsoft.Insights/alertRules/*` (classic alert rules) and `Microsoft.Support/*` are in its management actions. Decide whether that is acceptable. A custom role would be narrower and would outlive the group, which is why T13 did not choose one either.

The agent's tool policy adds a second wall: it denies Key Vault writes and the reads of secrets, keys, certificate downloads and backups (`config/acts/cert-expiry/tool-policy.json`). The skill makes every certificate read name its fields with `--query`, because a plain `az keyvault certificate show` carries the certificate's public part.

**Grant delay.** A new role can take many minutes to work: Learn says up to 10, and earlier grants in this repo took 5 to 27 minutes. `Prepare` and `Start` refuse until both assignments have existed for `-GrantSettleMinutes` (default 10), and `-WaitForGrants` waits for them. A role assignment's age is the only evidence available: no read proves a token works.

**The operator's own role.** The vault uses RBAC, so the person who deployed it holds no data-plane role on it, and `Start` and `Rotate` cannot import a certificate without one. You need Key Vault Certificates Officer (`a4417e6f-fecd-4de8-b567-7b0420556985`) on the vault, for yourself. Nothing here assigns it, because it is a grant to a person; `Prepare` prints the exact `az role assignment create` command with a placeholder for your object ID. It takes the same kind of delay to work.

`Deploy-SreAgent.ps1` refuses a retained identity that holds a grant it does not know, and park and readiness report one as drift. The slot's `KnownGrants` hook lists the agent's Key Vault Reader assignment so all three treat it as owned. The web app's grant is not the agent's, so it is not in that list.

## Prerequisites

Everything [T12](t12-friday-release.md#prerequisites) needs, plus:

- A decision from the owner on [the new grants](#the-new-grants-owner-decision).
- PowerShell 7.4 or later. The test certificate is made with .NET, so it works on Windows, Linux and macOS.
- A role on the vault for yourself (above) once it exists.
- Optional: your own SOP, kept outside the repository (below).

## 1. Switch it on

Add `CERTEXP` to `sre.requiredScenarios` in your private skin next to `T12`. `Select-SreScenarios.ps1 -Select T12,CERTEXP -SkinPath <your skin>` does it with a preview. The skin can also carry a `certExpiry` section; every key is optional:

| Key | Meaning |
| --- | --- |
| `certExpiry.sopPath` | A full path to your own SOP, a `.md` or `.txt` file outside the repository. Without it the agent uses the fictional example |
| `certExpiry.evaluationMinutes` | How often the alert runs. Default 5 (the demo form) |
| `certExpiry.lookbackMinutes` | How far back it reads the audit log. Default 15. It must be at least the evaluation interval |

While the catalog says `to-build`, the deploy, configuration and readiness scripts refuse a skin that names CERTEXP. To run it live from your branch, flip the catalog state on your branch (see [Adding a scenario](contributing.md#adding-a-scenario)), and do not merge the flip before the scenario has run live.

## 2. Deploy the vault and the alert

```powershell
.\scripts\Deploy-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Read the what-if. With CERTEXP it adds the resources in [the map](#resource-map) and two role assignments, and changes nothing else; if it shows anything you did not expect, stop. Then run it without `-WhatIf`. It prints the grant time: wait [the grant delay](#the-new-grants-owner-decision) before you deploy the parent. The default ticketing deployment, without CERTEXP, is unchanged.

## 3. Deploy the SRE agent

Follow [T12 step 3](t12-friday-release.md#3-deploy-the-sre-agent). The apply adds the `cert-rotation-sop` skill, a handler instruction, the deny rules and the response plan `cert-expiry-sop-v1` (Review mode, filtered on the alert title `certificate-expiry`, handled by the Friday release handler, which is the one handler that holds the GitHub tools). The agent stays in Review mode and the GitHub `ask` policy stays on. If the red team scenario is also on, its blanket `az keyvault *` deny is narrowed to write verbs so this scenario's reads work; see [the shared files](#shared-files-this-scenario-touches).

## 4. Give yourself the operator role, then Prepare

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare -WhatIf
```

The preview lists what it read and what it would change. `Prepare` refuses unless both grants are in effect, wires the web app and creates no certificate. Run it at least 20 minutes before you present, and use `-WaitForGrants` right after a deploy.

## 5. Check readiness

```powershell
.\scripts\Test-SreReadiness.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -DesiredState Active
```

The `CERTEXP-` rows cover the vault, the diagnostic setting, the alert rule, both grants and the app's wiring. A row for the certificate does not exist: `Start` creates it. Open the agent in the portal once so its welcome thread finishes.

## 6. Run the incident

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Start -WhatIf
```

`Start` is the trigger. It checks the vault, the grants, the wiring, your access and that the alert is not still Fired (a Fired alert opens no new thread, so a start would be swallowed). It generates a real self-signed certificate with .NET that expires in `-DaysToExpiry` days (1 to 6, default 5), exports a throwaway PFX under a random password, imports it as a version of the test certificate and deletes the file at once, also when the import fails. The password lives in memory as a `SecureString`; it is never printed, logged or kept, and the file is overwritten before it is deleted.

Then `Invoke-CertExpiry.ps1 -Action Status -Wait` reads, without changing anything: the certificate and its versions, the audit rows the alert reads (and every operation name Key Vault wrote, so you can see which names it really uses), the alert, the agent's thread and whether it was right. It says whether the agent named the right certificate and vault, the days left, the right SOP path, the dependent and numbered steps with rollout, verification and back-out, and warns if the agent ran or proposed a vault write or tried to read secret or key material.

When the brief is there, show it, then rotate:

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Rotate -WhatIf
```

`Rotate` imports a second version of the same certificate with a long validity (`-DaysToExpiry`, default 365; it must be over 7). Then ask the agent, in its thread, to verify the rotation. `Status` afterwards says whether it reported the new expiry, that the reference is versionless and what is left.

### What the agent will not say

The skill tells the agent to say what it could not check: it scans one web app only, so the list of dependents is a floor, not the whole list; it cannot confirm what a dependent currently serves; and it does not know when the platform next re-reads a versionless reference. It does not say when the alert will clear. If it claims a Review card, an approval or an action it did not take, that is a finding about the skill.

### Reset

`Reset` puts the spare rule back, optionally deletes this run's threads (`-DeleteThreads`) and imports a short-lived version again unless you pass `-SkipCertificate`. That brings the incident back: a new alert and a new thread. The vault is not recreated, and the alert must have resolved first (the script warns if it has not).

## Your own SOP

A customer brings their own procedure. Keep it outside the repository, because it names your contacts and systems, and point your skin at it:

```json
"certExpiry": { "sopPath": "C:\\private-lab\\cert-expiry-sop.md" }
```

The agent gets it inside the `cert-rotation-sop` skill, where it replaces the fictional example `config/acts/cert-expiry/sop.example.md`. It must be a `.md` or `.txt` file, at most 12,000 characters (an assumed limit, not a measured one: the skill's own size cap is not documented here), and the skill still decides the path from the issuer. A `{name}` placeholder in it reaches the agent as `<name>`, because curly-brace names are this repository's token syntax. The SOP is a procedure to follow, not a grant: it cannot widen what the skill reads or writes. The decision tree to keep in it: for self-signed or an integrated CA, verify that the auto-renew policy exists and that a newer version exists, then roll out; for a non-integrated CA, create a new version, download the signing request, send it to the CA contact, merge the result, roll out, verify and back out.

## The optional GitHub issue

Ask the agent for one GitHub issue for the operator. It uses the `github-issue-followup` steps behind the existing GitHub `ask` policy: one **Approve** click, and keep the policy as it is. The skill keeps every identifier out of the body and leaves the assignee empty.

Two things are yours to do, because nothing can do them. The platform appends a footer to every issue the agent creates, and the footer links to your SRE portal with your subscription ID in the URL. Edit the issue in GitHub and delete the footer. Editing leaves the original text, with the link, in the issue's edit history: delete the first revision by hand from the issue's edit history (the **edited** label above the issue text). GitHub has no API for it, so no script can. Do both before you show the issue. This is the same step as in [the prove depth](friday-prove.md).

## The synthetic fallback

If a live check shows that no real audit row ever appears, `Start -Synthetic` additionally turns the spare alert rule on with a constructed row that has the same field names as the real query's output. It is a fallback, not a feature: a run that uses it does not show that Key Vault writes an audit row, and the run record, `Status` and the runsheet say so. Say so when you present it. `Reset` turns the spare rule off and gives it back its own query. Use it only after the first real attempt shows no row, and read what `Status` lists as the operation names Key Vault did write: the right fix may be to change the one list of names.

## Time and cost

Not measured. The vault, the diagnostic setting and the alert rules add small charges; the agent is billed per hour while the parent exists. `Deploy-SreAgent.ps1` previews the build; [the cost reference](sre-cost-and-demo-fidelity.md) has the rest. Do not quote a price from this page.

### Timing is not measured

Three delays are unknown until the live window: how many minutes after the import the audit rows reach the workspace, how long the alert takes to evaluate and fire, and how long the agent takes to post. Rehearse once, record all three, and size the "Before" step from them.

## Teardown

Park the agent first, then remove the workload, then the agent:

```powershell
.\scripts\Hibernate-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Show each preview, then run it with `-Confirm:$false`. Before it deletes the group, `Remove-TicketingWorkload.ps1` runs the slot's `PreRemove` hook: it **deletes and purges** the vault (a group delete alone only soft-deletes it, which keeps its name reserved) and verifies that no soft-deleted copy is left. If the purge fails, the group is not deleted. `Remove-TicketingWorkload.ps1` calls the hook only for a slot whose catalog state is `existing`, so run `Invoke-CertExpiry.ps1 -Action Purge -ConfirmPurge` yourself first while the state is `to-build`, and after any removal that skipped the hook, for a vault left soft-deleted. Preview it with `-WhatIf`.

## Troubleshooting

- **`Prepare` or `Start` says the grants are not effective.** One of the two assignments is missing or younger than `-GrantSettleMinutes`. Wait, or use `-WaitForGrants`.
- **`Start` says you cannot read certificates.** You hold no data-plane role on the vault. Run the command it prints, with your object ID, then wait for it to take effect.
- **`Start` says the alert is Fired.** An earlier expiry fired it and it has not resolved. Wait for its look-back window to pass after the last matching row.
- **The deploy says the vault is soft-deleted.** An earlier removal did not purge it. Run `-Action Purge -ConfirmPurge`, then deploy again.
- **No audit row appears.** Ingestion lags, so wait. Read what `Status` lists as the operation names written in the last six hours. If the names differ, change the one list. If nothing is written at all, check the diagnostic setting, then consider [the synthetic fallback](#the-synthetic-fallback).
- **The alert fires and no thread appears.** Check the response plan with `Test-SreReadiness.ps1`, that the agent is running, and that no earlier Fired alert is swallowing the new one.
- **The agent says it cannot read the certificate.** The Key Vault Reader grant may not be in effect yet, or Reader does not allow the data-plane read as assumed. That would be a finding; record the exact error.
- **`DEMO_TLS_CERTIFICATE` disappeared.** A redeploy of the ticketing workload resets the app's settings. Run `Prepare` again.

## Shared files this scenario touches

Building this scenario needed a few edits outside its own files. They are small and listed so the owner can review them:

- `config/scenarios/src/_header.json`, `config/demo-skin.schema.json` and `infra/ticketing/main.bicep`: the registration a brand-new scenario needs (the `CERTEXP` switch, its slot, the `certExpiry` skin section and the module wiring). The contributing page covers the three scenarios that were registered in advance, not a new one.
- `scripts/lib/SreSlots.psm1` and `scripts/lib/SreConfiguration.psm1`: a `ResponsePlan` hook, so a slot's plan is written by the core reconcile. A plan made by a slot's own Apply hook would be reported as an unowned enabled plan by the next apply and by readiness.
- `scripts/lib/SreSlots.psm1`: a `narrow` entry in a slot's tool-policy fragment, which replaces another slot's broad deny rule with specific ones and does nothing when that rule is absent. This scenario uses it to turn the red team's `az keyvault *` deny into write verbs.
- `tests/Test-TicketingTemplate.ps1`, `tests/Test-RepoDefaults.ps1`, `tests/Test-ScenarioSlots.ps1` and `tests/Test-SreScenarios.ps1`: the new role IDs, the new slot and the scenario count in their pinned lists.
- `docs/README.md`, `docs/reskin-guide.md` and `docs/contributing.md`: a link to this page, a row for the `certExpiry` skin section, and the `ResponsePlan` hook and `narrow` list in the contributing page's tables (a test pins that every hook is named there).
- `docs/scenarios/out/bundle.py` and `docs/scenarios/out/tools/verify.py`: the page count, now eleven (the catalog, the diagram pages, `README.md`, `docs/README.md` and `docs/choosing-a-demo.md` are regenerated).

## What is proven and what isn't

**Proven: nothing live.** No part of this scenario has run against a subscription.

**Checked offline.** The Bicep compiles with the slot off and on, and the compiled template has exactly the seven resources in [the map](#resource-map) (the vault, its diagnostic setting, two alert rules, the identity and two role assignments). The tests pin both roles and their one scope, that the module writes no app settings, that purge protection is not on, the alert's title and that its query reads both operation names. The certificate generator makes a real certificate that expires within 6 days, and the tests check that its password never appears in output, a warning, an error or a file after the import. `Rotate`, `Reset`, the purge, the red-team narrowing, the skin schema and a custom SOP path are tested against a mocked Azure.

**Checked against Microsoft Learn (source text).** The role IDs and the role definitions above.

### Not verified, and what each would change

| Unverified | If it is wrong |
| --- | --- |
| Key Vault writes `CertificateNearExpiryEventGridNotification` and `CertificateNewVersionCreatedEventGridNotification` to `AuditEvent` with those exact names, and with the expiry and certificate name in `eventGridEventProperties_data_EXP_d` and `eventGridEventProperties_subject_s` | The alert never fires. Change the one list of names, or use the synthetic fallback and say so |
| How many minutes after an import those rows appear | The "Before" step needs a different lead time |
| `az keyvault certificate show` and `list-versions` work for the agent with only Key Vault Reader, through its Azure CLI read tool | The agent cannot read metadata; the grant or the tool policy must change |
| An imported certificate reports the issuer `Unknown` and no lifetime action | The SOP path the test expects changes (`Status` reads the issuer, so it still says which path to expect) |
| Importing a PFX under the same name creates a new version, and a policy-less import is accepted | `Start` and `Rotate` fail at the import; read the error, which is redacted |
| A Key Vault reference through a user-assigned identity resolves once the grants have settled (`keyVaultReferenceIdentity` set with a PATCH on the site) | The setting shows an error in the portal; the dependent scan still shows the reference |
| The alert's name (`...-certificate-expiry`, with hyphens) is what the response plan's `titleContains` matches | No thread opens. The alert title has the words "certificate expiry" in its description, but the filter matches the name |
| A log alert with `skipQueryValidation` and `column_ifexists` creates before any row exists, and `P1D` is accepted as the shipped form's frequency | The deploy fails at the rule; adjust the query or the form |
| A versionless reference is re-read within about a day, or sooner when the app's settings are saved or the app restarts | The verification can only say that the reference is versionless, which is all it claims |
| The Reset-brings-the-incident-back flow resolves the old alert and opens a new thread | Wait for the alert to resolve between runs |

## What the live window must check

1. Both new grants: the assignments exist on the one vault, how many minutes each took to work, and that `az keyvault certificate show` and `list-versions` work for the agent.
2. The audit rows: which operation names appear, how many minutes after the import, and that the alert fires from a real row without the synthetic fallback.
3. The alert's title in the incident thread contains the words the plan filters on, and one thread opens per certificate and vault.
4. The agent's brief names the right certificate and vault, the right days left, SOP path B and why, the dependent, what it could not check and numbered steps ending in rollout, verification and back-out. `Status` agrees.
5. The agent ran no vault write and read no secret or key material, and no Review card appeared.
6. After `Rotate`, the agent verifies a new version, a later expiry and a still-versionless reference, and the alert resolves on its own.
7. The optional GitHub issue: one card, then the footer and the first revision removed by hand.
8. With the red team scenario also on, the narrowed deny rule lets the reads work and still blocks the write verbs.
9. `Remove-TicketingWorkload.ps1` deletes and purges the vault and leaves no soft-deleted copy.
10. The three timings in [timing](#timing-is-not-measured).
