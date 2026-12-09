#Requires -Version 7.4
# Checks the compiled T12 workload template (az bicep build --file infra\ticketing\main.bicep --outfile <path>) against the scripts that deploy and inspect it.
# Optionally also checks the compiled quota probe. No Azure sign-in or deployment.
param([Parameter(Mandatory)][string]$TemplatePath, [string]$ProbeTemplatePath = '')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'scripts\lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreRelease.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Ticketing template assertion failed: $Message" }
    $script:count++
}
function Resolve-Format([string]$Expression, [hashtable]$Values) {
    if ($Expression -notmatch "^\[format\('(?<format>[^']*)'(?<arguments>.*)\)\]$") { throw "Not a format() expression: $Expression" }
    $format = $Matches.format
    $arguments = @([regex]::Matches($Matches.arguments, "parameters\('([^']+)'\)") | ForEach-Object { $Values[$_.Groups[1].Value] })
    return [string]::Format($format, $arguments)
}

$subscription = '00000000-0000-0000-0000-000000000001'
$skinPath = Join-Path ([IO.Path]::GetTempPath()) "ticketing-template-skin-$([guid]::NewGuid()).json"
try {
    $skinData = Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.json') -Raw | ConvertFrom-Json -AsHashtable
    $skinData.sre.requiredScenarios = @('T12')
    $skinData.release = @{ location = 'australiasoutheast'; appRepository = 'example-owner/ticketing-app'; goodVersion = 'v1.2.0'; badVersion = 'v1.3.0' }
    [IO.File]::WriteAllText($skinPath, ($skinData | ConvertTo-Json -Depth 20))
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
} finally { Remove-Item -LiteralPath $skinPath -Force -ErrorAction SilentlyContinue }
$settings = Get-SreReleaseSettings -Skin $skin -SubscriptionId $subscription
$template = Get-Content -LiteralPath $TemplatePath -Raw | ConvertFrom-Json -AsHashtable -Depth 100

# The deploy script's parameter file and the template agree.
$body = Get-SreReleaseDeploymentParameters -Skin $skin -Settings $settings -Version $settings.goodVersion -SiteWriterAssignmentName '' -Tags @{ owner = 'demo' }
$supplied = @($body.parameters.Keys)
$declared = @($template.parameters.Keys)
Check (@($supplied | Where-Object { $_ -notin $declared }).Count -eq 0) "Every parameter the deploy script supplies is declared by the template: $(@($supplied | Where-Object { $_ -notin $declared }) -join ', ')"
$required = @($declared | Where-Object { -not $template.parameters[$_].ContainsKey('defaultValue') })
Check (@($required | Where-Object { $_ -notin $supplied }).Count -eq 0) "Every parameter without a default is supplied: $(@($required | Where-Object { $_ -notin $supplied }) -join ', ')"

# Two groups, the shared identity module, one workload module.
$groups = @($template.resources | Where-Object type -EQ 'Microsoft.Resources/resourceGroups')
Check ($groups.Count -eq 2) 'The template declares only the SRE group and the workload group'
$identityModule = @($template.resources | Where-Object name -EQ 'sre-agent-identity')
Check ($identityModule.Count -eq 1 -and $identityModule[0].properties.mode -eq 'Incremental') 'The identity module has the same name as infra/main.bicep, so the SRE layer finds and keeps it'
$workloadModule = @($template.resources | Where-Object name -EQ 'ticketing-workload')[0]
$resources = @($workloadModule.properties.template.resources)
$variables = $workloadModule.properties.template.variables
$workloadGroup = @($groups | Where-Object { $_.name -like "*workloadResourceGroupName*" })[0]
Check ([string]$workloadGroup.tags -match "'sreScenario', 'T12'") 'The workload group is tagged sreScenario=T12 so Remove-TicketingWorkload.ps1 can prove ownership'

# Scenario slots: one conditional module each, off by default, so a default deployment is the workload and nothing else.
foreach ($slot in @(Get-SreSlot)) {
    $deployParameter = $template.parameters[$slot.DeployParameter]
    $slotModule = @($template.resources | Where-Object name -EQ "ticketing-$($slot.Id)")
    Check ($deployParameter -and $deployParameter.type -eq 'bool' -and $deployParameter.defaultValue -eq $false -and $template.parameters.ContainsKey($slot.SettingsParameter)) "The $($slot.Id) slot is a bool parameter that defaults to false, with a settings parameter"
    Check ($slotModule.Count -eq 1 -and $slotModule[0].condition -eq "[parameters('$($slot.DeployParameter)')]") "The $($slot.Id) module is deployed only when its parameter is true"
}

# Names match what the scripts derive from the skin.
$values = @{ namePrefix = $skin.azure.namePrefix; siteSuffix = $settings.siteSuffix }
Check ((Resolve-Format $variables.planName $values) -ceq $settings.planName) 'Plan name matches Get-SreReleaseSettings'
Check ((Resolve-Format $variables.workspaceName $values) -ceq $settings.workspaceName) 'Workspace name matches'
Check ((Resolve-Format $variables.appInsightsName $values) -ceq $settings.appInsightsName) 'Application Insights name matches'
Check ((Resolve-Format $variables.actionGroupName $values) -ceq $settings.actionGroupName) 'Action group name matches'
Check ((Resolve-Format $variables.alertName $values) -ceq $settings.alertName) 'Alert rule name matches'
Check ((Resolve-Format $variables.siteName $values) -ceq $settings.appName) 'Web app name matches, so the site ID and the grant scope are computable offline'
Check ($settings.alertName.Contains($settings.alertTitle) -and $settings.spareAlertName.Contains($settings.alertTitle)) 'Both rule names contain the response-plan keyword'

# The web app runs from a package and is locked down.
$site = @($resources | Where-Object type -EQ 'Microsoft.Web/sites')[0]
$appSettings = @{}
foreach ($setting in @($site.properties.siteConfig.appSettings)) { $appSettings[$setting.name] = $setting.value }
Check ($appSettings['WEBSITE_RUN_FROM_PACKAGE'] -eq "[parameters('packageUrl')]") 'The app is created already running from the package URL (an app cannot switch from a local zip to a URL later)'
Check ($appSettings['SCM_DO_BUILD_DURING_DEPLOYMENT'] -eq 'false' -and $appSettings['ENABLE_ORYX_BUILD'] -eq 'false') 'No build runs on the small plan'
Check ($appSettings.ContainsKey('APPLICATIONINSIGHTS_CONNECTION_STRING') -and $appSettings['NODE_OPTIONS'] -eq '--enable-source-maps') 'Telemetry is wired and stack frames are source-mapped'
Check ($site.properties.httpsOnly -eq $true -and $site.properties.siteConfig.healthCheckPath -eq '/healthz' -and $site.properties.siteConfig.ftpsState -eq 'Disabled') 'HTTPS only, health check and FTP off'
Check ([string]$site.tags -match "'sreScenario', 'T12'") 'The web app is tagged sreScenario=T12'
$policies = @($resources | Where-Object type -EQ 'Microsoft.Web/sites/basicPublishingCredentialsPolicies')
Check ($policies.Count -eq 2 -and @($policies | Where-Object { $_.properties.allow }).Count -eq 0) 'FTP and SCM basic authentication are disabled'
$plan = @($resources | Where-Object type -EQ 'Microsoft.Web/serverfarms')[0]
Check ($plan.sku.tier -eq 'Basic' -and $plan.properties.reserved -eq $true -and $plan.kind -eq 'linux') 'A Linux Basic plan'

# Two alert rules, one on.
$rules = @($resources | Where-Object type -EQ 'Microsoft.Insights/scheduledQueryRules')
Check ($rules.Count -eq 2) 'Two alert rules'
Check ($rules[0].properties.enabled -eq $true -and $rules[1].properties.enabled -eq $false) 'The first rule is on and the spare is off'
Check ($rules[1].name -eq "[format('{0}-b', variables('alertName'))]") 'The spare is named after the first rule plus -b'
foreach ($rule in $rules) {
    Check ($rule.properties.severity -eq 2 -and $rule.properties.evaluationFrequency -eq 'PT1M' -and $rule.properties.windowSize -eq 'PT5M' -and $rule.properties.autoMitigate -eq $true) 'Sev2, every minute over five minutes, auto-resolve'
    Check ($rule.properties.scopes[0] -like "*workspaces*" -and $rule.properties.criteria.allOf[0].operator -eq 'GreaterThan' -and $rule.properties.criteria.allOf[0].threshold -eq 0) 'Scoped to the workspace, fires on any failure'
}
Check ($variables.checkoutFailureQuery -match 'AppRequests' -and $variables.checkoutFailureQuery -match 'POST /checkout' -and $variables.checkoutFailureQuery -match 'Success == false') 'The query watches failed checkouts in AppRequests'

# The one grant.
$assignments = @($resources | Where-Object type -EQ 'Microsoft.Authorization/roleAssignments')
Check ($assignments.Count -eq 1) 'The workload gives the agent identity exactly one role assignment'
Check ($variables.websiteContributorRoleId -eq 'de139f84-1756-47ae-9be6-808fbbe84772' -and $assignments[0].properties.roleDefinitionId -match 'websiteContributorRoleId') 'It is Website Contributor'
Check ($assignments[0].scope -match "Microsoft\.Web/sites" -and $assignments[0].properties.principalType -eq 'ServicePrincipal') 'It is scoped to the web app, not the group'
$known = @(Get-SreReleaseKnownGrants -Settings $settings)
Check ($known.Count -eq 1 -and $known[0].scope -ceq $settings.appId -and $known[0].roleId -ceq $variables.websiteContributorRoleId) 'The known-grants list matches the template exactly'
$text = $template | ConvertTo-Json -Depth 100
$guids = @([regex]::Matches($text, '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b') | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
# Every role the template can create is listed here on purpose, so a new grant fails this test until its author names it, its scope and its reason.
#   de139f84-1756-47ae-9be6-808fbbe84772  Website Contributor           T12, the agent identity, on the web app
#   ba92f5b4-2d11-453d-a403-e96b0029c9fe  Storage Blob Data Contributor T13 cross-layer, the web app's own identity, on the one orders container
#   b12aa53e-6015-4669-85d0-8515ebb3ae7f  Private DNS Zone Contributor  T13 cross-layer, the agent identity, on the one private DNS zone and the one virtual network (owner decision)
#   21090545-7ca7-4776-b22c-e363652d74d2  Key Vault Reader             CERTEXP cert-expiry, the agent identity, on the one vault (owner decision)
#   4633458b-17de-408a-b874-0445c86b69e6  Key Vault Secrets User        CERTEXP cert-expiry, the web app's own identity, on the same one vault (owner decision)
$knownRoles = @('de139f84-1756-47ae-9be6-808fbbe84772', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'b12aa53e-6015-4669-85d0-8515ebb3ae7f', '21090545-7ca7-4776-b22c-e363652d74d2', '4633458b-17de-408a-b874-0445c86b69e6')
Check (@($guids | Where-Object { $_ -notin $knownRoles }).Count -eq 0 -and @($knownRoles | Where-Object { $_ -notin $guids }).Count -eq 0) 'The only roles the template knows are Website Contributor, the two cross-layer roles and the two certificate expiry roles: no Reader, Contributor, Owner, Network Contributor or subscription Monitoring Contributor grant is created'

# Cross-layer (T13): the module is a nested template with its own resources, and its grants are pinned to exactly what the owner approved.
$crossModule = @($template.resources | Where-Object name -EQ 'ticketing-cross-layer')[0]
$cross = $crossModule.properties.template
$crossResources = @($cross.resources.Values)
$crossTypes = @($crossResources | ForEach-Object { $_.type } | Sort-Object)
$expectedTypes = @(
    'Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments',
    'Microsoft.ManagedIdentity/userAssignedIdentities', 'Microsoft.Network/privateDnsZones', 'Microsoft.Network/privateDnsZones/virtualNetworkLinks',
    'Microsoft.Network/privateEndpoints', 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups', 'Microsoft.Network/virtualNetworks',
    'Microsoft.Network/virtualNetworks/subnets', 'Microsoft.Network/virtualNetworks/subnets', 'Microsoft.Storage/storageAccounts',
    'Microsoft.Storage/storageAccounts/blobServices', 'Microsoft.Storage/storageAccounts/blobServices/containers', 'Microsoft.Web/sites', 'Microsoft.Web/sites/networkConfig'
) | Sort-Object
Check (($crossTypes -join ',') -ceq ($expectedTypes -join ',')) "With the cross-layer slot on, it adds exactly the network, storage, private endpoint, zone, link and three role assignments, and the web app's integration: $($crossTypes -join ', ')"
$taggable = @($crossResources | Where-Object { $_.type -in @('Microsoft.Network/virtualNetworks', 'Microsoft.Storage/storageAccounts', 'Microsoft.Network/privateDnsZones', 'Microsoft.Network/privateDnsZones/virtualNetworkLinks', 'Microsoft.Network/privateEndpoints', 'Microsoft.ManagedIdentity/userAssignedIdentities') })
Check ($crossResources.Count -eq 16 -and [string]$cross.variables.slotTags -match 'sreSlot' -and $taggable.Count -eq 6 -and @($taggable | Where-Object { $_.tags -cne "[variables('slotTags')]" }).Count -eq 0) 'The slot resources carry the sreSlot tag'
Check (@($crossResources | Where-Object { $_.type -eq 'Microsoft.Web/sites' -and $_.ContainsKey('existing') -and $_.existing -eq $true }).Count -eq 1) 'The web app is only referenced, never redefined, so its settings are not touched'
$link = @($crossResources | Where-Object type -EQ 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')[0]
Check ($link.condition -ceq "[variables('linkDnsZone')]" -and $cross.variables.linkDnsZone -ceq "[coalesce(tryGet(parameters('settings'), 'linkDnsZone'), true())]") 'The DNS link exists only when linkDnsZone is true, and it defaults to true (healthy)'
Check ($cross.definitions.CrossLayerSettings.properties.linkDnsZone.type -eq 'bool' -and -not $cross.definitions.CrossLayerSettings.ContainsKey('required')) 'linkDnsZone is an optional bool setting'
$crossRoles = @($crossResources | Where-Object type -EQ 'Microsoft.Authorization/roleAssignments')
Check ($crossRoles.Count -eq 3 -and @($crossRoles | Where-Object { $_.properties.principalType -ne 'ServicePrincipal' }).Count -eq 0) 'The slot creates exactly three role assignments, all for service principals'
$agentRoles = @($crossRoles | Where-Object { $_.properties.principalId -ceq "[parameters('context').agentPrincipalId]" })
Check ($agentRoles.Count -eq 2 -and $cross.variables.privateDnsZoneContributorRoleId -ceq 'b12aa53e-6015-4669-85d0-8515ebb3ae7f' -and @($agentRoles | Where-Object { $_.properties.roleDefinitionId -notmatch 'privateDnsZoneContributorRoleId' }).Count -eq 0) 'The agent gets Private DNS Zone Contributor and nothing else'
$agentScopes = @($agentRoles | ForEach-Object { $_.scope } | Sort-Object)
$expectedScopes = @("[resourceId('Microsoft.Network/privateDnsZones', variables('privateDnsZoneName'))]", "[resourceId('Microsoft.Network/virtualNetworks', variables('virtualNetworkName'))]") | Sort-Object
Check (($agentScopes -join '|') -ceq ($expectedScopes -join '|')) 'The agent grant is scoped to the one private DNS zone and the one virtual network, not the group or the subscription'
$appRole = @($crossRoles | Where-Object { $_.properties.principalId -notlike '*agentPrincipalId*' })[0]
Check ($cross.variables.storageBlobDataContributorRoleId -ceq 'ba92f5b4-2d11-453d-a403-e96b0029c9fe' -and $appRole.properties.roleDefinitionId -match 'storageBlobDataContributorRoleId' -and $appRole.scope -match 'blobServices/containers') "The web app's own identity gets Storage Blob Data Contributor on the one container"
$account = @($crossResources | Where-Object type -EQ 'Microsoft.Storage/storageAccounts')[0]
Check ($account.properties.publicNetworkAccess -eq 'Disabled' -and $account.properties.allowBlobPublicAccess -eq $false -and $account.properties.allowSharedKeyAccess -eq $false) 'The account has no public network path, no public blobs and no shared key'
$subnets = @($crossResources | Where-Object type -EQ 'Microsoft.Network/virtualNetworks/subnets')
$networkResource = @($crossResources | Where-Object type -EQ 'Microsoft.Network/virtualNetworks')[0]
$integration = @($networkResource.properties.subnets | Where-Object { $_.name -ceq "[variables('integrationSubnetName')]" })[0]
Check ($subnets.Count -eq 2 -and $cross.variables.integrationSubnetName -ceq 'snet-appsvc-integration' -and $cross.variables.privateEndpointSubnetName -ceq 'snet-private-endpoints' -and $integration.properties.delegations[0].properties.serviceName -eq 'Microsoft.Web/serverFarms' -and $integration.properties.addressPrefix -match ', 26, 0\)') 'The integration subnet is delegated to Microsoft.Web/serverFarms and is a /26'
Check ($cross.variables.privateDnsZoneName -ceq "[format('privatelink.blob.{0}', environment().suffixes.storage)]" -and $cross.variables.storageAccountName -ceq "[format('st{0}{1}', take(toLower(replace(parameters('context').namePrefix, '-', '')), 12), parameters('context').siteSuffix)]") 'The zone and storage names are the ones scripts/lib/SreCrossLayer.psm1 derives'
Check ($cross.variables.virtualNetworkName -ceq "[format('vnet-{0}-ticketing', parameters('context').namePrefix)]" -and $cross.variables.linkName -ceq "[format('link-{0}', variables('virtualNetworkName'))]" -and $cross.variables.orderIdentityName -ceq "[format('id-{0}-ticketing-orders', parameters('context').namePrefix)]" -and $cross.variables.privateEndpointName -ceq "[format('pe-{0}-ticketing-orders-blob', parameters('context').namePrefix)]") 'The network, link, identity and endpoint names are the ones the runner derives'

# Certificate expiry (CERTEXP): the module is a nested template of exactly seven resources, and its two grants are pinned to what the owner approved.
$certModule = @($template.resources | Where-Object name -EQ 'ticketing-cert-expiry')[0]
$cert = $certModule.properties.template
$certResources = @($cert.resources.Values)
$certTypes = @($certResources | ForEach-Object { $_.type } | Sort-Object)
$expectedCertTypes = @('Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments', 'Microsoft.Insights/diagnosticSettings', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.KeyVault/vaults', 'Microsoft.ManagedIdentity/userAssignedIdentities') | Sort-Object
Check (($certTypes -join ',') -ceq ($expectedCertTypes -join ',')) "With the cert-expiry slot on, it adds exactly the vault, its diagnostic setting, two alert rules, the identity and two role assignments: $($certTypes -join ', ')"
Check ($certResources.Count -eq 7 -and @($certResources | Where-Object { $_.type -in 'Microsoft.Web/sites', 'Microsoft.Web/sites/config' }).Count -eq 0) "The module does not touch the web app or its settings (the runner wires the Key Vault reference)"
$certRoles = @($certResources | Where-Object type -EQ 'Microsoft.Authorization/roleAssignments')
Check ($certRoles.Count -eq 2 -and @($certRoles | Where-Object { $_.properties.principalType -ne 'ServicePrincipal' -or $_.scope -notmatch "Microsoft\.KeyVault/vaults" }).Count -eq 0) 'Exactly two role assignments, for service principals, each scoped to the one vault and nowhere wider'
$certAgentRole = @($certRoles | Where-Object { $_.properties.principalId -ceq "[parameters('context').agentPrincipalId]" })
$certAppRole = @($certRoles | Where-Object { $_.properties.principalId -cne "[parameters('context').agentPrincipalId]" })
Check ($certAgentRole.Count -eq 1 -and $cert.variables.keyVaultReaderRoleId -ceq '21090545-7ca7-4776-b22c-e363652d74d2' -and $certAgentRole[0].properties.roleDefinitionId -match 'keyVaultReaderRoleId') 'The agent gets Key Vault Reader on the vault'
Check ($certAppRole.Count -eq 1 -and $cert.variables.keyVaultSecretsUserRoleId -ceq '4633458b-17de-408a-b874-0445c86b69e6' -and $certAppRole[0].properties.roleDefinitionId -match 'keyVaultSecretsUserRoleId' -and $certAppRole[0].properties.principalId -match 'dependentIdentity') "The web app's own identity gets Key Vault Secrets User on the vault"
$certVault = @($certResources | Where-Object type -EQ 'Microsoft.KeyVault/vaults')[0]
Check ($certVault.properties.enableRbacAuthorization -eq $true -and $certVault.properties.enableSoftDelete -eq $true -and -not $certVault.properties.ContainsKey('enablePurgeProtection') -and $certVault.properties.sku.name -eq 'standard' -and $certVault.tags -ceq "[variables('slotTags')]" -and [string]$cert.variables.slotTags -match 'sreSlot') 'The vault is Standard with RBAC and soft delete, purge protection is not set (teardown purges it) and it carries the slot tag'
$certRules = @($certResources | Where-Object type -EQ 'Microsoft.Insights/scheduledQueryRules')
Check ($certRules.Count -eq 2 -and $certRules[0].properties.enabled -eq $true -and $certRules[1].properties.enabled -eq $false -and $cert.variables.operationNames -match 'CertificateNearExpiryEventGridNotification' -and $cert.variables.operationNames -match 'CertificateNewVersionCreatedEventGridNotification' -and $cert.variables.alertName -match 'certificate-expiry') 'Two alert rules, the first on and its spare off, reading both audit operation names, named for the plan keyword certificate-expiry'

if ($ProbeTemplatePath) {
    $probe = Get-Content -LiteralPath $ProbeTemplatePath -Raw | ConvertFrom-Json -AsHashtable -Depth 100
    Check (@($probe.resources).Count -eq 1 -and $probe.resources[0].type -eq 'Microsoft.Web/serverfarms') 'The quota probe is one App Service plan and nothing else'
    Check ($probe.parameters.ContainsKey('location') -and $probe.parameters.ContainsKey('skuName') -and $probe.resources[0].kind -eq 'linux') 'The probe takes a location and a SKU'
}
Write-Host "$count compiled ticketing-template assertions passed; no Azure sign-in or deployment."
