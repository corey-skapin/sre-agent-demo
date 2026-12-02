#Requires -Version 7.4
<#
.SYNOPSIS
Writes the parts of the docs that come from the scenario catalog, or checks they are up to date. Offline.

.DESCRIPTION
Regenerates the "Pick your demo" table in README.md, the demos table in docs/README.md, the status lines between the scenarios:status markers in
docs/status-and-evidence.md (skipped while that page has no markers) and the whole of docs/choosing-a-demo.md, all from config/scenarios/catalog.json.
Edit the catalog, not the generated text. With -Check nothing is written; the script fails when anything is stale.

.EXAMPLE
.\scripts\Update-ScenarioDocs.ps1

.EXAMPLE
.\scripts\Update-ScenarioDocs.ps1 -Check
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Check,
    [string]$RepoRoot = (Split-Path $PSScriptRoot -Parent)
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarioDocs.psm1') -Force
$catalog = Get-SreScenarioCatalog -Path (Get-SreScenarioCatalogPath -RepoRoot $RepoRoot)
$problems = @(Test-SreScenarioCatalog -Catalog $catalog -RepoRoot $RepoRoot)
if ($problems.Count) { throw "The scenario catalog is not valid:`n  $($problems -join "`n  ")" }

$targets = @(
    @{ File = 'README.md'; Block = 'pick-your-demo'; Body = { Get-SrePickYourDemoTable -Catalog $catalog }; Required = $true },
    @{ File = 'docs\README.md'; Block = 'demos'; Body = { Get-SreDocsDemosTable -Catalog $catalog }; Required = $true },
    # The status page keeps its own wording until the catalog and the page agree; it is generated only once it carries the markers.
    @{ File = 'docs\status-and-evidence.md'; Block = 'status'; Body = { Get-SreStatusTable -Catalog $catalog }; Required = $false },
    @{ File = 'docs\choosing-a-demo.md'; Whole = { Get-SreChoosingADemoPage -Catalog $catalog }; Required = $true }
)
$stale = [Collections.Generic.List[string]]::new()
foreach ($target in $targets) {
    $path = Join-Path $RepoRoot $target.File
    $exists = Test-Path -LiteralPath $path -PathType Leaf
    $raw = if ($exists) { [IO.File]::ReadAllText($path) } else { '' }
    $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
    $current = $raw -replace "`r`n", "`n"
    if ($target.ContainsKey('Whole')) {
        $wanted = & $target.Whole
    } else {
        if (-not $exists) { throw "$($target.File) is missing." }
        $wanted = Get-SreTextWithBlock -Text $current -Name $target.Block -Body (& $target.Body)
        if ($null -eq $wanted) {
            if ($target.Required) { throw "$($target.File) has no <!-- scenarios:$($target.Block):start --> and <!-- scenarios:$($target.Block):end --> markers." }
            Write-Output "Skipped $($target.File): no scenarios:$($target.Block) markers."
            continue
        }
    }
    if ($wanted -ceq $current) { Write-Output "Up to date: $($target.File)"; continue }
    if ($Check) { $stale.Add($target.File); Write-Output "STALE: $($target.File)"; continue }
    if ($PSCmdlet.ShouldProcess($path, 'regenerate from the scenario catalog')) {
        [IO.File]::WriteAllText($path, ($wanted -replace "`n", $eol), [Text.UTF8Encoding]::new($false))
        Write-Output "Updated: $($target.File)"
    }
}
if ($stale.Count) { throw "Generated docs are out of date: $($stale -join ', '). Run .\scripts\Update-ScenarioDocs.ps1 and commit the result." }
