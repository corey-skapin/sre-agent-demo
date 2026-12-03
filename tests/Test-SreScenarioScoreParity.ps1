#Requires -Version 7.4
# Select-SreScenarios.ps1 -Signals must rank scenarios the way the "Help me choose" panel in the diagram gallery does. This runs the gallery's own
# score function (docs/scenarios/out/src/gallery.js) under Node on the data embedded in index.html, and compares its totals with the PowerShell
# port in scripts/lib/SreScenarios.psm1 for several sets of answers. Offline; skipped with a note when Node is not installed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) { Write-Output 'Score parity skipped: Node is not installed. CI has it.'; return }
$cases = @(
    @{ Tokens = @('ops', 'infra', 'servers-arc'); Answers = @{ aud = @('ops', 'infra'); servers = 'arc' } },
    @{ Tokens = @('exec', 'security-story', 'existing-only'); Answers = @{ aud = @('exec'); story = @('security-story'); existing = $true } },
    @{ Tokens = @('dev', 'github-yes', 'no-preview'); Answers = @{ aud = @('dev'); github = 'yes'; preview = $false } },
    @{ Tokens = @('platform', 'opener-story', 'servers-cloud', 'time:5'); Answers = @{ aud = @('platform'); story = @('opener-story'); servers = 'cloud'; time = 5 } },
    @{ Tokens = @('data', 'business-story', 'github-no', 'time:15'); Answers = @{ aud = @('data'); story = @('business-story'); github = 'no'; time = 15 } },
    @{ Tokens = @('security', 'knowledge-story', 'incident-story', 'proactive-story', 'ops'); Answers = @{ aud = @('security', 'ops'); story = @('knowledge-story', 'incident-story', 'proactive-story') } },
    @{ Tokens = @(); Answers = @{} }
)
$checks = 0
foreach ($case in $cases) {
    $json = $case.Answers | ConvertTo-Json -Compress -Depth 5
    $encoded = 'b64:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
    $js = (& $node.Source (Join-Path $PSScriptRoot 'tools\gallery-score.js') $root $encoded) | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 0) { throw 'The gallery score script failed.' }
    foreach ($row in Get-SreScenarioScore -Tokens $case.Tokens) {
        if ($js[$row.Id] -ne $row.Total) { throw "Score parity failed for $($row.Id) with [$($case.Tokens -join ', ')]: gallery $($js[$row.Id]), PowerShell $($row.Total)." }
        $checks++
    }
}
Write-Output "$checks score-parity assertions passed: the PowerShell ranking matches the gallery's Help me choose."
