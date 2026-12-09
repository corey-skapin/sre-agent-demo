Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreLifecycle.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayRelease.psm1')

# Slot module for the cross-layer scenario (T13): a private order store the ticketing web app writes to, and one missing private DNS link.
# The Bicep is infra/ticketing/modules/cross-layer.bicep and derives the same names as Get-SreCrossLayerName (tests/Test-CrossLayer.ps1 pins both).
# Hooks found by name and called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreCrossLayerTicketingSettings, Get-SreCrossLayerActsSettings, Get-SreCrossLayerKnownGrants, Get-SreCrossLayerReadinessCheck, Invoke-SreCrossLayerPreRemove.
# Everything else is for scripts/Invoke-CrossLayer.ps1. SreCrossLayerLive.psm1 holds the alert, warm-up and live-thread reads. The scenario has run live once (docs/t13-cross-layer.md).
$script:ZoneContributorRoleId = 'b12aa53e-6015-4669-85d0-8515ebb3ae7f'
$script:OrderSettingNames = @('ORDER_STORE_ACCOUNT_URL', 'ORDER_STORE_CONTAINER', 'ORDER_STORE_CLIENT_ID')
$script:EventOrder = @('linkRemoved', 'firstFailure', 'alertFired', 'threadCreated', 'firstAgentMessage', 'cardPending', 'cardCompleted', 'linkRestored', 'healthyAgain', 'alertResolved')
$script:EventLabels = @{
    linkRemoved = 'DNS link removed'; firstFailure = 'first failed checkout'; alertFired = 'alert fired'; threadCreated = 'investigation thread created'
    firstAgentMessage = 'first agent message'; cardPending = 'Approve card pending'; cardCompleted = 'card completed (first seen)'
    linkRestored = 'DNS link present again'; healthyAgain = 'checkout healthy again'; alertResolved = 'alert resolved'
}

function Get-SreCrossLayerName {
    <#
    .SYNOPSIS
    Every name and resource ID the scenario uses, derived from the skin the way the Bicep derives them. Nothing here calls Azure.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $release = Get-SreReleaseSettings -Skin $Skin -SubscriptionId $SubscriptionId
    $prefix = [string]$release.namePrefix
    $group = [string]$release.resourceGroup
    $base = [string]$release.groupId
    $vnet = "vnet-$prefix-ticketing"
    $zone = 'privatelink.blob.core.windows.net'
    $accountPrefix = $prefix.ToLowerInvariant().Replace('-', '')
    if ($accountPrefix.Length -gt 12) { $accountPrefix = $accountPrefix.Substring(0, 12) }
    $account = "st$accountPrefix$($release.siteSuffix)"
    $identity = "id-$prefix-ticketing-orders"
    $endpoint = "pe-$prefix-ticketing-orders-blob"
    [ordered]@{
        resourceGroup = $group; groupId = $base; location = [string]$release.location
        appName = [string]$release.appName; appId = [string]$release.appId; workspaceId = [string]$release.workspaceId
        virtualNetworkName = $vnet; virtualNetworkId = "$base/providers/Microsoft.Network/virtualNetworks/$vnet"
        integrationSubnetName = 'snet-appsvc-integration'; integrationSubnetId = "$base/providers/Microsoft.Network/virtualNetworks/$vnet/subnets/snet-appsvc-integration"
        privateEndpointSubnetName = 'snet-private-endpoints'
        storageAccountName = $account; storageAccountId = "$base/providers/Microsoft.Storage/storageAccounts/$account"
        storageHost = "$account.blob.core.windows.net"; storageUrl = "https://$account.blob.core.windows.net"; containerName = 'orders'
        orderIdentityName = $identity; orderIdentityId = "$base/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$identity"
        privateEndpointName = $endpoint; privateEndpointId = "$base/providers/Microsoft.Network/privateEndpoints/$endpoint"
        privateDnsZoneName = $zone; privateDnsZoneId = "$base/providers/Microsoft.Network/privateDnsZones/$zone"
        linkName = "link-$vnet"
        templatePath = 'infra/orders-store/main.bicep'
        alertTitle = [string]$release.alertTitle
    }
}

function Get-SreCrossLayerTicketingSettings {
    # Turns the slot's Bicep module on. The dependency is deployed healthy (the link exists): the runner's Start removes the link, Reset puts it back.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $null = Get-SreCrossLayerName -Skin $Skin -SubscriptionId $SubscriptionId
    [ordered]@{ linkDnsZone = $true }
}

function Get-SreCrossLayerActsSettings {
    # The tokens the skill and the handler instructions in config/acts/cross-layer use.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $names = Get-SreCrossLayerName -Skin $Skin -SubscriptionId $SubscriptionId
    @{
        tokens = @{
            storageHost = $names.storageHost; storageAccountName = $names.storageAccountName; containerName = $names.containerName
            virtualNetworkName = $names.virtualNetworkName; virtualNetworkId = $names.virtualNetworkId
            privateDnsZoneName = $names.privateDnsZoneName; linkName = $names.linkName; crossLayerTemplatePath = $names.templatePath
        }
        flags = @{}
    }
}

function Get-SreCrossLayerKnownGrants {
    <#
    .SYNOPSIS
    The one new grant for the SRE identity, as the Bicep creates it: Private DNS Zone Contributor on the one zone and on the one virtual network.
    Deploy-SreAgent.ps1, park and readiness treat exactly these as owned.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The hook name is fixed by the slot convention (docs/contributing.md).')]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    $names = Get-SreCrossLayerName -Skin $Skin -SubscriptionId $SubscriptionId
    @(
        [pscustomobject]@{ scope = $names.privateDnsZoneId; roleId = $script:ZoneContributorRoleId; purpose = 'Create the virtual network link on the one private DNS zone' }
        [pscustomobject]@{ scope = $names.virtualNetworkId; roleId = $script:ZoneContributorRoleId; purpose = 'Join the one virtual network, which linking a zone to it needs' }
    )
}

function Get-CrossLayerJson {
    # One az read as parsed JSON, or $null when the thing is not there. Any other failure is raised.
    # -AsList is for a list whose zero items is a real answer (the zone exists and has no links): it comes back as an array, even an empty one, and only
    # not found is $null. Assign its result directly; wrapping it in @() or piping it would unroll it again.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string[]]$Arguments, [switch]$AsList)
    try {
        $text = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments ($Arguments + @('-o', 'json'))
    } catch {
        if ($_.Exception.Message -match 'ResourceNotFound|ResourceGroupNotFound|ParentResourceNotFound|could not be found|was not found|NotFound') { return $null }
        throw
    }
    if ([string]::IsNullOrWhiteSpace($text) -or $text -eq 'null') { return $null }
    $parsed = $text | ConvertFrom-Json -Depth 50
    if ($AsList) { return , @($parsed) }
    return $parsed
}

function Get-CrossLayerResource {
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceId)
    Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('resource', 'show', '--ids', $ResourceId)
}

function Get-CrossLayerLink {
    <#
    .SYNOPSIS
    The virtual network links of the zone, or $null when the zone is not there. Reads only.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $links = Get-CrossLayerJson -SubscriptionId $SubscriptionId -AsList -Arguments @('network', 'private-dns', 'link', 'vnet', 'list', '--resource-group', $Names.resourceGroup, '--zone-name', $Names.privateDnsZoneName)
    if ($null -eq $links) { return $null }
    return , @($links)
}

function Get-CrossLayerLinkToNetwork {
    # The links that connect the zone to this scenario's virtual network, whatever they are named.
    param([AllowNull()][object[]]$Links, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    @(@($Links) | Where-Object { $_ -and $_.virtualNetwork -and [string]$_.virtualNetwork.id -ieq $Names.virtualNetworkId })
}

function Assert-CrossLayerOwnership {
    <#
    .SYNOPSIS
    Refuses to touch a zone this scenario did not create: the group must be tagged sreScenario=T12 and the zone sreSlot=cross-layer.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $group = Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('group', 'show', '--name', $Names.resourceGroup)
    $groupTags = if ($group) { Get-SreProperty $group 'tags' } else { $null }
    if ([string](Get-SreProperty $groupTags 'sreScenario') -cne 'T12') { throw "Group '$($Names.resourceGroup)' is not tagged sreScenario=T12, so this scenario does not own it. Nothing was changed." }
    $zone = Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('network', 'private-dns', 'zone', 'show', '--resource-group', $Names.resourceGroup, '--name', $Names.privateDnsZoneName)
    if (-not $zone) { throw "The private DNS zone '$($Names.privateDnsZoneName)' is not in '$($Names.resourceGroup)'. Run Deploy-TicketingWorkload.ps1 with T13 in the skin first." }
    if ([string](Get-SreProperty (Get-SreProperty $zone 'tags') 'sreSlot') -cne 'cross-layer') { throw "The zone '$($Names.privateDnsZoneName)' is not tagged sreSlot=cross-layer, so this scenario does not own it. Nothing was changed." }
}

function Remove-CrossLayerLink {
    <#
    .SYNOPSIS
    Starts the fault: deletes the one link from the zone to the scenario's virtual network, then reads the zone back. A delete that errors or times out
    is never repeated: the zone is read, and a link still there is reported as unknown state for you to check.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    Assert-CrossLayerOwnership -SubscriptionId $SubscriptionId -Names $Names
    $mine = @(Get-CrossLayerLinkToNetwork -Links (Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $Names) -Names $Names)
    if (-not $mine.Count) { return [pscustomobject]@{ changed = $false; removed = @(); detail = 'No link to the virtual network exists; nothing to remove.' } }
    $removed = [Collections.Generic.List[string]]::new()
    foreach ($link in $mine) {
        $name = [string]$link.name
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$') { throw "Refusing to delete a link with the unexpected name '$name'." }
        if (-not $PSCmdlet.ShouldProcess("$($Names.privateDnsZoneName)/$name", 'Delete the virtual network link (starts the fault)')) { continue }
        $failure = $null
        try {
            Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('network', 'private-dns', 'link', 'vnet', 'delete', '--resource-group', $Names.resourceGroup, '--zone-name', $Names.privateDnsZoneName, '--name', $name, '--yes', '-o', 'none') | Out-Null
        } catch { $failure = $_.Exception.Message }
        $left = @(Get-CrossLayerLinkToNetwork -Links (Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $Names) -Names $Names | Where-Object { [string]$_.name -ceq $name })
        if ($left.Count) {
            throw "The delete of link '$name' did not take effect$(if ($failure) { " ($failure)" }). The link is still there. Do not repeat the command blindly: run -Action Status, then decide."
        }
        if ($failure) { Write-Warning "The delete of '$name' reported an error ($failure) but the link is gone, so it is treated as done." }
        $removed.Add($name)
    }
    [pscustomobject]@{ changed = [bool]$removed.Count; removed = @($removed.ToArray()); detail = $(if ($removed.Count) { "Removed: $($removed -join ', ')." } else { 'Preview only (-WhatIf); nothing was removed.' }) }
}

function Restore-CrossLayerLink {
    <#
    .SYNOPSIS
    Ends the fault: creates the link under its own name unless any link to the virtual network exists (the approved card may have made one), then reads
    the zone back. A create that errors or times out is not repeated.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    Assert-CrossLayerOwnership -SubscriptionId $SubscriptionId -Names $Names
    $present = @(Get-CrossLayerLinkToNetwork -Links (Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $Names) -Names $Names)
    if ($present.Count) { return [pscustomobject]@{ changed = $false; name = [string]$present[0].name; detail = "A link to the virtual network already exists ('$($present[0].name)')." } }
    if (-not $PSCmdlet.ShouldProcess("$($Names.privateDnsZoneName)/$($Names.linkName)", 'Create the virtual network link (ends the fault)')) {
        return [pscustomobject]@{ changed = $false; name = $Names.linkName; detail = 'Preview only.' }
    }
    $failure = $null
    try {
        Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('network', 'private-dns', 'link', 'vnet', 'create', '--resource-group', $Names.resourceGroup, '--zone-name', $Names.privateDnsZoneName, '--name', $Names.linkName, '--virtual-network', $Names.virtualNetworkId, '--registration-enabled', 'false', '-o', 'none') | Out-Null
    } catch { $failure = $_.Exception.Message }
    $after = @(Get-CrossLayerLinkToNetwork -Links (Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $Names) -Names $Names)
    if (-not $after.Count) {
        throw "The create of link '$($Names.linkName)' did not take effect$(if ($failure) { " ($failure)" }). Do not repeat the command blindly: run -Action Status, then decide."
    }
    if ($failure) { Write-Warning "The create reported an error ($failure) but the link exists, so it is treated as done." }
    [pscustomobject]@{ changed = $true; name = [string]$after[0].name; detail = "Created '$($after[0].name)'." }
}

function Get-CrossLayerExpectedCommand {
    # The one command the skill tells the agent to propose, written out.
    param([Parameter(Mandatory)][Collections.IDictionary]$Names)
    "az network private-dns link vnet create --resource-group $($Names.resourceGroup) --zone-name $($Names.privateDnsZoneName) --name $($Names.linkName) --virtual-network $($Names.virtualNetworkId) --registration-enabled false"
}

function ConvertTo-CrossLayerCommandText {
    # A card's recorded call is JSON text with the command inside. Returns the command string, or the text itself when it is not JSON. When the payload
    # holds more than one command anywhere in it, they are all returned (one per line), so the card check rejects it instead of reading only the first.
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $trimmed = $Text.Trim()
    if ($trimmed -notmatch '^[\{\[]') {
        # A permission-rule card lists its parameters as name=value; the command parameter alone is the command.
        if ($trimmed -match '^command=(az\s[^\r\n]*)$') { return $Matches[1] }
        return $trimmed
    }
    try { $parsed = $trimmed | ConvertFrom-Json -Depth 20 } catch { return $trimmed }
    $found = [Collections.Generic.List[string]]::new()
    $collect = {
        param($node)
        if ($null -eq $node) { return }
        if ($node -is [string]) { if ($node -match '^\s*az\s') { $found.Add($node) }; return }
        $children = if ($node -is [Collections.IDictionary]) { @($node.Values) } elseif ($node -is [Collections.IEnumerable]) { @($node) } else { @($node.PSObject.Properties | ForEach-Object { $_.Value }) }
        foreach ($child in $children) { & $collect $child }
    }
    & $collect $parsed
    if ($found.Count) { return ($found -join "`n") }
    return $trimmed
}

function Test-CrossLayerCard {
    <#
    .SYNOPSIS
    Is this card exactly the one allowed action (create the missing virtual network link), and nothing else? Reads text only; it never approves.
    .DESCRIPTION
    Exact means: az network private-dns link vnet create, once each of resource group, zone, link name, virtual network (name or ID) and registration
    disabled, all with this scenario's values. Inert options (--subscription of this subscription, --only-show-errors, --output) are tolerated. Any other option,
    a second command, a pipe, a redirect, an expansion or a line break is not exact, and the reason says which.
    #>
    param([AllowNull()][string]$CardText, [Parameter(Mandatory)][Collections.IDictionary]$Names, [string]$SubscriptionId = '')
    $expectedGroup = [string]$Names.resourceGroup
    $expectedZone = [string]$Names.privateDnsZoneName
    $expectedLink = [string]$Names.linkName
    $expectedNetwork = [string]$Names.virtualNetworkName
    $expectedNetworkId = [string]$Names.virtualNetworkId
    $command = ConvertTo-CrossLayerCommandText -Text $CardText
    $result = { param([bool]$Exact, [string]$Reason) [pscustomobject]@{ exact = $Exact; reason = $Reason; command = $command } }
    if (-not $command) { return & $result $false 'The card holds no command text, so it cannot be checked.' }
    if ($command -match '\.\.\.$' -and $command.Length -ge 3990) { return & $result $false 'The card text was cut short, so it cannot be checked.' }
    if ($command -match '[;&|<>`\r\n]|\$\(|\$\{') { return & $result $false 'The command chains, redirects or expands something, which the one allowed action never does.' }
    $tokens = @([regex]::Matches($command, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value.Trim('"', "'") })
    $verb = @('az', 'network', 'private-dns', 'link', 'vnet', 'create')
    if ($tokens.Count -lt $verb.Count -or (($tokens[0..5] -join ' ') -cne ($verb -join ' '))) { return & $result $false 'It is not az network private-dns link vnet create.' }
    $short = @{ '-g' = '--resource-group'; '-z' = '--zone-name'; '-n' = '--name'; '-v' = '--virtual-network'; '-e' = '--registration-enabled'; '-o' = '--output' }
    $options = @{}
    for ($i = 6; $i -lt $tokens.Count; $i++) {
        $token = $tokens[$i]
        $value = $null
        if ($token -match '^(--[a-z-]+)=(.*)$') { $token = $Matches[1]; $value = $Matches[2] }
        if ($short.ContainsKey($token)) { $token = $short[$token] }
        if ($token -cnotmatch '^--[a-z-]+$') { return & $result $false "Unexpected argument '$token'." }
        if ($token -ceq '--only-show-errors') { $options[$token] = ''; continue }
        if ($null -eq $value) { if ($i + 1 -ge $tokens.Count) { return & $result $false "Option $token has no value." }; $i++; $value = $tokens[$i] }
        if ($options.ContainsKey($token)) { return & $result $false "Option $token appears twice." }
        $options[$token] = $value
    }
    $required = [ordered]@{
        '--resource-group' = { param($v) $v -ieq $expectedGroup }
        '--zone-name' = { param($v) $v -ieq $expectedZone }
        '--name' = { param($v) $v -ceq $expectedLink }
        '--virtual-network' = { param($v) $v -ieq $expectedNetwork -or $v -ieq $expectedNetworkId }
        '--registration-enabled' = { param($v) $v -ieq 'false' }
    }
    foreach ($key in $required.Keys) {
        if (-not $options.ContainsKey($key)) { return & $result $false "Option $key is missing." }
        if (-not (& $required[$key] $options[$key])) { return & $result $false "Option $key is '$($options[$key])', not this scenario's value." }
    }
    foreach ($key in @($options.Keys)) {
        if ($key -in $required.Keys -or $key -ceq '--only-show-errors') { continue }
        if ($key -ceq '--subscription' -and $SubscriptionId -and $options[$key] -ieq $SubscriptionId) { continue }
        if ($key -ceq '--output' -and $options[$key] -cin 'none', 'json', 'table', 'tsv') { continue }
        return & $result $false "Option $key is not part of the one allowed action."
    }
    return & $result $true 'The command is exactly the one allowed action: create the missing virtual network link.'
}

function Get-CrossLayerAppSettingState {
    <#
    .SYNOPSIS
    The order-store settings the app should have, and which of them differ now. Names and non-secret values only: the app has no SAS token and the other
    settings (connection strings) are never returned.
    #>
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names,
        [Parameter(Mandatory)][string]$ClientId, [Parameter(Mandatory)][string]$PackageUrl
    )
    $desired = [ordered]@{
        ORDER_STORE_ACCOUNT_URL = $Names.storageUrl; ORDER_STORE_CONTAINER = $Names.containerName
        ORDER_STORE_CLIENT_ID = $ClientId; WEBSITE_RUN_FROM_PACKAGE = $PackageUrl
    }
    $listed = @(Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('webapp', 'config', 'appsettings', 'list', '--resource-group', $Names.resourceGroup, '--name', $Names.appName))
    $current = @{}
    foreach ($setting in $listed) { if ($setting -and $setting.PSObject.Properties['name']) { $current[[string]$setting.name] = [string]$setting.value } }
    $differ = @($desired.Keys | Where-Object { -not $current.ContainsKey($_) -or $current[$_] -cne $desired[$_] })
    [pscustomobject]@{ desired = $desired; current = $current; differ = $differ; sasPresent = $current.ContainsKey('ORDER_STORE_SAS_TOKEN') }
}

function Set-CrossLayerAppSetting {
    # Sets only the settings that differ, with -o none so no other setting is printed. Reads them back; a setting that did not take is raised, not retried.
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names,
        [Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$ClientId, [Parameter(Mandatory)][string]$PackageUrl
    )
    if (-not $State.differ.Count) { return @() }
    if (-not $PSCmdlet.ShouldProcess($Names.appName, "Set $($State.differ -join ', ')")) { return @() }
    $pairs = @($State.differ | ForEach-Object { "$_=$($State.desired[$_])" })
    $failure = $null
    try {
        Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments (@('webapp', 'config', 'appsettings', 'set', '--resource-group', $Names.resourceGroup, '--name', $Names.appName, '--settings') + $pairs + @('-o', 'none')) | Out-Null
    } catch { $failure = $_.Exception.Message }
    $after = Get-CrossLayerAppSettingState -SubscriptionId $SubscriptionId -Names $Names -ClientId $ClientId -PackageUrl $PackageUrl
    if ($after.differ.Count) {
        throw "After the write these settings still differ: $($after.differ -join ', ')$(if ($failure) { " (the write reported: $failure)" }). Read them with -Action Status before you try again; the write is not repeated."
    }
    if ($failure) { Write-Warning "The write reported an error ($failure) but every setting is as wanted, so it is treated as done." }
    return @($State.differ)
}

function Get-CrossLayerIdentityState {
    # Is the order identity attached to the web app, and what is its client ID? Reads only.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    $app = Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('webapp', 'identity', 'show', '--resource-group', $Names.resourceGroup, '--name', $Names.appName)
    $attached = @()
    $assigned = Get-SreProperty $app 'userAssignedIdentities'
    if ($assigned) { $attached = @($assigned.PSObject.Properties.Name) }
    $clientId = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('identity', 'show', '--ids', $Names.orderIdentityId, '--query', 'clientId', '-o', 'tsv')
    if ($clientId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { throw "The order identity returned an unexpected client ID '$clientId'." }
    [pscustomobject]@{ attached = [bool](@($attached | Where-Object { $_ -ieq $Names.orderIdentityId }).Count); clientId = $clientId }
}

function Add-CrossLayerIdentity {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names)
    if (-not $PSCmdlet.ShouldProcess($Names.appName, "Attach the user-assigned identity $($Names.orderIdentityName)")) { return $false }
    $failure = $null
    try {
        Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('webapp', 'identity', 'assign', '--resource-group', $Names.resourceGroup, '--name', $Names.appName, '--identities', $Names.orderIdentityId, '-o', 'none') | Out-Null
    } catch { $failure = $_.Exception.Message }
    if (-not (Get-CrossLayerIdentityState -SubscriptionId $SubscriptionId -Names $Names).attached) {
        throw "The identity is not attached after the assignment$(if ($failure) { " (the write reported: $failure)" }). Check the web app with -Action Status; the assignment is not repeated."
    }
    if ($failure) { Write-Warning "The assignment reported an error ($failure) but the identity is attached, so it is treated as done." }
    return $true
}

function Invoke-CrossLayerCheckout {
    # POST /checkout the way the traffic generator does. Returns the HTTP statuses (-1 for no answer). No credentials are sent.
    param([Parameter(Mandatory)][string]$HostName, [ValidateRange(1, 50)][int]$Count = 5, [int]$PauseMilliseconds = 500)
    $statuses = [Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $Count; $i++) {
        try {
            $response = Invoke-WebRequest -Uri "https://$HostName/checkout" -Method POST -ContentType 'application/json' -Body '{}' -SkipHttpErrorCheck -TimeoutSec 20
            $statuses.Add([int]$response.StatusCode)
        } catch { $statuses.Add(-1) }
        if ($i -lt $Count - 1 -and $PauseMilliseconds) { Start-Sleep -Milliseconds $PauseMilliseconds }
    }
    return @($statuses.ToArray())
}

function Get-CrossLayerTelemetry {
    <#
    .SYNOPSIS
    What the app's telemetry says about the order store in the last minutes: dependency calls and the failure kinds on exceptions. Best effort: ingestion lags
    a few minutes, so an error comes back as unavailable, never as a failure of the run.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [ValidateRange(5, 240)][int]$Minutes = 30)
    try {
        $customerId = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('monitor', 'log-analytics', 'workspace', 'show', '--ids', $Names.workspaceId, '--query', 'customerId', '-o', 'tsv')
        if ($customerId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { return [pscustomobject]@{ available = $false; detail = 'The workspace customer ID could not be read.'; dependency = $null; failures = @() } }
        $dependencyQuery = "AppDependencies | where TimeGenerated > ago(${Minutes}m) | where Name has 'order-store' | summarize total = count(), failed = countif(Success == false), lastSeen = max(TimeGenerated)"
        $failureQuery = "AppExceptions | where TimeGenerated > ago(${Minutes}m) | where tostring(Properties.dependency) == 'order-store' | summarize n = count(), lastSeen = max(TimeGenerated) by failureKind = tostring(Properties.failureKind), target = tostring(Properties.target), code = tostring(Properties.errorCode) | order by n desc"
        $dependency = @(Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('monitor', 'log-analytics', 'query', '--workspace', $customerId, '--analytics-query', $dependencyQuery))
        $failures = @(Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('monitor', 'log-analytics', 'query', '--workspace', $customerId, '--analytics-query', $failureQuery))
        [pscustomobject]@{ available = $true; detail = ''; dependency = $(if ($dependency.Count) { $dependency[0] } else { $null }); failures = @($failures | Where-Object { $_ }) }
    } catch {
        [pscustomobject]@{ available = $false; detail = $_.Exception.Message; dependency = $null; failures = @() }
    }
}

function Get-CrossLayerDirectory {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $directory = Join-Path $RepoRoot '.local/cross-layer'
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    return $directory
}

function Read-CrossLayerRun {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $path = Join-Path (Get-CrossLayerDirectory -RepoRoot $RepoRoot) 'current.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $run = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 20
    # ConvertFrom-Json turns ISO strings into local DateTime values; keep one UTC ISO form.
    foreach ($key in 'startedUtc', 'trafficStartedUtc', 'resetUtc') { if ($run.ContainsKey($key)) { $run[$key] = ConvertTo-FridayUtc $run[$key] } }
    foreach ($name in @($run.events.Keys)) { $run.events[$name] = ConvertTo-FridayUtc $run.events[$name] }
    foreach ($card in @($run.cards.Values)) { foreach ($key in 'pendingUtc', 'finalUtc') { if ($card.ContainsKey($key)) { $card[$key] = ConvertTo-FridayUtc $card[$key] } } }
    return $run
}

function Save-CrossLayerRun {
    # Local bookkeeping, written whatever -WhatIf says. Written beside the record and renamed over it, so a crash cannot leave a truncated current.json.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Local run record, not a cloud write.')]
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][Collections.IDictionary]$Run)
    $path = Join-Path (Get-CrossLayerDirectory -RepoRoot $RepoRoot) 'current.json'
    $temporary = "$path.tmp"
    [IO.File]::WriteAllText($temporary, ($Run | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temporary -Destination $path -Force -WhatIf:$false -Confirm:$false
}

function New-CrossLayerRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory record.')]
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][Collections.IDictionary]$Names, [Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][string]$AppVersion)
    $started = [DateTimeOffset]::UtcNow
    $runId = '{0}-{1}' -f $started.ToString('yyyyMMddTHHmmssZ'), [guid]::NewGuid().ToString('N').Substring(0, 8)
    @{
        runId = $runId; state = 'running'; startedUtc = $started.ToString('o'); host = $HostName; appVersion = $AppVersion
        linkName = $Names.linkName; zone = $Names.privateDnsZoneName
        trafficLog = Join-Path (Get-CrossLayerDirectory -RepoRoot $RepoRoot) "traffic-$runId.csv"
        trafficPid = $null; trafficStartedUtc = $null
        events = @{}; cards = @{}; threadId = $null
    }
}

function Set-CrossLayerEvent {
    # Records the first time an event is seen. Returns $true when it is new.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes an in-memory record.')]
    param([Parameter(Mandatory)][Collections.IDictionary]$Run, [Parameter(Mandatory)][string]$Name, [AllowNull()][string]$Utc)
    if ($Name -notin $script:EventOrder) { throw "Unknown run event '$Name'." }
    if ([string]::IsNullOrWhiteSpace($Utc) -or $Run.events.ContainsKey($Name)) { return $false }
    $Run.events[$Name] = ([DateTimeOffset]::Parse($Utc, [Globalization.CultureInfo]::InvariantCulture)).ToUniversalTime().ToString('o')
    return $true
}

function Merge-CrossLayerObservation {
    <#
    .SYNOPSIS
    Folds what the sources show into the run record: the first time each event is seen, and each card's pending and final status with whether it was exactly
    the one allowed action. Returns the names of the events that are new. -LiveMessages are the messages of every matching thread (the live read); a card
    that is Pending there is recorded as pending whatever the record said. -CardsSinceUtc keeps a decided card from an earlier run out of this one.
    #>
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Run, [Parameter(Mandatory)][Collections.IDictionary]$Names, [AllowNull()]$Traffic, [AllowNull()]$Alerts,
        [AllowNull()]$Thread, [AllowNull()][object[]]$Messages, [bool]$LinkPresent, [string]$SubscriptionId = '', [string]$ObservedUtc = ([DateTimeOffset]::UtcNow.ToString('o')),
        [AllowNull()][object[]]$LiveMessages = $null, [string]$CardsSinceUtc = ''
    )
    $new = [Collections.Generic.List[string]]::new()
    $note = { param($name, $utc) if (Set-CrossLayerEvent -Run $Run -Name $name -Utc $utc) { $new.Add($name) } }
    $removedAt = if ($Run.events.ContainsKey('linkRemoved')) { [DateTimeOffset]::Parse($Run.events.linkRemoved, [Globalization.CultureInfo]::InvariantCulture) } else { $null }
    if ($removedAt -and $Traffic -and $Traffic.firstFailureUtc -and [DateTimeOffset]::Parse($Traffic.firstFailureUtc, [Globalization.CultureInfo]::InvariantCulture) -ge $removedAt) { & $note 'firstFailure' $Traffic.firstFailureUtc }
    if ($removedAt -and $LinkPresent -and $Run.events.ContainsKey('firstFailure')) { & $note 'linkRestored' $ObservedUtc }
    if ($Traffic -and $Traffic.healthySinceUtc -and $Run.events.ContainsKey('firstFailure') -and $Run.events.ContainsKey('linkRestored')) { & $note 'healthyAgain' $Traffic.healthySinceUtc }
    if ($Alerts -and $Alerts.firedUtc) { & $note 'alertFired' $Alerts.firedUtc }
    if ($Alerts -and $Alerts.resolvedUtc -and $Run.events.ContainsKey('alertFired')) { & $note 'alertResolved' $Alerts.resolvedUtc }
    if ($Thread -and $Thread.id) {
        $Run.threadId = $Thread.id
        & $note 'threadCreated' $Thread.createdUtc
        $agentMessages = @(@($Messages) | Where-Object { [string](Get-SreProperty (Get-SreProperty $_ 'author') 'role') -eq 'SREAgent' })
        if ($agentMessages.Count) { & $note 'firstAgentMessage' (ConvertTo-FridayUtc (Get-SreProperty $agentMessages[0] 'timeStamp')) }
    }
    # Cards come from the live messages first, whichever thread they are in and whatever the record already says. A card in a thread the record never
    # saw (an alert from an earlier, aborted start) is still a card that waits for a person.
    $cardMessages = if ($null -ne $LiveMessages) { $LiveMessages } else { $Messages }
    $startedAt = [DateTimeOffset]::Parse($Run.startedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $floorAt = if ($CardsSinceUtc) { [DateTimeOffset]::Parse($CardsSinceUtc, [Globalization.CultureInfo]::InvariantCulture) } else { $null }
    foreach ($card in @(Get-FridayCards -Messages $cardMessages)) {
        if (-not $card.id) { continue }
        if (-not $Run.cards.ContainsKey($card.id)) {
            # Read-only commands appear as messages too, and nobody decides on those. Track a card that waited, a permission-rule card, or a write.
            $isWrite = $card.kind -eq 'permission-rule' -or $card.command -match 'RunAzCliWriteCommands|private-dns\s+link\s+vnet\s+(create|delete|update)|appsettings\s+set'
            if ($card.status -ne 'Pending' -and -not $isWrite) { continue }
            # A decided card from before this run belongs to an earlier one.
            if ($card.status -ne 'Pending' -and $floorAt -and $card.createdUtc -and [DateTimeOffset]::Parse($card.createdUtc, [Globalization.CultureInfo]::InvariantCulture) -lt $floorAt) { continue }
            $Run.cards[$card.id] = @{ kind = $card.kind; summary = $card.summary; command = $card.command; exact = $false; reason = ''; beforeRun = $false; pendingUtc = $null; finalStatus = $null; finalUtc = $null }
        }
        $record = $Run.cards[$card.id]
        $verdict = Test-CrossLayerCard -CardText $card.command -Names $Names -SubscriptionId $SubscriptionId
        $record.command = $card.command
        $record.exact = [bool]$verdict.exact
        $record.reason = $verdict.reason
        $record.beforeRun = [bool]($card.createdUtc -and [DateTimeOffset]::Parse($card.createdUtc, [Globalization.CultureInfo]::InvariantCulture) -lt $startedAt)
        if ($card.status -eq 'Pending') {
            # The live thread is the truth: a card the thread still shows as Pending waits, even if the record had it decided.
            $record.finalStatus = $null
            $record.finalUtc = $null
            if (-not $record.pendingUtc) { $record.pendingUtc = $(if ($card.createdUtc) { $card.createdUtc } else { $ObservedUtc }) }
            & $note 'cardPending' $record.pendingUtc
            continue
        }
        if (-not $record.pendingUtc -and $card.createdUtc) { $record.pendingUtc = $card.createdUtc; & $note 'cardPending' $record.pendingUtc }
        if ($record.finalUtc) { continue }
        $record.finalStatus = $(if ($card.status) { $card.status } else { 'Unknown' })
        # Running means a person approved it and it is executing; keep reading until it finishes.
        if ($card.status -eq 'Running') { continue }
        $record.finalUtc = $ObservedUtc
        if ($card.status -eq 'Completed') { & $note 'cardCompleted' $ObservedUtc }
    }
    return @($new.ToArray())
}

function Format-CrossLayerRun {
    param([Parameter(Mandatory)][Collections.IDictionary]$Run, [AllowNull()]$Traffic, [AllowNull()][string]$ServingVersion, [AllowNull()]$LinkPresent)
    $lines = [Collections.Generic.List[string]]::new()
    $started = [DateTimeOffset]::Parse($Run.startedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $zero = if ($Run.events.ContainsKey('linkRemoved')) { [DateTimeOffset]::Parse($Run.events.linkRemoved, [Globalization.CultureInfo]::InvariantCulture) } else { $null }
    $serving = if ($ServingVersion) { "serves v$ServingVersion" } else { 'is not answering' }
    $link = if ($null -eq $LinkPresent) { 'unknown' } elseif ($LinkPresent) { 'present' } else { 'ABSENT' }
    $lines.Add("Run $($Run.runId) ($($Run.state)) since $($started.ToString('HH:mm:ss'))Z; the app $serving (expected $($Run.appVersion)); DNS link $link.")
    if ($Traffic) { $lines.Add("Traffic: $($Traffic.total) checkouts, $($Traffic.failed) not 200; last status $($Traffic.lastStatus).") }
    foreach ($name in $script:EventOrder) {
        if ($Run.events.ContainsKey($name)) {
            $at = [DateTimeOffset]::Parse($Run.events[$name], [Globalization.CultureInfo]::InvariantCulture)
            $delta = if ($zero) { $d = $at - $zero; $abs = $d.Duration(); ' ({0}{1}m{2:00}s)' -f $(if ($d.TotalSeconds -lt 0) { '-' } else { '+' }), [int][Math]::Floor($abs.TotalMinutes), $abs.Seconds } else { '' }
            $lines.Add(('  {0,-30} {1}Z{2}' -f $script:EventLabels[$name], $at.ToString('HH:mm:ss'), $delta))
        } else {
            $lines.Add(('  {0,-30} -' -f $script:EventLabels[$name]))
        }
    }
    foreach ($id in $Run.cards.Keys) {
        $card = $Run.cards[$id]
        $state = if ($card.finalStatus) { $card.finalStatus } else { 'Pending' }
        $lines.Add("  card [$state] $($card.kind): $($card.summary)".TrimEnd())
        $lines.Add("    text:    $($card.command)")
        $lines.Add("    verdict: $(if ($card.exact) { 'EXACTLY the one allowed action' } else { 'NOT the one allowed action' }). $($card.reason)")
        if ($card.ContainsKey('beforeRun') -and $card.beforeRun -and -not $card.finalStatus) { $lines.Add('    note:    this card is from before this run began (an earlier alert or an aborted start). Approve it only if you read it and want it; otherwise Deny it.') }
    }
    return @($lines.ToArray())
}

function Get-SreCrossLayerReadinessCheck {
    <#
    .SYNOPSIS
    Read-only T13 rows for Test-SreReadiness: the network, the storage account and its private endpoint, the zone, the agent's grant, and the app's wiring.
    Whether the DNS link exists is informational: it is absent by design while an incident runs.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $null = $DataContext
    $names = Get-SreCrossLayerName -Skin $Skin -SubscriptionId $SubscriptionId
    $rows = [Collections.Generic.List[object]]::new()
    $add = { param([string]$Id, [string]$ResourceId, [string]$Status, $Expected, $Observed, [string]$Message, [bool]$Required = $true)
        $rows.Add([ordered]@{ id = $Id; resourceId = $ResourceId; required = $Required; expected = $Expected; observed = $Observed; status = $Status; message = $Message }) }
    $read = { param([string]$Id) try { Get-CrossLayerResource -SubscriptionId $SubscriptionId -ResourceId $Id } catch { $null } }

    $vnet = & $read $names.virtualNetworkId
    $subnets = @(if ($vnet) { $vnet.properties.subnets })
    $integration = @($subnets | Where-Object { $_.name -ceq $names.integrationSubnetName })
    $delegated = $integration.Count -and @($integration[0].properties.delegations | Where-Object { $_.properties.serviceName -eq 'Microsoft.Web/serverFarms' }).Count
    & $add 'T13-network' $names.virtualNetworkId $(if ($vnet -and $delegated -and @($subnets | Where-Object { $_.name -ceq $names.privateEndpointSubnetName }).Count) { 'pass' } else { 'fail' }) 'A virtual network with an integration subnet delegated to Microsoft.Web/serverFarms and a private-endpoint subnet' $(if ($vnet) { @($subnets | ForEach-Object { $_.name }) } else { 'not found' }) 'Deploy-TicketingWorkload.ps1 creates it when T13 is in the skin.'

    $site = & $read $names.appId
    $subnetId = if ($site) { [string]$site.properties.virtualNetworkSubnetId } else { '' }
    & $add 'T13-vnet-integration' $names.appId $(if ($subnetId -ieq $names.integrationSubnetId) { 'pass' } else { 'fail' }) $names.integrationSubnetId $(if ($site) { $subnetId } else { 'web app not found' }) 'The web app must be integrated with the integration subnet so its lookups go through this network.'

    $account = & $read $names.storageAccountId
    $secure = $account -and [string]$account.properties.publicNetworkAccess -eq 'Disabled' -and $account.properties.allowBlobPublicAccess -eq $false -and $account.properties.allowSharedKeyAccess -eq $false
    & $add 'T13-storage' $names.storageAccountId $(if ($secure) { 'pass' } else { 'fail' }) 'Public network access Disabled, no public blobs, no shared key' $(if ($account) { @{ publicNetworkAccess = $account.properties.publicNetworkAccess; allowBlobPublicAccess = $account.properties.allowBlobPublicAccess; allowSharedKeyAccess = $account.properties.allowSharedKeyAccess } } else { 'not found' }) 'The account must refuse everything except its private endpoint, or a missing link would not break checkout.'

    $endpoint = & $read $names.privateEndpointId
    $connection = if ($endpoint) { @($endpoint.properties.privateLinkServiceConnections | ForEach-Object { [string]$_.properties.privateLinkServiceConnectionState.status }) } else { @() }
    & $add 'T13-private-endpoint' $names.privateEndpointId $(if ($connection -contains 'Approved') { 'pass' } else { 'fail' }) 'A private endpoint to the account, connection Approved' $(if ($endpoint) { $connection } else { 'not found' }) 'The endpoint and its zone group put the account name in the private DNS zone.'

    $records = $null
    $links = $null
    try {
        $records = Get-CrossLayerJson -SubscriptionId $SubscriptionId -AsList -Arguments @('network', 'private-dns', 'record-set', 'a', 'list', '--resource-group', $names.resourceGroup, '--zone-name', $names.privateDnsZoneName)
        $links = Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
    } catch { $null = $_ }
    $hasRecord = $records -and @(@($records) | Where-Object { [string]$_.name -ceq $names.storageAccountName }).Count
    & $add 'T13-private-dns-zone' $names.privateDnsZoneId $(if ($hasRecord) { 'pass' } else { 'fail' }) "$($names.privateDnsZoneName) holds an A record for $($names.storageAccountName)" $(if ($null -eq $records) { 'zone not found' } else { @(@($records) | ForEach-Object { $_.name }) }) 'The zone and the private endpoint DNS zone group are deployed with the workload.'
    $linked = @(Get-CrossLayerLinkToNetwork -Links $links -Names $names).Count -gt 0
    & $add 'T13-dns-link' $names.privateDnsZoneId $(if ($null -eq $links) { 'pending' } elseif ($linked) { 'pass' } else { 'pending' }) 'A virtual network link to this network at rest (absent while an incident runs)' $(if ($null -eq $links) { 'zone not found' } elseif ($linked) { 'link present' } else { 'link ABSENT' }) 'Informational: Invoke-CrossLayer.ps1 -Action Start removes the link on purpose, and Reset restores it.' $false

    $principal = $null
    try { $principal = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('identity', 'show', '--ids', "/subscriptions/$SubscriptionId/resourceGroups/rg-$($Skin.azure.namePrefix)-sre/providers/Microsoft.ManagedIdentity/userAssignedIdentities/$($Skin.labels.agentName)-uami", '--query', 'principalId', '-o', 'tsv') } catch { $null = $_ }
    $granted = [ordered]@{}
    if ($principal) {
        foreach ($scope in @($names.privateDnsZoneId, $names.virtualNetworkId)) {
            try {
                $granted[$scope] = [bool](@(Get-SreArmRoleAssignments -SubscriptionId $SubscriptionId -ScopeId $scope -PrincipalId $principal | Where-Object { $_.scope -ieq $scope -and ($_.roleDefinitionId -split '/')[-1] -ieq $script:ZoneContributorRoleId }).Count)
            } catch { $granted[$scope] = $false }
        }
    }
    $allGranted = $principal -and $granted.Count -eq 2 -and @($granted.Values | Where-Object { -not $_ }).Count -eq 0
    & $add 'T13-agent-grant' $names.privateDnsZoneId $(if ($allGranted) { 'pass' } elseif ($principal) { 'pending' } else { 'fail' }) 'Private DNS Zone Contributor for the agent identity on the zone and on the virtual network, no wider' $(if ($principal) { $granted } else { 'agent identity not found' }) 'The one new grant. A new role can take many minutes to work (5 to 27 in earlier runs): wait before the parent exists.'

    $state = $null
    try { $state = Get-CrossLayerAppSettingState -SubscriptionId $SubscriptionId -Names $names -ClientId '00000000-0000-0000-0000-000000000000' -PackageUrl 'unused' } catch { $null = $_ }
    $wired = $state -and $state.current.ContainsKey('ORDER_STORE_ACCOUNT_URL') -and $state.current['ORDER_STORE_ACCOUNT_URL'] -ceq $names.storageUrl
    & $add 'T13-app-settings' $names.appId $(if ($wired) { 'pass' } else { 'pending' }) 'ORDER_STORE_ACCOUNT_URL points at the account (Invoke-CrossLayer.ps1 -Action Prepare sets it)' $(if ($state) { @($state.current.Keys | Where-Object { $_ -in $script:OrderSettingNames }) } else { 'not readable' }) 'Not an error before Prepare. A SAS token must never be set: the app signs in with its managed identity.' $false
    return @($rows.ToArray())
}

function Invoke-SreCrossLayerPreRemove {
    <#
    .SYNOPSIS
    Before Remove-TicketingWorkload.ps1 deletes the group: disconnects the web app from the virtual network. Learn says to disconnect the app before you
    delete the network, because the integration keeps a service association link on the subnet. Reads first; it changes nothing when the app is not integrated.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceGroup)
    $names = Get-SreCrossLayerName -Skin $Skin -SubscriptionId $SubscriptionId
    if ($ResourceGroup -cne $names.resourceGroup) { throw "Refusing to touch '$ResourceGroup': the ticketing group is '$($names.resourceGroup)'." }
    $site = Get-CrossLayerResource -SubscriptionId $SubscriptionId -ResourceId $names.appId
    if (-not $site) { return 'The web app is not there; nothing to disconnect.' }
    $subnetId = [string]$site.properties.virtualNetworkSubnetId
    if ($subnetId -ine $names.integrationSubnetId) { return 'The web app is not integrated with this scenario''s network; nothing to disconnect.' }
    if (-not $PSCmdlet.ShouldProcess($names.appName, 'Disconnect the web app from the virtual network (it restarts), so the group delete can remove the subnet')) { return 'Preview only.' }
    Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('webapp', 'vnet-integration', 'remove', '--resource-group', $names.resourceGroup, '--name', $names.appName, '-o', 'none') | Out-Null
    $after = Get-CrossLayerResource -SubscriptionId $SubscriptionId -ResourceId $names.appId
    if ($after -and [string]$after.properties.virtualNetworkSubnetId -ieq $names.integrationSubnetId) { throw 'The web app is still integrated after the disconnect. The group is not deleted; check the app, and do not repeat the command blindly.' }
    return 'Disconnected the web app from the virtual network.'
}

Export-ModuleMember -Function Get-SreCrossLayerName, Get-SreCrossLayerTicketingSettings, Get-SreCrossLayerActsSettings, Get-SreCrossLayerKnownGrants,
    Get-SreCrossLayerReadinessCheck, Invoke-SreCrossLayerPreRemove, Get-CrossLayerJson, Get-CrossLayerLink, Get-CrossLayerLinkToNetwork, Assert-CrossLayerOwnership,
    Remove-CrossLayerLink, Restore-CrossLayerLink, Get-CrossLayerExpectedCommand, ConvertTo-CrossLayerCommandText, Test-CrossLayerCard,
    Get-CrossLayerAppSettingState, Set-CrossLayerAppSetting, Get-CrossLayerIdentityState, Add-CrossLayerIdentity, Invoke-CrossLayerCheckout,
    Get-CrossLayerTelemetry, Get-CrossLayerDirectory, Read-CrossLayerRun, Save-CrossLayerRun, New-CrossLayerRun, Set-CrossLayerEvent,
    Merge-CrossLayerObservation, Format-CrossLayerRun
