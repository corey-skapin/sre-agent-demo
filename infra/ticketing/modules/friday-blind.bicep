// Scenario slot: Friday release, blind depth (sre.fridayDepth blind).
// A blind run releases a build whose fault nobody has read, and some faults fail no request. The Friday release alert counts failed checkouts, so a
// fault that only slows requests would raise nothing and the agent would never be woken. This module adds one more rule to the ticketing group:
// slow checkouts. It is created off. A blind run turns it on and Reset turns it off, so the Friday release's own rule pair is never changed and
// its "exactly one rule on" check still holds when no run is in progress.
// It is deployed only when deployFridayBlind is true in infra/ticketing/main.bicep, which Deploy-TicketingWorkload.ps1 sets when
// scripts/lib/SreFridayBlind.psm1 returns settings from Get-SreFridayBlindTicketingSettings (docs/contributing.md, Adding a scenario).
targetScope = 'resourceGroup'

import { TicketingContext } from 'types.bicep'

@description('What the ticketing workload deployed and the names to build on. Same for every slot.')
param context TicketingContext

@description('From Get-SreFridayBlindTicketingSettings: slowRule.thresholdMs, slowRule.minCount, slowRule.windowMinutes and slowRule.frequencyMinutes. Empty creates nothing.')
param settings object = {}

@description('Resources of this slot carry sreSlot so you can tell them from the Friday release resources, which carry sreScenario.')
var slotTags = union(context.tags, {
  sreSlot: 'friday-blind'
})

var slowRule = settings.?slowRule ?? {}
var deploySlowRule = !empty(slowRule)
var thresholdMs = int(slowRule.?thresholdMs ?? 30)
var minCount = int(slowRule.?minCount ?? 3)
var windowMinutes = int(slowRule.?windowMinutes ?? 10)
var frequencyMinutes = int(slowRule.?frequencyMinutes ?? 5)

// The name contains the Friday release rule's name, so the same response plan (title contains ticketing-checkout-failures) matches it.
// The name and the description say nothing about slowness: the presenter sees them, and which rule fired would hint at the kind of fault.
var slowAlertName = 'alert-${context.namePrefix}-ticketing-checkout-failures-c'
// Bicep does not interpolate inside a multi-line string, so the query is one string with line breaks.
var slowCheckoutQuery = 'AppRequests\n| where TimeGenerated > ago(${windowMinutes}m)\n| where Name == "POST /checkout"\n| where DurationMs >= ${thresholdMs}\n| summarize SlowCount = count()'

resource slowCheckoutAlert 'Microsoft.Insights/scheduledQueryRules@2023-03-15-preview' = if (deploySlowRule) {
  name: slowAlertName
  location: context.location
  tags: slotTags
  properties: {
    displayName: slowAlertName
    description: 'Second checkout alert for blind runs. Off unless a run turns it on.'
    severity: 2
    enabled: false
    evaluationFrequency: 'PT${frequencyMinutes}M'
    windowSize: 'PT${windowMinutes}M'
    scopes: [context.workspaceId]
    criteria: {
      allOf: [
        {
          query: slowCheckoutQuery
          timeAggregation: 'Total'
          metricMeasureColumn: 'SlowCount'
          operator: 'GreaterThanOrEqual'
          threshold: minCount
          failingPeriods: {
            numberOfEvaluationPeriods: 1
            minFailingPeriodsToAlert: 1
          }
        }
      ]
    }
    actions: {
      actionGroups: [context.actionGroupId]
    }
    autoMitigate: true
  }
}

output slot string = 'friday-blind'
output tags object = slotTags
output settings object = settings
output slowAlertName string = deploySlowRule ? slowAlertName : ''
