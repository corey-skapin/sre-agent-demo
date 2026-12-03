## This afternoon: verified existing investigations

Before presenting, open [{{agentName}}]({{agentUrl}}) read-only and
check which investigations already exist: {{phrase:investigationNames}}, each with its
actual title, ID and creation time. Use only those as the dated threads in {{phrase:threadSteps}}, and say each one's real date when you open it. If a scenario has none, say so
and explain the same flow from the configured plan; do not send a chat message or
create an incident to fill the gap. Regenerating this guide overwrites the local copy,
so add the verified list last.

A rebuilt or newly woken agent has no investigations: deleting the parent discards
its threads, memory and history, so every list is empty until you run incidents.
That is expected, not a failure. Open the agent once well
before the audience arrives and before arming any fault, and let its welcome thread
finish: the first visit to a fresh agent is not read-only. It starts a welcome thread
that spends agent usage and runs beside any incident thread, which can then overwrite
memory notes.

## Live faults

Read this before Arc chapter 7. Your AI tool can run every command here for you.
You watch, and {{phrase:approveClause}}. A
navigation-only rehearsal runs none of them.

### Sequence

{{n:seq-prepare}}. Start only after Arc chapter 7 has shown the alert rules. Run
   `Invoke-SreDemoRoute.ps1 -Action Prepare` for each configured route ({{phrase:routes}}). It disables the original rule and enables a
   fresh copy, so a new alert starts a new investigation instead of merging into an
   old thread.
{{phrase:sequenceFire}}{{phrase:sequenceT09}}{{n:seq-restore}}. When you are done and the investigations have finished, run
   `-Action Restore` for every prepared route: the copies are deleted and the
   originals are enabled again. Azure Monitor can replay an old alert or email on
   restore; see [the reset procedure]({{lifecycleGuideUrl}}#reset-between-demo-runs).

### Observed timings

Minutes after the fault is fired, as observed in rehearsal: typical, not a promise.

| Scenario | Alert | Thread | Report or card |
| --- | --- | --- | --- |
{{inline:timingSql}}{{inline:timingLob}}{{inline:timingT09}}
- Prepare takes 1 to 2 minutes.{{phrase:totalTime}}
- Alerts auto-resolve about 21 to 31 minutes after firing. Read the Monitor
  condition separately from the thread and workflow status.
- No approval-card expiry is documented; waits of about 7 minutes worked.
- One run per scenario per three hours. The plan cooldown stays enabled.

{{inline:thirtyMinuteSlot}}### Approval provenance

Say "a person approved it", never "the audit proves it". In both rehearsals the
agent's result showed no approver record (`approveScope` none) even though
**Approve** was clicked. On the rebuilt agent the audit table also had no
`ApprovalDecision` event, but the Azure CLI execution record of the approved command
carried a `User` that matched the portal user, so the clicker is attributable there.
The person who clicked is the evidence; do not present telemetry or the agent's
result as proof of who approved.

## {{n:step-pickup}}. Pick up from Arc

**Say:** "Everything you've seen so far told us what's true. Now something goes wrong. The same alert rules you saw start an investigation by themselves: the agent gathers the evidence, proposes an action and stops at a person for anything that changes Azure. We'll watch that happen {{phrase:pickupList}}."

{{arcStep}}

The first live fault is {{phrase:faultOrder}}. With dated threads, describe the earlier incident rather than a new live fault.
Prepare the live-fault copies only **after Arc chapter 7 has shown
the alert rules**; the best moment is its audience question. Prepare disables the
original rules while their copies exist, so do not run it before showing those rules.
**Live faults** above has {{phrase:liveFaultsHas}}.

This section takes about 15 minutes. Navigation stays read-only; {{phrase:usesAgent}}.
