Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreLifecycle.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreCertExpiryVault.psm1')

# Slot module for the certificate expiry scenario (CERTEXP): a Key Vault certificate a few days from expiry, a log alert on the vault's audit log, and an
# agent that tells the operator which certificate, what depends on it, which path of the SOP applies and the exact steps. The agent reads metadata only and
# never writes to the vault. The Bicep is infra/ticketing/modules/cert-expiry.bicep and derives the same names as Get-SreCertExpiryName
# (tests/Test-CertExpiry.ps1 pins both).
# Hooks found by name and called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreCertExpiryTicketingSettings, Get-SreCertExpiryActsSettings, Get-SreCertExpiryResponsePlan, Get-SreCertExpiryKnownGrants,
#   Get-SreCertExpiryReadinessCheck, Invoke-SreCertExpiryPreRemove.
# Everything else is for scripts/Invoke-CertExpiry.ps1 (SreCertExpiryVault.psm1 holds the vault and certificate work, SreCertExpiryRun.psm1 the run).
# Nothing here has run against a live subscription (docs/cert-expiry.md says what is and is not proven).

# Key Vault Reader and Key Vault Secrets User, the two built-in roles the Bicep assigns (owner decision). Key Vault Certificates Officer is the role the
# operator needs on the vault to import a certificate; nothing here assigns it.
$script:KeyVaultReaderRoleId = '21090545-7ca7-4776-b22c-e363652d74d2'
$script:KeyVaultSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'
$script:KeyVaultCertificatesOfficerRoleId = 'a4417e6f-fecd-4de8-b567-7b0420556985'
# The audit operation names the alert reads: one list, in one place. infra/ticketing/modules/cert-expiry.bicep holds the same two names as its default
# (tests/Test-CertExpiry.ps1 pins the match) and this list is what the hook passes to it. UNVERIFIED until the live window: that Key Vault writes both.
$script:OperationNames = @('CertificateNearExpiryEventGridNotification', 'CertificateNewVersionCreatedEventGridNotification')
$script:DefaultCertificateName = 'demo-cert-expiry'
$script:CertificateSubject = 'CN=demo-cert-expiry.example.test'
$script:DependentSettingName = 'DEMO_TLS_CERTIFICATE'
$script:AlertTitle = 'certificate-expiry'
$script:ResponsePlanName = 'cert-expiry-sop-v1'
$script:DaysThreshold = 7
$script:DemoEvaluationMinutes = 5
$script:DemoLookbackMinutes = 15
$script:SopBudget = 12000
# Integrated CAs renew inside Key Vault; Self is Key Vault's own self-signed issuer. Anything else (Unknown, or another CA name) is a non-integrated CA.
$script:IntegratedIssuers = @('DigiCert', 'GlobalSign')

function Get-SreCertExpiryOperationName {
    # The audit operation names the alert reads.
    @($script:OperationNames)
}

function Get-SreCertExpiryRoleId {
    [ordered]@{ reader = $script:KeyVaultReaderRoleId; secretsUser = $script:KeyVaultSecretsUserRoleId; certificatesOfficer = $script:KeyVaultCertificatesOfficerRoleId }
}

function Get-SreCertExpiryName {
    <#
    .SYNOPSIS
    Every name and resource ID the scenario uses, derived from the skin the way the Bicep derives them. Nothing here calls Azure.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $release = Get-SreReleaseSettings -Skin $Skin -SubscriptionId $SubscriptionId
    $prefix = [string]$release.namePrefix
    $base = [string]$release.groupId
    $prefixPart = $prefix.ToLowerInvariant().Replace('-', '')
    if ($prefixPart.Length -gt 12) { $prefixPart = $prefixPart.Substring(0, 12) }
    $vault = "kv$prefixPart$($release.siteSuffix)"
    $certificate = $script:DefaultCertificateName
    $identity = "id-$prefix-ticketing-certdep"
    $alert = "alert-$prefix-ticketing-certificate-expiry"
    $evaluation = [int](Get-DemoSkinValue -Skin $Skin -Path 'certExpiry.evaluationMinutes' -Default $script:DemoEvaluationMinutes)
    $lookback = [int](Get-DemoSkinValue -Skin $Skin -Path 'certExpiry.lookbackMinutes' -Default $script:DemoLookbackMinutes)
    $modeRequested = [string](Get-DemoSkinValue -Skin $Skin -Path 'certExpiry.mode' -Default 'auto')
    if ($modeRequested -cnotin 'auto', 'real', 'synthetic') { throw "certExpiry.mode must be auto, real or synthetic, not '$modeRequested'." }
    if ($lookback -lt $evaluation) { throw "certExpiry.lookbackMinutes ($lookback) must be at least certExpiry.evaluationMinutes ($evaluation), or a row could fall between two evaluations." }
    $secretUri = "https://$vault.vault.azure.net/secrets/$certificate"
    [ordered]@{
        resourceGroup = [string]$release.resourceGroup; groupId = $base; location = [string]$release.location
        appName = [string]$release.appName; appId = [string]$release.appId; workspaceId = [string]$release.workspaceId; workspaceName = [string]$release.workspaceName
        vaultName = $vault; vaultId = "$base/providers/Microsoft.KeyVault/vaults/$vault"; vaultUri = "https://$vault.vault.azure.net"
        certificateName = $certificate; certificateSubject = $script:CertificateSubject
        secretUri = $secretUri; dependentSettingName = $script:DependentSettingName; referenceValue = "@Microsoft.KeyVault(SecretUri=$secretUri)"
        dependentIdentityName = $identity; dependentIdentityId = "$base/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$identity"
        diagnosticName = 'audit-to-ticketing-workspace'
        alertName = $alert; spareAlertName = "$alert-b"; alertTitle = $script:AlertTitle
        alertId = "$base/providers/Microsoft.Insights/scheduledQueryRules/$alert"; spareAlertId = "$base/providers/Microsoft.Insights/scheduledQueryRules/$alert-b"
        responsePlan = $script:ResponsePlanName; handlerName = [string]$release.handlerName
        operationNames = @($script:OperationNames); daysThreshold = $script:DaysThreshold
        evaluationMinutes = $evaluation; lookbackMinutes = $lookback; modeRequested = $modeRequested
    }
}

function Get-SreCertExpiryTicketingSettings {
    # Turns the slot's Bicep module on. The settings are the demo form: the alert runs every few minutes and reads a short window, so it fires and
    # resolves within a demo. The Bicep's own defaults are the shipped form (daily).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    [ordered]@{
        certificateName = $names.certificateName; evaluationMinutes = $names.evaluationMinutes; lookbackMinutes = $names.lookbackMinutes
        daysThreshold = $names.daysThreshold; operationNames = @($names.operationNames)
    }
}

function Get-CertExpiryAlertQuery {
    <#
    .SYNOPSIS
    The KQL the alert rule runs, built from the one list of operation names. The Bicep builds the same text (tests/Test-CertExpiry.ps1 pins both).
    #>
    param([string[]]$OperationNames = $script:OperationNames, [ValidateRange(5, 2880)][int]$LookbackMinutes = 15, [ValidateRange(1, 90)][int]$DaysThreshold = 7)
    $list = (@($OperationNames | ForEach-Object { '"' + $_ + '"' })) -join ', '
    @(
        'AzureDiagnostics'
        "| where TimeGenerated > ago(${LookbackMinutes}m)"
        '| where ResourceProvider == "MICROSOFT.KEYVAULT"'
        "| where OperationName in ($list)"
        '| extend CertExpire = unixtime_seconds_todatetime(column_ifexists("eventGridEventProperties_data_EXP_d", real(null)))'
        "| extend DaysLeft = datetime_diff('Day', CertExpire, now())"
        "| where DaysLeft <= $DaysThreshold"
        '| summarize LastSeen = max(TimeGenerated), DaysLeft = min(DaysLeft), Rows = count() by VaultResourceId = tolower(ResourceId), CertificateName = tostring(column_ifexists("eventGridEventProperties_subject_s", ""))'
    ) -join "`n"
}

function Get-CertExpirySyntheticQuery {
    <#
    .SYNOPSIS
    The SYNTHETIC alert query: one constructed row with the real query's field names (vault, certificate name, expiry, days left), labelled as synthetic demo
    input. The expiry is computed when the rule evaluates (now plus -DaysAhead days), so the row is always about that many days ahead and the rule keeps firing
    on its schedule. With -DaysAhead over the threshold the same query returns no row, which is how Rotate resolves the alert. It reads no log and no vault.
    Used when the vault's data plane is not reachable, or when a run asks for it. A run that uses it does not prove the audit-log path, and the runsheet says so.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Names, [ValidateRange(0, 3650)][int]$DaysAhead = 5)
    @(
        '// SYNTHETIC DEMO INPUT: a constructed row, not read from the Key Vault audit log and not from any certificate.'
        "print CertExpire = now() + ${DaysAhead}d"
        "| extend DaysLeft = datetime_diff('Day', CertExpire, now())"
        "| where DaysLeft <= $($Names.daysThreshold)"
        "| extend LastSeen = now(), Rows = 1, VaultResourceId = tolower(`"$($Names.vaultId)`"), CertificateName = `"$($Names.certificateName)`", Input = `"synthetic demo input`""
        '| project LastSeen, DaysLeft, Rows, VaultResourceId, CertificateName, CertExpire, Input'
    ) -join "`n"
}

function Get-CertExpirySyntheticDescription {
    # The text an alert shows. It says synthetic demo input so nobody is misled about where the row comes from.
    param([ValidateSet('incident', 'rotated')][string]$State = 'incident')
    if ($State -ceq 'rotated') { return 'SYNTHETIC: synthetic demo input. The constructed certificate expiry now shows a date far in the future, so this alert resolves. Nothing was read from a vault.' }
    'SYNTHETIC: synthetic demo input. A certificate expiry row is constructed for the demo; it was not read from the Key Vault audit log or from any certificate.'
}

function Get-CertExpirySopBranch {
    <#
    .SYNOPSIS
    The SOP path for a certificate from the name of its issuer, as Key Vault reports it: A for self-signed or an integrated CA (it renews inside Key Vault:
    check the policy and the newer version, then roll out), B for a non-integrated CA (manual rotation with a signing request). An imported certificate
    reports the issuer Unknown, which is B.
    #>
    param([AllowNull()][AllowEmptyString()][string]$IssuerName)
    if ($IssuerName -ceq 'Self' -or $IssuerName -cin $script:IntegratedIssuers) { return 'A' }
    return 'B'
}

function Get-CertExpirySop {
    <#
    .SYNOPSIS
    The SOP the skill carries: the fictional example shipped in config/acts/cert-expiry/sop.example.md, or the file certExpiry.sopPath names in the skin.
    The custom file must be a full path outside the repository (it names your contacts and systems). A {name} placeholder is shown to the agent as <name>,
    because curly-brace names are the repository's token syntax and an unfilled one is an error. Reads one file; calls no Azure.
    #>
    param([Parameter(Mandatory)][object]$Skin, [string]$RepoRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
    $configured = [string](Get-DemoSkinValue -Skin $Skin -Path 'certExpiry.sopPath' -Default '')
    if (-not $configured) {
        $path = Join-Path $RepoRoot 'config/acts/cert-expiry/sop.example.md'
        $source = 'the example SOP that ships with this repository (fictional)'
        $kind = 'example'
    } else {
        if (-not [IO.Path]::IsPathFullyQualified($configured) -or -not (Test-Path -LiteralPath $configured -PathType Leaf)) { throw 'certExpiry.sopPath must be an existing file, given as a full path.' }
        $full = [IO.Path]::GetFullPath($configured)
        $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if ($full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'certExpiry.sopPath names your contacts and systems: keep the file outside the repository.' }
        if ([IO.Path]::GetExtension($full) -cnotin '.md', '.txt') { throw 'certExpiry.sopPath must be a .md or .txt file.' }
        $path = $full
        $source = 'your own SOP file (certExpiry.sopPath)'
        $kind = 'custom'
    }
    $text = ([IO.File]::ReadAllText($path) -replace "`r`n", "`n").Trim()
    if (-not $text) { throw "The SOP file is empty: $kind." }
    if ($text.Length -gt $script:SopBudget) { throw "The SOP is $($text.Length) characters; the skill carries at most $script:SopBudget. Shorten it, or keep the long version where your team reads it and give the agent the decision tree and the steps." }
    $text = [regex]::Replace($text, '\{([A-Za-z][A-Za-z0-9]*)\}', '<$1>')
    [ordered]@{ kind = $kind; source = $source; path = $(if ($kind -ceq 'custom') { $path } else { '' }); text = $text; length = $text.Length }
}

function Get-SreCertExpiryActsSettings {
    # The tokens the skill and the handler instructions in config/acts/cert-expiry use, including the SOP text.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    $sop = Get-CertExpirySop -Skin $Skin
    @{
        tokens = @{
            vaultName = $names.vaultName; certificateName = $names.certificateName; dependentSettingName = $names.dependentSettingName
            referenceValue = $names.referenceValue; alertTitle = $names.alertTitle; daysThreshold = [string]$names.daysThreshold
            sopSource = $sop.source; sopText = $sop.text
            rotateCommand = '.\scripts\Invoke-CertExpiry.ps1 -SubscriptionId <SUBSCRIPTION_ID> -TenantId <TENANT_ID> -Action Rotate'
        }
        flags = @{}
    }
}

function Get-SreCertExpiryResponsePlan {
    <#
    .SYNOPSIS
    The response plan for the certificate expiry alert: Review mode, filtered on the alert title, handled by the Friday release handler (the one handler that
    holds the GitHub tools, which the optional issue step needs). It joins the desired configuration, so the core reconcile writes it with a backup and a
    read-back and the routing-conflict check treats it as owned. A second plan for the same alert, made by hand or by a script, would be reported as a conflict.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$HandlerName)
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    @{
        scenario = 'CERTEXP'; name = $names.responsePlan; type = 'IncidentFilter'; tags = @()
        properties = @{
            incidentPlatform = 'AzMonitor'; priorities = @('Sev2'); titleContains = $names.alertTitle
            impactedService = 'Azure Key Vault'; handlingAgent = $HandlerName
            agentMode = 'Review'; isEnabled = $true
            # Off, so a repeat expiry opens a new thread instead of merging into a resolved one.
            mergeEnabled = $false; mergeWindowHours = 3
        }
    }
}

function Get-SreCertExpiryKnownGrants {
    <#
    .SYNOPSIS
    The one new grant for the SRE identity, as the Bicep creates it: Key Vault Reader on the one vault. Deploy-SreAgent.ps1, park and readiness treat exactly
    this as owned. The web app's Key Vault Secrets User grant belongs to the app's own identity, not the agent, so it is not listed here.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    @([pscustomobject]@{ scope = $names.vaultId; roleId = $script:KeyVaultReaderRoleId; purpose = 'Read the metadata of the one vault''s certificates, never a secret value or key material' })
}

function Get-SreCertExpiryReadinessCheck {
    <#
    .SYNOPSIS
    Read-only CERTEXP rows for Test-SreReadiness: the vault, its audit diagnostics, the alert rule, the two grants and the app's wiring. A certificate that does
    not exist yet is not an error: Start creates it. Whether the alert is firing is informational.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $null = $DataContext
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    $rows = [Collections.Generic.List[object]]::new()
    $add = { param([string]$Id, [string]$ResourceId, [string]$Status, $Expected, $Observed, [string]$Message, [bool]$Required = $true)
        $rows.Add([ordered]@{ id = $Id; resourceId = $ResourceId; required = $Required; expected = $Expected; observed = $Observed; status = $Status; message = $Message }) }
    $read = { param([string]$Id) try { Get-CertExpiryResource -SubscriptionId $SubscriptionId -ResourceId $Id } catch { $null } }

    $vault = try { Get-CertExpiryVault -SubscriptionId $SubscriptionId -Names $names } catch { $null }
    $vaultProperties = if ($vault) { Get-SreProperty $vault 'properties' } else { $null }
    $vaultOk = $vault -and (Get-SreProperty $vaultProperties 'enableRbacAuthorization') -eq $true -and (Get-SreProperty $vaultProperties 'enableSoftDelete') -eq $true -and (Get-SreProperty $vaultProperties 'enablePurgeProtection') -ne $true
    & $add 'CERTEXP-vault' $names.vaultId $(if ($vaultOk) { 'pass' } else { 'fail' }) 'A vault with RBAC authorisation, soft delete on and purge protection off (so teardown can purge it)' $(if ($vault) { @{ rbac = Get-SreProperty $vaultProperties 'enableRbacAuthorization'; softDelete = Get-SreProperty $vaultProperties 'enableSoftDelete'; purgeProtection = Get-SreProperty $vaultProperties 'enablePurgeProtection' } } else { 'not found' }) 'Deploy-TicketingWorkload.ps1 creates it when CERTEXP is in the skin.'

    $diagnostics = try { Get-CertExpiryDiagnostic -SubscriptionId $SubscriptionId -Names $names } catch { $null }
    $audit = $false
    if ($diagnostics) { $audit = @(@(Get-SreProperty $diagnostics 'logs') | Where-Object { $_ -and $_.category -ceq 'AuditEvent' -and $_.enabled -eq $true }).Count -gt 0 }
    & $add 'CERTEXP-diagnostics' $names.vaultId $(if ($audit -and [string](Get-SreProperty $diagnostics 'workspaceId') -ieq $names.workspaceId) { 'pass' } else { 'fail' }) "AuditEvent sent to $($names.workspaceName)" $(if ($diagnostics) { $audit } else { 'not found' }) 'Without the audit log the alert has nothing to read.'

    $rule = & $read $names.alertId
    $ruleProperties = if ($rule) { Get-SreProperty $rule 'properties' } else { $null }
    $query = if ($ruleProperties) { [string](Get-SreProperty (Get-SreProperty (Get-SreProperty $ruleProperties 'criteria') 'allOf')[0] 'query') } else { '' }
    $named = @($script:OperationNames | Where-Object { $query.Contains($_) }).Count -eq $script:OperationNames.Count
    & $add 'CERTEXP-alert' $names.alertId $(if ($rule -and (Get-SreProperty $ruleProperties 'enabled') -eq $true -and $named) { 'pass' } else { 'fail' }) "An enabled rule named for the plan keyword '$($names.alertTitle)' that reads both audit operation names" $(if ($rule) { @{ enabled = Get-SreProperty $ruleProperties 'enabled'; frequency = Get-SreProperty $ruleProperties 'evaluationFrequency'; window = Get-SreProperty $ruleProperties 'windowSize'; readsBothOperationNames = $named } } else { 'not found' }) 'The rule and its spare are deployed with the workload. The spare is off unless the synthetic fallback is in use.'

    $principal = $null
    try { $principal = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('identity', 'show', '--ids', "/subscriptions/$SubscriptionId/resourceGroups/rg-$($Skin.azure.namePrefix)-sre/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($Skin.labels.agentName)-uami", '--query', 'principalId', '-o', 'tsv') } catch { $null = $_ }
    $agentGrant = $null
    if ($principal) { try { $agentGrant = Get-CertExpiryRoleAssignment -SubscriptionId $SubscriptionId -Names $names -PrincipalId $principal -RoleId $script:KeyVaultReaderRoleId } catch { $agentGrant = $null } }
    & $add 'CERTEXP-agent-grant' $names.vaultId $(if ($agentGrant -and $agentGrant.present) { 'pass' } elseif ($principal) { 'pending' } else { 'fail' }) 'Key Vault Reader for the agent identity on the one vault, no wider' $(if ($agentGrant) { @{ present = $agentGrant.present; ageMinutes = $agentGrant.ageMinutes } } elseif ($principal) { 'not readable' } else { 'agent identity not found' }) 'The new grant. A new role can take many minutes to work (5 to 27 in earlier runs): wait before the parent exists.'

    $appPrincipal = $null
    try { $appPrincipal = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('identity', 'show', '--ids', $names.dependentIdentityId, '--query', 'principalId', '-o', 'tsv') } catch { $null = $_ }
    $appGrant = $null
    if ($appPrincipal) { try { $appGrant = Get-CertExpiryRoleAssignment -SubscriptionId $SubscriptionId -Names $names -PrincipalId $appPrincipal -RoleId $script:KeyVaultSecretsUserRoleId } catch { $appGrant = $null } }
    & $add 'CERTEXP-app-grant' $names.vaultId $(if ($appGrant -and $appGrant.present) { 'pass' } elseif ($appPrincipal) { 'pending' } else { 'fail' }) 'Key Vault Secrets User for the web app''s own identity on the one vault' $(if ($appGrant) { @{ present = $appGrant.present; ageMinutes = $appGrant.ageMinutes } } elseif ($appPrincipal) { 'not readable' } else { 'dependent identity not found' }) 'The web app''s plumbing so its reference resolves; it is not the agent''s access.'

    $wiring = $null
    try { $wiring = Get-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $names } catch { $null = $_ }
    & $add 'CERTEXP-dependent-setting' $names.appId $(if ($wiring -and $wiring.ready) { 'pass' } else { 'pending' }) "$($names.dependentSettingName) is the versionless Key Vault reference and the identity is attached (Invoke-CertExpiry.ps1 -Action Prepare sets them)" $(if ($wiring) { @{ identityAttached = $wiring.identityAttached; referenceIdentity = $wiring.referenceIdentitySet; settingPresent = $wiring.settingPresent; versionless = $wiring.versionless } } else { 'not readable' }) 'Not an error before Prepare.' $false
    return @($rows.ToArray())
}

function Invoke-SreCertExpiryPreRemove {
    <#
    .SYNOPSIS
    Before Remove-TicketingWorkload.ps1 deletes the group: deletes AND PURGES the vault, then checks that no soft-deleted copy is left. A group delete alone
    only soft-deletes a vault, which keeps its name reserved for the retention period. Reads first; changes nothing when neither vault nor a deleted copy
    exists. A purge that fails stops the removal: the group is not deleted.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceGroup)
    $names = Get-SreCertExpiryName -Skin $Skin -SubscriptionId $SubscriptionId
    if ($ResourceGroup -cne $names.resourceGroup) { throw "Refusing to touch '$ResourceGroup': the ticketing group is '$($names.resourceGroup)'." }
    if (-not $PSCmdlet.ShouldProcess($names.vaultName, 'Delete AND purge the vault, then verify no soft-deleted copy is left')) { return 'Preview only (-WhatIf): the vault would be deleted and purged, and a soft-deleted copy would be checked for. Nothing was changed.' }
    $result = Remove-CertExpiryVault -SubscriptionId $SubscriptionId -Names $names
    return $result.detail
}

Export-ModuleMember -Function Get-SreCertExpiryOperationName, Get-SreCertExpiryRoleId, Get-SreCertExpiryName, Get-SreCertExpiryTicketingSettings,
    Get-CertExpiryAlertQuery, Get-CertExpirySyntheticQuery, Get-CertExpirySyntheticDescription, Get-CertExpirySopBranch, Get-CertExpirySop, Get-SreCertExpiryActsSettings,
    Get-SreCertExpiryResponsePlan, Get-SreCertExpiryKnownGrants, Get-SreCertExpiryReadinessCheck, Invoke-SreCertExpiryPreRemove
