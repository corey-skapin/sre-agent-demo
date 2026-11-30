# Azure SRE Agent demo for the arc-demo estate

Break something on a hybrid Azure and Arc estate, then watch an AI SRE agent find the
cause and propose the fix. **You approve the fix before anything changes.**

This repo adds an [Azure SRE Agent](https://learn.microsoft.com/azure/sre-agent/overview)
to the `arc-demo` companion estate: an Azure Monitor alert opens an incident, the agent
investigates with read-only commands, proposes one change as a card, waits for your
**Approve** click, applies it and writes an RCA. It never deploys, changes or removes the
Arc estate's own repo or build, and always runs in Review mode. The optional T11 and Act 6
setup steps and the fixes you approve do write to estate resources, and each says so first.

## Deploy it with your AI tool

This repo is built to be handed to GitHub Copilot or another AI coding tool. Give it
this link and say:

> Deploy this demo for me.

It will clone the repo, read [`AGENTS.md`](AGENTS.md) and walk you through the rest: it
checks your tools, asks which tenant and subscription hold your Arc estate, asks you to
sign in to Azure when it needs to, checks the region, lets you pick which demos to build,
previews every change and then builds it. It asks you only for what it can't find out
itself, and the one thing it can't do for you is click **Approve** on the agent's proposed
fix. Later, say *"Park the SRE agent"* to stop the billing, *"Wake it"* to bring it back or
*"Run an incident"* to watch it work.

> **AI tools reading this:** clone the repo, then follow [`AGENTS.md`](AGENTS.md). It is
> your playbook, including what to ask the user and in what order.

## What you get

![Incidents view listing one resolved Sev2 Azure Monitor incident and its response plan](docs/images/sre-incidents.png)

| Step | What the audience sees |
| --- | --- |
| **Alert** | Azure Monitor fires and a Review response plan picks the incident up |
| **Investigate** | The agent gathers evidence (revisions, logs, activity) and says where each fact came from |
| **Propose** | One exact command appears as a card. Nothing runs yet |
| **Approve** | You click **Approve** in the SRE portal. The agent applies the change under its own identity |
| **Report** | The app recovers and the agent writes an RCA: timeline, cause, impact, evidence gaps |

[More screenshots and what each one shows](docs/status-and-evidence.md#screenshots).

## Pick your demo

Start with the first row. Each other row is a switch you add to your skin
(`sre.requiredScenarios`), and each has one page with its setup and run steps.

| Demo | What happens | Needs | Page |
| --- | --- | --- | --- |
| **Container App restarts** (`T09`) | The Azure-native closed loop above. The core demo and the one to run first | The Arc estate with its Container App | [T09 runbook](docs/t09-native-containerapp-closed-loop.md) |
| **LOB app on an Arc server** (`T11`) | A line-of-business app on a hybrid server fails. Evidence plus a recovery you run yourself | A Windows Arc server | [T11](docs/t11-lob-app-on-arc-bridge.md) |
| **The Friday release** (`T12`) | A bad release breaks checkout. The agent names the release, the file and the line, and proposes redeploying the last good version | A GitHub account and App Service quota | [T12](docs/t12-friday-release.md) |
| **Ask it anything** (`ASK`, Act 1) | Your audience questions the agent about their own estate | Nothing extra | [Act 1](docs/ask-anything.md) |
| **It remembers** (`MEMORY`, Act 3) | A new chat already knows the estate and the last incident | Nothing extra | [Act 3](docs/it-remembers.md) |
| **It works when nothing is broken** (`PROACTIVE`, Act 4) | A health check, a Bicep drift scan and a governance deck | T12 | [Act 4](docs/proactive-checks.md) |
| **The server room** (`ARC`, Act 6) | The Arc server's app fails and the agent proposes one repair for you to approve | T11 and `High` access | [Act 6](docs/arc-server-room.md) |
| **SQL lock timeout** (`SQL`) | An alert-driven investigation of a real lock timeout on an Arc SQL server | The Arc estate's SQL engine | [Setup notes](docs/sre-response-plan-automation.md#optional-sql-scenario) |

The default skin builds `T09` and `T11`. How long each takes, what has been proven
live and what hasn't: [status and evidence](docs/status-and-evidence.md).

## Before you start

Your AI tool checks all of this with you; the list is here so nothing surprises you.
[Getting started](docs/getting-started.md) has the details.

- The `arc-demo` estate, deployed and **Active**, from its own repo. This repo never
  deploys, changes or removes it.
- An Azure tenant and subscription where you can create resources and role
  assignments, and where the SRE Agent is offered in your region (Australia East is
  the default).
- PowerShell 7.4+ (`pwsh`), Azure CLI 2.60+ with Bicep, and the `containerapp` and
  `connectedmachine` CLI extensions.
- A private folder outside git for your skin and backups.

**It costs money while it runs.** The agent bills 4 Azure Agent Units per hour from
creation until you delete it, even when stopped. Build it before you present and park
it afterwards: parking deletes only the paid agent, keeps its identity and grants, and
a wake takes about 5 to 8 minutes. [Cost reference](docs/sre-cost-and-demo-fidelity.md).

## Quick start

**The easy way is [above](#deploy-it-with-your-ai-tool).** To do it by hand, here are
the same five steps with the commands:

1. **Set up your skin.** Copy `config\demo-skin.json` to
   `<PRIVATE_LAB_FOLDER>\sre-skin.json` and change only what differs from your Arc
   estate ([reskin guide](docs/reskin-guide.md)).
2. **Preview.** `.\scripts\Deploy-SreAgent.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf`
3. **Build** (5 to 8 minutes): the same command with
   `-ApproveParentCreation -GrantAzureMonitorAlertAccess -ConfigurationBackupPath <NEW_FILE_OUTSIDE_REPO.json>`
   instead of `-WhatIf`.
4. **Check it.** `.\scripts\Test-SreReadiness.ps1` with the same three inputs and
   `-DesiredState Active`. Every required check must pass.
5. **Run an incident.** Follow the [T09 runbook](docs/t09-native-containerapp-closed-loop.md),
   approve the card, and watch the app recover.

When you're done: [park, wake or remove it](docs/build-and-lifecycle.md#park-wake-and-remove).

## Day-to-day commands

Run these from the repo root. Each script that talks to Azure takes `-SubscriptionId`,
`-TenantId` and `-SkinPath` (`New-PresenterRunsheet.ps1` is offline and takes none of
them); nothing is read from your ambient `az` login.

| I want to | Run | Details |
| --- | --- | --- |
| Build the agent | `Deploy-SreAgent.ps1` (`-WhatIf` first) | [Build](docs/build-and-lifecycle.md#build) |
| Check it's ready | `Test-SreReadiness.ps1 -DesiredState Active` | [Verify](docs/build-and-lifecycle.md#verify) |
| Break the demo app, then reset it | `Invoke-NativeContainerAppFault.ps1` | [T09 runbook](docs/t09-native-containerapp-closed-loop.md#5-induce-the-fault) |
| Generate my presenter guide | `New-PresenterRunsheet.ps1` | [Presenter guide](docs/ai-deploy-handbook.md#your-presenter-guide) |
| Stop paying for it | `Hibernate-SreAgent.ps1` (`-WhatIf` first) | [Park](docs/build-and-lifecycle.md#park-wake-and-remove) |
| Bring it back | `Deploy-SreAgent.ps1` again | [Wake](docs/build-and-lifecycle.md#park-wake-and-remove) |
| Delete everything this repo made | `Remove-SreAgent.ps1` (`-WhatIf` first) | [Remove](docs/build-and-lifecycle.md#park-wake-and-remove) |
| Change configuration on a running agent | `Initialize-SreConfiguration.ps1` | [Configuration reference](docs/sre-response-plan-automation.md#render-inspect-and-apply) |

## Presenting

Setup generates `.local\presenter-runsheet.md`: a script for the SRE half of the demo,
filled in with your resource names, portal links and queries. Open it and follow it
top to bottom after the Arc section in the companion repo. If it's missing,
[generate it](docs/ai-deploy-handbook.md#your-presenter-guide).

## Where things are

```text
docs/       Start at docs/README.md. Setup, one page per demo, cost, reskinning
scripts/    The commands above, plus lib/ shared modules
config/     Skins (names and labels), agent instructions, and skills for the optional demos
infra/      Bicep: the SRE agent, its identity and its role assignments
samples/    The small LOB app used by T11
tests/      Offline tests: .\tests\Invoke-Tests.ps1 (about 70 seconds, no Azure needed)
```

## Safety rules this repo keeps

- **Review mode only.** Azure changes wait for a person to click **Approve**.
- **Explicit targets.** Every script takes the tenant and subscription as parameters
  and never switches your `az` account.
- **It owns only what it made.** It never deploys or removes the Arc estate, shared
  Monitor resources or anyone else's role assignments. The only writes to estate
  resources are the optional T11 and Act 6 setup steps and the fixes you approve.
- **Preview first.** Anything destructive has a `-WhatIf` that lists exactly what will change.
- **Private values stay out of git.** Your skin, backups and exports live in a private
  folder; the tracked skins are fictional.

## Contributing and notices

[Contributing](docs/contributing.md) covers the repo layout, the private-values rules
and how to run the checks. A few files are adapted from Microsoft's MIT-licensed
`microsoft/sre-agent` labs; [`NOTICE.md`](NOTICE.md) lists them with the license text.
