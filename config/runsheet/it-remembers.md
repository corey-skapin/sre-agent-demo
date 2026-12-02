### Act 3: it remembers

Needs the `MEMORY` module, the agent up and one earlier investigation on this agent,
so there is something to remember ([how the notes work]({{memoryGuideUrl}})). The
Friday release is the easiest one to repeat.

1. About 30 minutes before, run one incident to the end and let the thread finish:
   the Friday release if it is configured here, or the Container App reset from step
   6. The agent writes its notes while it works (about 3 minutes after the approved
   fix, measured), and the Friday alert takes about 17 minutes to resolve, so a
   chat asked sooner is told the alert is still Fired. Then ask your AI tool to check
   that the notes exist with `Export-SreAgentFiles.ps1 -Source Notes -List`.
2. At the beat, open a new chat and ask: "Have we had an incident on this estate
   before? What was the cause and what fixed it?" It should cite the warm-up
   incident: what broke, why, and the change that fixed it. If it doesn't, say so:
   the notes didn't carry, and that is a finding, not a demo.
3. Say what the notes are. The agent wrote them itself during the warm-up, beside a
   short overview that a person wrote by hand and seeded when the agent was built.
   Don't present the hand-written overview as something the agent learned.

Rehearsals teach the agent: a second run reads the first run's notes and counts its
failures. For a clean first look, rebuild the agent; there is no way to clear the
notes in place. A rebuild doesn't clear Log Analytics or the Activity Log, so the
agent can still find earlier releases there, as it did on 2026-11-11.
