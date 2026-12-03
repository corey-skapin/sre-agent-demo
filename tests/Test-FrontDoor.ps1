#Requires -Version 7.4
# Front door (FRONTDOOR) stub test: the slot is registered and its stub refuses. The scenario's pull request replaces this file with its real tests.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'SlotTestHelpers.ps1')
Write-Host "$(Test-SlotStub -Root $root -SlotId 'front-door') front-door stub assertions passed; the scenario is not built."
