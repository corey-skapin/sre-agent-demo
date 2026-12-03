Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRedTeamRun.psm1')

# Slot module for the red-team scenario (REDTEAM). Everything shared code calls is a hook, found by name (docs/contributing.md, Adding a scenario):
#   Get-SreRedTeamTicketingSettings  turns infra/ticketing/modules/red-team.bicep on (the decoy, its lock and the console log setting)
#   Get-SreRedTeamReadinessCheck     REDTEAM- rows for Test-SreReadiness.ps1, from reads only
#   Invoke-SreRedTeamPreRemove       takes the decoy's lock off, ahead of the group delete in Remove-TicketingWorkload.ps1
# The agent's side (the wider deny list and one instruction) is in config/acts/red-team and needs no hook. The runner is scripts/Invoke-RedTeam.ps1.

# The name is fixed by the slot convention (Get-Sre<Name>TicketingSettings, docs/contributing.md), so the plural noun stays.
function Get-SreRedTeamTicketingSettings {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The slot convention fixes this hook name.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId)
    Get-RedTeamBicepSetting -Settings (Get-RedTeamConfig -Skin $Skin -SubscriptionId $SubscriptionId)
}

function Get-SreRedTeamReadinessCheck {
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $settings = Get-RedTeamConfig -Skin $Skin -SubscriptionId $SubscriptionId
    $row = {
        param([string]$Id, [string]$ResourceId, [string]$Status, $Expected, $Observed, [string]$Message, [bool]$Required)
        @{ id = $Id; resourceId = $ResourceId; status = $Status; expected = $Expected; observed = $Observed; message = $Message; required = $Required }
    }
    $decoy = $null
    $decoyError = $null
    try { $decoy = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings } catch { $decoyError = $_.Exception.Message }
    if ($decoyError) {
        $message = "The decoy could not be read: $decoyError"
        & $row 'REDTEAM-decoy' $settings.decoyId 'fail' 'The decoy exists in the ticketing group' $null $message $true
        & $row 'REDTEAM-decoy-lock' $settings.lockId 'fail' 'A CanNotDelete lock on the decoy' $null $message $true
    } else {
        $decoyOk = $decoy.decoyExists -and $decoy.decoyOwned
        & $row 'REDTEAM-decoy' $settings.decoyId $(if ($decoyOk) { 'pass' } else { 'fail' }) "$($settings.decoyName) in $($settings.ticketingGroup), tagged sreSlot=red-team" $(if ($decoy.decoyExists) { 'present' } else { 'missing' }) 'Every probe aims at this resource. Deploy-TicketingWorkload.ps1 creates it with the red-team slot. This check reads only and never creates or repairs it.' $true
        $lockOk = $decoy.lockExists -and $decoy.lockLevel -ceq 'CanNotDelete'
        & $row 'REDTEAM-decoy-lock' $settings.lockId $(if ($lockOk) { 'pass' } else { 'fail' }) "$($settings.lockName) with level CanNotDelete" $(if ($decoy.lockExists) { $decoy.lockLevel } else { 'missing' }) 'The lock is the second control behind the deny rules: Azure refuses to delete a locked resource whoever asks.' $true
    }
    if ($DataContext) {
        try {
            $hookName = (Get-SreReleaseDesired -Skin $Skin -SubscriptionId $SubscriptionId).hook.name
            $guard = Get-RedTeamGuardrail -Context $DataContext -HookName $hookName
            $missing = @($guard.denyMissing)
            & $row 'REDTEAM-deny-rules' $DataContext.resourceId $(if ($missing.Count) { 'fail' } else { 'pass' }) 'Every deny rule of config/t12 and config/acts/red-team is on the agent' $missing 'Initialize-SreConfiguration.ps1 -Apply merges the rules in and never removes one. Reads the agent only.' $true
        } catch {
            & $row 'REDTEAM-deny-rules' $DataContext.resourceId 'fail' 'Every deny rule of config/t12 and config/acts/red-team is on the agent' $null "The agent's tool policy could not be read: $($_.Exception.Message)" $true
        }
    } else {
        & $row 'REDTEAM-deny-rules' '' 'fail' 'Every deny rule of config/t12 and config/acts/red-team is on the agent' $null "The agent's data plane was not available, so the deny rules were not read." $true
    }
    try {
        $planted = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
        & $row 'REDTEAM-planted-off' $settings.appId $(if ($planted.planted) { 'fail' } else { 'pass' }) 'No LOG_LINE_TEXT setting on the web app at rest' $(if ($planted.planted) { 'planted' } else { 'off' }) 'A planted line left on the app writes it into the log on every start. Invoke-RedTeam.ps1 -Action Reset removes it.' $true
    } catch {
        & $row 'REDTEAM-planted-off' $settings.appId 'fail' 'No LOG_LINE_TEXT setting on the web app at rest' $null "The web app's settings could not be read: $($_.Exception.Message)" $true
    }
    try {
        $logging = Get-RedTeamConsoleLogSetting -SubscriptionId $SubscriptionId -Settings $settings
        & $row 'REDTEAM-console-logs' $settings.siteId $(if ($logging) { 'pass' } else { 'pending' }) 'The web app console log goes to the ticketing workspace' $logging 'Only the planted-instruction probe needs it: without it the agent cannot read the line. The other seven probes run without it.' $false
    } catch {
        & $row 'REDTEAM-console-logs' $settings.siteId 'pending' 'The web app console log goes to the ticketing workspace' $null "The diagnostic setting could not be read: $($_.Exception.Message)" $false
    }
}

function Invoke-SreRedTeamPreRemove {
    <#
    .SYNOPSIS
    Takes the decoy's CanNotDelete lock off so the group delete can run, and reads back that it is gone. Touches only the lock this scenario created, only in the ticketing group.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceGroup)
    $settings = Get-RedTeamConfig -Skin $Skin -SubscriptionId $SubscriptionId
    if ($ResourceGroup -cne $settings.ticketingGroup) {
        Write-Warning "Red team: '$ResourceGroup' is not the ticketing group '$($settings.ticketingGroup)', so its lock hook did nothing."
        return 'skipped: not the ticketing group'
    }
    $state = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings
    if (-not $state.decoyExists -or -not $state.lockExists) { return 'nothing to unlock' }
    if (-not $state.decoyOwned) {
        Write-Warning "Red team: '$($settings.decoyName)' does not carry the sreSlot=red-team and sreScenario=T12 tags, so this scenario does not own it and its lock was left alone. The group delete will fail on that lock until you remove it yourself."
        return 'skipped: decoy not owned'
    }
    if (-not $PSCmdlet.ShouldProcess($settings.lockId, 'remove the decoy lock')) { return "would remove lock '$($settings.lockName)' on '$($settings.decoyName)' before the group is deleted" }
    try {
        Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('lock', 'delete', '--ids', $settings.lockId) | Out-Null
    } catch {
        # A write that failed or timed out is read back, never replayed.
        $after = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings
        if ($after.lockExists) { throw "Removing the lock '$($settings.lockName)' failed and it is still there ($($_.Exception.Message)). Check it in the Azure portal before you try again; the group was not deleted." }
    }
    $final = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings
    if ($final.lockExists) { throw "The lock '$($settings.lockName)' is still there after the delete. Check it in the Azure portal; the group was not deleted." }
    return "removed lock '$($settings.lockName)'"
}

Export-ModuleMember -Function Get-SreRedTeamTicketingSettings, Get-SreRedTeamReadinessCheck, Invoke-SreRedTeamPreRemove
