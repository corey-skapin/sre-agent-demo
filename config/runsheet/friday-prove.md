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
The RollbackFix lane, where Copilot works from the faulty code, ran live end to end and
proved 7 of 7: Copilot's pull request, its test, green CI, the merge, the fix release and
the second card. Copilot's fix failed open (a missing gateway setting no longer stopped a
checkout from completing without payment authorisation), so the hand-off now asks for a fix
that fails closed. That request is not proven live yet: rehearse it. For each run, ask your AI tool to run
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
   for a permanent fix in the code that **fails closed** (a missing payment gateway setting
   must never let an order complete without payment authorisation) **and a regression test**
   in `app/test/regression/`.
   Edit the platform's footer out of the issue and delete its first revision, as
   above. Then ask your AI tool to run
   `Invoke-FridayProve.ps1 -Action Assign -IssueNumber <issue> -AppClone <clone> -WhatIf`,
   and without `-WhatIf` but with `-ConfirmGitHubWrite` when the preview reads right.
   That is the one step that is not the agent's own tool call: it starts Copilot on
   the faulty branch, so the pull request has real code to fix.
3. **Wait for Copilot.** Run `Invoke-FridayProve.ps1 -Action Status -IssueNumber <issue> -Wait`.
   On the live run the pull request on the faulty branch took about 4 minutes after the
   assignment, and the first card about 6 minutes after the release.
   If it takes longer, keep talking: the rollback summary, the issue, what the proof
   will check. After about 10 minutes, do not keep the room waiting: say so, and run
   the proof afterwards.
4. **Evidence.** Run `Invoke-FridayProve.ps1 -Action Check -PullRequest <number> -AppClone <clone>`.
   Read the table to the room: the pull request changes the code, the test is in it,
   the test **fails** on {{releaseBadVersion}}, it **passes** on the fix, CI is green. If
   any row fails, that is the finding: say what it means (no code change, no test, a
   test that passes on the bad build, red CI) and do not merge. If it prints
   **REVIEW THIS FIX BEFORE YOU MERGE**, that is the next beat. Then run
   `-Action Evidence` and show `.local/prove-evidence.md`, where the warning sits above the
   incident.
5. **What a good reviewer checks.** Open the diff. A passing proof says the test fails then
   passes; it does not say the fix is safe. On the live run Copilot turned a `throw` for a
   missing gateway URL into a bare `return;`, and checkout succeeded without authorising any
   payment. Say so plainly: the proof was honest, the fix failed open, and the person who
   read the change caught it. Check that it fails closed, that the safe behaviour is explicit
   (a safe error, or a simulated authorisation that is logged and flagged), that the test
   asserts it, and that a test changed to pin the new behaviour is not the only evidence. If
   it fails open, do not merge: ask Copilot to fail closed and run `-Action Check` again.
6. **Approval.** Read the change, click **Merge** in GitHub, and have the fix release
   tagged from the branch (`Invoke-FridayProve.ps1 -Action Promote -Scope Release
   -ConfirmPromotion` does it and waits for its package). Tell the agent, in the
   thread, that the pull request was merged and released as `<tag>`, that its test
   failed on the bad release and passed on the fix, that CI passed, and that you read the
   change and it fails closed. Only then does
   it raise the second card: one `az webapp config appsettings set` on
   {{releaseAppName}} that sets `WEBSITE_RUN_FROM_PACKAGE` to the fix release's package
   and changes nothing else. Read the card, then click **Approve**. Say "approved by a
   person", and do not say when the alert clears.

**Say:** "Nothing here was taken on trust. The agent asked for a fix and a test, the
test failed on the broken release and passed on the fix, CI agreed, and I read the
change before I merged it, because passing tests do not make a fix safe. The release only
went out after I approved it."

Everything stays in Review mode. Do not claim more than you rehearsed: the agent relies
on what you tell it about the evidence, because it cannot read the pull request itself.
When you are done, ask your AI tool to run
`Invoke-FridayRelease.ps1 -Action Reset -DeleteThreads`.
