Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreScenarios.psm1')

# Assembles the presenter guide template from the fragments in config/runsheet, for the scenarios you selected.
# Which fragment belongs to which scenario, and where it sits, is the catalog's runsheet block. This module only reads files; it calls no Azure.
# New-PresenterRunsheet.ps1 fills the {{values}} afterwards. Conventions: tests/golden/runsheet holds the rendered guides this must keep producing.
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# The staged running order and its packages sit after the walk-through (order 10) and before the acts (order 30 and up).
$script:PackagesOrder = 20

# What an older saved guide said where a scenario was left out. Kept word for word so a context that predates "requiredScenarios" renders as before.
$script:SkipNotes = @{
    sql = 'SQL is not configured in this saved guide. Skip the SQL scene until setup has verified its engine, signal and SRE route; do not infer readiness from source defaults.'
    T12 = 'The Friday release (T12) is not configured in this saved guide. Skip it until setup has deployed the ticketing workload and readiness passes its T12 rows; do not infer readiness from source defaults.'
}
$script:ActNames = @{ ASK = 'Act 1 (ask it anything)'; MEMORY = 'Act 3 (it remembers)'; PROACTIVE = 'Act 4 (it works when nothing is broken)'; ARC = 'Act 6 (the server room)' }
$script:ExecutiveCutNote = 'There is no executive cut in this saved guide. It is built from the Friday release and the governance deck, so it needs the Friday release and the `PROACTIVE` module.'
$script:SecurityCutNote = "There is no security cut in this saved guide. It is built from the Friday release's trust beat and the red-team scenario, which this saved guide did not select, so there is nothing to run."
$script:NoPackagesNote = 'There is no running order in this saved guide. The staged 40 minutes, the executive cut and the security cut are built from the acts (`ASK`, `MEMORY`, `PROACTIVE`, `ARC`) and the Friday release, so they need those scenarios.'

function Read-SreRunsheetFragment {
    param([Parameter(Mandatory)][string]$File, [string]$RepoRoot = $script:RepoRoot)
    if ($File -notmatch '^[A-Za-z0-9_][A-Za-z0-9._-]*\.md$') { throw "Not a runsheet fragment name: $File" }
    $path = Join-Path (Join-Path $RepoRoot 'config') (Join-Path 'runsheet' $File)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Runsheet fragment not found: config/runsheet/$File" }
    # Fragments are LF in the repo; a Windows checkout may turn them into CRLF, so normalise before joining.
    return ([IO.File]::ReadAllText($path) -replace "`r`n", "`n")
}

function Get-SreRunsheetSwitchList {
    <#
    .SYNOPSIS
    The switches a saved context turns on. A context with a requiredScenarios list uses it; an older one is read the way it always was:
    the base investigations (T09 and T11) always, SQL when it has a sql section, T12 when it has a release section, and the acts it lists.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Context, [object]$Catalog = (Get-SreScenarioCatalog))
    if ($Context.Contains('requiredScenarios')) { return @($Context.requiredScenarios) }
    $switches = @(Get-SreScenarioDefaultSwitch -Catalog $Catalog)
    if ($Context.Contains('sql')) { $switches += 'SQL' }
    if ($Context.Contains('release')) { $switches += 'T12' }
    if ($Context.Contains('acts')) { $switches += @($Context.acts) }
    return @($switches | Select-Object -Unique)
}

function Join-SreNatural {
    # "a", "a and b", "a, b and c".
    param([string[]]$Items)
    $Items = @($Items)
    if ($Items.Count -le 1) { return ($Items -join '') }
    return ((@($Items | Select-Object -First ($Items.Count - 1)) -join ', ') + ' and ' + $Items[-1])
}

function Get-SreRunsheetNumbering {
    <#
    .SYNOPSIS
    The step numbers of the walk-through for the T09, T11 and SQL flags, and the numbers of the items in its "Live faults" sequence.
    Steps that do not apply are left out and the rest renumber, so the full walk-through keeps the steps 1 to 7 the companion Arc guide splices.
    #>
    param([bool]$T09, [bool]$T11, [bool]$Sql)
    $steps = [ordered]@{}
    $n = 0
    foreach ($step in 'pickup', 'healthy', 'response', 'existing', 'investigate', 'optional', 'close') {
        $on = switch ($step) { 'healthy' { $T09 } 'investigate' { $T11 -or $Sql } 'optional' { $T09 } default { $true } }
        if ($on) { $n++; $steps[$step] = $n }
    }
    $sequence = [ordered]@{}
    $n = 0
    foreach ($item in 'prepare', 'fire', 't09', 'restore') {
        $on = switch ($item) { 'fire' { $T11 -or $Sql } 't09' { $T09 } default { $true } }
        if ($on) { $n++; $sequence[$item] = $n }
    }
    [pscustomobject]@{ Steps = $steps; Sequence = $sequence }
}

function Get-SreWalkthroughPhrase {
    <#
    .SYNOPSIS
    The few connecting phrases of the walk-through that depend on which of T09 (Container App), T11 (LOB app) and SQL it covers.
    With all three on they are word for word what the guide said before it was split, so an older saved context renders unchanged.
    #>
    param([bool]$T09, [bool]$T11, [bool]$Sql)
    if (-not ($T09 -or $T11 -or $Sql)) { return @{} }
    $num = Get-SreRunsheetNumbering -T09 $T09 -T11 $T11 -Sql $Sql
    $s = $num.Steps; $q = $num.Sequence
    $all = $T09 -and $T11 -and $Sql
    $invest = $T11 -or $Sql
    $p = @{}
    $p.investigationNames = Join-SreNatural (@(if ($Sql) { 'SQL' }) + @(if ($T11) { 'LOB' }) + @(if ($T09) { 'Container App' }))
    $threads = @($s['pickup'], $s['existing']) + @(if ($invest) { $s['investigate'] })
    $p.threadSteps = if ($threads.Count -eq 3) { "steps $($threads[0]), $($threads[1])`nand $($threads[2])" } else { "steps $($threads[0]) and $($threads[1])" }
    $p.approveClause = if ($T09) { "you approve only the current Review card in step $($s['optional'])" } else { 'nothing in these steps asks you to approve a card' }
    $routes = @(if ($Sql) { 'SQL' }) + @(if ($T11) { 'LOB' }) + @(if ($T09) { 'the Container App, which is T09' })
    $p.routes = if ($routes.Count -eq 3) { "SQL, LOB and`n   the Container App, which is T09" } else { Join-SreNatural $routes }
    $p.sequenceFire = ''
    if ($invest) {
        $fire = "$($q['fire']). "
        if ($Sql -and $T11) { $fire += "Fire **SQL**, wait for its alert, thread and report, and verify its cleanup. Then`n   fire **LOB** the same way. One at a time, never together.`n" }
        elseif ($Sql) { $fire += "Fire **SQL**, wait for its alert, thread and report, and verify its cleanup.`n" }
        else { $fire += "Fire **LOB**, wait for its alert, thread and report, and verify its cleanup.`n" }
        $p.sequenceFire = $fire
    }
    $p.sequenceT09 = if ($T09) { "$($q['t09']). Fire **T09** about 10 minutes before the Review beat in step $($s['optional']).`n" } else { '' }
    $p.totalTime = if ($all) { " Prepare, SQL, LOB and T09 one after another take`n  about 25 minutes." } else { '' }
    $pick = @(if ($Sql) { 'the orders database' }) + @(if ($T11) { 'the application worker' }) + @(if ($T09) { 'a container app' })
    $p.liveFaultsHas = if ($all) { "the order, the observed timings and the one 30-minute-slot`nexception to this rule" } else { 'the order and the observed timings' }
    $p.pickupList = switch ($pick.Count) { 3 { "three times: $($pick[0]), $($pick[1]), and $($pick[2])" } 2 { "twice: $($pick[0]) and $($pick[1])" } default { "once: $($pick[0])" } }
    $order = @(if ($Sql) { 'SQL' }) + @(if ($T11) { 'LOB' }) + @(if ($T09) { 'T09' })
    $faults = "**$($order[0])**" + ((@($order | Select-Object -Skip 1) | ForEach-Object { ", then $_" }) -join '')
    if ($Sql) { $faults += ", continuing Arc's orders-database" + $(if ($all) { "`n" } else { ' ' }) + 'story' }
    $p.faultOrder = $faults
    $uses = @(if ($T11) { "sending the investigation in step $($s['investigate'])" }) + @(if ($T09) { "triggering a fault in step $($s['optional'])" })
    $p.usesAgent = if ($uses.Count -eq 2) { "sending the`ninvestigation in step $($s['investigate']) and triggering a fault in step $($s['optional']) are the parts that use the`nagent or change anything" }
    elseif ($uses.Count -eq 1) { "$($uses[0]) is the part that uses the agent or changes anything" }
    else { 'firing the SQL fault under **Live faults** is the part that uses the agent or changes anything' }
    $p.healthyNote = if ($T11) { " The LOB sample in step $($s['investigate']) runs on an Arc-enabled`nWindows server. Keep those two workloads distinct." } else { '' }
    $prefer = @(if ($Sql) { 'SQL' }) + @(if ($T11) { 'LOB' })
    $p.preferNames = if ($prefer.Count) { Join-SreNatural $prefer } else { 'Container App' }
    $p.thenContainer = if ($T09 -and $prefer.Count) { 'Then open an existing Container App incident if available. ' } else { '' }
    $p.planAndApp = if ($T09) { "the configured plan`nand healthy app" } else { 'the configured plan' }
    $p.investigateTitle = if ($T11 -and $Sql) { 'the LOB app, then SQL' } elseif ($T11) { 'the LOB app' } else { 'SQL' }
    $p
}

function Get-SreRunsheetTemplate {
    <#
    .SYNOPSIS
    The guide template for the selected switches: the shared opening, each selected scenario's fragments in running order, the packages
    that can be built from them, and the shared close. -Compatibility keeps the "not configured" notes an older saved guide had.
    -Depth is the Friday release depth (blind or prove) whose fragment is added; leave it empty for the rollback depth.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Switches,
        [switch]$Compatibility,
        [string]$Depth = '',
        [object]$Catalog = (Get-SreScenarioCatalog),
        [string]$RepoRoot = $script:RepoRoot
    )
    $modules = @(Get-SreSwitchList -Kind module -Catalog $Catalog | Where-Object { $_ -in $Switches })
    $ordered = @($Catalog.scenarios | Sort-Object { [int]$_.runsheet.order })
    # An older saved guide always narrated SQL (only its scene and plan row were optional), so compatibility mode keeps SQL in the narrative.
    $effective = @($Switches) + @(if ($Compatibility -and 'SQL' -notin $Switches) { 'SQL' })
    # A part is on when any of its switches is selected, all of its "with" switches are and none of its "without" switches are.
    # A part marked "actual" looks at what you selected, not at the narrative set. A part with a "depth" is on only for that Friday release depth
    # (the saved guide's fridayDepth; none means rollback, which no part names).
    $wantedDepth = $Depth
    $selectedParts = {
        param($Part)
        if ($Part['depth'] -and $Part.depth -cne $wantedDepth) { return $false }
        $set = if ($Part['actual']) { $Switches } else { $effective }
        if (-not @($Part.switches | Where-Object { $_ -in $set }).Count) { return $false }
        if ($Part['with'] -and @($Part.with | Where-Object { $_ -notin $set }).Count) { return $false }
        if ($Part['without'] -and @($Part.without | Where-Object { $_ -in $set }).Count) { return $false }
        return $true
    }
    $phrases = Get-SreWalkthroughPhrase -T09 ('T09' -in $effective) -T11 ('T11' -in $effective) -Sql ('SQL' -in $effective)
    $numbering = Get-SreRunsheetNumbering -T09 ('T09' -in $effective) -T11 ('T11' -in $effective) -Sql ('SQL' -in $effective)
    $partsOf = { param($Scenario) @($Scenario.runsheet.parts) }

    # Slots: a fragment named by a part with a "slot" is spliced into {{slot:name}} (a block, followed by a blank line) or
    # {{inline:name}} (as is) in another fragment. A slot nobody fills expands to nothing, or to the old note in compatibility mode.
    $slotText = @{}
    foreach ($scenario in $ordered) {
        foreach ($part in (& $partsOf $scenario)) {
            if ($part['slot'] -and (& $selectedParts $part)) { $slotText[[string]$part.slot] = Read-SreRunsheetFragment -File $part.file -RepoRoot $RepoRoot }
        }
    }
    $expandSlots = {
        param([string]$Text, [hashtable]$Extra)
        $extras = $Extra
        $Text = [regex]::Replace($Text, '\{\{slot:([A-Za-z0-9]+)\}\}', {
                param($m)
                $name = $m.Groups[1].Value
                if ($slotText.ContainsKey($name)) { return $slotText[$name] + "`n" }
                if ($Compatibility -and $script:SkipNotes.ContainsKey($name)) { return $script:SkipNotes[$name] + "`n`n" }
                return ''
            })
        [regex]::Replace($Text, '\{\{inline:([A-Za-z0-9]+)\}\}', {
                param($m)
                $name = $m.Groups[1].Value
                if ($extras.ContainsKey($name)) { return $extras[$name] }
                if ($slotText.ContainsKey($name)) { return $slotText[$name] }
                return ''
            })
    }

    $blocks = [Collections.Generic.List[string]]::new()
    $blocks.Add((Read-SreRunsheetFragment -File '_opening.md' -RepoRoot $RepoRoot))
    $packagesAdded = $false
    $addPackages = {
        $executive = if ('PROACTIVE' -in $Switches -and 'T12' -in $Switches) { Read-SreRunsheetFragment -File '_package-executive-cut.md' -RepoRoot $RepoRoot } else { $script:ExecutiveCutNote + "`n" }
        $security = ''
        if (-not $Compatibility) {
            $security = if ('REDTEAM' -in $Switches -and 'T12' -in $Switches) { Read-SreRunsheetFragment -File '_package-security-cut.md' -RepoRoot $RepoRoot } else { $script:SecurityCutNote + "`n" }
            $security = "`n" + $security
        }
        $blocks.Add((& $expandSlots (Read-SreRunsheetFragment -File '_packages.md' -RepoRoot $RepoRoot) @{ executiveCut = $executive; securityCut = $security }))
    }
    foreach ($scenario in $ordered) {
        if (-not $packagesAdded -and [int]$scenario.runsheet.order -gt $script:PackagesOrder) {
            $packagesAdded = $true
            if ($modules.Count) { & $addPackages } elseif (-not $Compatibility) { $blocks.Add($script:NoPackagesNote + "`n") }
        }
        foreach ($part in (& $partsOf $scenario)) {
            if ($part['slot']) { continue }
            if (& $selectedParts $part) {
                $blocks.Add((& $expandSlots (Read-SreRunsheetFragment -File $part.file -RepoRoot $RepoRoot) @{}))
                continue
            }
            if (-not $Compatibility -or $part['depth']) { continue }
            # An older saved guide named what it left out: always the Friday release, and the acts only when it listed some.
            $owner = @($part.switches)[0]
            if ($owner -eq 'T12') { $blocks.Add($script:SkipNotes.T12 + "`n") }
            elseif ($owner -in $script:ActNames.Keys -and $modules.Count) {
                $blocks.Add("$($script:ActNames[$owner]) is not configured in this saved guide. Skip it until your setup turns on the ``$owner`` module and readiness passes its ``ACTS-`` rows; do not infer readiness from source defaults.`n")
            }
        }
    }
    if (-not $packagesAdded) {
        if ($modules.Count) { & $addPackages } elseif (-not $Compatibility) { $blocks.Add($script:NoPackagesNote + "`n") }
    }
    $blocks.Add((Read-SreRunsheetFragment -File '_close.md' -RepoRoot $RepoRoot))
    $text = $blocks -join "`n"
    $text = [regex]::Replace($text, '\{\{phrase:([A-Za-z0-9]+)\}\}', { param($m) if ($phrases.ContainsKey($m.Groups[1].Value)) { $phrases[$m.Groups[1].Value] } else { throw "Unknown runsheet phrase $($m.Value)." } })
    [regex]::Replace($text, '\{\{n:(step|seq)-([a-z0-9]+)\}\}', {
            param($m)
            $table = if ($m.Groups[1].Value -eq 'step') { $numbering.Steps } else { $numbering.Sequence }
            $key = $m.Groups[2].Value
            if (-not $table.Contains($key)) { throw "Runsheet number $($m.Value) is not used by this selection." }
            [string]$table[$key]
        })
}

Export-ModuleMember -Function Read-SreRunsheetFragment, Get-SreRunsheetSwitchList, Get-SreRunsheetNumbering, Get-SreRunsheetTemplate
