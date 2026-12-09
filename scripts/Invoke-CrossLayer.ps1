#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the cross-layer scenario (T13): checkout fails while every deployment says Succeeded, and the cause is a missing private DNS link.

.DESCRIPTION
    Prepare  Checks the dependency Deploy-TicketingWorkload.ps1 built (the network, the storage account behind its private endpoint, the zone), puts the DNS
             link back if it is missing, then makes the changes that restart the app without sending a checkout that could fail: it first waits until the order
             identity's storage role has existed for -RoleSettleMinutes, then attaches the identity, sets the order-store settings and points the app at a release
             that has the order store (-AppVersion), waits -PostRestartSettleSeconds, and probes /healthz (which the checkout-failure alert does not count)
             -HealthProbeCount times in a row. Only then does it send checkouts: proof of 5 in a row, then a warm-up of -WarmUpCount consecutive healthy checkouts over
             about -WarmUpSeconds. It ends by reading the checkout-failure alert: if it is Fired it says so, says how long until it resolves and deletes the stale
             thread the alert opened since Prepare began. A second Prepare changes nothing and restarts nothing; if the alert is Fired it sends no checkout at all.
             Nothing is created that the deploy did not already create.
    Start    Checks the app, the link, the agent and that the checkout-failure alert is not still Fired (a Fired alert opens no thread for the real fault, so Start
             refuses, or with -WaitForAlertResolve waits up to 25 min for it to resolve). Then starts background checkout traffic, waits a baseline and deletes the
             link: the one planted fault. Every resource stays Succeeded and checkout starts failing.
    Status   Reads the link, the app, the traffic, the alert and the agent's threads. It reads the live threads first and the run record second, so a pending card
             is always reported. It prints each pending card in full and says whether it is exactly the one allowed action (create the missing link) and nothing
             else. It also says whether the next Start would be clean. It never approves anything: a person clicks Approve in the SRE portal.
    Reset    Stops the traffic and puts the link back (unless the approved card already did). -DeleteThreads removes this run's threads, and any stale card with them.
             -RestoreFridayRelease also removes the order-store settings and puts the app back on the Friday release's last good version. It ends by saying whether
             the next Start would be clean.

    Use -WhatIf on Prepare, Start or Reset to see what would happen without changing anything. A write that times out is read back, never replayed.
    The scenario has run live once; the start-race guards and the Prepare guards (role settle, health probe, alert check) have not. See docs/t13-cross-layer.md for what is and is not proven.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Start', 'Status', 'Reset')]
    [string]$Action,

    [string]$SkinPath = '',

    [ValidatePattern('^v\d+\.\d+\.\d+$')]
    [string]$AppVersion = 'v1.4.0',

    [ValidateRange(0, 30)]
    [int]$BaselineMinutes = 3,

    [switch]$Wait,

    [ValidateRange(1, 120)]
    [int]$TimeoutMinutes = 30,

    [ValidateRange(1, 60)]
    [int]$HealthyTimeoutMinutes = 15,

    [switch]$RestartApp,

    [switch]$WaitForAlertResolve,

    [ValidateRange(1, 50)]
    [int]$WarmUpCount = 10,

    [ValidateRange(0, 600)]
    [int]$WarmUpSeconds = 60,

    [ValidateRange(0, 60)]
    [int]$RoleSettleMinutes = 10,

    [ValidateRange(0, 900)]
    [int]$PostRestartSettleSeconds = 120,

    [ValidateRange(1, 30)]
    [int]$HealthProbeCount = 5,

    [ValidateRange(0, 30)]
    [int]$AlertSettleMinutes = 8,

    [switch]$DeleteThreads,

    [switch]$RestoreFridayRelease
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreDataPlane.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFridayRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreCrossLayer.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreCrossLayerLive.psm1') -Force

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
if (-not (Test-SreReleaseScenario -Skin $skin)) { throw 'This skin does not require T12. See docs/t12-friday-release.md.' }
if ('T13' -notin @(Get-SreSkinSwitchList -Skin $skin)) { throw 'This skin does not require T13. Add T13 to sre.requiredScenarios (docs/t13-cross-layer.md).' }
Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
$release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $SubscriptionId
$names = Get-SreCrossLayerName -Skin $skin -SubscriptionId $SubscriptionId
$agentGroup = "rg-$($skin.azure.namePrefix)-sre"
$agentName = [string]$skin.labels.agentName
$packageUrl = Get-SreReleasePackageUrl -Settings $release -Version $AppVersion
$orderSettingNames = @('ORDER_STORE_ACCOUNT_URL', 'ORDER_STORE_CONTAINER', 'ORDER_STORE_CLIENT_ID')
$alertWaitMinutes = 25
$persistRecord = $true

function Write-Line {
    # Progress text for the person running this, on the information stream so it can be captured and silenced.
    param([string]$Text)
    Write-Information $Text -InformationAction Continue
}

function Get-OptionalContext {
    # The data plane is optional for Status and Reset: without it the app, traffic and link are still reported.
    try { return New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $agentGroup -AgentName $agentName -TimeoutSeconds 30 }
    catch { Write-Warning "The SRE agent's data plane is not reachable ($($_.Exception.Message)); thread and card details are skipped."; return $null }
}

function Read-RunRecord {
    # A record that cannot be read (for example a half-written file) is named as such. Reset moves it aside and carries on.
    param([switch]$MoveAside)
    try { return Read-CrossLayerRun -RepoRoot $repoRoot }
    catch {
        $reason = $_.Exception.Message
        if (-not $MoveAside) { throw "The run record .local\cross-layer\current.json cannot be read ($reason). Run -Action Reset: it moves the record aside and carries on." }
        $directory = Get-CrossLayerDirectory -RepoRoot $repoRoot
        $aside = Join-Path $directory "unreadable-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')).json"
        Move-Item -LiteralPath (Join-Path $directory 'current.json') -Destination $aside -Force
        Write-Warning "The run record could not be read ($reason), so it was moved to $aside and Reset carries on without it. A traffic generator it started stops by itself within 2 hours."
        return $null
    }
}

function Read-Source {
    param([Collections.IDictionary]$Run, $Context)
    $links = Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
    $linkPresent = if ($null -eq $links) { $null } else { [bool](@(Get-CrossLayerLinkToNetwork -Links $links -Names $names).Count) }
    $summary = Get-SreReleaseSummary -HostName $Run.host
    $since = if ($Run.events.ContainsKey('linkRemoved')) { [string]$Run.events.linkRemoved } else { [string]$Run.startedUtc }
    $traffic = Read-FridayTraffic -LogPath $Run.trafficLog -Since $since
    $rawAlerts = Get-FridayAlerts -SubscriptionId $SubscriptionId -Settings $release
    $alerts = Get-FridayAlertObservation -Alerts $rawAlerts -Since $since -AlertTitle $release.alertTitle
    $alertState = ConvertTo-CrossLayerAlertState -Alerts $rawAlerts -AlertTitle $release.alertTitle
    $thread = $null
    $messages = @()
    $liveMessages = $null
    if ($Context) {
        # The threads are read live, whatever the record says. Cards are taken from every matching thread of the last day; the timeline only from this run's.
        $reader = { param($id) @((Get-SreThreadMessages -Context $Context -ThreadId $id).Messages) }.GetNewClosure()
        $live = Get-CrossLayerLiveThread -Threads (Get-SreThreads -Context $Context -Top 30) -Since $since -AlertTitle $release.alertTitle -ReadMessages $reader
        $liveMessages = $live.liveMessages
        if ($Run.events.ContainsKey('linkRemoved')) { $thread = $live.thread; $messages = $live.messages }
    }
    $version = if ($summary.reachable -and $summary.status -eq 200 -and $summary.version) { [string]$summary.version } else { $null }
    [pscustomobject]@{ summary = $summary; version = $version; traffic = $traffic; alerts = $alerts; alertState = $alertState; thread = $thread; messages = $messages; liveMessages = $liveMessages; cardsSince = $since; linkPresent = $linkPresent }
}

function Write-StartReadiness {
    # Whether the next Start would be clean: the checkout-failure alert must not be Fired, or the real fault opens no thread and no card.
    param($AlertState)
    if ($AlertState.fired) { Write-Warning "Next Start: it would be refused until the alert resolves (or use -WaitForAlertResolve). $($AlertState.message)" }
    else { Write-Line 'Next Start: the checkout-failure alert is not Fired, so a start would be clean.' }
}

function Merge-Observation {
    param([Collections.IDictionary]$Run, $Sources)
    $new = Merge-CrossLayerObservation -Run $Run -Names $names -Traffic $Sources.traffic -Alerts $Sources.alerts -Thread $Sources.thread -Messages $Sources.messages -LiveMessages $Sources.liveMessages -CardsSinceUtc $Sources.cardsSince -LinkPresent ([bool]$Sources.linkPresent) -SubscriptionId $SubscriptionId
    if ($persistRecord) { Save-CrossLayerRun -RepoRoot $repoRoot -Run $Run }
    return $new
}

function Assert-HealthyBaseline {
    # The app reports a failed checkout only when it receives one. Delete the link only while this run's generator is alive and its log shows recent
    # checkouts that all returned 200; otherwise stop, so the fault can never go unnoticed because nothing was calling the app.
    param([Collections.IDictionary]$Run, [switch]$WaitForFirstCall)
    $health = if ($WaitForFirstCall) { Wait-FridayTraffic -Run $Run -TimeoutSeconds 45 } else { Get-FridayTrafficHealth -Run $Run }
    $problem = Get-FridayBaselineProblem -Health $health
    if (-not $problem) { return $health }
    Stop-FridayTraffic -Run $Run | Out-Null
    $Run.state = 'aborted'
    Save-CrossLayerRun -RepoRoot $repoRoot -Run $Run
    throw "Nothing was changed: $problem. Run -Action Reset, then start again."
}

function Get-DependencyProblem {
    # Reads only. Why the dependency Deploy-TicketingWorkload.ps1 builds is not in place, or $null.
    $missing = @(foreach ($item in @(@('virtual network', $names.virtualNetworkId), @('storage account', $names.storageAccountId), @('private endpoint', $names.privateEndpointId), @('order identity', $names.orderIdentityId))) {
        $found = $null
        try { $found = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('resource', 'show', '--ids', $item[1], '--query', 'id', '-o', 'tsv') } catch { $found = $null }
        if (-not $found) { $item[0] }
    })
    if ($missing.Count) { return "These are not deployed: $($missing -join ', '). Run Deploy-TicketingWorkload.ps1 with T13 in the skin; it builds the dependency healthy, with the link." }
    return $null
}

switch ($Action) {
    'Prepare' {
        Assert-CrossLayerOwnership -SubscriptionId $SubscriptionId -Names $names
        $problem = Get-DependencyProblem
        if ($problem) { throw $problem }
        $package = Test-SreReleasePackage -Url $packageUrl
        if (-not $package.ok) { throw "The release $AppVersion cannot be downloaded (HTTP $($package.status)): $packageUrl. The app needs a release that has the order store (docs/t13-cross-layer.md): publish it from the app repository first, or pass -AppVersion." }
        $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
        $identity = Get-CrossLayerIdentityState -SubscriptionId $SubscriptionId -Names $names
        $state = Get-CrossLayerAppSettingState -SubscriptionId $SubscriptionId -Names $names -ClientId $identity.clientId -PackageUrl $packageUrl
        $links = Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
        $linkPresent = [bool](@(Get-CrossLayerLinkToNetwork -Links $links -Names $names).Count)
        $role = Get-CrossLayerOrderRole -SubscriptionId $SubscriptionId -Names $names
        # Attaching the identity and setting the app settings each restart the app. With neither to do, Prepare restarts nothing.
        $restartNeeded = (-not $identity.attached) -or $state.differ.Count -gt 0
        if ($state.sasPresent) { Write-Warning 'The app has ORDER_STORE_SAS_TOKEN set. This scenario uses the managed identity: remove the SAS setting, or the app signs in with the token and ignores the identity.' }
        $roleLine = if (-not $role.present) { 'NOT FOUND -> Prepare stops before it changes anything (run Deploy-TicketingWorkload.ps1)' }
        elseif ($null -eq $role.ageMinutes) { 'present (its age is not shown, so no wait)' }
        elseif ($role.ageMinutes -ge $RoleSettleMinutes) { "present for $([int][Math]::Floor($role.ageMinutes)) min, in effect" }
        else { "present for $([int][Math]::Floor($role.ageMinutes)) min -> wait until it has existed for $RoleSettleMinutes min, before the app restarts" }
        @(
            'dependency: network, storage account, private endpoint and order identity are deployed'
            "DNS link: $(if ($linkPresent) { 'present' } else { 'ABSENT -> create it' })"
            "order identity storage role: $roleLine"
            "web app identity: $(if ($identity.attached) { 'order identity attached' } else { 'attach the order identity' })"
            "app settings that differ: $(if ($state.differ.Count) { $state.differ -join ', ' } else { 'none' }) (release $AppVersion)"
            "app restart: $(if ($restartNeeded) { "yes; then wait $PostRestartSettleSeconds s" } else { 'no (the identity and settings are already right, so nothing is changed)' })"
            "health probe: GET /healthz $HealthProbeCount times in a row before any checkout (the alert counts only POST /checkout)"
            "checkout: prove 5 consecutive successes, the first one alone (up to $HealthyTimeoutMinutes min, one try a minute while it fails)"
            "warm-up: prove $WarmUpCount consecutive healthy checkouts over about $WarmUpSeconds s"
            'alert: read at the end; if it is Fired, say how long until it resolves and delete the stale thread it opened'
        ) | ForEach-Object { Write-Line "  $_" }
        if (-not $PSCmdlet.ShouldProcess($names.appName, 'Prepare the cross-layer scenario (link, identity, settings, release) and prove checkout')) { return }
        $prepareStart = [DateTimeOffset]::UtcNow
        $null = Wait-CrossLayerOrderRole -SubscriptionId $SubscriptionId -Names $names -SettleMinutes $RoleSettleMinutes -Log { param($text) Write-Line $text }
        if (-not $linkPresent) { Restore-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names | ForEach-Object { Write-Line "DNS link: $($_.detail)" } }
        if (-not $identity.attached) { $null = Add-CrossLayerIdentity -SubscriptionId $SubscriptionId -Names $names; Write-Line "Attached $($names.orderIdentityName) to the web app." }
        $changed = @(Set-CrossLayerAppSetting -SubscriptionId $SubscriptionId -Names $names -State $state -ClientId $identity.clientId -PackageUrl $packageUrl)
        if ($changed.Count) { Write-Line "Set $($changed -join ', ')." } else { Write-Line 'The app settings are already as wanted.' }
        if ($restartNeeded -and $PostRestartSettleSeconds) {
            Write-Line "The app restarts after that change. Waiting $PostRestartSettleSeconds s before anything is sent to it..."
            Start-Sleep -Seconds $PostRestartSettleSeconds
        }
        $null = Wait-CrossLayerAppHealthy -HostName $hostName -Version $AppVersion -Consecutive $HealthProbeCount -TimeoutSeconds 600 -Log { param($text) Write-Line $text }
        Write-Line "The app serves $AppVersion and answered /healthz $HealthProbeCount times in a row. No checkout has been sent yet."
        $alert = $null
        try { $alert = Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $release }
        catch { Write-Warning "The alert state could not be read ($($_.Exception.Message)); it is read again at the end." }
        $skipCheckouts = (-not $restartNeeded) -and $alert -and $alert.fired
        $tally = @{ failed = 0; lastFailureUtc = $null }
        $noteStatuses = {
            param($statuses)
            $bad = @(@($statuses) | Where-Object { $_ -ne 200 })
            if ($bad.Count) { $tally.failed += $bad.Count; $tally.lastFailureUtc = [DateTimeOffset]::UtcNow }
        }
        $checkoutProblem = $null
        if ($skipCheckouts) {
            Write-Line 'Nothing was changed and the checkout-failure alert is Fired, so no checkout is sent: it could only add to the alert. The warm-up did not run.'
        } else {
            try {
                $deadline = [DateTime]::UtcNow.AddMinutes($HealthyTimeoutMinutes)
                do {
                    # One checkout first: if the role or the identity is not ready it is one failed request, not five.
                    $statuses = @(Invoke-CrossLayerCheckout -HostName $hostName -Count 1)
                    if ($statuses[0] -eq 200) { $statuses += @(Invoke-CrossLayerCheckout -HostName $hostName -Count 4) }
                    & $noteStatuses $statuses
                    $healthy = $statuses.Count -eq 5 -and @($statuses | Where-Object { $_ -ne 200 }).Count -eq 0
                    if ($healthy) { break }
                    Write-Line ("  checkouts returned {0}; waiting 60 s before one more try (a new role can take many minutes to work, and each failed checkout keeps the alert Fired longer)..." -f ($statuses -join ','))
                    Start-Sleep -Seconds 60
                } while ([DateTime]::UtcNow -lt $deadline)
                if (-not $healthy) {
                    throw "Checkout is not healthy after $HealthyTimeoutMinutes min (last statuses: $($statuses -join ',')). Look at the exceptions' dependency, failureKind, target and errorCode in Application Insights. A 403 or 500 right after Prepare is usually the web app's storage role not working yet; do not Start until it passes."
                }
                Write-Line 'Checkout is healthy: 5 of 5 returned 200.'
                Write-Line "Warm-up: $WarmUpCount consecutive healthy checkouts over about $WarmUpSeconds s (the app is not restarted again after this)..."
                $warm = Invoke-CrossLayerWarmUp -HostName $hostName -Count $WarmUpCount -Seconds $WarmUpSeconds
                & $noteStatuses $warm.statuses
                if (-not $warm.ok) {
                    throw "Warm-up failed: checkout $($warm.statuses.Count) of $WarmUpCount returned $($warm.statuses[-1]) after $($warm.healthy) healthy (statuses: $($warm.statuses -join ',')). The app is not ready, and a failure now can fire the checkout-failure alert before the real fault does. Do not Start: run -Action Prepare again, and read the alert with -Action Status."
                }
                Write-Line "Warm-up passed: $($warm.healthy) of $($warm.requested) returned 200."
            } catch { $checkoutProblem = $_.Exception.Message }
        }
        # Whatever happened above, say what the checkout-failure alert looks like now. A failed checkout shows in the telemetry a few minutes later.
        try {
            $alert = Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $release
            if (-not $alert.fired -and $tally.failed -gt 0 -and $AlertSettleMinutes -gt 0) {
                Write-Line "$($tally.failed) checkout(s) failed during Prepare. The telemetry lags a few minutes, so the alert is watched for up to $AlertSettleMinutes min..."
                $alert = Wait-CrossLayerAlertFired -SubscriptionId $SubscriptionId -Settings $release -TimeoutMinutes $AlertSettleMinutes -Log { param($text) Write-Line $text }
            }
        } catch { Write-Warning "The alert state could not be read ($($_.Exception.Message)); run -Action Status before you Start."; $alert = $null }
        if ($alert -and $alert.fired) {
            $whenResolved = if ($tally.lastFailureUtc) {
                $resolveAt = $tally.lastFailureUtc.AddMinutes($alert.estimateMinutes)
                "It should resolve at about $($resolveAt.ToString('HH:mm'))Z, $([int][Math]::Max(0, [Math]::Ceiling(($resolveAt - [DateTimeOffset]::UtcNow).TotalMinutes))) min from now ($($alert.estimateMinutes) min after the last failed checkout Prepare sent)."
            } else { "Expect up to about $($alert.estimateMinutes) min from now if checkouts are healthy." }
            Write-Warning "The checkout-failure alert is FIRED after Prepare$(if ($tally.failed) { ", because $($tally.failed) checkout(s) failed during it" }). $($alert.message) $whenResolved Do not Start yet: wait, then run -Action Status until it says the alert is not Fired."
            $context = Get-OptionalContext
            if ($context) {
                try {
                    $cleanup = Remove-CrossLayerStaleThread -Context $context -Since $prepareStart.AddMinutes(-1).ToString('o') -AlertTitle $release.alertTitle -WaitSeconds $(if ($tally.failed) { 180 } else { 0 }) -Log { param($text) Write-Line $text }
                    if ($cleanup.deleted.Count) { Write-Line "Deleted $($cleanup.deleted.Count) stale thread(s) the alert opened since Prepare began (they hold no Approve card for the real fault). The welcome thread and every other thread were left alone." }
                    elseif (-not $cleanup.found) { Write-Line 'The alert has opened no thread since Prepare began, so there is nothing to delete.' }
                    if ($cleanup.failed.Count) { Write-Warning "Not deleted: $($cleanup.failed -join ', '). Delete the thread in the SRE portal; never approve a card in it." }
                } catch { Write-Warning "The stale thread could not be checked or deleted ($($_.Exception.Message)). Delete it in the SRE portal if the alert opened one; never approve a card in it." }
            } else { Write-Warning 'The stale thread, if the alert opened one, was not deleted because the agent''s data plane is not reachable. Delete it in the SRE portal; never approve a card in it.' }
        }
        if ($checkoutProblem) { throw $checkoutProblem }
        if ($skipCheckouts) { Write-Line 'Next: wait until -Action Status says the alert is not Fired, run Prepare again (it restarts nothing) so the warm-up runs, then Start.'; return }
        $telemetry = Get-CrossLayerTelemetry -SubscriptionId $SubscriptionId -Names $names -Minutes 15
        if ($telemetry.available -and $telemetry.dependency) { Write-Line "Telemetry (lags a few minutes): order-store calls $($telemetry.dependency.total), failed $($telemetry.dependency.failed)." }
        else { Write-Line "Telemetry for the order store is not visible yet$(if ($telemetry.detail) { " ($($telemetry.detail))" }). It lags a few minutes: check again with -Action Status before you Start." }
        if ($alert -and $alert.fired) { Write-Line 'Next: wait until -Action Status says the alert is not Fired, then Invoke-CrossLayer.ps1 -Action Start.' }
        else {
            if ($alert) { Write-StartReadiness -AlertState $alert }
            Write-Line 'Run Prepare at least 20 min before you present. Next: Invoke-CrossLayer.ps1 -Action Status (it must say the alert is not Fired), then -Action Start (the agent must be Active and the Friday alert rule enabled).'
        }
    }
    'Start' {
        $existing = Read-RunRecord
        if ($existing -and $existing.state -eq 'running') { throw "A run is already in progress ($($existing.runId)). Run -Action Status, then -Action Reset." }
        Assert-CrossLayerOwnership -SubscriptionId $SubscriptionId -Names $names
        $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
        $summary = Get-SreReleaseSummary -HostName $hostName
        if (-not ($summary.reachable -and $summary.status -eq 200 -and $summary.version -and "v$($summary.version)" -eq $AppVersion)) {
            throw "The app is not serving $AppVersion (it reports '$($summary.version)', HTTP $($summary.status)). Run -Action Prepare first."
        }
        $identity = Get-CrossLayerIdentityState -SubscriptionId $SubscriptionId -Names $names
        if (-not $identity.attached) { throw 'The order identity is not attached to the web app. Run -Action Prepare first.' }
        $state = Get-CrossLayerAppSettingState -SubscriptionId $SubscriptionId -Names $names -ClientId $identity.clientId -PackageUrl $packageUrl
        $links = Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
        if (-not @(Get-CrossLayerLinkToNetwork -Links $links -Names $names).Count) { throw 'The DNS link is already absent, so the baseline would not be healthy. Run -Action Reset (or Prepare) first.' }
        $states = Get-FridayRuleStates -SubscriptionId $SubscriptionId -Settings $release
        if (@($states.Values | Where-Object { $_ }).Count -ne 1) { throw "Exactly one alert rule must be enabled, or one failure opens two threads. States: $(($states.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ')." }
        try { $null = New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $agentGroup -AgentName $agentName }
        catch { throw "The SRE agent is not ready, so the fault would go unnoticed: $($_.Exception.Message) Wake it with Deploy-SreAgent.ps1 and check Test-SreReadiness.ps1 -DesiredState Active first." }
        if ($state.differ.Count) { throw "These app settings differ from what Prepare sets: $($state.differ -join ', '). Setting them restarts the app, and a cold start can fail a checkout and fire the alert before the real fault. Run -Action Prepare first; it ends with a warm-up." }
        $alertState = $null
        try { $alertState = Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $release }
        catch { throw "The checkout-failure alert's state could not be read ($($_.Exception.Message)), so a clean start cannot be shown. Nothing was changed." }
        if ($alertState.fired -and -not $WaitForAlertResolve) {
            throw "Nothing was changed: $($alertState.message) Wait for it to resolve and run Start again, or run Start with -WaitForAlertResolve to wait up to $alertWaitMinutes min for it."
        }
        if ($alertState.fired) { Write-Line "The checkout-failure alert is Fired (since $(([DateTimeOffset]::Parse($alertState.firedUtc, [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'))Z). Start will wait up to $alertWaitMinutes min for it to resolve before it does anything." }
        if (-not $PSCmdlet.ShouldProcess($names.appName, "$(if ($alertState.fired) { "Wait up to $alertWaitMinutes min for the alert to resolve, then start" } else { 'Start' }) traffic, wait $BaselineMinutes min, then delete the DNS link $($names.linkName) from $($names.privateDnsZoneName)")) { return }
        if ($alertState.fired) {
            $null = Wait-CrossLayerAlertResolve -SubscriptionId $SubscriptionId -Settings $release -TimeoutMinutes $alertWaitMinutes -Log { param($text) Write-Line $text }
            Write-Line 'The alert has resolved: Start goes on.'
        }
        $run = New-CrossLayerRun -RepoRoot $repoRoot -Names $names -HostName $hostName -AppVersion $AppVersion
        $traffic = Start-FridayTraffic -RepoRoot $repoRoot -AppUrl "https://$hostName" -LogPath $run.trafficLog
        $run.trafficPid = $traffic.pid
        $run.trafficStartedUtc = $traffic.startedUtc
        Save-CrossLayerRun -RepoRoot $repoRoot -Run $run
        Write-Line "Run $($run.runId): checkout traffic started against https://$hostName. Baseline: $BaselineMinutes min with the link in place."
        $null = Assert-HealthyBaseline -Run $run -WaitForFirstCall
        $baselineEnd = [DateTime]::UtcNow.AddMinutes($BaselineMinutes)
        while ([DateTime]::UtcNow -lt $baselineEnd) {
            Start-Sleep -Seconds ([Math]::Min(30, [Math]::Max(1, [int]($baselineEnd - [DateTime]::UtcNow).TotalSeconds)))
            $seen = Assert-HealthyBaseline -Run $run
            Write-Line ("  baseline: {0} checkouts, {1} not 200" -f $seen.total, $seen.failed)
        }
        $seen = Assert-HealthyBaseline -Run $run
        Write-Line ("Baseline proven: {0} checkouts, all 200, the last {1} s ago. Deleting the link." -f $seen.total, $seen.lastAgeSeconds)
        $removal = Remove-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
        if (-not $removal.changed) {
            Stop-FridayTraffic -Run $run | Out-Null
            $run.state = 'aborted'
            Save-CrossLayerRun -RepoRoot $repoRoot -Run $run
            throw "The link was not deleted ($($removal.detail)), so no fault was started and nothing is recorded as one. Run -Action Reset, then start again."
        }
        $null = Set-CrossLayerEvent -Run $run -Name linkRemoved -Utc ([DateTimeOffset]::UtcNow.ToString('o'))
        Save-CrossLayerRun -RepoRoot $repoRoot -Run $run
        Write-Line "$($removal.detail) At $(([DateTimeOffset]::Parse($run.events.linkRemoved, [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'))Z every resource still reports Succeeded. Waiting for the first failed checkout..."
        if ($RestartApp) {
            Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('webapp', 'restart', '--resource-group', $names.resourceGroup, '--name', $names.appName, '-o', 'none') | Out-Null
            Write-Line 'Restarted the web app so it does not keep a cached answer for the storage name. The restart logs a ReleaseStarted event for the same release; the skill tells the agent that is not a new release.'
        }
        $deadline = [DateTime]::UtcNow.AddMinutes(10)
        while ($true) {
            $sources = Read-Source -Run $run -Context $null
            $null = Merge-Observation -Run $run -Sources $sources
            if ($run.events.ContainsKey('firstFailure') -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 10
        }
        Format-CrossLayerRun -Run $run -Traffic $sources.traffic -ServingVersion $sources.version -LinkPresent $sources.linkPresent | ForEach-Object { Write-Line $_ }
        if (-not $run.events.ContainsKey('firstFailure')) { Write-Warning 'No failed checkout yet. The web app may be answering from a cached name: wait, or Reset and Start again with -RestartApp. This delay has not been measured.' }
        Write-Line 'Next: Invoke-CrossLayer.ps1 -Action Status -Wait (the alert takes a few minutes; the card needs a person to click Approve in the SRE portal).'
    }
    'Status' {
        $run = Read-RunRecord
        if (-not $run) {
            # No record is no reason to hide what is live: read the link, the alert and the threads, and report any card that waits.
            Write-Line 'No run is recorded; this is what is live now. Start one with -Action Start.'
            $run = New-CrossLayerRun -RepoRoot $repoRoot -Names $names -HostName (Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release) -AppVersion $AppVersion
            $run.state = 'none'
            $run.startedUtc = [DateTimeOffset]::UtcNow.AddHours(-24).ToString('o')
            $persistRecord = $false
        }
        $context = Get-OptionalContext
        $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
        do {
            $sources = Read-Source -Run $run -Context $context
            foreach ($name in (Merge-Observation -Run $run -Sources $sources)) {
                Write-Line ("{0}Z  {1}" -f ([DateTimeOffset]::Parse($run.events[$name], [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'), $name)
            }
            $waiting = @(Get-CrossLayerPendingCard -Run $run).Count
            if (-not $Wait -or $waiting -gt 0 -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 10
        } while ($true)
        Format-CrossLayerRun -Run $run -Traffic $sources.traffic -ServingVersion $sources.version -LinkPresent $sources.linkPresent | ForEach-Object { Write-Line $_ }
        Write-Line "Alert: $($sources.alertState.message)"
        if ($run.state -ne 'running') { Write-StartReadiness -AlertState $sources.alertState }
        $telemetry = Get-CrossLayerTelemetry -SubscriptionId $SubscriptionId -Names $names -Minutes 30
        if ($telemetry.available) {
            Write-Line "Telemetry, last 30 min (lags a few minutes): order-store calls $(if ($telemetry.dependency) { "$($telemetry.dependency.total), failed $($telemetry.dependency.failed)" } else { 'none seen' })."
            foreach ($failure in $telemetry.failures) { Write-Line "  failure kind=$($failure.failureKind) target=$($failure.target) code=$($failure.code) x$($failure.n)" }
        } else { Write-Line "Telemetry is not available from here ($($telemetry.detail))." }
        if ($waiting -gt 0) {
            $pending = @(Get-CrossLayerPendingCard -Run $run)
            if (@($pending | Where-Object { -not $_.exact }).Count) { Write-Warning 'A pending card is NOT exactly the one allowed action. Read its text above. Do not approve it; Deny it.' }
            else { Write-Line 'An Approve card is waiting and it is exactly the one allowed action. A person reads it, then clicks Approve in the SRE portal. This script never approves.' }
        } elseif ($Wait) { Write-Warning "No Approve card appeared within $TimeoutMinutes min." }
    }
    'Reset' {
        $run = Read-RunRecord -MoveAside
        $context = Get-OptionalContext
        Assert-CrossLayerOwnership -SubscriptionId $SubscriptionId -Names $names
        $links = Get-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names
        $linkPresent = [bool](@(Get-CrossLayerLinkToNetwork -Links $links -Names $names).Count)
        $runThreads = @()
        if ($run -and $context) {
            $since = if ($run.events.ContainsKey('linkRemoved')) { [string]$run.events.linkRemoved } else { [string]$run.startedUtc }
            $runThreads = @((Get-FridayThreadObservation -Threads (Get-SreThreads -Context $context -Top 50) -Since $since -AlertTitle $release.alertTitle).all)
        }
        $configured = $null
        if ($RestoreFridayRelease) { $configured = Get-FridayPackageVersion -SubscriptionId $SubscriptionId -Settings $release }
        @(
            "traffic: $(if ($run -and $run.trafficPid) { "stop the generator started by run $($run.runId)" } else { 'none recorded' })"
            "DNS link: $(if ($linkPresent) { 'already present (the approved card, or an earlier reset)' } else { "create $($names.linkName)" })"
            "app: $(if ($RestoreFridayRelease) { "release $(if ($configured) { $configured } else { 'unknown' }) -> $($release.goodVersion), order-store settings removed" } else { 'left as it is (use -RestoreFridayRelease to hand it back to the Friday release)' })"
            "threads: $(if ($DeleteThreads) { "delete $($runThreads.Count) from this run" } else { "keep (use -DeleteThreads to remove $($runThreads.Count) and any stale Approve card)" })"
        ) | ForEach-Object { Write-Line "  $_" }
        if (-not $PSCmdlet.ShouldProcess($names.appName, 'Reset the cross-layer scenario')) { return }
        if ($run -and (Stop-FridayTraffic -Run $run)) { Write-Line 'Traffic stopped.' }
        Restore-CrossLayerLink -SubscriptionId $SubscriptionId -Names $names | ForEach-Object { Write-Line "DNS link: $($_.detail)" }
        if ($RestoreFridayRelease) {
            $present = @(Get-CrossLayerJson -SubscriptionId $SubscriptionId -Arguments @('webapp', 'config', 'appsettings', 'list', '--resource-group', $names.resourceGroup, '--name', $names.appName) | Where-Object { $_ -and $_.name -in $orderSettingNames } | ForEach-Object { [string]$_.name })
            if ($present.Count) {
                Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments (@('webapp', 'config', 'appsettings', 'delete', '--resource-group', $names.resourceGroup, '--name', $names.appName, '--setting-names') + $present + @('-o', 'none')) | Out-Null
                Write-Line "Removed the settings $($present -join ', ')."
            }
            if ($configured -ne $release.goodVersion) {
                Set-FridayPackage -SubscriptionId $SubscriptionId -Settings $release -Version $release.goodVersion
                Write-Line "Set WEBSITE_RUN_FROM_PACKAGE to $($release.goodVersion)."
            }
            $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
            $null = Wait-SreReleaseHealthy -HostName $hostName -Version $release.goodVersion -TimeoutSeconds 600
            Write-Line "The app serves $($release.goodVersion) again."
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
        if ($run) {
            $run.state = 'reset'
            $run.resetUtc = [DateTimeOffset]::UtcNow.ToString('o')
            Save-CrossLayerRun -RepoRoot $repoRoot -Run $run
            $directory = Get-CrossLayerDirectory -RepoRoot $repoRoot
            Move-Item -LiteralPath (Join-Path $directory 'current.json') -Destination (Join-Path $directory "run-$($run.runId).json") -Force
        }
        Write-Line "Reset complete: DNS link restored, $deleted thread(s) deleted."
        if ($context) {
            try {
                $reader = { param($id) @((Get-SreThreadMessages -Context $context -ThreadId $id).Messages) }.GetNewClosure()
                $left = @(Get-FridayCards -Messages (Get-CrossLayerLiveThread -Threads (Get-SreThreads -Context $context -Top 50) -Since ([DateTimeOffset]::UtcNow.AddHours(-24).ToString('o')) -AlertTitle $release.alertTitle -ReadMessages $reader).liveMessages | Where-Object { $_.status -eq 'Pending' })
                if ($left.Count) { Write-Warning "$($left.Count) Approve card(s) still wait in the agent's threads from the last day. They are stale: Deny them in the portal, never approve them. -DeleteThreads removes this run's threads and their cards." }
            } catch { Write-Warning "The agent's threads could not be checked for waiting cards ($($_.Exception.Message))." }
        }
        try { Write-StartReadiness -AlertState (Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $release) }
        catch { Write-Warning "The alert state could not be read ($($_.Exception.Message)); run -Action Status to see whether the next Start would be clean." }
    }
}
