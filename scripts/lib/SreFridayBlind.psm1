Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreReleaseExtras.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreSlots.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayBlindRun.psm1')

# Slot module for the Friday release blind depth (sre.fridayDepth blind). Shared code finds these hooks by name and calls them with only the parameters they declare
# (docs/contributing.md, Adding a scenario). The runner's helpers are in SreFridayBlindRun.psm1; the runner is scripts/Invoke-FridayBlind.ps1.
#
#   Get-SreFridayBlindTicketingSettings   turns on infra/ticketing/modules/friday-blind.bicep and tunes its second alert rule
#   Get-SreFridayBlindReadinessCheck      readiness rows (ids start T12-BLIND-), from reads only
#   Get-SreFridayBlindPlan                what the Apply hook would write (one Stop hook), from reads only
#   Invoke-SreFridayBlindApply            writes that one Stop hook: read first, back up, write only on a difference, read back, never delete
#
# The handler instructions are config/acts/friday-blind/instructions.txt, applied by the shared acts stage in Review mode. The scaffold has no folder for hooks,
# so the second Stop hook (config/acts/friday-blind/hooks/blind-closing-check.md) is written by the Apply hook. The depth adds no tool-policy rule, so the
# GitHub ask policy is exactly the Friday release's.
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Get-SreFridayBlindTicketingSettings {
    # The hook's name is fixed by docs/contributing.md (Get-Sre<Name>TicketingSettings), so the plural noun stays.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Skin, [string]$SubscriptionId)
    $null = $SubscriptionId
    @{ slowRule = (Get-FridayBlindAlertConfig -Skin $Skin) }
}

function Get-FridayBlindHookDesired {
    <#
    .SYNOPSIS
    The blind closing-check Stop hook, rendered from config/acts/friday-blind/hooks/blind-closing-check.md (LF line endings, as the agent stores it). Pure.
    #>
    param([string]$RepoRoot = $script:RepoRoot)
    $path = Join-Path $RepoRoot 'config/acts/friday-blind/hooks/blind-closing-check.md'
    $parsed = ConvertFrom-SreMarkdownConfig -Text (ConvertTo-SreLf (Get-Content -LiteralPath $path -Raw))
    if ($parsed.meta['eventType'] -ne 'Stop' -or -not $parsed.meta['name'] -or -not $parsed.body) { throw 'The blind closing-check hook needs a name, eventType Stop and a prompt body.' }
    [ordered]@{
        name = [string]$parsed.meta['name']; description = [string]$parsed.meta['description']; eventType = 'Stop'
        activationMode = [string]$parsed.meta['activationMode']; timeout = [int]$parsed.meta['timeout']; maxRejections = [int]$parsed.meta['maxRejections']
        prompt = $parsed.body
    }
}

function Read-FridayBlindHook {
    param([Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][string]$Name)
    $item = Read-SreItem -Context $Context -Path "/api/v2/extendedAgent/hooks/$([uri]::EscapeDataString($Name))" -What "Read hook $Name"
    if ($item) { return (ConvertTo-SreHashtable $item.Body) }
    return $null
}

function Get-FridayBlindHookOperation {
    <#
    .SYNOPSIS
    The one write that would make the agent's hook match the desired one, or $null when it already does. Pure.
    .DESCRIPTION
    A live agent stores a hook but never returns properties.enabled, so only an explicit false counts as drift (the same rule as the Friday release's own hook).
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Desired, [AllowNull()][Collections.IDictionary]$Observed)
    $properties = if ($Observed -and $Observed['properties']) { $Observed['properties'] } else { @{} }
    $body = if ($properties['hook']) { $properties['hook'] } else { @{} }
    $same = $Observed -and [string]$properties['eventType'] -ceq $Desired.eventType -and [string]$properties['activationMode'] -ceq $Desired.activationMode -and
        [string]$properties['description'] -ceq $Desired.description -and ($null -eq $properties['enabled'] -or $properties['enabled'] -eq $true) -and [string]$body['type'] -ceq 'prompt' -and
        (ConvertTo-SreLf $body['prompt']) -ceq $Desired.prompt -and $body['timeout'] -eq $Desired.timeout -and $body['maxRejections'] -eq $Desired.maxRejections
    if ($same) { return $null }
    @{
        name = "hook:$($Desired.name)"; reason = $(if ($Observed) { 'update' } else { 'create' }); method = 'Put'; path = "/api/v2/extendedAgent/hooks/$([uri]::EscapeDataString($Desired.name))"
        body = @{ name = $Desired.name; type = 'GlobalHook'; tags = @(); properties = @{
            eventType = $Desired.eventType; activationMode = $Desired.activationMode; description = $Desired.description; enabled = $true
            hook = @{ type = 'prompt'; prompt = $Desired.prompt; timeout = $Desired.timeout; maxRejections = $Desired.maxRejections } } }
        before = $Observed
    }
}

function Get-SreFridayBlindPlan {
    <#
    .SYNOPSIS
    What the Apply hook would write: the blind closing-check Stop hook, from one read.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Context, [AllowNull()][Collections.IDictionary]$Desired)
    $null = $Desired
    $hook = Get-FridayBlindHookDesired
    $operation = Get-FridayBlindHookOperation -Desired $hook -Observed (Read-FridayBlindHook -Context $Context -Name $hook.name)
    @{ hook = @{ name = $hook.name; action = $(if ($operation) { $operation.reason } else { 'none' }) } }
}

function Invoke-SreFridayBlindApply {
    <#
    .SYNOPSIS
    Writes the blind closing-check Stop hook: reads first, writes only on a difference, backs up what it read, reads back, never deletes. The Friday release's own closing check is untouched.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Context, [AllowNull()][Collections.IDictionary]$Desired, [Parameter(Mandatory)][string]$BackupPath,
        [ValidateRange(1, 600)][int]$ReadBackSeconds = 90
    )
    $null = $Desired
    $hook = Get-FridayBlindHookDesired
    $observed = Read-FridayBlindHook -Context $Context -Name $hook.name
    $operation = Get-FridayBlindHookOperation -Desired $hook -Observed $observed
    if (-not $operation) { return @{ changed = $false; verified = $true; hook = $hook.name } }
    if (-not $PSCmdlet.ShouldProcess($Context.resourceId, "Back up and $($operation.reason) the Stop hook $($hook.name) (Review mode stays; nothing is deleted)")) { return @{ changed = $false; verified = $false; hook = $hook.name; preview = $operation.reason } }
    $backup = Write-SreSlotBackup -BackupPath $BackupPath -SlotId 'friday-blind' -Observed @{ hook = $observed }
    $response = Invoke-SreData -Context $Context -Method PUT -Path $operation.path -Body $operation.body
    Assert-SreDataSuccess -Response $response -What "Apply $($operation.name)"
    Write-Information -MessageData "  applied $($operation.name) (HTTP $($response.Status), $($response.Ms) ms)" -InformationAction Continue
    $deadline = [DateTime]::UtcNow.AddSeconds($ReadBackSeconds)
    while (Get-FridayBlindHookOperation -Desired $hook -Observed (Read-FridayBlindHook -Context $Context -Name $hook.name)) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Read-back does not show $($operation.name) after $ReadBackSeconds s. Nothing was replayed; inspect with Initialize-SreConfiguration.ps1 -Inspect and the backup before you apply again."
        }
        Start-Sleep -Seconds $(if ($ReadBackSeconds -lt 10) { 1 } else { 5 })
    }
    @{ changed = $true; verified = $true; hook = $hook.name; backupPath = $backup }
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
        $hookDesired = Get-FridayBlindHookDesired
        $hookPending = try { [bool](Get-FridayBlindHookOperation -Desired $hookDesired -Observed (Read-FridayBlindHook -Context $DataContext -Name $hookDesired.name)) } catch { $true }
        & $add 'closing-check' $DataContext.resourceId $(if ($hookPending) { 'fail' } else { 'pass' }) 'The blind closing-check Stop hook present, not disabled and current' $(if ($hookPending) { 'missing or different' } else { 'current' }) 'Without it a blind run still works, but nothing asks the closing summary to name a file, lines and mechanism. Run Initialize-SreConfiguration.ps1 -Apply.' $false
    } else {
        & $add 'repo-connection' '' 'skipped' 'The agent has a code repository connection' 'agent not reachable' 'Checked only when the agent is Active.' $false
        & $add 'closing-check' '' 'skipped' 'The blind closing-check Stop hook' 'agent not reachable' 'Checked only when the agent is Active.' $false
    }
    return @($rows.ToArray())
}

Export-ModuleMember -Function Get-SreFridayBlindTicketingSettings, Get-SreFridayBlindReadinessCheck, Get-SreFridayBlindPlan, Invoke-SreFridayBlindApply
