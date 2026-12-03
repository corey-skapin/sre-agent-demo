#Requires -Version 7.4
<#
.SYNOPSIS
Renders the SRE presenter guide from saved nonsecret context. No Azure calls.

.DESCRIPTION
The guide is assembled from the fragments in config/runsheet: the shared opening and close, the walk-through, and one fragment for each
scenario you selected, in running order (config/runsheet/README.md). A context with a requiredScenarios list (the values of
sre.requiredScenarios, which Select-SreScenarios.ps1 writes to your skin) gets only those scenarios. An older context without it is read
as before: the T09 and T11 walk-through always, plus SQL, the Friday release and the acts it lists.

Pass -SkinPath (your private skin) and a context without its own requiredScenarios uses the skin's sre.requiredScenarios, so the guide holds
only what you selected. A context with its own list wins; with neither, the guide renders as it always did. T09, T11 and SQL each bring only
their own scenes, and the context fields each needs come from the catalog (switchTraits.*.context).
#>
[CmdletBinding()]
param(
    [string]$ContextPath = (Join-Path $PSScriptRoot '..\.local\demo-context.json'),
    [string]$SkinPath = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRunsheet.psm1') -Force
$catalog = Get-SreScenarioCatalog -Path (Get-SreScenarioCatalogPath -RepoRoot $root)
$outputDirectory = Join-Path $root '.local'
$outputPath = Join-Path $outputDirectory 'presenter-runsheet.md'
if (-not (Test-Path -LiteralPath $ContextPath -PathType Leaf)) {
    throw 'Missing local demo context. Save your nonsecret setup inputs to .local/demo-context.json; see docs/ai-deploy-handbook.md#your-presenter-guide.'
}
$context = Get-Content -LiteralPath $ContextPath -Raw | ConvertFrom-Json -AsHashtable
# Every field the context may carry. A guide made from a selection needs only the base fields and what its selected switches ask for.
$required = @(
    'schemaVersion', 'subscriptionId', 'tenantId', 'recordedAtUtc', 'resourceGroups',
    'agentName', 'agentUrl', 'applicationUrl', 'applicationInsightsResourceId',
    'logAnalyticsWorkspaceId', 'containerAppResourceId', 'arcMachineResourceId',
    'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource'
)
$baseFields = @('schemaVersion', 'subscriptionId', 'tenantId', 'recordedAtUtc', 'resourceGroups', 'agentName', 'agentUrl')
if ($context -isnot [System.Collections.IDictionary]) { throw 'Context must be a JSON object.' }
foreach ($key in $context.Keys) {
    if ($key -notin ($required + @('companionArcRunsheetPath', 'sql', 'release', 'acts', 'requiredScenarios', 'fridayDepth'))) {
        throw "Unsupported context field '$key'. Store only the documented nonsecret presenter fields."
    }
}
$knownSwitches = @($catalog.scenarios | ForEach-Object { $_.switches } | ForEach-Object { $_ })
$listSource = 'requiredScenarios'
if (-not $context.Contains('requiredScenarios') -and $SkinPath) {
    # A context without its own list takes the switches you selected from your skin; a skin that names none leaves the guide as it always was.
    $skinList = @(Get-DemoSkinValue -Skin (Get-DemoSkin -Path $SkinPath -RepoRoot $root) -Path 'sre.requiredScenarios' -Default @() | Where-Object { $_ -in $knownSwitches })
    if ($skinList.Count) { $context['requiredScenarios'] = $skinList; $listSource = "requiredScenarios (from your skin's sre.requiredScenarios)" }
}
$scenarioMode = $context.Contains('requiredScenarios')
if ($scenarioMode) {
    $listed = @($context.requiredScenarios)
    if ($context.requiredScenarios -isnot [Collections.IList] -or $listed.Count -lt 1 -or @($listed | Where-Object { $_ -isnot [string] -or $_ -cnotin $knownSwitches }).Count -or
        @($listed | Select-Object -Unique).Count -ne $listed.Count) {
        throw "requiredScenarios must be a list of one or more switches from the scenario catalog ($($knownSwitches -join ', ')), each once."
    }
}
$selectedSwitches = @(Get-SreRunsheetSwitchList -Context $context -Catalog $catalog)
# The Friday release depth (blind or prove) adds its own fragment; no value means the rollback depth. A depth needs the Friday release.
$fridayDepth = ''
if ($context.Contains('fridayDepth')) {
    $depthIds = @((Get-SreScenarioForSwitch -Switch 'T12' -Catalog $catalog).depths | ForEach-Object { [string]$_.id })
    if ($context.fridayDepth -isnot [string] -or $context.fridayDepth -cnotin $depthIds) { throw "fridayDepth must be one of $($depthIds -join ', ')." }
    if ('T12' -notin $selectedSwitches) { throw 'fridayDepth needs the Friday release: list T12 in requiredScenarios.' }
    if ($context.fridayDepth -cne 'rollback') { $fridayDepth = $context.fridayDepth }
}
$walkthroughSwitches = @(Get-SreSwitchList -Trait walkthrough -Catalog $catalog)
$hasWalkthrough = @($selectedSwitches | Where-Object { $_ -in $walkthroughSwitches }).Count -gt 0
if ($scenarioMode) {
    $required = $baseFields + @(foreach ($switch in $selectedSwitches) { $trait = Get-SreSwitchTrait -Switch $switch -Catalog $catalog; if ($trait -and $trait.Contains('context')) { $trait.context } })
    $required = @($required | Select-Object -Unique)
}
foreach ($key in $required) {
    if (-not $context.Contains($key) -or $null -eq $context[$key] -or "$($context[$key])".Trim() -eq '') {
        throw "Missing context field '$key'. Refresh the context from your setup inputs."
    }
    if ($key -notin @('schemaVersion', 'resourceGroups', 'recordedAtUtc') -and $context[$key] -isnot [string]) {
        throw "Invalid $key; expected one string."
    }
}
if ($context.schemaVersion -ne 1) { throw 'Unsupported local context schemaVersion; expected 1.' }
foreach ($key in @('subscriptionId', 'tenantId')) {
    if ($context[$key] -notmatch '^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
        throw "Invalid $key; explicit GUID required."
    }
}
$timestamp = [DateTimeOffset]::MinValue
if ($context.recordedAtUtc -is [datetime] -and $context.recordedAtUtc.Kind -eq [DateTimeKind]::Utc) {
    $context.recordedAtUtc = $context.recordedAtUtc.ToString("yyyy-MM-ddTHH:mm:ss'Z'")
}
if (-not [DateTimeOffset]::TryParse($context.recordedAtUtc, [ref]$timestamp) -or $context.recordedAtUtc -notmatch 'Z$') {
    throw 'recordedAtUtc must be an explicit UTC timestamp ending in Z.'
}
if ($context.resourceGroups -isnot [System.Collections.IDictionary] -or
    @($context.resourceGroups.Keys | Where-Object { $_ -notin @('arc', 'infra', 'sre') }).Count) {
    throw 'resourceGroups must contain only arc, infra and sre names.'
}
foreach ($group in @('arc', 'infra', 'sre')) {
    if (-not $context.resourceGroups.Contains($group) -or $context.resourceGroups[$group] -isnot [string] -or
        $context.resourceGroups[$group] -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,89}$') {
        throw "Invalid resourceGroups.$group."
    }
}
foreach ($key in @('agentName', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource')) {
    if (-not $context.Contains($key)) { continue }
    if ($context[$key] -notmatch '^[A-Za-z][A-Za-z0-9._-]{0,127}$') { throw "Invalid $key." }
}
$resources = @{}
if ($context.Contains('applicationInsightsResourceId')) { $resources.applicationInsightsResourceId = @('sre', 'Microsoft.Insights/components') }
if ($context.Contains('logAnalyticsWorkspaceId')) { $resources.logAnalyticsWorkspaceId = @('arc', 'Microsoft.OperationalInsights/workspaces') }
if ($context.Contains('containerAppResourceId')) { $resources.containerAppResourceId = @('infra', 'Microsoft.App/containerApps') }
if ($context.Contains('arcMachineResourceId')) { $resources.arcMachineResourceId = @('arc', 'Microsoft.HybridCompute/machines') }
if ($context.Contains('sql')) {
    $sql = $context.sql
    $sqlFields = @('machineResourceId', 'alertResourceId', 'responsePlan', 'alertTitleContains', 'eventSource')
    if ($sql -isnot [Collections.IDictionary] -or @($sql.Keys | Where-Object { $_ -notin $sqlFields }).Count) {
        throw 'sql must contain only the documented nonsecret SQL presenter fields.'
    }
    foreach ($key in $sqlFields) {
        if (-not $sql.Contains($key) -or $sql[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($sql[$key])) {
            throw "Missing or invalid sql.$key."
        }
    }
    if ($sql.responsePlan -notmatch '^[a-z][a-z0-9-]{1,79}$' -or
        $sql.responsePlan -in @($context['containerResponsePlan'], $context['lobResponsePlan']) -or
        $sql.alertTitleContains -cne 'Arc SQL lock timeout' -or $sql.eventSource -cne 'ArcSqlEngineDemo') {
        throw 'Invalid SQL plan, exact alert title or event source contract.'
    }
    $context['sqlMachineResourceId'] = $sql.machineResourceId
    $context['sqlAlertResourceId'] = $sql.alertResourceId
    $resources.sqlMachineResourceId = @('arc', 'Microsoft.HybridCompute/machines')
    $resources.sqlAlertResourceId = @('arc', 'Microsoft.Insights/scheduledQueryRules')
}
if ($context.Contains('release')) {
    $release = $context.release
    $releaseFields = @('appResourceId', 'appUrl', 'repository', 'goodVersion', 'badVersion', 'responsePlan')
    if ($release -isnot [Collections.IDictionary] -or @($release.Keys | Where-Object { $_ -notin $releaseFields }).Count) {
        throw 'release must contain only the documented nonsecret T12 presenter fields.'
    }
    foreach ($key in $releaseFields) {
        if (-not $release.Contains($key) -or $release[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($release[$key])) {
            throw "Missing or invalid release.$key."
        }
    }
    $siteScope = "/subscriptions/$($context.subscriptionId)/resourceGroups/"
    if ($release.appResourceId -notmatch ('^' + [regex]::Escape($siteScope) + '[A-Za-z0-9][A-Za-z0-9._-]{0,89}/providers/Microsoft\.Web/sites/[A-Za-z0-9][A-Za-z0-9-]{0,59}$')) {
        throw 'Invalid releaseAppResourceId; resource must match the explicit subscription and be a web app.'
    }
    $releaseUri = $null
    if (-not [Uri]::TryCreate($release.appUrl, [UriKind]::Absolute, [ref]$releaseUri) -or $releaseUri.Scheme -ne 'https' -or $releaseUri.UserInfo -or
        $releaseUri.Query -or $releaseUri.Fragment -or $releaseUri.AbsolutePath -ne '/' -or $releaseUri.Host -notlike '*.azurewebsites.net' -or
        $release.appUrl -match '[\s()<>"''`]' -or $release.appUrl -match '(?i)(token|secret|password|signature|access_key)=') {
        throw 'Invalid releaseAppUrl; use the web app''s https address on azurewebsites.net without credentials, a path or query parameters.'
    }
    if ($release.repository -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' -or
        $release.goodVersion -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$' -or $release.badVersion -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$' -or
        $release.responsePlan -notmatch '^[a-z][a-z0-9-]{1,79}$' -or
        $release.responsePlan -in @($context['containerResponsePlan'], $context['lobResponsePlan']) -or
        ($context.Contains('sql') -and $release.responsePlan -ceq $context.sql.responsePlan)) {
        throw 'Invalid T12 repository, version or response plan contract.'
    }
}
$actModules = @()
$moduleSwitches = @(Get-SreSwitchList -Kind module -Catalog $catalog)
if ($context.Contains('acts')) {
    $actModules = @($context.acts)
    if ($context.acts -isnot [Collections.IList] -or $actModules.Count -lt 1 -or
        @($actModules | Where-Object { $_ -isnot [string] -or $_ -cnotin $moduleSwitches }).Count -or
        @($actModules | Select-Object -Unique).Count -ne $actModules.Count) {
        throw "acts must be a list of one or more of $(($moduleSwitches[0..($moduleSwitches.Count - 2)]) -join ', ') and $($moduleSwitches[-1]), each once."
    }
    if ('PROACTIVE' -in $actModules -and -not $context.Contains('release')) {
        throw 'PROACTIVE needs the release (T12) section: the drift scan reads the ticketing web app.'
    }
}
if ($scenarioMode) {
    # The sections and the list must say the same thing, so a guide never shows a scene its own context cannot fill in.
    $listedModules = @($selectedSwitches | Where-Object { $_ -in $moduleSwitches })
    if (('SQL' -in $selectedSwitches) -ne $context.Contains('sql')) { throw "$listSource and the sql section disagree: list SQL exactly when the context has a sql section." }
    if (('T12' -in $selectedSwitches) -ne $context.Contains('release')) { throw "$listSource and the release section disagree: list T12 exactly when the context has a release section." }
    if ($context.Contains('acts') -and (@($actModules | Sort-Object) -join ',') -cne (@($listedModules | Sort-Object) -join ',')) { throw "$listSource and acts disagree: list the same act modules in both, or leave acts out." }
    $actModules = $listedModules
    $missingSwitches = @(Get-SreSwitchRequirementError -Switches $selectedSwitches -Catalog $catalog)
    if ($missingSwitches.Count) { throw "$listSource is incomplete: $($missingSwitches[0].Message)" }
}
foreach ($key in $resources.Keys) {
    $scope = "/subscriptions/$($context.subscriptionId)/resourceGroups/$($context.resourceGroups[$resources[$key][0]])/providers/$($resources[$key][1])/"
    if ($context[$key] -notmatch ('^' + [regex]::Escape($scope) + '[A-Za-z0-9][A-Za-z0-9._-]*$')) {
        throw "Invalid $key; resource must match the explicit subscription, group and resource type."
    }
}
foreach ($key in @('agentUrl', 'applicationUrl')) {
    if (-not $context.Contains($key)) { continue }
    $uri = $null
    if (-not [Uri]::TryCreate($context[$key], [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or
        $context[$key] -match '[\s()<>"''`]' -or $context[$key] -match '(?i)(token|secret|password|signature|access_key)=') {
        throw "Invalid $key; use an HTTPS resource URL without credentials, query parameters or Markdown delimiters."
    }
    if ($key -eq 'agentUrl' -and $uri.Host -notin @('portal.azure.com', 'sre.azure.com')) {
        throw 'agentUrl must be the actual Azure portal or SRE portal resource link saved during setup.'
    }
    if ($key -eq 'agentUrl' -and $uri.Host -eq 'portal.azure.com') {
        $agentId = "/subscriptions/$($context.subscriptionId)/resourceGroups/$($context.resourceGroups.sre)/providers/Microsoft.App/agents/$($context.agentName)"
        if ([Uri]::UnescapeDataString($uri.AbsoluteUri).IndexOf($agentId, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'agentUrl targets a different agent or subscription.'
        }
    }
    if ($key -eq 'applicationUrl' -and $uri.Fragment) { throw 'applicationUrl must not have a fragment.' }
}
function Get-RelativeLink([string]$Path) {
    $relative = [IO.Path]::GetRelativePath($outputDirectory, [IO.Path]::GetFullPath($Path))
    if ([IO.Path]::IsPathRooted($relative)) { throw 'Linked guide must be on the same filesystem volume.' }
    return (($relative -split '[\\/]') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
}
$values = @{}
foreach ($key in @('recordedAtUtc', 'subscriptionId', 'tenantId', 'agentName', 'agentUrl', 'applicationUrl', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource', 'arcMachineResourceId', 'logAnalyticsWorkspaceId')) {
    if ($context.Contains($key)) { $values[$key] = $context[$key] }
}
foreach ($key in $resources.Keys) {
    $values[$key + 'Url'] = 'https://portal.azure.com/#resource' + $context[$key]
    $values[$key + 'Name'] = ($context[$key] -split '/')[-1]
}
$values.arcStep = 'The Arc section is separate. If the companion Arc guide is absent, skip that section and continue here only once Arc readiness is confirmed.'
if ($context.Contains('companionArcRunsheetPath')) {
    $companion = $context.companionArcRunsheetPath
    if ($companion -isnot [string] -or -not [IO.Path]::IsPathFullyQualified($companion)) {
        throw 'companionArcRunsheetPath must be an explicit absolute path, or omitted.'
    }
    if (Test-Path -LiteralPath $companion -PathType Leaf) {
        $values.arcStep = 'Complete [the Arc section](' + (Get-RelativeLink $companion) + ') first, then continue here.'
    }
}
$values.incidentGuideUrl = Get-RelativeLink (Join-Path $root 'docs\t09-native-containerapp-closed-loop.md')
$values.lifecycleGuideUrl = Get-RelativeLink (Join-Path $root 'docs\sre-response-plan-automation.md')
$values.sqlPlanRow = ''
if ($context.Contains('sql')) {
    $values.sqlPlanRow = $sql.responsePlan
    $values.sqlPlanSignal = $sql.alertTitleContains
    $values.sqlPlanCheck = 'On, Azure Monitor, Sev2, Review, three-hour cooldown'
    $values.sqlEventSource = $sql.eventSource
    $values.sqlMachineResourceId = $sql.machineResourceId
}
if ($context.Contains('release')) {
    $values.releasePlanRow = $release.responsePlan
    $values.releaseAppName = ($release.appResourceId -split '/')[-1]
    $values.releaseAppResourceIdUrl = 'https://portal.azure.com/#resource' + $release.appResourceId
    $values.releaseAppUrl = $release.appUrl
    $values.releaseRepository = $release.repository
    $values.releaseGoodVersion = $release.goodVersion
    $values.releaseBadVersion = $release.badVersion
    $values.releaseResponsePlan = $release.responsePlan
    $values.releaseGuideUrl = Get-RelativeLink (Join-Path $root 'docs\t12-friday-release.md')
}
$values.askGuideUrl = Get-RelativeLink (Join-Path $root 'docs\ask-anything.md')
$values.memoryGuideUrl = Get-RelativeLink (Join-Path $root 'docs\it-remembers.md')
$values.proactiveGuideUrl = Get-RelativeLink (Join-Path $root 'docs\proactive-checks.md')
$values.arcGuideUrl = Get-RelativeLink (Join-Path $root 'docs\arc-server-room.md')
$values.costGuideUrl = Get-RelativeLink (Join-Path $root 'docs\sre-cost-and-demo-fidelity.md')
$configured = { param($on) if ($on) { 'configured' } else { 'not configured' } }
$values.askStatus = & $configured ('ASK' -in $actModules)
$values.memoryStatus = & $configured ('MEMORY' -in $actModules)
$values.proactiveStatus = & $configured ('PROACTIVE' -in $actModules)
$values.arcStatus = & $configured ('ARC' -in $actModules)
$values.releaseStatus = & $configured ('T12' -in $selectedSwitches)
# Without the walk-through there is no application to return to, and the close is not step 7.
# The full walk-through keeps its steps 1 to 7 (the companion Arc guide splices them); a partial one numbers the steps it has.
$closeNumber = (Get-SreRunsheetNumbering -T09 ('T09' -in $selectedSwitches -or -not $scenarioMode) -T11 ('T11' -in $selectedSwitches -or -not $scenarioMode) -Sql ('SQL' -in $selectedSwitches -or -not $scenarioMode)).Steps['close']
$values.closeHeading = if ($hasWalkthrough) { "$closeNumber. Close" } else { 'Close' }
$values.closeReturn = if ($hasWalkthrough -and $context.Contains('applicationUrl') -and ('T09' -in $selectedSwitches -or -not $scenarioMode)) { "Return to [the application]($($context.applicationUrl)).`n`n" } else { '' }
# The guide is assembled from config/runsheet: only the scenarios you selected, in running order (see New-PresenterRunsheet's help).
$template = Get-SreRunsheetTemplate -Switches $selectedSwitches -Compatibility:(-not $scenarioMode) -Depth $fridayDepth -Catalog $catalog -RepoRoot $root
$template = [regex]::Replace($template, '\{\{diagram:([a-z0-9-]+)\}\}', { param($match) Get-RelativeLink (Join-Path $root "docs\scenarios\out\$($match.Groups[1].Value).html") })
$rendered = [regex]::Replace($template, '\{\{([A-Za-z]+)\}\}', {
    param($match)
    if (-not $values.ContainsKey($match.Groups[1].Value)) { throw "Unknown template field $($match.Value)." }
    return [string]$values[$match.Groups[1].Value]
})
if ($rendered -match '\{\{|\}\}') { throw 'Unresolved presenter template field.' }
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
[IO.File]::WriteAllText($outputPath, $rendered, [Text.UTF8Encoding]::new($false))
Write-Output $outputPath
