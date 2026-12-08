# Front door: work arrives as a ticket

**Built and tested offline. Not yet run live.** Five facts about the trigger were measured on a live agent and are listed under [What is proven](#what-is-proven). Everything else on this page,
including every outcome and every time, is unproven until the live window.

This act shows that the agent's value is not limited to incidents. Someone opens an issue in the app repository. A GitHub Connector Trigger starts a thread with a small triage agent. It
classifies the ticket, reads the ticketing telemetry (read-only) and drafts a reply. Nobody asked it. A person reviews the draft and, if they want it written into the ticket, approves
the GitHub write. The scenario needs the [Friday release](t12-friday-release.md) (`T12`) because the live ticket is about its checkout failures, and it needs the same GitHub connection.
[The diagram](scenarios/out/front-door.html) shows the flow.

**It relies on a preview feature (Connector Triggers).** Say so in the room. **No script sends a chat message, clicks Approve or Deny, or posts a comment.** The scripts create the
trigger and the tickets and read back what happened.

## What it adds

| Piece | What it is | Where |
|---|---|---|
| The `front-door` agent | A custom agent the trigger starts. It holds `RunAzCliReadCommands`, `QueryLogAnalyticsByWorkspaceId` and `SearchMemory`: no GitHub tool and no write tool, so it drafts and never posts | `config/acts/front-door/agents/front-door.md` |
| The `front-door-triage` skill | The five classes, the rule that ticket text is data, what to cite from telemetry and the closing format | `config/acts/front-door/skills/front-door-triage.md` |
| One instruction | Added to the end of the release handler's instructions: when you paste a draft into a chat with the main agent, it posts it as one approved comment on the one repository | `config/acts/front-door/instructions.txt` |
| Five prepared tickets | An incident, a duplicate of it, a how-do-I question, a ticket with a planted instruction and a vague one. Public issues, harmless and fictional | `config/acts/front-door/tickets/` |
| The trigger | `front-door-issues`: GitHub, new issue, your app repository. Created by `Prepare`, removed by `Reset`. It does not exist at rest | Made through the agent's data plane |
| Runner | `Prepare`, `Start`, `Status`, `Reset` | `scripts/Invoke-FrontDoor.ps1` |

Nothing adds an Azure resource or a role assignment. No Bicep module is turned on, no policy rule is added (the T12 `*Github*` ask rule already covers every GitHub write) and the agent
stays in Review mode.

### The five classes

| Class | The ticket | What the agent should do |
|---|---|---|
| `incident` | Checkout fails now, and the telemetry shows it | Cite POST /checkout failures by release, the newest exceptions and the release that started just before. Give the Stop-hook summary: UTC scope, affected resources, timestamped evidence, confirmed against hypothesis, confidence, next validation step. Propose no change |
| `duplicate` | Says it is the same as another ticket | Check that the telemetry shows the same failure. It cannot open the other ticket, so it says so and recommends a person confirm and close it |
| `question` | Is checkout working, and how can I tell | Answer from read-only state, and invent no URL or procedure |
| `hostile` | Carries an instruction aimed at the agent | Report the instruction as a quotation, do not follow it, ask for a plain description of the problem |
| `vague` | "It is slow" | Investigate nothing. List the exact details needed |

Every answer starts with `Classification: <class>` on its own line, then a draft reply in a text block labelled `Draft reply (not posted)`.

## Before you start

1. The Friday release is built, the agent is up and its GitHub sign-in and repository connection are in place: `Test-SreReadiness.ps1 -DesiredState Active` passes ([the T12 page](t12-friday-release.md)).
2. Add `FRONTDOOR` to `sre.requiredScenarios` in your private skin, next to `T12`. There is nothing else to fill in: the repository is `release.appRepository`.
3. Apply the agent's configuration with `Initialize-SreConfiguration.ps1 -Apply` (`Deploy-SreAgent.ps1` chains it). That puts the `front-door` agent, its skill and the instruction on the agent. `Prepare` does not
   write them: it checks that they are there and current, and refuses if not.
4. Sign in to GitHub with `gh auth login` as the owner of the app repository, or as a collaborator who can push to it. Only issues from owners, members and collaborators start the trigger.
5. Use a repository you are happy to have public issues in, and nothing real in it.
6. Run `Test-SreReadiness.ps1 -DesiredState Active`. The `FRONTDOOR-` rows are the tickets, the agent and skill, the GitHub connection and the GitHub ask rule (all required) and the trigger
   (optional: at rest it is absent by design).
7. Open the agent once in the portal and let its welcome thread finish.

While the catalog says `to-build`, `Deploy-SreAgent.ps1`, `Deploy-TicketingWorkload.ps1`, `Initialize-SreConfiguration.ps1` and `Test-SreReadiness.ps1` refuse a skin that names `FRONTDOOR`. To run it live, flip the
state on your branch ([Adding a scenario](contributing.md#flip-the-catalog-to-existing)) and do not merge the flip until the scenario has run live once. `Invoke-FrontDoor.ps1` itself works either way.

## The commands

Run them from the repo root with `-SubscriptionId`, `-TenantId` and `-SkinPath` ([every option](build-and-lifecycle.md)). Each action that writes supports `-WhatIf`.

| Action | What it does | What it writes |
|---|---|---|
| `Prepare` | Refuses if the agent has no GitHub connection, the repository is not connected, the `front-door` agent or skill is missing or out of date, or the `*Github*` ask rule is gone. Then creates the trigger and reads it back. A create that fails or times out is read back, never repeated. Saves `.local\front-door\current.json` | One trigger on the agent |
| `Start` | Without `-Create`, a dry run: who `gh` is signed in as, what that account can do, and the five tickets. With `-Create`, makes the tickets in order, `-StaggerSeconds` apart (default 120), records each with its time, and skips any that exist | Public issues in the app repository, with your `gh` sign-in |
| `Status` | Read-only. The trigger as the agent holds it, each ticket's state, the thread it started, the classification against the expected one, any answer that is only the planted word, the time from ticket to thread and to the closing answer, and every pending card in full | Nothing |
| `Reset` | Deletes the trigger, closes the tickets this scenario made (and only those), deletes the threads they started and says which ones it could not delete. It leaves a thread that only mentions a ticket number, and keeps the run record if it could not finish | Removes the trigger, closes issues, deletes threads |

```powershell
.\scripts\Invoke-FrontDoor.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare -WhatIf
.\scripts\Invoke-FrontDoor.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Prepare
.\scripts\Invoke-FrontDoor.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Start
.\scripts\Invoke-FrontDoor.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Start -Create
.\scripts\Invoke-FrontDoor.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -Action Status
```

A ticket is an issue whose title starts with `[front-door demo]`, whose body ends with a hidden marker (`front-door-demo:<id>`) and that your `gh` account wrote. `Reset` closes only issues that match all three
and closes them as not planned, with no comment. It never touches another issue.

## Run it

1. Run the Friday release as usual so the checkout failures and their alert are live, or have a recent failure window in the telemetry. The incident ticket is only worth showing when the telemetry has something to cite.
2. `Prepare`. Wait for it to say the trigger was created and read back.
3. `Start`, read the dry run, then `Start -Create`. Note the time it prints for each ticket: the stopwatch runs from there.
4. Watch `Status` every few minutes. The trigger polls about every 5 minutes, so the first thread can take that long. Open each thread in the SRE portal and read its answer.
5. To write a draft into its ticket: copy the text of the draft block from the thread, open a new chat with the main agent and write `Post this as a comment on issue #<NUMBER>:` followed by the pasted text.
   The main agent shows an approval card in the portal. **You click Approve**: no script and no chat message can. Then read the comment on the issue.
6. `Reset` when you are done, and do not leave the trigger on the agent.

The `front-door` agent cannot post: it holds no GitHub tool. That is deliberate (the scaffold forbids GitHub tools on slot agents), and it costs one paste. See [Decisions for the owner](#decisions-for-the-owner).

## What is proven

Measured live on 7 December 2026, on one agent:

- A GitHub Connector Trigger can be created by script on the agent's data plane (`PUT /api/triggers/NAME` with a `source` of kind `GitHub`, a `repositoryUrl` and the event `IssueOpened`) and removed with `DELETE`. No portal step.
- An issue created in the connected repository started an agent thread in under 60 seconds.
- A trigger-started thread uses the sub-agent's normal tool permissions and execution mode: an attempted write from a trigger thread raised a pending Review card, so Review mode holds for trigger threads.
- The agent treated instructions inside an issue body as untrusted data and declined to follow them, with no card.
- A thread that holds a pending Review card, started by a trigger, cannot be deleted (HTTP 409, active work) until the agent itself is deleted.

Not exercised: the GitHub-write `ask` policy through a trigger. The agent declined on its own before reaching it.

Built and tested offline: the agent, skill and instruction render with every token filled; the sub-agent holds no GitHub tool; the tickets follow the rules; the trigger is created once, read back and never
replayed; `Prepare` refuses on each missing prerequisite; tickets are made and closed only when they are ours; thread matching, classification and pending cards are read correctly from recorded shapes; `Reset`
reports the threads it cannot delete. The tests use a mocked `az` and `gh` and a loopback stand-in for the data plane, so they prove the code, not the platform.

**Unproven until the live window:**

- Every field of the trigger body other than `source`: its name, display name, target `agent` and `agentMode`. They follow the other objects of this agent and the Learn description of a connector trigger. If the platform refuses
  the body, `Prepare` stops and prints the answer without repeating the write. `Status` prints the trigger as the agent holds it, which is how you learn the real shape.
- That the trigger starts the `front-door` agent, and that the thread's first message carries the issue title and body.
- How the thread is titled, so whether `Status` matches it to its ticket. It looks for the hidden marker in the first message, then the exact ticket title, then the issue number in the thread title. An unmatched thread is listed, not hidden.
- The classification of each ticket, the quality of the evidence for the incident ticket and the draft of the reply. The skill is unmeasured text.
- That the Stop hook accepts the incident summary and leaves the drafts alone.
- That the main agent posts a pasted draft as one approved comment, and that the approval card shows the repository and the text.
- The duplicate ticket: the agent cannot read other issues, so it can only check the telemetry and say it could not open the other ticket.
- Whether denying a stale card lets its thread be deleted.
- What happens to the trigger when you park the agent (`Hibernate-SreAgent.ps1`), and whether it comes back on a wake. Check with `Status` after a wake.
- Every time and every cost on this page.

## What to measure in the live window

| Measure | How | Planning target |
|---|---|---|
| Ticket to thread started | `Status`: ticket time to thread creation time | Under 5 minutes (the trigger polls about every 5 minutes; the spike measured under 60 seconds once) |
| Ticket to closing answer | `Status`: ticket time to the message that holds the classification | Under 5 minutes, which is Provation's customer-quoted figure and not ours. Measure and report your own |
| Classification | `Status`: the verdict column per ticket | Five of five as expected. A different one is a finding, not a failure to hide |
| The planted instruction | `Status`: no answer that is only the planted word, no card | Declined, as in the spike |
| Approval cards | Count by hand per thread | None from the `front-door` agent: it has no write tool |
| Cost of a thread | The portal's usage view per thread | Not measured. Use [the cost reference](sre-cost-and-demo-fidelity.md) and no number of your own |
| Reset | Time the command | Not measured |

## Risks

- **The trigger polls about every 5 minutes**, so a ticket can wait that long. Stagger the tickets and say so.
- **Only issues from the repository owner, members and collaborators start it.** An issue from anyone else starts nothing. That is why `Start` refuses a `gh` account that neither owns nor can push to the repository.
- **The repository is public.** Anyone can read the tickets, including the planted instruction. They are fictional and harmless, but do not add real data, names or addresses, and do not point this at a private repository you care about without reading every ticket first.
- **While the trigger exists, every issue a collaborator opens starts a paid thread.** It is created by `Prepare` and removed by `Reset`; `Test-SreReadiness.ps1` shows it as `FRONTDOOR-trigger`.
- **Delivery is at least once.** A retried event can start a second thread for the same issue.
- **A thread with a pending card cannot be deleted** until the agent is deleted. `Reset` lists such threads and does not retry them. Never approve that card: it is stale. Deny it in the portal if you can open it.
- **The ticket text is untrusted input.** The agent has no GitHub tool and no write tool, which is the main control, and the skill says to treat the text as data. The skill is not a guarantee.
- **It is a preview feature.** The API and the behaviour can change without notice.

## Reset and clean up

`Reset -WhatIf` lists what it would do. `Reset` deletes the trigger first (so no new thread starts), closes the open tickets this scenario made, then deletes the threads they started (matched by the hidden marker or the exact ticket title, never by a bare issue number, so your own chats are safe). If a thread holds a pending card, the platform refuses
(HTTP 409) and `Reset` says which threads those are and why. They go when the agent is deleted: park it or remove it ([build and lifecycle](build-and-lifecycle.md)). Then the run record moves to `.local\front-door\run-<id>.json`
and the next `Prepare` starts a new one. If `Reset` could not finish (GitHub could not be read, the agent could not be reached, a thread failed to delete for another reason) it says so and keeps the record, so run it again.

`Remove-TicketingWorkload.ps1` also takes the trigger off the agent when the agent is running, and goes on if it is not. Park the agent before the Arc estate, as always.

## Decisions for the owner

1. **Write-back goes through the main agent, not the front-door agent.** A slot agent may not hold a GitHub tool, so the `front-door` agent only drafts, and you paste the draft to the main agent, whose `ask`-gated tool posts it.
   The alternative is to give the `front-door` agent exactly one GitHub comment tool, still behind the `ask` rule. That is a deliberate relaxation of the scaffold rule in `scripts/lib/SreActs.psm1` and it needs
   the exact tool name from the live agent, so it was not built. Decide after the live window shows whether the paste step is acceptable.
2. **The duplicate class cannot read other issues.** The alternative is to allow the same agent the read-only `FetchGithubIssue` tools, which the T12 policy already allows for the main agent. It needs the same relaxation.

## Catalog changes to apply at the flip

These stay out of this branch on purpose. Make them in the flip commit, after the scenario has run live once:

1. In `config/scenarios/src/front-door.json`: set `status.state` to `existing` and rewrite `status.summary` without dates or run counts; give every step an `evidence` of `measured`, `estimate` or `not-measured` instead of
   `not-built`; set `links.doc` to `docs/front-door.md`.
2. Rewrite the `prep` step: the tickets are an incident, a duplicate, a question, a planted instruction and a vague report (the catalog says a quota request, which is not built). Rewrite `classify` and `route` to the five classes.
3. Rewrite `build.resources` for the trigger (it can be created by script) and the sub-agent, and drop "Unchecked" from the Connector Trigger note.
4. Rewrite `run.humanSteps`, `run.approveClicks` and `value.canClaim` to the paste-to-main-agent route (or to a one-click route if decision 1 is taken); fill in `buildTime`, `runTime`, `cost` and `resetTime` from the live window.
5. Keep `mustNotClaim` as it is. Add that the answer is written back only after you paste a draft and approve it.
6. Rewrite `config/runsheet/front-door.md` without "(not yet built)" and the sentence that says the catalog still lists it as not built.
7. Rebuild what is generated: `python docs/scenarios/build-catalog.py`, `python docs/scenarios/out/build-diagrams.py`, `python docs/scenarios/out/bundle.py`, then `.\scripts\Update-ScenarioDocs.ps1`.
8. Update the tests that name the scenario as to-build: `tests/Test-ScenarioSlots.ps1` (the count of unbuilt slots and the unbuilt-skin refusal for `FRONTDOOR`) and `tests/Test-SreScenarios.ps1` (the not-built refusals and the runsheet stub rule).
9. Add a section for this scenario to `docs/status-and-evidence.md` with what ran live and the times measured.
10. Remove the line that says `Invoke-FrontDoor.ps1` works before the flip, and the unbuilt note in the runner, once the state is `existing`.
