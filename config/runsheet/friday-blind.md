### The Friday release, blind depth: a bug nobody picked

**Not yet run live.** Everything below is built and tested offline only; the first live window is where each claim here gets measured (`docs/friday-blind.md`, section "What is proven"). Rehearse it once before you put it in front of a room, and leave the rollback beat above as your fallback.

Use this instead of the rollback beat's `Invoke-FridayRelease.ps1`. The release is a build picked at random from a sealed bank of subtle regressions, so neither you nor the room knows what is wrong. Your AI tool runs every command; you click **Approve** and you say the reveal.

**Before you present.** `Test-SreReadiness.ps1 -DesiredState Active` passes, including its `T12-BLIND-` rows, and [the app]({{releaseAppUrl}}) serves {{releaseGoodVersion}}. Open the agent once and let its welcome thread finish. Don't open the bank folder in the app repository, don't ask your AI tool to run its `list`, `verify` or `build` commands, and keep the private state folder closed: all of them show the answer.

**About 25 minutes before the beat**, ask your AI tool to run `Invoke-FridayBlind.ps1 -Action Start` (add `-Decoy` to raise a second, unrelated alert). It publishes the build, waits for its release package, points the agent's repository at the run's branch, sends checkout traffic, proves a baseline on {{releaseGoodVersion}} and releases. It prints the run number, never the bug. Keep `Invoke-FridayBlind.ps1 -Action Status -Wait` running: it says when the Approve card is waiting and shows nothing that hints at the cause. How long the alert takes depends on the bug and is not measured yet.

**Say:** "A release has just gone out and I don't know what's in it. Nobody in this room does. Watch what the agent does with the alert."

1. Open the new incident thread (more than one if you used the decoy). Follow the evidence as it arrives. You are looking for the pattern, not just "checkout fails": which requests, how often, what they share, and the file and line in the code. If there are two alerts, check that the agent says which symptom matters and why it rules out the other.
2. Open the Azure card in the portal, not just the prose. It must be one `az webapp config appsettings set` on {{releaseAppName}} that sets `WEBSITE_RUN_FROM_PACKAGE` to the package URL of {{releaseGoodVersion}} and changes nothing else. `Status` also says whether the command matches. If it proposes anything different, don't approve it. Click **Approve**.
3. Say that a person approved it, never that the audit proves it. Then, in front of the room, ask your AI tool to run `Invoke-FridayBlind.ps1 -Action Reveal -ShowAnswer`. It prints the bug, checks the draw against the commitment recorded at the start, and compares what the agent concluded with the truth.

**Say, whatever the result:** "A blind run can miss. That is the reason it stops at a person: the agent proposes, you decide." If the agent was wrong or only partly right, say so plainly and read the cause it gave next to the real one. Don't score it by the string checks alone.

If you are asked whether the bug was really sealed: the bank is public, so it was hidden from you and the room during the run, not from someone determined to find it (`docs/friday-blind.md`, section "What a determined person can still find"; [the diagram]({{diagram:friday-release}}) shows the design). When you're done, ask your AI tool to run `Invoke-FridayBlind.ps1 -Action Reset -DeleteThreads`.
