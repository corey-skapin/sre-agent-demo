#Requires -Version 7.4
# Shared by the five stub tests (tests/Test-RedTeam.ps1, Test-CrossLayer.ps1, Test-FrontDoor.ps1, Test-FridayBlind.ps1, Test-FridayProve.ps1).
# Not a Test-*.ps1 file, so tests/Invoke-Tests.ps1 does not run it on its own. A scenario that replaces its stub test does not need it.
function Test-SlotStub {
    <#
    .SYNOPSIS
    Checks that a scenario slot is registered and that its stub refuses to run. The catalog state and the stub files must agree: while any stub
    is left, the catalog says to-build, and a scenario that flips to existing has replaced the stub runner, module and page first.
    Returns the number of assertions made.
    #>
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$SlotId)
    $passed = [Collections.Generic.List[string]]::new()
    function Check([bool]$Value, [string]$Message) { if (-not $Value) { throw "Slot stub assertion failed ($SlotId): $Message" }; $passed.Add($Message) }
    Import-Module (Join-Path $Root 'scripts\lib\SreScenarios.psm1') -Force
    $slot = @(Get-SreSlot | Where-Object Id -CEQ $SlotId)
    Check ($slot.Count -eq 1) "The catalog registers the slot $SlotId"
    $slot = $slot[0]
    $runner = Join-Path $Root $slot.Runner
    $module = Join-Path $Root $slot.Module
    Check ((Test-Path -LiteralPath $runner -PathType Leaf) -and (Test-Path -LiteralPath $module -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $Root $slot.Doc) -PathType Leaf)) 'The slot has a runner, a module and a page at the conventional paths'
    $runnerIsStub = (Get-Content -LiteralPath $runner -Raw) -match 'is not built yet'
    Check ($runnerIsStub -eq (-not $slot.Built)) 'The runner is a stub exactly while the catalog says to-build'
    if ($runnerIsStub) {
        $message = ''
        try { & $runner -Anything 1 | Out-Null } catch { $message = $_.Exception.Message }
        Check ($message -match 'is not built yet.*Nothing was run') 'The stub runner refuses and says nothing was run'
        $loaded = Import-Module -Name $module -Force -PassThru -DisableNameChecking
        $guard = "Assert-Sre$($slot.Pascal)Built"
        Check ($loaded.ExportedCommands.ContainsKey($guard) -and $loaded.ExportedCommands.Count -eq 1) 'The stub module exports only its guard'
        $message = ''
        try { & $loaded.ExportedCommands[$guard] } catch { $message = $_.Exception.Message }
        Check ($message -match 'is not built yet') 'The stub module guard refuses'
        Check ((Get-Content -LiteralPath (Join-Path $Root $slot.Doc) -Raw) -match 'Not built yet') 'The stub page says it is not built'
    }
    return $passed.Count
}
