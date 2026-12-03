#Requires -Version 7.4
# Cross-layer (T13) stub test: the slot is registered and its stub refuses. The scenario's pull request replaces this file with its real tests.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'SlotTestHelpers.ps1')
Write-Host "$(Test-SlotStub -Root $root -SlotId 'cross-layer') cross-layer stub assertions passed; the scenario is not built."
