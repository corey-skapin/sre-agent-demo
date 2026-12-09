# Contributing

Notes for changing this repo, not for running the demo.

## Layout

```text
infra/
  main.bicep                      Subscription-scope composition and RBAC over the existing Arc resource groups
  modules/sre-identity.bicep      The retained SRE-only user-assigned identity
  modules/sre-agent.bicep         The disposable parent and Application Insights
  modules/role-assignments.bicep  Resource-group RBAC for the agent identity
  ticketing/                      Optional T12 workload (main, workload, quota probe)
  ticketing/modules/              One placeholder module per scenario slot, each off by default, plus the shared context type
config/
  demo-skin.json                  Fictional default skin (also dummy-customer.demo-skin.json); schema in demo-skin.schema.json
  demo-context.example.json       Fictional presenter context; copy it to .local/demo-context.json
  sre-handler.instructions.txt, sre-sql.instructions.txt, sre-parent-settings.json
                                  Versioned agent instructions and parent settings
  t12/                            T12 instructions, skills, Stop hook, GitHub guard and tool policy
  acts/                           ASK, MEMORY, PROACTIVE and ARC skills, agents, tasks, the Arc repair script and the seed overview
  acts/<slot>/                    One folder per scenario slot (red-team, cross-layer, front-door, friday-blind, friday-prove)
  scenarios/                      The scenario catalog: src/*.json (edit these), catalog.json (built), catalog.schema.json
  runsheet/                       Presenter guide fragments, one for each scenario, plus the shared opening, close and packages
samples/lob-arc-app/              The local T11 app; repository context you can optionally supply
scripts/                          One script per task (below) and lib/ with the shared modules
tests/                            Offline tests
tests/golden/runsheet/            The presenter guides the runsheet fragments must keep producing
docs/                             Start at docs/README.md; images/ holds the screenshots; scenarios/out/ holds the generated diagrams
```

| Script | Task |
| --- | --- |
| `Deploy-SreAgent.ps1` | Builds the parent and, with `-ConfigurationBackupPath`, its configuration |
| `Initialize-SreConfiguration.ps1` | Renders, inspects and applies handler and response-plan configuration |
| `Test-SreReadiness.ps1` | Read-only readiness for `-DesiredState Active`, `Hibernated` or `Removed` |
| `Hibernate-SreAgent.ps1`, `Remove-SreAgent.ps1` | Park the paid parent, or remove everything this repo owns |
| `Grant-SreAzureMonitorAlertAccess.ps1` | The one subscription Monitoring Contributor grant |
| `Select-SreScenarios.ps1` | Lists, describes, recommends and selects scenarios from the catalog, and writes `sre.requiredScenarios` to your private skin; no Azure calls |
| `Update-ScenarioDocs.ps1` | Regenerates the demo tables and `docs\choosing-a-demo.md` from the catalog; `-Check` fails when they are stale |
| `New-PresenterRunsheet.ps1` | Renders `.local/presenter-runsheet.md` from the runsheet fragments; no Azure calls |
| `Invoke-SreDemoRoute.ps1` | Prepares or restores a demo alert rule around a live fault |
| `Invoke-NativeContainerAppFault.ps1` | T09 fault toggle |
| `Invoke-LobArcAppOnArc.ps1`, `New-LobArcAppMonitorAlert.ps1` | T11: deploy and operate the LOB app on an Arc server, and create its alert |
| `Invoke-T10ArcFault.ps1` | Arc-server fault helper (heartbeat, service, disk, CPU, event) with Induce, Reset and Status |
| `Deploy-TicketingWorkload.ps1`, `Remove-TicketingWorkload.ps1` | T12: the ticketing app, its alert and the agent's write grant |
| `Invoke-FridayRelease.ps1`, `Send-ReleaseTraffic.ps1` | T12: release the bad version, and the background checkout traffic it starts and stops |
| `Invoke-ScheduledTask.ps1`, `Invoke-DriftDemo.ps1` | PROACTIVE: run the three scheduled tasks, and start the three harmless drifts |
| `Export-SreAgentFiles.ps1` | MEMORY and PROACTIVE: list or download the agent's notes or a thread's files |
| `Invoke-ArcServerRoom.ps1` | ARC: prepare, check, start, status and reset the server-room scenario |

## Keep private values out of git

Keep tracked examples fictional, and keep your real skin, backups and evidence outside
the checkout. An optional source URL and revision must be supplied together; a
local-sample demo needs neither a repository connection nor a made-up source URL.

`tests\Test-RepoDefaults.ps1` scans every tracked file (staged files count; untracked
ones don't) and rejects non-example UUIDs, real emails, workstation checkout and home
paths, and GitHub links to owners other than `microsoft` or `Azure`. Public Azure role
IDs and synthetic test IDs are allowed. These checks aren't a complete detector of
customer context or secrets: review all tracked changes and do a bounded secret check
before you share the repo. Cleaning the tree doesn't rewrite Git history, author metadata,
hosting ownership or earlier PR content.

## Checks

```powershell
.\tests\Invoke-Tests.ps1
az bicep build --file .\infra\main.bicep
```

A passing test run ends with `ALL OFFLINE TEST SUITES PASSED` and exit code 0. The
`WARNING` and `What if` lines above it are expected mock output. It takes about 70
seconds on a quiet machine and 145 to 210 seconds on a busy one, so allow four minutes.
Run it with output redirected to a file and read the file when it finishes.

CI runs the same suite plus PSScriptAnalyzer on `scripts` (fails on Error severity only),
an offline Bicep build and markdownlint on the Markdown files. None of these makes a
cloud call, so they are not a live smoke test. On Windows, the shared CLI helper runs the
Azure CLI's bundled Python rather than a shell command string and fails explicitly if that
runtime is missing.

## Editing the docs

- Write in plain second person for the one reader who cloned the repo, usually through an
  AI tool.
- Every page in `docs\` must be linked from [docs/README.md](README.md), or the tests fail.
- The generated presenter guide is assembled from `config\runsheet`, and the companion Arc
  repo splices that guide by its headings. Keep the level-2 headings
  `This afternoon: verified existing investigations`, `Live faults` and steps 1 to 7
  (step 7 exactly `7. Close`). `tests\Test-PresenterRunsheet.ps1` checks this, and
  `tests\Test-RunsheetGolden.ps1` compares seven rendered guides with `tests\golden\runsheet`.
  If you change a fragment on purpose, run `.\tests\Test-RunsheetGolden.ps1 -Update` and say
  what changed in the pull request.
- The scenario list lives in one place, `config\scenarios\src`. Edit it, then run
  `python docs/scenarios/build-catalog.py`, `python docs/scenarios/out/build-diagrams.py`,
  `python docs/scenarios/out/bundle.py` and `.\scripts\Update-ScenarioDocs.ps1`, and commit
  the output. CI fails if any generated file differs. The README and docs demo tables and
  `docs\choosing-a-demo.md` are generated; don't edit them by hand. `docs\status-and-evidence.md`
  stays hand-written run history: the catalog records only `existing` or `to-build`, never run counts or dates. A new scenario needs a
  switch (`switchTraits`, the skin schema and `Test-SreScenarios.ps1` agree on the list), a
  docs page or a "not yet written" marker, a runsheet fragment and a diagram.
  [Adding a scenario](#adding-a-scenario) says how to do all of it without editing the shared lists.
- Several tests and the generated guide link to specific pages and anchors in `docs\`.
  Rename or move a page only together with those tests.
- `AGENTS.md` is limited to 100 lines with no ISO dates. Put new rules and dated evidence
  in `docs\`.

## Adding a scenario

Three scenarios (red team, cross-layer, front door) and two Friday release depths (blind, prove) are registered but not built. Registering
them was done once, so building one means adding files, not editing shared lists. This section is everything you need to build one, on
its own branch, while the others are built on theirs.

### What is registered

| You build | You name it in a skin | Slot | Name | The catalog file you flip when it works |
| --- | --- | --- | --- | --- |
| Red team | `REDTEAM` in `sre.requiredScenarios` | `red-team` | `RedTeam` | `config/scenarios/src/red-team.json` |
| Cross-layer | `T13` in `sre.requiredScenarios` | `cross-layer` | `CrossLayer` | `config/scenarios/src/cross-layer.json` |
| Front door | `FRONTDOOR` in `sre.requiredScenarios` | `front-door` | `FrontDoor` | `config/scenarios/src/front-door.json` |
| Friday blind depth | `"fridayDepth": "blind"` in `sre` | `friday-blind` | `FridayBlind` | the blind depth's `state` in `config/scenarios/src/friday-release.json` |
| Friday prove depth | `"fridayDepth": "prove"` in `sre` | `friday-prove` | `FridayProve` | the prove depth's `state` in `config/scenarios/src/friday-release.json` |

All five need `T12` (the schema and the catalog say so), because they build on the ticketing workload and its group.

The Friday depths are one option, not two more switches, because they are alternatives of one scenario and are never combined: a single
`sre.fridayDepth` (`rollback` by default, then `blind` or `prove`) cannot name an impossible mix. `rollback` is today's demo and has no slot.
The runsheet picks a depth's fragment from the saved guide's `fridayDepth`, so a depth is catalog data too.

### Your files

A slot is a name. Shared code finds your files at paths built from it (`<id>` is the slot and `<Name>` its PascalCase name, both in the table above):

| You own | Path | Today it holds |
| --- | --- | --- |
| Runner | `scripts/Invoke-<Name>.ps1` | A stub that throws "not built". Replace it |
| Code | `scripts/lib/Sre<Name>.psm1`, and any `scripts/lib/Sre<Name>*.psm1` you add | A stub that exports one guard. Replace it |
| Tests | `tests/Test-<Name>.ps1`, and any `tests/Test-<Name>*.ps1` you add | A stub test that checks the stub refuses. Replace it |
| Page | `docs/red-team.md`, `docs/t13-cross-layer.md`, `docs/front-door.md`, `docs/friday-blind.md` or `docs/friday-prove.md` | A page marked not built. Replace it |
| Runsheet fragment | `config/runsheet/<id>.md` | A "not built yet" stub the catalog already claims. Replace it |
| Agent configuration | `config/acts/<id>/` | A README. Add `skills/*.md`, `agents/*.md`, `tasks/*.md`, `instructions.txt` and `tool-policy.json` |
| Bicep | `infra/ticketing/modules/<id>.bicep` | A placeholder that creates nothing. Replace its body |
| Catalog | `config/scenarios/src/<id>.json` (a depth: its entry in `friday-release.json`) | The scenario's data. Flip its state last |

Add as many new files as you like under those names. Everything else is shared (see [Shared files](#shared-files)). The stubs are in no
presenter guide and are not listed as available: the catalog says `to-build`, and `Select-SreScenarios.ps1` refuses them.

### What a registered scenario does until it is built

The skin schema accepts the name, so you can develop against it. Nothing is deployed or applied for it: `Deploy-SreAgent.ps1`,
`Deploy-TicketingWorkload.ps1`, `Initialize-SreConfiguration.ps1 -Inspect` and `-Apply`, and `Test-SreReadiness.ps1` refuse a skin that
turns on a slot whose catalog state is `to-build`. Previews work: `-WhatIf` warns instead of refusing, and `Initialize-SreConfiguration.ps1`
with neither `-Inspect` nor `-Apply` renders your skills, agents, tasks, instructions and policy. To run your work live from your branch,
flip the state on your branch (the last steps below), and do not merge the flip before the scenario has run live once.

### The one registration line

There is nothing to register: the switch, its schema entry, its slot and its dependency on `T12` exist. The one line you change in a shared
place is `"state": "to-build"` to `"existing"` in your own catalog file, with the generated files that follow from it.

### Hooks

Everything your module adds that shared code calls is a hook: an exported function named for your slot, found by name and called with only
the parameters it declares. All are optional. Shared code loads your module itself, so import what you use (`SreRuntime.psm1`, `SreDataPlane.psm1`).

| Function in `scripts/lib/Sre<Name>.psm1` | Called by | It gets | It returns |
| --- | --- | --- | --- |
| `Get-Sre<Name>ActsSettings` | Rendering `config/acts/<id>` | `-Skin`, `-SubscriptionId` | `@{ tokens = @{ name = 'value' }; flags = @{ NAME = $true } }` for `{name}` tokens and `<!-- NAME -->` blocks in your files |
| `Get-Sre<Name>TicketingSettings` | `Deploy-TicketingWorkload.ps1` | `-Skin`, `-SubscriptionId` | A hashtable (empty is fine). Returning one turns your Bicep module on and passes it as `settings`; returning nothing leaves the module out |
| `Get-Sre<Name>Plan` | `Initialize-SreConfiguration.ps1 -Inspect` | `-Context`, `-Desired` | What your Apply would write, from reads only |
| `Get-Sre<Name>ResponsePlan` | `Get-SreDesiredConfiguration`, so Apply, `-Inspect` and readiness | `-Skin`, `-SubscriptionId`, `-HandlerName` (the Friday release handler's name) | Response plans for the slot's own alert: hashtables shaped like the T12 plan (`scenario`, `name`, `type`, `tags`, `properties`), Review mode only, with a title keyword that overlaps no other plan. They join the desired configuration, so the core reconcile writes them with its backup and read-back and the routing-conflict check treats them as owned. A plan made in an `Apply` hook is reported as an unowned enabled plan by the next apply |
| `Invoke-Sre<Name>Apply` | `Initialize-SreConfiguration.ps1 -Apply`, after the acts stage | `-Context`, `-Desired`, `-BackupPath`, `-WhatIf` | A hashtable of what changed |
| `Get-Sre<Name>ReadinessCheck` | `Test-SreReadiness.ps1 -DesiredState Active` | `-Skin`, `-SubscriptionId`, `-DataContext` | Readiness rows (below) |
| `Invoke-Sre<Name>PreRemove` | `Remove-TicketingWorkload.ps1`, before it deletes the group | `-Skin`, `-SubscriptionId`, `-ResourceGroup`, `-WhatIf` | Anything. Use it for what would block the delete, such as a lock |
| `Get-Sre<Name>KnownGrants` | `Deploy-SreAgent.ps1`, `Hibernate-SreAgent.ps1` and `Test-SreReadiness.ps1`, for a grant your Bicep gives the SRE identity | `-Skin`, `-SubscriptionId` | Objects with `scope`, `roleId` and `purpose`. Without it, a wake refuses the retained identity for holding a grant it does not know |

### Agent configuration

Put files in `config/acts/<id>/` and the apply picks them up, in the same stages as every other scenario, with no edit to a central list:

| File | Becomes | Rules |
| --- | --- | --- |
| `skills/<name>.md` | A skill | Front matter `name` (equal to the file name) and `description` |
| `agents/<name>.md` | A custom agent | Front matter `name`, `description` and `tools`. It may not hold `RunAzCliWriteCommands` or a GitHub tool |
| `tasks/<name>.md` | A scheduled task | Front matter `name`, `description`, `cron` (five fields) and `agent` (one of your agents, or the Friday release handler). Review mode, created paused |
| `instructions.txt` | The end of the Friday release handler's instructions | Plain text. Nothing is removed from the handler |
| `tool-policy.json` | The T12 tool policy | Only `ask` and `deny` lists. An `allow` list is refused, and nothing is removed from the T12 policy. One exception: a `narrow` list of `{ "rule": ..., "to": [...] }` entries replaces a broad `deny` rule another slot added (when both slots are on) with specific ones that start with the same command prefix, and does nothing when that rule is absent |

Your files can use `{customerName}`, `{appName}`, `{appGroup}`, `{workspaceId}` and the other tokens that `Get-SreActsSettings` in
`scripts/lib/SreActs.psm1` builds, plus the ones your `ActsSettings` hook adds. A name has to be unique across every module and slot you turn
on. Whatever the files cannot say, your `Apply` hook writes.

The order of the whole apply (`Initialize-SreConfiguration.ps1 -Apply`), which your files and hooks join:

1. T12, stage Before: the GitHub tool policy (with your `ask` and `deny` rules), the repository-only instruction, the release skills and the Stop hook.
2. The core reconcile: the base handler, the release handler (with your `instructions.txt`), your agents and the response plans.
3. The acts stage: your skills and your tasks (each created paused), then the notes seed.
4. Your `Apply` hook.
5. T12, stage After: the code repository connection, which can wait on a person.

Every write you make follows the rules the existing stages follow:

- Read first and change only what differs, so a second run changes nothing.
- Back up what you read before you write, outside the repository, to a new file. `Write-SreSlotBackup` does it from `-BackupPath` and never overwrites.
- Verify by reading again. Do not report a write you have not read back.
- If a write times out or its outcome is unclear, read the state back (`Initialize-SreConfiguration.ps1 -Inspect`) before you try again. Never resend a write blindly.
- Never delete. Add and update only what you own.
- Review mode only, for the agent and for every plan or task. Keep the GitHub `ask` policy. No Autonomous mode, no `allow` rule that widens it, and no new grant without the owner's approval.

### Readiness rows

Return rows from `Get-Sre<Name>ReadinessCheck`, from reads only: no fault, no guest command, no write. Each row is a hashtable with `id`,
`resourceId`, `status` (`pass`, `fail`, `pending` or `skipped`), `expected`, `observed`, `message` and `required`. Start every `id` with your
prefix: `REDTEAM-`, `T13-` or `FRONTDOOR-`, or `T12-BLIND-` or `T12-PROVE-` for a depth. A row with another prefix is reported as a failing
`<prefix>-readiness-shape` row. Make a row `required` only when the scenario cannot run without it. Your skills, agents and tasks already get
the `ACTS-skills` and `ACTS-tasks` rows and the handler row, so do not repeat them. Nothing in `Test-SreReadiness.ps1` changes.

### Bicep

Replace the body of `infra/ticketing/modules/<id>.bicep`. It receives `context` (the ticketing workload: names, the app, the workspace, the
action group, the agent identity and the tags; the shape is `modules/types.bicep`) and `settings` (what your `TicketingSettings` hook
returned). It deploys into the ticketing group, which `Remove-TicketingWorkload.ps1` deletes whole, so tag what you create with `slotTags`
(`sreSlot=<id>`); the group's `sreScenario=T12` tag is what proves this layer owns the group. Do not edit `main.bicep`: it already deploys
your module only when `deploy<Name>` is true, which the deploy script sets only when your hook returns settings, so a default deployment
does not change.

- The scaffold adds no grant. If you need one, say so in your pull request: `tests/Test-TicketingTemplate.ps1` fails on any role it does not know, and the owner approves a new grant.
- Do not read or write the Arc estate (`rg-<prefix>`, `law-<prefix>`) from your scenario. How the agent is based is decided separately.
- Check with `az bicep build --file .\infra\ticketing\main.bicep`.

### Runsheet fragment

The catalog already claims `config/runsheet/<id>.md` (a depth's fragment carries its `depth`), so writing the fragment needs no code. Keep the
heading style of the neighbours. If the fragment needs context values, list their names in your switch's `context` in
`config/scenarios/src/_header.json`. Run `.\tests\Test-RunsheetGolden.ps1`; when a golden or a stub assertion changes on purpose (that test
asserts the red-team stub heading), update it and say what changed.

### Tests

Add `tests/Test-<Name>*.ps1`. `tests/Invoke-Tests.ps1` runs every `tests/Test-*.ps1` by itself, so a new scenario adds a file and edits no
list (a file with a mandatory parameter, such as the compiled-template tests, is skipped there and run by CI). Replace your stub test: it
fails on purpose if the catalog says `existing` while the stub runner is still there. Keep every test offline: mock `az` as the others do, use
loopback only and use only fictional values. Read repo text files with a `-replace` of CRLF to LF before you compare them, because a Windows
checkout can turn LF into CRLF; `.gitattributes` keeps the catalog, the generated diagrams and the goldens LF, so write generated files with LF.

### Flip the catalog to existing

1. Set `status.state` to `existing` in your catalog file (a depth: its `state`) and rewrite `status.summary` without dates or run counts. Give each step an `evidence` of `measured`, `estimate` or `not-measured` instead of `not-built`, and set `links.doc` to your page without "(not yet written)".
2. Replace the stub runner, module, test, page and runsheet fragment. A stub left behind fails its test.
3. Rebuild what is generated: `python docs/scenarios/build-catalog.py`, `python docs/scenarios/out/build-diagrams.py`, `python docs/scenarios/out/bundle.py`, then `.\scripts\Update-ScenarioDocs.ps1`.
4. Run `.\tests\Invoke-Tests.ps1`, PSScriptAnalyzer, markdownlint and the Bicep build (see [Checks](#checks)).
5. Record what ran live in `docs/status-and-evidence.md`, never in the catalog.

### Shared files

These stay shared. Expect a small conflict in them when two scenarios merge, and resolve it as the table says.

| File | Who edits it | Expect a conflict when |
| --- | --- | --- |
| `config/scenarios/catalog.json`, `docs/scenarios/out/*` | Nobody by hand: generated | Always. Take either side, then run the three build commands |
| The demo tables in `README.md` and `docs/README.md`, and `docs/choosing-a-demo.md` | Nobody by hand: `Update-ScenarioDocs.ps1` writes them | Always. Regenerate |
| `config/scenarios/src/friday-release.json` | The two Friday depth streams, each only its own depth's `state` | Both change the status summary sentence about blind and prove. The second to merge rewrites it |
| `config/scenarios/src/_header.json` | You, only your own switch's `context` or `needs` | Rarely |
| `config/demo-skin.schema.json` | You, only to add a skin section your scenario needs (a new property and a new `allOf` rule) | At the end of the property list and of `allOf` |
| `docs/status-and-evidence.md` | You, a new section for your scenario at the end | At the end of the file |
| `docs/ai-deploy-handbook.md`, `docs/reskin-guide.md` | You, only a row for an option you add | In the same table |
| `docs/t12-friday-release.md` | The depth streams, a short pointer to their page | In the same section |
| `tests/Test-RunsheetGolden.ps1` and `tests/golden/runsheet/*` | The stream whose fragment they render (red team) | Only if you change a rendered fragment |
| `tests/Test-TicketingTemplate.ps1` | A stream that adds a role, to update its grant guard | Only if two streams add a grant |
| `config/t12/*` | Nobody: your agent configuration goes in `config/acts/<id>/` | Never, if you follow this page |
| `infra/ticketing/main.bicep`, `workload.bicep` and `modules/types.bicep` | Nobody | Never, if you follow this page |
| `scripts/lib/SreSlots.psm1`, `SreScenarios.psm1`, `SreActs.psm1`, `SreConfiguration.psm1`, `SreReadiness.psm1` and `SreRunsheet.psm1` | Nobody | Never, if you follow this page |
| `scripts/Initialize-SreConfiguration.ps1`, `Deploy-*.ps1`, `Remove-*.ps1`, `Test-SreReadiness.ps1`, `New-PresenterRunsheet.ps1` and `tests/Invoke-Tests.ps1` | Nobody | Never, if you follow this page |
| `AGENTS.md`, `docs/contributing.md` and `.github/workflows/validate.yml` | The owner | Never |

If a hook you need is missing, make the smallest edit to the shared file, say so in your pull request under "Shared files touched", and
expect to rebase. Do not patch around it in your own files.
