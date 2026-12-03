#Requires -Version 7.4
<#
.SYNOPSIS
Front door (FRONTDOOR): not built yet.

.DESCRIPTION
A stub that only refuses, so this runner cannot look like it works before the scenario exists. The scenario's own pull request replaces this
file and tests/Test-FrontDoor.ps1 (docs/contributing.md, Adding a scenario).
#>
[CmdletBinding()]
param([Parameter(ValueFromRemainingArguments)][object[]]$Arguments)
$null = $Arguments
throw 'Front door (FRONTDOOR) is not built yet (catalog status: to-build). Nothing was run. See docs/front-door.md.'
