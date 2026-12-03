// Scenario slot: Cross-layer (T13). Registered but not built: this placeholder creates nothing.
// It is deployed only when deployCrossLayer is true in infra/ticketing/main.bicep, which Deploy-TicketingWorkload.ps1 sets when
// scripts/lib/SreCrossLayer.psm1 returns settings from Get-SreCrossLayerTicketingSettings (docs/contributing.md, Adding a scenario).
// Replace this file's body with your resources, in the ticketing group, tagged with slotTags. Keep the two parameters.
targetScope = 'resourceGroup'

import { TicketingContext } from 'types.bicep'

@description('What the ticketing workload deployed and the names to build on. Same for every slot.')
param context TicketingContext

@description('Free-form settings from the slot module; empty until the scenario defines some.')
param settings object = {}

@description('Resources of this slot carry sreSlot so you can tell them from the Friday release resources, which carry sreScenario.')
var slotTags = union(context.tags, {
  sreSlot: 'cross-layer'
})

output slot string = 'cross-layer'
output tags object = slotTags
output settings object = settings
