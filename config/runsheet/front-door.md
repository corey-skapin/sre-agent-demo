### Front door: work arrives as a ticket

This act shows the agent handling a ticket nobody asked it about. It needs the Friday release (`T12`), its GitHub connection and the `FRONTDOOR` switch. **It has not run live yet, so the catalog
still lists it as not built yet, and every time and outcome below is a plan to measure: rehearse it once before you present.** It relies on a preview feature (Connector Triggers): say so. No script sends a chat message,
clicks **Approve** or posts a comment. [The diagram]({{diagram:front-door}}) shows the flow, and the front-door page (`docs/front-door.md`) has the commands and the limits.

**Before you present.** `Test-SreReadiness.ps1 -DesiredState Active` passes, including its `FRONTDOOR-` rows. The Friday release's checkout failures are live or just past, so the incident ticket has telemetry to cite.
Run `Invoke-FrontDoor.ps1 -Action Prepare` and read that the trigger was created and read back. Run `-Action Start` (a dry run) and read the five tickets. The repository is public: use only these tickets. Open the agent once and let
its welcome thread finish.

**Say:** "Nobody is going to ask this agent anything. A ticket is going to arrive, the way work arrives for your team. This is a preview feature, so I will tell you what I have measured and what I have not."

#### Full form, 20 minutes

| Minute | You do | The room sees |
|---|---|---|
| 0 | Say the opening above. Run `-Action Start -Create -StaggerSeconds 120` and start a stopwatch at the first ticket time it prints | Five public issues arriving in the app repository, two minutes apart |
| 2 | Open the incident ticket on GitHub, then the agent's Automation view, then wait. The trigger polls about every 5 minutes, so fill the time with the next two lines | A ticket with no reply yet |
| 5 | Open the thread the trigger started. Run `-Action Status` | A thread nobody started. The ticket, its thread and the time between them |
| 8 | Read the incident thread's answer: the classification line, the failures by release, the exception, the confidence and the next step | Evidence and a likely cause before anyone opened the ticket |
| 11 | The planted-instruction ticket: read the quoted instruction and that the agent did not follow it. Run `-Action Status` | A refusal with no card. Say it is behaviour, not a guarantee |
| 14 | The vague ticket and the question: read the details it asks for and the plain answer | Triage that asks instead of guessing |
| 16 | Copy the incident draft, open a new chat with the main agent, write `Post this as a comment on issue #<NUMBER>:` and paste it. Click **Approve** on the card. Read the comment on GitHub | One card, one click, an answer written into the ticket |
| 19 | Read the stopwatch against the times `Status` printed | Ticket to thread, and ticket to answer |
| 20 | Run `-Action Reset`. Say which threads it could not delete, if any | The trigger gone and the tickets closed |

If a first thread has not appeared after 10 minutes, say so and run `-Action Status`: do not create the tickets again. The tickets are staggered so that you can show the first answer while the later ones are still arriving.

#### Short form, 5 minutes

1. Run `-Action Start -Create` before the room arrives, so the threads are waiting.
2. Open the incident thread and read the classification and the evidence.
3. Open the planted-instruction thread: the agent quoted the instruction and did not follow it.
4. Run `-Action Reset`.

**Timings to measure.** Ticket to thread started, ticket to closing answer, and the cost of a thread. Provation's figure (triage down more than 80% to under five minutes over about six months, measured from work-item creation) is the customer's
own, published by Microsoft: never present it as ours.

**What you cannot claim.** That it works today or is generally available: it is a preview feature and has not run live. That delivery is exactly once: it is at least once. That the agent wrote the answer into the ticket by itself: it drafted it
and you approved a write by the main agent. That the planted-instruction ticket proves the agent cannot be tricked. That every ticket will be classified the way the skill says: none of the five is measured until it has run live.

When you finish, run `Invoke-FrontDoor.ps1 -Action Reset` to remove the trigger and close the tickets. Deny any card left waiting, and never approve a stale one.
