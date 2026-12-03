// Scenario slot: Front door (FRONTDOOR). Registered but not built: this placeholder creates nothing.
// It is deployed only when deployFrontDoor is true in infra/ticketing/main.bicep, which Deploy-TicketingWorkload.ps1 sets when
// scripts/lib/SreFrontDoor.psm1 returns settings from Get-SreFrontDoorTicketingSettings (docs/contributing.md, Adding a scenario).
// Replace this file's body with your resources, in the ticketing group, tagged with slotTags. Keep the two parameters.
targetScope = 'resourceGroup'

import { TicketingContext } from 'types.bicep'

@description('What the ticketing workload deployed and the names to build on. Same for every slot.')
param context TicketingContext

@description('Free-form settings from the slot module; empty until the scenario defines some.')
param settings object = {}

@description('Resources of this slot carry sreSlot so you can tell them from the Friday release resources, which carry sreScenario.')
var slotTags = union(context.tags, {
  sreSlot: 'front-door'
})

output slot string = 'front-door'
output tags object = slotTags
output settings object = settings
