#Requires -Version 7.4
<#
.SYNOPSIS
Cross-layer (T13): not built yet.

.DESCRIPTION
A stub that only refuses, so this runner cannot look like it works before the scenario exists. The scenario's own pull request replaces this
file and tests/Test-CrossLayer.ps1 (docs/contributing.md, Adding a scenario).
#>
[CmdletBinding()]
param([Parameter(ValueFromRemainingArguments)][object[]]$Arguments)
$null = $Arguments
throw 'Cross-layer (T13) is not built yet (catalog status: to-build). Nothing was run. See docs/t13-cross-layer.md.'
