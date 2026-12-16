Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')

$script:SreRetryPolicy = @{ maxAttempts = 4; baseDelaySeconds = 2; maxDelaySeconds = 30 }

function Initialize-SreRetryPolicy {
    <#
    .SYNOPSIS
    Sets how often a lifecycle call is retried after a transient network error, and the first backoff delay (it doubles, capped at 30 s).
    #>
    param([ValidateRange(1, 8)][int]$MaxAttempts = 4, [ValidateRange(0, 30)][int]$BaseDelaySeconds = 2)
    $script:SreRetryPolicy = @{ maxAttempts = $MaxAttempts; baseDelaySeconds = $BaseDelaySeconds; maxDelaySeconds = 30 }
}

function Test-SreTransientAzError {
    <#
    .SYNOPSIS
    True when an Azure CLI failure looks like a lost or flaky network, not an answer from Azure. A permission, validation or not-found error is never transient.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    return ($Message -match '(?i)Status_NoNetwork|NoNetwork|server or proxy was not found|ConnectionError|Connection aborted|Connection reset|ConnectionResetError|ProxyError|Failed to establish a new connection|Max retries exceeded|getaddrinfo failed|Name or service not known|Temporary failure in name resolution|Network is unreachable|ConnectTimeout|ReadTimeout|read operation timed out|Connection timed out')
}

function Invoke-SreTransientRetry {
    <#
    .SYNOPSIS
    Runs an action and retries it, with exponential backoff, only when it fails with a transient network error.
    .DESCRIPTION
    A read is replayed freely. A write whose outcome is unknown after a lost connection is never replayed blindly: pass -ReadBack,
    a script block that returns $true when the write already took effect (for a delete, the target is gone). It runs after each
    transient failure and, when it says the write landed, the write is not repeated. Any other error is rethrown unchanged at once.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [Parameter(Mandatory)][string]$What,
        [scriptblock]$ReadBack
    )
    $max = $script:SreRetryPolicy.maxAttempts
    for ($attempt = 1; $attempt -le $max; $attempt++) {
        try { return (& $Action) } catch {
            $failure = $_
            if (-not (Test-SreTransientAzError -Message $failure.Exception.Message)) { throw }
            if ($attempt -ge $max) {
                $unknown = if ($ReadBack) { ' Whether the last request took effect is not known: re-run the same command and it reads the current state first.' } else { '' }
                throw "$What failed after $max attempts on network errors (is the machine online?).$unknown Last error: $($failure.Exception.Message)"
            }
            $delay = [Math]::Min($script:SreRetryPolicy.maxDelaySeconds, $script:SreRetryPolicy.baseDelaySeconds * [Math]::Pow(2, $attempt - 1))
            Write-Warning "Network error during '$What' (attempt $attempt of $max). Retrying in $delay s."
            if ($delay -gt 0) { Start-Sleep -Seconds $delay }
            if ($ReadBack -and (& $ReadBack)) {
                Write-Host "'$What' already took effect before the connection dropped; not repeating it."
                return ''
            }
        }
    }
}

function Invoke-SreAzRetry {
    <#
    .SYNOPSIS
    Invoke-SreAz with the transient-network retry above. Add -ReadBack for a write.
    #>
    param([Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][string]$SubscriptionId, [scriptblock]$ReadBack)
    $what = 'az ' + (($Arguments | Select-Object -First 3) -join ' ')
    # A closure runs in a dynamic module that cannot see this module's imports on PowerShell 7.7, so capture the command itself.
    $az = Get-Command Invoke-SreAz -CommandType Function
    if ($ReadBack) {
        return Invoke-SreTransientRetry -What $what -ReadBack $ReadBack -Action { & $az -SubscriptionId $SubscriptionId -Arguments $Arguments }.GetNewClosure()
    }
    return Invoke-SreTransientRetry -What $what -Action { & $az -SubscriptionId $SubscriptionId -Arguments $Arguments }.GetNewClosure()
}

function Test-SreAzMonitorPlatformGrant {
    param([object]$Assignment, [string]$SubscriptionId, [string]$PrincipalId)
    return (-not [string]::IsNullOrWhiteSpace($PrincipalId) -and
        $Assignment.principalId -ieq $PrincipalId -and
        $Assignment.scope -ieq "/subscriptions/$SubscriptionId" -and
        ($Assignment.roleDefinitionId -split '/')[-1] -ieq '749f88d5-cbae-40b8-bcfc-e573ddc772fa')
}

function Test-SreKnownGrant {
    # A known grant is one a repo script creates on purpose (for example the T12 workload grants), matched by exact scope and role.
    param([object]$Assignment, [object[]]$KnownGrants = @())
    foreach ($grant in @($KnownGrants)) {
        if ($Assignment.scope -ieq $grant.scope -and ($Assignment.roleDefinitionId -split '/')[-1] -ieq $grant.roleId) { return $true }
    }
    return $false
}

function Get-SreArmRoleAssignments {
    param([string]$SubscriptionId, [string]$ScopeId, [string]$PrincipalId)
    $path = "$ScopeId/providers/Microsoft.Authorization/roleAssignments"
    $url = "https://management.azure.com${path}?api-version=2022-04-01"
    if ($PrincipalId) {
        if ($PrincipalId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { throw 'Invalid identity principal ID.' }
        # The documented principal filter includes grants above and below the scope.
        $url += '&$filter=' + [Uri]::EscapeDataString("principalId eq '$PrincipalId'")
    }
    $seen = [Collections.Generic.HashSet[string]]::new()
    do {
        $uri = [Uri]$url
        if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'management.azure.com' -or
            $uri.AbsolutePath -ine $path -or -not $seen.Add($url) -or $seen.Count -gt 20) {
            throw 'Unexpected, repeated or excessive ARM role-assignment pagination. Inspection incomplete.'
        }
        $page = Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments @('rest', '--method', 'get', '--url', $url, '-o', 'json') |
            ConvertFrom-Json -AsHashtable -Depth 100
        if (-not $page.ContainsKey('value') -or $page.value -isnot [array]) { throw 'ARM role-assignment response is incomplete.' }
        foreach ($assignment in $page.value) {
            $expectedPrefix = "$($assignment.properties.scope)/providers/Microsoft.Authorization/roleAssignments/"
            if (-not $assignment.id.StartsWith($expectedPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Role assignment ID does not match its declared scope.' }
            [pscustomobject]@{
                id = $assignment.id; name = $assignment.name
                principalId = $assignment.properties.principalId
                scope = $assignment.properties.scope; roleDefinitionId = $assignment.properties.roleDefinitionId
            }
        }
        $url = $page['nextLink']
    } while ($url)
}

function Get-SreLifecycleInventory {
    param(
        [string]$SubscriptionId, [string]$SreResourceGroupName, [string]$AgentName,
        [string]$ArcResourceGroupName, [string]$InfraResourceGroupName,
        [string]$PreviousIdentityPrincipalId,
        [ValidateSet('Hibernated', 'Removed')][string]$DesiredState = 'Hibernated',
        [string[]]$AdditionalOwnedRoleAssignmentIds = @(),
        [object[]]$KnownGrants = @()
    )
    function Read-AzJson([string[]]$Arguments) {
        Invoke-SreAzRetry -SubscriptionId $SubscriptionId -Arguments ($Arguments + @('-o', 'json')) | ConvertFrom-Json -Depth 100
    }
    $subscriptionScope = "/subscriptions/$SubscriptionId"
    if ($AdditionalOwnedRoleAssignmentIds.Count -and $DesiredState -ne 'Removed') {
        throw 'AdditionalOwnedRoleAssignmentIds applies only to explicit Removed, never Hibernate or Active.'
    }
    foreach ($id in $AdditionalOwnedRoleAssignmentIds) {
        $pattern = '^/subscriptions/' + [regex]::Escape($SubscriptionId) +
            '(/[^/]+)*/providers/Microsoft\.Authorization/roleAssignments/[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
        if ($id -notmatch $pattern) { throw 'Additional owned assignment must be one exact role-assignment ARM ID in the selected subscription, not a role, scope or wildcard.' }
    }
    $groupId = "$subscriptionScope/resourceGroups/$SreResourceGroupName"
    $agentId = "$groupId/providers/Microsoft.App/agents/$AgentName"
    $identityId = "$groupId/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$AgentName-uami"
    $removableIds = @(
        $agentId,
        "$groupId/providers/Microsoft.Insights/components/$AgentName-appi",
        "$groupId/providers/Microsoft.Insights/actionGroups/Application Insights Smart Detection",
        "$groupId/providers/microsoft.alertsmanagement/smartDetectorAlertRules/Failure Anomalies - $AgentName-appi"
    )
    $exists = Read-AzJson @('group', 'exists', '-n', $SreResourceGroupName)
    $resources = @()
    $principalId = $PreviousIdentityPrincipalId
    $identity = $null
    $parentAssignments = @()
    $drift = [Collections.Generic.List[string]]::new()
    if ($exists) {
        $resources = @(Read-AzJson @('resource', 'list', '-g', $SreResourceGroupName))
        $unexpected = @($resources | Where-Object { $_.id -notin ($removableIds + $identityId) })
        if ($unexpected.Count) { $drift.Add("Unexpected resources in SRE group: $($unexpected.id -join ', ')") }
        if (@($resources | Where-Object id -EQ $identityId).Count) {
            $identity = Read-AzJson @('identity', 'show', '--ids', $identityId)
            if ($identity.id -ine $identityId -or $identity.principalId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { throw 'Live SRE identity could not be verified.' }
            if ($principalId -and $principalId -ne $identity.principalId) { throw 'Previous principal differs from retained live identity; stop and inspect separately.' }
            $principalId = $identity.principalId
        }
        $groupAssignments = @(Get-SreArmRoleAssignments -SubscriptionId $SubscriptionId -ScopeId $groupId)
        $parentAssignments = @($groupAssignments | Where-Object { $_.scope -ieq $agentId -or $_.scope.StartsWith("$agentId/", [StringComparison]::OrdinalIgnoreCase) })
        $parentAssignmentIds = @($parentAssignments | ForEach-Object { $_.id })
        if (@($groupAssignments | Where-Object {
            ($_.scope -ieq $groupId -or $_.scope.StartsWith("$groupId/", [StringComparison]::OrdinalIgnoreCase)) -and $_.id -notin $parentAssignmentIds -and
            -not ($_.id -in $AdditionalOwnedRoleAssignmentIds -and $principalId -and $_.principalId -ieq $principalId)
        }).Count) { $drift.Add('Unexpected SRE-group scoped grants. Full group removal requires separate ownership reconciliation.') }
        if (@($parentAssignments | Where-Object { $_.scope -ine $agentId -or ($_.roleDefinitionId -split '/')[-1] -ne 'e79298df-d852-4c6d-84f9-5d13249d1e55' }).Count -or $parentAssignments.Count -gt 1) {
            $drift.Add('Unexpected parent-scoped grants. Reconcile before Active or Removed.')
        }
    }
    $externalAssignments = @()
    if ($principalId) {
        $owned = @(Get-SreArmRoleAssignments -SubscriptionId $SubscriptionId -ScopeId $subscriptionScope -PrincipalId $principalId)
        if (@($owned | Where-Object principalId -NE $principalId).Count) { throw 'ARM principal-filter response contains another principal; inspection is incomplete.' }
        $scopes = @("$subscriptionScope/resourceGroups/$ArcResourceGroupName", "$subscriptionScope/resourceGroups/$InfraResourceGroupName")
        $roles = @('73c42c96-874c-492b-b04d-ab87d138a893', '92aaf0da-9dab-42b6-94a3-d43ce8d16293', 'acdd72a7-3385-48ef-bd42-f606fba81ae7', 'b24988ac-6180-42a0-ab88-20f7382dd24c')
        $platformGrants = @($owned | Where-Object { Test-SreAzMonitorPlatformGrant $_ $SubscriptionId $principalId })
        if ($platformGrants.Count -gt 1) { $drift.Add('Duplicate Azure Monitor platform grants. Reconcile before Active or Removed.') }
        $unexpectedAssignments = @($owned | Where-Object {
            -not (Test-SreAzMonitorPlatformGrant $_ $SubscriptionId $principalId) -and
            -not (Test-SreKnownGrant $_ $KnownGrants) -and
            ($_.scope -notin $scopes -or ($_.roleDefinitionId -split '/')[-1] -notin $roles) -and
            $_.id -notin $AdditionalOwnedRoleAssignmentIds
        })
        if ($unexpectedAssignments.Count) {
            $details = @($unexpectedAssignments | ForEach-Object { "$($_.id) [role=$($_.roleDefinitionId), scope=$($_.scope)]" })
            $drift.Add("Unexpected identity-owned scope or role: $($details -join '; '). Reconcile ownership or explicitly list exact known assignment IDs for Removed.")
        }
        $externalAssignments = @($owned | Sort-Object id -Unique)
    }
    if ($DesiredState -eq 'Removed' -and $drift.Count) { throw ($drift -join ' ') }
    [pscustomobject]@{
        groupExists = $exists; groupId = $groupId; agentId = $agentId; identityId = $identityId
        expectedResources = @($removableIds + $identityId)
        identity = $identity; principalId = $principalId; resources = $resources
        removableResources = @($removableIds | Where-Object { $_ -in @($resources | ForEach-Object { $_.id }) })
        externalAssignments = $externalAssignments; parentAssignments = $parentAssignments
        drift = @($drift.ToArray())
    }
}

Export-ModuleMember -Function Initialize-SreRetryPolicy, Test-SreTransientAzError, Invoke-SreTransientRetry, Invoke-SreAzRetry, Get-SreArmRoleAssignments, Get-SreLifecycleInventory, Test-SreAzMonitorPlatformGrant, Test-SreKnownGrant
