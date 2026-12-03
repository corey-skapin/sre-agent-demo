### Act 6: the server room (Arc)

Needs the `ARC` module (which needs T11), the agent up, the Arc estate awake for at
least 30 minutes and the repair script installed on the server
([the details]({{arcGuideUrl}})). The line-of-business app on
`{{arcMachineResourceIdName}}` breaks, the agent diagnoses it and proposes one
repair, and a person approves it.

**Before the beat**, about 15 minutes before (one run took 6 minutes 51 seconds from
the fault to the card, and the alert's five-minute check can add up to five more, so
rehearse once), ask your AI tool to:

1. Check the estate with `Invoke-ArcServerRoom.ps1 -Action Check`. Every row should
   pass. A server that has been Connected for under 30 minutes is pending: wait.
2. Break the app with `Invoke-ArcServerRoom.ps1 -Action Start -ApproveFault`.
3. Follow it with `Invoke-ArcServerRoom.ps1 -Action Status -Wait`, until it says a
   card is waiting **and** that it is the allowed repair. If it says the card is not
   the allowed repair, don't approve it.

**At the beat**, open the thread. Read what failed (the 4100 events from
`{{lobEventSource}}`), what shows the server itself is fine (heartbeat and host
counters), the one change it proposes (a Run Command that runs the repair script
installed in advance) and the statement that it waits for a person. Open the card,
read its URL and body, and click **Approve**. About 35 seconds later the repair has
run (20 seconds for the script to start, 15 to run). The agent reads the run command
back and should report `was=CrashOnProcessing now=Healthy state=Running`, then check
the app's heartbeat. Say a person approved it, never that the audit proves who. Don't
offer the alert's clearing as proof of recovery: it clears by itself, before the
repair, once the one failure event leaves its window.

**If the thread stops after the click**, `Status` says an authorization card is
waiting, and the thread shows a card titled "Authorization required: please grant
access to the requested Azure resources". It is not the Approve card. In the one run
the agent read the new run command too early, got a 404 and the platform held that read
for a person. Authorizing it makes that one read run as you, not as the agent, so say
so; the repair itself already ran as the agent. The skill now reads the list of run
commands to avoid this, and the rehearsal showed one click and no authorization card.
What happens if nobody authorizes a card is unknown.

**Expect this aside:** the agent's closing summary may point out that the alert text says event 4200 while this fault is a 4100. That is true: the rule fires on 4100, 4101 and 4200, and the description names only 4200. Say so, and carry on.

**Say:** "A server fails, and the agent finds it in the telemetry we already collect.
It proposes one change, a script we installed in advance, and it waits. I decide. It
checks that the app came back. Had I said no, nothing would have changed."

**Short form for the executive cut (4 minutes).** Start the fault 15 minutes before,
show the finished thread's summary and the card, click **Approve**, show the output
line, and skip the evidence walk-through.

**After the beat**, ask your AI tool to preview and then run
`Invoke-ArcServerRoom.ps1 -Action Reset -DeleteThreads`. If the card never appears
within about 15 minutes of the fault, say so, run `-Action Status` and read the alert
and thread it shows, then reset: that is a finding, not a demo.
