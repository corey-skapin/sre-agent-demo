#Requires -Version 7.4
# The demo tables in README.md and docs/README.md and docs/choosing-a-demo.md
# are generated from the scenario catalog by scripts/Update-ScenarioDocs.ps1. This checks they are up to date, that -Check notices a stale one,
# and that the generated text carries what a stranger needs to choose. Offline.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Scenario docs assertion failed: $Message" }
    $script:count++
}
Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreScenarioDocs.psm1') -Force
$update = Join-Path $root 'scripts\Update-ScenarioDocs.ps1'
$catalog = Get-SreScenarioCatalog
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('sre-docs-' + [guid]::NewGuid())
try {
    $current = @(& $update -Check)
    Check (@($current | Where-Object { $_ -like 'Up to date:*' }).Count -eq 3) 'The repo docs are up to date with the catalog (README, docs index and choosing a demo)'
    $readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    $docsIndex = Get-Content -LiteralPath (Join-Path $root 'docs\README.md') -Raw
    $choosing = Get-Content -LiteralPath (Join-Path $root 'docs\choosing-a-demo.md') -Raw
    foreach ($s in $catalog.scenarios) {
        Check ($readme.Contains("**$($s.name)**") -and $docsIndex.Contains("**$($s.name)**")) "$($s.id): both demo tables list it"
        foreach ($switch in $s.switches) { Check ($readme.Contains('`' + $switch + '`') -and $docsIndex.Contains('`' + $switch + '`')) "$($s.id): both tables show switch $switch" }
        Check ($choosing.Contains("## $($s.name)") -and $choosing.Contains($s.pitch)) "$($s.id): choosing a demo has its section and pitch"
        foreach ($question in $s.fit.questions) { Check ($choosing.Contains($question)) "$($s.id): choosing a demo asks: $question" }
        foreach ($line in @($s.fit.goodWhen) + @($s.fit.poorWhen)) { Check ($choosing.Contains($line)) "$($s.id): choosing a demo carries: $line" }
    }
    Check ($readme -match '\| Existing \|' -and $readme -match '\| To build( \(preview feature\))? \|' -and $readme -match 'Page not written yet') 'The README table says plainly what exists, what is to build and which pages are not written'
    foreach ($text in $readme, $docsIndex, $choosing) {
        Check ($text -cnotmatch 'Proven live|Partly proven|Rehearsed|Last run live|\b(?:ran|run) live (?:on|twice|five)') 'The generated docs carry no run history or proven wording'
    }
    Check (((Get-Content -LiteralPath (Join-Path $root 'docs\status-and-evidence.md') -Raw) -split "`n").Count -gt 20 -and (Get-Content -LiteralPath (Join-Path $root 'docs\status-and-evidence.md') -Raw) -notmatch 'scenarios:') 'The status page stays hand-written: no generated block'

    # The lean-base page is written by hand, so check it still names the scenarios the catalog says could use a base without Arc servers.
    $standalone = Get-Content -LiteralPath (Join-Path $root 'docs\standalone-base.md') -Raw
    $couldRun = [regex]::Match($standalone, '(?s)### Could run on the base(.*?)### Still need the full estate').Groups[1].Value
    $stillNeed = [regex]::Match($standalone, '(?s)### Still need the full estate(.*?)\r?\n## ').Groups[1].Value
    foreach ($s in $catalog.scenarios) {
        if ($s.needs.arc.target) { Check ($stillNeed.Contains('`' + $s.id + '`') -and -not $couldRun.Contains('`' + $s.id + '`')) "$($s.id) needs the Arc estate in the target design, and the lean-base page says so" }
        else { Check ($couldRun.Contains('`' + $s.id + '`') -and -not $stillNeed.Contains('`' + $s.id + '`')) "$($s.id) does not need the Arc estate in the target design, and the lean-base page lists it" }
    }
    Check ($standalone -match 'What is unverified' -and $standalone -match 'not pursued' -and $standalone -match 'arc-demo' -and $standalone -match 'Remove-ArcDemo') 'The lean-base page keeps its unverified list, records the stand-alone design as not pursued and leaves base removal to arc-demo'
    Check ($standalone -notmatch '[\u2013\u2014]') 'The lean-base page has no dashes'

    # A copy of the repo's generated files, to make stale and CRLF cases in.
    foreach ($directory in @('docs', 'config')) { New-Item -ItemType Directory -Path (Join-Path $fixture $directory) -Force | Out-Null }
    foreach ($folder in @('scenarios', 'runsheet')) { Copy-Item -LiteralPath (Join-Path $root "config\$folder") -Destination (Join-Path $fixture "config\$folder") -Recurse }
    foreach ($file in @('README.md', 'docs\README.md', 'docs\choosing-a-demo.md')) { Copy-Item -LiteralPath (Join-Path $root $file) -Destination (Join-Path $fixture $file) }
    $readmePath = Join-Path $fixture 'README.md'
    $original = Get-Content -LiteralPath $readmePath -Raw
    [IO.File]::WriteAllText($readmePath, $original.Replace('| Existing |', '| Built twice |'))
    $failure = $null
    try { & $update -RepoRoot $fixture -Check | Out-Null } catch { $failure = $_.Exception.Message }
    Check ($failure -match 'out of date: README\.md' -and (Get-Content -LiteralPath $readmePath -Raw).Contains('Built twice')) '-Check names a stale table and writes nothing'
    $null = & $update -RepoRoot $fixture -WhatIf
    Check ((Get-Content -LiteralPath $readmePath -Raw).Contains('Built twice')) '-WhatIf writes nothing'
    $null = & $update -RepoRoot $fixture
    Check ((Get-Content -LiteralPath $readmePath -Raw) -ceq $original) 'Running the script restores the generated table'
    # A Windows checkout may have CRLF line endings: the script keeps them and still counts the file as up to date.
    # Normalise first: a Windows checkout is already CRLF, and doubling it would make a lone CR.
    [IO.File]::WriteAllText($readmePath, (($original -replace "`r`n", "`n") -replace "`n", "`r`n"))
    Check (@(& $update -RepoRoot $fixture -Check) -contains 'Up to date: README.md') 'A CRLF copy of the README is up to date'
    [IO.File]::WriteAllText($readmePath, 'No markers in this file.')
    $failure = $null
    try { & $update -RepoRoot $fixture -Check | Out-Null } catch { $failure = $_.Exception.Message }
    Check ($failure -match 'README\.md has no <!-- scenarios:pick-your-demo:start -->') 'A missing marker is an error, not a silent skip'
    Write-Output "$count scenario docs assertions passed; offline only."
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
