#Requires -Version 7.4
# Friday release prove depth stub test: the slot is registered and its stub refuses. The depth's pull request replaces this file with its real tests.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'SlotTestHelpers.ps1')
Write-Host "$(Test-SlotStub -Root $root -SlotId 'friday-prove') friday-prove stub assertions passed; the depth is not built."
