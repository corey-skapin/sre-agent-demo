Set-StrictMode -Version Latest

# Slot module for the cross-layer scenario (T13). A stub: it exports only a guard that refuses, so nothing here can run before the scenario is built.
# Replace this file with the scenario's code. Optional hooks, found by name and all called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreCrossLayerActsSettings, Get-SreCrossLayerTicketingSettings, Get-SreCrossLayerPlan, Invoke-SreCrossLayerApply,
#   Get-SreCrossLayerReadinessCheck (ids start T13-), Invoke-SreCrossLayerPreRemove.

function Assert-SreCrossLayerBuilt {
    throw 'Cross-layer (T13) is not built yet (catalog status: to-build). Nothing was run. See docs/t13-cross-layer.md.'
}

Export-ModuleMember -Function Assert-SreCrossLayerBuilt
