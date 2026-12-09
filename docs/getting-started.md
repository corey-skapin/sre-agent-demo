# Getting started

From a cloned repo to a working SRE agent and your first incident. Allow about an
hour the first time: most of it is checking prerequisites. The build itself is 5 to 8
minutes. Your AI tool can do every step except the **Approve** click; the commands are
here for when you'd rather run them yourself.

## 1. Check what you need

| You need | How to check |
| --- | --- |
| The `arc-demo` estate, **Active** | Run its own readiness check in the Arc repo. This repo never deploys, changes or removes it. With no estate yet, deploy arc-demo's [lean preset](https://github.com/corey-skapin/arc-demo/blob/main/docs/lean-base.md) (no VMs) under the same name prefix as your skin, or its full estate for `server-room` and `base-investigations`; see [the lean base](standalone-base.md) |
| For `T09` (default): the Container App `ca-<NamePrefix>-fault` and its restart alert | The Arc skin has `workloads.deployContainerApps` set to `true` (it is off by default) |
| For `T11` (default): the LOB app and its alert | Added by this repo's `Invoke-LobArcAppOnArc.ps1` and `New-LobArcAppMonitorAlert.ps1` (the Arc build wrapper runs both). To skip one, list only the other in `sre.requiredScenarios` before your first build, for example `["T09"]` |
| Tenant and subscription | The same ones as the Arc estate. Sign in yourself with `az login --tenant <TENANT_ID>`; no script does it for you |
| Rights to create resources and role assignments | A resource group, managed identity, Application Insights component and `Microsoft.App/agents` resource, plus role assignments on the Arc estate's resource groups and one at subscription scope |
| SRE Agent offered in your region | `az provider show -n Microsoft.App --subscription <SUBSCRIPTION_ID> --query "resourceTypes[?resourceType=='agents'] \| [0].locations" -o tsv`. Your region should be in the list (ignore spaces and case). If it isn't, open [sre.azure.com](https://sre.azure.com), choose **Create agent** and look at the **Region** dropdown: an empty one means the subscription isn't registered, and the [Learn page](https://learn.microsoft.com/azure/sre-agent/supported-regions) links the request |
| PowerShell 7.4+ | `pwsh --version`. Windows PowerShell can't run the scripts |
| Azure CLI 2.60+ with Bicep and two extensions | `az bicep install`, `az extension add --name containerapp`, `az extension add --name connectedmachine`. The scripts neither install nor check them, so a missing one shows up as "not a valid command" |

Optional demos have their own prerequisites on their pages (see
[Pick your demo](../README.md#pick-your-demo)). `T12` in particular needs a GitHub
repository you control and a 30-minute head start for a role to take effect, so
read [its runbook](t12-friday-release.md#prerequisites) before you build.

## 2. Make your private folder and skin

Create one folder **outside git** (and outside any worktree or AI-tool session
folder), for example `C:\SreDemo`. It holds everything private: your skin, saved
presenter context, configuration backups, exports and evidence.

Copy `config\demo-skin.json` into it as `sre-skin.json` and change only what differs
from your live Arc estate: the name prefix, region, machine names and customer labels
([reskin guide](reskin-guide.md)). The tracked skins use fictional names; never put
real ones in them.

Check the skin without touching Azure. This validates it against the schema and
renders the exact configuration the build will apply:

```powershell
.\scripts\Initialize-SreConfiguration.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json
```

## 3. Preview and build

Every command below takes the same three inputs, so they're written once here and
shown as `<THREE_INPUTS>`:
`-SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json`.

```powershell
# Preview. Nothing is deployed.
.\scripts\Deploy-SreAgent.ps1 <THREE_INPUTS> -WhatIf

# Build. This starts the paid meter (4 Azure Agent Units per hour).
.\scripts\Deploy-SreAgent.ps1 <THREE_INPUTS> `
  -ApproveParentCreation -GrantAzureMonitorAlertAccess `
  -ConfigurationBackupPath <NEW_FILE_OUTSIDE_REPO.json>
```

A first-build preview ends with "What-if complete. No resources were deployed.", lists
five resources to create and reports six `Unsupported` role assignments (their IDs
depend on the identity that doesn't exist yet). Anything else is unexpected: stop and
check it ([what to expect](sre-response-plan-automation.md#what-to-expect-previews-and-durations)).

The build creates the agent, then applies and read-back-verifies its configuration. If
it is interrupted after the agent exists, don't rerun it; see
[Build](build-and-lifecycle.md#build).

When it finishes, open the agent in the SRE portal once and let its welcome thread
finish.

## 4. Verify

```powershell
.\scripts\Test-SreReadiness.ps1 <THREE_INPUTS> -DesiredState Active
```

Every required check must pass. Exit code 0 is pass, 1 is fail and 2 is still pending
(run it again in a minute). A failed row names what's wrong; the usual causes are a
missing Container App or LOB alert, or the Azure Monitor grant.

## 5. Run your first incident

Once readiness passes, run the [T09 runbook](t09-native-containerapp-closed-loop.md).
It briefly breaks the demo Container App, waits for the alert, then for the agent's
proposed fix:

1. Open the agent's **Incidents** view in the SRE portal before the fault fires.
2. The Review card typically appears about 7 to 10 minutes after the fault. Allow up to
   20 minutes before you give up on it.
3. Read the exact command on the card, then click **Approve**
   ([where](t09-native-containerapp-closed-loop.md#7-approve-the-governed-fix)).
4. The app recovers and the agent writes its RCA.

If you'd rather not wait for the card, reset the app yourself with
`Invoke-NativeContainerAppFault.ps1 -State Repair`. That is a manual reset, not an
agent repair. **Deny the old card or leave it alone; never approve it afterwards.** It
stays approvable, and approving it later would run the agent's write against an app you
have already changed.

## 6. Present it

Save the names and IDs from your build output into `.local\demo-context.json`, then run
`.\scripts\New-PresenterRunsheet.ps1`. It writes `.local\presenter-runsheet.md`, your
script for the SRE half of the demo. [How and what goes in the context](ai-deploy-handbook.md#your-presenter-guide).

## 7. Add more demos

Run `.\scripts\Select-SreScenarios.ps1 -List` to see every scenario, `-Describe <id>` for the
questions to ask your customer and what each costs, or `-Signals ops, infra, servers-arc` to
rank them for the room ([choosing a demo](choosing-a-demo.md)). Then
`.\scripts\Select-SreScenarios.ps1 -Select <ids> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json`
(add `-WhatIf` to preview) writes the switches into your private skin, adds what each scenario
requires and prints what will be built, the lead times, the cost, the Approve clicks and what is
still to build. It refuses a scenario that isn't built yet.

Each of these has prerequisites, so read its page before you build:

- `T12` needs a `release` section in your skin, a published copy of the app repository
  and the ticketing workload deployed **before** the agent (with a 30-minute lead time
  for a role to take effect), plus a one-time GitHub sign-in ([runbook](t12-friday-release.md#prerequisites)).
- `PROACTIVE` also needs `T12`. `ARC` also needs `T11` and the `High` access level.
- `ASK` and `MEMORY` need nothing else.

You can also add the switches to `sre.requiredScenarios` in your private skin by hand. On a
new build they apply with everything else. On a running agent, preview with
`Initialize-SreConfiguration.ps1 -Inspect`, then apply with a new `-BackupPath` outside
the repo ([how](sre-response-plan-automation.md#render-inspect-and-apply)).
The demo menu is in the [root README](../README.md#pick-your-demo). Build only what you
choose: a skin that lists only `ASK`, for example, builds no Container App or LOB checks.
Readiness fails clearly when a scenario you chose needs the Arc estate and its resource group
isn't there.

## 8. Stop paying for it

Park the agent when you're done: [park, wake and remove](build-and-lifecycle.md#park-wake-and-remove).
Save the identity principal ID first; the verification step needs it.

## If something goes wrong

- **Stop on any denial, failed read or ambiguous write.** Read the state back before
  trying again: `Initialize-SreConfiguration.ps1 -Inspect`. Configuration writes are
  sent once and verified by polling, never replayed blindly.
- **Readiness row failing?** [Troubleshooting](sre-response-plan-automation.md#post-write-visibility-and-troubleshooting).
- **Scenario-specific problems** are in the Troubleshooting section of each demo page.
