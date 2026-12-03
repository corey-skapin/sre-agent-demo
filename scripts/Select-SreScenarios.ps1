#Requires -Version 7.4
<#
.SYNOPSIS
Lists, describes, recommends and selects demo scenarios from the catalog (config/scenarios/catalog.json). Offline: no Azure calls.

.DESCRIPTION
-List      one line per scenario: name, pitch, status, needs, time and Approve clicks.
-Describe  everything you need to decide on one scenario: the questions to ask the customer, when it fits and when it does not,
           what it costs, lead times, and what you can and cannot claim.
-Signals   ranks the scenarios for a customer. Give chooser ids (for example exec, ops, infra, security-story), servers-arc,
           github-yes, no-preview, existing-only, time:<minutes>, or signal tags from the catalog. The score is the one the
           "Help me choose" panel in the diagram gallery uses (docs/scenarios/out/index.html).
-Select    resolves the scenarios you name (adding what each one requires), writes sre.requiredScenarios into your private
           skin file (-SkinPath) and prints what will be built, lead times, cost, Approve clicks, what is still to build and
           any preview features. It refuses a scenario that is not built yet unless you pass -AllowUnbuilt, and it never
           writes a switch that is not built (one the skin cannot accept yet, or one that is registered but whose catalog state is
           to-build, which the build scripts refuse). It never writes to a file git tracks.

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
# -List is also what you get with no parameters.
$null = $List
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
function Get-StatusText($s) { "$(Get-SreStateLabel -State $s.status.state -Catalog $catalog)" + $(if ($s.status.preview -or @($s.needs['previewFeatures']).Count) { ', preview feature' } else { '' }) }
function Get-CanonicalPath([string]$Path) {
    # One form for every path, so a short 8.3 name, a relative '..' segment or a link cannot make the same file look like a different one.
    $full = [IO.Path]::GetFullPath($Path)
    if ($IsWindows -and $full.Contains('~')) {
        try {
            if (-not ('SreSelectNative' -as [type])) {
                Add-Type -Namespace '' -Name 'SreSelectNative' -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint bufferLength);'
            }
            $builder = [Text.StringBuilder]::new(32768)
            if ([SreSelectNative]::GetLongPathName($full, $builder, [uint32]$builder.Capacity) -gt 0) { $full = $builder.ToString() }
        } catch { Write-Verbose "Could not expand short names in ${full}: $($_.Exception.Message)" }
    }
    $separator = [IO.Path]::DirectorySeparatorChar
    $current = [IO.Path]::GetPathRoot($full)
    foreach ($segment in $full.Substring($current.Length).Split($separator, [StringSplitOptions]::RemoveEmptyEntries)) {
        $current = Join-Path $current $segment
        if (-not (Test-Path -LiteralPath $current)) { continue }
        $item = Get-Item -LiteralPath $current -Force
        if ($item.LinkTarget) {
            $target = $item.ResolveLinkTarget($true)
            if ($target) { $current = $target.FullName }
        }
    }
    return $current.TrimEnd('\', '/')
}
function Get-SkinWriteRefusal([string]$FullPath) {
    # Returns why this file must not be written, or $null when it may be. It fails closed: when it cannot tell, it refuses.
    $separator = [IO.Path]::DirectorySeparatorChar
    $root = Get-CanonicalPath $repoRoot
    $FullPath = Get-CanonicalPath $FullPath
    # A file named like a shipped skin, in a folder named config that holds the skin schema, is refused wherever the repo appears to be.
    $leaf = Split-Path $FullPath -Leaf
    $folder = Split-Path $FullPath -Parent
    if ($leaf -match '(^|\.)demo-skin\.json$|~' -and (Split-Path $folder -Leaf) -ieq 'config' -and (Test-Path -LiteralPath (Join-Path $folder 'demo-skin.schema.json'))) {
        $shownAs = if ($FullPath.StartsWith($root + $separator, [StringComparison]::OrdinalIgnoreCase)) { [IO.Path]::GetRelativePath($root, $FullPath) } else { $leaf }
        return "Refusing to write to ${shownAs}: it is a skin this repo ships as a template. Copy it to a private folder outside the repo as sre-skin.json and pass that."
    }
    if (-not $FullPath.StartsWith($root + $separator, [StringComparison]::OrdinalIgnoreCase)) { return $null }
    $relative = [IO.Path]::GetRelativePath($root, $FullPath)
    $shipped = @('config\demo-skin.json') + @(Get-ChildItem -LiteralPath (Join-Path $root 'config') -Filter '*.demo-skin.json' -File -ErrorAction SilentlyContinue | ForEach-Object { "config\$($_.Name)" })
    if (($shipped | ForEach-Object { $_.Replace('\', [string]$separator) }) -contains $relative) {
        return "Refusing to write to ${relative}: it is a skin this repo ships as a template. Copy it to a private folder outside the repo as sre-skin.json and pass that."
    }
    $git = Get-Command git -ErrorAction SilentlyContinue
    $ownRepo = $false
    if ($git) {
        $top = (& git -C $root rev-parse --show-toplevel 2>$null)
        if ($LASTEXITCODE -eq 0 -and $top) { $ownRepo = ((Get-CanonicalPath $top) -ieq $root) }
    }
    if ($ownRepo) {
        & git -C $root ls-files --error-unmatch -- $relative 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return "Refusing to write to ${relative}: git tracks it. Keep your skin in a private folder outside the repo." }
        & git -C $root check-ignore -q -- $relative 2>$null
        if ($LASTEXITCODE -eq 0) { return $null }
        return "Refusing to write to ${relative}: it is inside the repo and git does not ignore it. Keep your skin in a private folder outside the repo, or under .local/."
    }
    # No git repository of its own (a zip download or exported copy), or git is missing: only the ignored .local folder is known to be private.
    if ($relative.StartsWith('.local' + $separator, [StringComparison]::OrdinalIgnoreCase)) { return $null }
    return "Refusing to write to ${relative}: this folder is not a git repository (or git is missing), so I cannot tell whether the file is tracked. Keep your skin outside the repo, or under .local/."
}
function Write-BulletList([string]$Heading, [object[]]$Items) {
    if (-not @($Items).Count) { return }
    ''; $Heading
    foreach ($item in $Items) { "  - $item" }
}

if ($PSCmdlet.ParameterSetName -eq 'List') {
    foreach ($s in $scenarios) {
        "$($s.name) ($($s.id))"
        "  $($s.pitch)"
        "  State: $(Get-StatusText $s)"
        "  Needs: $(Get-SreScenarioNeedsText -Scenario $s)"
        "  Build: $(Get-SreFirstSentence $s.run.buildTime)"
        "  Run: $(Get-SreFirstSentence $s.run.runTime)"
        "  Approve clicks: $($s.run.approveClicks)"
        ''
    }
    return
}

if ($PSCmdlet.ParameterSetName -eq 'Describe') {
    $s = Get-Scenario $Describe
    "$($s.name) ($($s.id))"
    $s.pitch
    ''
    "Status: $(Get-StatusText $s). $($s.status.summary)"
    "Switches: $($s.switches -join ', ')$(if (-not (Test-SreScenarioBuilt -Scenario $s -Catalog $catalog).Built) { ' (not built as a switch yet; Select refuses it)' })"
    "Needs: $(Get-SreScenarioNeedsText -Scenario $s)"
    "Arc estate: $(if ($s.needs.arc.today) { 'needed today' } else { 'not needed today' })$(if ($s.needs.arc.target -eq $false -and $s.needs.arc.today) { '; the target design can run it on a small stand-alone base' })"
    if ($s.needs.arc['note']) { "  $($s.needs.arc.note)" }
    Write-BulletList 'Questions to ask the customer:' $s.fit.questions
    Write-BulletList 'Good when:' $s.fit.goodWhen
    Write-BulletList 'Poor when:' $s.fit.poorWhen
    Write-BulletList 'Audience:' $s.fit.audience
    ''
    'Time and cost:'
    "  Build: $($s.run.buildTime)"
    "  Run: $($s.run.runTime)"
    if ($s.run['leadTime']) { "  Lead time: $($s.run.leadTime)" }
    if ($s.run['resetTime']) { "  Reset: $($s.run.resetTime)" }
    "  Approve clicks: $($s.run.approveClicks)"
    "  Cost: $(if ($s.run['cost']) { $s.run.cost } else { 'Not stated in the catalog.' })"
    Write-BulletList 'You do:' $s.run.humanSteps
    Write-BulletList 'You can claim:' $s.value.canClaim
    Write-BulletList 'You must not claim:' $s.value.mustNotClaim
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
$refusal = Get-SkinWriteRefusal -FullPath $fullSkinPath
if ($refusal) { throw $refusal }

$switches = @($resolved.BuildableSwitches)
$skipped = @($resolved.Switches | Where-Object { $_ -notin $switches })
$original = [IO.File]::ReadAllText($fullSkinPath)
$array = '[' + (($switches | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ']'
$matcher = [regex]::new('("requiredScenarios"\s*:\s*)\[[^\]]*\]')
$addedSre = $false
if (-not $switches.Count) {
    $updated = $null
} elseif ($matcher.Matches($original).Count -eq 1) {
    # Exactly one such key: change it in place and leave the rest of the file as you wrote it.
    $evaluator = [Text.RegularExpressions.MatchEvaluator] { param($m) $m.Groups[1].Value + $array }
    $updated = $matcher.Replace($original, $evaluator, 1)
} else {
    # None, or more than one (another section may carry the same key name): set sre.requiredScenarios and nothing else.
    $skin = $original | ConvertFrom-Json -Depth 30
    if (-not $skin.PSObject.Properties['sre']) { $skin | Add-Member -NotePropertyName sre -NotePropertyValue ([pscustomobject]@{}); $addedSre = $true }
    $skin.sre | Add-Member -NotePropertyName requiredScenarios -NotePropertyValue $switches -Force
    $updated = ($skin | ConvertTo-Json -Depth 30) + "`n"
}

"Selected: $(($resolved.Scenarios | ForEach-Object { "$($_.Name) ($($_.Id)$(if ($_.Reason -ne 'asked for') { ', ' + $_.Reason }))" }) -join '; ')"
"sre.requiredScenarios: $(if ($switches.Count) { $switches -join ', ' } else { '(nothing to write)' })"
if ($skipped.Count) { "Not written, because the skin does not accept them yet: $($skipped -join ', '). A switch the catalog registers but marks to-build is refused by every build script until it is built." }
if ($updated -and $PSCmdlet.ShouldProcess($fullSkinPath, "set sre.requiredScenarios to $($switches -join ', ')")) {
    [IO.File]::WriteAllText($fullSkinPath, $updated, [Text.UTF8Encoding]::new($false))
    "Wrote $fullSkinPath"
} elseif ($updated) {
    "Preview only: $fullSkinPath is unchanged."
}

if ($updated -and $addedSre) { 'Your skin had no "sre" section, so I added one with only requiredScenarios. Copy the rest (accessLevel, targetArcMachine and so on) from config\demo-skin.json.' }
if ($updated) {
    $schemaPath = Join-Path $repoRoot 'config\demo-skin.schema.json'
    $errs = $null
    $valid = Test-Json -Json $updated -SchemaFile $schemaPath -ErrorAction SilentlyContinue -ErrorVariable errs
    if (-not $valid) {
        # The schema repeats itself for every list entry; keep one line per distinct gap.
        $gaps = @($errs | ForEach-Object { $_.Exception.Message -replace '\\u0022', '"' -replace '^The JSON is not valid with the schema: ', '' } |
                Where-Object { $_ -notmatch '^Expected |should contain at least' } | Select-Object -Unique)
        Write-BulletList 'Your skin will not load yet. Fill these in first (each scenario page says how):' $gaps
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
'Still to build'
$gaps = @($resolved.Scenarios | Where-Object { $_.Scenario.status.state -ne 'existing' })
if ($gaps.Count) {
    foreach ($r in $gaps) { "  $($r.Name) ($(Get-SreStateLabel -State $r.Scenario.status.state -Catalog $catalog)): $($r.Scenario.status.summary)" }
} else {
    '  Nothing: every selected scenario exists. Rehearse each one on your build before you present; what has run live is in docs/status-and-evidence.md.'
}
$previews = @($resolved.Scenarios | Where-Object { $_.Scenario.status.preview -or @($_.Scenario.needs['previewFeatures']).Count })
''
'Preview features'
if ($previews.Count) {
    foreach ($r in $previews) { "  $($r.Name): $(if (@($r.Scenario.needs['previewFeatures']).Count) { @($r.Scenario.needs.previewFeatures) -join '; ' } else { 'relies on a preview feature' })" }
} else {
    '  None.'
}
