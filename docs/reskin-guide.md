# Reskin guide: SRE Agent layer

This repo layers Azure SRE Agent on an existing `arc-demo` environment. Keep the **spine** (agent Bicep, Review mode, Azure Monitor incident source, helper scripts) constant and supply customer values through a private skin outside git. The tracked skins use fictional Contoso/Fabrikam examples, generic resource names and no external repository, subscription, tenant or contact values.

## Variable surface

| Path | Purpose | Default |
|---|---|---|
| `customer.*` | Fictional organization and scenario labels; override privately for a real audience. | Contoso / Hybrid Operations Readiness |
| `azure.namePrefix` | Prefix of the existing Arc demo to discover (`rg-<prefix>`, `law-<prefix>`, `ag-<prefix>`). | `arc-demo` |
| `azure.location` | Azure region for the SRE Agent resource group. | `australiaeast` |
| `sre.accessLevel` | RBAC profile for the SRE Agent identity. | `High` |
| `sre.targetArcMachine` | Default Arc machine for T10/T11 helpers. | `win-app-01` |
| `sre.requiredScenarios` | Required baseline/resource/plan gates; not a fault trigger. Add `SQL` once the Arc estate's SQL engine and alert are ready, to enable the optional [SQL scenario](sre-response-plan-automation.md#optional-sql-scenario). Add `T12` and a `release` section to enable the [Friday release](t12-friday-release.md); `["T12"]` alone is allowed. | `T09`, `T11` |
| `sre.fridayDepth` | Which depth of the Friday release you run: `rollback` (today's demo), `blind` or `prove`. The last two are registered but not built, so every build script refuses them until the catalog says they exist; each needs `T12`. | `rollback` |
| `release.*` | The optional T12 workload and its versions: `location`, `appRepository` (`<OWNER>/<REPOSITORY>`), `goodVersion` and `badVersion` (`vX.Y.Z`) are required once `T12` is listed; `resourceGroup`, `appServiceSku` (`B1`, `B2`, `B3`), `handlerName` and `responsePlan` are optional. | No tracked default; add it to your private skin |
| `fridayBlind.*` | The [blind depth](friday-blind.md)'s private settings, all optional: `appRepositoryPath` (a local clone of the app repository) or `appRepositoryUrl` (the runner clones it), `stateDirectory` (outside the repository), and the second alert rule's `slowRequestMs`, `slowRequestMinCount` and `slowWindowMinutes`. Only read when `sre.fridayDepth` is `blind`. | No tracked default; add it to your private skin |
| `certExpiry.*` | The [certificate expiry scenario](cert-expiry.md)'s private settings, all optional: `sopPath` (a full path to your own SOP, a `.md` or `.txt` file outside the repository; without it the agent uses the fictional example), `evaluationMinutes` (how often the alert runs) and `lookbackMinutes` (how far back it reads the audit log). Only read when `CERTEXP` is required, which needs `T12`; it is registered but not built, so every build script refuses it until the catalog says it exists. | No tracked default; add it to your private skin |
| `sre.sqlTargetArcMachine` | Arc machine hosting the SQL Server for the optional SQL scenario; dormant unless `SQL` is required. | `win-sql-01` |
| `sre.*Scenario` / `sre.*Fault*` | Default helper scenario and fault modes. | Heartbeat / CrashOnProcessing |
| `labels.*` | Agent name, response-plan labels, LOB app event source/task/app names. | Generic Arc demo labels |
| `labels.sql*` | SQL response plan, alert title keyword and event source; dormant unless `SQL` is required. | `sql-lock-timeout-review-v3`, `Arc SQL lock timeout`, `ArcSqlEngineDemo` |
| `codeContext.*` | Optional repository URL and commit stamped into guest config/events, plus local source path. | Empty URL/commit; local sample path |
| `tags.*` | Tags on the SRE Agent resources. | demo tags |

## Swap list

Change per customer:

- Match `azure.namePrefix` and `azure.location` to the Arc repo's skin.
- Update `labels.agentName` if the prefix changes.
- Leave `codeContext.lobRepositoryUrl` and `codeContext.lobSourceCommit` empty
  for a local-sample/telemetry-only demo, or supply your own HTTPS repository URL
  and commit together. Set `codeContext.lobSourcePath` to its source path.
  A URL is optional evidence context, not connector authentication or proof of
  repository access. The handler explicitly reports when none is configured.
- Pick the T10/T11 target Arc machine if the fleet mix changes.
- For T12, set `release.appRepository` to your copy of the app repository and
  `release.location` to a region where your subscription has App Service quota.

Keep constant:

- Review-mode stance, AzMonitor incident source, knowledge-graph resource discovery, and the separation from `arc-demo`.
- The helper scripts' fault mechanics unless a later task adds new scenarios.

## Retarget steps

1. Reskin and deploy the companion Arc checkout first.
2. Copy `config\demo-skin.json` or `config\dummy-customer.demo-skin.json` to a
   durable private lab folder as `sre-skin.json`; do not commit real context.
   Use the companion wrapper's single folder containing `build.json`, `arc-skin.json`,
   `sre-skin.json`, `evidence\` and `sre-backups\`, outside all worktrees and
   AI-tool session folders. `build.json` keeps `sre.skinPath: "sre-skin.json"`;
   the wrapper passes its resolved **absolute** path to SRE scripts.
3. Keep `azure.namePrefix` in sync with the Arc repo.
4. Validate the skin offline (no cloud calls), then run SRE scripts using it:

   ```powershell
   .\scripts\Initialize-SreConfiguration.ps1 `
     -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
     -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json

   .\scripts\Deploy-SreAgent.ps1 `
     -SubscriptionId <SUBSCRIPTION_ID> `
     -TenantId <TENANT_ID> `
     -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
     -ApproveParentCreation `
     -GrantAzureMonitorAlertAccess `
     -ConfigurationBackupPath <NEW_PATH_OUTSIDE_REPO.json>
   ```

   `-GrantAzureMonitorAlertAccess` confirms the one subscription role assignment a
   first build needs: readiness fails without it, and Deploy refuses an existing
   parent. A wake needs no change: an existing grant is left alone.

5. `-ParentOnly` instead of `-ConfigurationBackupPath` stops after the parent and
   is not Ready: render, inspect and apply the current-schema
   configuration using `sre-response-plan-automation.md`, with a new external
   backup. Either way run readiness; the optional telemetry item is skipped/not
   evaluated. Record rehearsal evidence separately. Do not induce a fault to
   answer preflight.
6. Use the same skin for scenario helpers. Guest deployment, fault and reset actions
   change things on the target. Container App Status and ShowQuery are read-only.
   Arc guest Status still executes Run Command and is not part of a read-only
   rehearsal; use existing workspace evidence for that scene.
   The examples below are references, not a batch to run on stage:

   ```powershell
   .\scripts\Invoke-NativeContainerAppFault.ps1 -SubscriptionId <SUB> -TenantId <TENANT> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json
   .\scripts\Invoke-T10ArcFault.ps1 -SubscriptionId <SUB> -TenantId <TENANT> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json
   .\scripts\Invoke-LobArcAppOnArc.ps1 -SubscriptionId <SUB> -TenantId <TENANT> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Status
   .\scripts\New-LobArcAppMonitorAlert.ps1 -SubscriptionId <SUB> -TenantId <TENANT> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action ShowQuery
   ```

## Active, Hibernated and Removed

The optional SRE layer has a different off-state from `arc-demo`: an SRE parent
can be Stopped, but its always-on charge continues until deletion. The repo's
Hibernated state is therefore deletion-based, retaining the costless UAMI.
See [the billing boundary](sre-cost-and-demo-fidelity.md). To park the SRE layer,
preview and run the parking procedure:

```powershell
.\scripts\Hibernate-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> `
  -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID> -Confirm:$false
```

Preview with `-WhatIf` first. `-Confirm:$false` is needed in a non-interactive host
because Hibernate is ConfirmImpact High. This retains `rg-<prefix>-sre` and `<AGENT_NAME>-uami`,
deletes only the paid parent, retaining existing UAMI workload assignments,
workspace Application Insights and the owned Action Group. Parent-scope deployer
admin is separate from UAMI grants; stale free entries are reported for wake.
Unexpected free resources/grants do not prevent known-parent parking, but are
never deleted by Hibernate. Wrong context/identity and failed reads still stop.
Full group/identity deletion uses `Remove-SreAgent.ps1`
and `-DesiredState Removed` readiness with the saved principal. Unknown
resources/grants block that full-removal path. Neither lifecycle action deletes
or redeploys the Arc estate. Save its identity principal ID, Inspect export and
incident/audit evidence first, then verify asynchronous deletion with Hibernated
readiness and that saved principal. Finish SRE before Arc hibernation.
Recreate the parent with
`Deploy-SreAgent.ps1 -ApproveParentCreation -ConfigurationBackupPath <NEW_PATH>`
using the retained UAMI; it also applies the pinned current-schema configuration
(use `-ParentOnly` with a separate render, inspect and apply to review
it first), then run readiness. Existing
legacy plans are not migrated by these scripts (and MCP `high`/P1/P2 creates are
not a substitute).
Parent creation alone does not restore custom handlers, plans or
repository authorization. Keep a demo you are using running unless you decide to
clean up.
Wake Arc before SRE. Rebuilding recreates the modern custom agent and v3 filters,
not retired v2 history or learned memory. The saved export is a reference, not
an automatic restore input. Filters explicitly enforce enabled three-hour cooldown,
Sev2 and Review. First deployment creates the UAMI through the same IaC; normal
park/wake retains its principal and deterministic grant IDs. The system-assigned
parent principal still changes on parent recreation. A missing UAMI fails normal
Hibernated readiness; do not mistake historical whole-group deletion for retention.
Hibernate and wake from the retained identity were proven live on 2026-11-05
([evidence and limits](sre-response-plan-automation.md#live-lifecycle-proof-2026-11-05)).
`Active` is the public desired state; `Ready` remains the compatible readiness
alias/default. Old UAMI-only Hibernated states remain accepted; a wake
recreates missing diagnostics and adopts retained grants. Requested profile,
workspace and location must match before Active; excessive IAM needs explicit
reconciliation rather than automatic revocation.
Residual Arc/storage/monitoring services can still incur charges.

Skins are validated against `config\demo-skin.schema.json`; missing files, unknown
fields, unsafe names and invalid enum values fail explicitly. Fault helper
defaults cannot silently induce a Container App fault (the default is `Status`).
`labels.containerResponsePlan`, `labels.lobResponsePlan` and
`labels.lobAlertTitleContains` drive the generated desired state. The LOB alert
display name includes that exact keyword; its region is discovered from the
workspace unless explicitly supplied. Recheck existing plan filters when reskinning.

## Examples

Default synthetic example: `config\demo-skin.json` uses fictional Contoso with the generic `arc-demo` prefix. Provide subscription/tenant at runtime and keep live values in a private skin.

Alternative synthetic example: `config\dummy-customer.demo-skin.json` uses fictional Fabrikam, prefix `fabrikam-arc`, agent `sre-fabrikam-arc` and corresponding labels. Both examples leave external repository URL/commit empty. Configure your own source only when needed and connect any connector yourself.

## Remaining constants

Repo names, SRE Agent Review mode, AzMonitor incident management, fault flag names (`SIMULATE_CRASH`, `FaultMode`), and sample host names stay as reusable demo mechanics. Customer-specific names, labels, target machine defaults, repository URL, and tags now live in the skin file.
