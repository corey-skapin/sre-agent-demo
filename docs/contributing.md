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
config/
  demo-skin.json                  Fictional default skin (also dummy-customer.demo-skin.json); schema in demo-skin.schema.json
  demo-context.example.json       Fictional presenter context; copy it to .local/demo-context.json
  sre-handler.instructions.txt, sre-sql.instructions.txt, sre-parent-settings.json
                                  Versioned agent instructions and parent settings
  t12/                            T12 instructions, skills, Stop hook, GitHub guard and tool policy
  acts/                           ASK, MEMORY, PROACTIVE and ARC skills, agents, tasks, the Arc repair script and the seed overview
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
- Several tests and the generated guide link to specific pages and anchors in `docs\`.
  Rename or move a page only together with those tests.
- `AGENTS.md` is limited to 100 lines with no ISO dates. Put new rules and dated evidence
  in `docs\`.
