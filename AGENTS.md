# Instructions for AI tools

This repo adds an Azure SRE Agent to the companion `arc-demo` Arc estate. Whoever cloned it, or sent you its link, wants
you to deploy and run the demo for them: do the work and ask only for what you can't find out yourself. A request to
build, wake, park, remove or run an incident is the go-ahead: preview it, then do it. If you only have the link, clone
it first.

## First run: "deploy this demo for me"

Go in order. Ask one question at a time, suggest what you found as the default and skip anything the user already told
you. Open by saying what's coming: about an hour with checks, a 5 to 8 minute build, and a paid agent (4 Azure Agent
Units per hour) until it's parked.

1. **Tools.** Check `pwsh --version` (7.4+; Windows PowerShell can't run the scripts), `az --version` (2.60+),
   `az bicep version` and `az extension list` for `containerapp` and `connectedmachine`. Tell the user, then install what's
   missing (`az bicep install`, `az extension add --name <NAME>`). If `pwsh` or `az` is missing, say how to get it and wait.
2. **Tenant and subscription.** Run `az account show`. If it isn't signed in, ask the user to run
   `az login --tenant <TENANT_ID>` and wait; never run it yourself. Ask which tenant and subscription hold the Arc
   estate (suggest the signed-in one or `az account list`) and use only what they confirm. Never run `az account set` or
   `az logout`.
3. **The Arc estate.** It must already be deployed and Active from `arc-demo`; this repo never deploys, changes or
   removes it. List the groups (`az group list --subscription <SUBSCRIPTION_ID>`) and suggest the `rg-<prefix>` pair's
   prefix. No estate: offer arc-demo's full estate (Arc servers; `server-room` and `base-investigations` need it) or its
   [lean preset](https://github.com/corey-skapin/arc-demo/blob/main/docs/lean-base.md) (no VMs, about 7 minutes, enough
   for every other scenario). Deploy either with the arc-demo repo: clone it, follow its
   [AGENTS.md](https://github.com/corey-skapin/arc-demo/blob/main/AGENTS.md), use the same `namePrefix` in this skin and
   wait until it is Active. If they chose `server-room` or `base-investigations`, the lean base is not enough: say so.
4. **Region.** Check the subscription offers the SRE agent in the skin's `azure.location`:
   `az provider show -n Microsoft.App --subscription <SUBSCRIPTION_ID> --query "resourceTypes[?resourceType=='agents'] | [0].locations" -o tsv`
   (display names; compare ignoring spaces and case). Listed: carry on. Fails: probably sign-in or permissions. Nothing or
   only other regions: ask once; never switch region yourself ([Prerequisites](docs/getting-started.md#1-check-what-you-need)).
5. **Which scenarios.** Run `.\scripts\Select-SreScenarios.ps1 -List` (offline) and show it briefly. Ask one question:
   "Which scenarios do you want to deploy, or describe your customer and I'll recommend?" To recommend, ask the
   catalog's fit questions one at a time (industry, who is in the room, estate shape, team and tooling, main pain,
   appetite for preview features, time available), run `-Signals` with what you learn (ids such as `exec`, `ops`,
   `infra`, `servers-arc`, `no-preview`; `-Describe <id>` has the rest), and recommend one to three with reasons. Say
   what each costs, builds and needs from the user, then ask them to confirm. A scenario marked not built can't be built.
6. **Private folder and skin.** Ask where to keep private files (outside the repo and any worktree). Copy
   `config\demo-skin.json` there as `sre-skin.json`; set the name prefix, region, machine names
   (`az connectedmachine list`) and customer labels. Then run
   `Select-SreScenarios.ps1 -Select <IDS> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json` (`-WhatIf` first). It adds what
   each scenario requires, writes `sre.requiredScenarios` and prints what will be built, lead times, cost, Approve
   clicks, what is still to build and preview features: tell the user and fill any section it says is missing. Build only
   what they chose. Validate with `Initialize-SreConfiguration.ps1` (no cloud calls) and pass `-SkinPath` from here on.
7. **Preview, then build** (see Commands). First read each chosen scenario's page: `T09` needs the Container App and its
   alert, `T11` the LOB app and alert from `New-LobArcAppMonitorAlert.ps1 -Action Create` and
   `Invoke-LobArcAppOnArc.ps1 -Action Deploy`; both write to the Arc estate, so say so first. If an agent already
   exists, don't rebuild it: run `Test-SreReadiness.ps1` and `Initialize-SreConfiguration.ps1 -Inspect`.
8. **The user opens the agent in the portal once** so its welcome thread finishes. Then run
   `Test-SreReadiness.ps1 -DesiredState Active`; every required check must pass.
9. **Wrap up.** Offer an incident ([how](docs/ai-deploy-handbook.md#run-one-incident-after-setup-optional)), tell them
   the identity principal ID (they need it to park) and offer the presenter guide.

## Commands

Run from the repo root as `.\scripts\NAME.ps1`, each with `-SubscriptionId`, `-TenantId` and `-SkinPath`
([every option](docs/build-and-lifecycle.md)); `Select-SreScenarios.ps1`, `Update-ScenarioDocs.ps1` and
`New-PresenterRunsheet.ps1` are offline and need no `-SubscriptionId` or `-TenantId`.

- **Build:** `Deploy-SreAgent.ps1 -WhatIf`, show the preview, then
  `Deploy-SreAgent.ps1 -ApproveParentCreation -GrantAzureMonitorAlertAccess -ConfigurationBackupPath <NEW_FILE_OUTSIDE_REPO.json>`.
  It creates the paid parent, then applies and checks the configuration. The grant switch creates the one subscription
  Monitoring Contributor grant Azure Monitor alerts need (a wake finds it retained). If the parent exists and the grant
  is missing, run `Grant-SreAzureMonitorAlertAccess.ps1 -PrincipalId <UAMI_PRINCIPAL_ID>` (`-WhatIf` first).
- **Check:** `Test-SreReadiness.ps1 -DesiredState Active`. After parking or removing, use `Hibernated` or `Removed` with `-PreviousIdentityPrincipalId <SAVED_PRINCIPAL_ID>`.
- **Park:** save the UAMI principal ID, run `Hibernate-SreAgent.ps1 -WhatIf`, show the preview, then run it with
  `-Confirm:$false`. It deletes only the paid parent. Park SRE before Arc. **Wake:** wake Arc first, then run Build
  again; the identity and grants are reused. **Remove:** `Remove-SreAgent.ps1 -WhatIf`, show the preview, then run it
  with `-Confirm:$false` (about 10 minutes).
- **T12 (Friday release):** with `T12` and a `release` section in the skin, run `Deploy-TicketingWorkload.ps1`
  (`-WhatIf` first) and wait 30 minutes after the grant time it prints before Build. The user signs in to GitHub once
  per build (`Initialize-SreConfiguration.ps1 -Apply -GitHubSignIn`) and clicks each **Approve**; keep the GitHub `ask`
  policy. Teardown order: park, `Remove-TicketingWorkload.ps1`, then `Remove-SreAgent.ps1`
  ([runbook](docs/t12-friday-release.md)).
- **Acts:** `ASK`, `MEMORY`, `PROACTIVE` and `ARC` add skills, notes, paused tasks and one Arc repair script, no grant;
  `PROACTIVE` needs `T12`, `ARC` needs `T11`. Run a task or fault only when asked; export notes before parking
  ([Act 4](docs/proactive-checks.md), [Act 6](docs/arc-server-room.md)).
- **Present:** `New-PresenterRunsheet.ps1 -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json`: the guide then holds only
  the scenarios you selected ([how](docs/ai-deploy-handbook.md#your-presenter-guide)).

## Safety

- Preview destructive steps with `-WhatIf` and show the user the preview first. If it has anything you didn't expect, stop and tell them.
- Never delete or change what the scripts don't own (the Arc estate, shared resources, others' role assignments) or what a script refuses.
- Keep secrets, tenant and subscription IDs, emails and private paths out of git; scan your diff and run
  `.\tests\Invoke-Tests.ps1` (offline, allow four minutes) before every commit.
- Keep every response plan in Review mode; never switch the agent to Autonomous. Ask for each approval once.
- If a configuration write times out, read the state back (`Initialize-SreConfiguration.ps1 -Inspect`), never resend it blindly.
- Describe portal steps only from current Microsoft Learn or controls you have seen, and don't invent prices
  ([cost reference](docs/sre-cost-and-demo-fidelity.md)).
- To build a new scenario rather than run one, follow [Adding a scenario](docs/contributing.md#adding-a-scenario).

## The step that stays with the user: Approve

In Review mode the agent investigates, proposes a change, then waits for the user to click **Approve** in the SRE
portal. You can't click it, and no chat message approves it. Tell them when the card is waiting and
[where to find it](docs/t09-native-containerapp-closed-loop.md#7-approve-the-governed-fix). If they'd rather not wait,
reset the app with `Invoke-NativeContainerAppFault.ps1 -State Repair`, tell them the old card is stale and to Deny it,
never approve it later.
