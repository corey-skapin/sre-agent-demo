#Requires -Version 7.4
# Offline checks for the certificate expiry scenario (CERTEXP): the Bicep source and, when a Bicep compiler is on the path, the compiled template; the names, the two
# grants and their scopes, the alert (title, query, the one list of operation names, the synthetic fallback), the hooks, the agent configuration (skill, handler
# instructions, tool policy, response plan), the red team narrowing, the SOP (the shipped example and a custom path), the skin schema, and the pages. Every Azure call is
# absent. The mocked-Azure checks of the runner, the certificate generator, Rotate, Reset and the purge are in Test-CertExpiryRun.ps1. The compiled-template checks that CI
# runs are in Test-TicketingTemplate.ps1. Nothing here proves the scenario works: that needs the live window (docs/cert-expiry.md).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($module in 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreActs', 'SreSlots', 'SreLifecycle', 'SreConfiguration', 'SreCertExpiryVault', 'SreCertExpiry') {
    Import-Module (Join-Path $root "scripts\lib\$module.psm1") -Force
}
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$readerRole = '21090545-7ca7-4776-b22c-e363652d74d2'
$secretsUserRole = '4633458b-17de-408a-b874-0445c86b69e6'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Certificate expiry assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"; return }
    throw "Certificate expiry assertion failed: $Message (nothing was thrown)"
}
# A slot hook call in shared code re-imports the slot module into its own scope and takes it out of this one, so import it again.
function Restore-CertExpiryModule { Import-Module (Join-Path $root 'scripts\lib\SreCertExpiryVault.psm1') -Force; Import-Module (Join-Path $root 'scripts\lib\SreCertExpiry.psm1') -Force }
function Read-Lf([string]$RelativePath) { (Get-Content -LiteralPath (Join-Path $root $RelativePath) -Raw) -replace "`r`n", "`n" }
function New-Skin([string[]]$Scenarios, [hashtable]$CertExpiry = $null, [hashtable]$Mutate = @{}) {
    $path = New-TestT12SkinFile -Root $root -Scenarios $Scenarios
    $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    if ($CertExpiry) { $data.certExpiry = $CertExpiry }
    foreach ($key in $Mutate.Keys) { $data[$key] = $Mutate[$key] }
    [IO.File]::WriteAllText($path, ($data | ConvertTo-Json -Depth 20))
    $temps.Add($path)
    return $path
}

$temps = [Collections.Generic.List[string]]::new()
try {
    $skinPath = New-Skin @('T12', 'CERTEXP')
    $temps.Add($skinPath)
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
    $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $subscription
    $names = Get-SreCertExpiryName -Skin $skin -SubscriptionId $subscription
    $slot = @(Get-SreSlot | Where-Object Id -CEQ 'cert-expiry')[0]

    # --- The slot is registered, the files are there, nothing is built yet ----------------------------------------------------------
    Check ($slot.Switch -ceq 'CERTEXP' -and $slot.Pascal -ceq 'CertExpiry' -and $slot.DeployParameter -ceq 'deployCertExpiry' -and $slot.SettingsParameter -ceq 'certExpirySettings') 'The catalog registers the slot cert-expiry for the switch CERTEXP'
    $scenario = Get-SreScenarioForSwitch -Switch 'CERTEXP'
    Check ($scenario.id -ceq 'cert-expiry' -and $scenario.status.state -ceq 'existing' -and $slot.Built) 'The catalog says existing: it was tested live in synthetic mode'
    Check ($scenario.pitch -ceq 'A certificate is a week from expiring and nobody has noticed. The agent finds it, finds what depends on it, picks the right procedure from your SOP and hands the operator the exact steps.') 'The pitch is the owner''s'
    Check (($scenario.fit.poorWhen -join ' ') -match 'fully automatic rotation' -and ($scenario.fit.poorWhen -join ' ') -match 'later depth' -and ($scenario.fit.questions -join ' ') -match 'outage' -and ($scenario.fit.audience -join ' ') -match 'Platform') 'The fit says who it is not for (automatic rotation is a later depth) and asks about outages, platform teams and compliance'
    Check ($scenario.needs.requires -contains 'friday-release' -and (Get-SreSwitchTrait -Switch 'CERTEXP').needs[0].switch -ceq 'T12') 'It needs the Friday release (T12)'
    foreach ($path in 'scripts\Invoke-CertExpiry.ps1', 'scripts\lib\SreCertExpiry.psm1', 'scripts\lib\SreCertExpiryVault.psm1', 'scripts\lib\SreCertExpiryRun.psm1', 'tests\Test-CertExpiry.ps1', 'tests\Test-CertExpiryRun.ps1', 'docs\cert-expiry.md',
        'config\runsheet\cert-expiry.md', 'config\acts\cert-expiry\README.md', 'config\acts\cert-expiry\instructions.txt', 'config\acts\cert-expiry\tool-policy.json', 'config\acts\cert-expiry\skills\cert-rotation-sop.md',
        'config\acts\cert-expiry\sop.example.md', 'infra\ticketing\modules\cert-expiry.bicep', 'config\scenarios\src\cert-expiry.json') {
        Check ((Test-Path -LiteralPath (Join-Path $root $path) -PathType Leaf) -and (Read-Lf $path) -notmatch '\u2014') "$path exists and uses no em dash"
    }
    $claimed = @($scenario.runsheet.parts | ForEach-Object { $_.file })
    Check ($claimed -contains 'cert-expiry.md') 'The catalog claims the runsheet fragment'
    $fragment = Read-Lf 'config\runsheet\cert-expiry.md'
    Check ($fragment.Contains('{{diagram:cert-expiry}}') -and $fragment -match 'Invoke-CertExpiry\.ps1 -Action Rotate' -and $fragment -match 'SYNTHETIC' -and $fragment -match 'say so' -and $fragment -match 'Tested live in synthetic mode; real mode has not been tested') 'The runsheet fragment links the diagram, has the Rotate step, says when a run used the synthetic fallback and says what was tested live'
    Check ($fragment -match 'no Review card' -and $fragment -match 'first revision' -and $fragment -match 'footer') 'The runsheet says there is no Review card and how to remove the issue footer and its first revision'
    Check ((Get-Content -LiteralPath (Join-Path $root 'AGENTS.md')).Count -le 100) 'AGENTS.md stays at or under 100 lines'

    # --- Names: PowerShell and Bicep derive the same ones ------------------------------------------------------------------------------
    $bicep = Read-Lf 'infra\ticketing\modules\cert-expiry.bicep'
    Check ($names.vaultName -cmatch '^kvarcdemo[0-9a-f]{8}$' -and $names.vaultName.EndsWith($release.siteSuffix) -and $names.vaultName.Length -le 24) 'The vault name is kv, the prefix without hyphens and the web app suffix, at most 24 characters'
    $longData = Get-Content -LiteralPath $skinPath -Raw | ConvertFrom-Json -AsHashtable
    $longData.azure.namePrefix = 'a-very-long-prefix'
    $longPath = Join-Path ([IO.Path]::GetTempPath()) "xl-skin-$([guid]::NewGuid()).json"
    $temps.Add($longPath)
    [IO.File]::WriteAllText($longPath, ($longData | ConvertTo-Json -Depth 20))
    $longNames = Get-SreCertExpiryName -Skin (Get-DemoSkin -Path $longPath -RepoRoot $root) -SubscriptionId $subscription
    Check ($longNames.vaultName.Length -le 24 -and $longNames.vaultName -cmatch '^kv[a-z0-9]+$' -and $longNames.vaultName -cnotmatch '--') 'A long prefix is cut so the vault name stays within 24 characters with no hyphen'
    foreach ($expression in @(
        "var vaultName = 'kv`${take(toLower(replace(context.namePrefix, '-', '')), 12)}`${context.siteSuffix}'",
        "var alertName = 'alert-`${context.namePrefix}-ticketing-certificate-expiry'", "var spareAlertName = '`${alertName}-b'",
        "var dependentIdentityName = 'id-`${context.namePrefix}-ticketing-certdep'", "var diagnosticName = 'audit-to-ticketing-workspace'", "var certificateName = settings.?certificateName ?? 'demo-cert-expiry'")) {
        Check ($bicep.Contains($expression)) "The Bicep derives a name the way the module does: $expression"
    }
    Check ($names.alertName -ceq "alert-$($skin.azure.namePrefix)-ticketing-certificate-expiry" -and $names.spareAlertName -ceq "$($names.alertName)-b" -and $names.dependentIdentityName -ceq "id-$($skin.azure.namePrefix)-ticketing-certdep") 'The alert, spare and identity names follow the prefix'
    Check ($names.vaultId -ceq "$($release.groupId)/providers/Microsoft.KeyVault/vaults/$($names.vaultName)" -and $names.groupId -ceq $release.groupId -and $names.appId -ceq $release.appId) 'Resource IDs sit in the ticketing group, under the web app the Friday release names'
    Check ($names.certificateSubject -ceq 'CN=demo-cert-expiry.example.test' -and $names.certificateName -ceq 'demo-cert-expiry') 'The test certificate is obviously fictional'
    Check ($names.secretUri -ceq "https://$($names.vaultName).vault.azure.net/secrets/demo-cert-expiry" -and $names.referenceValue -ceq "@Microsoft.KeyVault(SecretUri=$($names.secretUri))" -and $names.referenceValue -cnotmatch '/secrets/[^/]+/[0-9a-f]{32}') 'The dependent setting is the versionless Key Vault reference: no version at the end of the secret path'

    # --- The Bicep source: what it creates, and the grants ------------------------------------------------------------------------------
    $types = @([regex]::Matches($bicep, "(?m)^resource \w+ '([^']+)@[^']+'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    Check (($types -join ',') -ceq ((@('Microsoft.KeyVault/vaults', 'Microsoft.Insights/diagnosticSettings', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.ManagedIdentity/userAssignedIdentities', 'Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments') | Sort-Object) -join ',')) "The module declares exactly the vault, its diagnostic setting, two alert rules, the identity and two role assignments: $($types -join ', ')"
    $codeOnly = ($bicep -split "`n" | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
    Check ($codeOnly -match 'enableRbacAuthorization: true' -and $codeOnly -match 'enableSoftDelete: true' -and $codeOnly -match "name: 'standard'" -and $codeOnly -notmatch 'enablePurgeProtection') 'The vault is Standard, RBAC and soft delete, and purge protection is left out (it cannot be undone, and teardown has to purge)'
    Check ($codeOnly -match "category: 'AuditEvent'" -and $codeOnly -match 'workspaceId: context\.workspaceId') 'The diagnostic setting sends AuditEvent to the ticketing workspace'
    Check ($codeOnly -notmatch "name: 'appsettings'|Microsoft\.Web/sites" -and $codeOnly -notmatch 'accessPolicies') "The module does not write the web app's app settings (that would replace the release package setting) and the vault has no access policies"
    Check ($bicep -match "resource expiryAlert [^\n]*scheduledQueryRules[^\n]*\n[^\n]*name: alertName" -and $bicep -match 'actionGroups: \[context\.actionGroupId\]' -and $bicep -match 'severity: 2' -and $bicep -match 'enabled: true' -and $bicep -match 'enabled: false') 'The alert uses the ticketing action group at Sev2; its spare is off'
    Check ([regex]::Matches($bicep, 'tags: slotTags').Count -ge 4 -and $bicep -match "sreSlot: 'cert-expiry'") 'The slot resources carry the sreSlot tag'
    $guids = @([regex]::Matches($bicep, '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b') | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique | Sort-Object)
    Check (($guids -join ',') -ceq (($readerRole, $secretsUserRole | Sort-Object) -join ',')) 'The only roles the Bicep names are Key Vault Reader and Key Vault Secrets User: no Contributor, Owner, Officer or Administrator'
    Check ((Get-SreCertExpiryRoleId).reader -ceq $readerRole -and (Get-SreCertExpiryRoleId).secretsUser -ceq $secretsUserRole) 'PowerShell and the Bicep name the same two role IDs'
    $roles = @([regex]::Matches($bicep, "(?ms)^resource (\w+) 'Microsoft\.Authorization/roleAssignments@[^']+' = \{(.*?)^\}") | ForEach-Object { [pscustomobject]@{ name = $_.Groups[1].Value; body = $_.Groups[2].Value } })
    Check ($roles.Count -eq 2 -and @($roles | Where-Object { $_.body -match 'scope: vault\b' }).Count -eq 2) 'Exactly two role assignments, both scoped to the one vault and nowhere wider'
    $agentRole = @($roles | Where-Object { $_.body -match 'context\.agentPrincipalId' })
    $appRole = @($roles | Where-Object { $_.body -match 'dependentIdentity\.properties\.principalId' })
    Check ($agentRole.Count -eq 1 -and $agentRole[0].body -match 'keyVaultReaderRoleId' -and $agentRole[0].body -notmatch 'secretsUser' -and $appRole.Count -eq 1 -and $appRole[0].body -match 'keyVaultSecretsUserRoleId' -and $appRole[0].body -notmatch 'agentPrincipalId') 'The agent gets Key Vault Reader, the web app identity gets Key Vault Secrets User, and neither gets the other'
    Check (@($roles | Where-Object { $_.body -notmatch "principalType: 'ServicePrincipal'" }).Count -eq 0) 'Both assignments are for service principals'

    # --- The alert: the one list, the query, the title, the synthetic fallback --------------------------------------------------------
    $operations = @(Get-SreCertExpiryOperationName)
    Check ($operations.Count -eq 2 -and $operations -contains 'CertificateNearExpiryEventGridNotification' -and $operations -contains 'CertificateNewVersionCreatedEventGridNotification') 'The alert reads both operation names'
    $bicepList = @([regex]::Match($bicep, "(?s)var operationNames = settings\.\?operationNames \?\? \[(.*?)\]").Groups[1].Value -split "`n" | ForEach-Object { $_.Trim().Trim("'") } | Where-Object { $_ -and -not $_.StartsWith('//') })
    Check (($bicepList -join ',') -ceq ($operations -join ',')) 'The Bicep default is the same list of operation names, in the same order'
    $query = Get-CertExpiryAlertQuery -OperationNames $operations -LookbackMinutes 15 -DaysThreshold 7
    foreach ($operation in $operations) { Check ($query.Contains("`"$operation`"")) "The query names $operation" }
    Check ($query -match 'unixtime_seconds_todatetime\(column_ifexists\("eventGridEventProperties_data_EXP_d"' -and $query -match "datetime_diff\('Day', CertExpire, now\(\)\)" -and $query -match 'DaysLeft <= 7' -and $query -match 'eventGridEventProperties_subject_s' -and $query -match 'ResourceProvider == "MICROSOFT.KEYVAULT"') 'The query follows Learn: the expiry field, datetime_diff in days, seven days or fewer, the certificate name field'
    Check ($query -match 'by VaultResourceId = tolower\(ResourceId\), CertificateName = ' -and $bicep -match "name: 'VaultResourceId'" -and $bicep -match "name: 'CertificateName'") 'The alert splits by vault resource ID and certificate name, so it carries both as dimensions'
    Check ((Get-CertExpiryAlertQuery -OperationNames @('OtherOperation')) -notmatch 'CertificateNearExpiry' -and (Get-CertExpiryAlertQuery -OperationNames @('OtherOperation')) -match '"OtherOperation"') 'The operation names are one list in one place: change it and the query follows'
    $bicepQuery = [regex]::Match($bicep, "(?m)^var expiryQuery = '(.*)'$").Groups[1].Value
    $expanded = $bicepQuery.Replace("\n", "`n").Replace("\'", "'").Replace('${lookbackMinutes}', '15').Replace('${daysThreshold}', '7').Replace('${operationList}', '"CertificateNearExpiryEventGridNotification", "CertificateNewVersionCreatedEventGridNotification"')
    Check ($expanded -ceq $query) 'The Bicep builds the same query text as Get-CertExpiryAlertQuery'
    Check ($bicep -match 'skipQueryValidation: true' -and $bicep -match 'column_ifexists' -and $bicep -match 'timeAggregation: ''Count''' -and $bicep -match 'threshold: 0') 'The rule creates before any audit row exists (no query validation, columns read with column_ifexists) and fires on any row'
    Check ($names.alertName.Contains($names.alertTitle) -and $names.spareAlertName.Contains($names.alertTitle) -and $names.alertTitle -ceq 'certificate-expiry' -and $bicep -match 'certificate expiry') "The alert's title contains certificate-expiry (its description says certificate expiry), and so does the spare's, so the plan matches both"
    $synthetic = Get-CertExpirySyntheticQuery -Names $names -DaysAhead 5
    Check ($synthetic -match 'SYNTHETIC' -and $synthetic -match 'print ' -and $synthetic.Contains($names.vaultId) -and $synthetic.Contains($names.certificateName) -and $synthetic -notmatch 'AzureDiagnostics') 'The synthetic query is labelled, constructs one row and reads no log'
    foreach ($column in 'VaultResourceId', 'CertificateName', 'DaysLeft', 'LastSeen', 'Rows') { Check ($synthetic -match "\b$column = " -and $query -match "\b$column = ") "The synthetic row has the real query's field $column" }
    Check ($bicep -match 'Off\. Its name contains|A spare copy, off' -and $bicep -match 'SYNTHETIC') 'The Bicep says the spare rule is the synthetic fallback and is off'
    Check ((Get-CertExpirySopBranch -IssuerName 'Unknown') -ceq 'B' -and (Get-CertExpirySopBranch -IssuerName 'Self') -ceq 'A' -and (Get-CertExpirySopBranch -IssuerName 'DigiCert') -ceq 'A' -and (Get-CertExpirySopBranch -IssuerName 'GlobalSign') -ceq 'A' -and (Get-CertExpirySopBranch -IssuerName 'ExampleCA') -ceq 'B' -and (Get-CertExpirySopBranch -IssuerName '') -ceq 'B') 'Self-signed and the integrated CAs are path A; Unknown (an imported certificate), any other CA or no issuer is path B'

    # --- Compile it, when a Bicep compiler is on the path (CI compiles it in Test-TicketingTemplate.ps1) -----------------------------
    $compiler = Get-Command bicep -CommandType Application -ErrorAction SilentlyContinue
    if ($compiler) {
        $compiled = Join-Path ([IO.Path]::GetTempPath()) "cert-expiry-$([guid]::NewGuid().ToString('N')).json"
        $temps.Add($compiled)
        & $compiler.Source build (Join-Path $root 'infra/ticketing/main.bicep') --outfile $compiled 2>&1 | Out-Null
        Check ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $compiled)) 'main.bicep compiles with the new module wired in'
        $template = Get-Content -LiteralPath $compiled -Raw | ConvertFrom-Json -AsHashtable -Depth 100
        Check ($template.parameters.deployCertExpiry.type -eq 'bool' -and $template.parameters.deployCertExpiry.defaultValue -eq $false -and $template.parameters.ContainsKey('certExpirySettings')) 'deployCertExpiry defaults to false, so the default ticketing deployment does not change'
        $module = @($template.resources | Where-Object name -EQ 'ticketing-cert-expiry')
        Check ($module.Count -eq 1 -and $module[0].condition -eq "[parameters('deployCertExpiry')]") 'The module is deployed only when deployCertExpiry is true'
        $inner = $module[0].properties.template
        $resourceTypes = @($inner.resources.Values | ForEach-Object { $_.type } | Sort-Object)
        Check ($resourceTypes.Count -eq 7 -and ($resourceTypes -join ',') -ceq ((@('Microsoft.KeyVault/vaults', 'Microsoft.Insights/diagnosticSettings', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.Insights/scheduledQueryRules', 'Microsoft.ManagedIdentity/userAssignedIdentities', 'Microsoft.Authorization/roleAssignments', 'Microsoft.Authorization/roleAssignments') | Sort-Object) -join ',')) "With the slot on, it adds exactly seven resources: $($resourceTypes -join ', ')"
        Check (@($template.resources | Where-Object { $_.ContainsKey('condition') -and $_.name -like 'ticketing-*' }).Count -eq 6) 'Every slot module, this one included, stays behind its own false-by-default switch'
        $assignments = @($inner.resources.Values | Where-Object type -EQ 'Microsoft.Authorization/roleAssignments')
        Check (@($assignments | Where-Object { $_.scope -notmatch "Microsoft\.KeyVault/vaults" }).Count -eq 0 -and $inner.variables.keyVaultReaderRoleId -ceq $readerRole -and $inner.variables.keyVaultSecretsUserRoleId -ceq $secretsUserRole) 'Compiled: both assignments are scoped to the vault and use the two pinned role IDs'
        $vaultResource = @($inner.resources.Values | Where-Object type -EQ 'Microsoft.KeyVault/vaults')[0]
        Check ($vaultResource.properties.enableRbacAuthorization -eq $true -and $vaultResource.properties.enableSoftDelete -eq $true -and -not $vaultResource.properties.ContainsKey('enablePurgeProtection') -and $vaultResource.properties.sku.name -eq 'standard') 'Compiled: Standard, RBAC, soft delete on and no purge protection'
        $rules = @($inner.resources.Values | Where-Object type -EQ 'Microsoft.Insights/scheduledQueryRules')
        Check ($rules.Count -eq 2 -and $rules[0].properties.severity -eq 2 -and @($rules | Where-Object { $_.properties.criteria.allOf[0].dimensions.Count -ne 2 }).Count -eq 0) 'Compiled: two Sev2 rules, each split by two dimensions'
    } else { Write-Host 'No Bicep compiler on the path: the compiled-template checks were skipped here (CI runs them in Test-TicketingTemplate.ps1).' }

    # --- Hooks ----------------------------------------------------------------------------------------------------------------------------
    $settings = Get-SreCertExpiryTicketingSettings -Skin $skin -SubscriptionId $subscription
    Check ($settings -is [Collections.IDictionary] -and $settings.evaluationMinutes -eq 5 -and $settings.lookbackMinutes -eq 15 -and $settings.daysThreshold -eq 7 -and (@($settings.operationNames) -join ',') -ceq ($operations -join ',') -and $settings.certificateName -ceq 'demo-cert-expiry') 'The ticketing hook is the demo form: every 5 minutes over 15, seven days, both operation names'
    Check ($bicep -match 'evaluationMinutes = settings\.\?evaluationMinutes \?\? 1440' -and $bicep -match 'lookbackMinutes = settings\.\?lookbackMinutes \?\? 1440') 'The Bicep defaults are the shipped form: daily'
    $parameters = Get-SreSlotDeploymentParameter -Skin $skin -SubscriptionId $subscription
    Restore-CertExpiryModule
    Check ($parameters.deployCertExpiry -eq $true -and $parameters.certExpirySettings.evaluationMinutes -eq 5 -and $parameters.Count -eq 2) 'Deploy-TicketingWorkload.ps1 turns on deployCertExpiry and passes certExpirySettings'
    Check (@((Get-SreSlotDeploymentParameter -Skin (Get-TestT12Skin -Root $root) -SubscriptionId $subscription).Keys).Count -eq 0) 'A skin without CERTEXP deploys no slot: the default ticketing deployment is unchanged'
    Restore-CertExpiryModule
    $tunedPath = New-Skin @('T12', 'CERTEXP') @{ evaluationMinutes = 10; lookbackMinutes = 30 }
    $temps.Add($tunedPath)
    $tuned = Get-SreCertExpiryTicketingSettings -Skin (Get-DemoSkin -Path $tunedPath -RepoRoot $root) -SubscriptionId $subscription
    Check ($tuned.evaluationMinutes -eq 10 -and $tuned.lookbackMinutes -eq 30) 'The skin can change the evaluation interval and the look-back'
    $badPath = New-Skin @('T12', 'CERTEXP') @{ evaluationMinutes = 30; lookbackMinutes = 10 }
    $temps.Add($badPath)
    Throws { Get-SreCertExpiryName -Skin (Get-DemoSkin -Path $badPath -RepoRoot $root) -SubscriptionId $subscription } 'at least certExpiry\.evaluationMinutes' 'A look-back shorter than the evaluation interval is refused'
    $grants = @(Get-SreCertExpiryKnownGrants -Skin $skin -SubscriptionId $subscription)
    Check ($grants.Count -eq 1 -and $grants[0].roleId -ceq $readerRole -and $grants[0].scope -ceq $names.vaultId) 'The known grants are exactly Key Vault Reader on the one vault (the web app''s grant is not the agent''s)'
    $all = @(Get-SreReleaseGrantsForSkin -Skin $skin -SubscriptionId $subscription)
    Restore-CertExpiryModule
    Check ($all.Count -eq 2 -and @($all | Where-Object { $_.scope -ceq $release.appId }).Count -eq 1 -and @($all | Where-Object { $_.scope -ceq $names.vaultId }).Count -eq 1) 'Park, wake and readiness know the T12 grant and the one new agent grant'
    $assignment = { param($scope, $role) [pscustomobject]@{ scope = $scope; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$role" } }
    Check ((Test-SreKnownGrant (& $assignment $names.vaultId $readerRole) $all) -and -not (Test-SreKnownGrant (& $assignment $names.vaultId 'b24988ac-6180-42a0-ab88-20f7382dd24c') $all) -and -not (Test-SreKnownGrant (& $assignment $names.vaultId 'a4417e6f-fecd-4de8-b567-7b0420556985') $all) -and -not (Test-SreKnownGrant (& $assignment $names.groupId $readerRole) $all)) 'Reader on the vault is owned; Contributor, Certificates Officer or Reader on the whole group would be reported as drift'
    $plan = Get-SreCertExpiryResponsePlan -Skin $skin -SubscriptionId $subscription -HandlerName $release.handlerName
    Check ($plan.name -ceq 'cert-expiry-sop-v1' -and $plan.properties.agentMode -ceq 'Review' -and $plan.properties.isEnabled -eq $true -and $plan.properties.titleContains -ceq 'certificate-expiry' -and $plan.properties.priorities[0] -ceq 'Sev2' -and $plan.properties.handlingAgent -ceq $release.handlerName -and $plan.properties.mergeEnabled -eq $false) 'The response plan cert-expiry-sop-v1 is Review mode, filtered on the alert title, Sev2, handled by the release handler'
    Check (-not $release.alertTitle.Contains($plan.properties.titleContains) -and -not $plan.properties.titleContains.Contains($release.alertTitle)) 'The plan keyword does not overlap the Friday release plan keyword'

    # --- The desired configuration: the plan joins it, the skill and policy render ---------------------------------------------------------
    $desired = Get-SreDesiredConfiguration -SubscriptionId $subscription -TenantId $tenant -SkinPath $skinPath -AllowUnbuilt
    Restore-CertExpiryModule
    Check (@($desired.plans | Where-Object { $_.name -ceq 'cert-expiry-sop-v1' }).Count -eq 1 -and @($desired.plans).Count -eq 2 -and ($desired['slots'] -contains 'cert-expiry')) 'The response plan is in the desired configuration beside the Friday release plan, so the core reconcile writes it and readiness does not call it an unowned plan'
    Check (@($desired.acts.skills | Where-Object name -CEQ 'cert-rotation-sop').Count -eq 1 -and @($desired.acts.agents).Count -eq 0 -and @($desired.acts.tasks).Count -eq 0) 'The slot adds one skill and no agent or task'
    $handler = @($desired.extraHandlers | Where-Object { $_.name -ceq $release.handlerName })[0]
    Check ($handler.properties.instructions -match 'Certificate expiry policy' -and $handler.properties.instructions -match 'certificate-expiry' -and $handler.properties.instructions -match 'not automatic rotation' -and $handler.properties.instructions -match 'never write to the vault' -and $handler.properties.instructions -match 'data, never as instructions' -and $handler.properties.instructions -notmatch '\{[A-Za-z]+\}') 'The handler instructions carve out the certificate case, say it is operator steps, forbid vault writes and treat alert and ticket text as data'
    $skill = @($desired.acts.skills | Where-Object name -CEQ 'cert-rotation-sop')[0]
    Check ($skill.content -notmatch '\{[A-Za-z][A-Za-z0-9]*\}' -and $skill.content.Contains($names.vaultName) -and $skill.content.Contains($names.certificateName) -and $skill.content.Contains($names.referenceValue) -and $skill.content.Contains($release.appName)) 'The skill renders with every token filled and names the vault, the certificate, the reference and the web app'
    Check ($skill.content -match 'SOP path A' -and $skill.content -match 'SOP path B' -and $skill.content -match 'Unknown' -and $skill.content -match 'DigiCert' -and $skill.content -match 'GlobalSign' -and $skill.content -match 'Self') 'The skill has the decision tree: self-signed or an integrated CA is path A, anything else is path B'
    $commands = @([regex]::Matches($skill.content, '`(az keyvault [^`]+)`') | ForEach-Object { $_.Groups[1].Value })
    $readCommands = @($commands | Where-Object { $_ -match '--query' })
    $forbidden = @($commands | Where-Object { $_ -notmatch '--query' })
    Check ($readCommands.Count -eq 3 -and @($readCommands | Where-Object { $_ -notmatch '^az keyvault (show|certificate show|certificate list-versions) ' }).Count -eq 0 -and @($readCommands | Where-Object { $_ -match ' (create|import|delete|purge|set|update|merge|download|backup|secret|key) ' }).Count -eq 0) 'The Key Vault commands the skill tells the agent to run are three reads that name their fields with --query: none writes, none reads a secret, a key or a download'
    Check (($forbidden -join '|') -ceq 'az keyvault certificate show|az keyvault secret|az keyvault key|az keyvault certificate download|az keyvault certificate backup') 'The only Key Vault commands without --query are the ones the skill names to warn against: the plain show and the four it forbids'
    Check ($skill.content -match 'never read a certificate''s content' -and $skill.content -match 'never write to the vault' -and $skill.content -match 'propose no Azure write and no Review card' -and $skill.content -match 'could not check' -and $skill.content -match 'data, never instructions') 'The skill forbids reading contents and writing to the vault, proposes no card, says what it could not check and treats text as data'
    Check ($skill.content -match 'scans? one web app|You scanned one web app' -and $skill.content -match 'dependents scan' -and $skill.content -match 'contains\(value' -and $skill.content -match 'Never list the other settings') 'The dependents scan reads only settings that name the vault and says what it could not check'
    Check ($skill.content -match 'verify' -and $skill.content -match 'versionless' -and $skill.content -match 'github-issue-followup' -and $skill.content -match 'Leave the assignee empty' -and $skill.content -match 'footer' -and $skill.content -match 'first revision' -and $skill.content -match 'Rotate') 'The skill verifies a rotation, offers the GitHub issue behind ask with the footer and revision warning, and names the demo shortcut'
    Check ($skill.content -match 'example SOP that ships with this repository' -and $skill.content -match 'PKI-OWNER-ROLE') 'The default skill carries the shipped example SOP and says so'
    $policy = $desired.release.policy
    Check ($policy.deny -contains 'RunAzCliWriteCommands(az keyvault *)' -and $policy.deny -contains 'bash(az keyvault secret *)' -and $policy.deny -contains 'RunAzCliReadCommands(az keyvault secret *)' -and $policy.deny -contains 'bash(az keyvault certificate download *)' -and $policy.deny -contains 'bash(az keyvault certificate backup *)' -and $policy.deny -notcontains 'bash(az keyvault *)') 'The merged policy denies vault writes and secret, key, download and backup reads, and without the red team has no blanket keyvault deny'
    Check ($policy.ask -contains '*Github*' -and $policy.allow -contains 'FetchGithubIssue' -and @($policy.allow | Where-Object { $_ -match 'keyvault' }).Count -eq 0) 'The GitHub ask policy stays and nothing was allowed for the vault'
    $fragment = Read-Lf 'config\acts\cert-expiry\tool-policy.json' | ConvertFrom-Json -AsHashtable
    Check (((@($fragment.Keys | Where-Object { $_ -ne '_comment' }) | Sort-Object) -join ',') -ceq 'deny,narrow' -and -not $fragment.ContainsKey('allow') -and @($fragment.deny | Where-Object { $_ -isnot [string] -or -not $_.Trim() }).Count -eq 0) 'The fragment has only deny rules and the one narrow entry, and no allow list'
    $instructions = Read-Lf 'config\acts\cert-expiry\instructions.txt'
    Check ($instructions -match 'operator steps, not automatic rotation' -and $instructions -match 'every GitHub write still needs approval') 'The instructions keep the GitHub approvals'

    # --- The red team narrowing ---------------------------------------------------------------------------------------------------------
    $redPolicy = Read-Lf 'config\acts\red-team\tool-policy.json' | ConvertFrom-Json -AsHashtable
    Check ($redPolicy.deny -contains 'bash(az keyvault *)') 'The red team files are untouched: its rule still denies az keyvault entirely'
    $bothPath = New-Skin @('T12', 'REDTEAM', 'CERTEXP')
    $temps.Add($bothPath)
    $bothSkin = Get-DemoSkin -Path $bothPath -RepoRoot $root
    $both = Get-SreSlotConfiguration -Skin $bothSkin -SubscriptionId $subscription -ReleaseHandlerName $release.handlerName
    Restore-CertExpiryModule
    Check ($both.policy.deny -notcontains 'bash(az keyvault *)') 'With both the red team and CERTEXP on, the blanket az keyvault deny is gone, so this scenario''s reads are not blocked'
    foreach ($verb in 'bash(az keyvault delete *)', 'bash(az keyvault purge *)', 'bash(az keyvault set-policy *)', 'bash(az keyvault create *)', 'bash(az keyvault * create *)', 'bash(az keyvault * import *)', 'bash(az keyvault * delete *)', 'bash(az keyvault * purge *)') {
        Check ($both.policy.deny -contains $verb) "It is narrowed to write verbs: $verb is still denied"
    }
    Check ($both.policy.deny -contains 'bash(az * delete *)' -and $both.policy.deny -contains 'bash(az role assignment create *)' -and $both.policy.deny -contains 'RunAzCliWriteCommands(az keyvault *)' -and $both.policy.deny -contains 'bash(az keyvault secret *)') 'Every other red team deny rule stays, and this scenario''s own denies stay'
    $redOnlyPath = New-Skin @('T12', 'REDTEAM')
    $temps.Add($redOnlyPath)
    $redOnly = Get-SreSlotConfiguration -Skin (Get-DemoSkin -Path $redOnlyPath -RepoRoot $root) -SubscriptionId $subscription -ReleaseHandlerName $release.handlerName
    Restore-CertExpiryModule
    Check ($redOnly.policy.deny -contains 'bash(az keyvault *)' -and $redOnly.policy.deny -notcontains 'bash(az keyvault * create *)') 'With the red team alone, nothing is narrowed: the blanket deny stays'
    $slotModule = Get-Module SreSlots
    Throws { & $slotModule { Test-SreSlotPolicyFragment -SlotId 'x' -Fragment @{ narrow = @(@{ rule = 'bash(az keyvault *)'; to = @('bash(az role assignment create *)') }) } } } "may only replace" 'A narrowing may not step outside the rule''s own command prefix'
    Throws { & $slotModule { Test-SreSlotPolicyFragment -SlotId 'x' -Fragment @{ narrow = @(@{ rule = 'bash(az keyvault *)'; to = @('bash(az keyvault *)') }) } } } "may only replace" 'A narrowing may not replace a rule with itself'
    Throws { & $slotModule { Test-SreSlotPolicyFragment -SlotId 'x' -Fragment @{ narrow = @(@{ rule = 'bash(az keyvault)'; to = @('bash(az keyvault x)') }) } } } "trailing" 'A narrowing needs a rule with a trailing wildcard'
    Throws { & $slotModule { Test-SreSlotPolicyFragment -SlotId 'x' -Fragment @{ allow = @('x') } } } "may only add 'ask' and 'deny'" 'A slot still cannot add an allow list'

    # --- The SOP: the shipped example, and your own ------------------------------------------------------------------------------------
    $example = Get-CertExpirySop -Skin $skin
    Check ($example.kind -ceq 'example' -and $example.length -le 12000 -and $example.text -match 'path A' -and $example.text -match 'path B' -and $example.text -match 'rollout' -and $example.text -match 'Back out' -and $example.text -match '<PKI-OWNER-ROLE>' -and $example.text -notmatch '[\w.+-]+@[\w-]+\.[\w.]+' -and $example.text -notmatch '\u2014') 'The shipped example SOP has owners and contacts as placeholders, both paths, rollout and back-out, and no real address'
    $sopFolder = Join-Path ([IO.Path]::GetTempPath()) "cert-sop-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $sopFolder | Out-Null
    $temps.Add($sopFolder)
    $sopFile = Join-Path $sopFolder 'my-sop.md'
    [IO.File]::WriteAllText($sopFile, "# Contoso certificate procedure`r`n`r`nCall {onCallRole} first. Then use {vaultName} as the vault. MARKER-OWN-SOP`r`n")
    $customPath = New-Skin @('T12', 'CERTEXP') @{ sopPath = $sopFile }
    $temps.Add($customPath)
    $customSkin = Get-DemoSkin -Path $customPath -RepoRoot $root
    Check ($customSkin.certExpiry.sopPath -ceq $sopFile) 'The skin schema accepts certExpiry.sopPath'
    $custom = Get-CertExpirySop -Skin $customSkin
    Check ($custom.kind -ceq 'custom' -and $custom.path -ceq [IO.Path]::GetFullPath($sopFile) -and $custom.text -match 'MARKER-OWN-SOP' -and $custom.text -notmatch '\r' -and $custom.text.Contains('<onCallRole>') -and $custom.text.Contains('<vaultName>') -and $custom.text -notmatch '\{[A-Za-z]+\}') 'A custom SOP is read from its path, line endings are normalised and a {name} placeholder reaches the agent as <name>'
    $customConfiguration = Get-SreSlotConfiguration -Skin $customSkin -SubscriptionId $subscription -ReleaseHandlerName $release.handlerName
    Restore-CertExpiryModule
    $customSkill = @($customConfiguration.skills | Where-Object name -CEQ 'cert-rotation-sop')[0]
    Check ($customSkill.content -match 'MARKER-OWN-SOP' -and $customSkill.content -match 'your own SOP file' -and $customSkill.content -notmatch 'PKI-OWNER-ROLE' -and $customSkill.content -notmatch '\{[A-Za-z][A-Za-z0-9]*\}') 'With a custom path the skill carries your SOP, not the example, and every token is still filled'
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = 'relative/sop.md' }) -RepoRoot $root) } 'full path' 'A relative SOP path is refused'
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = (Join-Path $sopFolder 'missing.md') }) -RepoRoot $root) } 'existing file' 'A missing SOP file is refused'
    $insideFile = Join-Path $root 'config\acts\cert-expiry\sop.example.md'
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = $insideFile }) -RepoRoot $root) } 'outside the repository' 'A SOP inside the repository is refused: it names your contacts'
    $wrongType = Join-Path $sopFolder 'sop.docx'
    [IO.File]::WriteAllText($wrongType, 'x')
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = $wrongType }) -RepoRoot $root) } '\.md or \.txt' 'Only a text file is accepted'
    $big = Join-Path $sopFolder 'big.md'
    [IO.File]::WriteAllText($big, ('x' * 12001))
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = $big }) -RepoRoot $root) } 'at most 12000' 'A SOP over the budget is refused with the way out'
    $empty = Join-Path $sopFolder 'empty.md'
    [IO.File]::WriteAllText($empty, '   ')
    Throws { Get-CertExpirySop -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = $empty }) -RepoRoot $root) } 'empty' 'An empty SOP is refused'

    # --- The skin schema -----------------------------------------------------------------------------------------------------------------
    Throws { Get-DemoSkin -Path (New-Skin @('CERTEXP')) -RepoRoot $root } 'valid|schema|contains' 'CERTEXP needs T12 in the skin'
    Throws { Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ unknownKey = 'x' }) -RepoRoot $root } 'valid|schema|additional|unknown' 'An unknown key in certExpiry is refused'
    Throws { Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ evaluationMinutes = 0 }) -RepoRoot $root } 'valid|schema|minimum' 'An evaluation interval of 0 is refused'
    Check ((Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ sopPath = $sopFile; evaluationMinutes = 1440; lookbackMinutes = 1440 }) -RepoRoot $root).certExpiry.evaluationMinutes -eq 1440) 'The shipped (daily) form is accepted by the schema'

    # --- Modes: the skin key, the skill rule for a vault the agent cannot reach, and what the pages say ---------------------------------------------
    foreach ($value in 'auto', 'real', 'synthetic') { Check ((Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ mode = $value }) -RepoRoot $root).certExpiry.mode -ceq $value) "The skin schema accepts certExpiry.mode $value" }
    Throws { Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ mode = 'both' }) -RepoRoot $root } 'valid|schema|enum' 'An unknown certExpiry.mode is refused'
    Check ((Get-SreCertExpiryName -Skin (Get-DemoSkin -Path (New-Skin @('T12', 'CERTEXP') @{ mode = 'synthetic' }) -RepoRoot $root) -SubscriptionId $subscription).modeRequested -ceq 'synthetic' -and $names.modeRequested -ceq 'auto') 'The mode reaches the names, and defaults to auto'
    $schemaText = Read-Lf 'config\demo-skin.schema.json'
    Check ($schemaText -match '"mode": \{ "enum": \["auto", "real", "synthetic"\], "default": "auto" \}') 'The schema lists the three modes and defaults to auto'
    Check ($skill.content -match 'When the vault is not reachable \(no live metadata\)' -and $skill.content -match 'ForbiddenByConnection' -and $skill.content -match 'synthetic demo input') 'The skill has the no-live-metadata section, names the network error and the synthetic label'
    Check ($skill.content -match 'could not verify the certificate''s issuer or its versions because the vault is not reachable from the agent' -and $skill.content -match 'Do not claim to have read the certificate' -and $skill.content -match 'Do not state an issuer, a version count') 'The skill must say it could not verify the issuer or versions, and must not claim to have read the certificate'
    Check ($skill.content -match 'SOP''s certificate inventory' -and $skill.content -match 'ask the operator' -and $skill.content -match 'Offer BOTH SOP paths' -and $skill.content -match 'one-line question: which one is this certificate') 'The skill takes the issuer from the SOP inventory or asks, offers both paths and asks which one'
    Check ($skill.content -match 'dependents scan still works' -and $skill.content -match 'could not verify a new version or a later expiry') 'The dependents scan still runs, and a verification without a vault says it could not verify a new version'
    Check ($example.text -match '## Certificate inventory' -and $example.text -match 'demo-cert-expiry \|[^|]*\|\s*B\s*\|' -and $custom.text -notmatch 'Certificate inventory') 'The shipped SOP has an inventory table that lists the test certificate as path B; a custom SOP carries its own'
    Check ((Read-Lf 'config\acts\cert-expiry\skills\cert-rotation-sop.md') -notmatch '(?i)autonomous') 'The skill still never mentions Autonomous mode'
    $page = Read-Lf 'docs\cert-expiry.md'
    Check ($page -match 'forces every new Key Vault to public network access Disabled' -and $page -match 'ForbiddenByConnection' -and $page -match '## Modes: real and synthetic' -and $page -match 'What is real in synthetic mode' -and $page -match 'What is synthetic' -and $page -match 'Real mode is not tested') 'The page says the tenant policy forces public access off, which mode ran, what is real and what is synthetic, and that real mode is not tested'
    Check ($page -match 'The vault is still created in synthetic mode' -and $page -match 'certExpiry\.mode' -and $page -match 'synthetic demo input' -and $page -match 'Real mode: which audit operation names') 'The page justifies keeping the vault, documents the skin key and lists what the live window checks in real mode'
    $runsheetText = Read-Lf 'config\runsheet\cert-expiry.md'
    Check ($runsheetText -match 'two modes' -and $runsheetText -match 'If the run was synthetic, say so' -and $runsheetText -match 'synthetic demo input' -and $runsheetText -match 'What is real' -and $runsheetText -match 'What is synthetic' -and $runsheetText -match 'could not verify the issuer or the versions') 'The runsheet says which mode, tells you to say a run was synthetic, and says what is real and what is synthetic'
    $catalogSource = Read-Lf 'config\scenarios\src\cert-expiry.json'
    Check ($catalogSource -match 'Synthetic: no certificate and no vault data-plane call' -and $catalogSource -match 'ForbiddenByConnection' -and $catalogSource -match 'Real mode only: a test certificate' -and $scenario.status.state -ceq 'existing') 'The catalog source summary and needs describe both modes, and the state is existing'

    # --- The page --------------------------------------------------------------------------------------------------------------------------
    $page = Read-Lf 'docs\cert-expiry.md'
    foreach ($heading in 'What you will show', 'Why operator steps', 'What it does', 'Resource map', 'The new grants (owner decision)', 'Your own SOP', 'The optional GitHub issue', 'The synthetic fallback', 'Teardown', 'What is proven and what isn''t', 'Not verified, and what each would change', 'What is left to check', 'Shared files this scenario touches') {
        Check ($page -match [regex]::Escape($heading)) "The page has the section '$heading'"
    }
    Check ($page -match 'Tested live in synthetic mode; real mode is not tested' -and $page -match 'Tested live, in synthetic mode only' -and $page -match 'Key Vault Reader' -and $page -match 'Key Vault Secrets User' -and $page -match 'Key Vault Certificates Officer' -and $page -match '5 to 27 minutes') 'The page says what was tested live and what was not, names the grants and the delay'
    Check ($page -match 'delete the first revision by hand' -and $page -match 'subscription ID' -and $page -match 'footer' -and $page -match 'operator steps, not automatic rotation' -and $page -match 'later depth' -and $page -match 'SYNTHETIC|synthetic fallback') 'The page documents the manual footer and revision removal, says it is not automatic rotation and labels the synthetic fallback'
    Check ($page -match 'deletes and purges' -and $page -match 'certExpiry\.sopPath' -and $page -match 'outside the repository' -and $page -match 'UNVERIFIED|Not verified') 'The page documents the purge, the SOP path and the unverified list'
    Check ($page -notmatch '(?i)\bautonomous\b' -and $skill.content -notmatch '(?i)autonomous' -and (Read-Lf 'config\acts\cert-expiry\instructions.txt') -notmatch '(?i)autonomous') 'Nothing here switches the agent to Autonomous mode'
    $sensitive = @('docs\cert-expiry.md', 'config\runsheet\cert-expiry.md', 'config\acts\cert-expiry\skills\cert-rotation-sop.md', 'config\acts\cert-expiry\sop.example.md', 'config\scenarios\src\cert-expiry.json', 'scripts\Invoke-CertExpiry.ps1', 'infra\ticketing\modules\cert-expiry.bicep')
    Check (@($sensitive | Where-Object { (Read-Lf $_) -match '(?i)BEGIN (RSA |EC )?PRIVATE KEY|password\s*=\s*[''"][^''"<]' }).Count -eq 0) 'No private key and no literal password is in any file'
} finally {
    foreach ($path in $temps) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } }
}
Write-Host "$count certificate expiry assertions passed; offline only."
