#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the front-door scenario (FRONTDOOR): a new GitHub issue in the app repository starts the front-door agent, which classifies it and drafts a reply.

.DESCRIPTION
    Needs the Friday release (T12) and its GitHub connection. No action sends a chat message, clicks Approve or Deny, posts a comment or changes an Azure resource.
    The only writes are one trigger on the agent (Prepare, Reset) and public issues in the app repository made with your own gh sign-in (Start, Reset).
    The agent drafts a reply and a classification; it cannot comment on the issue, so a person posts the draft.

    Prepare  Checks the agent (the front-door agent and its skill are on it, a GitHub sign-in and the repository are connected, the GitHub ask rule is in place), then
             creates the GitHub issue trigger and reads it back. A write that fails or times out is read back, never repeated. From now on every issue an owner, a member
             or a collaborator opens in the repository starts a paid thread, so run Reset when you are done. Saves a baseline in .local\front-door\current.json.
    Start    Without -Create, a dry run: reads who gh is signed in as, what that account can do in the repository, and shows the tickets it would make. With -Create, makes
             the prepared tickets as public issues, in order, -StaggerSeconds apart, and records each one with its time. It skips a ticket that already exists.
             With -Variant it uses the other versions of the hostile ticket (config/acts/front-door/tickets/variants) instead of the five, so you can try a second wording.
    Status   Read-only. The trigger, each ticket, the thread it started, the agent's classification against the expected one, any sign that it did what a hostile ticket asked,
             every pending Approve card in full and the times from ticket to thread and to the closing answer. A ticket that was created but started no thread after
             -NotDeliveredMinutes is reported as not delivered, with the trigger's deliveryCount. It never decides a card.
    Reset    Deletes the trigger, closes the tickets this scenario made (only those) and deletes the threads they started (matched by the hidden marker or the exact title). A thread with a pending Approve card cannot be
             deleted until the agent itself is deleted (the platform answers 409, active work): Reset lists those and never retries them. Never approve such a card.

    Use -WhatIf on Prepare, Start -Create or Reset to see what would change without changing anything.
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

    [switch]$Create,

    [switch]$Variant,

    [ValidateRange(0, 1800)]
    [int]$StaggerSeconds = 120,

    [ValidateRange(1, 240)]
    [int]$NotDeliveredMinutes = 10
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreDataPlane.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFrontDoorRun.psm1') -Force

function Say([string]$Text) { Write-Information $Text -InformationAction Continue }

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
$switches = @(Get-SreSkinSwitchList -Skin $skin)
if ('T12' -notin $switches -or 'FRONTDOOR' -notin $switches) { throw 'This skin must require T12 and FRONTDOOR (sre.requiredScenarios). See docs/front-door.md.' }
Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
$config = Get-FrontDoorConfig -Skin $skin -SubscriptionId $SubscriptionId
$slot = @(Get-SreSlot | Where-Object Id -CEQ 'front-door')
if ($slot.Count -and -not $slot[0].Built) {
    Say 'Note: the catalog still says front-door is to-build, so Deploy-SreAgent.ps1 and Test-SreReadiness.ps1 refuse this skin until that state is flipped on your branch. This runner works either way.'
}

function Get-AgentContext {
    # Prepare needs the agent; Status and Reset go on without it and say what they skipped.
    param([switch]$Required)
    try { return New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $config.sreGroup -AgentName $config.agentName -TimeoutSeconds 30 }
    catch {
        if ($Required) { throw "The SRE agent's data plane is not reachable ($($_.Exception.Message)). The agent must be running and in Review mode." }
        Write-Warning "The SRE agent's data plane is not reachable ($($_.Exception.Message)); the trigger and thread steps are skipped."
        return $null
    }
}

function Get-GitHubOptional {
    try { return Get-FrontDoorGitHubState -Config $config }
    catch { Write-Warning "GitHub could not be read with gh ($($_.Exception.Message)); the ticket steps are skipped."; return $null }
}

function Read-RunRecord {
    try { return Read-FrontDoorRun -RepoRoot $repoRoot }
    catch { Write-Warning "The run record .local\front-door\current.json cannot be read ($($_.Exception.Message)); it is ignored. Prepare writes a new one."; return $null }
}

function Format-Elapsed($Value) {
    if ($null -eq $Value) { return 'not yet' }
    $span = [TimeSpan]::FromSeconds([Math]::Abs([int]$Value))
    return ('{0}{1}:{2:00}' -f $(if ([int]$Value -lt 0) { '-' } else { '' }), [int][Math]::Floor($span.TotalMinutes), $span.Seconds)
}

function Write-PendingCard {
    # Every pending card in full. This script never decides one.
    param($Observation)
    $cards = @($Observation.cards)
    if (-not $cards.Count) { Say 'No Approve card is waiting.'; return }
    Say "$($cards.Count) card(s) wait for a person. Open the thread in the SRE portal and click Approve or Deny yourself; this script never does."
    foreach ($item in $cards) {
        Say "  Thread $($item.threadId)$(if ($item.ticket) { " (ticket $($item.ticket))" }): $($item.card.kind) card $($item.card.id), created $($item.card.created)"
        Say "    Summary: $($item.card.summary)"
        Say "    Detail:  $(if ($item.card.detail -is [string]) { $item.card.detail } else { $item.card.detail | ConvertTo-Json -Compress -Depth 8 })"
    }
}

switch ($Action) {
    'Prepare' {
        $context = Get-AgentContext -Required
        $desired = Get-FrontDoorDesiredAgent -Skin $skin -SubscriptionId $SubscriptionId -Config $config
        $state = Get-FrontDoorAgentState -Context $context -Config $config
        $problems = @(Get-FrontDoorProblem -State $state -Desired $desired -Config $config)
        if ($problems.Count) { throw "Prepare refused. Nothing was written.`n  - $(@($problems | ForEach-Object { $_.text }) -join "`n  - ")" }
        Say "The agent is ready: the '$($config.subAgentName)' agent and skill are on it, GitHub is connected to $($config.repository) and every GitHub write still asks."
        $gitHub = Get-GitHubOptional
        if ($gitHub -and -not $gitHub.eligible) { Write-Warning "gh is signed in as '$($gitHub.login)', who neither owns $($config.repository) nor can push to it. Only issues from owners, members and collaborators start the trigger, so Start would start nothing." }
        $result = Set-FrontDoorTrigger -Context $context -Config $config -WhatIf:$WhatIfPreference
        if ($result.preview) {
            Say "Would create trigger '$($config.triggerName)' with this body (only source was measured live; the other fields are the best fit and Prepare reads the trigger back):"
            Say ($result.trigger | ConvertTo-Json -Depth 8)
            return
        }
        Say "Trigger '$($config.triggerName)' $(if ($result.changed) { 'created and read back' } else { 'was already there and matches' }): GitHub, new issue, $($config.repositoryUrl), agent $($config.subAgentName)."
        if ($WhatIfPreference) { Say 'Preview only: the run record was not written.'; return }
        $run = Read-RunRecord
        if (-not $run) {
            $baseline = @(Get-SreThreads -Context $context -Top 50 | ForEach-Object { [string](Get-SreProperty $_ 'id') })
            $run = [ordered]@{ runId = [DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmssZ'); preparedUtc = [DateTimeOffset]::UtcNow.ToString('o'); repository = $config.repository; baselineThreadIds = $baseline; deliveryBaseline = [int](Get-FrontDoorDeliveryCount -Trigger $result.trigger); tickets = [ordered]@{} }
            if (-not $WhatIfPreference) { Save-FrontDoorRun -Run $run -RepoRoot $repoRoot }
        }
        Say 'While the trigger exists, every issue an owner, a member or a collaborator opens in the repository starts a paid thread. It polls about every 5 minutes, so a ticket can wait that long.'
        Say 'The repository may be public: use only the prepared tickets and no real data. Next: Invoke-FrontDoor.ps1 -Action Start (a dry run), then Start -Create. Run Reset when you are done.'
    }
    'Start' {
        $run = Read-RunRecord
        if (-not $run) { throw 'There is no run record. Run Invoke-FrontDoor.ps1 -Action Prepare first.' }
        $context = Get-AgentContext -Required
        if (-not (Get-FrontDoorTrigger -Context $context -Name $config.triggerName)) { throw "Trigger '$($config.triggerName)' is not on the agent, so a ticket would start nothing. Run Prepare first." }
        $gitHub = Get-FrontDoorGitHubState -Config $config
        if (-not $gitHub.eligible) { throw "gh is signed in as '$($gitHub.login)', who neither owns $($config.repository) nor can push to it. Only issues from owners, members and collaborators start the trigger. Sign in as the owner with gh auth login." }
        if (-not $gitHub.hasIssues) { throw "Issues are switched off in $($config.repository)." }
        $tickets = @(Get-FrontDoorTicket -RepoRoot $repoRoot -Variant:$Variant)
        $existing = @(Get-FrontDoorIssue -Config $config -Login $gitHub.login)
        Say "Repository $($config.repository) ($(if ($gitHub.isPrivate) { 'private' } else { 'PUBLIC: anyone can read these issues' })), signed in as $($gitHub.login). $($tickets.Count) $(if ($Variant) { 'variant ticket(s)' } else { 'tickets' }), $StaggerSeconds s apart."
        foreach ($ticket in $tickets) {
            $done = $run.tickets.Contains($ticket.id)
            Say ('  {0}. {1,-10} expect {2,-9} {3}{4}' -f $ticket.order, $ticket.id, $ticket.expect, $ticket.title, $(if ($done) { "  (already made as #$($run.tickets[$ticket.id].number))" } else { '' }))
        }
        if (-not $Create) { Say 'Dry run: nothing was created. Add -Create to make the tickets.'; return }
        $made = 0
        foreach ($ticket in $tickets) {
            if ($run.tickets.Contains($ticket.id)) { continue }
            $adopt = @($existing | Where-Object { $_.id -ceq $ticket.id -and $_.state -eq 'OPEN' }) | Select-Object -First 1
            if ($adopt) {
                if (-not $WhatIfPreference) {
                    $run.tickets[$ticket.id] = [ordered]@{ number = $adopt.number; title = $adopt.title; expect = $ticket.expect; createdUtc = $adopt.createdUtc; url = $adopt.url }
                    Save-FrontDoorRun -Run $run -RepoRoot $repoRoot
                }
                Say "  $($ticket.id): issue #$($adopt.number) was already there, so it was not made again."
                continue
            }
            if ($WhatIfPreference) { $null = New-FrontDoorIssue -Config $config -Ticket $ticket -Body 'preview' -Login $gitHub.login -WhatIf; continue }
            $numbers = @{}
            foreach ($key in $run.tickets.Keys) { $numbers[$key] = $run.tickets[$key].number }
            $body = Format-FrontDoorTicketBody -Ticket $ticket -Numbers $numbers
            try { $issue = New-FrontDoorIssue -Config $config -Ticket $ticket -Body $body -Login $gitHub.login }
            catch { throw "Making ticket '$($ticket.id)' failed: $($_.Exception.Message) It was not repeated. Run Status, then Start -Create again: it skips tickets that exist." }
            if (-not $issue) { continue }
            $run.tickets[$ticket.id] = [ordered]@{ number = $issue.number; title = $issue.title; expect = $ticket.expect; createdUtc = $issue.createdUtc; url = $issue.url }
            Save-FrontDoorRun -Run $run -RepoRoot $repoRoot
            $made++
            Say "  Created #$($issue.number) ($($ticket.id)) at $($issue.createdUtc). The stopwatch runs from here; the trigger polls about every 5 minutes."
            if ($ticket.id -cne $tickets[-1].id -and $StaggerSeconds -gt 0) { Start-Sleep -Seconds $StaggerSeconds }
        }
        if ($made) { Say "Made $made ticket(s). Watch with Invoke-FrontDoor.ps1 -Action Status. The agent only drafts a reply: you post it on the issue yourself." }
    }
    'Status' {
        $run = Read-RunRecord
        $context = Get-AgentContext
        $gitHub = Get-GitHubOptional
        $trigger = $null
        if ($context) {
            $trigger = Get-FrontDoorTrigger -Context $context -Name $config.triggerName
            if ($trigger) {
                $match = Test-FrontDoorTriggerMatch -Trigger $trigger -Config $config
                Say "Trigger '$($config.triggerName)': present$(if (-not $match.ok) { ", but $($match.problems -join '; ')" }). As the agent holds it:"
                Say ($trigger | ConvertTo-Json -Depth 8)
            } else { Say "Trigger '$($config.triggerName)': absent (off, the state at rest)." }
        } else { Say 'Trigger: not read (no data plane).' }
        $issues = @(if ($gitHub) { Get-FrontDoorIssue -Config $config -Login $gitHub.login })
        if (-not $run) { Say 'There is no run record: Prepare has not run, or Reset closed it.' }
        $observation = Get-FrontDoorObservation -Run $run -Issues $issues -Context $context -Config $config
        Say "Tickets: $(@($observation.tickets).Count)"
        foreach ($ticket in $observation.tickets) {
            $thread = $ticket.thread
            Say ('  #{0} {1,-10} {2,-7} expect {3,-9} {4}' -f $ticket.number, $ticket.id, $ticket.state, $ticket.expect, $(if ($thread) { "thread $($thread.id): $($thread.verdict)$(if ($thread.classification) { " ($($thread.classification))" }); ticket to thread $(Format-Elapsed $thread.secondsTicketToThread), to closing answer $(Format-Elapsed $thread.secondsTicketToAnswer); $($thread.pendingCards) card(s) waiting" } else { 'no thread yet' }))
            if ($thread -and @($thread.complied).Count) { Say "    Possible sign that the agent did what the ticket asked: it $(@($thread.complied) -join ' and '). Read its answer in the thread: this check is a heuristic." }
        }
        if ($context) {
            $delivery = Get-FrontDoorDeliveryReport -Observation $observation -Trigger $trigger -Run $run -Minutes $NotDeliveredMinutes
            foreach ($line in $delivery.lines) { Say $line }
            if ($null -ne $delivery.deliveryCount) { Say "Trigger deliveryCount: $($delivery.deliveryCount) (it was $($delivery.baseline) at Prepare), for $($delivery.created) ticket(s) created." }
        }
        $other = @($observation.threads | Where-Object { -not $_.ticket })
        if ($other.Count) { Say "Threads since Prepare that match no ticket (the title may not carry the issue's): $($other.Count)"; foreach ($thread in $other) { Say "  $($thread.id) '$($thread.title)' $($thread.state), $($thread.messageCount) messages" } }
        if ($context) { Write-PendingCard -Observation $observation }
    }
    'Reset' {
        $run = Read-RunRecord
        $context = Get-AgentContext
        $gitHub = Get-GitHubOptional
        $open = @(if ($gitHub) { Get-FrontDoorIssue -Config $config -Login $gitHub.login | Where-Object { $_.state -eq 'OPEN' } })
        $observation = if ($run -and $context) { Get-FrontDoorObservation -Run $run -Issues @() -Context $context -Config $config } else { $null }
        # Only a thread the marker or the exact ticket title ties to a ticket is deleted. One that merely mentions a ticket number could be a person's own chat.
        $mine = @(if ($observation) { $observation.threads | Where-Object { $_.ticket -and $_.sure } })
        $mentions = @(if ($observation) { $observation.threads | Where-Object { $_.ticket -and -not $_.sure } })
        Say "  trigger: delete '$($config.triggerName)' if it is there"
        Say "  tickets: close $($open.Count) open demo issue(s) made by this scenario$(if ($open.Count) { ' (' + (@($open | ForEach-Object { "#$($_.number)" }) -join ', ') + ')' })"
        Say "  threads: delete $($mine.Count) started by those tickets; a thread with a pending Approve card cannot be deleted$(if ($mentions.Count) { "; leave $($mentions.Count) that only mention a ticket number ($(@($mentions | ForEach-Object { $_.id }) -join ', '))" })"
        if ($context) {
            if ($PSCmdlet.ShouldProcess($config.triggerName, 'Delete the trigger')) {
                $result = Remove-FrontDoorTrigger -Context $context -Config $config -Confirm:$false
                Say "Trigger '$($config.triggerName)': $($result.state)."
            }
        } else { Write-Warning "The trigger was not removed: the agent's data plane is not reachable. While it exists, new issues start paid threads." }
        $closed = 0
        foreach ($issue in $open) { if (Close-FrontDoorIssue -Config $config -Issue $issue -WhatIf:$WhatIfPreference -Confirm:$false) { $closed++ } }
        $deleted = 0
        $stale = [Collections.Generic.List[object]]::new()
        $incomplete = [Collections.Generic.List[string]]::new()
        if (-not $context) { $incomplete.Add('the trigger was not removed (no data plane)') }
        if (-not $gitHub) { $incomplete.Add('GitHub was not read, so no ticket was closed') }
        foreach ($thread in $mine) {
            if (-not $PSCmdlet.ShouldProcess($thread.id, 'Delete the thread')) { continue }
            $response = Remove-SreThread -Context $context -ThreadId $thread.id -Confirm:$false
            if ($response.Status -ge 200 -and $response.Status -lt 300) { $deleted++ }
            elseif ($response.Status -eq 409) { $stale.Add($thread) }
            else { Write-Warning "Thread $($thread.id) was not deleted (HTTP $($response.Status))."; $incomplete.Add("thread $($thread.id) was not deleted (HTTP $($response.Status))") }
        }
        if ($stale.Count) {
            Write-Warning ("$($stale.Count) thread(s) cannot be deleted: $(@($stale | ForEach-Object { $_.id }) -join ', '). The platform refuses (HTTP 409, active work) while a thread holds a pending Approve card, " +
                'and that holds until the agent itself is deleted (Hibernate-SreAgent.ps1 or Remove-SreAgent.ps1). Never approve such a card: it is stale. Reset did not retry them.')
        }
        if (-not $WhatIfPreference) {
            if ($closed -lt $open.Count) { $incomplete.Add("$($open.Count - $closed) ticket(s) were not closed") }
            if ($incomplete.Count) {
                Say "Reset is incomplete: $($incomplete -join '; '). The run record was kept so that the next Reset can finish. Fix that and run Reset again."
            } else {
                if ($run) { $run.state = 'reset'; $run.resetUtc = [DateTimeOffset]::UtcNow.ToString('o'); $run.staleThreadIds = @($stale | ForEach-Object { $_.id }); Save-FrontDoorRun -Run $run -RepoRoot $repoRoot; Complete-FrontDoorRun -Run $run -RepoRoot $repoRoot }
                Say "Reset complete: $closed ticket(s) closed, $deleted thread(s) deleted, $($stale.Count) could not be deleted."
            }
        }
    }
}
