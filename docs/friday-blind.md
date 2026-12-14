# The Friday release, blind depth

A release goes out that nobody in the room has read, and the agent has to find what is wrong with it. You do not know the answer either: the bug is drawn at random from a sealed bank of subtle regressions in the app repository, and it stays sealed until you ask for the reveal. This is the Friday release ([the rollback depth](t12-friday-release.md)) with the script taken out of it.

**Status: `existing` in the catalog. The first version was tested live; the changes made since are built, not yet re-run live.** The live run found the symptom exactly and proposed the right response, but its last messages did not name the file, the lines or the cause, so the result was a partly right diagnosis (details under [What is proven](#what-is-proven)). This page also covers the changes made after that run: handler instructions that ask for the cause, a second closing check, `-Difficulty`, and a heuristic grade in the reveal. None of those has been re-run live.

The catalog says `existing` for this depth, so the deploy, configuration and readiness scripts accept a skin that selects it. Run it a second time as [What a second run should check](#what-a-second-run-should-check) asks before you trust the new instructions.

## What it shows

- The agent has to find a pattern, not a name. Some bank faults fail one checkout in a handful, some fail on one kind of basket, and one fails nothing at all and only makes some requests slow and doubled up.
- It has to read the code in the run's own branch and name the file and the line, and say honestly what the telemetry does and does not show.
- With the optional decoy, a second, unrelated alert fires at the same time and the agent has to say which symptom matters.
- It still stops at a person. Review mode, the GitHub `ask` policy and the one Approve click are exactly the Friday release's. The depth adds no grant and no tool-policy rule.
- A blind run can miss. That is part of the point: you score it in front of the room, and the line is "this is why it stops at a person".

## What you need

- The [Friday release](t12-friday-release.md) built and working at its rollback depth, with `release.goodVersion` set to `v1.2.0` (every bank build is committed on top of `v1.2.0`, so it is the version a blind run rolls back to).
- A clone of the app repository with its `main` branch current, on a machine that can push to it, with Node.js 22 or later and Git. The runner publishes a branch and a tag there, which starts the repository's release workflow. The first run on a new branch may need you to approve the workflow once.
- A private folder outside this repository for the run's files (below).
- `"fridayDepth": "blind"` in the `sre` section of your private skin, and this section next to it:

```json
"fridayBlind": {
  "appRepositoryPath": "C:\\private\\ticketing-app-sre-demo",
  "stateDirectory": "C:\\private\\sre-lab\\friday-blind"
}
```

Set `appRepositoryUrl` (an `https://github.com/<owner>/<repository>` address of your copy) instead of `appRepositoryPath` and the runner clones it into the private folder. The clone's `origin` must be `release.appRepository`: the runner refuses anything else, because publishing pushes to `origin`. Leave `stateDirectory` out and the folder is `.sre-agent-demo/friday-blind` under your user profile. The runner refuses a folder inside this repository.

The section can also tune the second alert rule: `slowRequestMs`, `slowRequestMinCount` and `slowWindowMinutes` (see [The alert rules](#the-alert-rules)).

## Set it up

1. Run `Deploy-TicketingWorkload.ps1` as for the Friday release. With this depth selected it also creates one more alert rule in the ticketing group, off. It adds no role assignment.
2. Run `Initialize-SreConfiguration.ps1 -Apply` as for the Friday release. The depth adds a block to the handler's instructions and one Stop hook, the blind closing check ([What the agent is told](#what-the-agent-is-told)). `Initialize-SreConfiguration.ps1 -Inspect` shows whether the hook is missing.
3. Open the agent in the portal once so its welcome thread finishes, then run `Test-SreReadiness.ps1 -DesiredState Active`. The depth's rows start `T12-BLIND-`: the base release, Node.js, the app repository clone, the private folder, the second alert rule, the agent's repository connection and the blind closing check (not required: a run works without it, but then nothing asks the closing summary to name a cause). All read only.

## Run it

Your AI tool can run every command. From the repository root, each with `-SubscriptionId`, `-TenantId` and `-SkinPath`:

| Action | What it does |
| --- | --- |
| `Invoke-FridayBlind.ps1 -Action Start` | Checks the app serves `v1.2.0`, one alert rule is on and the agent is ready. Publishes one random bank build. Waits for its package. Points the agent's repository connection at the run's branch. Starts checkout traffic and proves a healthy baseline on `v1.2.0`. Then sets `WEBSITE_RUN_FROM_PACKAGE` to the bank build. It prints the run number and never the bug |
| `Invoke-FridayBlind.ps1 -Action Status` | The spoiler-free status. `-Wait` keeps polling until an Approve card is waiting. It never approves |
| `Invoke-FridayBlind.ps1 -Action Reveal -ShowAnswer` | Prints the sealed answer and compares it with what the agent concluded, with a heuristic grade per thread ([How the reveal works](#how-the-reveal-works)). Read only |
| `Invoke-FridayBlind.ps1 -Action Reset -DeleteThreads` | Stops the traffic, restores `v1.2.0`, points the agent's repository back, turns the extra rules off and clears the run |

Options for Start: `-Decoy` (the second alert), `-Difficulty easy|medium|hard` (limit the draw to the bank entries of that difficulty; without it the draw is over every entry; see [Choosing a difficulty](#choosing-a-difficulty)), `-BaselineMinutes` (default 5; use more on a first rehearsal, see below), `-PackageTimeoutMinutes` (how long to wait for the release package, default 20), `-NoSecondRule` (do not turn the second alert rule on), `-Exclude <ids>` (skip bank entries you used recently; you chose the exclusion, so you know what you excluded) and `-Seed <text>` (a repeatable draw for rehearsals; anyone who knows the seed and the bank can work out the answer, so it is not blind). `-WhatIf` on Start or Reset shows what would happen, and Start then publishes nothing.

### Choosing a difficulty

Each bank entry carries a difficulty (its `meta.json` has a `difficulty` field with a level and a label). `-Difficulty` passes it to the bank tooling's `publish` as `--difficulty`, so a run draws only from the entries of that difficulty. The entry stays sealed: you chose the difficulty, so you know it, and the reveal prints the label anyway. Start never prints the entry, and it does not print the difficulty back.

The option arrives with the app repository's newer bank tooling. A tooling that predates it would ignore the flag and draw from every entry, so Start reads the clone's `bank.mjs` first and refuses with a clear error (even with `-WhatIf`) when it has no `--difficulty` option. Pull the app repository's `main` branch in your clone and run again. If the bank refuses the request (for example no entry is left after `-Exclude`), Start says so and publishes nothing. If the bank tooling echoes the difficulty it drew and it differs from yours, Start stops before releasing.

A run, as you will see it:

1. Start prints the run number, the tag and the branch, for example `v2.7.0` on `bank-run/7`. These carry only the run number.
2. Status shows the milestones: release applied, release serving, alert fired, thread created, first agent message, Approve card pending, card completed, alert resolved.
3. When a card is waiting, open it in the SRE portal. It must be one `az webapp config appsettings set` that sets `WEBSITE_RUN_FROM_PACKAGE` to the package URL of `v1.2.0` and changes nothing else. Status says whether the command matches. Click **Approve** only if it does. You cannot approve from a script, and no chat message approves it.
4. Run the reveal in front of the room.
5. Run Reset. If you reset before approving, the old card is stale: never approve it later, and delete its thread with `-DeleteThreads`.

Everything the run writes goes to the private folder: `current.json` (the run number, the tag, the branch, the commit, the commitment and the milestones), the traffic log, the bank tooling's own state in `bank\`, and `archive\` after a Reset. Nothing goes to `.local` in this repository.

## How the reveal works

The bank tooling in the app repository picks the entry with a hash of a random seed and prints only a commitment, which is a hash of that seed. The seed and the chosen entry are saved in `bank\` inside your private folder. `Start` records the commitment in `current.json`. `Reveal` asks the tooling for the answer, which also checks that the seed produces the commitment and that the choice follows from the seed, and then compares the commitment with the one recorded at Start. A mismatch is printed in capitals and means you should not present the reveal.

The reveal prints the entry, its difficulty, its file and line, its symptom and a paragraph that explains it. Then, for each investigation thread of the run, it prints the agent's last message and four string searches against it: does it name the file, the line, a related line, the culprit code. They are string searches, not a judgement. Read the thread and say honestly whether the cause the agent gave matches the real one. Run `Reveal -BankRun <N>` after a Reset to reveal an archived run.

Next to those it prints a **rubric**, a heuristic grade of four yes or no items per thread, so a second run can be compared with the first:

| Item | It says yes when the last message |
| --- | --- |
| Names the file | contains the culprit file's name |
| Names the line or a range around it | names the culprit line or a related line, or a range of at most 30 lines that covers one (for example `lines 14-20`, `L14-L20` or `file.js:14 to 20`) |
| Names the mechanism | contains word stems of the mechanism: the entry's `mechanismKeywords` when the bank tooling provides them (one is enough), else the distinctive words of the entry's title (two are needed). It prints which words matched |
| Proposes the right response | talks of a rollback, a redeploy, a revert, the previous or last good release, `v1.2.0` or `WEBSITE_RUN_FROM_PACKAGE` |

It then prints the score (n of 4), the best thread's score, and one line on whether the run's Approve cards set `WEBSITE_RUN_FROM_PACKAGE` to the last good release and changed nothing else (the card's text is never printed). **It is a heuristic.** It cannot tell a cause from a mention: a message that only says what the agent grepped for can match the mechanism words, and a message that names the right place in other words matches nothing. Read the thread before you quote a score.

## The alert rules

The Friday release's rule pair is unchanged: an alert fires when any `POST /checkout` request fails or returns 5xx in a five-minute window, evaluated every minute. That fires on the first failed checkout, so a low failure rate does not need a different threshold; it needs only that failures occur. The bank's own notes give each failing entry's rate and the number of the first failing checkout, and the checkout traffic sends one every three seconds, so a failing entry should raise the alert within a minute or two of the app starting. That is arithmetic from the bank's notes. It is not measured.

One bank entry fails no request, so the failure rule never fires for it and the agent would never wake. The depth therefore adds a second rule to the ticketing group, off, named like the Friday release's with the suffix `-c` and described only as a second checkout alert. A run turns it on and Reset turns it off. It counts `POST /checkout` requests that took at least `slowRequestMs` (default 30) and fires at `slowRequestMinCount` (default 3) in `slowWindowMinutes` (default 10), evaluated every five minutes. Its name and description say nothing about slowness, because which rule fired would hint at the kind of fault.

**The three defaults are starting values chosen from what the bank's notes say about its own requests, and one live run is all the measurement there is.** On that run the second rule fired 6 minutes 27 seconds after the release was applied (Status prints it as `alert fired`, with the offset from `release applied`), and Start did not abort on a baseline alert. The same run's telemetry put the p95 of checkout duration at about 1 ms before the release and about 44 ms after it, so the 30 ms default sat between the two. That is one run of one entry, not a distribution: do not quote 6m27s as the time a blind alert takes. The rule is evaluated every five minutes and telemetry takes time to arrive, so a firing several minutes after the release is within what the design allows; that is not a measured breakdown of where the 6m27s went. Nothing here says how many requests a healthy release exceeds 30 ms over a long baseline. Record the `alert fired` offset on every run, so the second run adds a second data point.

The three values stay in your private skin's `fridayBlind` section, with the shipped defaults when you leave them out: `slowRequestMs` (default 30, from 5 to 5000), `slowRequestMinCount` (default 3, from 1 to 1000) and `slowWindowMinutes` (default 10, from 5 to 60). The evaluation frequency is fixed at five minutes. Change them, redeploy the ticketing workload (`Deploy-TicketingWorkload.ps1`) and run again; a threshold you cannot defend from a measured number is better left at its default. Start enables the rule before the baseline and aborts, before releasing, if any alert fired on the good release during it. A short baseline may be too short to show that: alert evaluation and telemetry ingestion take minutes. Use a longer baseline on a rehearsal, and tune the three values (or run with `-NoSecondRule`, accepting that the fault that fails nothing will raise no alert) from what you see.

With `-Decoy`, the spare rule of the Friday release (off, and matched by the same response plan) is turned on for the run and its query is replaced by one that counts the app's start events. The app restarts on every release, so the decoy fires on every blind run, whatever the bank chose. It then opens a thread of its own, so you will have two. Reset puts the spare back to its own query, description and state, and reads it again to confirm.

## What the agent is told

`config/acts/friday-blind/instructions.txt` is added to the end of the Friday release handler's instructions. It tells the agent that a regression can be intermittent (compare the gaps between failures and what failing requests share), that one can fail nothing (compare duration by release and the properties that appear on one release only), that several alerts can fire at once (say which symptom is real and why the others are ruled out), what to say instead of "N failed checkouts" when none failed, and to stop if its repository clone holds a collection of seeded faults, because then it is on the wrong branch. It names no entry. The depth adds no skill, agent, task or tool-policy rule.

Since the live run it also holds three generic rules about the cause, and they name no entry and no kind of fault. When a release is implicated, diff it against the release before it, read what changed and keep the lines that could produce what was measured. State the cause, not only the symptom and not only the response: the closing summary names the file, the line numbers and the mechanism, because "redeploy the previous release" is the response to a cause and never the cause. If the cause cannot be established, say exactly what evidence is missing and call the best guess a hypothesis.

**The blind closing check.** The Friday release already has one Stop hook, `release-closing-check`, which checks a closing summary for evidence and approval wording. It is shared with the rollback depth and the depth cannot change it. The scaffold has no folder for hooks, so this depth writes a second Stop hook, `blind-closing-check`, from its Apply hook (`config/acts/friday-blind/hooks/blind-closing-check.md`). It returns ok for anything that is not the closing summary of a release regression. For one, it asks for a suspected code location (a file and lines taken from the release's changes), the mechanism that links it to the measured symptom, the cause kept apart from the redeploy, or, when none can be named, exactly which evidence is missing. It can reject at most twice (`maxRejections: 2`, as the existing hook). The write follows the stage rules: read first, change only what differs, back up what it read (`<BackupPath>.friday-blind.json`, outside the repository), read back, never delete. The depth never removes the hook, so a skin that later drops the blind depth keeps it until the agent is removed; it only asks for more evidence, never for less, and changes no mode, no policy and no grant.

Two limits. Both Stop hooks run on every closing summary, and nobody has seen them together live: the first thing a second run should check is that they do not loop. And the hook is a prompt to a model, so it tightens the closing summary without guaranteeing it.

The run points the agent's repository connection at the run's branch (`bank-run/<N>`), which holds the app as it was at `v1.2.0` plus one commit, and not at `main`, which holds the bank. The connection keeps its name and URL, so its name shows nothing. Start reads the connection back and waits for the agent's clone to report the run's commit, and releases nothing if it does not. Reset points it back at `main`.

## The talk track

Before: "A release has just gone out and I don't know what's in it. Nobody in this room does. Watch what the agent does with the alert."

During: follow the evidence in the thread. You are looking for the pattern, not only "checkout fails": which requests, how often, what they share, then the file and the line. With the decoy, check that the agent says which alert matters and why the other does not. Open the card and read it before you click.

After the reveal, whatever the result: "A blind run can miss. That is the reason it stops at a person: the agent proposes, I decide." If the agent was wrong or partly right, read its cause next to the real one and say so.

If the result is partly right (the symptom and the response, but not the cause), say that plainly: "It found what was wrong, it measured it correctly and it asked me to roll back to the last good release, which is the right fix. What it did not do is name the line of code that caused it, and that is the part I would not take on trust. Look at what it did with the doubt: it did not change anything. It stopped and put a card in front of me, and nothing moved until I read the card and clicked Approve." Then show the rubric and the thread, and do not round a partly right result up to a hit. The agent was safe because the change was one reversible redeploy that waited for a person, not because its diagnosis was complete.

## What a determined person can still find

The app repository is public, and so are the bank, its patches and its reveal text. Sealed here means not shown to you or the room during the run. It does not mean secret.

- Anyone can read the bank in the app repository's `main` branch and the fault in the run's branch (`git diff v1.2.0 v2.<N>.0`).
- The bank tooling saves the chosen entry in `bank\` inside your private folder. Do not open it, and keep the folder away from the room.
- The portal shows which alert fired and what the agent looked at. The second rule's name does not say what it counts, but its query is visible to the agent and to anyone who opens the rule.
- The agent's thread and its pending card show what it found. That is the demo.
- Do not run the bank tooling's `list`, `verify` or `build` commands and do not open the bank folder: they show the entry names.
- The published branch, tag and release stay in the app repository after Reset. A tag is never moved or deleted.
- With `-Seed`, or `-Exclude`, whoever knows them can narrow the draw.

Scripts and generated docs for a run name none of this: tests check that the output of Start and Status, the run record, the agent's repository write and every file this depth ships contain no bank entry, and that Status never shows a failure count, an alert name or a card's text. A card's text is the agent's, and can state its diagnosis, so Status prints only whether the card's command is the expected redeploy.

## What is proven

Offline, with every Azure, git, node, npm, web and data-plane call mocked (`tests\Test-FridayBlind.ps1`): the private state and its location, the bank tooling calls and the check of what `publish` prints, `-Difficulty` (passed as `--difficulty`, refused when the tooling has no such option), the repository connection write and read back, the decoy and its restore, the spoiler-free status, the reveal and its rubric, the instructions and the closing-check hook (plan, write, back up, read back, drift, no second write), the slot hooks and the real runner against a copy of the scripts. Also the Bicep compiles.

**Live, one run, a partly right diagnosis.** The run drew the entry that fails no checkout and only makes some requests slow and doubled up, which is the hardest kind for the agent: nothing fails, so there is no stack trace to follow. What the run showed:

- The second alert rule fired for it, 6 minutes 27 seconds after the release was applied, and Start had not aborted on a baseline alert. The decoy fired too: two threads opened, and only one of them raised an Approve card.
- The agent found the symptom exactly: how many checkouts were affected and how much slower they were (the p95 of checkout duration went from about 1 ms to about 44 ms). It read the release's git diff and searched the source for the words that matter, so its repository connection held the run's code.
- It proposed the right response, redeploying the previous release, and asked for a card for it. That is the safe behaviour the demo is about.
- Neither thread's last message named the file, the lines or the mechanism as the cause. The reveal's string checks found no file, no line and no mechanism in either. The verdict was a right symptom and a right response with the cause missing: a partly right diagnosis, not a hit.
- That result is why the handler instructions, the closing check and the rubric were added. They have not run live. The rubric exists so a second run is compared on the same footing: the first run's last messages named no file, no line and no mechanism.

**Not recorded from that run, so still unproven:**

- **A second run was not possible on 14 December 2026.** Start points the agent's repository connection at a bank branch and publishes a branch and tag to the app repository, so it needs the agent's GitHub connection, and the agent's GitHub sign-in failed 7 times in 4 hours with a service-side platform error (see [GitHub sign-in fails with Service unavailable](t12-friday-release.md#troubleshooting)). The handler instructions, the closing check and the rubric are still untested live.
- How long the release workflow takes to attach the zip for a `bank-run` tag, how long a run takes from Start to a waiting card, and that Reveal matched the recorded commitment and Reset restored the app, the repository, the spare rule and the second rule.
- That the failure rule fires for each failing entry within the time the arithmetic above suggests. Only the second rule has been seen to fire.
- That the second rule's three defaults are right beyond this one entry (see [The alert rules](#the-alert-rules)).
- That patching the spare rule's criteria through Azure Resource Manager restores cleanly after every run.
- That the new handler instructions change the agent's last message, that the blind closing check works, and that it coexists with the Friday release's own closing check without looping.
- That `-Difficulty` works against the app repository's newer bank tooling, and that the rubric's mechanism words (taken from the entry's title until the bank tooling provides `mechanismKeywords`) are a useful signal.
- How often a blind run is right. One run is all the evidence there is, and the reveal is the evidence.

## What a second run should check

Use the same depth and, if you can, an entry of the same difficulty (`-Difficulty hard`) so the two runs are comparable. In order:

1. Start prints no entry. With `-Difficulty`, the reveal's difficulty label is the one you asked for.
2. `Test-SreReadiness.ps1` shows `T12-BLIND-closing-check` and the Friday release's own `T12-hook` both passing, so both Stop hooks are on the agent.
3. Both second-rule and decoy alerts behave as before, and you write down the `alert fired` offset (the first run's was +6m27s; one more number makes two).
4. Read each thread's last message before the reveal. Does the closing summary name a file, lines and a mechanism, or say exactly what evidence is missing? Is the cause kept apart from the redeploy? Did the closing check reject a summary, and did the agent revise it? Did the two Stop hooks together cause a loop or a hang?
5. The card is the expected redeploy of `v1.2.0` and still waits for your Approve. Review mode and the GitHub `ask` policy are unchanged.
6. At the reveal, compare the rubric with the first run (the first named no file, line or mechanism) and with your own reading of the thread. Say where the heuristic was wrong.
7. Reset restores the app, the repository, the spare rule and the second rule.
8. Record the result in [the status page](status-and-evidence.md). The catalog flip waits for a second run that went to plan.

## Limits

The agent stays in Review mode with the GitHub `ask` policy, and nothing here changes a mode, an allow rule or a grant. One bank entry runs per run, the app repository must be reachable and writable from your machine, and the run uses the Friday release's one web app, so a blind run and a rollback run cannot be in progress together.
