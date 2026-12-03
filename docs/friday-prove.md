# The Friday release, prove depth: show me the fix works

The rollback depth ends with the agent handing a permanent fix to Copilot as a GitHub issue. The prove depth carries on from there and answers the question a room asks next: how do you know the fix works? The issue asks Copilot for a fix that adds a regression test. You then run the incident's own failing cases against the bad build (they must fail) and against Copilot's fix (they must pass), show the room that evidence, and only then approve putting the fix release in service.

The order the room sees is: incident, hand-off, evidence, approval. Nothing is merged or released on a claim.

**Not yet run live.** The depth is built and tested offline, and its catalog state stays `to-build` until it has run live once, so the build scripts refuse a skin that turns it on. [What is proven](#what-is-proven-and-what-is-not) lists what has run elsewhere and what is still unproven.

## What you do and what the room sees

| Beat | You | The room sees |
| --- | --- | --- |
| 1. Incident | Run the rollback depth as [the Friday release](t12-friday-release.md) describes, up to the approved rollback card | A release breaks checkout; the agent names the release, file and line; one click puts the last good version back |
| 2. Hand-off | Ask the agent for the follow-up issue and click **Approve** on the GitHub card | An issue assigned to Copilot that states the failing symptoms, the evidence, the suspected file and line, and asks for a permanent fix plus a regression test |
| 3. Evidence | Run `Check`, then `Evidence`, and show `.local/prove-evidence.md` | The test failing on the bad build, passing on the fix, and green CI |
| 4. Approval | Merge the pull request in GitHub, then approve the agent's second card | A settings change to the fix release, which the agent proposed only after the evidence |

You merge the pull request yourself, by clicking **Merge** in GitHub after you have read the change. Nothing here merges for you: the agent has no pull-request tool, and `Invoke-FridayProve.ps1` only reads GitHub.

## Two lanes: which bad build you prove against

| | Rollback lane (the default) | Bank lane |
| --- | --- | --- |
| Bad build | `release.badVersion` in your skin (`v1.3.0`) | `v2.<run>.0`, from a blind bank run |
| Pull request base | The default branch | `bank-run/<run>` |
| Fix release | A tag you create after the merge (for example `v1.4.0`) | `v2.<run>.1`, which `Promote` tags with `publish-fix` |
| Needs | The Friday release as it already runs | The blind depth's bank run, which another build owns |

**The Rollback lane is the default**, so `-Lane` can be left out. It is the only incident whose first half (the alert, the agent finding the release, the rollback card) has run live, and it needs nothing from the blind depth. Choose the Bank lane with `-Lane Bank -BankRun <run>` after a blind run, when you want the room not to know the answer until the reveal.

On the Rollback lane, the app repository's `app/test/defaults.test.js` pins the v1.3.0 behaviour on purpose ("by default, an unconfigured payment gateway fails checkout exactly as v1.3.0 did"). A correct fix changes that behaviour, so CI goes red unless Copilot updates that case in the same pull request. The hand-off skill tells the agent to say so in the issue; if CI is red because of it, see [when it does not pass](#when-it-does-not-pass).

## What you need

- Everything [the Friday release](t12-friday-release.md#prerequisites) needs, with `T12` in your private skin and `"fridayDepth": "prove"` in its `sre` section. The build scripts refuse that skin until the catalog says `existing`; to run it from a branch before then, flip the depth's state on your branch as [Adding a scenario](contributing.md#flip-the-catalog-to-existing) describes, and do not merge the flip before the depth has run live once.
- Node.js 22 or later, `git` and the GitHub CLI `gh`, signed in once by you (`gh auth login`). The proof only reads with `gh`.
- A local clone of your copy of the app repository (the one you publish releases from), on its default branch and up to date, with its dependencies installed once: `cd <clone>/app` then `npm ci --ignore-scripts`. The proof runs the app's own tests from that clone.
- The app repository public with Issues on. `Test-SreReadiness.ps1` reports these as `T12-PROVE-` rows.

Set the variables the commands use:

```powershell
$subscriptionId = '<SUBSCRIPTION_ID>'
$tenantId = '<TENANT_ID>'
$skin = '<PRIVATE_LAB_FOLDER>\sre-skin.json'
$clone = '<PATH_TO_YOUR_APP_REPOSITORY_CLONE>'
```

## Run it

### 1. The incident

Run the incident as [the Friday release](t12-friday-release.md#6-run-the-incident) describes: `Invoke-FridayRelease.ps1 -Action Start`, follow it with `-Action Status -Wait`, read the Azure card and click **Approve**. `Evidence` reads the run record in `.local\friday-release` for the timeline, even after a Reset has moved it aside, so you can reset the app before you write the evidence.

### 2. The hand-off

Ask the agent for a GitHub issue assigned to Copilot in your app repository. The agent follows the `friday-prove-handoff` skill, which asks Copilot for:

- a permanent fix, kept small;
- one new test file in `app/test/regression/`, driving the real handler, with the incident's failing cases, each of which must fail on the bad release and pass on the fix;
- the failing symptoms with the numbers the agent measured, the telemetry evidence, and the suspected file and line as of the bad release.

The body stays under 2,000 characters and holds no subscription, tenant, resource, host, alert or thread identifier. Creating it stops for the GitHub card because of the `ask` policy: read the repository, title and assignee, then click **Approve**.

The platform adds a footer to every issue the agent creates, and that footer links to your SRE portal and holds your subscription ID. Nothing in the skill can remove it. Edit the issue in GitHub and delete the footer before you show or share it (the edit history keeps the old text until you delete those revisions).

### 3. While Copilot works

Copilot's draft pull request opened 8 to 9 seconds after an approved issue in the earlier live tests, and finished in about 3 to 5 minutes. Watch it:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Status -SkinPath $skin -IssueNumber <ISSUE_NUMBER> -Wait
```

`Status` reads the issue, finds the pull request that closes it, and shows whether it has a regression test and what CI says. It never writes. It stops when the pull request has a test and CI is not still running, and tells you the next command.

### 4. Check: the proof

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Check -SkinPath $skin -PullRequest <PR_NUMBER> -AppClone $clone
```

Add `-Lane Bank -BankRun <run>` for the Bank lane. `Check` takes a minute or two. It runs the app repository's own `bank.mjs compare` (the tests from the pull request, on the bad build and on the pull request) and reads the pull request's CI with `gh`, then prints a plain table:

```text
PASS  Pull request                          #7 is open (draft)
PASS  Regression test in the pull request   app/test/regression/checkout-without-gateway.test.js
PASS  Test fails on the bad build (v1.3.0)  1 case(s) fail: checkout succeeds when no payment gateway is configured
PASS  Test passes on the fix                1 case(s) pass: checkout succeeds when no payment gateway is configured
PASS  CI on the pull request                1 check(s) passed

PROVEN: the test fails on the bad build, passes on the fix, and CI is green.
```

The exit code is 0 only when every row passes, and the result is recorded in `.local\friday-prove\check.json` with the pull request's head commit. `Check` passes the origin URL to `compare`, not the word `origin`: `compare` works in a temporary clone of yours, where `origin` is your clone, which has no pull request refs.

### 5. Evidence: show the room

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Evidence -SkinPath $skin -IssueNumber <ISSUE_NUMBER>
```

This writes `.local\prove-evidence.md`, one page: the incident timeline from the run record, what the agent concluded (its issue, with the platform footer cut off and any identifier removed), the hand-off, the regression test, the fail-then-pass table, CI, and a list of what the evidence does not show. If the proof did not pass, the page says **NOT PROVEN YET**: show that, or fix the cause and run `Check` again.

### 6. Merge, then promote

Read the change, then click **Merge** in GitHub. The script never does it.

On the Rollback lane, create the fix release yourself, because it is a commit to your default branch: in your clone set the version in `app/package.json` to the next one (for example `1.4.0`), commit, `git tag v1.4.0`, and push the branch and the tag. The release workflow refuses a tag that does not match `package.json`. On the Bank lane `Promote` tags `v2.<run>.1` for you.

Preview first, then promote:

```powershell
.\scripts\Invoke-FridayProve.ps1 -Action Promote -SkinPath $skin -SubscriptionId $subscriptionId -TenantId $tenantId `
  -PullRequest <PR_NUMBER> -AppClone $clone -FixVersion v1.4.0 -Scope Release -WhatIf

.\scripts\Invoke-FridayProve.ps1 -Action Promote -SkinPath $skin -SubscriptionId $subscriptionId -TenantId $tenantId `
  -PullRequest <PR_NUMBER> -AppClone $clone -FixVersion v1.4.0 -Scope Release -ConfirmPromotion
```

`Promote` refuses, and changes nothing, unless all of these hold: the last `Check` passed for this pull request, the pull request's head commit is still the one `Check` proved, a person has merged it, the fix release exists and contains the merged fix, and (outside `-WhatIf`) you gave `-ConfirmPromotion`. It then waits for the fix release's package to download. Every refusal says what to do.

### 7. The approval: the second Review card

There are two ways to put the fix release in service. Use one, never both.

- **The agent's card (the demo).** Tell the agent, in the incident thread, that the pull request was merged and released as `v1.4.0`, that its regression test failed on the bad release and passed on the fix, and that CI passed. The `friday-prove-handoff` skill does not let the agent propose the change before you have said all three, and it cannot check them itself, so it says it relies on what you told it. It then raises one card: a single `az webapp config appsettings set` that changes only `WEBSITE_RUN_FROM_PACKAGE` to the fix release's package. Read it as you read the first card, then click **Approve**.
- **Your own credentials.** Run `Promote` with `-Scope App` (or `-Scope Both`, which also tags and waits for the package) and the script makes the same change under your credentials. The default, `-Scope Release`, leaves the app alone. Use this route for a rehearsal or when the agent is not in the room.

After either, check checkouts are healthy and `/healthz` reports the fix version, then run `Invoke-FridayRelease.ps1 -Action Reset -DeleteThreads` as usual. Reset puts the good release back, so the next run starts clean.

## When it does not pass

| You see | Cause and what to do |
| --- | --- |
| The pull request does not carry a test (`carries no test under app/test/regression`) | Copilot fixed the code but added no test, or put it elsewhere (`Check` names tests added elsewhere; it runs only `app/test/regression`). Comment on the pull request in GitHub asking Copilot for the incident test in `app/test/regression/`, or add the test yourself, then run `Check` again. Nothing is proven until it is there |
| The test passes on the bad build (`proves nothing`) | A useless test: it does not capture the incident. Ask Copilot for cases that fail on the build with the incident. Do not merge on a test that passes both ways |
| Only the test file failed to run on the bad build | The file errors for another reason, such as a missing helper, so no case failed. Ask Copilot to drive the real handler the way `example.test.js` does |
| The test fails on the fix | The fix does not satisfy its own test. Ask Copilot to repair it; do not merge |
| CI is red | Open the failing check. On the Rollback lane the usual cause is `defaults.test.js`, which pins the v1.3.0 behaviour: ask Copilot to update that case in the same pull request. Run `Check` again |
| CI is waiting for approval, or no CI result is reported | GitHub holds workflows from Copilot until a person approves them. Open the pull request and click **Approve and run workflows**, wait, then run `Check` again |
| The pull request targets `main` instead of `bank-run/<run>` (Bank lane) | The platform assigns Copilot with no base branch. Assign Copilot in GitHub yourself with the base branch set, or retarget the pull request |
| The comparison could not run | Read the message: usually dependencies (`npm ci --ignore-scripts` in `<clone>/app`), a clone that is out of date, or no network to GitHub. Nothing was proven |
| `Promote` says the pull request has new commits | Copilot pushed after `Check` passed, so what was proven is not what would be released. Run `Check` again |
| `Promote` says the fix release does not exist | On the Rollback lane you create the tag (step 6); the message lists the commands |

### Copilot takes longer than a few minutes

Copilot usually finishes in 3 to 5 minutes, but nothing guarantees it. While you wait, run `Status -Wait` and open the pull request in GitHub to see what Copilot is doing. Fill the time with the parts of the story that do not need it: walk the room through the rollback and the closing summary, show the agent's issue, or explain what the proof will check. The paid agent keeps billing while you wait, so decide early. If Copilot has not produced a pull request with a test after about 10 minutes, do not wait longer in front of a room: say so, show the issue and what the proof would have checked, and ask Copilot again in GitHub (a comment on the pull request), or run the proof afterwards.

## What stays safe

- Review mode only. The agent's two Azure changes (the rollback and the promotion) each wait for your **Approve**, and the second is proposed only after you have told it the evidence.
- GitHub writes stay behind `ask`. The depth adds no tool policy of its own and no allow rule, and no new Azure grant.
- `Invoke-FridayProve.ps1` calls `gh` only to read (`pr view`, `issue view`, `repo view`, `auth status`). It never merges, comments or edits. Its one push is `publish-fix` on the Bank lane, with your git credentials, after the merge.
- The only Azure write is `Promote -Scope App`, with your own credentials: one `WEBSITE_RUN_FROM_PACKAGE` change, the same one the first rollback used.
- `Check` makes no Azure call, and its records are in `.local`, which git ignores.

## What is proven and what is not

Proven elsewhere in this repository and the app repository:

- The agent's CreateGithubIssue card needs one approval click, and the issue assigned to `copilot` produced a draft pull request in about 9 seconds, with its final title and four changed files about five minutes after the issue ([the T12 numbers](t12-friday-release.md#what-is-proven-and-what-isnt)).
- The agent has no pull-request tool and no GitHub credential in its sandbox.
- An issue body that is too long gets no approval card (escaped bodies of 3,410 to 3,833 characters did, 4,087 and over did not), and the platform's footer carries your subscription ID.
- The app repository's `bank.mjs compare` exits 0 only when the tests fail on the bad build and pass on the fix, and `publish-fix` tags `v2.<run>.1`; its tests run them against a local repository.
- Here, offline: the runner, its refusals and every failure path above run under tests with `az`, `gh`, `git` and `node` mocked. The runner was also run against real `git`, `node` and the app repository's `bank.mjs` on local repositories (`Check` on both lanes, and the Bank lane's tagging with `publish-fix`), with a stand-in for `gh`. Nothing touched Azure or GitHub.

Unproven until the live window, so rehearse before you present:

- That the agent, in a real incident, fills the issue template within the size limit and without an identifier, and names a correct suspected file and line.
- That Copilot, given that issue, adds a regression test in `app/test/regression/` that fails on the bad build for the incident's reason and passes on its fix, on either lane, and what it does about `defaults.test.js`.
- That an instruction in the issue body gets Copilot to open its pull request against `bank-run/<run>`. If it does not, the Bank lane needs the manual assignment above.
- That GitHub runs CI on Copilot's pull request, or how many clicks of **Approve and run workflows** it needs.
- That the fields `gh pr view` returns on your repository match what the runner reads (checks, files, merge commit): they are modelled on the documented shape.
- That the agent proposes the second card from your message and the Stop hook accepts the reply that follows it. The hook is a nudge that has rejected drafts before.
- How long `Check` takes against real GitHub, that the release workflow publishes the fix release's package, and `Promote -Scope App` against a real web app.
- How the evidence page reads in a room.

## Time and cost

The paid agent bills 4 Azure Agent Units an hour from creation until you park or remove it ([cost reference](sre-cost-and-demo-fidelity.md#t12-the-friday-release)), so the minutes you wait for Copilot and the proof are billed. `Check` and `Evidence` themselves cost nothing in Azure.
