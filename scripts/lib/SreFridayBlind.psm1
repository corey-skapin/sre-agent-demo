Set-StrictMode -Version Latest

# Slot module for the Friday release blind depth (sre.fridayDepth blind). A stub: it exports only a guard that refuses, so nothing here can run before the depth is built.
# Replace this file with the depth's code. Optional hooks, found by name and all called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreFridayBlindActsSettings, Get-SreFridayBlindTicketingSettings, Get-SreFridayBlindPlan, Invoke-SreFridayBlindApply,
#   Get-SreFridayBlindReadinessCheck (ids start T12-BLIND-), Invoke-SreFridayBlindPreRemove.

function Assert-SreFridayBlindBuilt {
    throw 'The Friday release blind depth is not built yet (catalog status: to-build). Nothing was run. See docs/friday-blind.md.'
}

Export-ModuleMember -Function Assert-SreFridayBlindBuilt
