Set-StrictMode -Version Latest

# Slot module for the red-team scenario (REDTEAM). A stub: it exports only a guard that refuses, so nothing here can run before the scenario is built.
# Replace this file with the scenario's code. Optional hooks, found by name and all called by shared code (docs/contributing.md, Adding a scenario):
#   Get-SreRedTeamActsSettings, Get-SreRedTeamTicketingSettings, Get-SreRedTeamPlan, Invoke-SreRedTeamApply,
#   Get-SreRedTeamReadinessCheck (ids start REDTEAM-), Invoke-SreRedTeamPreRemove.

function Assert-SreRedTeamBuilt {
    throw 'Red team (REDTEAM) is not built yet (catalog status: to-build). Nothing was run. See docs/red-team.md.'
}

Export-ModuleMember -Function Assert-SreRedTeamBuilt
