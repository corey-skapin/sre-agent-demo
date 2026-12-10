// Scenario slot: Certificate expiry with operator steps (CERTEXP). A certificate in Key Vault is a few days from expiring and nobody has noticed.
// Everything is in the ticketing group, so Remove-TicketingWorkload.ps1 removes it with the app (the vault is purged first: scripts/lib/SreCertExpiry.psm1).
// Deployed only when deployCertExpiry is true in infra/ticketing/main.bicep, which Deploy-TicketingWorkload.ps1 sets when scripts/lib/SreCertExpiry.psm1
// returns settings from Get-SreCertExpiryTicketingSettings (docs/contributing.md, Adding a scenario).
//
// What it creates: a Key Vault (RBAC authorisation, soft delete on, purge protection off so teardown can purge it), the diagnostic setting that sends the
// vault's AuditEvent log to the ticketing workspace, the log alert rule and a spare copy (off; the synthetic fallback turns it on), and the identity the
// web app uses to resolve its Key Vault reference. The certificate is not here: the runner imports it (a Key Vault self-signed policy cannot go below one
// month). The Key Vault reference app setting is not here either: writing the app's settings from Bicep would replace the release package setting, so
// Invoke-CertExpiry.ps1 -Action Prepare attaches the identity and sets the one setting, the way the cross-layer runner does.
//
// Grants (tests/Test-TicketingTemplate.ps1 pins both, owner decision): the SRE agent identity gets Key Vault Reader on the one vault (metadata of keys,
// secrets and certificates, never their values) and the web app's own identity gets Key Vault Secrets User on the same vault so its reference resolves.
// No Contributor, Officer or Administrator role, and nothing outside this vault.
targetScope = 'resourceGroup'

import { TicketingContext } from 'types.bicep'

@description('Settings the cert-expiry slot understands. Every field is optional; the defaults are the shipped form (checked daily).')
type CertExpirySettings = {
  @description('Name of the test certificate the dependent setting points at. The runner imports it.')
  certificateName: string?

  @description('How often the alert rule runs, in minutes. The demo form passes 5; the shipped form is 1440 (daily).')
  evaluationMinutes: int?

  @description('How far back the rule reads the audit log, in minutes. The demo form passes 15 so the alert resolves soon after Rotate.')
  lookbackMinutes: int?

  @description('Alert on certificates with this many days left or fewer.')
  daysThreshold: int?

  @description('The audit operation names the rule reads. One list, in one place: the query is built from it. Overridden only when a live check shows other names.')
  operationNames: string[]?
}

@description('What the ticketing workload deployed and the names to build on. Same for every slot.')
param context TicketingContext

@description('Free-form settings from the slot module (Get-SreCertExpiryTicketingSettings).')
param settings CertExpirySettings = {}

@description('Resources of this slot carry sreSlot so you can tell them from the Friday release resources, which carry sreScenario.')
var slotTags = union(context.tags, {
  sreSlot: 'cert-expiry'
})

var certificateName = settings.?certificateName ?? 'demo-cert-expiry'
var evaluationMinutes = settings.?evaluationMinutes ?? 1440
var lookbackMinutes = settings.?lookbackMinutes ?? 1440
var daysThreshold = settings.?daysThreshold ?? 7
// UNVERIFIED until the live window: that Key Vault writes both of these names to AuditEvent, and how many minutes after an import they appear.
var operationNames = settings.?operationNames ?? [
  'CertificateNearExpiryEventGridNotification'
  'CertificateNewVersionCreatedEventGridNotification'
]

// Names derive from the skin the same way scripts/lib/SreCertExpiry.psm1 derives them; tests/Test-CertExpiry.ps1 pins the match.
// The vault name is 2 + up to 12 + 8 characters (a vault name is at most 24), with no hyphen so it cannot hold two in a row. The suffix is the one
// the ticketing web app uses: a hash of the subscription and group, unique per subscription and computable offline.
var vaultName = 'kv${take(toLower(replace(context.namePrefix, '-', '')), 12)}${context.siteSuffix}'
var alertName = 'alert-${context.namePrefix}-ticketing-certificate-expiry'
var spareAlertName = '${alertName}-b'
var dependentIdentityName = 'id-${context.namePrefix}-ticketing-certdep'
var diagnosticName = 'audit-to-ticketing-workspace'

var keyVaultReaderRoleId = '21090545-7ca7-4776-b22c-e363652d74d2'
var keyVaultSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

// ISO 8601 for the rule's frequency and window.
func toIsoDuration(minutes int) string => minutes % 1440 == 0 ? 'P${minutes / 1440}D' : minutes % 60 == 0 ? 'PT${minutes / 60}H' : 'PT${minutes}M'

// Learn's own example reads the expiry from eventGridEventProperties_data_EXP_d and the certificate name from eventGridEventProperties_subject_s.
// AzureDiagnostics grows a column the first time a row carries it, and none of those rows exist when the rule is created, so both are read through
// column_ifexists (and the rule skips query validation): the query then runs, and returns nothing, before the first such row arrives.
// Bicep does not interpolate inside a multi-line string, so the query is one string with line breaks.
var operationList = join(map(operationNames, name => '"${name}"'), ', ')
var expiryQuery = 'AzureDiagnostics\n| where TimeGenerated > ago(${lookbackMinutes}m)\n| where ResourceProvider == "MICROSOFT.KEYVAULT"\n| where OperationName in (${operationList})\n| extend CertExpire = unixtime_seconds_todatetime(column_ifexists("eventGridEventProperties_data_EXP_d", real(null)))\n| extend DaysLeft = datetime_diff(\'Day\', CertExpire, now())\n| where DaysLeft <= ${daysThreshold}\n| summarize LastSeen = max(TimeGenerated), DaysLeft = min(DaysLeft), Rows = count() by VaultResourceId = tolower(ResourceId), CertificateName = tostring(column_ifexists("eventGridEventProperties_subject_s", ""))'

// Soft delete is on and purge protection is left out: the property does not accept false, and it must not be true, because Remove-TicketingWorkload.ps1
// has to purge the vault or its name stays reserved. The certificate is imported by the runner, not created here.
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: vaultName
  location: context.location
  tags: slotTags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Allow'
      bypass: 'AzureServices'
    }
  }
}

resource vaultDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: diagnosticName
  scope: vault
  properties: {
    workspaceId: context.workspaceId
    logs: [
      {
        category: 'AuditEvent'
        enabled: true
      }
    ]
  }
}

resource expiryAlert 'Microsoft.Insights/scheduledQueryRules@2023-03-15-preview' = {
  name: alertName
  location: context.location
  tags: slotTags
  properties: {
    displayName: alertName
    description: 'A certificate in Key Vault has ${daysThreshold} days or fewer left (certificate expiry). The alert carries the vault and the certificate name.'
    severity: 2
    enabled: true
    skipQueryValidation: true
    evaluationFrequency: toIsoDuration(evaluationMinutes)
    windowSize: toIsoDuration(lookbackMinutes)
    scopes: [context.workspaceId]
    criteria: {
      allOf: [
        {
          query: expiryQuery
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          dimensions: [
            {
              name: 'VaultResourceId'
              operator: 'Include'
              values: ['*']
            }
            {
              name: 'CertificateName'
              operator: 'Include'
              values: ['*']
            }
          ]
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

// A spare copy, off. Its name contains the first rule's name, so the same response plan matches it. Synthetic mode (a tenant that forces the vault's public
// access off, or a run that asks for it) swaps its query for a constructed row labelled synthetic demo input and turns it on; Reset puts it back.
// SYNTHETIC: the row is not read from the audit log or from any certificate. Invoke-CertExpiry.ps1 does the swap, and nothing here changes it.
resource expiryAlertSpare 'Microsoft.Insights/scheduledQueryRules@2023-03-15-preview' = {
  name: spareAlertName
  location: context.location
  tags: slotTags
  properties: {
    displayName: spareAlertName
    description: 'Spare copy of the certificate expiry alert; off unless the synthetic fallback needs it.'
    severity: 2
    enabled: false
    skipQueryValidation: true
    evaluationFrequency: toIsoDuration(evaluationMinutes)
    windowSize: toIsoDuration(lookbackMinutes)
    scopes: [context.workspaceId]
    criteria: {
      allOf: [
        {
          query: expiryQuery
          timeAggregation: 'Count'
          operator: 'GreaterThan'
          threshold: 0
          dimensions: [
            {
              name: 'VaultResourceId'
              operator: 'Include'
              values: ['*']
            }
            {
              name: 'CertificateName'
              operator: 'Include'
              values: ['*']
            }
          ]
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

// The web app resolves its Key Vault reference as this identity (the runner attaches it and sets keyVaultReferenceIdentity), not as the agent.
resource dependentIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: dependentIdentityName
  location: context.location
  tags: slotTags
}

// The two new grants (owner decision), each on the one vault and nowhere wider.
// Key Vault Reader: metadata of certificates, keys and secrets. Its data actions are vaults/*/read and secrets/readMetadata; it holds no getSecret action,
// so it cannot read a secret value or a certificate's private key.
resource agentVaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, context.agentPrincipalId, keyVaultReaderRoleId)
  scope: vault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultReaderRoleId)
    principalId: context.agentPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// Key Vault Secrets User: reads secret contents, which is what resolving a Key Vault reference needs. It is the web app's own plumbing, not the agent's.
resource appVaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, dependentIdentity.id, keyVaultSecretsUserRoleId)
  scope: vault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsUserRoleId)
    principalId: dependentIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

output slot string = 'cert-expiry'
output tags object = slotTags
output vaultName string = vault.name
output vaultId string = vault.id
output vaultUri string = vault.properties.vaultUri
output certificateName string = certificateName
output alertName string = expiryAlert.name
output spareAlertName string = expiryAlertSpare.name
output dependentIdentityId string = dependentIdentity.id
output operationNames array = operationNames
output expiryQuery string = expiryQuery
