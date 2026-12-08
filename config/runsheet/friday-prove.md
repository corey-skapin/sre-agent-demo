### The Friday release, prove depth: show me the fix works

Use this straight after the rollback beat above, in the same thread. The rollback put
the last good version back ({{releaseGoodVersion}}); this beat shows the permanent fix
works before anything is released. The order the room sees is: incident, hand-off,
evidence, approval. Your AI tool can run every command here, and you do the clicks:
**Approve** on the GitHub card, **Merge** in GitHub, and **Approve** on the agent's
second card. [The T12 runbook]({{releaseGuideUrl}}) has the incident setup, and
`docs/friday-prove.md` has the details and what is not yet proven.

**Before you present.** `Test-SreReadiness.ps1 -DesiredState Active` passes,
including its `T12-PROVE-` rows (Node.js 22, `git`, `gh` signed in, {{releaseRepository}}
public with Issues on). You have a local clone of {{releaseRepository}} with
`npm ci --ignore-scripts` run in its `app` folder. Rehearse the whole beat before you present.
The first lane (Copilot's pull request, its test, its CI and the second card) was tested live:
Copilot added only the test and no code change, because main already had the fix. The
RollbackFix lane, where Copilot works from the faulty code, is built, not yet run live. For each run, ask your AI tool to run
`Invoke-FridayProve.ps1 -Action Prepare -Round <n>` first (preview with `-WhatIf`):
it cuts the branch Copilot will work on from {{releaseBadVersion}}, because the default
branch already holds the fix. The repository is public, and the platform's footer on
the agent's issue links to your SRE portal with your subscription ID: you must delete
the issue's first revision in the GitHub UI (there is no API for it) after you edit the
footer out, and before you show the issue.

**Say:** "The agent put the app back. That fixes the symptom. Now I want a fix that
stays fixed, and I want proof before I believe it."

1. **Incident.** Point to what the rollback beat showed: {{releaseBadVersion}}, the file
   and the line, the one click.
2. **Hand-off.** Ask the agent for the follow-up GitHub issue in
   {{releaseRepository}}. It leaves the issue unassigned on purpose. Read the card
   (repository, title), then click **Approve**. Show the issue: it states the
   failing symptoms and the telemetry, names the suspected file and line, and asks
   for a permanent fix in the code **and a regression test** in `app/test/regression/`.
   Edit the platform's footer out of the issue and delete its first revision, as
   above. Then ask your AI tool to run
   `Invoke-FridayProve.ps1 -Action Assign -IssueNumber <issue> -AppClone <clone> -WhatIf`,
   and without `-WhatIf` but with `-ConfirmGitHubWrite` when the preview reads right.
   That is the one step that is not the agent's own tool call: it starts Copilot on
   the faulty branch, so the pull request has real code to fix.
3. **Wait for Copilot.** Run `Invoke-FridayProve.ps1 -Action Status -IssueNumber <issue> -Wait`.
   The draft pull request opened 8 to 9 seconds after an assigned issue in the earlier
   tests and settled in 3 to 5 minutes, but those runs worked from the default branch.
   If it takes longer, keep talking: the rollback summary, the issue, what the proof
   will check. After about 10 minutes, do not keep the room waiting: say so, and run
   the proof afterwards.
4. **Evidence.** Run `Invoke-FridayProve.ps1 -Action Check -PullRequest <number> -AppClone <clone>`.
   Read the table to the room: the pull request changes the code, the test is in it,
   the test **fails** on {{releaseBadVersion}}, it **passes** on the fix, CI is green. If
   any row fails, that is the finding: say what it means (no code change, no test, a
   test that passes on the bad build, red CI) and do not merge. Then run
   `-Action Evidence` and show `.local/prove-evidence.md`.
5. **Approval.** Read the change, click **Merge** in GitHub, and have the fix release
   tagged from the branch (`Invoke-FridayProve.ps1 -Action Promote -Scope Release
   -ConfirmPromotion` does it and waits for its package). Tell the agent, in the
   thread, that the pull request was merged and released as `<tag>`, that its test
   failed on the bad release and passed on the fix, and that CI passed. Only then does
   it raise the second card: one `az webapp config appsettings set` on
   {{releaseAppName}} that sets `WEBSITE_RUN_FROM_PACKAGE` to the fix release's package
   and changes nothing else. Read the card, then click **Approve**. Say "approved by a
   person", and do not say when the alert clears.

**Say:** "Nothing here was taken on trust. The agent asked for a fix and a test, the
test failed on the broken release and passed on the fix, CI agreed, and I read the
change before I merged it. The release only went out after I approved it."

Everything stays in Review mode. Do not claim more than you rehearsed: the agent relies
on what you tell it about the evidence, because it cannot read the pull request itself.
When you are done, ask your AI tool to run
`Invoke-FridayRelease.ps1 -Action Reset -DeleteThreads`.
