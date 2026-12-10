Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')

# The vault, certificate and web app work of the certificate expiry scenario (CERTEXP), for scripts/Invoke-CertExpiry.ps1 and the slot hooks in
# SreCertExpiry.psm1. It takes the names as a parameter and imports nothing of the slot, so the slot module can use it.
# Rules every write here follows: read first and change only what differs, read back afterwards, never replay a write that errored or timed out
# (read the state, then decide), and honour -WhatIf. The test certificate is made locally, imported once and the file deleted straight away; its
# password lives in a SecureString and is never printed, logged or kept (tests/Test-CertExpiryRun.ps1 pins that). Nothing here has run live.

$script:KeyVaultCertificatesOfficerRoleName = 'Key Vault Certificates Officer'

function Format-CertExpiryFailure {
    # An az error on one line, clipped, for a message that says what a write reported.
    param([AllowNull()][string]$Text)
    $clean = ([string]$Text -replace '\s+', ' ').Trim()
    if ($clean.Length -gt 400) { $clean = $clean.Substring(0, 400) + '...' }
    return $clean
}

function Get-CertExpiryJson {
    # One az read as parsed JSON, or $null when the thing is not there. Any other failure is raised. Dates stay strings.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string[]]$Arguments, [switch]$AsList)
    try {
        $text = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments ($Arguments + @('-o', 'json'))
    } catch {
        if ($_.Exception.Message -match 'ResourceNotFound|ResourceGroupNotFound|ParentResourceNotFound|VaultNotFound|CertificateNotFound|could not be found|was not found|NotFound|not found') { return $null }
        throw
    }
    if ([string]::IsNullOrWhiteSpace($text) -or $text -eq 'null') { return $null }
    $parsed = $text | ConvertFrom-Json -Depth 50 -DateKind String
    if ($AsList) { return , @($parsed) }
    return $parsed
}

function Get-CertExpiryResource {
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceId)
    Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('resource', 'show', '--ids', $ResourceId)
}

function Get-CertExpiryVault {
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('keyvault', 'show', '--name', $Names.vaultName, '--resource-group', $Names.resourceGroup)
}

function Get-CertExpiryDeletedVault {
    # The soft-deleted copy of this scenario's vault, or $null. A deleted vault keeps its name reserved until it is purged.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $deleted = Get-CertExpiryJson -SubscriptionId $SubscriptionId -AsList -Arguments @('keyvault', 'list-deleted', '--resource-type', 'vault')
    if ($null -eq $deleted) { return $null }
    $mine = @(@($deleted) | Where-Object { $_ -and [string](Get-SreProperty $_ 'name') -ceq $Names.vaultName })
    if ($mine.Count) { return $mine[0] }
    return $null
}

function Get-CertExpiryDiagnostic {
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('monitor', 'diagnostic-settings', 'show', '--name', $Names.diagnosticName, '--resource', $Names.vaultId)
}

function Assert-CertExpiryOwnership {
    <#
    .SYNOPSIS
    Refuses to touch a vault this scenario did not create: the group must be tagged sreScenario=T12 and the vault sreSlot=cert-expiry. A missing vault is
    not refused here (the caller decides); a vault with other tags is.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [AllowNull()]$Vault)
    $group = Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('group', 'show', '--name', $Names.resourceGroup)
    $groupTags = if ($group) { Get-SreProperty $group 'tags' } else { $null }
    if ([string](Get-SreProperty $groupTags 'sreScenario') -cne 'T12') { throw "Group '$($Names.resourceGroup)' is not tagged sreScenario=T12, so this scenario does not own it. Nothing was changed." }
    if ($Vault -and [string](Get-SreProperty (Get-SreProperty $Vault 'tags') 'sreSlot') -cne 'cert-expiry') { throw "The vault '$($Names.vaultName)' is not tagged sreSlot=cert-expiry, so this scenario does not own it. Nothing was changed." }
}

function Wait-CertExpiryVaultState {
    # Polls (reads only) until -Until returns $true, bounded. Returns $true when it did.
    param([Parameter(Mandatory)][scriptblock]$Until, [int]$TimeoutSeconds = 180, [int]$PollSeconds = 10)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ($true) {
        if (& $Until) { return $true }
        if ([DateTime]::UtcNow -ge $deadline) { return $false }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Remove-CertExpiryVault {
    <#
    .SYNOPSIS
    Deletes the scenario's vault and purges it, then verifies no soft-deleted copy is left (a soft-deleted vault keeps its name reserved). Each write is
    done once: a delete or purge that errors is not repeated; the vault and the deleted list are read, and an unfinished state is raised for you to check.
    Refuses a vault or a deleted copy that does not carry sreSlot=cert-expiry.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [int]$TimeoutSeconds = 180, [int]$PollSeconds = 10)
    $vault = Get-CertExpiryVault -SubscriptionId $SubscriptionId -Names $Names
    $deleted = Get-CertExpiryDeletedVault -SubscriptionId $SubscriptionId -Names $Names
    if (-not $vault -and -not $deleted) { return [pscustomobject]@{ changed = $false; deleted = $false; purged = $false; detail = 'No vault and no soft-deleted copy of it exists; nothing to delete or purge.' } }
    if ($vault) { Assert-CertExpiryOwnership -SubscriptionId $SubscriptionId -Names $Names -Vault $vault }
    $didDelete = $false
    if ($vault) {
        if (-not $PSCmdlet.ShouldProcess($Names.vaultName, 'Delete the vault, then purge it (a group delete alone leaves it soft-deleted and its name reserved)')) {
            return [pscustomobject]@{ changed = $false; deleted = $false; purged = $false; detail = 'Preview only (-WhatIf); the vault was not deleted or purged.' }
        }
        $failure = $null
        try { Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('keyvault', 'delete', '--name', $Names.vaultName, '--resource-group', $Names.resourceGroup, '-o', 'none') | Out-Null } catch { $failure = Format-CertExpiryFailure $_.Exception.Message }
        $gone = Wait-CertExpiryVaultState -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Until { -not (Get-CertExpiryVault -SubscriptionId $SubscriptionId -Names $Names) }
        if (-not $gone) { throw "The vault '$($Names.vaultName)' is still there after the delete$(if ($failure) { " (the delete reported: $failure)" }). Do not repeat the command blindly: read the vault, then decide. The group was not deleted." }
        if ($failure) { Write-Warning "The vault delete reported an error ($failure) but the vault is gone, so it is treated as done." }
        $didDelete = $true
        $appeared = Wait-CertExpiryVaultState -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Until { [bool](Get-CertExpiryDeletedVault -SubscriptionId $SubscriptionId -Names $Names) }
        $deleted = if ($appeared) { Get-CertExpiryDeletedVault -SubscriptionId $SubscriptionId -Names $Names } else { $null }
        if (-not $deleted) { return [pscustomobject]@{ changed = $true; deleted = $true; purged = $false; detail = 'The vault was deleted and no soft-deleted copy is listed, so there is nothing to purge.' } }
    }
    $deletedProperties = Get-SreProperty $deleted 'properties'
    $deletedTags = Get-SreProperty $deletedProperties 'tags'
    if ([string](Get-SreProperty $deletedTags 'sreSlot') -cne 'cert-expiry') { throw "The soft-deleted vault '$($Names.vaultName)' does not carry sreSlot=cert-expiry, so it is not purged. Nothing was purged." }
    $location = [string](Get-SreProperty $deletedProperties 'location')
    if ($location -notmatch '^[A-Za-z][A-Za-z0-9 ]{1,40}$') { throw "The soft-deleted vault returned an unexpected location '$location'. Nothing was purged." }
    if (-not $PSCmdlet.ShouldProcess($Names.vaultName, "Purge the soft-deleted vault in $location (frees its name; cannot be undone)")) {
        return [pscustomobject]@{ changed = $didDelete; deleted = $didDelete; purged = $false; detail = 'Preview only (-WhatIf); the soft-deleted vault was not purged.' }
    }
    $purgeFailure = $null
    try { Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('keyvault', 'purge', '--name', $Names.vaultName, '--location', $location, '-o', 'none') | Out-Null } catch { $purgeFailure = Format-CertExpiryFailure $_.Exception.Message }
    $cleared = Wait-CertExpiryVaultState -TimeoutSeconds $TimeoutSeconds -PollSeconds $PollSeconds -Until { -not (Get-CertExpiryDeletedVault -SubscriptionId $SubscriptionId -Names $Names) }
    if (-not $cleared) { throw "A soft-deleted copy of '$($Names.vaultName)' is still listed after the purge$(if ($purgeFailure) { " (the purge reported: $purgeFailure)" }). Its name stays reserved. Check 'az keyvault list-deleted' and do not repeat the purge blindly. The group was not deleted." }
    if ($purgeFailure) { Write-Warning "The purge reported an error ($purgeFailure) but no soft-deleted copy is listed, so it is treated as done." }
    [pscustomobject]@{ changed = $true; deleted = $didDelete; purged = $true; detail = "Deleted and purged '$($Names.vaultName)'; no soft-deleted copy is listed." }
}

function Get-CertExpiryRoleAssignment {
    <#
    .SYNOPSIS
    Reads back one role assignment for a principal on the vault: is it there, and since when? Reads only. The age is what Learn's "role changes can take
    time to take effect" is measured from; no read-only call proves a token works, so the assignment's age is the evidence (5 to 27 minutes were seen).
    #>
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names,
        [Parameter(Mandatory)][string]$PrincipalId, [Parameter(Mandatory)][string]$RoleId, [string]$NowUtc = ([DateTimeOffset]::UtcNow.ToString('o'))
    )
    if ($PrincipalId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { throw "Unexpected principal ID '$PrincipalId'." }
    $url = "https://management.azure.com$($Names.vaultId)/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" + '&$filter=' + [Uri]::EscapeDataString("principalId eq '$PrincipalId'")
    $page = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('rest', '--method', 'get', '--url', $url, '-o', 'json') | ConvertFrom-Json -Depth 50 -DateKind String
    $now = [DateTimeOffset]::Parse($NowUtc, [Globalization.CultureInfo]::InvariantCulture)
    $mine = @(foreach ($assignment in @(Get-SreProperty $page 'value')) {
        $properties = Get-SreProperty $assignment 'properties'
        $assignedScope = [string](Get-SreProperty $properties 'scope')
        if (([string](Get-SreProperty $properties 'roleDefinitionId') -split '/')[-1] -ine $RoleId) { continue }
        if (-not ($Names.vaultId -ieq $assignedScope -or $Names.vaultId.StartsWith("$assignedScope/", [StringComparison]::OrdinalIgnoreCase))) { continue }
        $created = [string](Get-SreProperty $properties 'createdOn')
        [pscustomobject]@{ scope = $assignedScope; createdUtc = $(if ($created) { [DateTimeOffset]::Parse($created, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime().ToString('o') } else { $null }) }
    })
    if (-not $mine.Count) { return [pscustomobject]@{ present = $false; createdUtc = $null; ageMinutes = $null; scope = $Names.vaultId } }
    $oldest = @($mine | Where-Object { $_.createdUtc } | Sort-Object { [DateTimeOffset]::Parse($_.createdUtc, [Globalization.CultureInfo]::InvariantCulture) } | Select-Object -First 1)
    $age = $null
    if ($oldest.Count) { $age = [Math]::Max(0.0, ($now - [DateTimeOffset]::Parse($oldest[0].createdUtc, [Globalization.CultureInfo]::InvariantCulture)).TotalMinutes) }
    [pscustomobject]@{ present = $true; createdUtc = $(if ($oldest.Count) { $oldest[0].createdUtc } else { $null }); ageMinutes = $age; scope = $Names.vaultId }
}

function Get-CertExpiryWiring {
    <#
    .SYNOPSIS
    How the ticketing web app is wired to the vault: is the dependent identity attached, is it the app's Key Vault reference identity, and does the one
    setting hold the versionless Key Vault reference? Reads only, and reads that one setting, never the others.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $identity = Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('webapp', 'identity', 'show', '--resource-group', $Names.resourceGroup, '--name', $Names.appName)
    $attached = @()
    $assigned = Get-SreProperty $identity 'userAssignedIdentities'
    if ($assigned) { $attached = @($assigned.PSObject.Properties | ForEach-Object { $_.Name }) }
    $referenceIdentity = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('resource', 'show', '--ids', $Names.appId, '--query', 'properties.keyVaultReferenceIdentity', '-o', 'tsv')
    $values = Get-CertExpiryJson -SubscriptionId $SubscriptionId -AsList -Arguments @('webapp', 'config', 'appsettings', 'list', '--resource-group', $Names.resourceGroup, '--name', $Names.appName, '--query', "[?name=='$($Names.dependentSettingName)'].value")
    $value = if ($values -and @($values).Count) { [string]@($values)[0] } else { '' }
    $present = [bool]$value
    $versionless = $present -and $value -ceq $Names.referenceValue
    $pinned = $present -and $value -match '/secrets/[^/)]+/[0-9a-fA-F]{32}'
    $identitySet = [bool]@($attached | Where-Object { $_ -ieq $Names.dependentIdentityId }).Count
    $referenceSet = ([string]$referenceIdentity -ieq $Names.dependentIdentityId)
    [pscustomobject]@{
        identityAttached = $identitySet; referenceIdentitySet = $referenceSet; settingPresent = $present; versionless = $versionless; pinned = [bool]$pinned
        value = $value; ready = ($identitySet -and $referenceSet -and $versionless)
    }
}

function Set-CertExpiryWiring {
    <#
    .SYNOPSIS
    Attaches the dependent identity to the web app, makes it the app's Key Vault reference identity and sets the one versionless Key Vault reference setting.
    Each step is skipped when it is already right, written once and read back; a write that did not take is raised, not repeated. Setting an app setting
    restarts the app, so this is done in Prepare, never during a run.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $state = Get-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $Names
    $done = [Collections.Generic.List[string]]::new()
    $verify = {
        param([string]$What, [scriptblock]$Check, [AllowNull()][string]$Failure)
        $after = Get-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $Names
        if (-not (& $Check $after)) { throw "$What did not take effect$(if ($Failure) { " (the write reported: $Failure)" }). Read the web app with -Action Status before you try again; the write is not repeated." }
        if ($Failure) { Write-Warning "The write for $What reported an error ($Failure) but it is in place, so it is treated as done." }
    }
    if (-not $state.identityAttached) {
        if ($PSCmdlet.ShouldProcess($Names.appName, "Attach the user-assigned identity $($Names.dependentIdentityName)")) {
            $failure = $null
            try { Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('webapp', 'identity', 'assign', '--resource-group', $Names.resourceGroup, '--name', $Names.appName, '--identities', $Names.dependentIdentityId, '-o', 'none') | Out-Null } catch { $failure = Format-CertExpiryFailure $_.Exception.Message }
            & $verify 'Attaching the identity' { param($s) $s.identityAttached } $failure
            $done.Add('identity attached')
        }
    }
    if (-not $state.referenceIdentitySet) {
        if ($PSCmdlet.ShouldProcess($Names.appName, 'Make the dependent identity the app''s Key Vault reference identity')) {
            $failure = $null
            $file = Join-Path ([IO.Path]::GetTempPath()) "cert-expiry-reference-$([guid]::NewGuid().ToString('N')).json"
            try {
                [IO.File]::WriteAllText($file, (@{ properties = @{ keyVaultReferenceIdentity = $Names.dependentIdentityId } } | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
                Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('rest', '--method', 'patch', '--url', "https://management.azure.com$($Names.appId)?api-version=2023-12-01", '--body', "@$file", '-o', 'none') | Out-Null
            } catch { $failure = Format-CertExpiryFailure $_.Exception.Message } finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false }
            & $verify 'Setting the Key Vault reference identity' { param($s) $s.referenceIdentitySet } $failure
            $done.Add('reference identity set')
        }
    }
    if (-not $state.versionless) {
        if ($PSCmdlet.ShouldProcess($Names.appName, "Set $($Names.dependentSettingName) to the versionless Key Vault reference (the app restarts)")) {
            $failure = $null
            try { Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('webapp', 'config', 'appsettings', 'set', '--resource-group', $Names.resourceGroup, '--name', $Names.appName, '--settings', "$($Names.dependentSettingName)=$($Names.referenceValue)", '-o', 'none') | Out-Null } catch { $failure = Format-CertExpiryFailure $_.Exception.Message }
            & $verify 'Setting the Key Vault reference' { param($s) $s.versionless } $failure
            $done.Add('reference setting set')
        }
    }
    return @($done.ToArray())
}

function Test-CertExpiryOperatorAccess {
    <#
    .SYNOPSIS
    Can the signed-in person read and import certificates in the vault? The vault uses RBAC, so the person who deployed it holds no data-plane role until
    one is assigned. Reads only. Returns the command that gives it, with a placeholder for the object ID: nothing here assigns it.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $problem = $null
    try { $null = Get-CertExpiryJson -SubscriptionId $SubscriptionId -AsList -Arguments @('keyvault', 'certificate', 'list', '--vault-name', $Names.vaultName, '--query', '[].name') } catch { $problem = $_.Exception.Message }
    $detail = $(if ($problem) { ($problem -replace '\s+', ' ').Trim() } else { '' })
    # A network block (the vault's public access is off, a firewall, a private link) is not a missing role: the first means no one outside the network can use the data plane.
    $network = [bool]($problem -and $detail -match 'ForbiddenByConnection|ForbiddenByFirewall|ForbiddenByPrivateLink|Public network access is disabled|Client address is not authorized|not allowed by.*(network|firewall)|private endpoint')
    $rbac = [bool]($problem -and -not $network -and $detail -match 'Forbidden|not authorized|Unauthorized|AuthorizationFailed|ForbiddenByRbac')
    [pscustomobject]@{
        ok = -not $problem; network = $network; rbac = $rbac; detail = $detail
        command = "az role assignment create --role `"$script:KeyVaultCertificatesOfficerRoleName`" --assignee-object-id <YOUR_OBJECT_ID> --assignee-principal-type User --scope $($Names.vaultId)"
    }
}

function Resolve-CertExpiryMode {
    <#
    .SYNOPSIS
    Chooses how a run gets its certificate: real (a certificate is imported into the vault and the alert reads the vault's audit log) or synthetic (no certificate
    and no vault data-plane call: the alert reads a constructed row). Reads only. -Requested is certExpiry.mode or the runner's -Mode: real and synthetic are
    taken as given; auto reads the vault's publicNetworkAccess and makes one harmless data-plane read (a certificate list), and chooses real only when the vault
    allows public access and that read got through (or was refused for a missing role, which still proves the network path). A vault whose public access is
    Disabled is synthetic without any data-plane call. The probe tests this machine; the agent's own Azure CLI is not tested from here.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [ValidateSet('auto', 'real', 'synthetic')][string]$Requested = 'auto')
    if ($Requested -cne 'auto') { return [pscustomobject]@{ mode = $Requested; requested = $Requested; publicAccess = 'not read'; reachable = $null; reason = "set by certExpiry.mode (or -Mode) to $Requested; the vault was not probed" } }
    $vault = Get-CertExpiryVault -SubscriptionId $SubscriptionId -Names $Names
    if (-not $vault) { throw "The vault '$($Names.vaultName)' is not there, so the mode cannot be chosen. Run Deploy-TicketingWorkload.ps1 with CERTEXP in the skin." }
    $public = [string](Get-SreProperty (Get-SreProperty $vault 'properties') 'publicNetworkAccess')
    if (-not $public) { $public = 'unknown' }
    if ($public -ieq 'Disabled') {
        # Nothing outside the vault's network can use its data plane, the agent included, so there is nothing to probe and no data-plane call is made.
        $why = "the vault's public network access is Disabled (a tenant policy can force this and ignore a request to enable it), so neither this machine nor the agent's Azure CLI can reach its data plane; no data-plane call was made"
        return [pscustomobject]@{ mode = 'synthetic'; requested = 'auto'; publicAccess = $public; reachable = $false; reason = $why }
    }
    $access = Test-CertExpiryOperatorAccess -SubscriptionId $SubscriptionId -Names $Names
    $reachable = [bool]($access.ok -or $access.rbac)
    if ($reachable) {
        $note = if ($access.rbac) { ' (the read was refused for a missing role, which still proves the network path: give yourself Key Vault Certificates Officer before Start)' } else { '' }
        return [pscustomobject]@{ mode = 'real'; requested = 'auto'; publicAccess = $public; reachable = $true; reason = "the vault allows public access ($public) and this machine reached its data plane$note. The agent's own reach is not tested from here" }
    }
    $why = if ($access.network) { "this machine could not reach the vault's data plane: it was blocked by the network (public access is $public)" } else { "this machine's data-plane read failed ($($access.detail)), so the vault is treated as not reachable; set certExpiry.mode to real to force it" }
    [pscustomobject]@{ mode = 'synthetic'; requested = 'auto'; publicAccess = $public; reachable = $false; reason = $why }
}

function ConvertTo-CertExpiryUtc {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    [DateTimeOffset]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime()
}

function Get-CertExpiryCertificate {
    <#
    .SYNOPSIS
    The certificate's metadata and the metadata of its versions, or $null when there is no such certificate. Every read projects the fields it names with
    --query, so the response never carries the certificate's content (the full show would include its public part), and nothing here can read a secret value.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [string]$NowUtc = ([DateTimeOffset]::UtcNow.ToString('o')))
    $now = [DateTimeOffset]::Parse($NowUtc, [Globalization.CultureInfo]::InvariantCulture)
    $latest = Get-CertExpiryJson -SubscriptionId $SubscriptionId -Arguments @('keyvault', 'certificate', 'show', '--vault-name', $Names.vaultName, '--name', $Names.certificateName,
        '--query', '{id:id, expires:attributes.expires, notBefore:attributes.notBefore, enabled:attributes.enabled, issuer:policy.issuerParameters.name, lifetimeActions:policy.lifetimeActions, subject:policy.x509CertificateProperties.subject}')
    if (-not $latest) { return $null }
    $versions = Get-CertExpiryJson -SubscriptionId $SubscriptionId -AsList -Arguments @('keyvault', 'certificate', 'list-versions', '--vault-name', $Names.vaultName, '--name', $Names.certificateName,
        '--query', '[].{id:id, expires:attributes.expires, created:attributes.created, enabled:attributes.enabled}')
    $list = @(@($versions) | Where-Object { $_ } | ForEach-Object {
        [pscustomobject]@{ version = (([string]$_.id) -split '/')[-1]; expiresUtc = (ConvertTo-CertExpiryUtc ([string]$_.expires)); createdUtc = (ConvertTo-CertExpiryUtc ([string]$_.created)); enabled = $_.enabled }
    } | Sort-Object { $_.createdUtc } -Descending)
    $expires = ConvertTo-CertExpiryUtc ([string]$latest.expires)
    [pscustomobject]@{
        version = (([string]$latest.id) -split '/')[-1]; expiresUtc = $expires
        daysLeft = $(if ($expires) { [int][Math]::Floor(($expires - $now).TotalDays) } else { $null })
        issuer = [string]$latest.issuer; autoRenew = [bool](@(@($latest.lifetimeActions) | Where-Object { $_ }).Count)
        subject = [string]$latest.subject; versions = $list; versionCount = $list.Count
    }
}

function New-CertExpiryPfx {
    <#
    .SYNOPSIS
    Makes a real self-signed certificate with .NET (it works on Windows, Linux and macOS with PowerShell 7) that expires in -DaysToExpiry days, and writes a
    throwaway PFX to -Path under a random password. Returns the path, the validity and the password as a SecureString (printing it shows the type, not the
    text). The subject is obviously fictional. The caller imports the file and deletes it at once (Import-CertExpiryCertificate does both).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one temporary file that the caller deletes; no cloud state.')]
    param(
        [Parameter(Mandatory)][string]$Path, [ValidateRange(1, 825)][int]$DaysToExpiry = 5,
        [ValidatePattern('^CN=[A-Za-z0-9.-]+\.example\.test$')][string]$Subject = 'CN=demo-cert-expiry.example.test'
    )
    $password = [Security.SecureString]::new()
    $bytes = [byte[]]::new(32)
    [Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    foreach ($byte in $bytes) { $password.AppendChar($alphabet[$byte % $alphabet.Length]) }
    $password.MakeReadOnly()
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    $certificate = $null
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new($Subject, $rsa, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false, $false, 0, $true))
        $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([Security.Cryptography.X509Certificates.X509KeyUsageFlags]'DigitalSignature, KeyEncipherment', $true))
        $usage = [Security.Cryptography.OidCollection]::new()
        $null = $usage.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
        $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($usage, $false))
        $san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
        $san.AddDnsName(($Subject -replace '^CN=', ''))
        $request.CertificateExtensions.Add($san.Build())
        $notBefore = [DateTimeOffset]::UtcNow.AddHours(-1)
        $notAfter = [DateTimeOffset]::UtcNow.AddDays($DaysToExpiry)
        $certificate = $request.CreateSelfSigned($notBefore, $notAfter)
        [IO.File]::WriteAllBytes($Path, $certificate.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $password))
        if (-not $IsWindows) { [IO.File]::SetUnixFileMode($Path, [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite) }
        [pscustomobject]@{ Path = $Path; Password = $password; NotBefore = $certificate.NotBefore.ToUniversalTime(); NotAfter = $certificate.NotAfter.ToUniversalTime(); Subject = $Subject }
    } finally {
        if ($certificate) { $certificate.Dispose() }
        $rsa.Dispose()
    }
}

function Invoke-CertExpiryImportCommand {
    # Runs the one az command that carries the PFX password. It does not use Invoke-SreAz, so the arguments never reach an error message, and any output
    # is cleaned of the password before it is used. Returns nothing; throws a message that holds neither the arguments nor the password.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][securestring]$Password)
    $az = Get-Command az -ErrorAction SilentlyContinue
    if (-not $az) { throw 'Azure CLI (az) is required.' }
    $invocation = Get-SreAzInvocation -Command $az
    $plain = [Net.NetworkCredential]::new('', $Password).Password
    $previousInstaller = [Environment]::GetEnvironmentVariable('AZ_INSTALLER', 'Process')
    try {
        if ($invocation.installer) { [Environment]::SetEnvironmentVariable('AZ_INSTALLER', $invocation.installer, 'Process') }
        $prefix = $invocation.prefix
        $output = (& $invocation.command @prefix @Arguments '--password' $plain '--subscription' $SubscriptionId '--only-show-errors' '-o' 'none' 2>&1 | Out-String)
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            $clean = ($output.Replace($plain, '***') -replace '\s+', ' ').Trim()
            if ($clean.Length -gt 600) { $clean = $clean.Substring(0, 600) }
            throw "az keyvault certificate import failed ($exitCode): $clean"
        }
    } finally {
        if ($invocation.installer) { [Environment]::SetEnvironmentVariable('AZ_INSTALLER', $previousInstaller, 'Process') }
        $plain = $null
    }
}

function Import-CertExpiryCertificate {
    <#
    .SYNOPSIS
    Makes a self-signed certificate that expires in -DaysToExpiry days, imports it into the vault as a new version of the scenario's certificate, deletes the
    PFX straight away (overwritten first, also when the import fails) and reads the certificate back. The import is done once: if it errors, the vault is read
    and an unfinished import is raised for you to check, never repeated. Returns metadata only.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [ValidateRange(1, 825)][int]$DaysToExpiry = 5, [string]$Purpose = 'import a certificate version')
    if (-not $PSCmdlet.ShouldProcess($Names.certificateName, "$Purpose (a self-signed certificate that expires in $DaysToExpiry days, imported into $($Names.vaultName))")) { return $null }
    $before = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $Names
    $file = Join-Path ([IO.Path]::GetTempPath()) "cert-expiry-$([guid]::NewGuid().ToString('N')).pfx"
    $failure = $null
    $made = $null
    try {
        $made = New-CertExpiryPfx -Path $file -DaysToExpiry $DaysToExpiry -Subject $Names.certificateSubject
        try {
            Invoke-CertExpiryImportCommand -SubscriptionId $SubscriptionId -Password $made.Password -Arguments @('keyvault', 'certificate', 'import', '--vault-name', $Names.vaultName, '--name', $Names.certificateName, '--file', $file)
        } catch { $failure = Format-CertExpiryFailure $_.Exception.Message }
    } finally {
        if (Test-Path -LiteralPath $file) {
            try { [IO.File]::WriteAllBytes($file, [byte[]]::new(([IO.FileInfo]$file).Length)) } catch { $null = $_ }
            Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false
        }
    }
    $after = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $Names
    $newVersion = $after -and (-not $before -or $after.version -cne $before.version)
    if (-not $newVersion) {
        throw "No new version of '$($Names.certificateName)' is there after the import$(if ($failure) { " (the import reported: $failure)" }). Read it with -Action Status before you try again; the import is not repeated."
    }
    if ($failure) { Write-Warning "The import reported an error ($failure) but a new version is there, so it is treated as done." }
    [pscustomobject]@{
        version = $after.version; expiresUtc = $after.expiresUtc; daysLeft = $after.daysLeft; previousVersion = $(if ($before) { $before.version } else { $null })
        versionCount = $after.versionCount; issuer = $after.issuer; autoRenew = $after.autoRenew
    }
}

Export-ModuleMember -Function Format-CertExpiryFailure, Get-CertExpiryJson, Get-CertExpiryResource, Get-CertExpiryVault, Get-CertExpiryDeletedVault, Get-CertExpiryDiagnostic,
    Assert-CertExpiryOwnership, Remove-CertExpiryVault, Get-CertExpiryRoleAssignment, Get-CertExpiryWiring, Set-CertExpiryWiring,
    Test-CertExpiryOperatorAccess, Resolve-CertExpiryMode, ConvertTo-CertExpiryUtc, Get-CertExpiryCertificate, New-CertExpiryPfx, Import-CertExpiryCertificate
