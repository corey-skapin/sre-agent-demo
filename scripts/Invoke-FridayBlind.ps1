#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the Friday release at its blind depth: release a build with a bug nobody has read, picked at random from the app repository's sealed bank, then reveal it and reset.

.DESCRIPTION
    Start     Publishes one random bank build (bank.mjs publish: a branch and a tag in the app repository, whose release workflow builds the zip),
              waits for the zip, points the agent's code repository connection at the run's branch, starts checkout traffic, proves a healthy baseline on the
              last good release, then points the web app at the bank build (WEBSITE_RUN_FROM_PACKAGE) with your own credentials. It never prints the entry.
              -Decoy also turns the spare alert rule into a second, unrelated alert for the run. -Difficulty easy, medium or hard limits the draw to entries of
              that difficulty (the bank tooling in your app repository clone must have the --difficulty option, or Start refuses); without it the draw is over every entry.
    Status    Reads the app, the traffic log, the alerts and the agent's threads, and records when each milestone first happened in the run record. It shows
              nothing that hints at the bug: no failure counts, no alert or thread names, no card text. With -Wait it polls until an Approve card is pending.
              It never approves anything: a person clicks Approve in the SRE portal.
    Reveal    Prints the sealed answer (needs -ShowAnswer), checks the draw against the commitment recorded at Start, and compares what the agent concluded with
              the truth, with a heuristic rubric per thread (file, line or range, mechanism words, rollback or redeploy) so a second run can be compared with
              the first. It reads the agent's threads and changes nothing.
    Reset     Stops the traffic, puts the last good release back, points the agent's repository connection at its own branch again, turns the second rule and
              the decoy off, and clears the run record. -DeleteThreads removes this run's investigation threads, and any stale Approve card with them.
              The bank branch, tag and release stay in the app repository (a tag is never moved or deleted).

    The run record, the traffic log and the bank's own state live in a private folder outside the repository (fridayBlind.stateDirectory in your skin, or -StateDirectory).
    Use -WhatIf on Start or Reset to see what would happen without changing anything: Start then publishes nothing.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Start', 'Status', 'Reveal', 'Reset')]
    [string]$Action,

    [string]$SkinPath = '',

    [string]$StateDirectory = '',

    [ValidateRange(0, 30)]
    [int]$BaselineMinutes = 5,

    [switch]$Wait,

    [ValidateRange(1, 120)]
    [int]$TimeoutMinutes = 30,

    [ValidateRange(1, 60)]
    [int]$PackageTimeoutMinutes = 20,

    [switch]$DeleteThreads,

    [switch]$Decoy,

    [switch]$NoSecondRule,

    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')]
    [string[]]$Exclude = @(),

    [ValidatePattern('^$|^[A-Za-z0-9._-]{1,64}$')]
    [string]$Seed = '',

    [ValidateSet('easy', 'medium', 'hard')]
    [string]$Difficulty = '',
    [switch]$ShowAnswer,

    [ValidateRange(0, 100000)]
    [int]$BankRun = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreDataPlane.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFridayRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFridayBlindRun.psm1') -Force

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
if (-not (Test-SreReleaseScenario -Skin $skin)) { throw 'This skin does not require T12. See docs/t12-friday-release.md.' }
if ((Get-SreSkinFridayDepth -Skin $skin) -cne 'blind') { throw 'This skin does not select the blind depth. Set "fridayDepth": "blind" in its sre section. See docs/friday-blind.md.' }
Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
$release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $SubscriptionId
$config = Get-FridayBlindConfig -Skin $skin -RepoRoot $repoRoot -StateDirectory $StateDirectory
$ruleName = Get-FridayBlindRuleName -Release $release
$agentGroup = "rg-$($skin.azure.namePrefix)-sre"
$agentName = [string]$skin.labels.agentName
$repositoryName = ($release.repository -split '/')[1]

function Write-Line {
    # Information stream with -InformationAction Continue: shown like Write-Host, and a caller can capture it with 6>&1.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    Write-Information -MessageData $Text -InformationAction Continue
}

function Get-OptionalContext {
    # The data plane is optional for Status, Reveal and Reset: without it the app, traffic and alerts are still reported.
    try { return New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $agentGroup -AgentName $agentName -TimeoutSeconds 30 }
    catch { Write-Warning "The SRE agent's data plane is not reachable ($($_.Exception.Message)); thread, card and repository details are skipped."; return $null }
}

function Read-RunRecord {
    # A record that cannot be read (for example a half-written file) is named as such. Reset moves it aside and carries on.
    param([switch]$MoveAside)
    try { return Read-FridayBlindRun -StateDirectory $config.stateDirectory }
    catch {
        $reason = $_.Exception.Message
        if (-not $MoveAside) { throw "The run record in $($config.stateDirectory) cannot be read ($reason). Run -Action Reset: it moves the record aside and carries on." }
        $aside = Join-Path $config.stateDirectory "unreadable-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')).json"
        Move-Item -LiteralPath (Join-Path $config.stateDirectory 'current.json') -Destination $aside -Force
        Write-Warning "The run record could not be read ($reason), so it was moved to $aside and Reset carries on without it. A traffic generator it started stops by itself within 2 hours."
        return $null
    }
}

function Read-Source {
    param([Collections.IDictionary]$Run, $Context)
    $summary = Get-SreReleaseSummary -HostName $Run.host
    $since = if ($Run.events.ContainsKey('releaseApplied')) { [string]$Run.events.releaseApplied } else { [string]$Run.startedUtc }
    $alerts = Get-FridayAlertObservation -Alerts (Get-FridayAlerts -SubscriptionId $SubscriptionId -Settings $release) -Since $since -AlertTitle $release.alertTitle
    $threads = @()
    if ($Context -and $Run.events.ContainsKey('releaseApplied')) {
        $found = Get-FridayThreadObservation -Threads (Get-SreThreads -Context $Context -Top 30) -Since $since -AlertTitle $release.alertTitle
        $threads = @($found.all | Sort-Object { [DateTimeOffset]::Parse($_.createdUtc, [Globalization.CultureInfo]::InvariantCulture) } | ForEach-Object {
            [pscustomobject]@{ id = $_.id; createdUtc = $_.createdUtc; title = $_.title; messages = @((Get-SreThreadMessages -Context $Context -ThreadId $_.id).Messages) }
        })
    }
    $version = if ($summary.reachable -and $summary.status -eq 200 -and $summary.version) { [string]$summary.version } else { $null }
    [pscustomobject]@{ summary = $summary; version = $version; health = (Get-FridayTrafficHealth -Run $Run); alerts = $alerts; threads = $threads }
}

function Sync-BlindRun {
    # Folds what the sources show into the run record. Traffic outcomes are never folded in: they would hint at the bug.
    param([Collections.IDictionary]$Run, $Sources)
    $servingTag = if ($Sources.version) { "v$($Sources.version)" } else { $null }
    $new = [Collections.Generic.List[string]]::new()
    if (-not $Sources.threads.Count) {
        $new.AddRange([string[]]@(Update-FridayRun -Run $Run -Traffic $null -Alerts $Sources.alerts -Thread $null -Messages @() -ServingVersion $servingTag))
    }
    $first = $true
    foreach ($thread in $Sources.threads) {
        $alerts = if ($first) { $Sources.alerts } else { $null }
        $new.AddRange([string[]]@(Update-FridayRun -Run $Run -Traffic $null -Alerts $alerts -Thread $thread -Messages $thread.messages -ServingVersion $servingTag))
        $first = $false
    }
    $Run.threadIds = @($Sources.threads | ForEach-Object { $_.id })
    Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $Run
    return @($new.ToArray())
}

function Show-RunStatus {
    param([Collections.IDictionary]$Run, $Sources)
    Format-FridayBlindRun -Run $Run -Traffic $Sources.health -ServingVersion $Sources.version -ServingRelease $Sources.summary.release -Release $release -ThreadCount $Sources.threads.Count | ForEach-Object { Write-Line $_ }
}

function Assert-HealthyBaseline {
    # The app reports a failed checkout only when it receives one. Release the bank build only while this run's generator is alive and its log shows recent
    # checkouts that all returned 200; otherwise stop, so a bad release can never go unnoticed because nothing was calling it.
    param([Collections.IDictionary]$Run, [switch]$WaitForFirstCall)
    $health = if ($WaitForFirstCall) { Wait-FridayTraffic -Run $Run -TimeoutSeconds 45 } else { Get-FridayTrafficHealth -Run $Run }
    $problem = Get-FridayBaselineProblem -Health $health
    if ($problem) { throw "Nothing was released: $problem." }
    return $health
}

function Close-AbortedRun {
    # Best effort, after a failure before the release: stop the traffic, turn the second rule off and mark the run aborted. Reset finishes the job.
    param([Collections.IDictionary]$Run)
    try { $null = Stop-FridayTraffic -Run $Run } catch { Write-Warning "The traffic generator could not be stopped: $($_.Exception.Message)" }
    if ($Run.secondRule) {
        try { Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.second -Properties @{ enabled = $false }; $Run.secondRule = $false }
        catch { Write-Warning "The second alert rule could not be turned off: $($_.Exception.Message)" }
    }
    $Run.state = 'aborted'
    Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $Run
}

switch ($Action) {
    'Start' {
        $existing = Read-RunRecord
        if ($existing -and $existing.state -in @('running', 'aborted')) { throw "A blind run is recorded ($($existing.runId), $($existing.state)). Run -Action Status, then -Action Reset." }
        if ($release.goodVersion -cne $config.baseVersion) { throw "Every bank build is committed on top of $($config.baseVersion), so release.goodVersion must be $($config.baseVersion) (it is $($release.goodVersion))." }
        $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
        $summary = Get-SreReleaseSummary -HostName $hostName
        if (-not ($summary.reachable -and $summary.status -eq 200 -and $summary.version -and "v$($summary.version)" -eq $release.goodVersion)) {
            throw "The app is not serving the last good release $($release.goodVersion) (it reports '$($summary.version)', HTTP $($summary.status)). Run -Action Reset first."
        }
        $states = Get-FridayRuleStates -SubscriptionId $SubscriptionId -Settings $release
        if (-not ($states[$ruleName.primary] -and -not $states[$ruleName.spare])) { throw "A blind run needs the primary alert rule on and the spare off. States: $(($states.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', '). Run -Action Reset." }
        if (-not $NoSecondRule) {
            $second = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.second
            if (-not $second) { throw "The second alert rule $($ruleName.second) is not deployed. Run Deploy-TicketingWorkload.ps1 (the blind depth adds it), or pass -NoSecondRule: a bank fault that fails no request then raises no alert." }
            if ($second.enabled) { throw "The second alert rule $($ruleName.second) is already on. Run -Action Reset." }
        }
        try { $context = New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $agentGroup -AgentName $agentName }
        catch { throw "The SRE agent is not ready, so a bad release would go unnoticed: $($_.Exception.Message) Wake it with Deploy-SreAgent.ps1 and check Test-SreReadiness.ps1 -DesiredState Active first." }
        $repoBefore = Get-FridayBlindRepoConnection -Context $context -Name $repositoryName
        if (-not $repoBefore) { throw "The agent has no code repository connection named $repositoryName. Run Initialize-SreConfiguration.ps1 -Apply -GitHubSignIn first." }
        $null = Assert-FridayBlindNode
        $previewRoot = Initialize-FridayBlindApp -Config $config -Release $release -Preview
        # A clone that is not on disk yet is cloned after the confirmation, and Publish-FridayBlindBuild checks it again then.
        if ($Difficulty -and (Test-Path -LiteralPath (Join-Path $previewRoot 'app/scripts/bank.mjs') -PathType Leaf)) { Assert-FridayBlindDifficultySupport -AppRoot $previewRoot -Difficulty $Difficulty }
        if (-not $PSCmdlet.ShouldProcess($release.appName, "Publish one sealed bank build$(if ($Difficulty) { " of difficulty $Difficulty" }) to $($release.repository), point the agent's repository at its branch, start traffic, wait $BaselineMinutes min on $($release.goodVersion), then release it (WEBSITE_RUN_FROM_PACKAGE)$(if ($Decoy) { ', with a decoy alert' })")) { return }
        $appRoot = Initialize-FridayBlindApp -Config $config -Release $release
        $build = Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Exclude $Exclude -Seed $Seed -Difficulty $Difficulty
        $run = Initialize-FridayBlindRunRecord -StateDirectory $config.stateDirectory -Release $release -HostName $hostName -Build $build
        $run.repoBefore = @{ branch = $repoBefore.branch; url = $repoBefore.url }
        Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $run
        Write-Line "Run $($run.runId): published $($build.tag) on branch $($build.branch) of $($release.repository). The chosen entry is sealed and is not printed."
        try {
            $null = Switch-FridayBlindRepoBranch -Context $context -Name $repositoryName -Branch $build.branch -ExpectedCommit $build.commit
            Write-Line "The agent's repository connection now reads $($build.branch)."
            if (-not $NoSecondRule) {
                Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.second -Properties @{ enabled = $true }
                $run.secondRule = $true
                Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $run
            }
            $traffic = Start-FridayTraffic -RepoRoot $repoRoot -AppUrl "https://$hostName" -LogPath $run.trafficLog
            $run.trafficPid = $traffic.pid
            $run.trafficStartedUtc = $traffic.startedUtc
            Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $run
            Write-Line "Checkout traffic started against https://$hostName. Baseline: $BaselineMinutes min on $($release.goodVersion), while the release workflow builds the zip."
            $null = Assert-HealthyBaseline -Run $run -WaitForFirstCall
            $baselineEnd = [DateTime]::UtcNow.AddMinutes($BaselineMinutes)
            while ([DateTime]::UtcNow -lt $baselineEnd) {
                Start-Sleep -Seconds ([Math]::Min(30, [Math]::Max(1, [int]($baselineEnd - [DateTime]::UtcNow).TotalSeconds)))
                $seen = Assert-HealthyBaseline -Run $run
                Write-Line ("  baseline: {0} checkouts, all 200" -f $seen.total)
            }
            $seen = Assert-HealthyBaseline -Run $run
            $early = Get-FridayAlertObservation -Alerts (Get-FridayAlerts -SubscriptionId $SubscriptionId -Settings $release) -Since $run.startedUtc -AlertTitle $release.alertTitle
            if ($early.count -gt 0) { throw 'Nothing was released: an alert fired on the last good release during the baseline, so it would not tell the bug from the noise. Run -Action Reset, then raise fridayBlind.slowRequestMs or pass -NoSecondRule.' }
            $null = Wait-FridayBlindPackage -Url $build.zipUrl -TimeoutSeconds ($PackageTimeoutMinutes * 60)
            if ((Get-SreReleasePackageUrl -Settings $release -Version $build.tag) -cne $build.zipUrl) { throw "The published package is not the one this scenario's web app would run for $($build.tag). Nothing was released." }
            Write-Line "Baseline proven: $($seen.total) checkouts, all 200, the last $($seen.lastAgeSeconds) s ago. The package for $($build.tag) answers. Releasing it."
            if ($Decoy) {
                $run.decoy = Enable-FridayBlindDecoy -SubscriptionId $SubscriptionId -Release $release
                Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $run
                Write-Line 'The decoy alert is on.'
            }
        } catch {
            $reason = $_.Exception.Message
            Close-AbortedRun -Run $run
            throw "$reason The run is marked aborted and the traffic stopped; nothing was released. Run -Action Reset."
        }
        Set-FridayPackage -SubscriptionId $SubscriptionId -Settings $release -Version $build.tag
        $null = Set-FridayEvent -Run $run -Name releaseApplied -Utc ([DateTimeOffset]::UtcNow.ToString('o'))
        Save-FridayBlindRun -StateDirectory $config.stateDirectory -Run $run
        Write-Line "Released $($build.tag) at $(([DateTimeOffset]::Parse($run.events.releaseApplied, [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'))Z. Waiting for the app to restart on it..."
        $deadline = [DateTime]::UtcNow.AddMinutes(10)
        while ($true) {
            $sources = Read-Source -Run $run -Context $null
            $null = Sync-BlindRun -Run $run -Sources $sources
            if ($run.events.ContainsKey('badServing') -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 10
        }
        Show-RunStatus -Run $run -Sources $sources
        if (-not $run.events.ContainsKey('badServing')) { Write-Warning "The app has not reported $($build.tag) yet. Check it with -Action Status before you wait for the alert." }
        Write-Line 'Next: Invoke-FridayBlind.ps1 -Action Status -Wait (an alert can take several minutes; the card needs a person to click Approve in the SRE portal). The entry stays sealed until -Action Reveal -ShowAnswer.'
    }
    'Status' {
        $run = Read-RunRecord
        if (-not $run) { throw 'No run is recorded. Start one with -Action Start.' }
        $context = Get-OptionalContext
        $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
        do {
            $sources = Read-Source -Run $run -Context $context
            foreach ($name in (Sync-BlindRun -Run $run -Sources $sources)) {
                Write-Line ("{0}Z  {1}" -f ([DateTimeOffset]::Parse($run.events[$name], [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'), $name)
            }
            $waiting = @($run.cards.Values | Where-Object { $_.pendingUtc -and -not $_.finalStatus }).Count
            if (-not $Wait -or $waiting -gt 0 -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 10
        } while ($true)
        Show-RunStatus -Run $run -Sources $sources
        if ($waiting -gt 0) { Write-Line 'An Approve card is waiting. Open it in the SRE portal and check what it would run, then a person clicks Approve. This script never approves.' }
        elseif ($Wait) { Write-Warning "No Approve card appeared within $TimeoutMinutes min." }
    }
    'Reveal' {
        if (-not $ShowAnswer) { throw 'Reveal prints the sealed answer. Add -ShowAnswer when you mean it.' }
        $run = Read-RunRecord
        if ($BankRun -gt 0 -and (-not $run -or $run.bankRun -ne $BankRun)) {
            $run = $null
            foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $config.stateDirectory 'archive') -Filter '*.json' -ErrorAction SilentlyContinue)) {
                $candidate = Read-FridayBlindRun -StateDirectory (Join-Path $config.stateDirectory 'archive') -FileName $file.Name
                if ($candidate -and $candidate.bankRun -eq $BankRun) { $run = $candidate }
            }
        }
        $number = if ($BankRun -gt 0) { $BankRun } elseif ($run) { [int]$run.bankRun } else { throw 'No run is recorded. Give the bank run number with -BankRun.' }
        $appRoot = Initialize-FridayBlindApp -Config $config -Release $release -Preview
        $reveal = Get-FridayBlindReveal -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -BankRun $number
        $conclusions = @()
        $context = if ($run) { Get-OptionalContext } else { $null }
        if ($run -and $context) {
            $since = if ($run.events.ContainsKey('releaseApplied')) { [string]$run.events.releaseApplied } else { [string]$run.startedUtc }
            $found = Get-FridayThreadObservation -Threads (Get-SreThreads -Context $context -Top 50) -Since $since -AlertTitle $release.alertTitle
            $index = 0
            $conclusions = @($found.all | Sort-Object { [DateTimeOffset]::Parse($_.createdUtc, [Globalization.CultureInfo]::InvariantCulture) } | ForEach-Object {
                $index++
                $text = Get-FridayBlindConclusion -Messages @((Get-SreThreadMessages -Context $context -ThreadId $_.id).Messages)
                $check = Compare-FridayBlindConclusion -Text $text -Culprit $reveal.culprit
                [pscustomobject]@{ index = $index; title = $_.title; text = $text; check = $check; rubric = $(if ($text) { Get-FridayBlindRubric -Text $text -Reveal $reveal -Check $check } else { $null }) }
            })
        }
        Format-FridayBlindReveal -Reveal $reveal -RecordedCommitment $(if ($run) { [string]$run.commitment } else { '' }) -Conclusions $conclusions -CardNote (Get-FridayBlindCardNote -Run $run -Release $release) | ForEach-Object { Write-Line $_ }
    }
    'Reset' {
        $run = Read-RunRecord -MoveAside
        $context = Get-OptionalContext
        $configured = Get-FridayPackageVersion -SubscriptionId $SubscriptionId -Settings $release
        $rules = Get-FridayRuleStates -SubscriptionId $SubscriptionId -Settings $release
        $second = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.second
        $branchBack = if ($run -and $run.repoBefore -and $run.repoBefore.branch) { [string]$run.repoBefore.branch } else { 'main' }
        $runThreads = @()
        if ($run -and $context) {
            $since = if ($run.events.ContainsKey('releaseApplied')) { [string]$run.events.releaseApplied } else { [string]$run.startedUtc }
            $runThreads = @((Get-FridayThreadObservation -Threads (Get-SreThreads -Context $context -Top 50) -Since $since -AlertTitle $release.alertTitle).all)
        }
        $plan = @(
            "traffic: $(if ($run -and $run.trafficPid) { "stop the generator started by run $($run.runId)" } else { 'none recorded' })"
            "app: configured release $(if ($configured) { $configured } else { 'unknown' }) -> $($release.goodVersion)"
            "agent repository: $(if ($context) { "-> branch $branchBack" } else { 'not reachable, left as it is' })"
            "alert rules: primary on, spare off (restored to its own query), second rule $(if ($second) { 'off' } else { 'not deployed' })"
            "threads: $(if ($DeleteThreads) { "delete $($runThreads.Count) from this run" } else { "keep (use -DeleteThreads to remove $($runThreads.Count) and any stale Approve card)" })"
            'the bank branch, tag and release stay in the app repository'
        )
        $plan | ForEach-Object { Write-Line "  $_" }
        if (-not $PSCmdlet.ShouldProcess($release.appName, 'Reset the Friday release blind depth')) { return }
        $problems = [Collections.Generic.List[string]]::new()
        if ($run -and (Stop-FridayTraffic -Run $run)) { Write-Line 'Traffic stopped.' }
        if ($configured -ne $release.goodVersion) {
            Set-FridayPackage -SubscriptionId $SubscriptionId -Settings $release -Version $release.goodVersion
            Write-Line "Set WEBSITE_RUN_FROM_PACKAGE to $($release.goodVersion)."
        } else {
            Write-Line "The app is already configured for $($release.goodVersion) (the approved fix, or an earlier reset)."
        }
        $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
        $null = Wait-SreReleaseHealthy -HostName $hostName -Version $release.goodVersion -TimeoutSeconds 600
        Write-Line "The app serves $($release.goodVersion) again."
        if ($context) {
            try { $null = Switch-FridayBlindRepoBranch -Context $context -Name $repositoryName -Branch $branchBack; Write-Line "The agent's repository connection reads $branchBack again." }
            catch { $problems.Add("The agent's repository connection was not put back to $branchBack ($($_.Exception.Message))") }
        }
        try { if (Disable-FridayBlindDecoy -SubscriptionId $SubscriptionId -Release $release -OriginalDescription $(if ($run -and $run.decoy) { [string]$run.decoy.originalDescription } else { '' })) { Write-Line 'The spare alert rule is back to its own query and off.' } }
        catch { $problems.Add($_.Exception.Message) }
        if ($second -and $second.enabled) {
            try { Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.second -Properties @{ enabled = $false }; Write-Line 'The second alert rule is off.' }
            catch { $problems.Add("The second alert rule was not turned off ($($_.Exception.Message))") }
        }
        if (-not $rules[$ruleName.primary]) {
            try { Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $release -RuleName $ruleName.primary -Properties @{ enabled = $true }; Write-Line "Alert rule $($ruleName.primary) enabled." }
            catch { $problems.Add("The primary alert rule was not turned on ($($_.Exception.Message))") }
        }
        $deleted = 0
        if ($DeleteThreads -and $context) {
            foreach ($thread in $runThreads) {
                if ($PSCmdlet.ShouldProcess($thread.id, 'Delete the investigation thread (a pending Approve card goes with it)')) {
                    $response = Remove-SreThread -Context $context -ThreadId $thread.id -Confirm:$false
                    if ($response.Status -ge 200 -and $response.Status -lt 300) { $deleted++ } else { Write-Warning "Thread $($thread.id) was not deleted (HTTP $($response.Status))." }
                }
            }
        } elseif (-not $DeleteThreads -and $run) {
            $stale = @($run.cards.Values | Where-Object { $_.pendingUtc -and -not $_.finalStatus }).Count
            if ($stale) { Write-Warning 'A run card was still pending when you reset. It is stale: never approve it. Delete its thread with -DeleteThreads.' }
        }
        if ($problems.Count) {
            foreach ($problem in $problems) { Write-Warning $problem }
            throw 'Reset did not finish: the run record was kept so you can run -Action Reset again after you fix the above.'
        }
        if ($run) {
            $run.state = 'reset'
            $run.resetUtc = [DateTimeOffset]::UtcNow.ToString('o')
            $archive = Get-FridayBlindDirectory -StateDirectory (Join-Path $config.stateDirectory 'archive')
            Save-FridayBlindRun -StateDirectory $archive -Run $run -FileName "$($run.runId).json"
            Remove-Item -LiteralPath (Join-Path $config.stateDirectory 'current.json') -Force
        }
        Write-Line "Reset complete: app on $($release.goodVersion), repository on $branchBack, $deleted thread(s) deleted. The next run starts clean."
    }
}
