#Requires -Version 7.4
<#
.SYNOPSIS
Lists, describes, recommends and selects demo scenarios from the catalog (config/scenarios/catalog.json). Offline: no Azure calls.

.DESCRIPTION
-List      one line per scenario: name, pitch, status, needs, time and Approve clicks.
-Describe  everything you need to decide on one scenario: the questions to ask the customer, when it fits and when it does not,
           what it costs, lead times, and what you can and cannot claim.
-Signals   ranks the scenarios for a customer. Give chooser ids (for example exec, ops, infra, security-story), servers-arc,
           github-yes, no-preview, proven-only, time:<minutes>, or signal tags from the catalog. The score is the one the
           "Help me choose" panel in the diagram gallery uses (docs/scenarios/out/index.html).
-Select    resolves the scenarios you name (adding what each one requires), writes sre.requiredScenarios into your private
           skin file (-SkinPath) and prints what will be built, lead times, cost, Approve clicks, what is not yet proven and
           any preview features. It refuses a scenario that is not built yet unless you pass -AllowUnbuilt, and it never
           writes a switch the skin cannot accept yet. It never writes to a file git tracks.

.EXAMPLE
.\scripts\Select-SreScenarios.ps1 -List

.EXAMPLE
.\scripts\Select-SreScenarios.ps1 -Signals ops, infra, servers-arc, no-preview

.EXAMPLE
.\scripts\Select-SreScenarios.ps1 -Select base-investigations, server-room -SkinPath <PRIVATE_LAB_FOLDER>\sre-skin.json -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'List')]
param(
    [Parameter(ParameterSetName = 'List')][switch]$List,
    [Parameter(ParameterSetName = 'Describe', Mandatory)][string]$Describe,
    [Parameter(ParameterSetName = 'Select', Mandatory)][string[]]$Select,
    [Parameter(ParameterSetName = 'Signals', Mandatory)][string[]]$Signals,
    [Parameter(ParameterSetName = 'Select', Mandatory)][string]$SkinPath,
    [Parameter(ParameterSetName = 'Select')][switch]$AllowUnbuilt,
    [string]$CatalogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
if (-not $CatalogPath) { $CatalogPath = Get-SreScenarioCatalogPath -RepoRoot $repoRoot }
$catalog = Get-SreScenarioCatalog -Path $CatalogPath
$problems = @(Test-SreScenarioCatalog -Catalog $catalog -RepoRoot $repoRoot)
if ($problems.Count) { throw "The scenario catalog is not valid:`n  $($problems -join "`n  ")" }
$scenarios = @($catalog.scenarios | Sort-Object { [int]$_.order })

function Get-Scenario([string]$Id) {
    $found = @($scenarios | Where-Object { $_.id -eq $Id })
    if (-not $found.Count) { throw "Unknown scenario '$Id'. Known scenarios: $(($scenarios | ForEach-Object { $_.id }) -join ', ')." }
    return $found[0]
}
function Get-StatusText($s) { "$(Get-SreEvidenceLabel -Evidence $s.status.evidence -Catalog $catalog)" + $(if ($s.status.preview -or @($s.needs['previewFeatures']).Count) { ', preview feature' } else { '' }) }
function Get-TimeText($s) { "build: $(Get-SreFirstSentence $s.run.buildTime) run: $(Get-SreFirstSentence $s.run.runTime)" }
function Write-Bullets([string]$Heading, [object[]]$Items) {
    if (-not @($Items).Count) { return }
    ''; $Heading
    foreach ($item in $Items) { "  - $item" }
}

if ($PSCmdlet.ParameterSetName -eq 'List') {
    foreach ($s in $scenarios) {
        "$($s.id) | $($s.name) | $($s.pitch) | status: $(Get-StatusText $s) | needs: $(Get-SreScenarioNeedsText -Scenario $s -Catalog $catalog) | time: $(Get-TimeText $s) | Approve clicks: $($s.run.approveClicks)"
    }
    return
}

if ($PSCmdlet.ParameterSetName -eq 'Describe') {
    $s = Get-Scenario $Describe
    "$($s.name) ($($s.id))"
    $s.pitch
    ''
    "Status: $(Get-StatusText $s). $($s.status.summary)"
    if ($s.status['lastRunLive']) { "Last run live: $($s.status.lastRunLive)" }
    "Switches: $($s.switches -join ', ')$(if (-not (Test-SreScenarioBuilt -Scenario $s -Catalog $catalog).Built) { ' (not built as a switch yet; Select refuses it)' })"
    "Needs: $(Get-SreScenarioNeedsText -Scenario $s -Catalog $catalog)"
    "Arc estate: $(if ($s.needs.arc.today) { 'needed today' } else { 'not needed today' })$(if ($s.needs.arc.target -eq $false -and $s.needs.arc.today) { '; the target design can run it on a small stand-alone base' })"
    if ($s.needs.arc['note']) { "  $($s.needs.arc.note)" }
    Write-Bullets 'Questions to ask the customer:' $s.fit.questions
    Write-Bullets 'Good when:' $s.fit.goodWhen
    Write-Bullets 'Poor when:' $s.fit.poorWhen
    Write-Bullets 'Audience:' $s.fit.audience
    ''
    'Time and cost:'
    "  Build: $($s.run.buildTime)"
    "  Run: $($s.run.runTime)"
    if ($s.run['leadTime']) { "  Lead time: $($s.run.leadTime)" }
    if ($s.run['resetTime']) { "  Reset: $($s.run.resetTime)" }
    "  Approve clicks: $($s.run.approveClicks)"
    "  Cost: $(if ($s.run['cost']) { $s.run.cost } else { 'Not stated in the catalog.' })"
    Write-Bullets 'You do:' $s.run.humanSteps
    Write-Bullets 'You can claim:' $s.value.canClaim
    Write-Bullets 'You must not claim:' $s.value.mustNotClaim
    $doc = Get-SreScenarioDocPath -Scenario $s
    ''
    "Page: $(if ($doc) { $doc } else { 'not written yet' })"
    "Diagram: docs/scenarios/out/$($s.id).html"
    return
}

if ($PSCmdlet.ParameterSetName -eq 'Signals') {
    $tokens = @($Signals | ForEach-Object { $_ -split ',' } | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
    $ranked = @(Get-SreScenarioRanking -Tokens $tokens -Catalog $catalog)
    "Ranked for: $($tokens -join ', ')"
    $place = 0
    foreach ($r in $ranked) {
        $place++
        "$place. $($r.Id) | $($r.Name) | score $($r.Total) | $(Get-StatusText $r.Scenario)"
        foreach ($part in $r.Parts) { "     $(if ($part.Points -ge 0) { '+' })$($part.Points): $($part.Text)" }
    }
    ''
    'The score is a simple count and a starting point. Say why you recommend each one, and what it costs and needs.'
    return
}

# Select
$ids = @($Select | ForEach-Object { $_ -split ',' } | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })
if (-not $ids.Count) { throw 'Name at least one scenario id. Run -List to see them.' }
$resolved = Resolve-SreScenarioSelection -Ids $ids -AllowUnbuilt:$AllowUnbuilt -Catalog $catalog
if ($resolved.Errors.Count) { throw ($resolved.Errors -join "`n") }

if (-not (Test-Path -LiteralPath $SkinPath -PathType Leaf)) {
    throw "Skin file not found: ${SkinPath}. Copy config\demo-skin.json to your private folder as sre-skin.json first, then run this again."
}
$fullSkinPath = (Resolve-Path -LiteralPath $SkinPath).ProviderPath
$insideRepo = $fullSkinPath.StartsWith($repoRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
if ($insideRepo) {
    $relative = [IO.Path]::GetRelativePath($repoRoot, $fullSkinPath)
    $tracked = $true
    if (Get-Command git -ErrorAction SilentlyContinue) {
        & git -C $repoRoot ls-files --error-unmatch -- $relative 2>$null | Out-Null
        $tracked = $LASTEXITCODE -eq 0
    }
    if ($tracked) { throw "Refusing to write to ${relative}: git tracks it, or git is not available to check. Keep your skin in a private folder outside the repo (.local/ is ignored by git)." }
}

$switches = @($resolved.BuildableSwitches)
$skipped = @($resolved.Switches | Where-Object { $_ -notin $switches })
$original = [IO.File]::ReadAllText($fullSkinPath)
$array = '[' + (($switches | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ']'
$pattern = '("requiredScenarios"\s*:\s*)\[[^\]]*\]'
if (-not $switches.Count) {
    $updated = $null
} elseif ([regex]::IsMatch($original, $pattern)) {
    $updated = [regex]::Replace($original, $pattern, { param($m) $m.Groups[1].Value + $array }, 1)
} else {
    $skin = $original | ConvertFrom-Json -Depth 30
    $skin.sre | Add-Member -NotePropertyName requiredScenarios -NotePropertyValue $switches -Force
    $updated = ($skin | ConvertTo-Json -Depth 30) + "`n"
}

"Selected: $(($resolved.Scenarios | ForEach-Object { "$($_.Name) ($($_.Id)$(if ($_.Reason -ne 'asked for') { ', ' + $_.Reason }))" }) -join '; ')"
"sre.requiredScenarios: $(if ($switches.Count) { $switches -join ', ' } else { '(nothing to write)' })"
if ($skipped.Count) { "Not written, because the skin does not accept them yet: $($skipped -join ', ')." }
if ($updated -and $PSCmdlet.ShouldProcess($fullSkinPath, "set sre.requiredScenarios to $($switches -join ', ')")) {
    [IO.File]::WriteAllText($fullSkinPath, $updated, [Text.UTF8Encoding]::new($false))
    "Wrote $fullSkinPath"
} elseif ($updated) {
    "Preview only: $fullSkinPath is unchanged."
}

if ($updated) {
    $schemaPath = Join-Path $repoRoot 'config\demo-skin.schema.json'
    $errs = $null
    $valid = Test-Json -Json $updated -SchemaFile $schemaPath -ErrorAction SilentlyContinue -ErrorVariable errs
    if (-not $valid) {
        # The schema repeats itself for every list entry; keep one line per distinct gap.
        $gaps = @($errs | ForEach-Object { $_.Exception.Message -replace '\\u0022', '"' -replace '^The JSON is not valid with the schema: ', '' } |
                Where-Object { $_ -notmatch '^Expected |should contain at least' } | Select-Object -Unique)
        Write-Bullets 'Your skin will not load yet. Fill these in first (each scenario page says how):' $gaps
    }
}

''
'What will be built'
foreach ($r in $resolved.Scenarios) {
    $s = $r.Scenario
    $new = @($s.build.resources | Where-Object { $_.state -in 'new', 'agent' } | ForEach-Object { $_.name })
    "  $($s.name): $(if ($new.Count) { $new -join '; ' } else { 'nothing new' })"
}
''
'Lead times'
foreach ($r in $resolved.Scenarios) {
    $s = $r.Scenario
    "  $($s.name): build $(Get-SreFirstSentence $s.run.buildTime)$(if ($s.run['leadTime']) { ' Lead time: ' + (Get-SreFirstSentence $s.run.leadTime) })"
}
''
'Cost'
'  The SRE agent bills 4 Azure Agent Units per hour from creation until you delete it, even when stopped. Build it before you present and park it afterwards (docs/sre-cost-and-demo-fidelity.md).'
foreach ($r in $resolved.Scenarios) { if ($r.Scenario.run['cost']) { "  $($r.Name): $($r.Scenario.run.cost)" } }
''
'Approve clicks (you click each one in the SRE portal; nothing approves it for you)'
$clickTotal = 0
foreach ($r in $resolved.Scenarios) {
    $clicks = [string]$r.Scenario.run.approveClicks
    "  $($r.Name): $clicks"
    $first = [regex]::Match($clicks, '^\s*(\d+)')
    if ($first.Success) { $clickTotal += [int]$first.Groups[1].Value }
}
"  Counting the first number on each line: $clickTotal (read each line for the variants)."
''
'Not yet proven'
$gaps = @($resolved.Scenarios | Where-Object { $_.Scenario.status.evidence -ne 'proven' })
if ($gaps.Count) {
    foreach ($r in $gaps) { "  $($r.Name) ($(Get-SreEvidenceLabel -Evidence $r.Scenario.status.evidence -Catalog $catalog)): $($r.Scenario.status.summary)" }
} else {
    '  Every selected scenario has run live. Each still needs one rehearsal on your build; see the page for what was and was not shown.'
}
$previews = @($resolved.Scenarios | Where-Object { $_.Scenario.status.preview -or @($_.Scenario.needs['previewFeatures']).Count })
''
'Preview features'
if ($previews.Count) {
    foreach ($r in $previews) { "  $($r.Name): $(if (@($r.Scenario.needs['previewFeatures']).Count) { @($r.Scenario.needs.previewFeatures) -join '; ' } else { 'relies on a preview feature' })" }
} else {
    '  None.'
}
