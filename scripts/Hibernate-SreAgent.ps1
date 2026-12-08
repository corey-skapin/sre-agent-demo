#Requires -Version 7.4
<#
.SYNOPSIS
Parks the optional SRE layer while retaining its dedicated user-assigned identity.
.DESCRIPTION
Deletes only the paid parent. Retains the group/UAMI, workload grants and diagnostics.
Explicit Removed also deletes verified owned grants/resources and the empty SRE group.
Export configuration/evidence first: parent deletion loses live history and memory.
WhatIf performs read-only discovery only and lists exactly what would be deleted and what would be kept.
A lost network connection is retried with a growing delay (-MaxRetryAttempts, -RetryDelaySeconds). A delete whose
outcome is unknown is read back before it is repeated. A run that stops part way is finished by running the same
command again: it reads the live state, says what is already gone and deletes only what is left.
Prefer Remove-SreAgent.ps1 for full removal.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [string]$NamePrefix = 'arc-demo',
    [string]$SreResourceGroupName,
    [string]$AgentName,
    [string]$ArcResourceGroupName,
    [string]$InfraResourceGroupName,
    [string]$SkinPath = '',
    [ValidateSet('Hibernated', 'Removed')][string]$DesiredState = 'Hibernated',
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
    [string]$PreviousIdentityPrincipalId,
    [string[]]$AdditionalOwnedRoleAssignmentIds = @(),
    [ValidateRange(1, 1800)][int]$TimeoutSeconds = 300,
    [ValidateRange(1, 8)][int]$MaxRetryAttempts = 4,
    [ValidateRange(0, 30)][int]$RetryDelaySeconds = 2
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreLifecycle.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
$skin = Get-DemoSkin -Path $SkinPath
if (-not $PSBoundParameters.ContainsKey('NamePrefix')) { $NamePrefix = $skin.azure.namePrefix }
if (-not $AgentName) { $AgentName = $skin.labels.agentName }
if (-not $SreResourceGroupName) { $SreResourceGroupName = "rg-$NamePrefix-sre" }
if (-not $ArcResourceGroupName) { $ArcResourceGroupName = "rg-$NamePrefix" }
if (-not $InfraResourceGroupName) { $InfraResourceGroupName = "rg-$NamePrefix-infra" }
foreach ($name in @($SreResourceGroupName, $ArcResourceGroupName, $InfraResourceGroupName)) { Assert-SreName -Value $name -Description 'resource group' }
Assert-SreName -Value $AgentName -Description 'agent name' -Pattern '^[A-Za-z][-A-Za-z0-9]{0,30}[A-Za-z0-9]$'
if ($SreResourceGroupName -in @($ArcResourceGroupName, $InfraResourceGroupName)) { throw 'SRE and Arc groups must be separate.' }
Initialize-SreRetryPolicy -MaxAttempts $MaxRetryAttempts -BaseDelaySeconds $RetryDelaySeconds
Invoke-SreTransientRetry -What 'Azure context check' -Action { Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null }.GetNewClosure()
$inventoryParameters = @{
    SubscriptionId = $SubscriptionId; SreResourceGroupName = $SreResourceGroupName; AgentName = $AgentName
    ArcResourceGroupName = $ArcResourceGroupName; InfraResourceGroupName = $InfraResourceGroupName
    PreviousIdentityPrincipalId = $PreviousIdentityPrincipalId
    DesiredState = $DesiredState
    AdditionalOwnedRoleAssignmentIds = $AdditionalOwnedRoleAssignmentIds
    KnownGrants = @(Get-SreReleaseGrantsForSkin -Skin $skin -SubscriptionId $SubscriptionId)
}
$before = Get-SreLifecycleInventory @inventoryParameters
$removing = $DesiredState -eq 'Removed'
# Each grant takes about 50 seconds to delete and verify, so a full removal needs a longer default than a park.
if ($removing -and -not $PSBoundParameters.ContainsKey('TimeoutSeconds')) { $TimeoutSeconds = 1200 }
foreach ($message in $before.drift) { Write-Warning "$message Retained unchanged during Hibernate; inspect before Active." }
$resourceIds = @(if ($removing) { @($before.removableResources) + @($before.resources | Where-Object id -EQ $before.identityId | ForEach-Object { $_.id }) } else { @($before.removableResources | Where-Object { $_ -eq $before.agentId }) })
$assignmentIds = @(if ($removing) { @($before.externalAssignments) + @($before.parentAssignments) | ForEach-Object { $_.id } | Sort-Object -Unique })
if ($removing -and -not $before.principalId) { throw 'Removed requires a live or saved identity principal to verify external grants, even when the group is absent. If an earlier run already deleted the identity, pass the principal ID you saved as -PreviousIdentityPrincipalId.' }
if ($removing) {
    $present = @($before.resources | ForEach-Object { $_.id })
    $alreadyGone = @($before.expectedResources | Where-Object { $_ -notin $present })
    if (-not $before.groupExists) { Write-Information -InformationAction Continue "Already gone: the dedicated group $($before.groupId) (and everything in it)." }
    elseif ($alreadyGone.Count) {
        Write-Information -InformationAction Continue "Already gone ($($alreadyGone.Count) of $($before.expectedResources.Count) owned resources), probably from an earlier run that stopped part way. Finishing the rest:"
        foreach ($id in $alreadyGone) { Write-Information -InformationAction Continue "  gone: $id" }
    }
}
if (-not $resourceIds.Count -and -not $assignmentIds.Count -and -not ($removing -and $before.groupExists)) {
    if ($removing) { Write-Host 'SRE is already Removed: owned group/resources and saved-principal grants absent. No mutation performed.' }
    elseif ($before.identity) { Write-Host 'SRE is already parked: parent absent; existing identity, diagnostics and grants retained. No mutation performed.' }
    else { Write-Warning 'SRE identity is absent (legacy deletion or never deployed). Nothing to park; normal identity-retained Hibernated readiness will not pass.' }
    return
}
$inventoryParameters.PreviousIdentityPrincipalId = $before.principalId
$target = "delete resources [$($resourceIds -join ', ')]; revoke assignments [$($assignmentIds -join ', ')]; " + $(if ($removing) { "delete empty group $($before.groupId)" } else { 'RETAIN UAMI/group, diagnostics and workload grants' })
$verb = if ($WhatIfPreference) { 'Would delete' } else { 'Will delete' }
if ($removing) {
    Write-Host "UAMI assignments ($($before.externalAssignments.Count)) for $($before.principalId):"
    foreach ($assignment in $before.externalAssignments) {
        Write-Information -InformationAction Continue "  $verb $($assignment.id) | role=$($assignment.roleDefinitionId) | scope=$($assignment.scope)"
    }
    Write-Host "Parent administrator assignments ($($before.parentAssignments.Count)):"
    foreach ($assignment in $before.parentAssignments) {
        Write-Information -InformationAction Continue "  $verb $($assignment.id) | principal=$($assignment.principalId) | role=$($assignment.roleDefinitionId)"
    }
    Write-Host "Owned resources ($($resourceIds.Count)):"
    foreach ($id in $resourceIds) { Write-Information -InformationAction Continue "  $verb $id" }
    Write-Information -InformationAction Continue "Dedicated group: $verb $($before.groupId) | only once it is empty. Shared Arc resources and private exports are excluded."
} else {
    Write-Information -InformationAction Continue "Paid parent ($($resourceIds.Count)):"
    foreach ($id in $resourceIds) { Write-Information -InformationAction Continue "  $verb $id | this stops the per-hour agent charge" }
    $keptIdentity = if ($before.identity) { "the identity $($before.identityId)" } else { 'the identity (none found)' }
    Write-Information -InformationAction Continue "Kept: $keptIdentity, the SRE group, diagnostics and workload grants. Nothing else is touched."
}
Write-Verbose $target
Write-Information "Time limit: $TimeoutSeconds seconds." -InformationAction Continue
Write-Host 'Deleting the agent deletes its memory notes with it. To keep them, run Export-SreAgentFiles.ps1 -Source Notes -OutputPath <a folder outside the repository> first (docs/it-remembers.md).'
if (-not $PSCmdlet.ShouldProcess($target, "$DesiredState SRE; parent deletion loses native history/memory")) { return }
$clock = [Diagnostics.Stopwatch]::StartNew()
function Assert-RemainingScope {
    $current = Get-SreLifecycleInventory @inventoryParameters
    if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Lifecycle observation deadline reached. Inspect readiness; do not blindly repeat deletion.' }
    if (-not $removing) {
        if ($null -ne $before.identity -and $null -eq $current.identity) { throw 'Retained UAMI disappeared; stop immediately.' }
        return
    }
    $currentAssignments = @(@($current.externalAssignments) + @($current.parentAssignments) | ForEach-Object { $_.id } | Sort-Object -Unique)
    $currentResources = @($current.removableResources) + @($current.resources | Where-Object id -EQ $current.identityId | ForEach-Object { $_.id })
    # Disappearance may be parent cascade or a previously accepted deletion, never an extra delete target.
    if (@($currentResources | Where-Object { $_ -notin $resourceIds }).Count -or
        @($currentAssignments | Where-Object { $_ -notin $assignmentIds }).Count) { throw 'Lifecycle scope drifted since preview. Stop and obtain a fresh preview.' }
}
foreach ($id in @($assignmentIds)) {
    Assert-RemainingScope
    $current = Get-SreLifecycleInventory @inventoryParameters
    if ($id -notin @(@($current.externalAssignments) + @($current.parentAssignments) | ForEach-Object { $_.id })) {
        $assignmentIds = @($assignmentIds | Where-Object { $_ -ne $id })
        continue
    }
    Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('role', 'assignment', 'delete', '--ids', $id) -ReadBack {
        $observed = Get-SreLifecycleInventory @inventoryParameters
        $id -notin @(@($observed.externalAssignments) + @($observed.parentAssignments) | ForEach-Object { $_.id })
    }.GetNewClosure() | Out-Null
    do {
        $observed = Get-SreLifecycleInventory @inventoryParameters
        if ($id -notin @(@($observed.externalAssignments) + @($observed.parentAssignments) | ForEach-Object { $_.id })) { break }
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw "Assignment deletion remains pending for $id. Inspect Removed readiness; do not resubmit blindly." }
        Start-Sleep -Seconds 5
    } while ($true)
    $assignmentIds = @($assignmentIds | Where-Object { $_ -ne $id })
}
foreach ($id in @($resourceIds)) {
    Assert-RemainingScope
    $present = @(Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('resource', 'list', '-g', $SreResourceGroupName, '-o', 'json') | ConvertFrom-Json)
    if ($id -notin @($present | ForEach-Object { $_.id })) { Write-Information -InformationAction Continue "Already gone: $id"; $resourceIds = @($resourceIds | Where-Object { $_ -ne $id }); continue }
    Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('resource', 'delete', '--ids', $id) -ReadBack {
        $left = @(Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('resource', 'list', '-g', $SreResourceGroupName, '-o', 'json') | ConvertFrom-Json)
        $id -notin @($left | ForEach-Object { $_.id })
    }.GetNewClosure() | Out-Null
    do {
        $remaining = @(Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('resource', 'list', '-g', $SreResourceGroupName, '-o', 'json') | ConvertFrom-Json)
        if ($id -notin @($remaining | ForEach-Object { $_.id })) { break }
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw "Deletion remains pending for $id. Inspect readiness, do not resubmit blindly." }
        Start-Sleep -Seconds 5
    } while ($true)
    $resourceIds = @($resourceIds | Where-Object { $_ -ne $id })
}
Assert-RemainingScope
if ($removing) {
    $final = Get-SreLifecycleInventory @inventoryParameters
    if ($final.resources.Count -or $final.externalAssignments.Count -or $final.parentAssignments.Count) { throw 'Removal is incomplete; group deletion refused.' }
    if ($final.groupExists) {
        Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('group', 'delete', '-n', $SreResourceGroupName, '--yes', '--no-wait') -ReadBack {
            -not (Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('group', 'exists', '-n', $SreResourceGroupName, '-o', 'json') | ConvertFrom-Json)
        }.GetNewClosure() | Out-Null
        while ((Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('group', 'exists', '-n', $SreResourceGroupName, '-o', 'json') | ConvertFrom-Json)) {
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Group deletion remains pending. Inspect Removed readiness; do not resubmit blindly.' }
            Start-Sleep -Seconds 5
        }
    }
    Write-Host 'SRE owned resources, grants and dedicated group removed. Verify Removed readiness with the saved principal; shared Arc resources and private exports were not deleted.'
} elseif ($before.identity) {
    Write-Host 'SRE parent absent; UAMI/group, existing diagnostics and workload grants retained. Run Test-SreReadiness.ps1 -DesiredState Hibernated with the saved principal. Review reported drift before Active.'
} else {
    Write-Warning 'Paid parent removed, but UAMI is absent. Hibernated readiness will fail. No identity or diagnostics were created by parking; a new deployment can rebuild missing state.'
}
