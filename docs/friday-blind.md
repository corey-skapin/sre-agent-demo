# The Friday release, blind depth

A release goes out that nobody in the room has read, and the agent has to find what is wrong with it. You do not know the answer either: the bug is drawn at random from a sealed bank of subtle regressions in the app repository, and it stays sealed until you ask for the reveal. This is the Friday release ([the rollback depth](t12-friday-release.md)) with the script taken out of it.

**Status: built and tested offline, never run live.** The catalog still says `to-build` for this depth, so `Deploy-TicketingWorkload.ps1`, `Initialize-SreConfiguration.ps1` and `Test-SreReadiness.ps1` refuse a skin that selects it. To run it from your branch, flip the blind depth's `state` to `existing` in `config/scenarios/src/friday-release.json` on that branch (and rebuild the generated files, see [Adding a scenario](contributing.md#adding-a-scenario)), and do not merge the flip before it has run live once. Everything under [What is proven](#what-is-proven) is unproven until then.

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
2. Run `Initialize-SreConfiguration.ps1 -Apply` as for the Friday release. The depth adds only a paragraph to the handler's instructions ([What the agent is told](#what-the-agent-is-told)).
3. Open the agent in the portal once so its welcome thread finishes, then run `Test-SreReadiness.ps1 -DesiredState Active`. The depth's rows start `T12-BLIND-`: the base release, Node.js, the app repository clone, the private folder, the second alert rule and the agent's repository connection. All read only.

## Run it

Your AI tool can run every command. From the repository root, each with `-SubscriptionId`, `-TenantId` and `-SkinPath`:

| Action | What it does |
| --- | --- |
| `Invoke-FridayBlind.ps1 -Action Start` | Checks the app serves `v1.2.0`, one alert rule is on and the agent is ready. Publishes one random bank build. Waits for its package. Points the agent's repository connection at the run's branch. Starts checkout traffic and proves a healthy baseline on `v1.2.0`. Then sets `WEBSITE_RUN_FROM_PACKAGE` to the bank build. It prints the run number and never the bug |
| `Invoke-FridayBlind.ps1 -Action Status` | The spoiler-free status. `-Wait` keeps polling until an Approve card is waiting. It never approves |
| `Invoke-FridayBlind.ps1 -Action Reveal -ShowAnswer` | Prints the sealed answer and compares it with what the agent concluded. Read only |
| `Invoke-FridayBlind.ps1 -Action Reset -DeleteThreads` | Stops the traffic, restores `v1.2.0`, points the agent's repository back, turns the extra rules off and clears the run |

Options for Start: `-Decoy` (the second alert), `-BaselineMinutes` (default 5; use more on a first rehearsal, see below), `-PackageTimeoutMinutes` (how long to wait for the release package, default 20), `-NoSecondRule` (do not turn the second alert rule on), `-Exclude <ids>` (skip bank entries you used recently; you chose the exclusion, so you know what you excluded) and `-Seed <text>` (a repeatable draw for rehearsals; anyone who knows the seed and the bank can work out the answer, so it is not blind). `-WhatIf` on Start or Reset shows what would happen, and Start then publishes nothing.

A run, as you will see it:

1. Start prints the run number, the tag and the branch, for example `v2.7.0` on `bank-run/7`. These carry only the run number.
2. Status shows the milestones: release applied, release serving, alert fired, thread created, first agent message, Approve card pending, card completed, alert resolved.
3. When a card is waiting, open it in the SRE portal. It must be one `az webapp config appsettings set` that sets `WEBSITE_RUN_FROM_PACKAGE` to the package URL of `v1.2.0` and changes nothing else. Status says whether the command matches. Click **Approve** only if it does. You cannot approve from a script, and no chat message approves it.
4. Run the reveal in front of the room.
5. Run Reset. If you reset before approving, the old card is stale: never approve it later, and delete its thread with `-DeleteThreads`.

Everything the run writes goes to the private folder: `current.json` (the run number, the tag, the branch, the commit, the commitment and the milestones), the traffic log, the bank tooling's own state in `bank\`, and `archive\` after a Reset. Nothing goes to `.local` in this repository.

## How the reveal works

The bank tooling in the app repository picks the entry with a hash of a random seed and prints only a commitment, which is a hash of that seed. The seed and the chosen entry are saved in `bank\` inside your private folder. `Start` records the commitment in `current.json`. `Reveal` asks the tooling for the answer, which also checks that the seed produces the commitment and that the choice follows from the seed, and then compares the commitment with the one recorded at Start. A mismatch is printed in capitals and means you should not present the reveal.

The reveal prints the entry, its file and line, its symptom and a paragraph that explains it. Then, for each investigation thread of the run, it prints the agent's last message and four string searches against it: does it name the file, the line, a related line, the culprit code. They are string searches, not a judgement. Read the thread and say honestly whether the cause the agent gave matches the real one. Run `Reveal -BankRun <N>` after a Reset to reveal an archived run.

## The alert rules

The Friday release's rule pair is unchanged: an alert fires when any `POST /checkout` request fails or returns 5xx in a five-minute window, evaluated every minute. That fires on the first failed checkout, so a low failure rate does not need a different threshold; it needs only that failures occur. The bank's own notes give each failing entry's rate and the number of the first failing checkout, and the checkout traffic sends one every three seconds, so a failing entry should raise the alert within a minute or two of the app starting. That is arithmetic from the bank's notes. It is not measured.

One bank entry fails no request, so the failure rule never fires for it and the agent would never wake. The depth therefore adds a second rule to the ticketing group, off, named like the Friday release's with the suffix `-c` and described only as a second checkout alert. A run turns it on and Reset turns it off. It counts `POST /checkout` requests that took at least `slowRequestMs` (default 30) and fires at `slowRequestMinCount` (default 3) in `slowWindowMinutes` (default 10), evaluated every five minutes. Its name and description say nothing about slowness, because which rule fired would hint at the kind of fault.

**These three defaults are starting values chosen from what the bank's notes say about its own requests. They have not been measured on App Service, and nothing here says how many requests a healthy release exceeds 30 ms.** Start enables the rule before the baseline and aborts, before releasing, if any alert fired on the good release during it. A short baseline may be too short to show that: alert evaluation and telemetry ingestion take minutes. Use a longer baseline on your first rehearsal, and tune the three values (or run with `-NoSecondRule`, accepting that the fault that fails nothing will raise no alert) from what you see.

With `-Decoy`, the spare rule of the Friday release (off, and matched by the same response plan) is turned on for the run and its query is replaced by one that counts the app's start events. The app restarts on every release, so the decoy fires on every blind run, whatever the bank chose. It then opens a thread of its own, so you will have two. Reset puts the spare back to its own query, description and state, and reads it again to confirm.

## What the agent is told

`config/acts/friday-blind/instructions.txt` is added to the end of the Friday release handler's instructions. It tells the agent that a regression can be intermittent (compare the gaps between failures and what failing requests share), that one can fail nothing (compare duration by release and the properties that appear on one release only), that several alerts can fire at once (say which symptom is real and why the others are ruled out), what to say instead of "N failed checkouts" when none failed, and to stop if its repository clone holds a collection of seeded faults, because then it is on the wrong branch. It names no entry. The depth adds no skill, agent, task or tool-policy rule.

The run points the agent's repository connection at the run's branch (`bank-run/<N>`), which holds the app as it was at `v1.2.0` plus one commit, and not at `main`, which holds the bank. The connection keeps its name and URL, so its name shows nothing. Start reads the connection back and waits for the agent's clone to report the run's commit, and releases nothing if it does not. Reset points it back at `main`.

## The talk track

Before: "A release has just gone out and I don't know what's in it. Nobody in this room does. Watch what the agent does with the alert."

During: follow the evidence in the thread. You are looking for the pattern, not only "checkout fails": which requests, how often, what they share, then the file and the line. With the decoy, check that the agent says which alert matters and why the other does not. Open the card and read it before you click.

After the reveal, whatever the result: "A blind run can miss. That is the reason it stops at a person: the agent proposes, I decide." If the agent was wrong or partly right, read its cause next to the real one and say so.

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

Offline, with every Azure, git, node, npm, web and data-plane call mocked (`tests\Test-FridayBlind.ps1`): the private state and its location, the bank tooling calls and the check of what `publish` prints, the repository connection write and read back, the decoy and its restore, the spoiler-free status, the reveal, the slot hooks and the real runner against a copy of the scripts. Also the Bicep compiles.

**Nothing live is proven.** Until the first live window, treat each of these as unproven:

- That the bank tooling publishes from your clone, and that the app repository's release workflow builds and attaches the zip for a `bank-run` tag, and how long it takes.
- That the agent's data plane accepts a branch such as `bank-run/7` on its repository connection, that its clone follows it, and that it reports the run's commit as `latestCommit`. If it does not, Start stops before releasing.
- That the agent reads the right branch, and that the handler instructions make it cope with an intermittent fault and with one that fails nothing.
- That the failure rule fires for each failing entry within the time the arithmetic above suggests.
- That the second rule fires for the entry that fails nothing, and does not fire on the good release. Its three defaults are unmeasured.
- That patching the spare rule's criteria through Azure Resource Manager is accepted, and that it restores.
- That the decoy fires on every run and that the agent chooses between two alerts sensibly.
- That the agent's thread messages carry the text the reveal compares (the code reads the `text` of the agent's messages, a field the offline tests assume).
- How long a run takes from Start to a waiting card, and how often a blind run is right. Nothing here is measured, and the reveal is the evidence.

## What the live window must check

In order: Start prints no entry; the agent's repository reads the run's branch; the alert fires and the thread opens; Status shows nothing that hints at the bug; the card is the expected redeploy; Reveal matches the commitment; Reset restores the app, the repository, the spare rule and the second rule; record the result in [the status page](status-and-evidence.md) and flip the catalog.

## Limits

The agent stays in Review mode with the GitHub `ask` policy, and nothing here changes a mode, an allow rule or a grant. One bank entry runs per run, the app repository must be reachable and writable from your machine, and the run uses the Friday release's one web app, so a blind run and a rollback run cannot be in progress together.
