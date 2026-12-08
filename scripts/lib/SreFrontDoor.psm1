Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFrontDoorRun.psm1')

# Slot module for the front-door scenario (FRONTDOOR). Everything shared code calls is a hook, found by name (docs/contributing.md, Adding a scenario):
#   Get-SreFrontDoorReadinessCheck  FRONTDOOR- rows for Test-SreReadiness.ps1, from reads only
#   Invoke-SreFrontDoorPreRemove    takes the trigger off the agent, ahead of the group delete in Remove-TicketingWorkload.ps1
# The agent's side (the front-door agent, its triage skill and one instruction for the main agent) is in config/acts/front-door and needs no hook. There is no
# Bicep hook: the scenario adds no Azure resource. The runner is scripts/Invoke-FrontDoor.ps1.

function Get-SreFrontDoorReadinessCheck {
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $config = Get-FrontDoorConfig -Skin $Skin -SubscriptionId $SubscriptionId
    $row = {
        param([string]$Id, [string]$ResourceId, [string]$Status, $Expected, $Observed, [string]$Message, [bool]$Required)
        @{ id = $Id; resourceId = $ResourceId; status = $Status; expected = $Expected; observed = $Observed; message = $Message; required = $Required }
    }
    try {
        $tickets = @(Get-FrontDoorTicket)
        & $row 'FRONTDOOR-tickets' '' 'pass' 'The prepared tickets in config/acts/front-door/tickets follow the rules' @($tickets | ForEach-Object { "$($_.id) -> $($_.expect)" }) 'Public issues: no link, address or identifier. Start creates them only with -Create.' $true
    } catch {
        & $row 'FRONTDOOR-tickets' '' 'fail' 'The prepared tickets in config/acts/front-door/tickets follow the rules' $null $_.Exception.Message $true
    }
    if (-not $DataContext) {
        $why = "The agent's data plane was not available, so the front-door agent, GitHub connection and trigger were not read."
        foreach ($id in 'FRONTDOOR-agent', 'FRONTDOOR-github') { & $row $id '' 'fail' 'Read from the agent' $null $why $true }
        & $row 'FRONTDOOR-trigger' '' 'pending' 'Read from the agent' $null $why $false
        return
    }
    $resourceId = [string]$DataContext.resourceId
    try {
        $desired = Get-FrontDoorDesiredAgent -Skin $Skin -SubscriptionId $SubscriptionId -Config $config
        $state = Get-FrontDoorAgentState -Context $DataContext -Config $config
        $problems = @(Get-FrontDoorProblem -State $state -Desired $desired -Config $config)
        $agentProblems = @($problems | Where-Object { $_.area -ceq 'agent' } | ForEach-Object { $_.text })
        $githubProblems = @($problems | Where-Object { $_.area -ceq 'github' } | ForEach-Object { $_.text })
        $askProblems = @($problems | Where-Object { $_.area -ceq 'ask' } | ForEach-Object { $_.text })
        & $row 'FRONTDOOR-agent' $resourceId $(if ($agentProblems.Count) { 'fail' } else { 'pass' }) "The '$($config.subAgentName)' agent and the '$($config.skillName)' skill match config/acts/front-door" $agentProblems 'Initialize-SreConfiguration.ps1 -Apply puts them on the agent. This check reads only.' $true
        & $row 'FRONTDOOR-github' $resourceId $(if ($githubProblems.Count) { 'fail' } else { 'pass' }) "A GitHub sign-in and the repository $($config.repository) connected" $githubProblems 'The trigger needs the same GitHub connection as the Friday release. Prepare refuses without it.' $true
        & $row 'FRONTDOOR-github-ask' $resourceId $(if ($askProblems.Count) { 'fail' } else { 'pass' }) 'The *Github* ask rule is on the agent and nothing allows it' $askProblems 'Keeps every GitHub write behind a person.' $true
    } catch {
        $message = "The agent could not be read: $($_.Exception.Message)"
        foreach ($id in 'FRONTDOOR-agent', 'FRONTDOOR-github', 'FRONTDOOR-github-ask') { & $row $id $resourceId 'fail' 'Read from the agent' $null $message $true }
    }
    try {
        $trigger = Get-FrontDoorTrigger -Context $DataContext -Name $config.triggerName
        if (-not $trigger) {
            & $row 'FRONTDOOR-trigger' $resourceId 'pending' "Trigger '$($config.triggerName)' present while you rehearse; absent at rest" 'absent' 'Invoke-FrontDoor.ps1 -Action Prepare creates it and Reset removes it. At rest it is off by design: while it exists, every issue an owner, member or collaborator opens in the repository starts a paid thread.' $false
        } else {
            $match = Test-FrontDoorTriggerMatch -Trigger $trigger -Config $config
            & $row 'FRONTDOOR-trigger' $resourceId $(if ($match.ok) { 'pass' } else { 'fail' }) "Trigger '$($config.triggerName)' watches $($config.repositoryUrl) for new issues" $(if ($match.ok) { 'present' } else { $match.problems }) 'Present means any issue opened now starts a thread. Run Reset when you are done.' $false
        }
    } catch {
        & $row 'FRONTDOOR-trigger' $resourceId 'pending' "Trigger '$($config.triggerName)'" $null "The trigger could not be read: $($_.Exception.Message)" $false
    }
}

function Invoke-SreFrontDoorPreRemove {
    <#
    .SYNOPSIS
    Takes this scenario's trigger off the agent before the ticketing group is deleted, so no issue opened afterwards starts a thread about an app that is gone. It
    touches only the trigger of the fixed name, and only when the agent is running; a parked or removed agent has nothing to remove, and a failure here never stops the group delete.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ResourceGroup)
    $config = Get-FrontDoorConfig -Skin $Skin -SubscriptionId $SubscriptionId
    if ($ResourceGroup -cne $config.release.resourceGroup) {
        Write-Warning "Front door: '$ResourceGroup' is not the ticketing group '$($config.release.resourceGroup)', so its trigger hook did nothing."
        return 'skipped: not the ticketing group'
    }
    try {
        $tenant = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('account', 'show', '--query', 'tenantId', '-o', 'tsv')
        $context = New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $tenant -ResourceGroupName $config.sreGroup -AgentName $config.agentName -TimeoutSeconds 30
        if (-not (Get-FrontDoorTrigger -Context $context -Name $config.triggerName)) { return "trigger '$($config.triggerName)': absent" }
        if (-not $PSCmdlet.ShouldProcess($config.triggerName, 'remove the front-door trigger from the agent')) { return "would delete trigger '$($config.triggerName)' before the group is deleted" }
        $result = Remove-FrontDoorTrigger -Context $context -Config $config -Confirm:$false
    } catch {
        Write-Warning "Front door: the trigger '$($config.triggerName)' could not be checked or removed ($($_.Exception.Message)). If the agent is running, run Invoke-FrontDoor.ps1 -Action Reset to remove it. The group delete goes on."
        return 'skipped: the agent could not be reached'
    }
    return "trigger '$($config.triggerName)': $($result.state)"
}

Export-ModuleMember -Function Get-SreFrontDoorReadinessCheck, Invoke-SreFrontDoorPreRemove
