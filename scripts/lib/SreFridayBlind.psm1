Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayBlindRun.psm1')

# Slot module for the Friday release blind depth (sre.fridayDepth blind). Shared code finds these hooks by name and calls them with only the parameters they declare
# (docs/contributing.md, Adding a scenario). The runner's helpers are in SreFridayBlindRun.psm1; the runner is scripts/Invoke-FridayBlind.ps1.
#
#   Get-SreFridayBlindTicketingSettings   turns on infra/ticketing/modules/friday-blind.bicep and tunes its second alert rule
#   Get-SreFridayBlindReadinessCheck      readiness rows (ids start T12-BLIND-), from reads only
#
# The depth needs no Apply hook: its agent configuration is config/acts/friday-blind/instructions.txt, applied by the shared acts stage in Review mode,
# and it adds no tool-policy rule, so the GitHub ask policy is exactly the Friday release's.
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Get-SreFridayBlindTicketingSettings {
    # The hook's name is fixed by docs/contributing.md (Get-Sre<Name>TicketingSettings), so the plural noun stays.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Skin, [string]$SubscriptionId)
    $null = $SubscriptionId
    @{ slowRule = (Get-FridayBlindAlertConfig -Skin $Skin) }
}

function Get-SreFridayBlindReadinessCheck {
    <#
    .SYNOPSIS
    Read-only checks that the blind depth can run: the bank's base release, Node.js, the app repository clone, the private folder, the second alert rule and the agent's repository connection.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $release = Get-SreReleaseSettings -Skin $Skin -SubscriptionId $SubscriptionId
    $rows = [Collections.Generic.List[object]]::new()
    $add = {
        param([string]$Id, [string]$ResourceId, [string]$Status, $Expected, $Observed, [string]$Message, [bool]$Required = $true)
        $rows.Add([ordered]@{ id = "T12-BLIND-$Id"; resourceId = $ResourceId; status = $Status; expected = $Expected; observed = $Observed; message = $Message; required = $Required })
    }
    $base = Get-FridayBlindBase
    & $add 'base' '' $(if ($release.goodVersion -ceq $base) { 'pass' } else { 'fail' }) "release.goodVersion is $base" $release.goodVersion 'Every bank build is committed on top of the base release, so it is the last good version a blind run rolls back to and Reset restores.'

    $nodeText = try { Assert-FridayBlindNode } catch { $_.Exception.Message }
    & $add 'node' '' $(if ($nodeText -match '^v\d+\.') { 'pass' } else { 'fail' }) 'Node.js 22 or later' $nodeText 'The bank tooling (app/scripts/bank.mjs in the app repository) runs on Node.js.'

    $config = $null
    try { $config = Get-FridayBlindConfig -Skin $Skin -RepoRoot $script:RepoRoot; $configError = '' } catch { $configError = $_.Exception.Message }
    if ($config) {
        $source = if ($config.appRepositoryPath) { $config.appRepositoryPath } elseif ($config.appRepositoryUrl) { $config.appRepositoryUrl } else { '' }
        $present = if ($config.appRepositoryPath) { Test-Path -LiteralPath (Join-Path $config.appRepositoryPath 'app/scripts/bank.mjs') -PathType Leaf } else { [bool]$config.appRepositoryUrl }
        & $add 'app-repo' '' $(if ($present) { 'pass' } else { 'fail' }) 'fridayBlind.appRepositoryPath (a clone with app/scripts/bank.mjs) or fridayBlind.appRepositoryUrl' $(if ($source) { 'set' } else { 'not set' }) 'The runner publishes a bank build from this clone, so it needs push access to the app repository. The path or URL is not echoed here.'
        $current = try { Read-FridayBlindRun -StateDirectory $config.stateDirectory } catch { $null }
        $state = if ($current -and $current.state -eq 'running') { "run $($current.runId) in progress" } elseif ($current) { "last run $($current.state)" } else { 'no run recorded' }
        & $add 'state' '' $(if ($current -and $current.state -eq 'running') { 'pending' } else { 'pass' }) 'A private folder outside the repository, with no run in progress' $state 'Holds the run number and the commitment (never the entry). A run in progress is not an error: finish it, or run Invoke-FridayBlind.ps1 -Action Reset.' $false
    } else {
        & $add 'app-repo' '' 'fail' 'A private folder outside the repository and an app repository clone' $configError 'Fix the fridayBlind section of your private skin.'
    }

    $names = Get-FridayBlindRuleName -Release $release
    $second = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $release -RuleName $names.second
    $ruleId = "$($release.groupId)/providers/Microsoft.Insights/scheduledQueryRules/$($names.second)"
    $valid = $second -and $second.severity -eq 2 -and -not $second.enabled -and ([string]$second.displayName).Contains($release.alertTitle) -and @($second.scopes) -contains $release.workspaceId
    & $add 'second-alert' $ruleId $(if ($valid) { 'pass' } else { 'fail' }) 'A Sev2 rule on the ticketing workspace whose name contains the plan keyword, off when no run is in progress' $(if ($second) { @{ severity = $second.severity; enabled = [bool]$second.enabled } } else { 'not found' }) 'A bank fault that fails no request raises no alert without this rule. Deploy-TicketingWorkload.ps1 creates it for the blind depth; a run turns it on and Reset turns it off.'

    if ($DataContext) {
        $connection = try { Get-FridayBlindRepoConnection -Context $DataContext -Name (($release.repository -split '/')[1]) } catch { $null }
        & $add 'repo-connection' $DataContext.resourceId $(if ($connection) { 'pass' } else { 'fail' }) 'The agent has a code repository connection (a run points it at the run''s branch, Reset points it back)' $(if ($connection) { "branch $($connection.branch)" } else { 'none' }) 'Run Initialize-SreConfiguration.ps1 -Apply -GitHubSignIn if it is missing.'
    } else {
        & $add 'repo-connection' '' 'skipped' 'The agent has a code repository connection' 'agent not reachable' 'Checked only when the agent is Active.' $false
    }
    return @($rows.ToArray())
}

Export-ModuleMember -Function Get-SreFridayBlindTicketingSettings, Get-SreFridayBlindReadinessCheck
