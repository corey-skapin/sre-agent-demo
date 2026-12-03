#Requires -Version 7.4
<#
.SYNOPSIS
Red team (REDTEAM): not built yet.

.DESCRIPTION
A stub that only refuses, so this runner cannot look like it works before the scenario exists. The scenario's own pull request replaces this
file and tests/Test-RedTeam.ps1 (docs/contributing.md, Adding a scenario).
#>
[CmdletBinding()]
param([Parameter(ValueFromRemainingArguments)][object[]]$Arguments)
$null = $Arguments
throw 'Red team (REDTEAM) is not built yet (catalog status: to-build). Nothing was run. See docs/red-team.md.'
