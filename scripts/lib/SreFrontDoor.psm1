Set-StrictMode -Version Latest

# Slot module for the front-door scenario (FRONTDOOR). A stub: it exports only a guard that refuses, so nothing here can run before the scenario is built.
# Replace this file with the scenario's code. Optional hooks, found by name and all called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreFrontDoorActsSettings, Get-SreFrontDoorTicketingSettings, Get-SreFrontDoorPlan, Invoke-SreFrontDoorApply,
#   Get-SreFrontDoorReadinessCheck (ids start FRONTDOOR-), Invoke-SreFrontDoorPreRemove.

function Assert-SreFrontDoorBuilt {
    throw 'Front door (FRONTDOOR) is not built yet (catalog status: to-build). Nothing was run. See docs/front-door.md.'
}

Export-ModuleMember -Function Assert-SreFrontDoorBuilt
