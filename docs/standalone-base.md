# Running without Arc servers: a lean arc-demo base

This repo builds on top of the `arc-demo` repo and its deployments. It never creates a
base of its own, and never copies one into resource groups named something else. If a
scenario needs something from the base, you deploy it with the arc-demo repo.

The base for the scenarios that don't touch an Arc server is a **lean arc-demo
estate**: an arc-demo deployment with every workloads toggle off, so there are no VMs.
It was built and used live in the window of 7/12/2026 to 8/12/2026. The build took
about 7 minutes. The agent attached to it, and the Friday release (with its blind and
prove runs), red-team and cross-layer all ran on it. Park and Remove both worked against
it. The NAT gateway and the key vault in its infra group belong to arc-demo, so they
stayed.

## What to deploy

1. **Deploy the base with the arc-demo repo.** Use its full estate, or its own lean
   preset when you only need the scenarios under [Could run on the base](#could-run-on-the-base).
   Ask your AI tool to read arc-demo's `AGENTS.md`: it says how to pick the preset and
   what the deploy needs. This repo doesn't copy those settings, so there is nothing
   here to keep in step with them.
2. **Use the default prefix**, or whatever prefix that deployment used. The groups are
   `rg-<prefix>` and `rg-<prefix>-infra`, the workspace `law-<prefix>` and the Action Group
   `ag-<prefix>`.
3. **Point your SRE skin at it.** In your private skin, set `azure.namePrefix` and
   `azure.location` to the same values as the deployment. The schema still requires
   `sre.targetArcMachine`, so give it any valid name (for example `win-app-01`); nothing
   reads it unless you select a scenario that touches an Arc server, and a lean base has
   none. Choose scenarios with `.\scripts\Select-SreScenarios.ps1 -Select <IDS> -SkinPath
   <PRIVATE_LAB_FOLDER>\sre-skin.json`, then build as in
   [build and lifecycle](build-and-lifecycle.md).
4. **Check it.** `Test-SreReadiness.ps1 -DesiredState Active` adds the row
   `estate-required-by-scenarios`. It fails, and says to deploy the estate with the
   arc-demo repo, when the `rg-<prefix>` group isn't there. It only reads the group:
   it can't tell a lean base from a full one, so don't select a scenario from
   [the list that needs the full estate](#still-need-the-full-estate).

## Why every scenario still needs a base

`Deploy-SreAgent.ps1` looks up the estate's Log Analytics workspace `law-<prefix>` and
Action Group `ag-<prefix>` in `rg-<prefix>`, and `infra/main.bicep` takes both as required
parameters. The agent's Application Insights links to that workspace, and the Action
Group goes into its knowledge graph as the Azure Monitor incident seam. Its roles are
granted on `rg-<prefix>` and `rg-<prefix>-infra`. A lean base gives it all of that
without any Arc server. The Friday release's ticketing workload brings its own workspace
and Action Group (`law-<prefix>-ticketing`, `ag-<prefix>-ticketing`); the agent only
needs the base to attach to.

## Which scenarios

The catalog marks each scenario with `needs.arc.target`: whether the target design needs
the Arc servers. These lists come from it.

### Could run on the base

- `friday-release`: brings its own workspace, Action Group and alert; it needs the base only for the agent's attachment points.
- `it-remembers`: needs only a finished incident on the agent, so it follows whatever incident you ran.
- `nothing-broken`: reads the ticketing web app from the Friday release.
- `ask-anything`: the questions about Azure resources work; the questions about Arc servers need the full estate awake, so on a lean base leave them out of the room.
- `cross-layer` and `red-team`: ran on a lean base. `front-door` is not built yet; it inherits the Friday release's dependency.

### Still need the full estate

- `server-room`: the Windows Arc server is the scenario.
- `base-investigations`: the Container App, the SQL engine and their alerts come from the full estate.

## Cost drivers

No price is stated here: check current Azure pricing. A lean base is cheaper than the full
estate because it has no VMs, but these still bill while they exist:

| Driver | Owned by | Stops billing when |
| --- | --- | --- |
| The agent: 4 Azure Agent Units per hour from creation to deletion, even when stopped | This repo | You park it (`Hibernate-SreAgent.ps1`) |
| The NAT gateway and its public IP | The arc-demo deployment | arc-demo removes the base |
| Log Analytics ingestion into `law-<prefix>` | The arc-demo deployment | The base is removed, or nothing is sending data |
| The web app plan for the Friday release (`T12`) | This repo's ticketing workload | You run `Remove-TicketingWorkload.ps1` |

The key vault in the infra group also belongs to arc-demo, so check its pricing with the
rest. The billing assumptions for this repo's own layer are in the
[cost reference](sre-cost-and-demo-fidelity.md).

## Park, wake and remove

This repo's scripts only ever remove what this repo owns: the agent, the ticketing
workload, and the agent's identity and diagnostics. They never remove the base.

- **Park** deletes only the paid parent and keeps its identity and grants. The base stays.
- **Wake** the base first if it is parked, then run the same build command again.
- **Remove the base** only with arc-demo's own `Remove-ArcDemo`, and only if you built it
  solely for this demo. Never remove a base that is shared or already in use. Park or
  remove the agent first. The full order is in
  [teardown order](build-and-lifecycle.md#teardown-order).

## What is unverified

1. **Other regions and subscriptions.** The lean base was proven in one live window.
2. **`ask-anything` on a lean base.** It should say there are no Arc servers when asked
   about them; that was not tested.
3. **`front-door`.** It isn't built, so it has not run on a lean base.
4. **The lean preset's exact name and settings.** arc-demo owns them and they can change,
   which is why this repo doesn't pin them.
5. **Cost per day.** It isn't measured here. The table names the drivers, not amounts.
6. **A full estate and a lean one in one subscription.** Not tried; use one prefix per base.

## The stand-alone base design: not pursued

An earlier proposal had this repo create its own small base (`rg-<prefix>-base` with a
workspace and an Action Group, a `Deploy-StandaloneBase.ps1` script and a `base.mode`
skin value). It is rejected, and none of it was built. This repo exists to sit on top of
arc-demo. A second base would copy resources arc-demo already deploys under other names,
drift from it, and put a removal path for shared infrastructure in this repo. The lean
preset in arc-demo gives the same result with one owner.
