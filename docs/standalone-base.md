# A stand-alone base without Arc (design only)

This page is a proposal. Nothing here is built, and none of it has run against a real
subscription: it was written offline, from the scripts, the Bicep and the
[scenario catalog](../config/scenarios/catalog.json). Where a step depends on how Azure
behaves, it says so under [what is unverified](#what-is-unverified) rather than guessing.

## The problem

Every scenario in the catalog needs the `arc-demo` estate today (`needs.arc.today`), even
the ones that never touch an Arc server. The reason is not the servers. It is what the agent's
own build reads from the estate:

- `Deploy-SreAgent.ps1` looks up the estate's Log Analytics workspace `law-<prefix>` and
  Action Group `ag-<prefix>` in the group `rg-<prefix>`, and `infra/main.bicep` takes both as
  required parameters. The agent's Application Insights links to that workspace, and the
  Action Group goes into the agent's knowledge graph as its Azure Monitor incident seam.
- The agent's roles are granted on `rg-<prefix>` and `rg-<prefix>-infra`, and those groups are
  its managed resources.

The Friday release does not share the estate's workspace or Action Group: its ticketing
workload builds its own (`law-<prefix>-ticketing`, `ag-<prefix>-ticketing`). So if you only want
the Friday release, you still have to deploy, wake and wait for an Arc estate purely so the
agent has somewhere to attach. Readiness now says so plainly: `estate-required-by-scenarios`
fails when a scenario you chose needs the estate and its group is missing. A small base would
let the scenarios that don't use Arc servers run on their own.

## Which scenarios could use it

The catalog marks each scenario with `needs.arc.target`: whether the target design still
needs the estate. These come straight from it.

### Could run on the base

- `friday-release`: brings its own workspace, Action Group and alert; it needs the base only for the agent's attachment points.
- `it-remembers`: needs only a finished incident on the agent, so it follows whatever incident you ran.
- `nothing-broken`: reads the ticketing web app from the Friday release.
- `ask-anything`: the questions about Azure resources work; the questions about Arc servers need the estate awake, so on a base they answer "no Arc estate" and you leave them out of the room.
- `cross-layer`, `front-door` and `red-team`: not built. They inherit the Friday release's dependency, so they could use the base once they exist.

### Still need the Arc estate

- `server-room`: the Windows Arc server is the scenario.
- `base-investigations`: the Container App, the SQL engine and their alerts come from the estate.

## What the base would create

One resource group and two resources, owned by this repo and tagged so a script can tell them
from anything else.

| Resource | Proposed name | Why |
| --- | --- | --- |
| Resource group | `rg-<prefix>-base` | Keeps the base apart from the Arc groups, so removing it can never touch the estate |
| Log Analytics workspace | `law-<prefix>-base` | The agent's Application Insights and its diagnostics have something to link to |
| Action Group | `ag-<prefix>-base` | The Azure Monitor incident seam in the agent's knowledge graph needs one to point at |

It would not create an Arc machine, a data collection rule, a Container App or a SQL engine.
Names end in `-base` so they never collide with an estate that exists beside them. No prices
are stated here: Log Analytics bills for data ingested and the Action Group has no standing
charge, but check current Azure pricing before you rely on either.

## What changes in the scripts

Nothing changes for a skin that doesn't ask for it. A new skin value, say `base.mode`
(`arc`, the default, or `standalone`), would switch the lookups.

- **A new script, `Deploy-StandaloneBase.ps1`,** with `-WhatIf` first, creating the group,
  workspace and Action Group from a small Bicep file in `infra/base`. It would stamp ownership
  tags the way the ticketing workload does, and refuse to touch a group it can't identify.
  The ticketing workload needs no change: it already builds its own workspace and Action Group.
- **Deploy.** `Deploy-SreAgent.ps1` would read the workspace and Action Group from the base
  group, and `infra/main.bicep` would take the base group instead of the Arc group and the
  infra group. Role assignments move to the base group and the ticketing group. This is the
  largest change, because the template currently requires both Arc groups.
- **Readiness.** `estate-required-by-scenarios` would read `needs.arc.target` in standalone
  mode: a scenario with `target: false` passes without the estate, and one with
  `target: true` (`server-room`, `base-investigations`) fails with a message that says the
  base can't run it. The `rbac-` rows would check the base group instead of the two Arc groups.
- **Selector.** `Select-SreScenarios.ps1` would refuse a standalone skin that names a scenario
  the base can't run, with the same kind of message it gives for a scenario that isn't built.
- **Presenter guide.** No change: it already holds only the scenarios you selected.

## Park, wake and remove

- **Park** is unchanged: it deletes only the paid parent and keeps the identity and grants. The
  base stays, because the Friday release's web app and alert depend on it.
- **Wake** reads the base the way it reads the estate today, and skips the "wake Arc first" step.
- **Remove** would add the base group to what `Remove-SreAgent.ps1` deletes, but only when its
  ownership tag matches, and only after you preview it. The order stays: park, remove the
  ticketing workload, then remove the agent and the base.

## What is unverified

You need a live subscription to answer these, and none of them has been tried:

1. **Does the agent need the estate's Action Group at all, or only some Action Group, to be
   attached?** The estate's group is the one it has always seen; a bare group with no receivers
   would be the first built for this purpose.
2. **Can the agent's Application Insights component link to a workspace that isn't the
   estate's?** Today it links to `law-<prefix>`. The region and the access it needs are unknown.
3. **Is Reader plus Log Analytics Reader on the base group enough for `ask-anything`, and is
   Contributor on it enough for the Friday release's Review-mode fix?** The roles today are
   granted on the Arc groups.
4. **Does the Friday release behave the same, in the times the catalog records (card about 4 to
   6 minutes after the release), when the agent is attached to a base and not an estate?**
   Its alert and workspace are its own, so it should, but that has not been run.
5. **Do the template and the ticketing Bicep accept a base group in place of the Arc group
   without other changes?** This was read from the code, not compiled or deployed.
6. **What does `ask-anything` do when it asks about Arc servers that don't exist?** It should
   say there are none; that is not tested.
7. **Does having both an estate and a base in one subscription cause any name or ownership
   confusion in `Remove-SreAgent.ps1` or readiness?**

## How you would prove it

Build the base and the Friday release on a fresh subscription, with no Arc estate at all. Run
readiness, run the incident once, park, wake, then remove everything and check that nothing is
left. Record the times next to the catalog's measured ones. Until that has been done, the
catalog keeps `needs.arc.today: true` for every scenario and `Select-SreScenarios.ps1` keeps
telling you so.
