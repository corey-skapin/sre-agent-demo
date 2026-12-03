## {{n:step-response}}. Show the configured response

Open [{{agentName}}]({{agentUrl}}). Open the existing response plans using the
navigation visible in this portal. Current Learn describes
[Incidents > Triggers & response plans](https://learn.microsoft.com/azure/sre-agent/incident-response-plans);
if the deployed layout differs, use its visible response-plan list.

Inspect these existing entries without editing:

| Plan | Signal | Check |
| --- | --- | --- |
{{inline:planRowT09}}{{inline:planRowT11}}{{inline:sqlPlanRow}}{{inline:releasePlanRow}}
These plans use **{{agentName}}** as the handling agent. To show its instructions,
which hold the narrow app reset and the boundary that Arc recovery is yours to run,
not the agent's, open
[{{agentName}}]({{agentUrl}}), then **Builder** > **Agent Canvas**, and click the
**{{agentName}}** subagent node. The **Instructions** box in the right panel holds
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

## {{n:step-existing}}. Walk through an existing investigation

For a navigation-only rehearsal, prefer the existing {{phrase:preferNames}} investigations
whose IDs and creation times you have freshly verified. Open the original
completed investigation report, not only the later generated Session Insights:
those summaries can repeat overconfident claims that the report qualified.
{{phrase:thenContainer}}Check each title and
timestamp before describing it. Walk through
the alert, evidence, proposed reset and recorded execution result in that order.

**Say:** "A proposed command shows intent. The completed tool result and the
application health checks show what actually happened."

If there is no investigation, explain the same flow using {{phrase:planAndApp}}. Do not send a new chat message or create an incident just to
fill this view. Label any previous-run evidence with its actual date.
