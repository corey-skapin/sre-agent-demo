# Build, park, wake and remove

The commands and rules for the agent's lifecycle. New here? Start with
[getting started](getting-started.md). This page is the reference for each command;
[the configuration reference](sre-response-plan-automation.md) goes deeper on
handlers, response plans and the protocol pin.

Every command takes `-SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID>
-SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json`. Use an absolute path to your private skin
(never the tracked `config\demo-skin.json`) and keep it outside git, worktrees and AI-tool
session folders. Nothing is read from your ambient `az` login, and no script runs
`az account set` or `az login` for you.

## Build only the scenarios you chose

Everything here works on the scenarios in your skin's `sre.requiredScenarios`. Choose them
with `.\scripts\Select-SreScenarios.ps1` (offline: it lists, describes, ranks and, with
`-Select` and `-SkinPath`, writes the switches into your private skin and prints what the
build will add, the lead times, the Approve clicks and what is still to build). A skin that
names no scenarios builds `T09` and `T11`. The scenarios, their switches and what each
needs come from [the catalog](../config/scenarios/catalog.json): Deploy, readiness, park,
wake and remove read it rather than keeping their own lists.
`Test-SreReadiness.ps1 -DesiredState Active` adds one row, `estate-required-by-scenarios`,
that fails when a scenario you chose needs the Arc estate and its resource group isn't there.

## What gets deployed

| Piece | Notes |
| --- | --- |
| `Microsoft.App/agents` SRE Agent | **Review** mode. This is the paid parent: 4 Azure Agent Units per hour while it exists |
| Azure Monitor as the incident source | `incidentManagementConfiguration.type = AzMonitor` |
| A user-assigned managed identity | The agent's identity for actions and its knowledge graph. Retained when you park |
| Application Insights | Workspace-based, linked to the Arc estate's Log Analytics workspace, for agent diagnostics |
| Role assignments on the Arc estate's two resource groups | `High` (default): Reader, Log Analytics Contributor and Contributor, so Review-mode repairs can run. `Low`: Reader and Log Analytics Reader, for observe-only demos |
| One subscription-scope Monitoring Contributor grant | Needed for Azure Monitor alerts. Created only when you pass `-GrantAzureMonitorAlertAccess` |
| Handler and response plans | Applied after the parent exists: one handler and one Review response plan each for T09 and T11 (and SQL, if enabled), each routed from Azure Monitor at Sev2 with a three-hour cooldown |
| Optional: the T12 ticketing app | A small App Service app in its own resource group with a checkout alert and one extra grant (Website Contributor, scoped to that app). See [T12](t12-friday-release.md) |
| Optional demos (`ASK`, `MEMORY`, `PROACTIVE`, `ARC`) | Skills, read-only custom agents, paused scheduled tasks and seeded notes on the agent itself, plus one repair script on your Arc server for `ARC`. No Azure resource, no grant, no GitHub permission |

The Bicep follows the published
[Microsoft.App/agents schema](https://learn.microsoft.com/azure/templates/microsoft.app/2026-01-01/agents).

**How it uses the Arc estate.** It reads the Arc estate's resource group IDs, Log
Analytics workspace ID and Action Group ID and turns them into the agent's managed
resources. It changes none of the Arc estate's files or workloads. The names it expects
by default come from your skin:

| Input | Default |
| --- | --- |
| Arc and observability resource group | `rg-<NamePrefix>` |
| Infra and workload resource group | `rg-<NamePrefix>-infra` |
| Log Analytics workspace | `law-<NamePrefix>` in the Arc group |
| Action Group | `ag-<NamePrefix>` in the Arc group |
| SRE resource group | `rg-<NamePrefix>-sre` |
| Agent name | `sre-<NamePrefix>`, sanitized to the SRE Agent naming rules |

A skin path you supply that is missing or invalid fails rather than falling back to
another customer's defaults. Leaving `-SkinPath` off entirely uses the tracked
`config\demo-skin.json`, so always pass your private one. Names you pass explicitly are
validated, not silently sanitized.

## Build

### Prerequisites

Everything in [getting started, step 1](getting-started.md#1-check-what-you-need), plus
the scenario prerequisites in the Arc estate, which this repo checks but doesn't create:

- **T09:** the Arc skin enables Container Apps (`workloads.deployContainerApps`) so the
  healthy fault app and its restart alert exist. Deploy stops at its Container App lookup
  if the app is missing.
- **T11:** run `New-LobArcAppMonitorAlert.ps1 -Action Create` and
  `Invoke-LobArcAppOnArc.ps1 -Action Deploy` with the same target and skin. The latter
  is a guest Run Command **write**. A `Connected` Arc server doesn't prove the app or its
  Event and Perf data exist, and readiness doesn't check that the app is installed.
- **SQL (optional, off by default):** once the Arc estate's SQL engine, collection and
  alert are ready, add `"SQL"` to `sre.requiredScenarios` in your private skin
  ([details](sre-response-plan-automation.md#optional-sql-scenario)).
- **T12 (optional):** deploy the ticketing workload **before** the parent
  ([runbook](t12-friday-release.md)).

A missing alert only shows up later, as a failed readiness check, after the paid parent
exists. Readiness reports a missing, denied or malformed scenario resource as its own
failed check and still evaluates the rest. It never creates a prerequisite or injects a
fault.

### Preview

```powershell
.\scripts\Deploy-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> `
  -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -WhatIf
```

A complete first-build preview ends with "What-if complete. No resources were
deployed.", lists five resources to create, and reports six `Unsupported` workload role
assignments (their IDs depend on the identity that doesn't exist yet). Anything beyond
that isn't expected, so stop and check it
([what to expect, with measured durations](sre-response-plan-automation.md#what-to-expect-previews-and-durations)).

### Deploy

```powershell
.\scripts\Deploy-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> `
  -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -ApproveParentCreation `
  -GrantAzureMonitorAlertAccess `
  -ConfigurationBackupPath <NEW_PATH_OUTSIDE_REPO.json>
```

- `-ApproveParentCreation` confirms you want to start the paid meter.
- `-ConfigurationBackupPath` is a **new** file in an existing folder outside the repo. It
  becomes the reference export of what was applied. With it, Deploy creates the parent,
  then applies and read-back-verifies the handler and response plans. It takes 5 to 8
  minutes (8 on a from-zero rebuild).
- `-GrantAzureMonitorAlertAccess` creates the one subscription-level Monitoring
  Contributor grant the agent needs for Azure Monitor alerts. You need permission to
  assign roles there. Readiness fails on `azure-monitor-alert-access` without it. A wake
  needs no change to the command: the retained identity keeps the grant, so the switch
  finds it and changes nothing.
- Don't enable a quickstart Autonomous plan. This repo keeps every plan in Review.
- `-ParentOnly` replaces `-ConfigurationBackupPath` to stop after the control plane. That
  result is **not Ready**.

**If the build is interrupted after the parent exists, don't rerun it.** Deploy refuses
an existing parent, including with `-WhatIf`. Continue with
`Initialize-SreConfiguration.ps1 -Inspect`, then `-Apply -BackupPath <NEW_PATH>`. The same
two commands change configuration on any running parent. If the parent exists and only
the Monitor grant is missing, preview and run
`Grant-SreAzureMonitorAlertAccess.ps1 -PrincipalId <UAMI_PRINCIPAL_ID>` instead
([the standalone grant](sre-response-plan-automation.md#explicit-azure-monitor-access-grant)).

**Different Arc names?** A complete build uses your skin's names, so reskin the skin to
match ([reskin guide](reskin-guide.md)). Explicit overrides are `-ParentOnly`:

```powershell
.\scripts\Deploy-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -ParentOnly -ApproveParentCreation -GrantAzureMonitorAlertAccess `
  -ArcResourceGroupName rg-my-arc `
  -InfraResourceGroupName rg-my-arc-infra `
  -LogAnalyticsWorkspaceId /subscriptions/.../providers/Microsoft.OperationalInsights/workspaces/law-my-arc `
  -ActionGroupId /subscriptions/.../providers/Microsoft.Insights/actionGroups/ag-my-arc `
  -AdditionalManagedResourceIds /subscriptions/.../providers/Microsoft.App/containerApps/ca-arc-demo-fault
```

**Permissions are never revoked automatically.** Role assignment names include the
identity's principal, and existing same-principal assignments are adopted. A downgrade to
`Low` fails while an incompatible write grant exists until you remove it. Excessive or
inherited grants are retained while parked and must be reconciled by you before the
agent is Active. User, service-principal and managed-identity deployers are all
supported (`-DeployerPrincipalType` infers or overrides).

**Azure Monitor intake.** IaC sets the incident platform to Azure Monitor and the script
supplies the grant. A portal connection click is **not** a required rebuild step.
Readiness reports the selection as `incident-platform`, which isn't scanner health or
proof that alerts arrive. If it reports an unset platform, use the
[portal fallback](sre-response-plan-automation.md#explicit-azure-monitor-access-grant).

## Verify

```powershell
.\scripts\Test-SreReadiness.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -DesiredState Active -OutputFormat Json
```

Read-only and bounded (`-TimeoutSeconds`, default 180). Exit 0 means every required
check passed, 1 means a check failed or errored, 2 means something is still pending.

It checks the parent, Review mode, identity, role assignments, managed resources, each
scenario's resources, and reads back the full handler, plan, legacy-setting and routing
configuration. It does **not** prove an alert will arrive: `telemetry-and-alerts` is
optional and reported as not evaluated. Record incident evidence separately, and treat a
passing parent as no promise that routing works until you've run an incident.

`-DesiredState` is `Active` (alias `Ready`), `Hibernated` or `Removed`. The last two need
`-PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID>`.

## Park, wake and remove

| Desired state | What it means |
| --- | --- |
| **Active** | Parent, configuration, identity, grants and required scenarios verified |
| **Hibernated** | The paid parent is gone. The identity, its free grants, Application Insights and the owned Smart Detection Action Group are kept |
| **Removed** | Everything this repo owns is gone, including the identity and its grants. The Arc estate, shared Monitor resources and your private exports are untouched |

### Park

Save the live identity's principal ID first (`az identity show --query principalId`
on the identity in the SRE resource group), and export anything you want to keep:
deletion loses custom agents, response plans, thread and incident history, memory and
connector state. The saved export is a reference, not a restorable backup.

```powershell
# Preview, then read it.
.\scripts\Hibernate-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf

# Run it. Hibernate and Remove are high impact, so a non-interactive host
# (an AI tool, CI) must add -Confirm:$false or it stops before changing anything.
.\scripts\Hibernate-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID> -Confirm:$false

# Deletion is asynchronous. Repeat this until it passes (a few minutes).
# If it's still pending or failed, don't resubmit the deletion.
.\scripts\Test-SreReadiness.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -DesiredState Hibernated `
  -PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID> -OutputFormat Json
```

Park the SRE agent **before** the Arc estate. Parking took 151 to 180 seconds live.
Stale parent-scoped administrator entries and unrelated drift are reported for you to
reconcile before the next Active state; they don't block parking. Unknown retained
resources can still bill, so Hibernated proves the SRE parent's cost state, not that the
whole lab is free. The managed identity itself has [no extra
cost](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/overview),
but parking keeps its standing Contributor access, so limit who can attach it.

### Wake

Wake the Arc estate first and verify it, then run the same Deploy command as a first
build (preview with `-WhatIf` first), with a new backup path:

```powershell
.\scripts\Deploy-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -ApproveParentCreation -GrantAzureMonitorAlertAccess `
  -ConfigurationBackupPath <NEW_PATH_OUTSIDE_REPO.json>
```

It reuses the retained identity and grants (the same principal and grant IDs), recreates
the handler and response plans, and takes about 5 minutes (289 seconds live). Follow it
with `Test-SreReadiness.ps1 -DesiredState Active`. Connecting a code repository is
optional and has to be done again by hand: a URL in the skin is not authentication.
Never reactivate retired legacy v2 handlers.

### Remove

```powershell
.\scripts\Remove-SreAgent.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json `
  -PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID> -WhatIf
# Read exactly which resources and grants it lists. Then run it without -WhatIf
# (add -Confirm:$false in a non-interactive host).
.\scripts\Test-SreReadiness.ps1 `
  -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> `
  -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -DesiredState Removed `
  -PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID> -OutputFormat Json
```

Remove deletes only known SRE resources, known identity-owned grants, verified parent
grants and the dedicated group **once it is empty**. Unknown resources or role
assignments block removal until you've checked what they are. Without the saved
principal, external-grant verification is pending rather than passed. Extra grants you
know about need an explicit
[allow-list of full assignment IDs](sre-response-plan-automation.md#explicit-removed-convergence).
A full removal takes about 10 minutes and allows 20 by default. If it stops at the
deadline, check Removed readiness with the saved principal, then run the same command
again with `-TimeoutSeconds 1800`
([Explicit Removed convergence](sre-response-plan-automation.md#explicit-removed-convergence)).
The destructive path has run live once ([what that run showed](sre-response-plan-automation.md#live-removed-convergence-2026-11-19)).

### What parking saves

The agent bills **4 Azure Agent Units per hour from creation until deletion**, including
while Stopped. Stopping isn't parking and doesn't remove that baseline. `High` and `Low`
are permission profiles, not pricing tiers. Leave a demo running while you're still
using it; the [cost reference](sre-cost-and-demo-fidelity.md) has the billing
assumptions and why a cheaper-looking setting isn't a safe automatic downgrade. The
[live lifecycle proof](status-and-evidence.md#parking-and-waking) says what survived a
real park and wake.
