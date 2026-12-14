# Certificate expiry with operator steps (CERTEXP)

Show a certificate in Key Vault that is a few days from expiring while nobody has noticed. A log alert fires, the agent tries to read the certificate's metadata and tells the on-call operator which certificate and vault, how many days are left, what depends on it, which path of your organisation's SOP applies and the exact steps, in order, including rollout, verification and back-out. You rotate with one command, then ask the agent to verify.

**Tested live in synthetic mode; real mode is not tested.** The catalog says `existing`. The alert fired, the agent produced the runbook from your SOP without a card or a write, the rotate step cleared the alert and `Reset` left the rule clean; [what is proven](#what-is-proven-and-what-isnt) has the numbers. The agent's own Azure CLI read tool refused every `az keyvault` command in that run (Unsupported subcommands: keyvault), so the agent could not read the certificate or the vault and said so. Expect that answer in real mode too until the platform changes. Do not claim that the agent reads certificate metadata.

**In some tenants this runs in synthetic mode.** An Azure policy in the tenant used for the live test forces every new Key Vault to public network access Disabled, so neither your machine nor the agent's Azure CLI can reach the vault's data plane. There the input to the alert is a constructed row, not a real certificate, and everything else is real. [Modes](#modes-real-and-synthetic) says what is which, and real mode is not tested because it needs a reachable vault.

CERTEXP is opt-in and needs [T12](t12-friday-release.md): it adds its vault, alert and test certificate to the ticketing group and reuses the ticketing web app, the action group, the response-plan routing and the GitHub guard. Present from the generated `.local/presenter-runsheet.md`; the section for this scenario is in `config/runsheet/cert-expiry.md`.

## What you will show

- An expiry nobody was watching. In real mode the vault holds a real self-signed certificate with a few days left; in synthetic mode (a tenant that keeps the vault unreachable) the alert's input is a constructed row and the vault holds none. Either way the web app depends on the certificate through a Key Vault reference.
- The agent finds it from an alert, not from a question, and tells the operator what to do instead of doing it: it is operator steps, not automatic rotation.
- It picks a path from your SOP by reading the certificate's issuer where it can, offers both paths where it cannot, and names what it could not check.
- It never reads the certificate's contents and never writes to the vault. There is no Review card in the main path, on purpose.
- After you rotate, it re-checks what it can and says what it verified and what is left. The verification message was not tested live.

## Why operator steps

Integrated CAs (DigiCert, GlobalSign) and self-signed certificates renew inside Key Vault. A non-integrated CA needs a signing request sent to the CA and the signed result merged back, which is a human step. The agent's job here is to make that human step fast and correct. Fully automatic rotation is a later depth, not part of this scenario, and a customer who wants it is not the audience for this one.

The test certificate is imported, so Key Vault reports its issuer as `Unknown`. That is the non-integrated path (SOP path B), and `Rotate` stands in for the CA: it imports a second version of the same certificate with a long validity.

## Modes: real and synthetic

Which mode a run uses is chosen by `certExpiry.mode` in your skin (or `-Mode` on the runner): `auto` (the default), `real` or `synthetic`. Every action prints the mode and why.

`auto` reads the vault's `publicNetworkAccess` after the deploy created it. If it is `Disabled` the mode is synthetic, and no data-plane call is made to find out. Otherwise it makes one harmless data-plane read (a certificate list) from your machine: if that gets through, or is refused only for a missing role (which still proves the network path), the mode is real; if the network blocks it, or it fails some other way, the mode is synthetic. The probe tests your machine only. The agent's own Azure CLI is not tested from here, so a real run can still hit a vault the agent cannot reach, and its read tool refused Key Vault in the live test anyway: the skill copes with both (below).

**Why this exists.** In the tenant of the first live spike a policy forces every new vault to `publicNetworkAccess` Disabled. Enabling it with the CLI and with an ARM PATCH was accepted and the setting stayed Disabled; an existing vault in that estate behaved the same. Then `az keyvault certificate import` failed with `ForbiddenByConnection` and the agent could not read certificate metadata either. The control plane still worked: `AzureDiagnostics` rows (`VaultGet`, `VaultPut`) reached the workspace about five minutes after the vault was created. A data-plane call that the network blocked left no audit row.

| | Real mode | Synthetic mode |
| --- | --- | --- |
| Needs | A vault whose data plane you and the agent can reach | Nothing from the vault |
| The input to the alert | A real certificate you import, and the audit row Key Vault writes for it | A constructed row, labelled synthetic demo input |
| `Start` | Imports a certificate that expires in 5 days | Turns the spare alert rule on with a row about 5 days from expiry, worked out each time the rule evaluates, so it fires on its schedule |
| `Rotate` | Imports a second version that expires in 365 days | Moves the constructed expiry 365 days ahead, so the alert resolves at its next evaluation. The rule stays on until `Reset` |
| `Reset` | Puts the spare rule back and imports a short-lived version again | Turns the spare rule off and gives it back its own query. Run `Start` to bring the incident back |
| Vault data-plane calls | Imports and metadata reads | None |

**What is real in synthetic mode:** the alert rule and its schedule, the response plan, the agent's thread, the SOP skill, the runbook it hands the operator, the dependents scan of the web app's settings (it reads the control plane), the verification step as far as the agent can do it, and the optional GitHub issue behind the `ask` policy. **What is synthetic:** the one input row: no certificate exists, and the alert says so in its description (synthetic demo input), in its query and in the run record. Say so when you present it.

**What the agent does in synthetic mode.** It cannot read a certificate, so the skill makes it say that plainly: it could not verify the issuer or the versions because the vault is not reachable from the agent, and it names the alert as synthetic demo input. It takes the issuer type from the certificate inventory in your SOP (the shipped example has a table), says where it took it from and that it is not verified, or asks the operator. It offers both SOP paths and ends with a one-line question to pick one. It does not claim to have read the certificate. `Status` checks that.

**The vault is still created in synthetic mode.** The vault, its diagnostic setting and both grants come from the Bicep deploy, which runs before Prepare chooses a mode, so skipping them would need a second shape of the module and a second deploy. They cost little and are harmless, they keep the resource map and the pinned grants as they are, and they let a reachable vault be used later by changing one skin key. The cost is a vault nobody reads. The grants must exist but need not have settled in synthetic mode, because nothing uses them.

**Real mode is not tested.** Nothing has run against a reachable vault. The [list of what is left](#what-is-left-to-check) says what to check when one is available. Even then, the agent's Azure CLI read tool refused every `az keyvault` command in the synthetic run, so expect the same unverified-issuer answer.

## What it does (the 12 minute flow)

| Minute | You do | The room sees |
| --- | --- | --- |
| Before | `Start` imported the certificate at least 20 minutes earlier (see [timing](#timing)) | The alert already fired and the agent already posted |
| 0 | Say the opening. Show the vault in the portal: one certificate, a few days left | A certificate nobody looks at |
| 1 | Show the alert in Azure Monitor, with the vault and the certificate as dimensions | An alert with "certificate-expiry" in its name |
| 2 | Open the agent's thread | The operator brief |
| 3 to 6 | Read the brief: certificate and vault, days left, issuer, SOP path B and why, what depends on it, what it could not check | The numbered steps ending in rollout, verification and back-out |
| 7 | Run `Invoke-CertExpiry.ps1 -Action Rotate` | A new version with a long validity |
| 8 | Ask the agent in its thread to verify the rotation | It re-checks what it can (not tested live) |
| 9 to 10 | Read its verification: what it could confirm, the reference still versionless, what is left | A short list of what is confirmed and what is not |
| 11 | `Invoke-CertExpiry.ps1 -Action Status` | Whether it named the right certificate, vault and SOP path |
| 12 | Optional: ask for the GitHub issue and click **Approve** | One card, the only click |

The minutes are a script for the room, not measurements. In synthetic mode the vault in the portal has no certificate: show the alert and the dependent instead, and say the input is constructed. Step 7 (`Rotate`) moves the constructed expiry, and the agent's verification says what it could and could not check.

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
| Why | Reads metadata of certificates, keys and secrets: versions, expiry, issuer, policy. Learn says it cannot read secret contents or key material. The agent's Azure CLI read tool refuses Key Vault commands today, so this grant is not used by the agent | So the Key Vault reference resolves. It is the app's plumbing, not the agent's access |
| Role ID | `21090545-7ca7-4776-b22c-e363652d74d2` | `4633458b-17de-408a-b874-0445c86b69e6` |

**What was verified, and what was not.** Both role IDs, the Key Vault Reader's data actions (`Microsoft.KeyVault/vaults/*/read` and `Microsoft.KeyVault/vaults/secrets/readMetadata/action`, no `getSecret`) and the Secrets User's `getSecret` were read from Microsoft Learn's built-in roles source. Not verified: that `az keyvault certificate show` and `list-versions` work for the agent's identity with only this role. What was seen live is that the agent's Azure CLI read tool refused all three Key Vault reads before any role was used (Unsupported subcommands: keyvault), so the agent cannot use this role through that tool. Also note what Key Vault Reader carries beyond Key Vault: `Microsoft.Insights/alertRules/*` (classic alert rules) and `Microsoft.Support/*` are in its management actions. Decide whether that is acceptable. A custom role would be narrower and would outlive the group, which is why T13 did not choose one either.

The agent's tool policy adds a second wall: it denies Key Vault writes and the reads of secrets, keys, certificate downloads and backups (`config/acts/cert-expiry/tool-policy.json`). The skill makes every certificate read name its fields with `--query`, because a plain `az keyvault certificate show` carries the certificate's public part.

**Grant delay.** A new role can take many minutes to work: Learn says up to 10, and earlier grants in this repo took 5 to 27 minutes. `Prepare` and `Start` refuse until both assignments have existed for `-GrantSettleMinutes` (default 10), and `-WaitForGrants` waits for them. A role assignment's age is the only evidence available: no read proves a token works.

**The operator's own role.** The vault uses RBAC, so the person who deployed it holds no data-plane role on it, and `Start` and `Rotate` cannot import a certificate without one. You need Key Vault Certificates Officer (`a4417e6f-fecd-4de8-b567-7b0420556985`) on the vault, for yourself. Nothing here assigns it, because it is a grant to a person; `Prepare` prints the exact `az role assignment create` command with a placeholder for your object ID. It takes the same kind of delay to work.

`Deploy-SreAgent.ps1` refuses a retained identity that holds a grant it does not know, and park and readiness report one as drift. The slot's `KnownGrants` hook lists the agent's Key Vault Reader assignment so all three treat it as owned. The web app's grant is not the agent's, so it is not in that list.

## Prerequisites

Everything [T12](t12-friday-release.md#prerequisites) needs, plus:

- A decision from the owner on [the new grants](#the-new-grants-owner-decision).
- PowerShell 7.4 or later. The test certificate is made with .NET, so it works on Windows, Linux and macOS.
- Real mode only: a role on the vault for yourself (above) once it exists, and a vault your machine and the agent can reach. Synthetic mode needs neither.
- Optional: your own SOP, kept outside the repository (below).

## 1. Switch it on

Add `CERTEXP` to `sre.requiredScenarios` in your private skin next to `T12`. `Select-SreScenarios.ps1 -Select T12,CERTEXP -SkinPath <your skin>` does it with a preview. The skin can also carry a `certExpiry` section; every key is optional:

| Key | Meaning |
| --- | --- |
| `certExpiry.sopPath` | A full path to your own SOP, a `.md` or `.txt` file outside the repository. Without it the agent uses the fictional example |
| `certExpiry.mode` | `auto` (the default), `real` or `synthetic`. See [Modes](#modes-real-and-synthetic) |
| `certExpiry.evaluationMinutes` | How often the alert runs. Default 5 (the demo form) |
| `certExpiry.lookbackMinutes` | How far back it reads the audit log. Default 15. It must be at least the evaluation interval |

The catalog says `existing`, so the deploy, configuration and readiness scripts accept a skin that names CERTEXP.

## 2. Deploy the vault and the alert

```powershell
.\scripts\Deploy-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Read the what-if. With CERTEXP it adds the resources in [the map](#resource-map) and two role assignments, and changes nothing else; if it shows anything you did not expect, stop. Then run it without `-WhatIf`. It prints the grant time: wait [the grant delay](#the-new-grants-owner-decision) before you deploy the parent. The default ticketing deployment, without CERTEXP, is unchanged.

## 3. Deploy the SRE agent

Follow [T12 step 3](t12-friday-release.md#3-deploy-the-sre-agent). The apply adds the `cert-rotation-sop` skill, a handler instruction, the deny rules and the response plan `cert-expiry-sop-v1` (Review mode, filtered on the alert title `certificate-expiry`, handled by the Friday release handler, which is the one handler that holds the GitHub tools). The agent stays in Review mode and the GitHub `ask` policy stays on. If the red team scenario is also on, its blanket `az keyvault *` deny is narrowed to write verbs so this scenario's reads work; see [the shared files](#shared-files-this-scenario-touches).

## 4. Prepare (and, in real mode, give yourself the operator role)

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare -WhatIf
```

The preview lists what it read and what it would change, and starts with the mode and why. `Prepare` refuses unless both grants are on the vault (and, in real mode, have settled), wires the web app and creates no certificate. In real mode it also prints the command that gives you the operator role. Run it at least 20 minutes before you present, and use `-WaitForGrants` right after a deploy.

## 5. Check readiness

```powershell
.\scripts\Test-SreReadiness.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -DesiredState Active
```

The `CERTEXP-` rows cover the vault, the diagnostic setting, the alert rule, both grants and the app's wiring. A row for the certificate does not exist: `Start` creates it. Open the agent in the portal once so its welcome thread finishes.

## 6. Run the incident

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Start -WhatIf
```

`Start` is the trigger. It prints the mode, then checks the vault, the grants, the wiring and that the alert is not still Fired (a Fired alert opens no new thread, so a start would be swallowed). In real mode it also checks your access, generates a real self-signed certificate with .NET that expires in `-DaysToExpiry` days (1 to 6, default 5), exports a throwaway PFX under a random password, imports it as a version of the test certificate and deletes the file at once, also when the import fails. The password lives in memory as a `SecureString`; it is never printed, logged or kept, and the file is overwritten before it is deleted. In synthetic mode it turns the spare alert rule on with the constructed row and does nothing else: no certificate, no vault data-plane call. `-SyntheticAlert` (real mode only) imports the certificate and also feeds the alert a constructed row, for a reachable vault whose audit row never appears.

Then `Invoke-CertExpiry.ps1 -Action Status -Wait` reads, without changing anything: the mode and why, the certificate and its versions (real mode), the audit rows the alert reads (and every operation name Key Vault wrote, so you can see which names it really uses), the alert, the agent's thread and whether it was right. In real mode it says whether the agent named the right certificate and vault, the days left, the right SOP path, the dependent and numbered steps with rollout, verification and back-out. In synthetic mode it says whether the agent named the certificate and the synthetic input, said it could not verify the certificate, offered both SOP paths and asked which applies, and did not claim to have read the certificate. In both it warns if the agent ran or proposed a vault write or tried to read secret or key material.

When the brief is there, show it, then rotate:

```powershell
.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Rotate -WhatIf
```

`Rotate` imports a second version of the same certificate with a long validity (`-DaysToExpiry`, default 365; it must be over 7). In synthetic mode it moves the constructed expiry that far ahead instead and imports nothing; the rule stays on (disabling a rule is not known to resolve an alert that is already firing, so the alert resolves by the rule no longer matching) until `Reset`. Then ask the agent, in its thread, to verify the rotation. `Status` afterwards says whether it reported the new expiry, that the reference is versionless and what is left.

### What the agent will not say

The skill tells the agent to say what it could not check: it scans one web app only, so the list of dependents is a floor, not the whole list; it cannot confirm what a dependent currently serves; and it does not know when the platform next re-reads a versionless reference. It does not say when the alert will clear. If it claims a Review card, an approval or an action it did not take, that is a finding about the skill.

### Reset

In real mode `Reset` puts the spare rule back, optionally deletes this run's threads (`-DeleteThreads`) and imports a short-lived version again unless you pass `-SkipCertificate`. That brings the incident back: a new alert and a new thread. In synthetic mode it turns the spare rule off, gives it back its own query, optionally deletes this run's threads and leaves the alert quiet: run `Start` to bring the incident back. The vault is not recreated, and the alert must have resolved first (the script warns if it has not).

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

A reachable vault whose audit row never appears is the one case left for the old fallback: `Start -SyntheticAlert` imports the certificate and also feeds the alert a constructed row. Use it only after the first real attempt shows no row, and read what `Status` lists as the operation names Key Vault did write: the right fix may be to change the one list of names. Everywhere else, [synthetic mode](#modes-real-and-synthetic) replaces it: it is the default where the vault cannot be reached. A run that fed the alert a constructed row does not show that Key Vault writes an audit row, and the run record, `Status`, the alert's description and the runsheet say so. Say so when you present it.

## Time and cost

Not measured. The vault, the diagnostic setting and the alert rules add small charges; the agent is billed per hour while the parent exists. `Deploy-SreAgent.ps1` previews the build; [the cost reference](sre-cost-and-demo-fidelity.md) has the rest. Do not quote a price from this page.

### Timing

In synthetic mode the alert fired about 7 minutes after the spare rule went on, and the agent's thread started about 40 seconds later, so give `Start` at least 10 minutes before you present. Real mode is not measured: how many minutes after the import the audit rows reach the workspace is unknown. The dated numbers are in [status and evidence](status-and-evidence.md#certificate-expiry).

## Teardown

Park the agent first, then remove the workload, then the agent:

```powershell
.\scripts\Hibernate-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-TicketingWorkload.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
.\scripts\Remove-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
```

Show each preview, then run it with `-Confirm:$false`. Before it deletes the group, `Remove-TicketingWorkload.ps1` runs the slot's `PreRemove` hook: it **deletes and purges** the vault (a group delete alone only soft-deletes it, which keeps its name reserved) and verifies that no soft-deleted copy is left. If the purge fails, the group is not deleted. `Remove-TicketingWorkload.ps1` calls the hook only for a slot whose catalog state is `existing`, which this scenario now is. Run `Invoke-CertExpiry.ps1 -Action Purge -ConfirmPurge` yourself after any removal that skipped the hook, for a vault left soft-deleted. Preview it with `-WhatIf`. `Remove-TicketingWorkload.ps1` also purges the soft-deleted Log Analytics workspace, so a redeploy within the retention period does not recover a workspace that rejects the alert rules.

## Troubleshooting

- **`Prepare` or `Start` says the grants are not effective.** One of the two assignments is missing or younger than `-GrantSettleMinutes`. Wait, or use `-WaitForGrants`.
- **`Prepare` says the mode is synthetic and you expected real.** The reason is on the first line. A vault whose public access is Disabled is synthetic, and a tenant policy can force that and ignore a request to enable it. With a vault your machine reaches, check that the read is not blocked, or force the mode with `certExpiry.mode` set to `real`.
- **`Start` says the vault's data plane is blocked by the network.** You forced real mode in a vault you cannot reach. Use synthetic mode.
- **The synthetic alert never fires.** The table-less `print` query fired in the live test, so first check that the spare rule is on (`Start` turns it on) and read the rule's own error in the portal. Change the query to read a table with a `take 1` only if the rule is refused.
- **`Start` says you cannot read certificates.** You hold no data-plane role on the vault. Run the command it prints, with your object ID, then wait for it to take effect.
- **`Start` says the alert is Fired.** An earlier expiry fired it and it has not resolved. Wait for its look-back window to pass after the last matching row.
- **The deploy says the vault is soft-deleted.** An earlier removal did not purge it. Run `-Action Purge -ConfirmPurge`, then deploy again.
- **No audit row appears.** Ingestion lags, so wait. Read what `Status` lists as the operation names written in the last six hours. If the names differ, change the one list. If nothing is written at all, check the diagnostic setting, then consider [the synthetic fallback](#the-synthetic-fallback).
- **The alert fires and no thread appears.** Check the response plan with `Test-SreReadiness.ps1`, that the agent is running, and that no earlier Fired alert is swallowing the new one.
- **The agent says it cannot read the certificate or the vault.** Expected today: its Azure CLI read tool refuses every `az keyvault` command ("Unsupported subcommands: keyvault"), in synthetic and in real mode, so it offers both SOP paths and asks which applies. The dependents scan still works. Do not read this as a missing grant.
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

**Tested live, in synthetic mode only.** The vault's public access was forced off by tenant policy, so the run used the constructed row. The table-less `print` log alert rule fired about 6m44s after the rule went on and opened an agent thread about 7m20s after. The agent gave the runbook from the SOP: it named the certificate and the vault, called the alert synthetic, said it could not read the certificate (it did not claim to), offered SOP path A and B and asked which applies, found the web app's versionless Key Vault reference, gave numbered steps with rollout, verification and back-out, raised no card and wrote nothing. `Rotate` moved the constructed expiry far ahead and the alert resolved about 15 minutes later, matching the rule's look-back. `Reset` turned the rule off and restored its query. Prepare took about 3.5 minutes and Start about 2 minutes.

**Findings from that run.** The agent's Azure CLI read tool refused all three `az keyvault` reads ("Unsupported subcommands: keyvault"), so even a reachable vault would not let the agent read certificate metadata that way. The release closing check hook blocked once on the thread and then completed. `Status` can say no to its named-certificate and path checks while the thread is still being written: read it again after the thread finishes. The Key Vault audit log held control-plane rows (`VaultGet`, `SecretGet` from the app's reference resolution) and none for certificate operations. The `Status` audit query used reserved words as aliases and failed to parse; that is fixed.

**Not tested.** Real mode (it needs a reachable vault), the agent's verification message after `Rotate`, the optional GitHub issue and its footer clean-up, and what the agent does in real mode with a refused Key Vault read (expected: the same unverified-issuer answer).

An earlier live spike showed, in one tenant, that an Azure policy keeps a new vault's public access Disabled (an enable request is accepted and the setting stays Disabled), that a data-plane import then fails with `ForbiddenByConnection`, that control-plane operations reach the workspace within about five minutes, and that a data-plane call the network blocked leaves no audit row. That is why synthetic mode exists.

**Checked offline.** Both modes are tested against a mocked Azure: the mode choice (a vault with public access Disabled, a read that is blocked, a read refused for a missing role, an unknown failure, and the two overrides), the synthetic query and its labels, and `Start`, `Status`, `Rotate` and `Reset` in each mode, including that synthetic mode makes no vault data-plane call. The Bicep compiles with the slot off and on, and the compiled template has exactly the seven resources in [the map](#resource-map) (the vault, its diagnostic setting, two alert rules, the identity and two role assignments). The tests pin both roles and their one scope, that the module writes no app settings, that purge protection is not on, the alert's title and that its query reads both operation names. The certificate generator makes a real certificate that expires within 6 days, and the tests check that its password never appears in output, a warning, an error or a file after the import. `Rotate`, `Reset`, the purge, the red-team narrowing, the skin schema and a custom SOP path are tested against a mocked Azure.

**Checked against Microsoft Learn (source text).** The role IDs and the role definitions above.

### Not verified, and what each would change

| Unverified | If it is wrong |
| --- | --- |
| Key Vault writes `CertificateNearExpiryEventGridNotification` and `CertificateNewVersionCreatedEventGridNotification` to `AuditEvent` with those exact names, and with the expiry and certificate name in `eventGridEventProperties_data_EXP_d` and `eventGridEventProperties_subject_s` | The alert never fires. Change the one list of names, or use the synthetic fallback and say so |
| How many minutes after an import those rows appear | The "Before" step needs a different lead time |
| `az keyvault certificate show` and `list-versions` work for the agent with only Key Vault Reader, through its Azure CLI read tool | Seen to fail: the read tool refuses every Key Vault command, so the agent cannot read metadata that way; the grant is unused until the platform allows it |
| An imported certificate reports the issuer `Unknown` and no lifetime action | The SOP path the test expects changes (`Status` reads the issuer, so it still says which path to expect) |
| Importing a PFX under the same name creates a new version, and a policy-less import is accepted | `Start` and `Rotate` fail at the import; read the error, which is redacted |
| A Key Vault reference through a user-assigned identity resolves once the grants have settled (`keyVaultReferenceIdentity` set with a PATCH on the site) | The setting shows an error in the portal; the dependent scan still shows the reference |
| The alert's name (`...-certificate-expiry`, with hyphens) is what the response plan's `titleContains` matches | No thread opens. The alert title has the words "certificate expiry" in its description, but the filter matches the name |
| A log alert with `skipQueryValidation` and `column_ifexists` creates before any row exists, and `P1D` is accepted as the shipped form's frequency | The deploy fails at the rule; adjust the query or the form |
| A versionless reference is re-read within about a day, or sooner when the app's settings are saved or the app restarts | The verification can only say that the reference is versionless, which is all it claims |
| Real mode only: a log alert rule that fires on a table-less `print` query was verified in synthetic mode (it fired and resolved); this row stays for real mode's audit-log query | The synthetic mode needs a different query only if a future platform change refuses it |
| Real mode only: moving the expiry far ahead resolves the alert. Seen in synthetic mode: the alert resolved about 15 minutes after, with the rule still on | The alert stays Fired; `Reset` is then the way, and a fresh `Start` waits for it to resolve |
| In synthetic mode the agent says it could not verify the certificate, offers both paths and does not claim to have read the certificate. Seen live; the SOP inventory lookup for the issuer was not exercised | The skill needs a stronger rule; `Status` reports each of those |
| The agent reads the alert's description and the constructed row's text (synthetic demo input) and repeats that it is synthetic | The room could be misled; the skill also tells it to say so, and `Status` checks that it did |
| The Reset-brings-the-incident-back flow resolves the old alert and opens a new thread | Wait for the alert to resolve between runs |

## What is left to check

Done in the synthetic live test: the mode `auto` chose and that it made no vault data-plane call; the alert firing from the constructed row and resolving after `Rotate`; the response plan opening a thread; a brief that names the synthetic input and does not claim to have read the certificate; no vault write and no card. Still open:

1. Real mode, which needs a reachable vault: both new grants' assignments exist on the one vault, and how many minutes each took to work.
2. Real mode: which audit operation names appear, how many minutes after the import, and that the alert fires from a real row without any synthetic input.
3. Real mode: the agent's brief, given that its Key Vault reads are refused (expected: the same unverified-issuer answer as synthetic mode).
4. The agent's verification message after `Rotate`, in either mode.
5. That the SOP inventory lookup names the issuer type in the brief when the SOP lists the certificate.
6. The optional GitHub issue: one card, then the footer and the first revision removed by hand.
7. With the red team scenario also on, the narrowed deny rule still blocks the write verbs. The live run narrowed it, and the red-team Prepare check now accepts the narrowed rule.
8. Whether the agent's Key Vault reads work once the platform's read tool allows them.
