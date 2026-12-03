#Requires -Version 7.4
<#
.SYNOPSIS
The Friday release, prove depth (sre.fridayDepth prove): not built yet.

.DESCRIPTION
A stub that only refuses, so this runner cannot look like it works before the depth exists. The depth's own pull request replaces this
file and tests/Test-FridayProve.ps1 (docs/contributing.md, Adding a scenario).
#>
[CmdletBinding()]
param([Parameter(ValueFromRemainingArguments)][object[]]$Arguments)
$null = $Arguments
throw 'The Friday release prove depth is not built yet (catalog status: to-build). Nothing was run. See docs/friday-prove.md.'
