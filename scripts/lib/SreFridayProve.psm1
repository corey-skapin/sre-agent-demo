Set-StrictMode -Version Latest

# Slot module for the Friday release prove depth (sre.fridayDepth prove). A stub: it exports only a guard that refuses, so nothing here can run before the depth is built.
# Replace this file with the depth's code. Optional hooks, found by name and all called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreFridayProveActsSettings, Get-SreFridayProveTicketingSettings, Get-SreFridayProvePlan, Invoke-SreFridayProveApply,
#   Get-SreFridayProveReadinessCheck (ids start T12-PROVE-), Invoke-SreFridayProvePreRemove.

function Assert-SreFridayProveBuilt {
    throw 'The Friday release prove depth is not built yet (catalog status: to-build). Nothing was run. See docs/friday-prove.md.'
}

Export-ModuleMember -Function Assert-SreFridayProveBuilt
