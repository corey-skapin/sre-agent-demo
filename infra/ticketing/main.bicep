targetScope = 'subscription'

@description('Region of the SRE layer. Must equal the region used for the SRE group and its retained identity.')
param sreLocation string

@description('Region of the ticketing workload. Pick one where App Service quota is available on this subscription.')
param workloadLocation string

@description('Short lowercase prefix shared with the rest of the demo.')
@minLength(2)
@maxLength(20)
param namePrefix string

@description('Dedicated SRE group that holds the retained identity (the same group the SRE layer uses).')
param sreResourceGroupName string = 'rg-${namePrefix}-sre'

@description('Name of the SRE agent; its retained identity is named <agentName>-uami.')
param agentName string

@description('Group that holds only the ticketing workload. Deleting it removes the whole workload.')
param workloadResourceGroupName string = 'rg-${namePrefix}-ticketing'

@description('Eight lowercase hex characters that make the web app name unique; the scripts derive it from the subscription and group.')
@minLength(8)
@maxLength(8)
param siteSuffix string

@description('URL of the release package the app first runs from (the last good version).')
param packageUrl string

@allowed([
  'B1'
  'B2'
  'B3'
])
param appServiceSkuName string = 'B1'

@description('Adopted Website Contributor assignment name when the agent identity already has one on the web app.')
param siteWriterAssignmentName string = ''

@description('Tags to apply to the groups and resources.')
param tags object = {
  owner: 'demo'
  purpose: 'sre-agent'
  env: 'demo'
  layersOn: 'arc-demo'
}

resource sreRg 'Microsoft.Resources/resourceGroups@2024-11-01' = {
  name: sreResourceGroupName
  location: sreLocation
  tags: tags
}

// The same module and deployment name as infra/main.bicep, so the SRE layer later finds this identity and keeps it.
// Creating it first lets the grants below take effect before the paid parent exists.
module sreIdentity '../modules/sre-identity.bicep' = {
  name: 'sre-agent-identity'
  scope: sreRg
  params: {
    agentName: agentName
    location: sreLocation
    tags: tags
  }
}

resource workloadRg 'Microsoft.Resources/resourceGroups@2024-11-01' = {
  name: workloadResourceGroupName
  location: workloadLocation
  tags: union(tags, {
    sreScenario: 'T12'
  })
}

module workload 'workload.bicep' = {
  name: 'ticketing-workload'
  scope: workloadRg
  params: {
    location: workloadLocation
    namePrefix: namePrefix
    siteSuffix: siteSuffix
    packageUrl: packageUrl
    appServiceSkuName: appServiceSkuName
    agentPrincipalId: sreIdentity.outputs.principalId
    siteWriterAssignmentName: siteWriterAssignmentName
    tags: tags
  }
}

// Scenario slots. One block each, wired once here so a scenario adds its own file in modules/ and never edits this one.
// Every slot is off by default: Deploy-TicketingWorkload.ps1 turns on only the slots your skin selects whose module returns settings
// (Get-Sre<Name>TicketingSettings), so a default deployment is exactly the workload above. Slot resources go in the workload group.
var slotContext = {
  location: workloadLocation
  namePrefix: namePrefix
  siteSuffix: siteSuffix
  siteName: workload.outputs.siteName
  siteId: workload.outputs.siteId
  workspaceId: workload.outputs.workspaceId
  actionGroupId: workload.outputs.actionGroupId
  agentPrincipalId: sreIdentity.outputs.principalId
  tags: tags
}

@description('Deploys infra/ticketing/modules/red-team.bicep.')
param deployRedTeam bool = false

@description('Settings for the red-team slot, from its module.')
param redTeamSettings object = {}

module redTeam 'modules/red-team.bicep' = if (deployRedTeam) {
  name: 'ticketing-red-team'
  scope: workloadRg
  params: {
    context: slotContext
    settings: redTeamSettings
  }
}

@description('Deploys infra/ticketing/modules/cross-layer.bicep.')
param deployCrossLayer bool = false

@description('Settings for the cross-layer slot, from its module.')
param crossLayerSettings object = {}

module crossLayer 'modules/cross-layer.bicep' = if (deployCrossLayer) {
  name: 'ticketing-cross-layer'
  scope: workloadRg
  params: {
    context: slotContext
    settings: crossLayerSettings
  }
}

@description('Deploys infra/ticketing/modules/front-door.bicep.')
param deployFrontDoor bool = false

@description('Settings for the front-door slot, from its module.')
param frontDoorSettings object = {}

module frontDoor 'modules/front-door.bicep' = if (deployFrontDoor) {
  name: 'ticketing-front-door'
  scope: workloadRg
  params: {
    context: slotContext
    settings: frontDoorSettings
  }
}

@description('Deploys infra/ticketing/modules/friday-blind.bicep.')
param deployFridayBlind bool = false

@description('Settings for the friday-blind slot, from its module.')
param fridayBlindSettings object = {}

module fridayBlind 'modules/friday-blind.bicep' = if (deployFridayBlind) {
  name: 'ticketing-friday-blind'
  scope: workloadRg
  params: {
    context: slotContext
    settings: fridayBlindSettings
  }
}

@description('Deploys infra/ticketing/modules/friday-prove.bicep.')
param deployFridayProve bool = false

@description('Settings for the friday-prove slot, from its module.')
param fridayProveSettings object = {}

module fridayProve 'modules/friday-prove.bicep' = if (deployFridayProve) {
  name: 'ticketing-friday-prove'
  scope: workloadRg
  params: {
    context: slotContext
    settings: fridayProveSettings
  }
}

@description('Deploys infra/ticketing/modules/cert-expiry.bicep.')
param deployCertExpiry bool = false

@description('Settings for the cert-expiry slot, from its module.')
param certExpirySettings object = {}

module certExpiry 'modules/cert-expiry.bicep' = if (deployCertExpiry) {
  name: 'ticketing-cert-expiry'
  scope: workloadRg
  params: {
    context: slotContext
    settings: certExpirySettings
  }
}

output workloadResourceGroupName string = workloadRg.name
output siteName string = workload.outputs.siteName
output siteId string = workload.outputs.siteId
output siteUrl string = workload.outputs.siteUrl
output workspaceId string = workload.outputs.workspaceId
output managedIdentityPrincipalId string = sreIdentity.outputs.principalId
