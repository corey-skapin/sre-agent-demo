# The Friday release, prove depth: show me the fix works

The rollback depth ends with the agent handing a permanent fix to Copilot as a GitHub issue. The prove depth carries on from there and answers the question a room asks next: how do you know the fix works? The issue asks Copilot for a fix to the code that comes with a regression test. You then run the incident's own failing cases against the bad build (they must fail) and against Copilot's fix (they must pass), show the room that evidence, and only then approve putting the fix release in service.

The order the room sees is: incident, hand-off, evidence, approval. Nothing is merged or released on a claim.

**Both lanes have run live. The RollbackFix lane, the default, ran end to end and proved 7 of 7 checks, and the fix Copilot proposed failed open.** The proof said the test failed on the bad build and passed on the fix, and it did. It could not say the fix was safe: a person reading the change is what caught it, which is why this depth has a [review step](#what-a-good-reviewer-checks) and why the hand-off now asks for a fix that fails closed. That request has not been tried live yet. [What is proven](#what-is-proven-and-what-is-not) lists what has run and what has not.

## What you do and what the room sees

| Beat | You | The room sees |
| --- | --- | --- |
| 0. Before the run | `Prepare` the base branch for this round, and clear the [checklist](#before-you-show-this) | Nothing yet |
| 1. Incident | Run the rollback depth as [the Friday release](t12-friday-release.md) describes, up to the approved rollback card | A release breaks checkout; the agent names the release, file and line; one click puts the last good version back |
| 2. Hand-off | Ask the agent for the follow-up issue and click **Approve** on the GitHub card, then run `Assign` | An issue that states the failing symptoms, the evidence and the suspected file and line, and asks for a code fix plus a regression test; then Copilot starts on the faulty code |
| 3. Evidence | Run `Check`, then `Evidence`, and show `.local/prove-evidence.md` | The pull request changing the code, the test failing on the bad build, passing on the fix, and green CI |
| 4. Approval | Merge the pull request in GitHub, run `Promote`, then approve the agent's second card | A settings change to the fix release, which the agent proposed only after the evidence |

You merge the pull request yourself, by clicking **Merge** in GitHub after you have read the change. Nothing here merges for you: the agent has no pull-request tool, and `Invoke-FridayProve.ps1` never merges, comments or edits. Its GitHub writes are listed in [What stays safe](#what-stays-safe).

## Why the default branch is the problem

In the first live run Copilot opened its draft pull request 11 seconds after the approved issue and added a test about three minutes later, but it changed no code. The app repository's default branch already holds the fix for the v1.3.0 fault (v1.4.0 and later), and Copilot works from the default branch unless it is told otherwise. The demo showed that a test can capture the bug, not that Copilot fixes it.

The answer is to give Copilot the faulty code as its base. Three ways to do that, and why the second row won:

| | How | Cost |
| --- | --- | --- |
| A. Assign with a base branch (**chosen**) | The agent files the issue unassigned. You run `Assign`, which assigns Copilot through the issues API with `agent_assignment.base_branch` set to a branch cut from the bad release | One scripted step that is not the agent's own tool call, and the agent must be able to create an issue with no assignee. Needs only the `gh` sign-in you already use |
| B. A throwaway copy of the app repository whose default branch is the faulty code | The runner would create and delete a repository per run | The agent's GitHub connection points at your real repository, so it would file the issue there, not in the copy. Deleting a repository needs the `delete_repo` scope, which `gh auth login` does not grant by default. Rejected |
| C. The agent tasks API (`POST /agents/repos/{owner}/{repo}/tasks` with `base_ref`) | Start a Copilot task directly with a prompt and a base | Documented for Copilot Business and Enterprise only, needs a fine-grained token with the Agent tasks permission, is in public preview, and the task is not tied to the agent's issue. Rejected |

The documented names differ by API, so be careful: the issues REST API calls the base `agent_assignment.base_branch` (next to `target_repo`, `custom_instructions`, `custom_agent` and `model`), GraphQL calls it `baseRef`, and the agent tasks API calls it `base_ref`. `Assign` uses the REST issues call, `POST /repos/{owner}/{repo}/issues/{n}/assignees` with the assignee `copilot-swe-agent[bot]`. A classic token needs the `repo` scope, which `gh auth login` grants; a fine-grained token needs read and write on actions, contents, issues and pull requests. The agent's own CreateGithubIssue tool cannot set a base branch, which is why the agent leaves the issue unassigned: assigning in the tool would start Copilot on the default branch at once.

Nothing changes the default branch of your app repository. The one write `Prepare` makes is a new branch, `prove-base/<round>`, at the commit of the bad release tag.

## Three lanes: which bad build you prove against

| | RollbackFix lane (the default) | Rollback lane | Bank lane |
| --- | --- | --- | --- |
| Bad build | `release.badVersion` in your skin (`v1.3.0`) | the same | `v2.<run>.0`, from a blind bank run |
| Pull request base | `prove-base/<round>`, cut from the bad build | The default branch | `bank-run/<run>` |
| What Copilot can do | Fix the code and add the test | Add a test only: the default branch already holds the fix | Fix the code and add the test |
| Starts with | `Prepare`, then `Assign` | The agent assigns Copilot, or you run `Assign` | `Assign` |
| Fix release | `v1.3.<round>`, tagged by `Promote` from the base branch | A tag you create after the merge (for example `v1.4.0`) | `v2.<run>.1`, which `Promote` tags with `publish-fix` |
| Needs | The Friday release as it already runs | The same | The blind depth's bank run, which another build owns |

The RollbackFix lane is the default, so `-Lane` can be left out. It needs nothing from the blind depth, and it is the only lane whose pull request can show a code fix for the incident you ran. The Rollback lane stays for a rehearsal where you only want the test. Choose the Bank lane with `-Lane Bank -BankRun <run>` after a blind run.

Use a new `-Round` for each run on the RollbackFix lane. After a run the base branch holds the merged fix, and Copilot would start from fixed code, so `Prepare` and `Assign` refuse a branch that does not sit exactly on the bad release. Round 1 gives `prove-base/1` and the fix release `v1.3.1`, round 2 gives `prove-base/2` and `v1.3.2`. Tags are never moved, so pass `-FixVersion` if you have already used one.

The v1.3.0 code has an existing test that pins the fault: `app/test/payments.test.js` expects `authorizePayment` to throw when `PAYMENT_GATEWAY_URL` is not set. A correct fix changes that behaviour, so CI goes red unless Copilot updates that case in the same pull request. The issue and the assignment's instructions both say so; if CI is red because of it, see [when it does not pass](#when-it-does-not-pass).

## What you need

- Everything [the Friday release](t12-friday-release.md#prerequisites) needs, with `T12` in your private skin and `"fridayDepth": "prove"` in its `sre` section. The build scripts accept that skin because the catalog says `existing`; the RollbackFix lane has run live end to end, but its fail-closed request has not, so rehearse it first.
- Node.js 22 or later, `git` and the GitHub CLI `gh`, signed in once by you (`gh auth login`, which grants the `repo` scope). `Check`, `Status` and `Evidence` only read with `gh`; `Assign` makes one write, described in [What stays safe](#what-stays-safe).
- Push access to your app repository from your clone: `Prepare` pushes one new branch and `Promote` pushes one tag.
- GitHub Copilot's cloud agent turned on for the app repository. `Assign` checks it appears among the actors you can assign.
- A local clone of your copy of the app repository (the one you publish releases from), on its default branch and up to date (its `app/scripts/bank.mjs` needs the `compare` and `release` commands), with its dependencies installed once: `cd <clone>/app` then `npm ci --ignore-scripts`. The proof runs the app's own tests from that clone.
- The app repository public with Issues on. `Test-SreReadiness.ps1` reports these as `T12-PROVE-` rows.

Set the variables the commands use:

```powershell
$subscriptionId = '<SUBSCRIPTION_ID>'
$tenantId = '<TENANT_ID>'
$skin = '<PRIVATE_LAB_FOLDER>\sre-skin.json'
$clone = '<PATH_TO_YOUR_APP_REPOSITORY_CLONE>'
```

Every command below uses the RollbackFix lane and `-Round 1`. Add `-Round <n>` for another round, or `-Lane Rollback` or `-Lane Bank -BankRun <run>` for the others.

## Run it

### 0. Prepare the base branch

Once per round, before the incident. Preview, then create it:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Prepare -SkinPath $skin -AppClone $clone -WhatIf
.\scripts\Invoke-FridayProve.ps1 -Action Prepare -SkinPath $skin -AppClone $clone -ConfirmGitHubWrite
```

`Prepare` and `Promote` run `git` and `node`, and tagging a release needs a git identity. If you have none configured (a clean machine), they use your git configuration when it has one and otherwise a placeholder noreply identity, through the `GIT_AUTHOR_*` and `GIT_COMMITTER_*` variables for that run only. They print which identity they used, put the variables back afterwards and never write a git configuration file. Variables you already set win.

`Prepare` reads the remote, then pushes one new branch, `prove-base/1`, at the commit of the bad release tag, by commit id and with no force. It pushes no tag and never touches the default branch. If the branch is already there at that commit it changes nothing, and if it is anywhere else it refuses and tells you to use a new round. The v1.3.0 release already carries the CI workflow, which runs on every pull request, so Copilot's pull request gets CI without any change to that branch.

### 1. The incident

Run the incident as [the Friday release](t12-friday-release.md#6-run-the-incident) describes: `Invoke-FridayRelease.ps1 -Action Start`, follow it with `-Action Status -Wait`, read the Azure card and click **Approve**. `Evidence` reads the run record in `.local\friday-release` for the timeline, even after a Reset has moved it aside, so you can reset the app before you write the evidence.

### 2. The hand-off

Ask the agent for the follow-up GitHub issue in your app repository. The agent follows the `friday-prove-handoff` skill and leaves the issue **unassigned**, which asks Copilot for:

- a permanent fix to the application code, kept small, not only a test;
- a fix that **fails closed**: a missing payment gateway setting must never let an order complete without payment authorisation, so no early return and no skipped authorisation. It prefers an explicit simulated authorisation that is logged and flagged as simulated (so checkout serves again once the fix is released, which is what the application's own later release does), and otherwise a thrown error that checkout turns into a safe error;
- one new test file in `app/test/regression/`, driving the real handler, with the incident's failing cases, each of which must fail on the bad release and pass on the fix, including a case that asserts the safe behaviour (the result is flagged simulated or is an error, never a plain success);
- the failing symptoms with the numbers the agent measured, the telemetry evidence, and the suspected file and line as of the bad release.

The body stays under 2,000 characters and holds no subscription, tenant, resource, host, alert or thread identifier. Creating it stops for the GitHub card because of the `ask` policy: read the repository and title, then click **Approve**. Then clean the issue as the [checklist](#before-you-show-this) says, and start Copilot:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Assign -SkinPath $skin -AppClone $clone -IssueNumber <ISSUE_NUMBER> -WhatIf
.\scripts\Invoke-FridayProve.ps1 -Action Assign -SkinPath $skin -AppClone $clone -IssueNumber <ISSUE_NUMBER> -ConfirmGitHubWrite
```

`Assign` reads the issue, the base branch and who can be assigned, prints the exact request, and then sends one call: assign `copilot-swe-agent[bot]` to the issue with `target_repo`, `base_branch` set to `prove-base/1`, and a short `custom_instructions` asking for a code fix that fails closed and a regression test that asserts it (no identifier in it). It refuses, and sends nothing, when the issue is closed, when Copilot is already on it (it would already be working from the default branch), when the base branch is missing or holds more than the bad release, when Copilot is not assignable in the repository, or when you gave neither `-ConfirmGitHubWrite` nor `-WhatIf`. If GitHub refuses the call it says why and does not retry. It records the time in `.local\friday-prove\assign.json` so `Status` can tell you how long Copilot has been at it.

If the agent's tool will not create an issue with no assignee, the skill has it ask you for a login. Give your own: `Assign` adds Copilot beside you.

### 3. While Copilot works

Copilot's draft pull request opened 8 to 11 seconds after an assigned issue in the earlier live tests, and finished in about 3 to 5 minutes, but those runs worked from the default branch and only added a test. With a real code fix to make, expect it to take at least as long. Watch it:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Status -SkinPath $skin -IssueNumber <ISSUE_NUMBER> -Wait
```

`Status` reads the issue and finds the pull request: through the issue's own links, and, because GitHub links a closing pull request only when it targets the default branch, by searching the lane's base branch for a pull request that mentions the issue. It shows the code change, the regression test and what CI says, and never writes. It stops when the pull request has a code change (on a lane that expects one), a test, and CI is not still running, and tells you the next command. If nothing has appeared it says whether Copilot is assigned and how long it has been at it.

### 4. Check: the proof

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Check -SkinPath $skin -PullRequest <PR_NUMBER> -AppClone $clone
```

Add `-Lane Rollback` or `-Lane Bank -BankRun <run>` for the other lanes. `Check` takes a minute or two. It runs the app repository's own `bank.mjs compare` (the tests from the pull request, on the bad build and on the pull request), reads the pull request's CI and its diff with `gh`, then prints a plain table:

```text
PASS  Pull request                          #7 is open (draft)
PASS  Base branch                           targets prove-base/1; expected prove-base/1
PASS  Regression test in the pull request   app/test/regression/checkout-without-gateway.test.js
PASS  Code fix in the pull request          app/payments.js
PASS  Test fails on the bad build (v1.3.0)  1 case(s) fail: checkout succeeds when no payment gateway is configured
PASS  Test passes on the fix                1 case(s) pass: checkout succeeds when no payment gateway is configured
PASS  CI on the pull request                1 check(s) passed

PROVEN: the pull request fixes the code, the test fails on the bad build, passes on the fix, and CI is green.
```

After the table, `Check` prints a review warning when the change looks like it fails open (next section). The warning never changes the result: the proof can pass and the warning still stand.

A pull request that changes only a test fails the `Code fix` row, and because nothing fixed the code the test also fails on the fix. The Rollback lane has no `Base branch` or `Code fix` row. The exit code is 0 only when every row passes, and the result is recorded in `.local\friday-prove\check.json` with the pull request's head commit. `Check` passes the origin URL to `compare`, not the word `origin`: `compare` works in a temporary clone of yours, where `origin` is your clone, which has no pull request refs.

### 5. Evidence: show the room

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Evidence -SkinPath $skin -IssueNumber <ISSUE_NUMBER>
```

This writes `.local\prove-evidence.md`, one page: the incident timeline from the run record, what the agent concluded (its issue, with the platform footer cut off and any identifier removed), the hand-off, the code that changed and the regression test, the fail-then-pass table, CI, a **Review** section (what a human checks, and what the automatic review found) and a list of what the evidence does not show. If the review flagged the change, **REVIEW THIS FIX BEFORE YOU MERGE** and the flagged lines sit at the top of the page, above the incident, even when the page says **PROVEN**. If the proof did not pass, the page says **NOT PROVEN YET**: show that, or fix the cause and run `Check` again.

## What a good reviewer checks

The first live RollbackFix run proved 7 of 7, and Copilot's fix was still wrong. In `app/payments.js` it changed `throw new Error('PAYMENT_GATEWAY_URL is not configured')` to a bare `return;`. Checkout then succeeded without authorising any payment whenever the gateway URL was unset. The regression test passed on that fix, CI was green, and the release went out. Nothing about a green proof says the change fails closed.

That is a better demo than "it just worked". Tell it as the **what a good reviewer checks** beat: the agent did its job, Copilot produced a fix that passed its own test, the evidence was honest about what it proved, and the person who read the diff before clicking **Merge** is the control that mattered.

`Check` helps you read it. It looks at the pull request's diff and flags a changed application file (JavaScript or TypeScript, not a test, not a document) that removes a `throw` or adds a bare `return;`, and says so with the lines. This is a pattern match, not a verdict:

- It can be wrong both ways. A fix that removes the `throw` and returns an explicit simulated authorisation is safe and is still flagged, so that is the moment to read it. A fail-open fix written another way (a swallowed `catch`, a default value) is not flagged.
- A `throw` that the file adds back is not counted as removed, comments are ignored, and if `gh` cannot read the diff the review says it did not run.
- It never blocks `Check`, `Evidence` or `Promote`. It puts a warning in front of the person who merges.

What you check, whatever the heuristic says:

1. **It fails closed.** A missing or invalid setting must not let an order complete without payment authorisation. Look for a removed `throw`, an early `return`, or an error swallowed and carried past.
2. **The safe behaviour is explicit.** A clear error with a safe message and no order, or a simulated authorisation that is logged and flagged as simulated. Never a silent success.
3. **The test asserts that safe behaviour,** not only that checkout stops failing.
4. **A test changed to pin the new behaviour passes by construction.** Read what changed in `app/test/payments.test.js`.
5. **The change is small,** and the response and the log show no setting value, secret or stack trace.

If it fails open, do not merge: comment on the pull request asking Copilot to fail closed, then run `Check` again.

### 6. Merge, then promote

Read the change, then click **Merge** in GitHub. The script never does it.

On the RollbackFix lane `Promote` tags the fix release for you: it runs the app repository's `node app/scripts/bank.mjs release --version 1.3.1 --ref refs/heads/prove-base/1 --remote <origin>`, which takes the head of the base branch (with the merged fix), bumps `app/package.json` to the version when it differs, checks the package builds, and pushes the tag only. The branch does not move, and an existing tag is never moved. On the Bank lane it tags `v2.<run>.1` with `publish-fix`. On the Rollback lane you create the fix release yourself, because it is a commit to your default branch: in your clone set the version in `app/package.json` to the next one (for example `1.4.0`), commit, `git tag v1.4.0`, and push the branch and the tag. The release workflow refuses a tag that does not match `package.json`.

Preview first, then promote:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Promote -SkinPath $skin -SubscriptionId $subscriptionId -TenantId $tenantId `
  -PullRequest <PR_NUMBER> -AppClone $clone -Scope Release -WhatIf

.\scripts\Invoke-FridayProve.ps1 -Action Promote -SkinPath $skin -SubscriptionId $subscriptionId -TenantId $tenantId `
  -PullRequest <PR_NUMBER> -AppClone $clone -Scope Release -ConfirmPromotion
```

On the RollbackFix lane the fix release is the round's next patch (`v1.3.1` for round 1), so `-FixVersion` is optional; give it to use another tag. On the Rollback lane `-FixVersion` is required.

`Promote` refuses, and changes nothing, unless all of these hold: the last `Check` passed for this pull request, the pull request's head commit is still the one `Check` proved, a person has merged it into the lane's base branch, the fix release exists and contains the merged fix, and (outside `-WhatIf`) you gave `-ConfirmPromotion`. It then waits for the fix release's package to download. Every refusal says what to do.

### 7. The approval: the second Review card

There are two ways to put the fix release in service. Use one, never both.

- **The agent's card (the demo).** Tell the agent, in the incident thread, that the pull request was merged and released as `v1.3.1`, that its regression test failed on the bad release and passed on the fix, that CI passed, and that you read the change and it fails closed. The `friday-prove-handoff` skill does not let the agent propose the change before you have said all four (merged and tagged, the test failed then passed, CI passed, and you read the change and it fails closed), and it cannot check them itself, so it says it relies on what you told it. It then raises one card: a single `az webapp config appsettings set` that changes only `WEBSITE_RUN_FROM_PACKAGE` to the fix release's package. Read it as you read the first card, then click **Approve**.
- **Your own credentials.** Run `Promote` with `-Scope App` (or `-Scope Both`, which also tags and waits for the package) and the script makes the same change under your credentials. The default, `-Scope Release`, leaves the app alone. Use this route for a rehearsal or when the agent is not in the room.

After either, check checkouts are healthy and `/healthz` reports the fix version, then run `Invoke-FridayRelease.ps1 -Action Reset -DeleteThreads` as usual. Reset puts the good release back, so the next run starts clean.

## When it does not pass

| You see | Cause and what to do |
| --- | --- |
| The pull request does not carry a test (`carries no test under app/test/regression`) | Copilot fixed the code but added no test, or put it elsewhere (`Check` names tests added elsewhere; it runs only `app/test/regression`). Comment on the pull request in GitHub asking Copilot for the incident test in `app/test/regression/`, or add the test yourself, then run `Check` again. Nothing is proven until it is there |
| `Code fix in the pull request` fails (`changes no application code`) | Copilot added only a test. This is what the Rollback lane always does, because the default branch already holds the fix. On the RollbackFix lane it means Copilot did not fix the code: comment on the pull request asking for the fix as well, and check the `Base branch` row. The test also fails on the fix in that case, because nothing changed. A version bump, documentation and other tests do not count as a fix |
| The test passes on the bad build (`proves nothing`) | A useless test: it does not capture the incident. Ask Copilot for cases that fail on the build with the incident. Do not merge on a test that passes both ways |
| Only the test file failed to run on the bad build | The file errors for another reason, such as a missing helper, so no case failed. Ask Copilot to drive the real handler the way `example.test.js` does |
| The test fails on the fix | The fix does not satisfy its own test. Ask Copilot to repair it; do not merge |
| `REVIEW THIS FIX BEFORE YOU MERGE` after the table | The review found a removed `throw` or a bare `return;` in application code. The proof can still pass. Read the flagged lines as [the reviewer checks](#what-a-good-reviewer-checks) say. If the fix fails open, do not merge: ask Copilot to fail closed and run `Check` again |
| The automatic review did not run | `gh pr diff` could not read the diff (a very large pull request, or no sign-in). The `Check` result stands. Read the diff in GitHub yourself |
| CI is red | Open the failing check. On the RollbackFix lane the usual cause is `app/test/payments.test.js`, which pins the v1.3.0 behaviour (a missing gateway URL throws): ask Copilot to update that case in the same pull request. On the Rollback lane it is `defaults.test.js` on the default branch. Run `Check` again |
| CI is waiting for approval, or no CI result is reported | GitHub holds workflows from Copilot until a person approves them. Open the pull request and click **Approve and run workflows**, wait, then run `Check` again |
| `Base branch` fails: the pull request targets `main` (or another branch) | Copilot did not work from the faulty code, so it cannot show a fix. Close that pull request unmerged, take Copilot off the issue's assignees, and run `Assign` again. If you started Copilot some other way, assign it in GitHub with the base branch set |
| `Assign` says Copilot is already assigned | The agent's tool assigned it, or you did, so Copilot has already started from the default branch. Do as the message says: close its pull request unmerged, remove Copilot from the assignees, run `Assign` again |
| `Assign` or `Prepare` says the base branch holds more than the bad release | A previous round merged into it. Use a new `-Round` and run `Prepare` |
| `Assign` says Copilot cannot be assigned | The cloud agent is not on for the repository, or your `gh` sign-in cannot use it. Turn it on in the repository's Copilot settings |
| The comparison could not run | Read the message: usually dependencies (`npm ci --ignore-scripts` in `<clone>/app`), a clone that is out of date, or no network to GitHub. Nothing was proven |
| `Promote` says the pull request has new commits | Copilot pushed after `Check` passed, so what was proven is not what would be released. Run `Check` again |
| `Promote` says the fix release does not exist | On the Rollback lane you create the tag (step 6); the message lists the commands |
| `Promote` says `release failed` | `bank.mjs release` refused: usually the tag already exists (tags are never moved, so pass a new `-FixVersion`) or the version is older than the branch reports. Nothing was pushed |

### Copilot takes longer than a few minutes

Copilot usually finishes in 3 to 5 minutes, but nothing guarantees it, and a code fix with a test may take longer than the test-only runs did. While you wait, run `Status -Wait` and open the pull request in GitHub to see what Copilot is doing. `Status` tells you how long it has been since you assigned Copilot. Fill the time with the parts of the story that do not need it: walk the room through the rollback and the closing summary, show the agent's issue, or explain what the proof will check. The paid agent keeps billing while you wait, so decide early. If Copilot has not produced a pull request with a code change and a test after about 10 minutes, do not wait longer in front of a room: say so, show the issue and what the proof would have checked, and ask Copilot again in GitHub (a comment on the issue or the pull request), or run the proof afterwards.

## Before you show this

Clear each item before anyone sees the issue, the evidence page or your screen. The app repository is **public**, so anything the agent or Copilot writes there is readable by anyone.

- [ ] The issue's footer is gone. The platform appends a footer to every issue the agent creates, and the footer links to your SRE portal with your subscription ID in the URL. Nothing in the skill can remove it, and the agent cannot edit the issue. Edit the issue body in GitHub and delete the footer. The skill and `Evidence` already strip it from anything they quote.
- [ ] The issue's first revision is deleted. Editing leaves the original text, with the link, in the issue's edit history. Only you can delete it, in the GitHub UI, from the issue's edit history (the **edited** label above the issue text): GitHub has no API for it, so no script can do it. Do this before you show the issue, and before you assign Copilot if you can, because Copilot reads the issue.
- [ ] Nothing else in the issue holds an identifier: no subscription, tenant, resource, host, alert or thread name or ID. `Assign` warns while the footer is still there.
- [ ] `Test-SreReadiness.ps1 -DesiredState Active` passes, including its `T12-PROVE-` rows, and the repository is public with Issues on.
- [ ] You ran `Prepare` for this round, and `Assign -WhatIf` reads right.
- [ ] You have rehearsed the whole beat once, because the fail-closed request has not run live yet (see below), and you know what you will check when Copilot's pull request arrives.
- [ ] The agent is in Review mode, and the GitHub `ask` policy is in place.

## What stays safe

- Review mode only. The agent's two Azure changes (the rollback and the promotion) each wait for your **Approve**, and the second is proposed only after you have told it the evidence.
- The agent's GitHub writes stay behind `ask`. The depth adds no tool policy of its own and no allow rule, and no new Azure grant. The agent never assigns, merges, opens or reviews a pull request.
- `Check`, `Status` and `Evidence` call `gh` only to read (`pr view`, `pr diff`, `pr list`, `issue view`, `repo view`, `auth status`). `Invoke-FridayProve.ps1` never merges, comments, edits or deletes. Its GitHub writes are exactly these, each with your own sign-in and credentials and each needing `-ConfirmGitHubWrite` or `-ConfirmPromotion` (or a `-WhatIf` preview):
  - `Prepare`: one new branch, `prove-base/<round>`, with no force and no tag.
  - `Assign`: one assignment of Copilot to the agent's issue, with a base branch and instructions.
  - `Promote`: one tag for the fix release, from the base branch (`bank.mjs release`) or from the bank run (`publish-fix`, which also pushes the run's branch).
- Nothing changes the default branch, and nothing merges by script: you click **Merge**.
- A git identity is supplied for the run only, through environment variables that are put back afterwards. No script writes a git configuration file.
- The only Azure write is `Promote -Scope App`, with your own credentials: one `WEBSITE_RUN_FROM_PACKAGE` change, the same one the first rollback used.
- `Check` makes no Azure call, and its records are in `.local`, which git ignores.

## What is proven and what is not

Proven live on the RollbackFix lane, on 9 December (7 of 7 checks passed, with `Prepare`, `Assign`, `Check`, a merge by you, `Promote` and the agent's second card):

- From the release to the agent's first card took about 6 minutes.
- Copilot, assigned with `base_branch` set to `prove-base/1`, opened its pull request about 4 minutes after the assignment, against that branch. It made a real code fix in `app/payments.js`, added a regression test and updated the pinned `app/test/payments.test.js`. CI was green.
- `Check` proved the new test fails on v1.3.0 and passes on the pull request. You merged it, `Promote` tagged `v1.3.1`, and the agent raised its second Review card after you told it the evidence.
- After you clicked **Approve** on that card, `v1.3.1` was serving 200 within about 2 minutes.
- **The fix failed open.** Copilot replaced a `throw` for a missing `PAYMENT_GATEWAY_URL` with a bare `return;`, so checkout succeeded without authorising payment. The hand-off did not say which behaviour it wanted. A careful reviewer rejects that, which is why the hand-off, `Check` and the evidence now deal with it. Tagging also needed a git identity in the environment, which `Promote` and `Prepare` now supply for the run when you have none.

Proven live on the Rollback lane, on 8 December:

- The agent's CreateGithubIssue card needed one approval click, Copilot's draft pull request appeared 11 seconds after the issue was assigned, and its test commit followed about 3 minutes later.
- `Check` proved the new test fails on the bad version and passes on the pull request.
- After the evidence the agent raised a second Review card to promote the fix release, and v1.5.0 went into service.
- Copilot added only a regression test and changed no code, because the default branch already holds the fix. That is why the RollbackFix lane exists.

Proven elsewhere in this repository and the app repository:

- The earlier T12 numbers: the issue assigned to `copilot` produced a draft pull request in about 9 seconds, with its final title and four changed files about five minutes after the issue ([the T12 numbers](t12-friday-release.md#what-is-proven-and-what-isnt)).
- The agent has no pull-request tool and no GitHub credential in its sandbox.
- An issue body that is too long gets no approval card (escaped bodies of 3,410 to 3,833 characters did, 4,087 and over did not), and the platform's footer carries your subscription ID.
- The app repository's `bank.mjs compare` exits 0 only when the tests fail on the bad build and pass on the fix, `publish-fix` tags `v2.<run>.1`, and `release --ref` tags the head of a branch; its tests run them against a local repository.
- The assignment API's fields (`target_repo`, `base_branch`, `custom_instructions`, `custom_agent`, `model`) are as GitHub documents them. This was read in the documentation, not exercised.
- Here, offline: the runner, its refusals and every failure path above run under tests with `az`, `gh`, `git` and `node` mocked: a pull request with no test, a test that passes on the bad build, red CI, Copilot slow or not assigned, and a pull request that changes only a test. The RollbackFix lane's `Prepare`, `Check` and `Promote` were also run against real `git`, `node` and the app repository's own `bank.mjs` on local repositories, with a stand-in for `gh`. Nothing touched Azure or GitHub.

Not proven until a live re-run, so rehearse before you present:

- **Not run in the 14 December 2026 window.** The fail-closed lane needs the agent's GitHub connection, and the agent's GitHub sign-in failed 7 times in 4 hours with a service-side platform error (see [GitHub sign-in fails with Service unavailable](t12-friday-release.md#troubleshooting)). Nothing about the fail-closed instruction, the review heuristic or the identity fallback was exercised against the live agent.
- **That the fail-closed instruction changes what Copilot writes.** The issue body, the assignment's `custom_instructions` and the skill now ask for a fix that fails closed, and offline tests check the wording. Whether Copilot then produces a safe fix, and which of the two safe shapes it picks, is unknown. Expect either, and read the change either way.
- **That the review heuristic flags a real Copilot diff.** It is tested against the shape from the live run and a normal diff. Its false positives and misses on other diffs are unknown, and it does not catch a fail-open fix written another way.
- That a fix which throws (rather than simulating) is accepted as a demo: checkout would then keep failing after the fix release is in service, so the alert would not clear. The issue prefers the simulated authorisation for that reason.
- That `Promote` and `Prepare` work on a machine that really has no git identity. Offline, the identity comes through mocked `git` and `node`.
- That `Status` finds the pull request by its base branch and text, because GitHub may not link it to the issue.
- That the fields `gh pr diff` returns on your repository match what the review reads, and how a very large diff behaves.
- That the four-point confirmation to the agent (merged and tagged, test failed then passed, CI passed, you read the change and it fails closed) still lets it raise the second card.
- How long `Check` takes against real GitHub, and how the evidence page with its warning reads in a room.

## Time and cost

The paid agent bills 4 Azure Agent Units an hour from creation until you park or remove it ([cost reference](sre-cost-and-demo-fidelity.md#t12-the-friday-release)), so the minutes you wait for Copilot and the proof are billed. `Check` and `Evidence` themselves cost nothing in Azure.
