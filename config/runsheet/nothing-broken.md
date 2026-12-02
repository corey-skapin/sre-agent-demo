### Act 4: it works when nothing is broken

Needs the `PROACTIVE` module (which needs the Friday release), the agent up and the
ticketing app serving. The three scheduled tasks are paused, so nothing here
runs by itself: you run each one now ([the details]({{proactiveGuideUrl}})). On
2026-11-11 the runs took 1 minute 45 seconds (health check), about 1 minute 30
seconds (drift scan) and 2 minutes 42 seconds (deck), so start them ten minutes
before the beat, and rehearse once anyway.

**Before the beat**, ask your AI tool to:

1. Start the deck first, since it is the longest run:
   `Invoke-ScheduledTask.ps1 -Action Run -Name governance-deck`.
2. Put the three drifts on the web app with `Invoke-DriftDemo.ps1 -Action Start`,
   then run the scan: `Invoke-ScheduledTask.ps1 -Action Run -Name bicep-drift-scan`.
3. Run the health check:
   `Invoke-ScheduledTask.ps1 -Action Run -Name estate-health-check`.

**At the beat**, open the three threads. The health check gives one verdict per area
with the query or command behind each (a parked Arc estate reads Parked, which is the
right answer). The drift scan reports one Benign, one Risky and one Critical
difference, each with the revert it proposes and did not run. For the deck, ask your
AI tool to fetch the file with `Export-SreAgentFiles.ps1 -Source Thread -ThreadId`
and the thread's ID, into a folder outside the repository, and open it. Check the
file first: the download worked live (a six-slide `.pptx` of about 37 KB), but if
there is no file the agent gives you the same slides as Markdown.

**Say:** "Nothing was broken, and it still earned its keep. These are scheduled
tasks, and I ran them by hand a few minutes ago so you'd see the results. Each one
looks at the estate, compares it with what we declared, and reports. It proposes
fixes. A person decides."

Say "read-only by design", never "it can't change anything". The two agents have no
Azure write tool and no GitHub tool, but the deck builder runs Python to build the
file, and Review mode governs the Azure write tool, not Python. What holds is the
instructions and the agent's grants, which the trust beat explains.

**After the beat**, ask your AI tool to run `Invoke-DriftDemo.ps1 -Action Reset`
and then `-Action Status`, which should show all three settings as declared.
