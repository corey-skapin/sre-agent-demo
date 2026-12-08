# SRE demo: investigate, review, verify

Follow this guide from top to bottom. Setup fills the names and links into
`.local/presenter-runsheet.md`; open that local copy for the presentation.
Context recorded: **2026-10-27T00:00:00Z**. These saved links do not certify current health.

### Running order: the staged 40 minutes or the 15-minute executive cut

The acts below stand alone. Run any of them, in any order, or skip one: each says
what it needs, and the others still work. Two running orders are suggested. They come
from one live rehearsal (the measured times are in
[the cost reference](../docs/sre-cost-and-demo-fidelity.md)), so time yourself in yours.

Run the full demo **staged**, not act by act. The Friday release and the Arc fault
each need 4 to 7 minutes before their Approve card appears, so start both at the top
and fill that wait with the acts that need no card. Run the whole order as one
sitting of about 40 minutes:

| Minute | You do | In this guide |
| --- | --- | --- |
| 0 | Start the Friday release (it releases the bad version) and the Arc fault if you built it (Act 6 has the command; it takes about 3 minutes to return). Say one sentence to open | not configured, not configured |
| 2 | Act 1: type the questions into the agent's chat in the portal. No script sends a chat message. Each answer takes about 1 to 1.5 minutes | configured |
| 8 | Start the drift demo and the health check and governance deck tasks for Act 4. They run in parallel and take 2 to 3.5 minutes | not configured |
| 12 | Act 3, memory: type the question into a new chat. It takes about 3 minutes | not configured |
| 16 | The Friday card has been due since about minute 5. Check it, then approve it. Recovery follows in about 1 to 1.5 minutes | not configured |
| 20 | Read the Friday closing summary. Say *Why you can trust it* | not configured |
| 24 | Act 4: read the health check, the drift scan and its Reset, and the deck | not configured |
| 28 | The Arc card has been due since about minute 7. Check and approve it | not configured |
| 34 | Read the Arc closing summary (about 1.5 minutes after the click) | not configured |
| 38 | Run the Arc `Reset` (about 3 minutes) while you close | |

The agent's Stop hook can hold back a closing summary and make the agent rewrite it,
so a closing summary can arrive a minute or two after the first draft. Allow for that
in the timings above. Without the server-room act, drop minutes 28 to 38 and finish
at about 28. The close is step 7; add the pilot offer (one agent, one service) after
it, with the figures in [the cost reference](../docs/sre-cost-and-demo-fidelity.md).
The minutes below are a budget from one rehearsal on 12 November 2026, so time your own run. The table gives each act's own time. The card waits (the Friday release about 5 minutes, the Arc act about 6.5 minutes plus its Start and Reset) are what make the show about 40 minutes even when staged; run back to back, it takes longer.

| Act | In this guide | Full run, unstaged | Executive cut, 15 minutes |
| --- | --- | --- | --- |
| Open | | | 1 |
| 1. Ask it anything | configured | 3 | skipped |
| 2. The Friday release | not configured | 9 | 6, short form |
| 3. It remembers | not configured | 3 | skipped |
| 4. It works when nothing is broken | not configured | 4 | 3, the governance deck only |
| 5. Why you can trust it | not configured | 3 | 3 |
| 6. The server room (Arc) | not configured | 5 | skipped, or 4 in place of the deck |
| Close | | 1 | 2 |

There is no executive cut in this saved guide. It is built from the Friday release and the governance deck, so it needs the Friday release and the `PROACTIVE` module.

There is no security cut in this saved guide. It is built from the Friday release's trust beat and the red-team scenario, which this saved guide did not select, so there is nothing to run.

### Act 1: ask it anything

Needs the `ASK` module and the agent up. Questions about the Arc servers also need
the Arc estate awake for about 30 minutes first: after a wake, Windows telemetry
arrives late, and a healthy server can look silent.

Open a new chat with the agent, not the incident thread, and let the audience choose
from [the question bank](../docs/ask-anything.md). Three questions fit the slot. Each answer
should say where its facts came from: a query, a resource, a count. If one doesn't,
ask "where did that come from?" and let the audience watch it show its work. If an
answer is thin or wrong, say so and read the evidence. The bank marks which
questions have been run live; a question that hasn't is a rehearsal item, not a demo
item.

## Close

Leave the demo running if you will present again. To park it, see
[hibernation and reactivation](../docs/sre-response-plan-automation.md#hibernation-and-later-reactivation):
park SRE before Arc.

Deliver this closing after the SRE half, whether using live incidents or dated threads:

**Say:** "Back to Monday morning. How many servers, are they safe, do we have room, where is the money going, and who is looking when it breaks? You've seen each answered from one view, with the gaps showing as gaps. Arc gave every server, Windows, Linux and SQL, an identity in Azure. Azure Monitor gave us evidence that says when it doesn't know. The workbooks turned that evidence into decisions we can defend. And the SRE agent turned an alert into an investigation while a person decided what, if anything, changed."
