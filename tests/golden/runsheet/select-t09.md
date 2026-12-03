# SRE demo: investigate, review, verify

Follow this guide from top to bottom. Setup fills the names and links into
`.local/presenter-runsheet.md`; open that local copy for the presentation.
Context recorded: **2026-10-27T00:00:00Z**. These saved links do not certify current health.

## This afternoon: verified existing investigations

Before presenting, open [sre-demo](https://sre.azure.com) read-only and
check which investigations already exist: Container App, each with its
actual title, ID and creation time. Use only those as the dated threads in steps 1 and 4, and say each one's real date when you open it. If a scenario has none, say so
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
You watch, and you approve only the current Review card in step 5. A
navigation-only rehearsal runs none of them.

### Sequence

1. Start only after Arc chapter 7 has shown the alert rules. Run
   `Invoke-SreDemoRoute.ps1 -Action Prepare` for each configured route (the Container App, which is T09). It disables the original rule and enables a
   fresh copy, so a new alert starts a new investigation instead of merging into an
   old thread.
2. Fire **T09** about 10 minutes before the Review beat in step 5.
3. When you are done and the investigations have finished, run
   `-Action Restore` for every prepared route: the copies are deleted and the
   originals are enabled again. Azure Monitor can replay an old alert or email on
   restore; see [the reset procedure](../docs/sre-response-plan-automation.md#reset-between-demo-runs).

### Observed timings

Minutes after the fault is fired, as observed in rehearsal: typical, not a promise.

| Scenario | Alert | Thread | Report or card |
| --- | --- | --- | --- |
| T09 | about 5 to 7 | about 6 to 8 | Review card about 7 to 10 |

- Prepare takes 1 to 2 minutes.
- Alerts auto-resolve about 21 to 31 minutes after firing. Read the Monitor
  condition separately from the thread and workflow status.
- No approval-card expiry is documented; waits of about 7 minutes worked.
- One run per scenario per three hours. The plan cooldown stays enabled.

### Approval provenance

Say "a person approved it", never "the audit proves it". In both rehearsals the
agent's result showed no approver record (`approveScope` none) even though
**Approve** was clicked. On the rebuilt agent the audit table also had no
`ApprovalDecision` event, but the Azure CLI execution record of the approved command
carried a `User` that matched the portal user, so the clicker is attributable there.
The person who clicked is the evidence; do not present telemetry or the agent's
result as proof of who approved.

## 1. Pick up from Arc

**Say:** "Everything you've seen so far told us what's true. Now something goes wrong. The same alert rules you saw start an investigation by themselves: the agent gathers the evidence, proposes an action and stops at a person for anything that changes Azure. We'll watch that happen once: a container app."

Complete [the Arc section](../Arc%20guide%20%5Bone%5D%20%231/presenter.md) first, then continue here.

The first live fault is **T09**. With dated threads, describe the earlier incident rather than a new live fault.
Prepare the live-fault copies only **after Arc chapter 7 has shown
the alert rules**; the best moment is its audience question. Prepare disables the
original rules while their copies exist, so do not run it before showing those rules.
**Live faults** above has the order and the observed timings.

This section takes about 15 minutes. Navigation stays read-only; triggering a fault in step 5 is the part that uses the agent or changes anything.

## 2. Show the healthy Container App

Open [ca-demo](https://portal.azure.com/#resource/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo-infra/providers/Microsoft.App/containerApps/ca-demo), then open
[the application](https://app.example.test). Show the page loading. In the resource,
check the serving revision and replicas in **Revisions and replicas**.
If the page is unhealthy, don't claim the demo is live-ready; fix the app first.

**Say:** "This Azure Container App is the repair demonstration. The application
can simulate a crash, and the proposed repair resets that one flag."

The Container App runs in Azure.

## 3. Show the configured response

Open [sre-demo](https://sre.azure.com). Open the existing response plans using the
navigation visible in this portal. Current Learn describes
[Incidents > Triggers & response plans](https://learn.microsoft.com/azure/sre-agent/incident-response-plans);
if the deployed layout differs, use its visible response-plan list.

Inspect these existing entries without editing:

| Plan | Signal | Check |
| --- | --- | --- |
| container-review | Container App restart alert | On, Azure Monitor, Sev2, Review, three-hour cooldown |

These plans use **sre-demo** as the handling agent. To show its instructions,
which hold the narrow app reset and the boundary that Arc recovery is yours to run,
not the agent's, open
[sre-demo](https://sre.azure.com), then **Builder** > **Agent Canvas**, and click the
**sre-demo** subagent node. The **Instructions** box in the right panel holds
the text; scroll to its **Governance** section and its **Separate Container App
recovery policy** section. Look only; do not edit or save. That is the path observed
in the portal. [Learn](https://learn.microsoft.com/azure/sre-agent/create-subagent#edit-a-subagent)
names the menu both ways (**Builder** and **Build + setup** > **Workflows**) and
describes selecting the node, then **Edit**, so use the Agent Canvas you can see.

**Say:** "The response plan selects the alert and handling agent. Review asks a
person to approve Azure infrastructure operations. Resource permissions still
limit what the agent can access."

[Review applies to Azure infrastructure actions](https://learn.microsoft.com/azure/sre-agent/run-modes).
Only an SRE Agent Administrator can approve those actions. Do not approve a
card during this walkthrough or accept a request for additional permissions.

## 4. Walk through an existing investigation

For a navigation-only rehearsal, prefer the existing Container App investigations
whose IDs and creation times you have freshly verified. Open the original
completed investigation report, not only the later generated Session Insights:
those summaries can repeat overconfident claims that the report qualified.
Check each title and
timestamp before describing it. Walk through
the alert, evidence, proposed reset and recorded execution result in that order.

**Say:** "A proposed command shows intent. The completed tool result and the
application health checks show what actually happened."

If there is no investigation, explain the same flow using the configured plan
and healthy app. Do not send a new chat message or create an incident just to
fill this view. Label any previous-run evidence with its actual date.

## 5. Optional: one live incident

Skip this step unless you want to run one live Container App incident. Your AI
tool can run the [existing T09 procedure](../docs/t09-native-containerapp-closed-loop.md) for you.
You approve only the current run's exact reset card; the
[click path to that card](../docs/t09-native-containerapp-closed-loop.md#7-approve-the-governed-fix) is in the
incident runbook.
If you reset the app yourself instead, don't approve the old card afterwards (deny
it or leave it alone). The card appears about 7 to 10
minutes after the fault, so fire it about 10 minutes before this beat. Say that a
person approved it, never that the audit proves it (see **Approval provenance**
under **Live faults**).

After execution, verify the false fault flag, serving revision and HTTP 200.
Check the alert's Monitor condition separately from its workflow status.
Describe a manual reset as a manual reset, not agent repair, if you needed one.

There is no running order in this saved guide. The staged 40 minutes, the executive cut and the security cut are built from the acts (`ASK`, `MEMORY`, `PROACTIVE`, `ARC`) and the Friday release, so they need those scenarios.

## 6. Close

Return to [the application](https://app.example.test).

Leave the demo running if you will present again. To park it, see
[hibernation and reactivation](../docs/sre-response-plan-automation.md#hibernation-and-later-reactivation):
park SRE before Arc.

Deliver this closing after the SRE half, whether using live incidents or dated threads:

**Say:** "Back to Monday morning. How many servers, are they safe, do we have room, where is the money going, and who is looking when it breaks? You've seen each answered from one view, with the gaps showing as gaps. Arc gave every server, Windows, Linux and SQL, an identity in Azure. Azure Monitor gave us evidence that says when it doesn't know. The workbooks turned that evidence into decisions we can defend. And the SRE agent turned an alert into an investigation while a person decided what, if anything, changed."
