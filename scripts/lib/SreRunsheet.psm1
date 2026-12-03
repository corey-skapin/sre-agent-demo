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
$script:SecurityCutNote = "There is no security cut in this saved guide. It is built from the Friday release's trust beat and the red-team scenario, which is not built yet, so there is nothing to run."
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

function Get-SreRunsheetTemplate {
    <#
    .SYNOPSIS
    The guide template for the selected switches: the shared opening, each selected scenario's fragments in running order, the packages
    that can be built from them, and the shared close. -Compatibility keeps the "not configured" notes an older saved guide had.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Switches,
        [switch]$Compatibility,
        [object]$Catalog = (Get-SreScenarioCatalog),
        [string]$RepoRoot = $script:RepoRoot
    )
    $modules = @(Get-SreSwitchList -Kind module -Catalog $Catalog | Where-Object { $_ -in $Switches })
    $ordered = @($Catalog.scenarios | Sort-Object { [int]$_.runsheet.order })
    $selectedParts = { param($Part) @($Part.switches | Where-Object { $_ -in $Switches }).Count -gt 0 }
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
        $Text = [regex]::Replace($Text, '\{\{slot:([A-Za-z]+)\}\}', {
                param($m)
                $name = $m.Groups[1].Value
                if ($slotText.ContainsKey($name)) { return $slotText[$name] + "`n" }
                if ($Compatibility -and $script:SkipNotes.ContainsKey($name)) { return $script:SkipNotes[$name] + "`n`n" }
                return ''
            })
        [regex]::Replace($Text, '\{\{inline:([A-Za-z]+)\}\}', {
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
            if (-not $Compatibility) { continue }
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
    return ($blocks -join "`n")
}

Export-ModuleMember -Function Read-SreRunsheetFragment, Get-SreRunsheetSwitchList, Get-SreRunsheetTemplate
