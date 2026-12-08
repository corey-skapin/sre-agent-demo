Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreCrossLayer.psm1')

# What is live right now for the cross-layer scenario (T13), for scripts/Invoke-CrossLayer.ps1: whether the checkout-failure alert is still Fired, the
# warm-up that ends Prepare, and the agent's threads and cards read without trusting the run record. Reads only, except the checkout calls in the warm-up
# (the same POST /checkout Prepare already sends). Nothing here has run against a live subscription.

# A stateful alert that is Fired opens no new thread for a new failure. In the first live run it resolved about 16 minutes after the last failed request.
$script:AlertResolveMinutes = 16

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

Export-ModuleMember -Function ConvertTo-CrossLayerAlertState, Get-CrossLayerAlertState, Wait-CrossLayerAlertResolve, Invoke-CrossLayerWarmUp, Get-CrossLayerLiveThread, Get-CrossLayerPendingCard
