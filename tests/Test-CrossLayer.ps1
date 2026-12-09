#Requires -Version 7.4
# Offline checks for the cross-layer scenario (T13): the Bicep source, the names, the grants the SRE identity may hold, the agent configuration, the
# approval-card check, the link toggle (a delete or create that errors is never repeated), the runner against a mocked Azure, the readiness rows and the
# order of a removal, and the start race (a fired alert refuses a start, the warm-up) and the live-first card read. Every Azure and web call is mocked and no traffic generator is started. The compiled-template checks are in
# Test-TicketingTemplate.ps1 (CI compiles the Bicep first). Nothing here proves the scenario works: that needs the live window (docs/t13-cross-layer.md).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($module in 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreActs', 'SreSlots', 'SreLifecycle', 'SreDataPlane', 'SreFridayRelease', 'SreCrossLayer', 'SreCrossLayerLive') {
    Import-Module (Join-Path $root "scripts\lib\$module.psm1") -Force
}
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$principal = '00000000-0000-0000-0000-000000000010'
$orderClient = '00000000-0000-0000-0000-000000000011'
$zoneRole = 'b12aa53e-6015-4669-85d0-8515ebb3ae7f'
$githubHost = 'github.com'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Cross-layer assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"; return }
    throw "Cross-layer assertion failed: $Message (nothing was thrown)"
}
# A slot hook call (Get-SreSlot... in shared code) re-imports the slot module into its own scope and takes it out of this one, so import it again.
function Restore-CrossLayerModule { Import-Module (Join-Path $root 'scripts\lib\SreCrossLayer.psm1') -Force; Import-Module (Join-Path $root 'scripts\lib\SreCrossLayerLive.psm1') -Force }
function Read-Lf([string]$RelativePath) { (Get-Content -LiteralPath (Join-Path $root $RelativePath) -Raw) -replace "`r`n", "`n" }
function Write-LfFile([string]$Path, [string]$Text) {
    New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
    [IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"), [Text.UTF8Encoding]::new($false))
}

$temps = [Collections.Generic.List[string]]::new()
$previousAz = Get-Item Function:\az -ErrorAction SilentlyContinue
$previousWeb = Get-Item Function:\Invoke-WebRequest -ErrorAction SilentlyContinue
$previousSleep = Get-Item Function:\Start-Sleep -ErrorAction SilentlyContinue
try {
    $skinPath = New-TestT12SkinFile -Root $root -Scenarios @('T12', 'T13')
    $temps.Add($skinPath)
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
    $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $subscription
    $names = Get-SreCrossLayerName -Skin $skin -SubscriptionId $subscription
    $slot = @(Get-SreSlot | Where-Object Id -CEQ 'cross-layer')[0]

    # --- The slot's files are real, and the catalog says existing -----------------------------------------------------------------
    Check ((Read-Lf 'scripts\Invoke-CrossLayer.ps1') -notmatch 'is not built yet' -and (Read-Lf 'scripts\lib\SreCrossLayer.psm1') -notmatch 'is not built yet' -and (Read-Lf 'docs\t13-cross-layer.md') -notmatch 'Not built yet') 'The runner, the module and the page are not stubs'
    Check ($slot.Built -and (Get-SreScenarioForSwitch -Switch 'T13').status.state -ceq 'existing') 'The catalog says existing'
    $fragment = Read-Lf 'config\runsheet\cross-layer.md'
    Check ($fragment -match 'Invoke-CrossLayer\.ps1 -Action Start' -and $fragment -match 'Approve' -and $fragment.Contains('{{diagram:cross-layer}}')) 'The runsheet fragment has the steps and the Approve click and links the diagram'
    $page = Read-Lf 'docs\t13-cross-layer.md'
    foreach ($heading in 'What you will show', 'What is proven', 'Seen in the live run', 'Not measured', 'The start race', 'The code layer needs the GitHub sign-in', 'New grant') { Check ($page -match [regex]::Escape($heading)) "The page has the section '$heading'" }
    Check ($page -match 'Private DNS Zone Contributor' -and $page -notmatch '\u2014') 'The page names the role of the new grant and uses no em dash'
    Check ($page -match 'It sets no payment setting' -and $page -match 'default v1\.4\.0 checkout is healthy' -and $page -match 'only part of checkout that fails is the order-store write') 'The page says Prepare sets no payment setting and that, with the link missing, the order-store write is what fails'
    Check ($page -match 'Before you show this' -and $page -match 'Prepare at least 20 minutes before you present' -and $page -match 'must say the checkout-failure alert is not Fired' -and $page -match 'Prepare must not fire the alert' -and $fragment -match 'at least 20 minutes before you present' -and $fragment -match 'must say the checkout-failure alert is not Fired') 'The page and the runsheet say to run Prepare 20 minutes ahead and that Status must say the alert is not Fired before Start'
    Check (@(@('scripts\Invoke-CrossLayer.ps1', 'scripts\lib\SreCrossLayer.psm1', 'docs\t13-cross-layer.md', 'tests\Test-CrossLayer.ps1') | Where-Object { (Read-Lf $_) -match ('PAYMENT_GATEWAY_SIM' + 'ULATE') }).Count -eq 0) 'Nothing in the T13 runner, module, page or tests uses the payment flag that v1.4.0 removed'
    foreach ($path in 'config\acts\cross-layer\skills\cross-layer-rca.md', 'config\acts\cross-layer\instructions.txt', 'config\acts\cross-layer\tool-policy.json', 'docs\t13-app-repo-additions\README.md', 'docs\t13-app-repo-additions\infra\orders-store\main.bicep') {
        Check ((Test-Path -LiteralPath (Join-Path $root $path) -PathType Leaf) -and (Read-Lf $path) -notmatch '\u2014') "$path exists and uses no em dash"
    }

    # --- Names: PowerShell and Bicep derive the same ones ---------------------------------------------------------------------------
    $bicep = Read-Lf 'infra\ticketing\modules\cross-layer.bicep'
    Check ($names.virtualNetworkName -ceq 'vnet-arc-demo-ticketing' -and $names.linkName -ceq 'link-vnet-arc-demo-ticketing' -and $names.privateDnsZoneName -ceq 'privatelink.blob.core.windows.net') 'The network, link and zone names follow the prefix'
    Check ($names.storageAccountName -cmatch '^starcdemo[0-9a-f]{8}$' -and $names.storageAccountName.EndsWith($release.siteSuffix) -and $names.storageHost -ceq "$($names.storageAccountName).blob.core.windows.net") 'The storage account name is st, the prefix without hyphens, and the web app suffix'
    $longData = Get-Content -LiteralPath $skinPath -Raw | ConvertFrom-Json -AsHashtable
    $longData.azure.namePrefix = 'a-very-long-prefix'
    $longPath = Join-Path ([IO.Path]::GetTempPath()) "xl-skin-$([guid]::NewGuid()).json"
    $temps.Add($longPath)
    [IO.File]::WriteAllText($longPath, ($longData | ConvertTo-Json -Depth 20))
    $longNames = Get-SreCrossLayerName -Skin (Get-DemoSkin -Path $longPath -RepoRoot $root) -SubscriptionId $subscription
    Check ($longNames.storageAccountName.Length -le 24 -and $longNames.storageAccountName -cmatch '^st[a-z0-9]{10,22}$' -and $longNames.storageAccountName.StartsWith('staverylongpre') -and $longNames.storageAccountName.Length -eq 22) 'A long prefix is cut to 12 characters, so the storage account name stays within 24 lowercase letters and digits'
    foreach ($expression in @(
        "var virtualNetworkName = 'vnet-`${context.namePrefix}-ticketing'", "var linkName = 'link-`${virtualNetworkName}'",
        "var storageAccountName = 'st`${take(toLower(replace(context.namePrefix, '-', '')), 12)}`${context.siteSuffix}'",
        "var orderIdentityName = 'id-`${context.namePrefix}-ticketing-orders'", "var privateEndpointName = 'pe-`${context.namePrefix}-ticketing-orders-blob'",
        "var integrationSubnetName = 'snet-appsvc-integration'", "var privateEndpointSubnetName = 'snet-private-endpoints'",
        "var privateDnsZoneName = 'privatelink.blob.`${environment().suffixes.storage}'")) {
        Check ($bicep.Contains($expression)) "The Bicep derives a name the way the module does: $expression"
    }
    Check ($names.integrationSubnetId -ceq "$($names.virtualNetworkId)/subnets/snet-appsvc-integration" -and $names.groupId -ceq $release.groupId -and $names.appId -ceq $release.appId) 'Resource IDs sit in the ticketing group, under the web app the Friday release uses'

    # --- The Bicep source: what it creates, and the grants ---------------------------------------------------------------------------
    $types = @([regex]::Matches($bicep, "(?m)^resource \w+ '([^']+)@[^']+'") | ForEach-Object { $_.Groups[1].Value })
    Check ($types.Count -eq 16 -and 'Microsoft.Network/privateDnsZones/virtualNetworkLinks' -in $types -and 'Microsoft.Web/sites/networkConfig' -in $types -and 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups' -in $types) 'The module declares 16 resources, including the link, the zone group and the web app integration'
    Check ($bicep -match "resource site 'Microsoft.Web/sites@[^']+' existing") 'The web app is only referenced, so the module never rewrites its settings'
    Check ($bicep -match "resource dnsLink [^\n]*= if \(linkDnsZone\)" -and $bicep -match [regex]::Escape('var linkDnsZone = settings.?linkDnsZone ?? true')) 'The link exists only when linkDnsZone is true, and it defaults to true so the dependency is deployed healthy'
    Check ($bicep -match "publicNetworkAccess: 'Disabled'" -and $bicep -match 'allowSharedKeyAccess: false' -and $bicep -match 'allowBlobPublicAccess: false') 'The storage account has no public network path, no shared key and no public blobs'
    Check ($bicep -match "serviceName: 'Microsoft.Web/serverFarms'" -and $bicep -match 'cidrSubnet\(addressSpace, 26, 0\)') 'The integration subnet is delegated to Microsoft.Web/serverFarms and is a /26'
    $codeOnly = ($bicep -split "`n" | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
    Check ($codeOnly -notmatch 'vnetRouteAllEnabled|outboundVnetRouting|WEBSITE_VNET_ROUTE_ALL|WEBSITE_DNS_SERVER') 'Route all and a custom DNS server are not set: the endpoint address is private, and default DNS uses linked zones'
    Check ($codeOnly -notmatch "name: 'appsettings'|Microsoft\.Web/sites/config") "The module does not write the web app's app settings (that would replace the release package setting)"
    $guids = @([regex]::Matches($bicep, '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b') | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique | Sort-Object)
    Check (($guids -join ',') -ceq 'b12aa53e-6015-4669-85d0-8515ebb3ae7f,ba92f5b4-2d11-453d-a403-e96b0029c9fe') 'The only roles the Bicep names are Private DNS Zone Contributor and Storage Blob Data Contributor: no Owner, Contributor or Network Contributor'
    Check (([regex]::Matches($bicep, "(?m)^resource \w+ 'Microsoft\.Authorization/roleAssignments@")).Count -eq 3 -and $bicep -match 'scope: privateDnsZone' -and $bicep -match 'scope: virtualNetwork' -and $bicep -match 'scope: ordersContainer') 'Three role assignments, scoped to the zone, the virtual network and the one container'
    $appRepoBicep = Read-Lf 'docs\t13-app-repo-additions\infra\orders-store\main.bicep'
    Check ($appRepoBicep -match 'Microsoft.Network/privateDnsZones@' -and $appRepoBicep -match 'privateDnsZoneGroups' -and $appRepoBicep -notmatch 'virtualNetworkLinks' -and $appRepoBicep -notmatch 'b12aa53e' -and $appRepoBicep -notmatch 'agentPrincipalId') 'The copy for the app repository declares the zone and the zone group, no link and no grant for the agent, so the fix is one added resource'

    # --- Hooks ---------------------------------------------------------------------------------------------------------------------------
    $settings = Get-SreCrossLayerTicketingSettings -Skin $skin -SubscriptionId $subscription
    Check ($settings -is [Collections.IDictionary] -and $settings.linkDnsZone -eq $true) 'The ticketing hook turns the module on with the link, so the dependency is deployed healthy'
    $parameters = Get-SreSlotDeploymentParameter -Skin $skin -SubscriptionId $subscription
    Restore-CrossLayerModule
    Check ($parameters.deployCrossLayer -eq $true -and $parameters.crossLayerSettings.linkDnsZone -eq $true -and $parameters.Count -eq 2) 'Deploy-TicketingWorkload.ps1 turns on deployCrossLayer and passes crossLayerSettings'
    $grants = @(Get-SreCrossLayerKnownGrants -Skin $skin -SubscriptionId $subscription)
    Check ($grants.Count -eq 2 -and @($grants | Where-Object { $_.roleId -ne $zoneRole }).Count -eq 0 -and (@($grants.scope) -join ',') -ceq "$($names.privateDnsZoneId),$($names.virtualNetworkId)") 'The known grants are Private DNS Zone Contributor on the one zone and the one virtual network, nothing wider'
    $all = @(Get-SreReleaseGrantsForSkin -Skin $skin -SubscriptionId $subscription)
    Restore-CrossLayerModule
    Check ($all.Count -eq 3 -and @($all | Where-Object { $_.scope -ceq $release.appId }).Count -eq 1) 'Park, wake and readiness know the T12 grant and the two T13 grants'
    Check (@(Get-SreReleaseGrantsForSkin -Skin (Get-TestT12Skin -Root $root) -SubscriptionId $subscription).Count -eq 1) 'A skin without T13 knows only the T12 grant'
    $assignment = { param($scope, $role) [pscustomobject]@{ scope = $scope; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$role" } }
    Check ((Test-SreKnownGrant (& $assignment $names.privateDnsZoneId $zoneRole) $all) -and -not (Test-SreKnownGrant (& $assignment $names.privateDnsZoneId 'b24988ac-6180-42a0-ab88-20f7382dd24c') $all) -and -not (Test-SreKnownGrant (& $assignment $names.groupId $zoneRole) $all)) 'A Contributor grant on the zone, or the role on the whole group, is not a known grant'
    $tokens = (Get-SreCrossLayerActsSettings -Skin $skin -SubscriptionId $subscription).tokens
    Check ($tokens.linkName -ceq $names.linkName -and $tokens.storageHost -ceq $names.storageHost -and $tokens.crossLayerTemplatePath -ceq 'infra/orders-store/main.bicep') 'The acts tokens carry the names the skill needs'

    # --- Agent configuration: a skill, handler instructions and ask/deny rules, nothing else ----------------------------------------
    $acts = Join-Path $root 'config\acts\cross-layer'
    Check ((@(Get-ChildItem -LiteralPath $acts -Recurse -File | ForEach-Object { $_.FullName.Substring($acts.Length + 1) -replace '\\', '/' } | Sort-Object) -join ',') -ceq ((@('README.md', 'instructions.txt', 'skills/cross-layer-rca.md', 'tool-policy.json') | Sort-Object) -join ',')) 'The slot folder holds one skill, the handler fragment, the policy fragment and a README, and no agent, task or script'
    $configuration = Get-SreSlotConfiguration -Skin $skin -SubscriptionId $subscription -ReleaseHandlerName $release.handlerName
    Restore-CrossLayerModule
    $skill = @($configuration.skills | Where-Object name -EQ 'cross-layer-rca')[0]
    Check ($configuration.skills.Count -eq 1 -and $configuration.agents.Count -eq 0 -and $configuration.tasks.Count -eq 0 -and $skill.content -notmatch '\{[A-Za-z]+\}') 'The skill renders with every token filled'
    Check ($skill.content.Contains((Get-CrossLayerExpectedCommand -Names $names)) -and $skill.content -match 'Review mode' -and $skill.content -notmatch '(?i)autonomous') 'The skill tells the agent to propose exactly the one command the card check expects, in Review mode'
    Check ($skill.content -match 'github-issue-followup' -and $skill.content -match 'ORDER_STORE_SAS_TOKEN' -and $skill.content -match 'cannot resolve a name from inside the web app') 'The skill hands the permanent fix to the GitHub follow-up skill, never reads the SAS setting, and says it cannot resolve a name from the app'
    Check ($configuration.instructions['cross-layer'] -match 'replaces steps 2, 5, 6 and 7' -and $configuration.instructions['cross-layer'] -match 'is a restart, not a new release' -and $configuration.instructions['cross-layer'] -match [regex]::Escape($names.storageHost) -and $configuration.instructions['cross-layer'] -notmatch '(?i)autonomous') 'The handler fragment applies only when no release explains the failure'
    $policy = Read-Lf 'config\acts\cross-layer\tool-policy.json' | ConvertFrom-Json -AsHashtable
    Check ((@($policy.Keys | Where-Object { $_ -ne '_comment' }) | Sort-Object) -join ',' -ceq 'ask,deny' -and 'RunAzCliWriteCommands(az network private-dns link vnet create *)' -in $policy.ask) 'The policy fragment has only ask and deny rules, and asks for the one allowed command'
    foreach ($denied in 'az role assignment *', 'az network private-dns link vnet delete *', 'az network private-dns zone *', 'az network private-endpoint *', 'az storage *', 'az network vnet *') {
        Check ("RunAzCliWriteCommands($denied)" -in $policy.deny) "The policy denies $denied"
    }
    Check ($policy.ask.Count -eq 1 -and (@($policy.ask) -join ' ') -notmatch '(?i)github' -and (Read-Lf 'config\t12\tool-policy.json') -match '\*Github\*') 'The fragment adds no GitHub rule: the T12 ask rules stay in force'

    # --- The approval-card check ------------------------------------------------------------------------------------------------------
    $expected = Get-CrossLayerExpectedCommand -Names $names
    $card = { param($text) Test-CrossLayerCard -CardText $text -Names $names -SubscriptionId $subscription }
    Check ((& $card $expected).exact) 'The command the skill asks for is exactly the allowed action'
    Check ((& $card "az network private-dns link vnet create -g $($names.resourceGroup) -z $($names.privateDnsZoneName) -n $($names.linkName) -v $($names.virtualNetworkName) -e false").exact) 'Short options, the network by name and any order are the same action'
    Check ((& $card ('{"name":"RunAzCliWriteCommands","command":"' + $expected + '"}')).exact) 'A card recorded as JSON is read for its command'
    Check ((& $card "command=$expected").exact) 'A permission-rule card lists its command as command=<text>; that is read for its command (found live)'
    Check (-not (& $card "command=$expected; description=x && az group delete --name x").exact) 'A permission-rule card with a second command is still refused'
    Check (-not (& $card "description=x; command=$expected").exact) 'A command parameter after another parameter is not trusted'
    Check ((& $card "$expected --subscription $subscription --only-show-errors -o none").exact) 'Inert options (this subscription, --only-show-errors, --output none) are tolerated'
    foreach ($case in @(
        @{ text = "$expected --tags a=b"; why = 'an extra option' },
        @{ text = $expected.Replace($names.linkName, 'my-own-link'); why = 'another link name' },
        @{ text = $expected.Replace($names.privateDnsZoneName, 'privatelink.file.core.windows.net'); why = 'another zone' },
        @{ text = $expected.Replace('--registration-enabled false', '--registration-enabled true'); why = 'registration enabled' },
        @{ text = "$expected --subscription 00000000-0000-0000-0000-000000000099"; why = 'another subscription' },
        @{ text = "$expected && az group delete --name x"; why = 'a second command' },
        @{ text = "$expected | tee out"; why = 'a pipe' },
        @{ text = $expected.Replace('link vnet create', 'link vnet delete'); why = 'a delete' },
        @{ text = "az role assignment create --assignee x --role Owner --scope $($names.groupId)"; why = 'a role assignment' },
        @{ text = $expected.Replace('--resource-group', '--resource-group x --resource-group'); why = 'a repeated option' },
        @{ text = $expected.Replace(" --name $($names.linkName)", ''); why = 'a missing option' },
        @{ text = ('{"name":"RunAzCliWriteCommands","command":"' + $expected + '","also":"az storage account delete --name x --yes"}'); why = 'a second command in the same JSON payload' },
        @{ text = ('[{"command":"' + $expected + '"},{"command":"az group delete --name x"}]'); why = 'two commands in a list' },
        @{ text = ''; why = 'no text' })) {
        $verdict = & $card $case.text
        Check (-not $verdict.exact -and $verdict.reason) "A card with $($case.why) is not the allowed action, and says why"
    }

    # --- A mocked Azure ------------------------------------------------------------------------------------------------------------------
    $global:CrossCalls = [Collections.Generic.List[string]]::new()
    $global:CrossWeb = [Collections.Generic.List[string]]::new()
    $linkJson = { param($name) @{ name = $name; virtualNetwork = @{ id = $names.virtualNetworkId }; virtualNetworkLinkState = 'Completed'; provisioningState = 'Succeeded' } }
    $baseSettings = [ordered]@{ APPLICATIONINSIGHTS_CONNECTION_STRING = 'InstrumentationKey=00000000-secret'; NODE_OPTIONS = '--enable-source-maps'; WEBSITE_RUN_FROM_PACKAGE = "https://$githubHost/example-owner/ticketing-app/releases/download/v1.2.0/ticketing-app-v1.2.0.zip" }
    $containerScope = "$($names.storageAccountId)/blobServices/default/containers/$($names.containerName)"
    $storageRole = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
    $orderPrincipal = '00000000-0000-0000-0000-000000000013'
    function New-CrossState {
        $state = @{
            links = [Collections.Generic.List[object]]::new(); groupTags = @{ sreScenario = 'T12' }; zoneTags = @{ sreSlot = 'cross-layer' }
            settings = [ordered]@{}; attached = $false; serving = '1.2.0'; checkout = [Collections.Generic.Queue[int]]::new(); deleteMode = 'ok'; createMode = 'ok'
            deleted = $false; alerts = @(); sleeps = 0; missing = @(); packageOk = $true; agentReady = $true; rules = @{ primary = $true; spare = $false }; hostName = 'app-arc-demo-ticketing-1a2b3c4d.azurewebsites.net'
            setMode = 'ok'; assignMode = 'ok'; grants = @{ $containerScope = $storageRole }; roleCreatedOn = [DateTimeOffset]::UtcNow.AddMinutes(-60).ToString('o'); healthz = [Collections.Generic.Queue[int]]::new()
            threads = [Collections.Generic.List[object]]::new(); alertOnFailure = $null; failedSeen = $false; readsAfterFailure = 0; sleepsAtAssign = -1; storage = @{ publicNetworkAccess = 'Disabled'; allowBlobPublicAccess = $false; allowSharedKeyAccess = $false }; integrated = $true; telemetryOk = $true
        }
        foreach ($key in $baseSettings.Keys) { $state.settings[$key] = $baseSettings[$key] }
        $state.links.Add((& $linkJson $names.linkName))
        return $state
    }
    $global:CrossState = New-CrossState
    $global:CrossResponder = {
        $s = $global:CrossState
        $joined = $args -join ' '
        $fail = { param([string]$text) Write-Error $text -ErrorAction Continue; $global:LASTEXITCODE = 3 }
        $json = { param($value) ConvertTo-Json -InputObject $value -Depth 12 -Compress }
        if ($joined -like 'account show*') { return '{"id":"00000000-0000-0000-0000-000000000001","tenantId":"00000000-0000-0000-0000-000000000002","state":"Enabled","user":{"type":"user"}}' }
        if ($joined -like 'group exists*') { return $(if ($s.deleted) { 'false' } else { 'true' }) }
        if ($joined -like 'group show*') { return (& $json @{ id = $names.groupId; tags = $s.groupTags }) }
        if ($joined -like 'group delete*') { $s.deleted = $true; return '' }
        if ($joined -like 'resource list*') { return '[]' }
        if ($joined -like 'network private-dns zone show*') { return (& $json @{ id = $names.privateDnsZoneId; name = $names.privateDnsZoneName; tags = $s.zoneTags }) }
        if ($joined -like 'network private-dns link vnet list*') { return (& $json @($s.links)) }
        if ($joined -like 'network private-dns link vnet delete*') {
            $name = $args[[Array]::IndexOf($args, '--name') + 1]
            if ($s.deleteMode -ne 'error-noeffect') { $s.links.RemoveAll([Predicate[object]] { param($l) $l.name -eq $name }) | Out-Null }
            if ($s.deleteMode -like 'error*') { & $fail 'Operation timed out'; return }
            return ''
        }
        if ($joined -like 'network private-dns link vnet create*') {
            if ($s.createMode -ne 'error-noeffect') { $s.links.Add((& $linkJson ($args[[Array]::IndexOf($args, '--name') + 1]))) }
            if ($s.createMode -like 'error*') { & $fail 'Operation timed out'; return }
            return ''
        }
        if ($joined -like 'network private-dns record-set a list*') { return (& $json @(@{ name = $names.storageAccountName })) }
        if ($joined -like 'webapp config appsettings list*') { return (& $json @($s.settings.Keys | ForEach-Object { @{ name = $_; value = $s.settings[$_] } })) }
        if ($joined -like 'webapp config appsettings set*') {
            $start = [Array]::IndexOf($args, '--settings') + 1
            if ($s.setMode -ne 'error-noeffect') {
                foreach ($pair in $args[$start..($args.Count - 1)]) {
                    if ($pair -eq '-o') { break }
                    $key, $value = $pair -split '=', 2
                    $s.settings[$key] = $value
                    if ($key -eq 'WEBSITE_RUN_FROM_PACKAGE') { $s.serving = ([regex]::Match($value, '/(v\d+\.\d+\.\d+)/').Groups[1].Value).TrimStart('v') }
                }
            }
            if ($s.setMode -like 'error*') { & $fail 'Operation timed out'; return }
            return ''
        }
        if ($joined -like 'webapp config appsettings delete*') {
            $start = [Array]::IndexOf($args, '--setting-names') + 1
            foreach ($key in $args[$start..($args.Count - 1)]) { if ($key -eq '-o') { break }; $s.settings.Remove($key) }
            return ''
        }
        if ($joined -like 'webapp identity show*') { return (& $json $(if ($s.attached) { @{ userAssignedIdentities = @{ $names.orderIdentityId = @{ clientId = $orderClient } } } } else { @{} })) }
        if ($joined -like 'webapp identity assign*') {
            $s.sleepsAtAssign = $s.sleeps
            if ($s.assignMode -ne 'error-noeffect') { $s.attached = $true }
            if ($s.assignMode -like 'error*') { & $fail 'Operation timed out'; return }
            return ''
        }
        if ($joined -like 'webapp vnet-integration remove*') { $s.integrated = $false; return '' }
        if ($joined -like 'webapp restart*') { return '' }
        if ($joined -like "identity show --ids $($names.orderIdentityId) --query clientId*") { return $orderClient }
        if ($joined -like "identity show --ids $($names.orderIdentityId) --query principalId*") { return $orderPrincipal }
        if ($joined -like 'identity show --ids *-uami --query principalId*') { return $principal }
        if ($joined -like 'monitor log-analytics workspace show*') { return $(if ($s.telemetryOk) { '00000000-0000-0000-0000-000000000012' } else { & $fail 'workspace not readable'; '' }) }
        if ($joined -like 'monitor log-analytics query*') { return $(if ($joined -match 'AppDependencies') { (& $json @(@{ total = 12; failed = 0 })) } else { (& $json @(@{ failureKind = 'http'; target = $names.storageHost; code = '403'; n = 4 })) }) }
        if ($joined -like 'rest --method get --url *roleAssignments*') {
            $scope = [regex]::Match($joined, 'management\.azure\.com(?<scope>/\S+?)/providers/Microsoft\.Authorization/roleAssignments').Groups['scope'].Value
            $items = @(foreach ($key in $s.grants.Keys) {
                if (-not $s.grants[$key] -or -not ($scope -ieq $key -or $scope.StartsWith("$key/", [StringComparison]::OrdinalIgnoreCase))) { continue }
                @{ id = "$key/providers/Microsoft.Authorization/roleAssignments/g1"; name = 'g1'; properties = @{ principalId = $principal; scope = $key; roleDefinitionId = "/providers/Microsoft.Authorization/roleDefinitions/$(if ($s.grants[$key] -is [string]) { $s.grants[$key] } else { $zoneRole })"; createdOn = $s.roleCreatedOn } }
            })
            return (& $json @{ value = $items })
        }
        if ($joined -like 'rest --method get --url *AlertsManagement*') {
            # The telemetry lags: the alert shows as Fired from the second read after the first failed checkout.
            if ($s.failedSeen -and $s.alertOnFailure) { $s.readsAfterFailure++; if ($s.readsAfterFailure -ge 2) { $s.alerts = @($s.alertOnFailure) } }
            return (& $json @{ value = @($s.alerts) })
        }
        if ($joined -like 'resource show --ids */scheduledQueryRules/*') { return (& $json @{ properties = @{ enabled = [bool]$(if ($args[3] -like "*$($release.spareAlertName)") { $s.rules.spare } else { $s.rules.primary }) } }) }
        if ($s.agentReady -and $joined -like 'resource show --ids */providers/Microsoft.App/agents/*') { return '{"properties":{"provisioningState":"Succeeded","runningState":"Running","actionConfiguration":{"mode":"Review"},"agentEndpoint":"https://example.azuresre.ai"}}' }
        if ($joined -like 'resource show --ids */providers/Microsoft.App/agents/*') { & $fail 'ResourceNotFound agent'; return }
        if ($joined -like 'account get-access-token*') { return 'test-token' }
        if ($joined -like 'resource show --ids *') {
            $id = $args[3]
            if ($joined -like '*--query properties.defaultHostName*') { return $s.hostName }
            if ($id -in $s.missing) { & $fail "ResourceNotFound $id"; return }
            if ($joined -like '*--query id*') { return $id }
            if ($id -ieq $names.appId) { return (& $json @{ id = $id; properties = @{ virtualNetworkSubnetId = $(if ($s.integrated) { $names.integrationSubnetId } else { '' }); defaultHostName = $s.hostName } }) }
            if ($id -ieq $names.virtualNetworkId) { return (& $json @{ id = $id; properties = @{ subnets = @(@{ name = $names.integrationSubnetName; properties = @{ delegations = @(@{ properties = @{ serviceName = 'Microsoft.Web/serverFarms' } }) } }, @{ name = $names.privateEndpointSubnetName; properties = @{} }) } }) }
            if ($id -ieq $names.storageAccountId) { return (& $json @{ id = $id; properties = $s.storage }) }
            if ($id -ieq $names.privateEndpointId) { return (& $json @{ id = $id; properties = @{ privateLinkServiceConnections = @(@{ properties = @{ privateLinkServiceConnectionState = @{ status = 'Approved' } } }) } }) }
            return (& $json @{ id = $id })
        }
        throw "Unexpected mocked az call: $joined"
    }
    function global:az { $global:CrossCalls.Add(($args -join ' ')); $global:LASTEXITCODE = 0; & $global:CrossResponder @args }
    $global:CrossWebResponder = {
        param([string]$text)
        $s = $global:CrossState
        if ($text -match '/healthz' -and $s.healthz.Count) { $probe = $s.healthz.Dequeue(); if ($probe -ne 200) { return [pscustomobject]@{ StatusCode = $probe; Content = '' } } }
        if ($text -match '/healthz') { return [pscustomobject]@{ StatusCode = 200; Content = (@{ status = 'healthy'; version = $s.serving; release = 'abc1234' } | ConvertTo-Json -Compress) } }
        if ($text -match '/checkout') { $status = if ($s.checkout.Count) { $s.checkout.Dequeue() } else { 200 }; if ($status -ge 500) { $s.failedSeen = $true }; return [pscustomobject]@{ StatusCode = $status; Content = '{}' } }
        if ($text -match '\.zip') { return [pscustomobject]@{ StatusCode = $(if ($s.packageOk) { 200 } else { 404 }); Content = '' } }
        throw "Unexpected mocked web call: $text"
    }
    function global:Invoke-WebRequest { $global:CrossWeb.Add(($args -join ' ')); & $global:CrossWebResponder ($args -join ' ') }
    function global:Start-Sleep { }
    $writes = { @($global:CrossCalls | Where-Object { $_ -match ' (delete|create|set|assign|remove|restart) ' -and $_ -notmatch '^(account|rest) ' }) }

    # --- The link: read first, own what you touch, never replay a write ----------------------------------------------------------------
    Check (@(Get-CrossLayerLinkToNetwork -Links (Get-CrossLayerLink -SubscriptionId $subscription -Names $names) -Names $names).Count -eq 1) 'The link to this network is found, whatever it is called'
    $global:CrossState.groupTags = @{}
    Throws { Remove-CrossLayerLink -SubscriptionId $subscription -Names $names } 'not tagged sreScenario=T12' 'A group this scenario does not own is refused'
    $global:CrossState.groupTags = @{ sreScenario = 'T12' }
    $global:CrossState.zoneTags = @{ owner = 'someone-else' }
    Throws { Restore-CrossLayerLink -SubscriptionId $subscription -Names $names } 'not tagged sreSlot=cross-layer' 'A zone this scenario did not create is refused'
    Check (-not @(& $writes).Count) 'Neither refusal changed anything'
    $global:CrossState.zoneTags = @{ sreSlot = 'cross-layer' }
    $global:CrossCalls.Clear()
    $preview = Remove-CrossLayerLink -SubscriptionId $subscription -Names $names -WhatIf
    Check (-not $preview.changed -and $preview.detail -match 'Preview' -and -not @(& $writes).Count -and $global:CrossState.links.Count -eq 1) 'Under -WhatIf the delete is only previewed'
    $global:CrossCalls.Clear()
    $removed = Remove-CrossLayerLink -SubscriptionId $subscription -Names $names
    Check ($removed.changed -and $removed.removed -ceq $names.linkName -and $global:CrossState.links.Count -eq 0 -and @(& $writes).Count -eq 1) 'The link is deleted by its exact name, once, and the zone is read back'
    Check (@($global:CrossCalls | Where-Object { $_ -like 'network private-dns link vnet delete*' })[0] -like "*--resource-group $($names.resourceGroup) --zone-name $($names.privateDnsZoneName) --name $($names.linkName) --yes*") 'The delete names the group, the zone and the link'
    $global:CrossCalls.Clear()
    Check (-not (Remove-CrossLayerLink -SubscriptionId $subscription -Names $names).changed -and -not @(& $writes).Count) 'With no link there is nothing to delete'
    $global:CrossState.createMode = 'error-noeffect'
    $global:CrossCalls.Clear()
    Throws { Restore-CrossLayerLink -SubscriptionId $subscription -Names $names } 'did not take effect' 'A create that fails with no effect is reported'
    Check (@($global:CrossCalls | Where-Object { $_ -like 'network private-dns link vnet create*' }).Count -eq 1) 'The create was sent once and never replayed'
    $global:CrossState.createMode = 'error-effect'
    $global:CrossCalls.Clear()
    $restored = Restore-CrossLayerLink -SubscriptionId $subscription -Names $names 3>$null
    Check ($restored.changed -and $global:CrossState.links.Count -eq 1 -and @($global:CrossCalls | Where-Object { $_ -like 'network private-dns link vnet create*' }).Count -eq 1) 'A create that errors but took effect is read back as done, without a second create'
    $global:CrossCalls.Clear()
    $again = Restore-CrossLayerLink -SubscriptionId $subscription -Names $names
    Check (-not $again.changed -and -not @(& $writes).Count) 'With the link present, Restore does nothing'
    $global:CrossState.links.Clear()
    $global:CrossState.links.Add((& $linkJson 'link-made-by-the-agent'))
    $global:CrossCalls.Clear()
    Check (-not (Restore-CrossLayerLink -SubscriptionId $subscription -Names $names).changed -and -not @(& $writes).Count) 'A link the approved card created under another name counts as restored: no second link is made'
    $global:CrossState.deleteMode = 'error-noeffect'
    Throws { Remove-CrossLayerLink -SubscriptionId $subscription -Names $names } 'still there.*Do not repeat' 'A delete that fails with no effect says the link is still there and is not replayed'
    $global:CrossState.deleteMode = 'ok'
    $global:CrossState.createMode = 'ok'
    $global:CrossState.links.Clear()
    $global:CrossState.links.Add((& $linkJson $names.linkName))

    # --- App settings and identity: only what differs, and no setting is printed ------------------------------------------------------------------
    $package = Get-SreReleasePackageUrl -Settings $release -Version 'v1.4.0'
    $state = Get-CrossLayerAppSettingState -SubscriptionId $subscription -Names $names -ClientId $orderClient -PackageUrl $package
    Check (($state.differ -join ',') -ceq 'ORDER_STORE_ACCOUNT_URL,ORDER_STORE_CONTAINER,ORDER_STORE_CLIENT_ID,WEBSITE_RUN_FROM_PACKAGE' -and -not $state.sasPresent) 'All four settings differ on a fresh app, none is a SAS token and none is a payment setting'
    $global:CrossCalls.Clear()
    $changed = @(Set-CrossLayerAppSetting -SubscriptionId $subscription -Names $names -State $state -ClientId $orderClient -PackageUrl $package)
    $setCall = @($global:CrossCalls | Where-Object { $_ -like 'webapp config appsettings set*' })
    Check ($changed.Count -eq 4 -and $setCall.Count -eq 1 -and $setCall[0] -match "ORDER_STORE_ACCOUNT_URL=$([regex]::Escape($names.storageUrl))" -and $setCall[0] -match "ORDER_STORE_CLIENT_ID=$orderClient" -and $setCall[0] -match ' -o none ' -and $setCall[0] -notmatch 'InstrumentationKey|NODE_OPTIONS') 'One write sets the four settings, prints nothing and touches no other setting'
    Check ($global:CrossState.settings['APPLICATIONINSIGHTS_CONNECTION_STRING'] -ceq 'InstrumentationKey=00000000-secret' -and $global:CrossState.settings['NODE_OPTIONS'] -ceq '--enable-source-maps') 'The other app settings are untouched'
    $global:CrossCalls.Clear()
    $second = Get-CrossLayerAppSettingState -SubscriptionId $subscription -Names $names -ClientId $orderClient -PackageUrl $package
    Check ($second.differ.Count -eq 0 -and @(Set-CrossLayerAppSetting -SubscriptionId $subscription -Names $names -State $second -ClientId $orderClient -PackageUrl $package).Count -eq 0 -and -not @(& $writes).Count) 'A second run changes nothing'
    $global:CrossState.settings['ORDER_STORE_SAS_TOKEN'] = '?sig=x'
    Check ((Get-CrossLayerAppSettingState -SubscriptionId $subscription -Names $names -ClientId $orderClient -PackageUrl $package).sasPresent) 'A SAS token on the app is noticed'
    $global:CrossState.settings.Remove('ORDER_STORE_SAS_TOKEN')
    Check (-not (Get-CrossLayerIdentityState -SubscriptionId $subscription -Names $names).attached -and (Get-CrossLayerIdentityState -SubscriptionId $subscription -Names $names).clientId -ceq $orderClient) 'The order identity is not attached yet, and its client ID is read'
    $global:CrossCalls.Clear()
    $null = Add-CrossLayerIdentity -SubscriptionId $subscription -Names $names
    Check ((Get-CrossLayerIdentityState -SubscriptionId $subscription -Names $names).attached -and @($global:CrossCalls | Where-Object { $_ -like 'webapp identity assign*--identities*' }).Count -eq 1) 'The identity is attached with one assign and read back'
    # A write that reports an error is read back, never replayed: done if the state is as wanted, otherwise an error that says nothing was repeated.
    $global:CrossState = New-CrossState
    $global:CrossState.setMode = 'error-noeffect'
    $fresh = Get-CrossLayerAppSettingState -SubscriptionId $subscription -Names $names -ClientId $orderClient -PackageUrl $package
    $global:CrossCalls.Clear()
    Throws { Set-CrossLayerAppSetting -SubscriptionId $subscription -Names $names -State $fresh -ClientId $orderClient -PackageUrl $package } '(?s)still differ.*Operation timed out.*not repeated' 'A settings write that fails with no effect says so'
    Check (@($global:CrossCalls | Where-Object { $_ -like 'webapp config appsettings set*' }).Count -eq 1) 'The failed settings write was sent once and never replayed'
    $global:CrossState.setMode = 'error-effect'
    $global:CrossCalls.Clear()
    $viaReadBack = @(Set-CrossLayerAppSetting -SubscriptionId $subscription -Names $names -State $fresh -ClientId $orderClient -PackageUrl $package 3>$null)
    Check ($viaReadBack.Count -eq 4 -and @($global:CrossCalls | Where-Object { $_ -like 'webapp config appsettings set*' }).Count -eq 1) 'A settings write that errors but took effect is read back as done, without a second write'
    $global:CrossState.assignMode = 'error-noeffect'
    Throws { Add-CrossLayerIdentity -SubscriptionId $subscription -Names $names } '(?s)not attached after the assignment.*not repeated' 'An identity assignment that fails with no effect says so'
    $global:CrossState.assignMode = 'error-effect'
    Check ((Add-CrossLayerIdentity -SubscriptionId $subscription -Names $names 3>$null) -and $global:CrossState.attached) 'An identity assignment that errors but took effect is read back as done'
    $global:CrossState = New-CrossState

    # --- Run record and events ---------------------------------------------------------------------------------------------------------------
    $fixtureRepo = Join-Path ([IO.Path]::GetTempPath()) "crosslayer-record-$([guid]::NewGuid())"
    $temps.Add($fixtureRepo)
    New-Item -ItemType Directory -Path $fixtureRepo | Out-Null
    $t0 = [DateTimeOffset]::Parse('2026-11-12T00:00:00Z')
    $at = { param([int]$seconds) $t0.AddSeconds($seconds).ToString('o') }
    Check ($null -eq (Read-CrossLayerRun -RepoRoot $fixtureRepo)) 'No run is recorded at first'
    $run = New-CrossLayerRun -RepoRoot $fixtureRepo -Names $names -HostName 'app.azurewebsites.net' -AppVersion 'v1.4.0'
    Check ($run.state -ceq 'running' -and $run.trafficLog -ceq (Join-Path $fixtureRepo ".local/cross-layer/traffic-$($run.runId).csv") -and $run.runId -cmatch '^\d{8}T\d{6}Z-[0-9a-f]{8}$') 'A run records its version and a traffic log in the ignored .local folder'
    Save-CrossLayerRun -RepoRoot $fixtureRepo -Run $run
    $back = Read-CrossLayerRun -RepoRoot $fixtureRepo
    Check ($back.runId -ceq $run.runId -and $back.startedUtc -ceq (ConvertTo-FridayUtc $run.startedUtc) -and -not (Test-Path -LiteralPath (Join-Path $fixtureRepo '.local/cross-layer/current.json.tmp'))) 'A record round-trips through the file and leaves no temporary file'
    Throws { Set-CrossLayerEvent -Run $run -Name 'bogus' -Utc (& $at 1) } 'Unknown run event' 'An unknown event is refused'
    $null = Set-CrossLayerEvent -Run $run -Name linkRemoved -Utc (& $at 0)
    $traffic = [pscustomobject]@{ total = 40; failed = 6; firstFailureUtc = (& $at 75); lastStatus = 500; lastUtc = (& $at 120); healthySinceUtc = $null }
    $new = Merge-CrossLayerObservation -Run $run -Names $names -Traffic $traffic -Alerts $null -Thread $null -Messages @() -LinkPresent $false -ObservedUtc (& $at 130)
    Check (($new -join ',') -ceq 'firstFailure' -and $run.events.firstFailure -ceq (& $at 75)) 'The first failed checkout after the link was removed is the first failure'
    $early = [pscustomobject]@{ total = 3; failed = 1; firstFailureUtc = (& $at -50); lastStatus = 500; lastUtc = (& $at -40); healthySinceUtc = $null }
    $fresh = New-CrossLayerRun -RepoRoot $fixtureRepo -Names $names -HostName 'app.azurewebsites.net' -AppVersion 'v1.4.0'
    $null = Set-CrossLayerEvent -Run $fresh -Name linkRemoved -Utc (& $at 0)
    Check (@(Merge-CrossLayerObservation -Run $fresh -Names $names -Traffic $early -Alerts $null -Thread $null -Messages @() -LinkPresent $false).Count -eq 0) 'A failure before the link was removed is not this fault'
    $alerts = [pscustomobject]@{ count = 1; firedUtc = (& $at 300); resolvedUtc = $null }
    $thread = [pscustomobject]@{ count = 1; id = 't-1'; createdUtc = (& $at 310) }
    $request = { param($command, $status, [int]$created) @{ azCliExecution = @{ id = 'card-1'; status = $status; description = 'Create the missing link'; createdTimestamp = (& $at $created); originalFunctionCall = @{ name = 'RunAzCliWriteCommands'; command = $command } } } }
    $messages = ConvertTo-Json -InputObject @(@{ author = @{ role = 'SREAgent' }; timeStamp = (& $at 320); text = 'Walking the layers' }, (& $request $expected 'Pending' 400)) -Depth 8 | ConvertFrom-Json
    $new = Merge-CrossLayerObservation -Run $run -Names $names -Traffic $traffic -Alerts $alerts -Thread $thread -Messages $messages -LinkPresent $false -ObservedUtc (& $at 410)
    Check (($new -join ',') -ceq 'alertFired,threadCreated,firstAgentMessage,cardPending' -and $run.cards['card-1'].exact -and $run.cards['card-1'].pendingUtc -ceq (& $at 400) -and -not $run.cards['card-1'].finalStatus) 'An alert, a thread, an agent message and a pending card are each recorded once, and the card is exactly the allowed action'
    $lines = @(Format-CrossLayerRun -Run $run -Traffic $traffic -ServingVersion '1.4.0' -LinkPresent $false)
    Check (($lines -join "`n") -match 'DNS link ABSENT' -and ($lines -join "`n") -match [regex]::Escape($expected) -and ($lines -join "`n") -match 'EXACTLY the one allowed action') 'The report says the link is absent and prints the pending card in full with its verdict'
    $bad = ConvertTo-Json -InputObject @((& $request 'az role assignment create --assignee x --role Owner' 'Pending' 500)) -Depth 8 | ConvertFrom-Json
    $bad[0].azCliExecution.id = 'card-2'
    $null = Merge-CrossLayerObservation -Run $run -Names $names -Traffic $traffic -Alerts $alerts -Thread $thread -Messages (@($messages) + @($bad)) -LinkPresent $false -ObservedUtc (& $at 510)
    Check ($run.cards.ContainsKey('card-2') -and -not $run.cards['card-2'].exact -and $run.cards['card-2'].reason -match 'not az network private-dns link vnet create' -and ((Format-CrossLayerRun -Run $run -Traffic $traffic -ServingVersion '1.4.0' -LinkPresent $false) -join "`n") -match 'NOT the one allowed action') 'A pending card that is anything else is flagged as not the allowed action'
    $done = ConvertTo-Json -InputObject @((& $request $expected 'Completed' 400)) -Depth 8 | ConvertFrom-Json
    $new = Merge-CrossLayerObservation -Run $run -Names $names -Traffic ([pscustomobject]@{ total = 90; failed = 6; firstFailureUtc = (& $at 75); lastStatus = 200; lastUtc = (& $at 700); healthySinceUtc = (& $at 640) }) -Alerts $alerts -Thread $thread -Messages $done -LinkPresent $true -ObservedUtc (& $at 650)
    Check (($new | Sort-Object) -join ',' -ceq 'cardCompleted,healthyAgain,linkRestored' -and $run.cards['card-1'].finalStatus -ceq 'Completed') 'The completed card, the link being present again and the recovery are recorded'
    $readOnly = ConvertTo-Json -InputObject @(@{ azCliExecution = @{ id = 'read-1'; status = 'Completed'; description = 'List links'; createdTimestamp = (& $at 350); originalFunctionCall = @{ name = 'RunAzCliReadCommands'; command = 'az network private-dns link vnet list' } } }) -Depth 8 | ConvertFrom-Json
    $before = $run.cards.Count
    $null = Merge-CrossLayerObservation -Run $run -Names $names -Traffic $traffic -Alerts $alerts -Thread $thread -Messages $readOnly -LinkPresent $true
    Check ($run.cards.Count -eq $before) 'A read-only command in the thread is not tracked as a card'

    # --- The start race: a Fired alert, the warm-up and the live-first card read ----------------------------------------------------------------
    $nowUtc = [DateTimeOffset]::UtcNow
    $minutesAgo = { param([int]$minutes) $nowUtc.AddMinutes(-$minutes).ToString('o') }
    $alertRule = "/subscriptions/$subscription/resourceGroups/$($names.resourceGroup)/providers/Microsoft.Insights/scheduledQueryRules/$($release.alertName)"
    $makeAlert = { param([string]$condition, [int]$ago, [string]$rule = $alertRule) @{ properties = @{ essentials = @{ alertRule = $rule; startDateTime = (& $minutesAgo $ago); monitorCondition = $condition; alertState = 'New' } } } }
    $asJson = { param($value) ConvertTo-Json -InputObject @($value) -Depth 8 | ConvertFrom-Json }
    $quiet = ConvertTo-CrossLayerAlertState -Alerts (& $asJson (& $makeAlert 'Resolved' 30)) -AlertTitle $release.alertTitle
    Check (-not $quiet.fired -and $quiet.message -match 'will open a new thread') 'A Resolved alert does not block a start'
    $other = ConvertTo-CrossLayerAlertState -Alerts (& $asJson (& $makeAlert 'Fired' 5 '/x/some-other-rule')) -AlertTitle $release.alertTitle
    Check (-not $other.fired) 'A Fired alert of another rule is not this scenario''s alert'
    $firing = ConvertTo-CrossLayerAlertState -Alerts (& $asJson (& $makeAlert 'Fired' 12)) -AlertTitle $release.alertTitle -NowUtc $nowUtc.ToString('o')
    Check ($firing.fired -and $firing.ageMinutes -eq 12 -and $firing.estimateMinutes -eq 16 -and $firing.message -match 'opens no new thread' -and $firing.message -match '16 min') 'A Fired alert is reported with its age and the estimate of when it resolves'

    $global:CrossState.checkout.Clear()
    foreach ($checkoutStatus in 200, 200, 200, 200, 200, 200, 500) { $global:CrossState.checkout.Enqueue($checkoutStatus) }
    $global:CrossWeb.Clear()
    $warm = Invoke-CrossLayerWarmUp -HostName $global:CrossState.hostName -Count 10 -Seconds 60
    Check (-not $warm.ok -and $warm.healthy -eq 6 -and ($warm.statuses -join ',') -ceq '200,200,200,200,200,200,500' -and @($global:CrossWeb | Where-Object { $_ -match '/checkout' }).Count -eq 7) 'The warm-up fails at the first unhealthy checkout and sends no more'
    $global:CrossWeb.Clear()
    $warm = Invoke-CrossLayerWarmUp -HostName $global:CrossState.hostName -Count 10 -Seconds 60
    Check ($warm.ok -and $warm.healthy -eq 10 -and @($global:CrossWeb | Where-Object { $_ -match '/checkout' }).Count -eq 10) 'A warm-up of ten healthy checkouts passes with exactly ten requests'

    $global:CrossState.alerts = @(& $makeAlert 'Fired' 20)
    function global:Start-Sleep { $s = $global:CrossState; $s.sleeps++; if ($s.sleeps -ge 3) { $s.alerts = @(@{ properties = @{ essentials = @{ alertRule = $s.alerts[0].properties.essentials.alertRule; startDateTime = $s.alerts[0].properties.essentials.startDateTime; monitorCondition = 'Resolved'; alertState = 'New' } } }) } }
    $global:CrossState.sleeps = 0
    $logged = [Collections.Generic.List[string]]::new()
    $resolved = Wait-CrossLayerAlertResolve -SubscriptionId $subscription -Settings $release -TimeoutMinutes 5 -PollSeconds 60 -Log { param($text) $logged.Add($text) }
    Check (-not $resolved.fired -and $global:CrossState.sleeps -eq 3 -and $logged.Count -eq 3 -and $logged[0] -match 'still Fired') 'Waiting polls the alert, prints progress and returns once it has resolved'
    $global:CrossState.alerts = @(& $makeAlert 'Fired' 20)
    function global:Start-Sleep { $global:CrossState.sleeps++ }
    $global:CrossState.sleeps = 0
    Throws { Wait-CrossLayerAlertResolve -SubscriptionId $subscription -Settings $release -TimeoutMinutes 2 -PollSeconds 30 } 'still Fired after 2 min' 'Waiting is bounded: an alert that never resolves ends in an error'
    Check ($global:CrossState.sleeps -eq 4) 'The bounded wait polled every 30 seconds for 2 minutes, then stopped'
    function global:Start-Sleep { }
    $global:CrossState.alerts = @()

    # The record is stale: it was written by an aborted start, so it holds no card and no link-removed time, while the agent's own thread holds a pending card
    # from an alert that fired before this record began. The live thread wins over the record.
    $agent = Start-FakeAgent
    try {
        $dataContext = New-TestDataContext -Agent $agent -SubscriptionId $subscription -TenantId $tenant
        $agent.state.threads = @(
            @{ id = 'thread-early'; title = "$($release.alertTitle) fired"; createdTimestamp = (& $minutesAgo 14) }
            @{ id = 'thread-yesterday'; title = "$($release.alertTitle) fired"; createdTimestamp = (& $minutesAgo 2000) }
        )
        $pendingCard = @{ azCliExecution = @{ id = 'card-live'; status = 'Pending'; description = 'Create the missing link'; createdTimestamp = (& $minutesAgo 12); originalFunctionCall = @{ name = 'RunAzCliWriteCommands'; command = $expected } } }
        $oldCard = @{ azCliExecution = @{ id = 'card-old'; status = 'Completed'; description = 'Create the missing link'; createdTimestamp = (& $minutesAgo 2000); originalFunctionCall = @{ name = 'RunAzCliWriteCommands'; command = $expected } } }
        $agent.state.messages['thread-early'] = @(@{ author = @{ role = 'SREAgent' }; timeStamp = (& $minutesAgo 13); text = 'Investigating' }, $pendingCard, $oldCard)
        $agent.state.messages['thread-yesterday'] = @($oldCard)
        $stale = New-CrossLayerRun -RepoRoot $fixtureRepo -Names $names -HostName 'app.azurewebsites.net' -AppVersion 'v1.4.0'
        $stale.state = 'aborted'
        $stale.startedUtc = (& $minutesAgo 9)
        Check ($stale.cards.Count -eq 0 -and -not $stale.events.ContainsKey('linkRemoved')) 'The stale record holds no card and no link-removed time'
        $reader = { param($id) @((Get-SreThreadMessages -Context $dataContext -ThreadId $id).Messages) }.GetNewClosure()
        $live = Get-CrossLayerLiveThread -Threads (Get-SreThreads -Context $dataContext -Top 30) -Since $stale.startedUtc -AlertTitle $release.alertTitle -ReadMessages $reader
        Check ($null -eq $live.thread.id -and $live.threadCount -eq 1 -and $live.threadIds -contains 'thread-early') 'The live read finds the earlier thread beyond the record''s own start, and leaves out a thread older than a day'
        $null = Merge-CrossLayerObservation -Run $stale -Names $names -Traffic $null -Alerts $null -Thread $null -Messages @() -LiveMessages $live.liveMessages -CardsSinceUtc $stale.startedUtc -LinkPresent $true -SubscriptionId $subscription
        $waitingCards = @(Get-CrossLayerPendingCard -Run $stale)
        Check ($waitingCards.Count -eq 1 -and $waitingCards[0].exact -and $waitingCards[0].beforeRun -and $stale.cards.ContainsKey('card-live') -and -not $stale.cards.ContainsKey('card-old')) 'A pending card the record never saw is reported, and says it is exactly the allowed action and older than the run'
        $report = (Format-CrossLayerRun -Run $stale -Traffic $null -ServingVersion '1.4.0' -LinkPresent $true) -join "`n"
        Check ($report -match 'card \[Pending\]' -and $report -match 'before this run began') 'The report prints the card as Pending with a note that it is from before the run'
        # A record that already holds the card as decided is overruled when the live thread shows it Pending.
        $contradicted = New-CrossLayerRun -RepoRoot $fixtureRepo -Names $names -HostName 'app.azurewebsites.net' -AppVersion 'v1.4.0'
        $contradicted.cards['card-live'] = @{ kind = 'azure-write'; summary = 'x'; command = $expected; exact = $true; reason = ''; pendingUtc = (& $minutesAgo 12); finalStatus = 'Completed'; finalUtc = (& $minutesAgo 5) }
        $null = Merge-CrossLayerObservation -Run $contradicted -Names $names -Traffic $null -Alerts $null -Thread $null -Messages @() -LiveMessages $live.liveMessages -LinkPresent $true -SubscriptionId $subscription
        Check (@(Get-CrossLayerPendingCard -Run $contradicted).Count -eq 1) 'A record that says the card is decided does not hide a card the live thread shows as Pending'
        $unrelated = Get-CrossLayerLiveThread -Threads (Get-SreThreads -Context $dataContext -Top 30) -Since $stale.startedUtc -AlertTitle 'some-other-alert' -ReadMessages $reader
        Check ($unrelated.threadCount -eq 0 -and $unrelated.liveMessages.Count -eq 0) 'Threads of another alert are never read'
        # The stale-thread delete over real HTTP: only this alert's thread created since the cutoff goes.
        $agent.state.threads = @(
            @{ id = 'thread-welcome'; title = 'Welcome to your SRE agent'; createdTimestamp = (& $minutesAgo 1) }
            @{ id = 'thread-before'; title = "$($release.alertTitle) fired"; createdTimestamp = (& $minutesAgo 14) }
            @{ id = 'thread-after'; title = "$($release.alertTitle) fired"; createdTimestamp = (& $minutesAgo 1) }
        )
        $mark = $agent.state.log.Count
        $preview = Remove-CrossLayerStaleThread -Context $dataContext -Since (& $minutesAgo 3) -AlertTitle $release.alertTitle -WhatIf
        Check ($preview.found -eq 1 -and -not @(Get-FakeAgentWrites -Agent $agent -Since $mark).Count) 'Under -WhatIf the stale thread is found and not deleted'
        $cleanup = Remove-CrossLayerStaleThread -Context $dataContext -Since (& $minutesAgo 3) -AlertTitle $release.alertTitle
        Check ($cleanup.found -eq 1 -and ($cleanup.deleted -join ',') -ceq 'thread-after' -and (@(Get-FakeAgentWrites -Agent $agent -Since $mark) -join '|') -ceq 'DELETE /api/v1/threads/thread-after' -and @($agent.state.threads).Count -eq 2) 'Only the thread the alert opened after the cutoff is deleted: not the welcome thread, not an earlier one'
    } finally { Stop-FakeAgent -Agent $agent }

    # --- A throw-away copy of the repo, so the runner and the removal run without touching this one ------------------------------------------
    $fixture = Join-Path ([IO.Path]::GetTempPath()) "sre-crosslayer-$([guid]::NewGuid())"
    $temps.Add($fixture)
    foreach ($folder in 'scripts\lib', 'config') { New-Item -ItemType Directory -Path (Join-Path $fixture $folder) -Force | Out-Null }
    Copy-Item -Path (Join-Path $root 'scripts\*.ps1') -Destination (Join-Path $fixture 'scripts')
    Copy-Item -Path (Join-Path $root 'scripts\lib\*') -Destination (Join-Path $fixture 'scripts\lib') -Recurse
    Copy-Item -Path (Join-Path $root 'config\*') -Destination (Join-Path $fixture 'config') -Recurse
    $fixtureCatalog = Join-Path $fixture 'config\scenarios\catalog.json'
    $edit = Get-Content -LiteralPath $fixtureCatalog -Raw | ConvertFrom-Json -Depth 100
    ($edit.scenarios | Where-Object id -EQ 'cross-layer').status.state = 'existing'
    [IO.File]::WriteAllText($fixtureCatalog, ($edit | ConvertTo-Json -Depth 100))
    $runner = Join-Path $fixture 'scripts\Invoke-CrossLayer.ps1'
    $runRunner = { param($action, [hashtable]$extra = @{}) & $runner -SubscriptionId $subscription -TenantId $tenant -Action $action -SkinPath $skinPath @extra 6>&1 3>$null | ForEach-Object { "$_" } }
    $global:CrossState = New-CrossState

    # --- Prepare ------------------------------------------------------------------------------------------------------------------------------
    $global:CrossState.missing = @($names.storageAccountId)
    Throws { & $runRunner 'Prepare' } 'not deployed: storage account.*Deploy-TicketingWorkload\.ps1' 'Prepare names what Deploy-TicketingWorkload.ps1 has not built'
    $global:CrossState.missing = @()
    $global:CrossState.packageOk = $false
    Throws { & $runRunner 'Prepare' } 'cannot be downloaded.*v1\.4\.0' 'Prepare refuses a release that is not published'
    $global:CrossState.packageOk = $true
    $global:CrossState.links.Clear()
    $global:CrossCalls.Clear()
    $output = (& $runRunner 'Prepare' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'DNS link: ABSENT' -and $output -match 'attach the order identity' -and -not @(& $writes).Count -and -not $global:CrossState.attached -and $global:CrossState.links.Count -eq 0) 'Prepare -WhatIf lists what it would do and writes nothing'
    foreach ($checkoutStatus in 403, 403) { $global:CrossState.checkout.Enqueue($checkoutStatus) }
    foreach ($checkoutStatus in 200, 200, 200, 200, 200) { $global:CrossState.checkout.Enqueue($checkoutStatus) }
    $global:CrossCalls.Clear()
    $global:CrossWeb.Clear()
    $output = (& $runRunner 'Prepare' @{ HealthyTimeoutMinutes = 5 }) -join "`n"
    $order = @($global:CrossCalls | Where-Object { $_ -match '^network private-dns link vnet create|^webapp identity assign|^webapp config appsettings set' } | ForEach-Object { ($_ -split ' ')[0..3] -join ' ' })
    Check (($order -join '|') -ceq 'network private-dns link vnet|webapp identity assign --resource-group|webapp config appsettings set') 'Prepare creates the missing link, attaches the identity, then sets the settings, once each'
    Check ($global:CrossState.links.Count -eq 1 -and $global:CrossState.attached -and $global:CrossState.serving -ceq '1.4.0' -and @($global:CrossState.settings.Keys | Where-Object { $_ -like 'PAYMENT_GATEWAY*' }).Count -eq 0) 'The link, the identity and the release are in place, and no payment setting was written (the default v1.4.0 checkout is healthy)'
    Check ($output -match 'Checkout is healthy: 5 of 5' -and $output -match 'a new role can take many minutes' -and $output -notmatch 'InstrumentationKey') 'Prepare waited out the 403s, proved five checkouts and printed no app setting value'
    $firstCheckout = $global:CrossWeb.FindIndex({ param($call) $call -match '/checkout' })
    $lastProbe = $global:CrossWeb.FindLastIndex({ param($call) $call -match '/healthz' })
    Check ($lastProbe -ge 0 -and $firstCheckout -gt $lastProbe -and @($global:CrossWeb | Where-Object { $_ -match '/healthz' }).Count -eq 5 -and $output -match 'answered /healthz 5 times in a row\. No checkout has been sent yet') 'Prepare probes /healthz five times in a row, and only then sends its first checkout'
    Check ($output -match 'Run Prepare at least 20 min before you present' -and $output -match 'it must say the alert is not Fired') 'Prepare ends by saying to run it 20 minutes ahead and to check Status before Start'
    Check ($output -match 'Warm-up passed: 10 of 10' -and $output -match 'Next Start: the checkout-failure alert is not Fired') 'Prepare ends with a warm-up of ten healthy checkouts and says the next Start would be clean'
    $global:CrossState.checkout.Clear()
    foreach ($checkoutStatus in 200, 200, 200, 200, 200, 200, 200, 500) { $global:CrossState.checkout.Enqueue($checkoutStatus) }
    Throws { & $runRunner 'Prepare' } 'Warm-up failed: checkout 3 of 10 returned 500 after 2 healthy.*Do not Start' 'Prepare fails when a warm-up checkout is unhealthy, and does not call itself ready'
    $global:CrossState.checkout.Clear()
    $global:CrossCalls.Clear()
    $global:CrossState.sleepsAtAssign = -1
    $output = (& $runRunner 'Prepare') -join "`n"
    Check (-not @(& $writes).Count -and $output -match 'already as wanted' -and $output -match 'app restart: no' -and $output -notmatch 'Attached |Waiting \d+ s before anything' -and $global:CrossState.sleepsAtAssign -eq -1) 'A second Prepare changes nothing, restarts nothing and does not wait for a restart'

    # --- Prepare must not be what fires the alert -----------------------------------------------------------------------------------------------
    $runWarn = { param($action, [hashtable]$extra = @{}) & $runner -SubscriptionId $subscription -TenantId $tenant -Action $action -SkinPath $skinPath @extra 6>&1 3>&1 | ForEach-Object { "$_" } }
    $roleReads = { @($global:CrossCalls | Where-Object { $_ -like "rest --method get --url *$containerScope*roleAssignments*" }).Count }
    # The role was assigned 3 minutes ago: Prepare waits (here each sleep ages it 4 minutes) and changes nothing until it has settled.
    $global:CrossState = New-CrossState
    $global:CrossState.roleCreatedOn = [DateTimeOffset]::UtcNow.AddMinutes(-3).ToString('o')
    function global:Start-Sleep { $s = $global:CrossState; $s.sleeps++; $s.roleCreatedOn = [DateTimeOffset]::Parse($s.roleCreatedOn).AddMinutes(-4).ToString('o') }
    $global:CrossCalls.Clear()
    $global:CrossWeb.Clear()
    $output = (& $runRunner 'Prepare') -join "`n"
    $assignAt = $global:CrossCalls.FindIndex({ param($call) $call -like 'webapp identity assign*' })
    Check ($output -match 'role was assigned 3 min ago; waiting about 7 more min' -and $global:CrossState.sleeps -ge 2 -and $global:CrossState.sleepsAtAssign -ge 2 -and $assignAt -gt $global:CrossCalls.FindLastIndex({ param($call) $call -like "rest --method get --url *$containerScope*" })) 'A role that is not yet effective is waited for before the identity is attached or anything is restarted'
    Check ($global:CrossState.attached -and $output -match 'Warm-up passed') 'After the wait Prepare goes on and finishes'
    function global:Start-Sleep { }
    $global:CrossState = New-CrossState
    $global:CrossState.grants.Clear()
    $global:CrossCalls.Clear()
    $global:CrossWeb.Clear()
    Throws { & $runRunner 'Prepare' } 'no Storage Blob Data Contributor assignment.*Deploy-TicketingWorkload\.ps1.*Nothing was changed' 'A role that is not there stops Prepare before anything changes'
    Check (-not @(& $writes).Count -and -not @($global:CrossWeb | Where-Object { $_ -match '/checkout' }).Count) 'The missing role led to no write and no checkout'
    # A role assigned at a scope above the container counts; any other role does not.
    $global:CrossState = New-CrossState
    $global:CrossState.grants.Clear()
    $global:CrossState.grants[$names.storageAccountId] = $storageRole
    Check ((Get-CrossLayerOrderRole -SubscriptionId $subscription -Names $names).present) 'The storage role assigned on the account (above the container) counts'
    $global:CrossState.grants.Clear()
    $global:CrossState.grants[$containerScope] = $zoneRole
    Check (-not (Get-CrossLayerOrderRole -SubscriptionId $subscription -Names $names).present) 'A different role on the container does not count'

    # The health probe fails, then passes, before any checkout: a down or restarting app gets no checkout, so none can fail.
    $global:CrossState = New-CrossState
    foreach ($probe in 503, 200, 200, 503) { $global:CrossState.healthz.Enqueue($probe) }
    $global:CrossWeb.Clear()
    $output = (& $runRunner 'Prepare') -join "`n"
    $firstCheckout = $global:CrossWeb.FindIndex({ param($call) $call -match '/checkout' })
    $lastProbe = $global:CrossWeb.FindLastIndex({ param($call) $call -match '/healthz' })
    Check ($lastProbe -ge 0 -and $firstCheckout -gt $lastProbe -and @($global:CrossWeb | Where-Object { $_ -match '/healthz' }).Count -eq 9 -and $output -match 'stopped answering.*counting again from zero') 'A failing /healthz restarts the count, and all nine probes come before the first checkout'

    # The live finding: the first checkout after the restart returns 500 and fires the alert, and the alert opens a thread. Prepare reports it, says how long
    # to wait, deletes that thread (and only that one) and does not call itself ready to Start.
    $nowUtc = [DateTimeOffset]::UtcNow
    $stamp = { param([int]$minutes) $nowUtc.AddMinutes($minutes).ToString('o') }
    $firedRule = "/subscriptions/$subscription/resourceGroups/$($names.resourceGroup)/providers/Microsoft.Insights/scheduledQueryRules/$($release.alertName)"
    $firedAlert = @{ properties = @{ essentials = @{ alertRule = $firedRule; startDateTime = (& $stamp 0); monitorCondition = 'Fired'; alertState = 'New' } } }
    $newThread = { param([string]$id, [string]$title, [int]$minutes) [pscustomobject]@{ id = $id; title = $title; createdTimestamp = (& $stamp $minutes) } }
    $seedThreads = {
        $global:CrossState.threads.Clear()
        $global:CrossState.threads.Add((& $newThread 'thread-welcome' 'Welcome to your SRE agent' -600))
        $global:CrossState.threads.Add((& $newThread 'thread-earlier-run' "$($release.alertTitle) fired" -180))
        $global:CrossState.threads.Add((& $newThread 'thread-stale' "$($release.alertTitle) fired" 2))
    }
    # The agent's data plane is reached through one line of the throw-away copy of SreDataPlane.psm1, which this test points at a stand-in thread list, so the
    # runner's own thread code runs and no request leaves the machine. The real HTTP path is covered against the fake agent below.
    $dataPlanePath = Join-Path $fixture 'scripts\lib\SreDataPlane.psm1'
    $dataPlaneText = [IO.File]::ReadAllText($dataPlanePath)
    $transport = '    $parsed = Invoke-RestMethod @request'
    Check ($dataPlaneText.Contains($transport)) 'The data-plane transport line the Prepare test redirects is still where it was'
    [IO.File]::WriteAllText($dataPlanePath, $dataPlaneText.Replace($transport, '    if ($global:CrossDataApi) { $reply = & $global:CrossDataApi $request; $status = $reply.status; $parsed = $reply.body } else { $parsed = Invoke-RestMethod @request }'))
    $global:CrossDataApi = {
        param($request)
        $global:CrossDataCalls.Add("$($request.Method) $($request.Uri)")
        $threads = $global:CrossState.threads
        if ($request.Method -eq 'GET' -and "$($request.Uri)" -match '/api/v1/threads\?') { return @{ status = 200; body = [pscustomobject]@{ value = @($threads) } } }
        if ($request.Method -eq 'DELETE' -and "$($request.Uri)" -match '/api/v1/threads/(?<id>[A-Za-z0-9_.:-]+)$') {
            $id = $Matches.id
            $null = $threads.RemoveAll([Predicate[object]] { param($t) $t.id -eq $id })
            return @{ status = 204; body = $null }
        }
        throw "Unexpected mocked data-plane call: $($request.Method) $($request.Uri)"
    }
    $global:CrossDataCalls = [Collections.Generic.List[string]]::new()
    try {
        $global:CrossState = New-CrossState
        $global:CrossState.alertOnFailure = $firedAlert
        & $seedThreads
        $global:CrossState.checkout.Enqueue(500)
        $global:CrossCalls.Clear()
        $output = (& $runWarn 'Prepare') -join "`n"
        $deletes = @($global:CrossDataCalls | Where-Object { $_ -like 'DELETE *' })
        Check ($output -match '1 checkout\(s\) failed during Prepare' -and $output -match 'alert is FIRED after Prepare, because 1 checkout\(s\) failed' -and $output -match 'should resolve at about \d\d:\d\d' -and $output -match '16 min after the last failed checkout' -and $output -match 'Do not Start yet.*Status') 'A checkout that fails during Prepare and fires the alert is reported plainly, with when it resolves and what to do'
        Check ($deletes.Count -eq 1 -and $deletes[0] -like '*/api/v1/threads/thread-stale' -and $output -match 'Deleted 1 stale thread' -and @($global:CrossState.threads | ForEach-Object { $_.id }) -join ',' -ceq 'thread-welcome,thread-earlier-run') 'Only the thread the alert opened since Prepare began is deleted: the welcome thread and an earlier run''s thread stay'
        Check ($output -match 'Next: wait until -Action Status says the alert is not Fired, then' -and $output -notmatch 'Next Start: the checkout-failure alert is not Fired' -and $output -match 'Warm-up passed') 'Prepare that recovered but fired the alert does not say Start is clean'

        # A second Prepare right after: nothing changes, the alert is still Fired, so no checkout is sent and no thread of the earlier run is touched.
        & $seedThreads
        $global:CrossState.threads.RemoveAt(2)
        $global:CrossState.alerts = @($firedAlert)
        $global:CrossState.alertOnFailure = $null
        $global:CrossState.sleepsAtAssign = -1
        $global:CrossCalls.Clear()
        $global:CrossWeb.Clear()
        $global:CrossDataCalls.Clear()
        $output = (& $runWarn 'Prepare') -join "`n"
        Check (-not @(& $writes).Count -and $global:CrossState.sleepsAtAssign -eq -1 -and -not @($global:CrossWeb | Where-Object { $_ -match '/checkout' }).Count -and $output -match 'no checkout is sent' -and $output -match 'alert is FIRED after Prepare\.') 'A second Prepare with the alert Fired writes nothing, restarts nothing and sends no checkout'
        Check (-not @($global:CrossDataCalls | Where-Object { $_ -like 'DELETE *' }).Count -and $global:CrossState.threads.Count -eq 2 -and $output -match 'nothing to delete') 'It deletes no thread from before it began'
    } finally {
        Remove-Variable -Scope Global -Name CrossDataApi, CrossDataCalls -ErrorAction SilentlyContinue
    }
    # Without the agent's data plane the stale thread is named, not silently skipped.
    $global:CrossState = New-CrossState
    $global:CrossState.alertOnFailure = $firedAlert
    $global:CrossState.agentReady = $false
    $global:CrossState.checkout.Enqueue(500)
    $output = (& $runWarn 'Prepare') -join "`n"
    Check ($output -match 'alert is FIRED after Prepare' -and $output -match 'was not deleted because the agent''s data plane is not reachable') 'When the agent cannot be reached, Prepare says the stale thread was not deleted and where to delete it'
    # The Start tests below begin from a prepared app.
    $global:CrossState = New-CrossState
    $null = & $runRunner 'Prepare'
    $global:CrossCalls.Clear()

    # --- Start: refusals and the preview (no traffic generator is ever started) ----------------------------------------------------------
    $global:CrossState.serving = '1.2.0'
    Throws { & $runRunner 'Start' } 'not serving v1\.4\.0.*Prepare' 'Start refuses an app that is not on the order-store release'
    $global:CrossState.serving = '1.4.0'
    $global:CrossState.attached = $false
    Throws { & $runRunner 'Start' } 'identity is not attached' 'Start refuses an app without the order identity'
    $global:CrossState.attached = $true
    $global:CrossState.links.Clear()
    Throws { & $runRunner 'Start' } 'already absent' 'Start refuses when the link is already gone'
    $global:CrossState.links.Add((& $linkJson $names.linkName))
    $global:CrossState.rules.spare = $true
    Throws { & $runRunner 'Start' } 'Exactly one alert rule' 'Start refuses two enabled alert rules'
    $global:CrossState.rules.spare = $false
    $global:CrossState.agentReady = $false
    Throws { & $runRunner 'Start' } 'agent is not ready' 'Start refuses when the agent is not ready, so the fault cannot go unnoticed'
    $global:CrossState.agentReady = $true
    $global:CrossState.settings.Remove('ORDER_STORE_CONTAINER')
    Throws { & $runRunner 'Start' } 'differ from what Prepare sets: ORDER_STORE_CONTAINER.*Run -Action Prepare' 'Start refuses app settings that differ, because setting them restarts the app'
    $global:CrossState.settings['ORDER_STORE_CONTAINER'] = $names.containerName
    $global:CrossState.alerts = @(& $makeAlert 'Fired' 20)
    $global:CrossCalls.Clear()
    Throws { & $runRunner 'Start' } '(?s)Nothing was changed.*still Fired.*opens no new thread.*about 16 min.*-WaitForAlertResolve' 'Start refuses while the checkout-failure alert is Fired, and says how long it may take'
    Check (-not @(& $writes).Count -and $global:CrossState.links.Count -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $fixture '.local\cross-layer\current.json'))) 'The refusal changed nothing and started no run'
    $output = (& $runRunner 'Start' @{ WhatIf = $true; WaitForAlertResolve = $true }) -join "`n"
    Check ($output -match 'Start will wait up to 25 min' -and -not @(& $writes).Count -and $global:CrossState.sleeps -eq 0) 'Start -WaitForAlertResolve -WhatIf says it would wait and neither waits nor writes'
    function global:Start-Sleep { $s = $global:CrossState; $s.sleeps++; if ($s.sleeps -ge 2) { $s.alerts = @() } }
    $global:CrossProcessCalls = 0
    function global:Start-Process { $global:CrossProcessCalls++; [pscustomobject]@{ Id = [int]::MaxValue; StartTime = [DateTime]::Now } }
    $global:CrossCalls.Clear()
    Throws { & $runRunner 'Start' @{ WaitForAlertResolve = $true } } 'the traffic generator is not running' 'With the alert resolved, Start goes on to the traffic (here the stand-in generator is not alive, so it stops before the fault)'
    Check ($global:CrossState.sleeps -ge 2 -and $global:CrossProcessCalls -eq 1 -and -not @($global:CrossCalls | Where-Object { $_ -like 'network private-dns link vnet delete*' }).Count -and $global:CrossState.links.Count -eq 1) 'Start -WaitForAlertResolve polled until the alert resolved, then started the traffic, and the link was never deleted'
    Remove-Item Function:\global:Start-Process
    Remove-Variable -Scope Global -Name CrossProcessCalls
    function global:Start-Sleep { }
    Remove-Item -LiteralPath (Join-Path $fixture '.local\cross-layer\current.json') -Force
    $global:CrossState.alerts = @()
    $global:CrossCalls.Clear()
    $output = (& $runRunner 'Start' @{ WhatIf = $true }) -join "`n"
    Check (-not @(& $writes).Count -and $global:CrossState.links.Count -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $fixture '.local\cross-layer\current.json'))) 'Start -WhatIf deletes no link, sets nothing and starts no run'
    $plainSkin = New-TestT12SkinFile -Root $root
    $temps.Add($plainSkin)
    Throws { & $runner -SubscriptionId $subscription -TenantId $tenant -Action Start -SkinPath $plainSkin } 'does not require T13' 'The runner refuses a skin without T13'

    # --- Status and Reset against a recorded run ------------------------------------------------------------------------------------------------
    $trafficLog = Join-Path $fixture '.local\cross-layer\traffic-test.csv'
    New-Item -ItemType Directory -Path (Split-Path $trafficLog -Parent) -Force | Out-Null
    $started = [DateTimeOffset]::UtcNow.AddMinutes(-10)
    [IO.File]::WriteAllLines($trafficLog, @('utc,status,ms', "$($started.AddSeconds(10).ToString('o')),200,90", "$($started.AddMinutes(6).ToString('o')),500,90", "$($started.AddMinutes(7).ToString('o')),500,90"))
    $record = New-CrossLayerRun -RepoRoot $fixture -Names $names -HostName $global:CrossState.hostName -AppVersion 'v1.4.0'
    $record.trafficLog = $trafficLog
    $record.startedUtc = $started.ToString('o')
    $null = Set-CrossLayerEvent -Run $record -Name linkRemoved -Utc $started.AddMinutes(5).ToString('o')
    Save-CrossLayerRun -RepoRoot $fixture -Run $record
    $global:CrossState.links.Clear()
    # No agent data plane here: threads and cards are covered above, and a real request to an agent endpoint is never made.
    $global:CrossState.agentReady = $false
    $global:CrossCalls.Clear()
    $output = (& $runRunner 'Status' @{}) -join "`n"
    Check ($output -match 'DNS link ABSENT' -and $output -match 'first failed checkout' -and $output -match 'failure kind=http target=' -and $output -match 'order-store calls 12' -and -not @(& $writes).Count) 'Status reports the missing link, the failures and the telemetry, and writes nothing'
    $global:CrossState.telemetryOk = $false
    $output = (& $runRunner 'Status' @{}) -join "`n"
    Check ($output -match 'Telemetry is not available') 'Telemetry that cannot be read is reported as unavailable, not as a failure of Status'
    $global:CrossState.telemetryOk = $true
    $output = (& $runRunner 'Reset' @{ WhatIf = $true }) -join "`n"
    Check ($output -match "create $([regex]::Escape($names.linkName))" -and $output -match 'left as it is' -and -not @(& $writes).Count -and $global:CrossState.links.Count -eq 0) 'Reset -WhatIf shows the link it would create and writes nothing'
    $global:CrossState.createMode = 'error-noeffect'
    $global:CrossCalls.Clear()
    Throws { & $runRunner 'Reset' } 'did not take effect' 'A Reset whose create fails is reported'
    Check (@($global:CrossCalls | Where-Object { $_ -like 'network private-dns link vnet create*' }).Count -eq 1) 'The failed create is sent once'
    $global:CrossState.createMode = 'ok'
    $global:CrossCalls.Clear()
    $output = (& $runRunner 'Reset') -join "`n"
    Check ($global:CrossState.links.Count -eq 1 -and $output -match 'Reset complete' -and (Test-Path -LiteralPath (Join-Path $fixture ".local\cross-layer\run-$($record.runId).json")) -and -not (Test-Path -LiteralPath (Join-Path $fixture '.local\cross-layer\current.json'))) 'Reset puts the link back and files the run record'
    Check (-not @($global:CrossCalls | Where-Object { $_ -like 'webapp config appsettings*' -or $_ -like 'webapp identity*' }).Count) 'A plain Reset leaves the app settings and identity alone'
    $global:CrossCalls.Clear()
    $output = (& $runRunner 'Reset' @{ RestoreFridayRelease = $true }) -join "`n"
    Check ($output -match 'Next Start: the checkout-failure alert is not Fired') 'Reset ends by saying the next Start would be clean'
    Check ($global:CrossState.serving -ceq '1.2.0' -and -not $global:CrossState.settings.Contains('ORDER_STORE_ACCOUNT_URL') -and $global:CrossState.settings.Contains('APPLICATIONINSIGHTS_CONNECTION_STRING') -and $output -match 'The app serves v1\.2\.0 again') 'Reset -RestoreFridayRelease removes only the order-store settings and puts the Friday release back'
    $runWithWarnings = { param($action) & $runner -SubscriptionId $subscription -TenantId $tenant -Action $action -SkinPath $skinPath 6>&1 3>&1 | ForEach-Object { "$_" } }
    $global:CrossState.alerts = @(& $makeAlert 'Fired' 20)
    $global:CrossCalls.Clear()
    $output = (& $runWithWarnings 'Status') -join "`n"
    Check ($output -match 'No run is recorded; this is what is live' -and $output -match 'Alert: The checkout-failure alert is still Fired' -and $output -match 'Next Start: it would be refused' -and -not @(& $writes).Count) 'After a Reset, Status still reports the Fired alert and that the next Start would be refused, and writes nothing'
    $global:CrossState.alerts = @()
    $output = (& $runWithWarnings 'Status') -join "`n"
    Check ($output -match 'Alert: The checkout-failure alert is not Fired' -and $output -match 'Next Start: the checkout-failure alert is not Fired') 'With the alert resolved, Status says the next Start would be clean'

    # --- Readiness rows ---------------------------------------------------------------------------------------------------------------------------
    $global:CrossState = New-CrossState
    $global:CrossCalls.Clear()
    $global:CrossState.grants[$names.privateDnsZoneId] = $true
    $global:CrossState.grants[$names.virtualNetworkId] = $true
    foreach ($key in 'ORDER_STORE_ACCOUNT_URL') { $global:CrossState.settings[$key] = $names.storageUrl }
    $rows = @(Get-SreSlotReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    Restore-CrossLayerModule
    $byId = @{}
    foreach ($row in $rows) { $byId[$row.id] = $row }
    Check (($byId.Keys | Sort-Object) -join ',' -ceq 'T13-agent-grant,T13-app-settings,T13-dns-link,T13-network,T13-private-dns-zone,T13-private-endpoint,T13-storage,T13-vnet-integration') 'Eight readiness rows, all with the T13- prefix and none reported as a shape failure'
    Check (@($rows | Where-Object { $_.status -ne 'pass' }).Count -eq 0) 'A healthy, wired dependency passes every row'
    Check (-not $byId['T13-dns-link'].required -and -not $byId['T13-app-settings'].required -and $byId['T13-agent-grant'].required -and $byId['T13-storage'].required) 'The link and the app wiring are informational; the grant and the storage rules are required'
    $global:CrossState.links.Clear()
    $global:CrossState.storage.publicNetworkAccess = 'Enabled'
    $global:CrossState.grants[$names.virtualNetworkId] = $false
    $global:CrossState.integrated = $false
    $rows = @(Get-SreSlotReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    Restore-CrossLayerModule
    $byId = @{}
    foreach ($row in $rows) { $byId[$row.id] = $row }
    Check ($byId['T13-dns-link'].status -ceq 'pending' -and $byId['T13-storage'].status -ceq 'fail' -and $byId['T13-agent-grant'].status -ceq 'pending' -and $byId['T13-vnet-integration'].status -ceq 'fail') 'An absent link is pending, a storage account open to the internet fails, a missing grant is pending and a web app outside the network fails'
    Check (-not @(& $writes).Count) 'Readiness changed nothing'

    # --- Remove: the app is disconnected from the network before the group is deleted --------------------------------------------------------
    $global:CrossState = New-CrossState
    $global:CrossCalls.Clear()
    $removeScript = Join-Path $fixture 'scripts\Remove-TicketingWorkload.ps1'
    & $removeScript -SubscriptionId $subscription -TenantId $tenant -SkinPath $skinPath -WhatIf *>&1 | Out-Null
    Check (-not @($global:CrossCalls | Where-Object { $_ -like 'webapp vnet-integration remove*' -or $_ -like 'group delete*' }).Count -and $global:CrossState.integrated) 'Under -WhatIf nothing is disconnected and nothing is deleted'
    $global:CrossCalls.Clear()
    & $removeScript -SubscriptionId $subscription -TenantId $tenant -SkinPath $skinPath -Confirm:$false *>&1 | Out-Null
    $disconnectAt = $global:CrossCalls.FindIndex({ param($call) $call -like 'webapp vnet-integration remove*' })
    $deleteAt = $global:CrossCalls.FindIndex({ param($call) $call -like 'group delete*' })
    Check ($disconnectAt -ge 0 -and $deleteAt -gt $disconnectAt -and -not $global:CrossState.integrated) 'A real removal disconnects the web app from the network first, then deletes the group'
    $global:CrossState = New-CrossState
    $global:CrossState.integrated = $false
    $global:CrossCalls.Clear()
    & $removeScript -SubscriptionId $subscription -TenantId $tenant -SkinPath $skinPath -Confirm:$false *>&1 | Out-Null
    Check (-not @($global:CrossCalls | Where-Object { $_ -like 'webapp vnet-integration remove*' }).Count -and @($global:CrossCalls | Where-Object { $_ -like 'group delete*' }).Count -eq 1) 'An app that is not integrated is not touched, and the group is still deleted'
    Throws { Invoke-SreCrossLayerPreRemove -Skin $skin -SubscriptionId $subscription -ResourceGroup 'rg-arc-demo' } 'Refusing to touch' 'The hook refuses any group but the ticketing group'
} finally {
    if ($previousAz) { Set-Item Function:\global:az -Value $previousAz.ScriptBlock } else { Remove-Item Function:\az -ErrorAction SilentlyContinue }
    if ($previousWeb) { Set-Item Function:\global:Invoke-WebRequest -Value $previousWeb.ScriptBlock } else { Remove-Item Function:\Invoke-WebRequest -ErrorAction SilentlyContinue }
    if ($previousSleep) { Set-Item Function:\global:Start-Sleep -Value $previousSleep.ScriptBlock } else { Remove-Item Function:\Start-Sleep -ErrorAction SilentlyContinue }
    Remove-Variable -Scope Global -Name CrossCalls, CrossWeb, CrossState, CrossResponder, CrossWebResponder -ErrorAction SilentlyContinue
    foreach ($path in $temps) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } }
    foreach ($module in 'DemoSkin', 'SreScenarios', 'SreActs', 'SreSlots', 'SreRelease', 'SreConfiguration') { Import-Module (Join-Path $root "scripts\lib\$module.psm1") -Force }
}
Write-Host "$count cross-layer assertions passed; Azure and web calls were mocked, so nothing here shows the scenario works live."
