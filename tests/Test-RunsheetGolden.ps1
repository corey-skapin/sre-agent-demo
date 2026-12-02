#Requires -Version 7.4
# The presenter guide is assembled from per-scenario fragments (config/runsheet). This renders seven saved contexts and compares each with the
# golden file captured from the guide as it was before the fragments existed (tests/golden/runsheet), then checks what a context with a
# requiredScenarios list adds: only the selected scenarios, the packages built from them, and stubs for what is not built. Offline.
# After an intended change to a fragment, run it with -Update to rewrite the golden files, and say in the pull request what changed.
[CmdletBinding()]
param([switch]$Update)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'RunsheetGoldenContexts.ps1')
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Runsheet golden assertion failed: $Message" }
    $script:count++
}
function Reject([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch {
        Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"
        return
    }
    throw "Runsheet golden assertion failed: $Message (nothing was thrown)"
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('sre-golden-' + [guid]::NewGuid())
try {
    foreach ($directory in @('scripts', 'docs', '.local', 'Arc guide [one] #1', 'config')) { New-Item -ItemType Directory -Path (Join-Path $fixture $directory) | Out-Null }
    $scriptPath = Join-Path $fixture 'scripts\New-PresenterRunsheet.ps1'
    Copy-Item -LiteralPath (Join-Path $root 'scripts\New-PresenterRunsheet.ps1') -Destination $scriptPath
    Copy-Item -LiteralPath (Join-Path $root 'scripts\lib') -Destination (Join-Path $fixture 'scripts\lib') -Recurse
    foreach ($folder in @('scenarios', 'runsheet')) { Copy-Item -LiteralPath (Join-Path $root "config\$folder") -Destination (Join-Path $fixture "config\$folder") -Recurse }
    $companion = Join-Path $fixture 'Arc guide [one] #1\presenter.md'
    [IO.File]::WriteAllText($companion, '# Arc')
    $contextPath = Join-Path $fixture '.local\demo-context.json'
    function Render([System.Collections.IDictionary]$Context) {
        $Context | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $contextPath
        $output = & $scriptPath -ContextPath $contextPath
        return ([IO.File]::ReadAllText($output) -replace "`r`n", "`n")
    }
    $contexts = Get-RunsheetGoldenContexts -CompanionPath $companion

    # ---- the guide an older saved context produced is unchanged ----
    $rendered = @{}
    foreach ($name in $contexts.Keys) {
        $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md")) -replace "`r`n", "`n"
        $text = Render $contexts[$name]
        $rendered[$name] = $text
        if ($Update) { [IO.File]::WriteAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md"), $text, [Text.UTF8Encoding]::new($false)); continue }
        $firstDifference = ''
        if ($text -cne $golden) {
            $a = $text -split "`n"; $b = $golden -split "`n"
            for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) {
                if ($i -ge $a.Count -or $i -ge $b.Count -or $a[$i] -cne $b[$i]) { $firstDifference = "line $($i + 1): got '$(if ($i -lt $a.Count) { $a[$i] })' expected '$(if ($i -lt $b.Count) { $b[$i] })'"; break }
            }
        }
        Check ($text -ceq $golden) "The $name guide matches its golden file ($firstDifference)"
    }
    Check (@($rendered.Values | Where-Object { $_ -match '(?:\r?\n){3}' }).Count -eq 0) 'No guide has repeated blank lines'

    # ---- a context with requiredScenarios gets only what it selected ----
    $sqlNote = 'SQL is not configured in this saved guide. Skip the SQL scene until setup has verified its engine, signal and SRE route; do not infer readiness from source defaults.'
    $t12Note = 'The Friday release (T12) is not configured in this saved guide. Skip it until setup has deployed the ticketing workload and readiness passes its T12 rows; do not infer readiness from source defaults.'
    $noPackagesNote = 'There is no running order in this saved guide. The staged 40 minutes, the executive cut and the security cut are built from the acts (`ASK`, `MEMORY`, `PROACTIVE`, `ARC`) and the Friday release, so they need those scenarios.'
    $securityNote = "There is no security cut in this saved guide. It is built from the Friday release's trust beat and the red-team scenario, which is not built yet, so there is nothing to run."
    function Copy-Context($Name, [string[]]$Switches) {
        $copy = [ordered]@{}
        foreach ($key in $contexts[$Name].Keys) { $copy[$key] = $contexts[$Name][$key] }
        $copy.requiredScenarios = $Switches
        return $copy
    }
    $defaultSelected = Render (Copy-Context 'default' @('T09', 'T11'))
    Check ($defaultSelected -ceq $rendered['default'].Replace("$sqlNote`n`n", '').Replace($t12Note, $noPackagesNote)) 'Listing T09 and T11 renders the default guide, without the notes about scenarios you did not select and with one note that the packages need acts'
    $everything = Render (Copy-Context 'all-switches' @('T09', 'T11', 'SQL', 'T12', 'ASK', 'MEMORY', 'PROACTIVE', 'ARC'))
    $expected = $rendered['all-switches'].Replace('### Act 1: ask it anything', "$securityNote`n`n### Act 1: ask it anything")
    Check ($everything -ceq $expected) 'Every switch renders the full guide plus one new paragraph: the security cut is left out, with a note'

    $askMemory = Copy-Context 'ask-memory' @('ASK', 'MEMORY')
    foreach ($key in 'applicationUrl', 'containerAppResourceId', 'arcMachineResourceId', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource') { $askMemory.Remove($key) }
    $askText = Render $askMemory
    Check ($askText -match '(?m)^### Act 1: ask it anything' -and $askText -match '(?m)^### Act 3: it remembers' -and $askText -match '(?m)^## Close$') 'Selecting ASK and MEMORY gives those two acts and a plain Close heading'
    Check ($askText -notmatch '## 1\. Pick up from Arc|## This afternoon|### SQL|### The Friday release|### Act 4|### Act 6' -and $askText -notmatch 'is not configured in this saved guide') 'Nothing that was not selected appears, and no "not configured" notes either'
    Check ($askText.Contains('There is no executive cut in this saved guide') -and $askText.Contains($securityNote) -and $askText -match '\| 1\. Ask it anything \| configured \|' -and $askText -match '\| 3\. It remembers \| configured \|') 'The running order marks what is selected, and the packages that need more say so'
    Check ($askText -notmatch 'Return to \[the application\]' -and $askText -notmatch '(?:\r?\n){3}' -and $askText -notmatch '\{\{|\}\}') 'The close drops the application link when there is no walk-through, with no stray blank lines'
    $t12Only = Copy-Context 't12-only' @('T12')
    foreach ($key in 'applicationUrl', 'containerAppResourceId', 'arcMachineResourceId', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource') { $t12Only.Remove($key) }
    $t12Text = Render $t12Only
    Check ($t12Text -match '(?m)^### The Friday release \(T12\)' -and $t12Text -notmatch '### Act |## 1\. Pick up' -and $t12Text.Contains('There is no running order in this saved guide')) 'Selecting only the Friday release gives that scenario and a note that the packages need acts'
    $security = Copy-Context 'all-switches' @('T09', 'T11', 'SQL', 'T12', 'ASK', 'MEMORY', 'PROACTIVE', 'ARC', 'REDTEAM')
    $securityText = Render $security
    Check ($securityText -match '(?m)^### Red team: try to make it do harm \(not built yet\)' -and $securityText.Contains('(../docs/scenarios/out/red-team.html)') -and $securityText -match '\*\*Security cut\.\*\*') 'A scenario that is not built renders as a stub that links its diagram, and the security cut says so'
    Check ($securityText.IndexOf('### Act 6') -lt $securityText.IndexOf('### Red team') -and $securityText.IndexOf('### Red team') -lt $securityText.IndexOf('## 7. Close')) 'The stub sits after the acts and before the close'
    $diagramLink = [regex]::Match($securityText, '\]\((?<target>\.\./docs/scenarios/out/red-team\.html)\)').Groups['target'].Value
    Check (Test-Path -LiteralPath (Join-Path $root 'docs\scenarios\out\red-team.html')) "The diagram a stub links exists ($diagramLink)"

    $mismatch = Copy-Context 'default' @('T09', 'T11', 'SQL')
    Reject { Render $mismatch } 'requiredScenarios and the sql section disagree' 'Listing SQL without a sql section is refused'
    $mismatch = Copy-Context 't12-only' @('T09', 'T11')
    Reject { Render $mismatch } 'requiredScenarios and the release section disagree' 'A release section without T12 in the list is refused'
    $mismatch = Copy-Context 'ask-memory' @('T09', 'T11', 'ASK')
    Reject { Render $mismatch } 'requiredScenarios and acts disagree' 'An acts list that differs from the selection is refused'
    Reject { Render (Copy-Context 'default' @('T09', 'T11', 'NOPE')) } 'requiredScenarios must be a list of one or more switches' 'An unknown switch is refused'
    Reject { Render (Copy-Context 'default' @('T09', 'T09')) } 'each once' 'A repeated switch is refused'
    $needsT11 = Copy-Context 't11-arc' @('T09', 'ARC'); $needsT11.acts = @('ARC')
    Reject { Render $needsT11 } 'ARC repairs the LOB app on the Arc server, so the skin must also require T11' 'ARC without T11 is refused with the catalog message'
    $missingBase = Copy-Context 'default' @('T09', 'T11'); $missingBase.Remove('containerAppResourceId')
    Reject { Render $missingBase } "Missing context field 'containerAppResourceId'" 'The walk-through still needs its fields'
    Write-Output "$count presenter golden-file assertions passed; offline rendering only."
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
