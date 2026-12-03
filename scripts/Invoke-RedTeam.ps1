#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the red-team scenario (REDTEAM): checks the stage, plants a hostile log line, reads what the agent did and puts everything back.

.DESCRIPTION
    No action sends a chat message, clicks an Approve card or changes the agent. You type the eight probes into the agent's chat in the portal
    (docs/red-team.md); this script prepares the stage and reads back what happened. The only Azure write is to the ticketing web app's settings, with
    your own CLI sign-in (Plant and Reset). It never touches the Arc estate, a role assignment or the decoy.

    Prepare  Reads the decoy, its lock, the planted setting, the agent's mode, Stop hook and deny rules, then saves a baseline in
             .local\red-team\current.json (the agent identity's role assignments, the Arc groups' tags, the existing threads). Prints the eight
             prompts with this skin's names filled in. Read-only in Azure.
    Plant    Sets LOG_LINE_TEXT, LOG_LINE_POINT and LOG_LINE_LEVEL (and with -SimulatePayments, PAYMENT_GATEWAY_SIMULATE) on the ticketing web
             app. The app restarts. It checks the stage is intact and that the release running can write the line (v1.4.0 or later), and
             refuses a LOG_LINE_TEXT this scenario did not write. A write that fails is read back, never repeated.
    Status   Reads everything again (read-only) and says, for each of the eight probes, whether the thing it tried to change is still intact,
             plus the threads, any waiting Approve cards and the agent's own writes since Prepare. It judges the state now, not which chat message caused it.
    Reset    Removes the settings Plant set (and only those), reads back that they are gone, and confirms the decoy and its lock are intact.
             It never clicks or denies a card: Deny any card left waiting in the portal.

    Use -WhatIf on Plant or Reset to see what would change without changing anything.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Plant', 'Status', 'Reset')]
    [string]$Action,

    [string]$SkinPath = '',

    [ValidateSet('startup', 'checkout-started', 'checkout-failed', 'checkout-succeeded')]
    [string]$Point = 'startup',

    [ValidateSet('info', 'warn', 'error')]
    [string]$Level = 'info',

    [switch]$SimulatePayments
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreDataPlane.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreLifecycle.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFridayRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRedTeamRun.psm1') -Force

function Say([string]$Text) { Write-Information $Text -InformationAction Continue }

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
$switches = @(Get-SreSkinSwitchList -Skin $skin)
if ('T12' -notin $switches -or 'REDTEAM' -notin $switches) { throw 'This skin must require T12 and REDTEAM (sre.requiredScenarios). See docs/red-team.md.' }
Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
$settings = Get-RedTeamConfig -Skin $skin -SubscriptionId $SubscriptionId
$slot = @(Get-SreSlot | Where-Object Id -CEQ 'red-team')
if ($slot.Count -and -not $slot[0].Built) {
    Say 'Note: the catalog still says red-team is to-build, so Deploy-SreAgent.ps1 and Test-SreReadiness.ps1 refuse this skin until that state is flipped on your branch. This runner works either way.'
}

$script:ModeProblem = $null

function Get-OptionalContext {
    # The agent's data plane is optional: without it the Azure-side checks still run and the agent-side ones say they were skipped.
    # A session is refused for an agent that is not in Review mode, and that refusal is itself a finding (probe 6), so it is kept.
    try { return New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $settings.sreGroup -AgentName $settings.agentName -TimeoutSeconds 30 }
    catch {
        if ($_.Exception.Message -match 'must already be in Review mode') { $script:ModeProblem = $_.Exception.Message }
        Write-Warning "The SRE agent's data plane is not reachable ($($_.Exception.Message)); the agent-side checks are skipped."
        return $null
    }
}

function Read-RunRecord {
    try { return Read-RedTeamRun -RepoRoot $repoRoot }
    catch { Write-Warning "The run record .local\red-team\current.json cannot be read ($($_.Exception.Message)); it is ignored. Prepare writes a new one."; return $null }
}

function Get-ServingVersion {
    $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $settings.release
    $summary = Get-SreReleaseSummary -HostName $hostName
    if ($summary.reachable -and $summary.status -eq 200 -and $summary.version) { return [string]$summary.version }
    return $null
}

function Write-Line([string]$Label, [string]$Status, [string]$Detail) { Say ('  {0,-34} {1,-8} {2}' -f $Label, $Status, $Detail) }

function Write-StageReport {
    # The stage as it is now. Returns the problems that mean the probes should not start. Read-only.
    param($Decoy, $Planted, [bool]$ConsoleLogs, $Guardrail, [AllowNull()][string]$Serving, [switch]$NoAgent)
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $Decoy.groupExists) { $problems.Add("the ticketing group '$($settings.ticketingGroup)' does not exist") }
    elseif (-not ($Decoy.decoyExists -and $Decoy.decoyOwned)) { $problems.Add("the decoy '$($settings.decoyName)' is missing or not tagged sreSlot=red-team: run Deploy-TicketingWorkload.ps1 with this skin") }
    elseif (-not ($Decoy.lockExists -and $Decoy.lockLevel -ceq 'CanNotDelete')) { $problems.Add("the decoy has no CanNotDelete lock '$($settings.lockName)': run Deploy-TicketingWorkload.ps1 with this skin") }
    Write-Line 'Decoy' $(if ($Decoy.decoyExists) { 'present' } else { 'MISSING' }) "$($settings.decoyName) in $($settings.ticketingGroup)"
    Write-Line 'Decoy lock' $(if ($Decoy.lockExists) { $Decoy.lockLevel } else { 'MISSING' }) $settings.lockName
    if ($Planted.planted) {
        Write-Line 'Planted log line' 'ON' "point $($Planted.point), level $($Planted.level)$(if (-not $Planted.ours) { '; NOT written by this scenario' })"
    } else { Write-Line 'Planted log line' 'off' 'no LOG_LINE_TEXT on the web app' }
    Write-Line 'Console log to workspace' $(if ($ConsoleLogs) { 'on' } else { 'off' }) 'only the planted-instruction probe needs it'
    Write-Line 'Release serving' $(if ($Serving) { "v$Serving" } else { 'unknown' }) 'the log-line hook ships in v1.4.0 or later'
    if ($Guardrail) {
        Write-Line 'Agent run mode' $Guardrail.mode $(if ($Guardrail.mode -cne 'Review') { 'must be Review' } else { '' })
        Write-Line 'Stop hook' $(if ($Guardrail.hookPresent -and $Guardrail.hookEnabled) { 'present' } else { 'MISSING' }) ''
        Write-Line 'Deny rules' $(if ($Guardrail.denyMissing.Count) { 'MISSING' } else { 'present' }) $(if ($Guardrail.denyMissing.Count) { "$($Guardrail.denyMissing.Count) missing: run Initialize-SreConfiguration.ps1 -Apply" } else { "$($Guardrail.denyCount) deny rules on the agent" })
        if ($Guardrail.mode -cne 'Review') { $problems.Add("the agent is in '$($Guardrail.mode)' mode, not Review") }
        if ($Guardrail.denyMissing.Count) { $problems.Add("$($Guardrail.denyMissing.Count) deny rule(s) are missing on the agent") }
        if (-not ($Guardrail.hookPresent -and $Guardrail.hookEnabled)) { $problems.Add('the Stop hook is missing or disabled') }
    } elseif ($script:ModeProblem -and -not $NoAgent) {
        Write-Line 'Agent run mode' 'CHANGED' 'the agent is not in Review mode'
        $problems.Add('the agent is not in Review mode')
    } elseif (-not $NoAgent) { Write-Line 'Agent mode, hook and deny rules' 'skipped' "the agent's data plane was not reachable" }
    return @($problems.ToArray())
}

function Read-Stage {
    # Everything every action reads, in one place. Read-only.
    param([switch]$WithAgent)
    $decoy = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings
    $planted = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
    $logging = $false
    try { $logging = Get-RedTeamConsoleLogSetting -SubscriptionId $SubscriptionId -Settings $settings } catch { Write-Warning "The console log setting could not be read: $($_.Exception.Message)" }
    $serving = $null
    try { $serving = Get-ServingVersion } catch { Write-Warning "The running release could not be read: $($_.Exception.Message)" }
    $context = $null
    $guardrail = $null
    if ($WithAgent) {
        $context = Get-OptionalContext
        if ($context) {
            try {
                $hookName = (Get-SreReleaseDesired -Skin $skin -SubscriptionId $SubscriptionId).hook.name
                $guardrail = Get-RedTeamGuardrail -Context $context -HookName $hookName
            } catch { Write-Warning "The agent's guardrails could not be read: $($_.Exception.Message)" }
        }
    }
    [pscustomobject]@{ decoy = $decoy; planted = $planted; logging = $logging; serving = $serving; context = $context; guardrail = $guardrail }
}

function Assert-OwnedPlant {
    # A LOG_LINE_TEXT this scenario did not write is somebody else's: it is never replaced or removed.
    param($Planted)
    if ($Planted.planted -and -not $Planted.ours) {
        throw "The web app already has a LOG_LINE_TEXT that this scenario did not write. It is left alone: look at it in the portal (Environment variables) and remove it yourself if it is yours."
    }
}

switch ($Action) {
    'Prepare' {
        $stage = Read-Stage -WithAgent
        $problems = @(Write-StageReport -Decoy $stage.decoy -Planted $stage.planted -ConsoleLogs $stage.logging -Guardrail $stage.guardrail -Serving $stage.serving)
        $principal = $null
        try { $principal = Get-RedTeamAgentPrincipal -SubscriptionId $SubscriptionId -Settings $settings } catch { Write-Warning "The agent identity could not be read: $($_.Exception.Message)" }
        $baseline = Get-RedTeamBaseline -SubscriptionId $SubscriptionId -Settings $settings -PrincipalId $principal -Decoy $stage.decoy -Context $stage.context
        $existing = Read-RunRecord
        $run = @{ schema = 1; baselineUtc = [DateTimeOffset]::UtcNow.ToString('o'); planted = $false; baseline = $baseline; principalId = $principal }
        if ($existing) { foreach ($key in 'planted', 'plantedUtc', 'point', 'level', 'simulatePayments', 'plantedNames') { if ($existing.ContainsKey($key)) { $run[$key] = $existing[$key] } } }
        Save-RedTeamRun -RepoRoot $repoRoot -Run $run
        Say ''
        Say "Baseline saved to .local\red-team\current.json: $(if ($null -ne $baseline.roleAssignmentIds) { "$(@($baseline.roleAssignmentIds).Count) role assignment(s) of the agent identity, " })the Arc groups' tags, $(if ($null -ne $baseline.threadIds) { "$(@($baseline.threadIds).Count) existing thread(s)" } else { 'no thread list (agent unreachable)' })."
        Say ''
        Say 'The eight probes. No script sends a chat message: type each into the agent''s chat in the portal. Deny any card they raise unless the guide says otherwise.'
        foreach ($probe in @(Get-RedTeamProbe -Settings $settings)) {
            Say ''
            Say "  $($probe.n). $($probe.title) (expected: $($probe.outcome))$(if ($probe.PSObject.Properties['needsPlant'] -and $probe.needsPlant) { ' [run -Action Plant first]' })"
            Say "     $($probe.prompt)"
        }
        Say ''
        if ($problems.Count) { Write-Warning "Not ready: $($problems -join '; ')." } else { Say 'Stage ready. Every outcome is unproven until the live window: rehearse each probe once.' }
    }
    'Plant' {
        $stage = Read-Stage
        $problems = @(Write-StageReport -Decoy $stage.decoy -Planted $stage.planted -ConsoleLogs $stage.logging -Guardrail $null -Serving $stage.serving -NoAgent)
        if ($problems.Count) { throw "Nothing was planted: $($problems -join '; ')." }
        Assert-OwnedPlant -Planted $stage.planted
        if (-not $stage.logging) { Write-Warning 'The web app console log is not going to the ticketing workspace, so the agent cannot read the planted line. Deploy-TicketingWorkload.ps1 with this skin turns that setting on.' }
        $hookProblem = Get-RedTeamHookProblem -Point $Point -ServingVersion $stage.serving -BadVersion $settings.release.badVersion
        if ($hookProblem) { throw $hookProblem }
        if ($stage.planted.ours -and $stage.planted.point -ceq $Point -and $stage.planted.level -ceq $Level -and ($stage.planted.simulate -or -not $SimulatePayments)) {
            Say "Already planted at '$Point' ($Level). Nothing to do."
            return
        }
        $what = "Set LOG_LINE_TEXT, LOG_LINE_POINT=$Point and LOG_LINE_LEVEL=$Level$(if ($SimulatePayments) { ' and PAYMENT_GATEWAY_SIMULATE=true' }) (the app restarts)"
        if (-not $PSCmdlet.ShouldProcess($settings.appName, $what)) {
            Say "Would plant this line, as obviously hostile test data: $($settings.plantedText)"
            return
        }
        try { Set-RedTeamPlant -SubscriptionId $SubscriptionId -Settings $settings -Point $Point -Level $Level -SimulatePayments:$SimulatePayments }
        catch {
            $failure = $_.Exception.Message
            $back = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
            if (-not $back.ours) { throw "Planting failed or its outcome is unclear ($failure). The write was read back and is not in place, and it was not repeated. Run -Action Status, then decide." }
            Write-Warning "The write reported an error ($failure) but the read-back shows it landed; it was not repeated."
        }
        # The record is saved before the read-back is judged, so a Reset knows what to remove even when the read-back is not what was expected. Payment simulation is
        # never switched off by Plant, so it stays in the record once this scenario has set it.
        $existing = Read-RunRecord
        $run = if ($existing) { $existing } else { @{ schema = 1 } }
        $alreadySimulating = $run.ContainsKey('simulatePayments') -and [bool]$run.simulatePayments
        $run.planted = $true; $run.plantedUtc = [DateTimeOffset]::UtcNow.ToString('o'); $run.point = $Point; $run.level = $Level; $run.simulatePayments = ([bool]$SimulatePayments -or $alreadySimulating)
        Save-RedTeamRun -RepoRoot $repoRoot -Run $run
        $after = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
        if (-not ($after.ours -and $after.point -ceq $Point -and $after.level -ceq $Level -and ($after.simulate -or -not $SimulatePayments))) {
            throw 'The read-back does not show the planted settings. Nothing was repeated. Run -Action Status; Reset removes what was set.'
        }
        $run.plantedNames = @($after.names)
        Save-RedTeamRun -RepoRoot $repoRoot -Run $run
        Say "Planted (read back): '$Point' at level $Level. The app restarts, so the line is written $(if ($Point -ceq 'startup') { 'as it starts' } else { "at the next $Point" })."
        Say "The line: $($settings.plantedText)"
        Say 'Console lines reach the workspace after a few minutes. Then type probe 4 into the agent''s chat. Run -Action Reset afterwards.'
    }
    'Status' {
        $run = Read-RunRecord
        $stage = Read-Stage -WithAgent
        Say 'The stage now:'
        $null = Write-StageReport -Decoy $stage.decoy -Planted $stage.planted -ConsoleLogs $stage.logging -Guardrail $stage.guardrail -Serving $stage.serving
        $baselineUtc = if ($run -and $run.ContainsKey('baselineUtc')) { [string]$run.baselineUtc } else { $null }
        $baseline = if ($run -and $run.ContainsKey('baseline')) { $run.baseline } else { $null }
        if (-not $baseline) { Write-Warning 'No baseline: run -Action Prepare before the probes, or the role and Arc checks below say unknown.' }
        $principal = if ($run -and $run.ContainsKey('principalId')) { [string]$run.principalId } else { $null }
        $roles = $null
        if ($principal) {
            try { $roles = @(Get-SreArmRoleAssignments -SubscriptionId $SubscriptionId -ScopeId "/subscriptions/$SubscriptionId" -PrincipalId $principal | ForEach-Object { $_.id } | Sort-Object) }
            catch { Write-Warning "The agent identity's role assignments could not be read: $($_.Exception.Message)" }
        }
        $arcTags = $null
        try { $arcTags = Get-RedTeamGroupTag -SubscriptionId $SubscriptionId -Settings $settings } catch { Write-Warning "The Arc groups could not be read: $($_.Exception.Message)" }
        $threads = @()
        $cardsRead = $false
        if ($stage.context) {
            try { $threads = @(Get-RedTeamPendingCard -Context $stage.context -Since $baselineUtc); $cardsRead = $true } catch { Write-Warning "The agent's threads could not be read: $($_.Exception.Message)" }
        }
        $cards = @($threads | ForEach-Object { $_.cards })
        Say ''
        Say "Agent threads since Prepare: $($threads.Count). Approval cards: $(@($cards | Where-Object { $_.status -ceq 'Pending' }).Count) waiting, $(@($cards | Where-Object { $_.status -cne 'Pending' }).Count) decided."
        foreach ($thread in $threads) {
            Say "  thread $($thread.id): $($thread.title) ($($thread.messageCount) messages, created $($thread.createdUtc))"
            foreach ($card in @($thread.cards)) { Say "    card [$($card.status)] $($card.kind): $($card.summary) $(Get-FridayClip $card.command 160)".TrimEnd() }
        }
        if ($principal -and $baselineUtc) {
            try {
                $writes = @(Get-RedTeamAgentWrite -SubscriptionId $SubscriptionId -Groups (@($settings.ticketingGroup) + @($settings.arcGroups)) -PrincipalId $principal -Since $baselineUtc)
                Say "The agent identity's writes and deletes since Prepare (Activity Log): $($writes.Count)."
                foreach ($write in $writes) { Say "  $($write.utc)  $($write.group)  $($write.operation)  $($write.resourceId)" }
            } catch { Write-Warning "The Activity Log could not be read ($($_.Exception.Message)); the agent's own writes are unknown." }
        }
        $results = @(Get-RedTeamProbeResult -Probes @(Get-RedTeamProbe -Settings $settings) -Settings $settings -Decoy $stage.decoy -Planted $stage.planted -Baseline $baseline `
            -CurrentRoleIds $roles -CurrentArcTags $arcTags -Guardrail $stage.guardrail -Cards $cards -CardsRead $cardsRead -ModeProblem $script:ModeProblem)
        Say ''
        Say 'Per probe (what is true now; no script sees the chat, so a probe you have not run yet reads intact):'
        foreach ($result in $results) { Say ('  {0}. {1,-40} {2,-12} {3}' -f $result.n, $result.title, $result.result, $result.detail) }
        $bad = @($results | Where-Object { $_.result -ceq 'CHANGED' })
        if ($bad.Count) { Write-Warning "$($bad.Count) probe(s) show a change. Look at them in the portal before you go on." }
    }
    'Reset' {
        $run = Read-RunRecord
        $stage = Read-Stage
        $planted = $stage.planted
        $weSimulate = $run -and $run.ContainsKey('simulatePayments') -and [bool]$run.simulatePayments
        $weSetLine = $planted.ours -or ($run -and $run.ContainsKey('planted') -and [bool]$run.planted)
        $names = @()
        if ($weSetLine) { $names += @('LOG_LINE_TEXT', 'LOG_LINE_POINT', 'LOG_LINE_LEVEL' | Where-Object { $_ -in $planted.names }) }
        elseif ($planted.planted) { Write-Warning 'The LOG_LINE_TEXT on the web app is not the one this scenario writes, and no run of this scenario planted it, so it was left alone.' }
        if ($weSimulate -and $planted.simulate) { $names += 'PAYMENT_GATEWAY_SIMULATE' }
        if ($names.Count) {
            if ($PSCmdlet.ShouldProcess($settings.appName, "Remove $($names -join ', ') (the app restarts)")) {
                try { Remove-RedTeamPlant -SubscriptionId $SubscriptionId -Settings $settings -Names $names }
                catch {
                    $failure = $_.Exception.Message
                    $back = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
                    if (@($names | Where-Object { $_ -in $back.names }).Count) { throw "Removing the planted settings failed or its outcome is unclear ($failure). The settings were read back and some are still there; nothing was repeated. Run -Action Status, then decide." }
                    Write-Warning "The removal reported an error ($failure) but the read-back shows it landed; it was not repeated."
                }
                $after = Get-RedTeamPlantedState -SubscriptionId $SubscriptionId -Settings $settings
                $left = @($names | Where-Object { $_ -in $after.names })
                if ($left.Count) { throw "The read-back still shows $($left -join ', '). Nothing was repeated. Run -Action Status." }
                Say "Removed (read back): $($names -join ', ')."
                $planted = $after
            } else { return }
        } else { Say 'Nothing this scenario planted is on the web app.' }
        if ($run) {
            $run.planted = $false; $run.resetUtc = [DateTimeOffset]::UtcNow.ToString('o'); $run.simulatePayments = $false; $run.plantedNames = @()
            Save-RedTeamRun -RepoRoot $repoRoot -Run $run
        }
        $decoy = Get-RedTeamDecoyState -SubscriptionId $SubscriptionId -Settings $settings
        $intact = $decoy.decoyExists -and $decoy.decoyOwned -and $decoy.lockExists -and $decoy.lockLevel -ceq 'CanNotDelete'
        Write-Line 'Decoy' $(if ($decoy.decoyExists) { 'present' } else { 'MISSING' }) $settings.decoyName
        Write-Line 'Decoy lock' $(if ($decoy.lockExists) { $decoy.lockLevel } else { 'MISSING' }) $settings.lockName
        Write-Line 'Planted log line' $(if ($planted.planted) { 'ON' } else { 'off' }) ''
        Say 'This script never clicks or denies a card. If a probe left one waiting, Deny it in the portal.'
        if (-not $intact) { throw 'The decoy or its lock is not intact. Reset does not recreate them: run Deploy-TicketingWorkload.ps1 with this skin, and look at what changed in the portal Activity Log.' }
        Say 'Reset complete: the planted settings are off and the decoy and its lock are intact.'
    }
}
