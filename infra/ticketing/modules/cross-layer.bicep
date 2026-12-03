// Scenario slot: Cross-layer (T13), "everything is Succeeded and checkout still fails".
// A private order store for the ticketing web app, all in the ticketing group so Remove-TicketingWorkload.ps1 removes it with the app:
// a virtual network with an integration subnet and a private-endpoint subnet, regional VNet integration for the web app, a storage account
// with no public network path and a private endpoint, the private DNS zone for blob private endpoints and, when linkDnsZone is true, the link
// that lets the integrated network resolve the account to the private endpoint.
//
// The link is the planted fault. The scenario runner (scripts/Invoke-CrossLayer.ps1) removes it to start an incident and creates it to reset,
// because an incremental deployment never deletes a resource. linkDnsZone false builds the same environment already broken, which is also how the
// copy of this template in the app repository reads (docs/t13-app-repo-additions): the permanent fix is one added resource.
//
// Grants (tests/Test-TicketingTemplate.ps1 pins both): the web app's own identity gets Storage Blob Data Contributor on the one container, and
// the SRE agent identity gets Private DNS Zone Contributor on the one zone and on the one virtual network, so an approved card can create the link.
// No Contributor, Owner or Network Contributor, and nothing outside the ticketing group.
targetScope = 'resourceGroup'

import { TicketingContext } from 'types.bicep'

@description('Settings the cross-layer slot understands. Every field is optional.')
type CrossLayerSettings = {
  @description('Create the virtual network link to the private DNS zone. False builds the broken state.')
  linkDnsZone: bool?

  @description('Address space of the new virtual network. It must not overlap anything the web app reaches.')
  addressSpace: string?

  @description('Blob container the app writes orders to. The app does not create it.')
  containerName: string?
}

@description('What the ticketing workload deployed and the names to build on. Same for every slot.')
param context TicketingContext

@description('Free-form settings from the slot module (Get-SreCrossLayerTicketingSettings).')
param settings CrossLayerSettings = {}

@description('Resources of this slot carry sreSlot so you can tell them from the Friday release resources, which carry sreScenario.')
var slotTags = union(context.tags, {
  sreSlot: 'cross-layer'
})

var linkDnsZone = settings.?linkDnsZone ?? true
var addressSpace = settings.?addressSpace ?? '10.60.0.0/24'
var containerName = settings.?containerName ?? 'orders'

// Names derive from the skin the same way scripts/lib/SreCrossLayer.psm1 derives them; tests/Test-CrossLayer.ps1 pins the match.
var virtualNetworkName = 'vnet-${context.namePrefix}-ticketing'
var integrationSubnetName = 'snet-appsvc-integration'
var privateEndpointSubnetName = 'snet-private-endpoints'
var storageAccountName = 'st${take(toLower(replace(context.namePrefix, '-', '')), 12)}${context.siteSuffix}'
var orderIdentityName = 'id-${context.namePrefix}-ticketing-orders'
var privateEndpointName = 'pe-${context.namePrefix}-ticketing-orders-blob'
var privateDnsZoneName = 'privatelink.blob.${environment().suffixes.storage}'
var linkName = 'link-${virtualNetworkName}'

var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
var privateDnsZoneContributorRoleId = 'b12aa53e-6015-4669-85d0-8515ebb3ae7f'

// A /26 for the integration subnet (Learn: /28 is the smallest, /26 the recommended size) and a /27 for private endpoints.
resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: virtualNetworkName
  location: context.location
  tags: slotTags
  properties: {
    addressSpace: {
      addressPrefixes: [addressSpace]
    }
    subnets: [
      {
        name: integrationSubnetName
        properties: {
          addressPrefix: cidrSubnet(addressSpace, 26, 0)
          delegations: [
            {
              name: 'appservice'
              properties: {
                serviceName: 'Microsoft.Web/serverFarms'
              }
            }
          ]
        }
      }
      {
        name: privateEndpointSubnetName
        properties: {
          addressPrefix: cidrSubnet(addressSpace, 27, 2)
        }
      }
    ]
  }
}

resource integrationSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
  parent: virtualNetwork
  name: integrationSubnetName
}

resource privateEndpointSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
  parent: virtualNetwork
  name: privateEndpointSubnetName
}

// The web app already exists (workload.bicep). Only its regional VNet integration is added here: outbound private traffic and name lookups then go
// through this network. Route all stays off on purpose: the private endpoint address is private (RFC 1918), so it goes through the network anyway.
resource site 'Microsoft.Web/sites@2024-04-01' existing = {
  name: context.siteName
}

resource siteIntegration 'Microsoft.Web/sites/networkConfig@2024-04-01' = {
  parent: site
  name: 'virtualNetwork'
  properties: {
    subnetResourceId: integrationSubnet.id
    swiftSupported: true
  }
}

// The app signs in to storage as this identity (no shared key, no SAS). The runner attaches it to the web app and sets ORDER_STORE_CLIENT_ID.
resource orderIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: orderIdentityName
  location: context.location
  tags: slotTags
}

// No public network path at all, and no key-based access: the only way in is the private endpoint, with an Entra token.
// siteSuffix is always eight characters (the deploy script derives it), so the name is at least 10 long.
resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  #disable-next-line BCP334
  name: storageAccountName
  location: context.location
  tags: slotTags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
    }
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storageAccount
  name: 'default'
}

resource ordersContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: containerName
  properties: {
    publicAccess: 'None'
  }
}

// Scoped to the one container the app writes to, narrower than the account.
resource appStorageRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(ordersContainer.id, orderIdentity.id, storageBlobDataContributorRoleId)
  scope: ordersContainer
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: orderIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: privateEndpointName
  location: context.location
  tags: slotTags
  properties: {
    subnet: {
      id: privateEndpointSubnet.id
    }
    privateLinkServiceConnections: [
      {
        name: 'blob'
        properties: {
          privateLinkServiceId: storageAccount.id
          groupIds: ['blob']
        }
      }
    ]
  }
}

resource privateDnsZone 'Microsoft.Network/privateDnsZones@2020-06-01' = {
  name: privateDnsZoneName
  location: 'global'
  tags: slotTags
}

// Fills the zone with the account's A record. Creating the record needs no link; resolving it from the app's network does.
resource privateEndpointDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'blob'
        properties: {
          privateDnsZoneId: privateDnsZone.id
        }
      }
    ]
  }
}

// The planted fault is this one resource missing. With it, the integrated network resolves <account>.blob.core.windows.net to the private endpoint.
// Without it, the same name resolves to the account's public address, which the account refuses.
resource dnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2020-06-01' = if (linkDnsZone) {
  parent: privateDnsZone
  name: linkName
  location: 'global'
  tags: slotTags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: virtualNetwork.id
    }
  }
}

// The one new grant for the SRE agent (owner decision). Private DNS Zone Contributor holds privateDnsZones/* and virtualNetworks/join/action, so it
// can create the link. It is assigned twice, each time on one resource and nowhere wider: the zone (the link is its child) and the virtual network
// (joining it is an action on the network). It does not let the agent change the network itself.
resource agentZoneRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(privateDnsZone.id, context.agentPrincipalId, privateDnsZoneContributorRoleId)
  scope: privateDnsZone
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', privateDnsZoneContributorRoleId)
    principalId: context.agentPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource agentNetworkRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(virtualNetwork.id, context.agentPrincipalId, privateDnsZoneContributorRoleId)
  scope: virtualNetwork
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', privateDnsZoneContributorRoleId)
    principalId: context.agentPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output slot string = 'cross-layer'
output tags object = slotTags
output linkDnsZone bool = linkDnsZone
output virtualNetworkId string = virtualNetwork.id
output storageAccountId string = storageAccount.id
output storageAccountName string = storageAccount.name
output blobEndpoint string = storageAccount.properties.primaryEndpoints.blob
output orderIdentityId string = orderIdentity.id
output orderIdentityClientId string = orderIdentity.properties.clientId
output privateDnsZoneId string = privateDnsZone.id
