## {{n:step-investigate}}. Investigate {{phrase:investigateTitle}}

{{slot:lobInvestigation}}{{slot:sql}}For the investigation you ran or an existing SRE execution, open
[{{applicationInsightsResourceIdName}}]({{applicationInsightsResourceIdUrl}}),
select **Logs**, and run:

```kusto
customEvents
| where timestamp > ago(24h)
| where name in ("AgentToolExecution", "AgentAzCliExecution", "ApprovalDecision")
| project timestamp, Event = name,
    Phase = tostring(customDimensions.EventType),
    Tool = tostring(customDimensions.ToolName),
    Thread = tostring(customDimensions.ThreadId)
| top 30 by timestamp desc
```

Match the actual incident/thread and command before attributing an action.
ToolStart alone does not establish completion; missing approval telemetry leaves
an audit limit. See [the audit reference](https://learn.microsoft.com/azure/sre-agent/audit-agent-actions).
Keep raw context and payloads off the projected screen.
