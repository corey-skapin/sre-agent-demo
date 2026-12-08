#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$principal = '00000000-0000-0000-0000-000000000003'
$base = "/subscriptions/$subscription"
$group = "$base/resourceGroups/rg-arc-demo-sre"
$agent = "$group/providers/Microsoft.App/agents/sre-arc-demo"
$identityId = "$group/providers/Microsoft.ManagedIdentity/userAssignedIdentities/sre-arc-demo-uami"
$hibernate = Join-Path $root 'scripts\Hibernate-SreAgent.ps1'
$remove = Join-Path $root 'scripts\Remove-SreAgent.ps1'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Lifecycle assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match $Pattern) $_.Exception.Message; return }
    throw "Expected lifecycle failure: $Pattern"
}
function Reset-Fixture {
    $global:AzCalls.Clear()
    $global:LifecycleState = @{
        groupExists = $true; denyDelete = $false; denyRead = $false; drift = $false; pages = $false; restReads = 0; badNextLink = $false
        staleParentGrant = $false; pendingDelete = $false; pendingGroupDelete = $false; deleteCount = 0; failSecondDelete = $false
        identity = @{ id = $identityId; name = 'sre-arc-demo-uami'; principalId = $principal }
        resources = @(
            @{ id = $agent; name = 'sre-arc-demo'; type = 'Microsoft.App/agents' },
            @{ id = $identityId; name = 'sre-arc-demo-uami'; type = 'Microsoft.ManagedIdentity/userAssignedIdentities' },
            @{ id = "$group/providers/Microsoft.Insights/components/sre-arc-demo-appi"; name = 'sre-arc-demo-appi'; type = 'Microsoft.Insights/components' },
            @{ id = "$group/providers/Microsoft.Insights/actionGroups/Application Insights Smart Detection"; name = 'Application Insights Smart Detection'; type = 'Microsoft.Insights/actionGroups' }
        )
        assignments = @()
    }
    foreach ($rg in @('rg-arc-demo', 'rg-arc-demo-infra')) {
        foreach ($role in @('92aaf0da-9dab-42b6-94a3-d43ce8d16293', 'acdd72a7-3385-48ef-bd42-f606fba81ae7', 'b24988ac-6180-42a0-ab88-20f7382dd24c')) {
            $scope = "$base/resourceGroups/$rg"
            $global:LifecycleState.assignments += @{ id = "$scope/providers/Microsoft.Authorization/roleAssignments/$rg-$role"; name = "$rg-$role"; properties = @{ principalId = $principal; scope = $scope; roleDefinitionId = "/roles/$role" } }
        }
    }
    $global:LifecycleState.assignments += @{ id = "$agent/providers/Microsoft.Authorization/roleAssignments/deployer"; name = 'deployer'; properties = @{ principalId = '00000000-0000-0000-0000-000000000004'; scope = $agent; roleDefinitionId = '/roles/e79298df-d852-4c6d-84f9-5d13249d1e55' } }
}
try {
    Reset-Fixture
    $global:AzResponder = {
        $command = $args -join ' '
        $state = $global:LifecycleState
        if ($command -like 'account show*') { return '{"id":"00000000-0000-0000-0000-000000000001","tenantId":"00000000-0000-0000-0000-000000000002","state":"Enabled","user":{"type":"user"}}' }
        if ($command -like 'group exists*') { return ($state.groupExists | ConvertTo-Json) }
        if ($command -like 'resource list*') {
            if ($state.drift -and $state.restReads -ge 2) { $state.resources += @{ id = '/unexpected'; name = 'unexpected'; type = 'Microsoft.Storage/storageAccounts' }; $state.drift = $false }
            return ConvertTo-Json -InputObject @($state.resources) -Depth 30
        }
        if ($command -like 'identity show*') { return $state.identity | ConvertTo-Json }
        if ($command -like 'role assignment list*') {
            $listScope = $args[[Array]::IndexOf($args, '--scope') + 1]
            return ConvertTo-Json -InputObject @($state.assignments | Where-Object { $_.properties.scope -eq $listScope } | ForEach-Object {
                @{ id = $_.id; principalId = $_.properties.principalId; roleDefinitionId = $_.properties.roleDefinitionId; scope = $_.properties.scope }
            }) -Depth 10
        }
        if ($command -like 'resource show*') { return @{ id = $agent } | ConvertTo-Json }
        if ($command -like 'rest --method get*') {
            if ($state.denyRead) { $global:LASTEXITCODE = 13; return '' }
            $state.restReads++
            $uri = $args[[Array]::IndexOf($args, '--url') + 1]
            if ($uri -match '/resourceGroups/rg-arc-demo-sre/providers/Microsoft.Authorization/roleAssignments') {
                $items = @($state.assignments | Where-Object { $_.properties.scope -eq $group -or $_.properties.scope.StartsWith("$group/") })
            } else {
                $items = @($state.assignments | Where-Object { $_.properties.principalId -eq $state.identity.principalId })
            }
            if ($state.pages -and $uri -notmatch 'page=2' -and $items.Count -gt 1) {
                return @{ value = @($items[0]); nextLink = $(if ($state.badNextLink) { 'https://example.invalid/steal' } else { "$uri&page=2" }) } | ConvertTo-Json -Depth 30
            }
            if ($uri -match 'page=2') { $items = @($items | Select-Object -Skip 1) }
            return @{ value = $items } | ConvertTo-Json -Depth 30
        }
        if ($command -like 'role assignment delete*' -or $command -like 'resource delete*') {
            $state.deleteCount++
            if ($state.failSecondDelete -and $state.deleteCount -eq 2) { $global:LASTEXITCODE = 13; return '' }
            if ($state.denyDelete) { $global:LASTEXITCODE = 13; return '' }
            $id = $args[[Array]::IndexOf($args, '--ids') + 1]
            if ($state.pendingDelete) { return '' }
            $state.assignments = @($state.assignments | Where-Object id -NE $id)
            if ($id -eq $agent -and -not $state.staleParentGrant) {
                $state.assignments = @($state.assignments | Where-Object { $_.properties.scope -ne $agent })
            }
            $state.resources = @($state.resources | Where-Object id -NE $id)
            return ''
        }
        if ($command -like 'group delete*') {
            if ($state.resources.Count) { throw 'Mock refused group deletion with resources still present.' }
            if (-not $state.pendingGroupDelete) { $state.groupExists = $false }
            return ''
        }
        throw "Unexpected mocked lifecycle call: $command"
    }
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -WhatIf
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete|account set|get-access-token' }).Count -eq 0) 'WhatIf makes no mutations or service/token calls'
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check ($global:LifecycleState.resources.Count -eq 3 -and $agent -notin $global:LifecycleState.resources.id) 'Parking retains UAMI and both diagnostics'
    Check ($global:LifecycleState.identity.principalId -eq $principal -and $global:LifecycleState.groupExists) 'Group and principal remain unchanged'
    Check ($global:LifecycleState.assignments.Count -eq 6) 'All six free workload grants retained; parent deployer grant follows parent lifetime'
    Check (@($global:AzCalls | Where-Object { $_ -like 'role assignment delete*' }).Count -eq 0) 'Hibernate never explicitly revokes IAM'
    Check (@($global:AzCalls | Where-Object { $_ -like 'resource delete*' }).Count -eq 1) 'Only paid parent deleted'
    Check (@($global:AzCalls | Where-Object { $_ -like 'group delete*' -or $_ -like 'identity delete*' }).Count -eq 0) 'Normal parking never deletes group or identity'
    $report = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
    Check ($report.status -eq 'pass') "Retained-state Hibernated passes: $($report.checks | ConvertTo-Json -Compress -Depth 20)"
    Check (@($report.checks | Where-Object { $_.id -eq 'retained-diagnostics' -and $_.status -eq 'pass' }).Count -eq 1) 'Readiness reports retained diagnostics'
    $global:AzCalls.Clear()
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Repeated parked invocation makes zero writes'
    $platformGrant = @{ id = "$base/providers/Microsoft.Authorization/roleAssignments/platform"; name = 'platform'; properties = @{ principalId = $principal; scope = $base; roleDefinitionId = '/roles/749f88d5-cbae-40b8-bcfc-e573ddc772fa' } }
    $global:LifecycleState.assignments += $platformGrant
    $platformParked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
    Check ($platformParked.status -eq 'pass' -and @($platformParked.checks | Where-Object { $_.id -eq 'retained-platform-grant' -and $_.status -eq 'pass' }).Count -eq 1) 'Exact platform grant remains accepted with no live parent'
    Check (@($platformParked.checks | Where-Object { $_.id -in @('retained-workload-grants','retained-state-drift') -and $_.status -eq 'pass' }).Count -eq 2) 'Known subscription prerequisite is not reported as workload-grant excess or lifecycle drift'
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0 -and $global:LifecycleState.assignments.Count -eq 7) 'Already parked platform grant is retained with zero IAM or resource writes'
    $duplicatePlatform = $platformGrant.Clone()
    $duplicatePlatform.id = "$base/providers/Microsoft.Authorization/roleAssignments/duplicate-platform"
    $duplicatePlatform.name = 'duplicate-platform'
    $global:LifecycleState.assignments += $duplicatePlatform
    $duplicateParked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
    Check ($duplicateParked.status -eq 'pass' -and @($duplicateParked.checks | Where-Object { $_.id -eq 'retained-platform-grant' -and $_.status -eq 'fail' -and -not $_.required }).Count -eq 1) 'Duplicate grants are surfaced without confusing a parked cost-state with Active readiness'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Duplicate Azure Monitor'
    Reset-Fixture
    $global:LifecycleState.assignments += $platformGrant
    & $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf
    Check ($global:LifecycleState.assignments.Count -eq 8 -and @($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Removed preview retains all seven UAMI grants plus parent admin'
    $removeText = (& $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf 6>&1 | Out-String)
    $parkText = (& $hibernate -SubscriptionId $subscription -TenantId $tenant -WhatIf 6>&1 | Out-String)
    Check ($removeText -match 'Time limit: 1200 seconds' -and $parkText -match 'Time limit: 300 seconds') 'A Removed run without -TimeoutSeconds allows 1200 seconds, a park still 300'
    & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'Full Removed deletes the exact subscription prerequisite together with six workload grants and parent admin'
    Reset-Fixture
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId '00000000-0000-0000-0000-000000000099' -Confirm:$false } 'differs'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Mismatched saved principal fails before mutation'
    Reset-Fixture
    $global:LifecycleState.resources += @{ id = "$group/providers/Microsoft.Storage/storageAccounts/unowned"; name = 'unowned'; type = 'Microsoft.Storage/storageAccounts' }
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check ($agent -notin $global:LifecycleState.resources.id -and @($global:LifecycleState.resources | Where-Object name -EQ unowned).Count -eq 1) 'Unknown resource is not deleted and does not block parking the known parent'
    $drifted = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated
    Check ($drifted.status -eq 'pass' -and @($drifted.checks | Where-Object { $_.id -eq 'retained-state-drift' -and $_.status -eq 'fail' -and -not $_.required }).Count -eq 1) 'Parking reports unrelated drift without falsely certifying wake configuration'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected resources'
    Reset-Fixture
    $global:LifecycleState.assignments[0].properties.roleDefinitionId = '/roles/unknown'
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check ($global:LifecycleState.assignments[0].properties.roleDefinitionId -eq '/roles/unknown') 'Unexpected IAM is retained during parking'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected identity-owned'
    Reset-Fixture
    $extraId = "$base/providers/Microsoft.Authorization/roleAssignments/00000000-0000-0000-0000-000000000005"
    $extra = @{ id = $extraId; name = '00000000-0000-0000-0000-000000000005'; properties = @{ principalId = $principal; scope = $base; roleDefinitionId = '/roles/00000000-0000-0000-0000-000000000006' } }
    $global:LifecycleState.assignments += $extra
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf } 'Unexpected identity-owned'
    & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $extraId -WhatIf
    Check ($global:LifecycleState.assignments.Count -eq 8 -and @($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Exact known-extra allow-list is read-only during WhatIf'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds "$base/providers/Microsoft.Authorization/roleAssignments/*" -WhatIf } 'exact role-assignment'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds ($extraId.Replace($subscription, $tenant)) -WhatIf } 'selected subscription'
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $extraId -WhatIf } 'only to explicit Removed'
    & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $extraId -Confirm:$false
    Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'The exact extra you listed is removed with the owned assignments'
    Reset-Fixture
    $groupExtraId = "$group/providers/Microsoft.Authorization/roleAssignments/00000000-0000-0000-0000-000000000005"
    $groupExtra = @{ id = $groupExtraId; name = '00000000-0000-0000-0000-000000000005'; properties = @{ principalId = $principal; scope = $group; roleDefinitionId = '/roles/00000000-0000-0000-0000-000000000006' } }
    $global:LifecycleState.assignments += $groupExtra
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf } 'Unexpected SRE-group'
    & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $groupExtraId -WhatIf
    Check ($global:LifecycleState.assignments.Count -eq 8 -and @($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Exact UAMI extra at the SRE group is eligible only through its explicit ID'
    $global:LifecycleState.assignments[-1].properties.principalId = $tenant
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $groupExtraId -WhatIf } 'Unexpected SRE-group'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Allow-list cannot adopt another principal at the same group scope'
    Reset-Fixture
    $global:LifecycleState.assignments[-1].properties.roleDefinitionId = '/roles/unowned-parent-role'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -AdditionalOwnedRoleAssignmentIds $extraId -WhatIf } 'Unexpected parent-scoped'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'UAMI allow-list never exempts parent or group permissions'
    Reset-Fixture
    $global:LifecycleState.assignments[0].properties.scope += '/providers/Microsoft.Compute/virtualMachines/unexpected'
    $global:LifecycleState.assignments[0].id = "$($global:LifecycleState.assignments[0].properties.scope)/providers/Microsoft.Authorization/roleAssignments/unknown"
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected identity-owned'
    Reset-Fixture
    $global:LifecycleState.assignments[-1].properties.roleDefinitionId = '/roles/unowned-parent-role'
    $global:LifecycleState.staleParentGrant = $true
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected parent-scoped'
    Reset-Fixture
    $global:LifecycleState.denyDelete = $true
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'failed \(13\)'
    Check (@($global:AzCalls | Where-Object { $_ -like 'role assignment delete*' }).Count -eq 0 -and
        @($global:AzCalls | Where-Object { $_ -like 'resource delete*' }).Count -eq 1) 'Denied mutation stops without retry or IAM change'
    Reset-Fixture
    $global:LifecycleState.drift = $true
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected resources'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Concurrent unknown resource blocks Removed before first write'
    Reset-Fixture
    $global:LifecycleState.pages = $true
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check ($global:LifecycleState.assignments.Count -eq 6) 'Paginated principal lookup retains every free grant'
    & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'Explicit Removed deletes known assignments, diagnostics, identity and empty group'
    $removed = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Removed -PreviousIdentityPrincipalId $principal
    Check ($removed.status -eq 'pass') 'Removed independently verifies absent group and saved-principal external grants'
    $global:AzCalls.Clear()
    & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Repeated Removed makes no mutations'
    $noSavedPrincipal = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Removed
    Check ($noSavedPrincipal.status -eq 'pending') 'Removed never guesses external principal after identity deletion'
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'live or saved identity principal'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Absent group without saved principal cannot trigger unverified cleanup'
    Reset-Fixture
    $global:LifecycleState.pages = $true; $global:LifecycleState.badNextLink = $true
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'pagination'
    Check (@($global:AzCalls | Where-Object { $_ -match 'example.invalid| delete' }).Count -eq 0) 'Untrusted pagination target is never requested and blocks writes'
    Reset-Fixture
    $global:LifecycleState.assignments[0].id = "$base/resourceGroups/elsewhere/providers/Microsoft.Authorization/roleAssignments/wrong-scope"
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'ID does not match'
    Reset-Fixture
    $global:LifecycleState.resources = @($global:LifecycleState.resources | Where-Object id -NE $identityId)
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check ($agent -notin @($global:LifecycleState.resources | ForEach-Object { $_.id })) 'Missing identity does not strand the known paid parent'
    Reset-Fixture
    $global:LifecycleState.resources = @($global:LifecycleState.resources | Where-Object id -EQ $identityId)
    $global:LifecycleState.assignments = @($global:LifecycleState.assignments | Where-Object { $_.properties.scope -eq $agent })
    $partial = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated
    Check ($partial.status -eq 'pass' -and @($partial.checks | Where-Object { $_.id -eq 'parent-scope-grants' -and $_.status -eq 'pending' -and -not $_.required }).Count -eq 1) 'Stale free parent grant is a wake diagnostic, not a cost-state blocker'
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check ($global:LifecycleState.assignments.Count -eq 1 -and $global:LifecycleState.resources.Count -eq 1) 'Old UAMI-only state is idempotent; parking does not recreate diagnostics or revoke free entries'
    Reset-Fixture
    $global:LifecycleState.resources = @($global:LifecycleState.resources | Where-Object id -NE $identityId)
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    $missingIdentity = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
    Check ($global:LifecycleState.resources.Count -eq 2 -and $missingIdentity.status -eq 'fail') 'Parking never creates missing identity or destroys retained diagnostics'
    Reset-Fixture
    $global:LifecycleState.denyRead = $true
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'failed \(13\)'
    $denied = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Removed -PreviousIdentityPrincipalId $principal
    Check ($denied.status -eq 'fail') 'Read denial is never interpreted as absent or non-required drift'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Denied inspection blocks all writes'
    Reset-Fixture
    $preview = (& $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf -Verbose 4>&1 | Out-String)
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Removed WhatIf is read-only including empty-group deletion'
    Check ($preview.Contains($identityId)) 'Removed preview includes the retained UAMI target even under inherited WhatIf'
    $global:LifecycleState.failSecondDelete = $true
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'failed \(13\)'
    Check ($global:LifecycleState.resources.Count -eq 4 -and $global:LifecycleState.assignments.Count -eq 6) 'Partial removal stops immediately at denial before resource deletion'
    $global:LifecycleState.failSecondDelete = $false
    & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'Explicit retry converges from partial accepted removals without resurrecting state'
    Reset-Fixture
    $global:LifecycleState.pendingDelete = $true
    Throws { & $hibernate -SubscriptionId $subscription -TenantId $tenant -TimeoutSeconds 1 -Confirm:$false } 'pending'
    Check (@($global:AzCalls | Where-Object { $_ -like 'resource delete*' }).Count -eq 1) 'Pending deletion is observed, never blindly resubmitted'
    Reset-Fixture
    $global:LifecycleState.pendingDelete = $true
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -TimeoutSeconds 1 -Confirm:$false } 'Assignment deletion remains pending'
    Check (@($global:AzCalls | Where-Object { $_ -like 'role assignment delete*' }).Count -eq 1) 'Pending assignment removal is read back rather than retried'
    Reset-Fixture
    $global:LifecycleState.resources = @()
    $global:LifecycleState.assignments = @()
    $global:LifecycleState.pendingGroupDelete = $true
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -TimeoutSeconds 1 -Confirm:$false } 'Group deletion remains pending'
    Check (@($global:AzCalls | Where-Object { $_ -like 'group delete*' }).Count -eq 1) 'Pending empty-group deletion is not resubmitted'
    Reset-Fixture
    $global:LifecycleState.resources = @($global:LifecycleState.resources | Where-Object id -EQ $identityId)
    $global:LifecycleState.assignments = @()
    $legacyParked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
    Check ($legacyParked.status -eq 'pass' -and @($legacyParked.checks | Where-Object { $_.id -eq 'retained-workload-grants' -and $_.status -eq 'pending' -and -not $_.required }).Count -eq 1) 'Legacy UAMI-only parking passes cost checks and honestly reports missing wake grants'
    & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check (-not $global:LifecycleState.groupExists) 'Removed directly converges old parked state without recreating diagnostics/grants'
    Reset-Fixture
    $global:LifecycleState.groupExists = $false
    $global:LifecycleState.resources = @()
    $global:LifecycleState.assignments = @($global:LifecycleState.assignments | Where-Object { $_.properties.principalId -eq $principal })
    & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false
    Check ($global:LifecycleState.assignments.Count -eq 0 -and @($global:AzCalls | Where-Object { $_ -like 'resource delete*' -or $_ -like 'group delete*' }).Count -eq 0) 'Already absent group still cleans exact orphaned workload grants using saved principal'
    Reset-Fixture
    $global:LifecycleState.assignments += @{ id = "$group/providers/Microsoft.Authorization/roleAssignments/unowned"; name = 'unowned'; properties = @{ principalId = '00000000-0000-0000-0000-000000000099'; scope = $group; roleDefinitionId = '/roles/acdd72a7-3385-48ef-bd42-f606fba81ae7' } }
    Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -Confirm:$false } 'Unexpected SRE-group scoped grants'
    Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'Removed never erases unowned group-scoped IAM through broad group deletion'
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    Check (@($global:LifecycleState.assignments | Where-Object name -EQ unowned).Count -eq 1) 'Unrelated group IAM is retained and does not block known-parent parking'
    Reset-Fixture
    $global:LifecycleState.assignments[0].properties.scope = $base
    $global:LifecycleState.assignments[0].properties.roleDefinitionId = '/roles/b24988ac-6180-42a0-ab88-20f7382dd24c'
    $global:LifecycleState.assignments[0].id = "$base/providers/Microsoft.Authorization/roleAssignments/legacy-contributor"
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    $excessParked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated
    Check ($excessParked.status -eq 'pass' -and @($excessParked.checks | Where-Object { $_.id -eq 'retained-workload-grants' -and $_.status -eq 'fail' -and -not $_.required }).Count -eq 1) 'Legacy broad standing grant is reported as wake failure but not a cost-parking failure'
    Reset-Fixture
    & $hibernate -SubscriptionId $subscription -TenantId $tenant -Confirm:$false
    $wake = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Active
    Check ($wake.status -eq 'fail' -and $wake.checks[0].id -eq 'parent' -and @($wake.checks | Where-Object id -EQ 'inspection-error').Count -eq 0) 'Active readiness on a parked estate reports the absent parent, not an inspection crash'
    Check (@($wake.checks | Where-Object { $_.id -match '^rbac-' -and $_.status -eq 'pass' }).Count -eq 2) 'Active readiness on a parked estate still verifies the retained workload grants'
    # T12: the one grant its workload Bicep gives the identity is owned by this repo; without T12 the same grant is unknown.
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $root 'scripts\lib\DemoSkin.psm1') -Force
    Import-Module (Join-Path $root 'scripts\lib\SreRelease.psm1') -Force
    $t12Skin = New-TestT12SkinFile -Root $root
    try {
        $t12Settings = Get-SreReleaseSettings -Skin (Get-DemoSkin -Path $t12Skin -RepoRoot $root) -SubscriptionId $subscription
        $siteGrantName = '00000000-0000-0000-0000-000000000007'
        Reset-Fixture
        $global:LifecycleState.assignments += @{ id = "$($t12Settings.appId)/providers/Microsoft.Authorization/roleAssignments/$siteGrantName"; name = $siteGrantName
            properties = @{ principalId = $principal; scope = $t12Settings.appId; roleDefinitionId = '/roles/de139f84-1756-47ae-9be6-808fbbe84772' } }
        & $hibernate -SubscriptionId $subscription -TenantId $tenant -SkinPath $t12Skin -Confirm:$false
        Check ($agent -notin $global:LifecycleState.resources.id -and @($global:LifecycleState.assignments | Where-Object name -EQ $siteGrantName).Count -eq 1 -and @($global:AzCalls | Where-Object { $_ -like 'role assignment delete*' }).Count -eq 0) 'T12: parking deletes only the paid parent and keeps the web app grant'
        $t12Parked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal -SkinPath $t12Skin
        Check ($t12Parked.status -eq 'pass' -and @($t12Parked.checks | Where-Object { $_.id -in @('retained-state-drift', 'retained-workload-grants') -and $_.status -eq 'pass' }).Count -eq 2) 'T12: the web app grant is an expected retained grant, not drift or excess'
        $plainParked = Get-SreReadinessReport -SubscriptionId $subscription -TenantId $tenant -DesiredState Hibernated -PreviousIdentityPrincipalId $principal
        Check (@($plainParked.checks | Where-Object { $_.id -in @('retained-state-drift', 'retained-workload-grants') -and $_.status -eq 'fail' }).Count -eq 2) 'Without T12 the same grant is reported as unexpected'
        Throws { & $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf } 'Unexpected identity-owned'
        $global:AzCalls.Clear()
        & $remove -SubscriptionId $subscription -TenantId $tenant -SkinPath $t12Skin -WhatIf
        Check (@($global:AzCalls | Where-Object { $_ -match ' delete' }).Count -eq 0) 'T12: previewing Remove-SreAgent with the T12 skin accepts the known web app grant and changes nothing'
        & $remove -SubscriptionId $subscription -TenantId $tenant -SkinPath $t12Skin -PreviousIdentityPrincipalId $principal -Confirm:$false
        Check (-not $global:LifecycleState.groupExists -and @($global:LifecycleState.assignments).Count -eq 0) 'T12: Remove-SreAgent removes the known web app grant together with the identity'
    } finally { Remove-Item -LiteralPath $t12Skin -Force -ErrorAction SilentlyContinue }
    # A lost network: the az stand-in fails matching calls with the real NoNetwork text. Landed means the request reached Azure but the reply was lost.
    $lifecycleResponder = $global:AzResponder
    $global:NetFault = @{ pattern = ''; from = 1; count = 0; seen = 0; landed = $false; message = 'ERROR: HTTPSConnectionPool: The server or proxy was not found. Status_NoNetwork' }
    $global:AzResponder = {
        $command = $args -join ' '
        $fault = $global:NetFault
        if ($fault.pattern -and $command -like $fault.pattern) {
            $fault.seen++
            if ($fault.seen -ge $fault.from -and $fault.seen -lt ($fault.from + $fault.count)) {
                if ($fault.landed) { & $global:NetFaultInner @args | Out-Null }
                Write-Error $fault.message -ErrorAction Continue
                $global:LASTEXITCODE = 1
                return
            }
        }
        & $global:NetFaultInner @args
    }
    $global:NetFaultInner = $lifecycleResponder
    function Set-NetFault([string]$Pattern, [int]$From = 1, [int]$Count = 1, [bool]$Landed = $false, [string]$Message = 'ERROR: HTTPSConnectionPool: The server or proxy was not found. Status_NoNetwork') {
        $global:NetFault = @{ pattern = $Pattern; from = $From; count = $Count; seen = 0; landed = $Landed; message = $Message }
    }
    function Get-DeleteCount([string]$Pattern) { @($global:AzCalls | Where-Object { $_ -like $Pattern }).Count }
    try {
        Check ((Test-SreTransientAzError 'ERROR: The server or proxy was not found / Status_NoNetwork') -and (Test-SreTransientAzError 'Max retries exceeded with url') -and
            -not (Test-SreTransientAzError 'AuthorizationFailed: the client does not have authorization') -and -not (Test-SreTransientAzError 'ResourceNotFound') -and -not (Test-SreTransientAzError '')) 'Only network errors count as transient; a permission, not-found or empty error never does'

        # Retry succeeds: one NoNetwork on the first assignment delete, the request never reached Azure, so it is read back and repeated once.
        Reset-Fixture
        Set-NetFault -Pattern 'role assignment delete*'
        $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>&1 | Out-String)
        Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'NoNetwork on a role assignment delete is retried and the removal still completes'
        Check ((Get-DeleteCount 'role assignment delete*') -eq 8 -and $log -match "Network error during 'az role assignment delete'") 'The failed delete is repeated exactly once, with a warning that names it'

        # The request landed but the reply was lost: the read-back sees it gone, so it is not sent again.
        Reset-Fixture
        Set-NetFault -Pattern 'role assignment delete*' -Landed $true
        $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>&1 | Out-String)
        Check (-not $global:LifecycleState.groupExists -and (Get-DeleteCount 'role assignment delete*') -eq 7 -and $log -match 'already took effect') 'A delete whose reply was lost is read back and never replayed when it already landed'

        # Resource delete, group delete and a read each lose the network once.
        Reset-Fixture
        Set-NetFault -Pattern 'resource delete*' -From 2
        & $remove -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>$null
        Check (-not $global:LifecycleState.groupExists -and (Get-DeleteCount 'resource delete*') -eq 5) 'NoNetwork on the second resource delete is retried once'
        Reset-Fixture
        Set-NetFault -Pattern 'group delete*'
        & $remove -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>$null
        Check (-not $global:LifecycleState.groupExists -and (Get-DeleteCount 'group delete*') -eq 2) 'NoNetwork on the group delete is retried and the group is removed'
        Reset-Fixture
        Set-NetFault -Pattern 'resource list*' -From 3 -Count 2
        & $hibernate -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>$null
        Check ($agent -notin $global:LifecycleState.resources.id -and $global:LifecycleState.resources.Count -eq 3) 'Parking survives two lost reads in a row and still deletes only the paid parent'
        Reset-Fixture
        Set-NetFault -Pattern 'resource delete*' -Landed $true
        & $hibernate -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>$null
        Check ((Get-DeleteCount 'resource delete*') -eq 1 -and $global:LifecycleState.resources.Count -eq 3) 'Parking does not repeat a parent delete that already landed'

        # A network that stays down stops with a clear message; the same command finishes the job when it is back.
        Reset-Fixture
        Set-NetFault -Pattern 'role assignment delete*' -From 3 -Count 99
        $stopped = $null
        try { & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -MaxRetryAttempts 2 -RetryDelaySeconds 0 -Confirm:$false *>$null } catch { $stopped = $_.Exception.Message }
        Check ($stopped -match 'failed after 2 attempts on network errors' -and $stopped -match 're-run the same command') 'A permanent outage stops with a message that says what happened and what to do'
        Check ($global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 5 -and $global:LifecycleState.resources.Count -eq 4) 'The half-done removal left only what was deleted before the outage'
        Set-NetFault -Pattern ''
        $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -RetryDelaySeconds 0 -Confirm:$false *>&1 | Out-String)
        Check (-not $global:LifecycleState.groupExists -and $global:LifecycleState.assignments.Count -eq 0) 'Re-running after the outage finishes the removal'
        Reset-Fixture
        Set-NetFault -Pattern 'group delete*' -Count 99
        try { & $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -MaxRetryAttempts 2 -RetryDelaySeconds 0 -Confirm:$false *>$null } catch { $stopped = $_.Exception.Message }
        Check ($global:LifecycleState.groupExists -and $global:LifecycleState.resources.Count -eq 0 -and $global:LifecycleState.assignments.Count -eq 0) 'An outage at the last step leaves an empty group'
        Set-NetFault -Pattern ''
        $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -RetryDelaySeconds 0 -Confirm:$false *>&1 | Out-String)
        Check (-not $global:LifecycleState.groupExists -and $log -match 'Already gone \(4 of 4 owned resources\)' -and $log -match 'gone: .*sre-arc-demo-uami') 'A re-run says which owned resources are already gone and removes the empty group'
        $global:AzCalls.Clear()
        $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -PreviousIdentityPrincipalId $principal -Confirm:$false *>&1 | Out-String)
        Check ($log -match 'Already gone: the dedicated group' -and $log -match 'already Removed' -and (Get-DeleteCount '*delete*') -eq 0) 'A second re-run reports the group already gone and changes nothing'

        # A permanent error is not retried.
        Reset-Fixture
        Set-NetFault -Pattern 'role assignment delete*' -Count 99 -Message 'ERROR: (AuthorizationFailed) The client does not have authorization to perform action.'
        $stopped = $null
        $log = ''
        try { $log = (& $remove -SubscriptionId $subscription -TenantId $tenant -RetryDelaySeconds 0 -Confirm:$false *>&1 | Out-String) } catch { $stopped = $_.Exception.Message }
        Check ($stopped -match 'AuthorizationFailed' -and (Get-DeleteCount 'role assignment delete*') -eq 1) 'A permission error stops at once with Azure''s own message and is never retried'
        Check ($global:LifecycleState.groupExists -and $global:LifecycleState.resources.Count -eq 4) 'A permanent error deletes nothing further'

        # -WhatIf lists exactly what would go, and what stays.
        Reset-Fixture
        $global:AzCalls.Clear()
        $removePreview = (& $remove -SubscriptionId $subscription -TenantId $tenant -WhatIf 6>&1 | Out-String)
        $wouldDelete = @([regex]::Matches($removePreview, '(?m)Would delete ([^|\r\n]+?)\s*(?:\||$)') | ForEach-Object { $_.Groups[1].Value })
        $expectedTargets = @($global:LifecycleState.assignments | ForEach-Object { $_.id }) + @($global:LifecycleState.resources | ForEach-Object { $_.id }) + $group
        Check ($wouldDelete.Count -eq $expectedTargets.Count -and @($expectedTargets | Where-Object { $_ -notin $wouldDelete }).Count -eq 0 -and (Get-DeleteCount '*delete*') -eq 0) 'Remove -WhatIf lists every assignment, resource and the group, and deletes nothing'
        $parkPreview = (& $hibernate -SubscriptionId $subscription -TenantId $tenant -WhatIf 6>&1 | Out-String)
        $parkTargets = @([regex]::Matches($parkPreview, '(?m)Would delete ([^|\r\n]+?)\s*(?:\||$)') | ForEach-Object { $_.Groups[1].Value })
        Check ($parkTargets.Count -eq 1 -and $parkTargets[0] -eq $agent -and $parkPreview -match 'Kept: the identity' -and (Get-DeleteCount '*delete*') -eq 0) 'Hibernate -WhatIf lists only the paid parent and says what is kept'
    } finally {
        $global:AzResponder = $lifecycleResponder
        Remove-Variable -Scope Global -Name NetFault, NetFaultInner -ErrorAction SilentlyContinue
    }
    Write-Host "$count lifecycle assertions passed. All cloud calls mocked."
} finally {
    Remove-Variable -Scope Global -Name LifecycleState -ErrorAction SilentlyContinue
}
