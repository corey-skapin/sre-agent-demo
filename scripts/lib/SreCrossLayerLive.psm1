Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreCrossLayer.psm1')

# What is live right now for the cross-layer scenario (T13), for scripts/Invoke-CrossLayer.ps1: whether the checkout-failure alert is still Fired, the
# warm-up that ends Prepare, the guards that keep Prepare itself from firing the alert (the order identity's role has settled, the app answers /healthz
# several times in a row before any checkout, a stale thread the alert opened is removed) and the agent's threads and cards read without trusting the run
# record. Reads only, except the checkout calls in the warm-up (the same POST /checkout Prepare already sends) and the delete of a stale thread.
# Nothing here has run against a live subscription.

# A stateful alert that is Fired opens no new thread for a new failure. In the first live run it resolved about 16 minutes after the last failed request.
$script:AlertResolveMinutes = 16

# Storage Blob Data Contributor, the built-in role the Bicep gives the order identity (infra/ticketing/modules/cross-layer.bicep).
$script:StorageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

function ConvertTo-CrossLayerAlertState {
    <#
    .SYNOPSIS
    From the Azure Monitor alerts, whether the checkout-failure alert is still Fired (its monitor condition is not Resolved), whatever its alert state.
    A person closing the alert in the portal does not resolve the condition, so a Fired condition still blocks a new thread.
    #>
    param([AllowNull()][object[]]$Alerts, [Parameter(Mandatory)][string]$AlertTitle, [string]$NowUtc = ([DateTimeOffset]::UtcNow.ToString('o')))
    $now = [DateTimeOffset]::Parse($NowUtc, [Globalization.CultureInfo]::InvariantCulture)
    $firing = @(foreach ($alert in @($Alerts)) {
        $essentials = Get-SreProperty (Get-SreProperty $alert 'properties') 'essentials'
        if (-not $essentials) { continue }
        $rule = [string](Get-SreProperty $essentials 'alertRule')
        $started = ConvertTo-FridayUtc (Get-SreProperty $essentials 'startDateTime')
        if ($rule -notlike "*$AlertTitle*" -or -not $started -or [string](Get-SreProperty $essentials 'monitorCondition') -ine 'Fired') { continue }
        [pscustomobject]@{ rule = ($rule -split '/')[-1]; startedUtc = $started; state = [string](Get-SreProperty $essentials 'alertState') }
    })
    if (-not $firing.Count) {
        return [pscustomobject]@{ fired = $false; count = 0; rules = @(); firedUtc = $null; ageMinutes = 0; estimateMinutes = 0; message = 'The checkout-failure alert is not Fired, so a new failure will open a new thread.' }
    }
    $first = $firing | Sort-Object { [DateTimeOffset]::Parse($_.startedUtc, [Globalization.CultureInfo]::InvariantCulture) } | Select-Object -First 1
    $started = [DateTimeOffset]::Parse($first.startedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $age = [int][Math]::Max(0, [Math]::Floor(($now - $started).TotalMinutes))
    [pscustomobject]@{
        fired = $true; count = $firing.Count; rules = @($firing | ForEach-Object { $_.rule } | Select-Object -Unique); firedUtc = $first.startedUtc; ageMinutes = $age; estimateMinutes = $script:AlertResolveMinutes
        message = "The checkout-failure alert is still Fired (rule $($first.rule), since $($started.ToString('HH:mm:ss'))Z, $age min ago). While it is Fired, a new failure opens no new thread and no card. It resolves about $script:AlertResolveMinutes min after the last failed checkout, so expect up to about $script:AlertResolveMinutes min from now if checkouts are healthy, longer if any are still failing."
    }
}

function Get-CrossLayerAlertState {
    # Reads the ticketing group's alerts from the last day and reports whether the checkout-failure alert is still Fired.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Settings)
    ConvertTo-CrossLayerAlertState -Alerts (Get-FridayAlerts -SubscriptionId $SubscriptionId -Settings $Settings) -AlertTitle $Settings.alertTitle
}

function Wait-CrossLayerAlertResolve {
    <#
    .SYNOPSIS
    Polls until the checkout-failure alert is no longer Fired, then returns its state. Bounded: after -TimeoutMinutes of polling it throws. Reads only.
    #>
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Settings,
        [ValidateRange(1, 120)][int]$TimeoutMinutes = 25, [ValidateRange(1, 600)][int]$PollSeconds = 60, [scriptblock]$Log = { param($text) $null = $text }
    )
    $polls = [int][Math]::Ceiling($TimeoutMinutes * 60 / $PollSeconds)
    for ($i = 0; $i -le $polls; $i++) {
        $state = Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $Settings
        if (-not $state.fired) { return $state }
        if ($i -eq $polls) { break }
        & $Log ("  alert still Fired (since {0}Z); waited {1} of up to {2} min..." -f ([DateTimeOffset]::Parse($state.firedUtc, [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'), [int][Math]::Floor($i * $PollSeconds / 60), $TimeoutMinutes)
        Start-Sleep -Seconds $PollSeconds
    }
    throw "The checkout-failure alert is still Fired after $TimeoutMinutes min. Check that checkouts are healthy (-Action Status), then try again; Start will not run while it is Fired, because the real fault would open no thread."
}

function Invoke-CrossLayerWarmUp {
    <#
    .SYNOPSIS
    Proves the app is past its cold start: -Count consecutive checkouts that all return 200, spread over about -Seconds. It stops at the first one that does
    not, because a failure here can fire the alert before the real fault does.
    #>
    param([Parameter(Mandatory)][string]$HostName, [ValidateRange(1, 50)][int]$Count = 10, [ValidateRange(0, 600)][int]$Seconds = 60)
    $pause = if ($Count -gt 1) { [int][Math]::Floor($Seconds * 1000 / ($Count - 1)) } else { 0 }
    $statuses = [Collections.Generic.List[int]]::new()
    for ($i = 1; $i -le $Count; $i++) {
        $status = @(Invoke-CrossLayerCheckout -HostName $HostName -Count 1 -PauseMilliseconds 0)[0]
        $statuses.Add([int]$status)
        if ($status -ne 200) { break }
        if ($i -lt $Count -and $pause) { Start-Sleep -Milliseconds $pause }
    }
    $healthy = @($statuses | Where-Object { $_ -eq 200 }).Count
    [pscustomobject]@{ ok = ($healthy -eq $Count); requested = $Count; healthy = $healthy; statuses = @($statuses.ToArray()) }
}

function Get-CrossLayerOrderRole {
    <#
    .SYNOPSIS
    Reads back the order identity's Storage Blob Data Contributor assignment on the orders container (or a scope above it): is it there, and since when?
    Reads only. The age is what Learn's "up to 10 minutes to take effect" is measured from; the app offers no read-only call that proves the identity can
    get a storage token, so the assignment's age is the evidence.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names, [string]$NowUtc = ([DateTimeOffset]::UtcNow.ToString('o')))
    $principalId = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('identity', 'show', '--ids', $Names.orderIdentityId, '--query', 'principalId', '-o', 'tsv')
    if ($principalId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { throw "The order identity returned an unexpected principal ID '$principalId'." }
    $scope = "$($Names.storageAccountId)/blobServices/default/containers/$($Names.containerName)"
    $url = "https://management.azure.com$scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" + '&$filter=' + [Uri]::EscapeDataString("principalId eq '$principalId'")
    $page = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('rest', '--method', 'get', '--url', $url, '-o', 'json') | ConvertFrom-Json -Depth 50
    $now = [DateTimeOffset]::Parse($NowUtc, [Globalization.CultureInfo]::InvariantCulture)
    $mine = @(foreach ($assignment in @(Get-SreProperty $page 'value')) {
        $properties = Get-SreProperty $assignment 'properties'
        $assignedScope = [string](Get-SreProperty $properties 'scope')
        $roleId = ([string](Get-SreProperty $properties 'roleDefinitionId') -split '/')[-1]
        if ($roleId -ine $script:StorageBlobDataContributorRoleId) { continue }
        if (-not ($scope -ieq $assignedScope -or $scope.StartsWith("$assignedScope/", [StringComparison]::OrdinalIgnoreCase))) { continue }
        [pscustomobject]@{ scope = $assignedScope; createdUtc = (ConvertTo-FridayUtc (Get-SreProperty $properties 'createdOn')) }
    })
    if (-not $mine.Count) { return [pscustomobject]@{ present = $false; createdUtc = $null; ageMinutes = $null; scope = $scope; principalId = $principalId } }
    $oldest = @($mine | Where-Object { $_.createdUtc } | Sort-Object { [DateTimeOffset]::Parse($_.createdUtc, [Globalization.CultureInfo]::InvariantCulture) } | Select-Object -First 1)
    $age = $null
    if ($oldest.Count) { $age = [Math]::Max(0.0, ($now - [DateTimeOffset]::Parse($oldest[0].createdUtc, [Globalization.CultureInfo]::InvariantCulture)).TotalMinutes) }
    [pscustomobject]@{ present = $true; createdUtc = $(if ($oldest.Count) { $oldest[0].createdUtc } else { $null }); ageMinutes = $age; scope = $scope; principalId = $principalId }
}

function Wait-CrossLayerOrderRole {
    <#
    .SYNOPSIS
    Waits until the order identity's storage role has existed for -SettleMinutes, so the app's first checkout after a restart is not the first use of a role
    that may not work yet. Bounded: a role that is not there after -PresenceTimeoutMinutes, or one that has not settled within the polls that cover the settle
    time, ends in an error. Reads only. -SettleMinutes 0 only checks that the role is there.
    #>
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Names,
        [ValidateRange(0, 60)][int]$SettleMinutes = 10, [ValidateRange(1, 30)][int]$PresenceTimeoutMinutes = 3, [ValidateRange(1, 300)][int]$PollSeconds = 30,
        [scriptblock]$Log = { param($text) $null = $text }
    )
    $maxPolls = [int][Math]::Ceiling(($SettleMinutes + $PresenceTimeoutMinutes) * 60 / $PollSeconds) + 2
    $presenceDeadline = [DateTime]::UtcNow.AddMinutes($PresenceTimeoutMinutes)
    for ($poll = 0; $poll -le $maxPolls; $poll++) {
        $role = Get-CrossLayerOrderRole -SubscriptionId $SubscriptionId -Names $Names
        if (-not $role.present) {
            if ($poll -eq $maxPolls -or [DateTime]::UtcNow -ge $presenceDeadline) {
                throw "The order identity ($($Names.orderIdentityName)) has no Storage Blob Data Contributor assignment on the orders container, so every checkout would fail. Run Deploy-TicketingWorkload.ps1 with T13 in the skin; it creates the assignment. Nothing was changed."
            }
            & $Log '  the order identity''s storage role is not listed yet; reading again...'
            Start-Sleep -Seconds $PollSeconds
            continue
        }
        if ($SettleMinutes -eq 0 -or $null -eq $role.ageMinutes -or $role.ageMinutes -ge $SettleMinutes) { return $role }
        if ($poll -eq $maxPolls) { break }
        $left = [Math]::Max(1, [int][Math]::Ceiling($SettleMinutes - $role.ageMinutes))
        & $Log ("  the order identity's storage role was assigned {0:N0} min ago; waiting about {1} more min so it is in effect before the app restarts and takes a checkout (Learn: up to 10 min)..." -f $role.ageMinutes, $left)
        Start-Sleep -Seconds ([Math]::Min($PollSeconds, [Math]::Max(1, [int]($left * 60))))
    }
    throw "The order identity's storage role has not been in place for $SettleMinutes min after the wait. Run Prepare again later; nothing was changed."
}

function Wait-CrossLayerAppHealthy {
    <#
    .SYNOPSIS
    Waits until GET /healthz answers 200 with the expected release -Consecutive times in a row. /healthz is not a checkout, so the checkout-failure alert never
    counts it (its query reads only "POST /checkout" requests), and it does not touch the order store: it shows the app is up, not that the identity works.
    A failed probe starts the count again. Bounded: after -TimeoutSeconds it throws with the last observation.
    #>
    param(
        [Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][string]$Version, [ValidateRange(1, 30)][int]$Consecutive = 5,
        [ValidateRange(0, 60)][int]$PauseSeconds = 3, [ValidateRange(10, 3600)][int]$TimeoutSeconds = 600, [scriptblock]$Log = { param($text) $null = $text }
    )
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $streak = 0
    $last = $null
    while ($true) {
        $last = Get-SreReleaseSummary -HostName $HostName
        if ($last.reachable -and $last.status -eq 200 -and $last.version -and "v$($last.version)" -eq $Version) {
            $streak++
            if ($streak -ge $Consecutive) { return $last }
        } else {
            if ($streak -gt 0) { & $Log "  /healthz stopped answering ($(if ($last.reachable) { "HTTP $($last.status), version '$($last.version)'" } else { 'unreachable' })); counting again from zero." }
            $streak = 0
        }
        if ([DateTime]::UtcNow -ge $deadline) { break }
        if ($PauseSeconds) { Start-Sleep -Seconds $PauseSeconds }
    }
    $seen = if ($last.reachable) { "HTTP $($last.status), version '$($last.version)'" } else { "unreachable ($($last.detail))" }
    throw "The web app did not answer /healthz $Consecutive times in a row with $Version within $TimeoutSeconds s; last observation: $seen. No checkout was sent."
}

function Wait-CrossLayerAlertFired {
    <#
    .SYNOPSIS
    After checkouts failed, polls until the checkout-failure alert shows as Fired or -TimeoutMinutes pass (the request telemetry lags a few minutes, and the
    rule evaluates every minute). Returns the last state; it never throws on a timeout. Reads only.
    #>
    param(
        [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][Collections.IDictionary]$Settings,
        [ValidateRange(0, 30)][int]$TimeoutMinutes = 8, [ValidateRange(1, 300)][int]$PollSeconds = 30, [scriptblock]$Log = { param($text) $null = $text }
    )
    $polls = [int][Math]::Ceiling($TimeoutMinutes * 60 / $PollSeconds)
    for ($i = 0; $i -le $polls; $i++) {
        $state = Get-CrossLayerAlertState -SubscriptionId $SubscriptionId -Settings $Settings
        if ($state.fired -or $i -eq $polls) { return $state }
        & $Log ("  alert not Fired yet; watched {0} of up to {1} min..." -f [int][Math]::Floor($i * $PollSeconds / 60), $TimeoutMinutes)
        Start-Sleep -Seconds $PollSeconds
    }
}

function Remove-CrossLayerStaleThread {
    <#
    .SYNOPSIS
    Deletes the agent's threads for this scenario's checkout-failure alert that were created since -Since (when Prepare began). The alert title is the filter, so
    the welcome thread and any other thread are never touched, and so is any thread from before -Since. With -WaitSeconds it waits, bounded, for a thread the
    alert is about to open. Returns what it found and what it deleted.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][string]$Since, [Parameter(Mandatory)][string]$AlertTitle,
        [ValidateRange(0, 900)][int]$WaitSeconds = 0, [ValidateRange(1, 120)][int]$PollSeconds = 30, [scriptblock]$Log = { param($text) $null = $text }
    )
    $polls = [int][Math]::Ceiling($WaitSeconds / $PollSeconds)
    $found = @()
    for ($i = 0; $i -le $polls; $i++) {
        $found = @((Get-FridayThreadObservation -Threads (Get-SreThreads -Context $Context -Top 30) -Since $Since -AlertTitle $AlertTitle).all)
        if ($found.Count -or $i -eq $polls) { break }
        & $Log '  no thread from the alert yet; looking again...'
        Start-Sleep -Seconds $PollSeconds
    }
    $deleted = [Collections.Generic.List[string]]::new()
    $failed = [Collections.Generic.List[string]]::new()
    foreach ($thread in $found) {
        if (-not $PSCmdlet.ShouldProcess($thread.id, 'Delete the stale investigation thread the alert opened during Prepare')) { continue }
        $response = Remove-SreThread -Context $Context -ThreadId $thread.id -Confirm:$false
        if ($response.Status -ge 200 -and $response.Status -lt 300) { $deleted.Add($thread.id) } else { $failed.Add("$($thread.id) (HTTP $($response.Status))") }
    }
    [pscustomobject]@{ found = $found.Count; deleted = @($deleted.ToArray()); failed = @($failed.ToArray()) }
}

function Get-CrossLayerLiveThread {
    <#
    .SYNOPSIS
    The agent's threads for this alert and their messages, read live. The run's own thread (from -Since) gives the timeline; the cards come from every
    matching thread in the last -WindowHours (or since the run began, if that is longer ago), so a card in a thread the run record does not know is still found.
    -ReadMessages is called with a thread ID and returns that thread's messages.
    #>
    param(
        [AllowNull()][object[]]$Threads, [Parameter(Mandatory)][string]$Since, [Parameter(Mandatory)][string]$AlertTitle, [Parameter(Mandatory)][scriptblock]$ReadMessages,
        [ValidateRange(1, 168)][int]$WindowHours = 24, [ValidateRange(1, 30)][int]$MaxThreads = 10
    )
    $sinceAt = [DateTimeOffset]::Parse($Since, [Globalization.CultureInfo]::InvariantCulture)
    $windowAt = [DateTimeOffset]::UtcNow.AddHours(-$WindowHours)
    $floor = if ($windowAt -lt $sinceAt) { $windowAt } else { $sinceAt }
    $run = Get-FridayThreadObservation -Threads $Threads -Since $Since -AlertTitle $AlertTitle
    $window = Get-FridayThreadObservation -Threads $Threads -Since $floor.ToString('o') -AlertTitle $AlertTitle
    $chosen = @(@($window.all) | Sort-Object { [DateTimeOffset]::Parse($_.createdUtc, [Globalization.CultureInfo]::InvariantCulture) } -Descending | Select-Object -First $MaxThreads)
    $runMessages = @()
    $allMessages = [Collections.Generic.List[object]]::new()
    foreach ($thread in $chosen) {
        $messages = @(& $ReadMessages $thread.id)
        if ($run.id -and $thread.id -ceq $run.id) { $runMessages = $messages }
        foreach ($message in $messages) { $allMessages.Add($message) }
    }
    [pscustomobject]@{ thread = $run; messages = @($runMessages); liveMessages = @($allMessages.ToArray()); threadCount = $chosen.Count; threadIds = @($chosen | ForEach-Object { $_.id }) }
}

function Get-CrossLayerPendingCard {
    # The cards that wait for a person, from the run record after it has been merged with the live read.
    param([Parameter(Mandatory)][Collections.IDictionary]$Run)
    @($Run.cards.Keys | Where-Object { $Run.cards[$_].pendingUtc -and -not $Run.cards[$_].finalStatus } | ForEach-Object { $Run.cards[$_] })
}

Export-ModuleMember -Function ConvertTo-CrossLayerAlertState, Get-CrossLayerAlertState, Wait-CrossLayerAlertResolve, Invoke-CrossLayerWarmUp, Get-CrossLayerOrderRole, Wait-CrossLayerOrderRole,
    Wait-CrossLayerAppHealthy, Wait-CrossLayerAlertFired, Remove-CrossLayerStaleThread, Get-CrossLayerLiveThread, Get-CrossLayerPendingCard
