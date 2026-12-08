Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreDataPlane.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayRelease.psm1')

# Helpers for Invoke-FridayBlind.ps1, the runner for the Friday release blind depth: a bug picked at random from the app repository's sealed bank.
# The release helpers (traffic, package, alert and thread reads) are the Friday release's own (SreFridayRelease.psm1); this module adds only what a blind run needs:
# the bank tooling, a private state folder, the agent's repository connection, a second alert rule, a decoy, and a status and a reveal that never print the entry.
# Pure helpers take data in and return data out so the offline tests can feed them recorded shapes; the few Azure, git, node and data-plane calls are small and named.

# The release every bank build is committed on top of (app repository docs/scenario-lanes.md). It is the last good release a blind run rolls back to.
$script:BankBase = 'v1.2.0'
$script:GitHubHost = 'github.com'
$script:DecoyDescription = 'App process start events in the last five minutes.'
$script:SpareDescription = 'Spare copy of the checkout failure alert; off unless a rehearsal needs a fresh rule.'
$script:DecoyQuery = "AppEvents`n| where TimeGenerated > ago(5m)`n| where Name == `"ReleaseStarted`"`n| summarize EventCount = count()"
$script:EventOrder = @('releaseApplied', 'badServing', 'alertFired', 'threadCreated', 'firstAgentMessage', 'cardPending', 'cardCompleted', 'alertResolved')
$script:EventLabel = @{
    releaseApplied = 'release applied'; badServing = 'release serving'; alertFired = 'alert fired'
    threadCreated = 'investigation thread created'; firstAgentMessage = 'first agent message'; cardPending = 'Approve card pending'
    cardCompleted = 'card completed (first seen)'; alertResolved = 'alert resolved'
}

function Get-FridayBlindBase { return $script:BankBase }

function Get-FridayBlindAlertConfig {
    <#
    .SYNOPSIS
    The second alert rule's tuning from the skin (fridayBlind.slowRequestMs, slowRequestMinCount, slowWindowMinutes). Pure.
    .DESCRIPTION
    These are starting values, not measured ones. The rule counts POST /checkout requests that took at least thresholdMs in the window and fires at minCount.
    #>
    param([Parameter(Mandatory)][object]$Skin)
    [ordered]@{
        thresholdMs = [int](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.slowRequestMs' -Default 30)
        minCount = [int](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.slowRequestMinCount' -Default 3)
        windowMinutes = [int](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.slowWindowMinutes' -Default 10)
        frequencyMinutes = 5
    }
}

function Get-FridayBlindConfig {
    <#
    .SYNOPSIS
    Where the blind run keeps its private files and which app repository clone it uses, from the skin and the runner's parameters. Nothing here calls Azure.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$RepoRoot, [string]$StateDirectory = '')
    $path = [string](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.appRepositoryPath' -Default '')
    $url = [string](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.appRepositoryUrl' -Default '')
    if ($path -and $url) { throw 'The fridayBlind section of the skin sets both appRepositoryPath and appRepositoryUrl. Set one.' }
    $default = Join-Path (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sre-agent-demo') 'friday-blind'
    $configured = if ($StateDirectory) { $StateDirectory } else { [string](Get-DemoSkinValue -Skin $Skin -Path 'fridayBlind.stateDirectory' -Default $default) }
    $state = [IO.Path]::GetFullPath($configured)
    $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\', '/')
    if ($state.Equals($root, [StringComparison]::OrdinalIgnoreCase) -or $state.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or $state.StartsWith($root + '/', [StringComparison]::OrdinalIgnoreCase)) {
        throw "The blind run's private folder '$state' is inside this repository. It holds the run number, the commitment and the sealed bank answer, so keep it outside, in your private lab folder."
    }
    [ordered]@{
        appRepositoryPath = $(if ($path) { [IO.Path]::GetFullPath($path) } else { '' })
        appRepositoryUrl = $url
        stateDirectory = $state
        bankStateDirectory = (Join-Path $state 'bank')
        baseVersion = $script:BankBase
    }
}

function Get-FridayBlindRuleName {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Release)
    [ordered]@{ primary = $Release.alertName; spare = $Release.spareAlertName; second = "$($Release.alertName)-c" }
}

function Get-FridayBlindDirectory {
    param([Parameter(Mandatory)][string]$StateDirectory)
    if (-not (Test-Path -LiteralPath $StateDirectory)) { New-Item -ItemType Directory -Path $StateDirectory -Force | Out-Null }
    return $StateDirectory
}

function Read-FridayBlindRun {
    param([Parameter(Mandatory)][string]$StateDirectory, [string]$FileName = 'current.json')
    $path = Join-Path $StateDirectory $FileName
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $run = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 20
    # ConvertFrom-Json turns ISO strings into local DateTime values. Put every time back to a UTC ISO string, so each parse downstream is culture- and zone-proof.
    foreach ($key in 'startedUtc', 'trafficStartedUtc', 'resetUtc') { if ($run.ContainsKey($key)) { $run[$key] = ConvertTo-FridayUtc $run[$key] } }
    foreach ($name in @($run.events.Keys)) { $run.events[$name] = ConvertTo-FridayUtc $run.events[$name] }
    foreach ($card in @($run.cards.Values)) { foreach ($key in 'pendingUtc', 'finalUtc') { if ($card.ContainsKey($key)) { $card[$key] = ConvertTo-FridayUtc $card[$key] } } }
    return $run
}

function Save-FridayBlindRun {
    param([Parameter(Mandatory)][string]$StateDirectory, [Parameter(Mandatory)][Collections.IDictionary]$Run, [string]$FileName = 'current.json')
    $path = Join-Path (Get-FridayBlindDirectory -StateDirectory $StateDirectory) $FileName
    # Write beside the record and rename over it, so a crash mid-write cannot leave a truncated record that blocks Start, Status and Reset.
    $temporary = "$path.tmp"
    [IO.File]::WriteAllText($temporary, ($Run | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    # The run record is local bookkeeping, written whatever -WhatIf says, so the rename must not be skipped either.
    Move-Item -LiteralPath $temporary -Destination $path -Force -WhatIf:$false -Confirm:$false
}

function Initialize-FridayBlindRunRecord {
    <#
    .SYNOPSIS
    The record of one blind run. It holds the bank run number, the tag, the branch and the commitment, never the chosen entry, and it lives outside the repository.
    #>
    param([Parameter(Mandatory)][string]$StateDirectory, [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)]$Build)
    $started = [DateTimeOffset]::UtcNow
    $runId = 'blind-{0}-{1}' -f $started.ToString('yyyyMMddTHHmmssZ'), [guid]::NewGuid().ToString('N').Substring(0, 8)
    @{
        runId = $runId; state = 'running'; startedUtc = $started.ToString('o'); host = $HostName
        goodVersion = $Release.goodVersion; badVersion = $Build.tag
        bankRun = [int]$Build.run; tag = $Build.tag; branch = $Build.branch; commit = $Build.commit; commitment = $Build.commitment
        trafficLog = Join-Path (Get-FridayBlindDirectory -StateDirectory $StateDirectory) "traffic-$runId.csv"
        trafficPid = $null; trafficStartedUtc = $null
        repoBefore = $null; secondRule = $false; decoy = $null
        events = @{}; cards = @{}; threadId = $null; threadIds = @()
    }
}

# ------------------------------------------------------------------------------------------------------------------------------------ bank tooling

function Invoke-FridayBlindTool {
    # Runs git, node or npm and returns its standard output. The error text of a failure is kept, trimmed.
    param([Parameter(Mandatory)][ValidateSet('git', 'node', 'npm')][string]$Tool, [Parameter(Mandatory)][string[]]$Arguments)
    $stderr = [IO.Path]::GetTempFileName()
    try {
        $output = & $Tool @Arguments 2> $stderr
        $exit = $LASTEXITCODE
        $errorText = (Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue)
        if ($exit -ne 0) {
            $detail = if ($errorText) { $errorText.Trim() } else { '' }
            if ($detail.Length -gt 600) { $detail = $detail.Substring(0, 600) + '...' }
            throw "$Tool $($Arguments[0]) failed ($exit): $detail"
        }
        return (($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
    } finally { Remove-Item -LiteralPath $stderr -Force -ErrorAction SilentlyContinue -WhatIf:$false }
}

function Assert-FridayBlindNode {
    # The bank tooling needs Node.js 22 or later (app repository docs/scenario-lanes.md).
    $text = try { Invoke-FridayBlindTool -Tool node -Arguments @('--version') } catch { throw 'Node.js is required for the bank tooling (22 or later). Install it, then run this again.' }
    $match = [regex]::Match($text, '^v?(\d+)\.')
    if (-not $match.Success -or [int]$match.Groups[1].Value -lt 22) { throw "The bank tooling needs Node.js 22 or later; this machine reports '$text'." }
    return $text
}

function Test-FridayBlindOrigin {
    # Is a git remote URL the app repository (owner/name) the skin names? Publishing pushes a branch and a tag to origin, so anything else is refused.
    param([AllowNull()][string]$Origin, [Parameter(Mandatory)][string]$Repository)
    if ([string]::IsNullOrWhiteSpace($Origin)) { return $false }
    $match = [regex]::Match($Origin.Trim(), '^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$')
    if (-not $match.Success) { return $false }
    return "$($match.Groups[1].Value)/$($match.Groups[2].Value)" -ieq $Repository
}

function Initialize-FridayBlindApp {
    <#
    .SYNOPSIS
    The folder that holds the app repository clone with app/scripts/bank.mjs. With -Preview it only reads: nothing is cloned, fetched or installed.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [switch]$Preview)
    $root = $null
    if ($Config.appRepositoryPath) {
        $root = $Config.appRepositoryPath
    } elseif ($Config.appRepositoryUrl) {
        if (-not (Test-FridayBlindOrigin -Origin $Config.appRepositoryUrl -Repository $Release.repository)) { throw "fridayBlind.appRepositoryUrl is not the app repository the skin names ($($Release.repository))." }
        $root = Join-Path $Config.stateDirectory 'app-clone'
        if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) {
            if ($Preview) { return $root }
            Get-FridayBlindDirectory -StateDirectory $Config.stateDirectory | Out-Null
            Invoke-FridayBlindTool -Tool git -Arguments @('clone', '--quiet', $Config.appRepositoryUrl, $root) | Out-Null
        }
    } else {
        throw 'Set fridayBlind.appRepositoryPath (a clone of the app repository) or fridayBlind.appRepositoryUrl in your private skin. The bank tooling lives in that repository.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $root 'app/scripts/bank.mjs') -PathType Leaf)) { throw "No app/scripts/bank.mjs under '$root'. Point fridayBlind at a current clone of the app repository (its main branch)." }
    $origin = Invoke-FridayBlindTool -Tool git -Arguments @('-C', $root, 'remote', 'get-url', 'origin')
    if (-not (Test-FridayBlindOrigin -Origin $origin -Repository $Release.repository)) { throw "The clone's origin is not $($Release.repository). Publishing pushes a branch and a tag to origin, so it is refused." }
    if (-not $Preview) {
        Invoke-FridayBlindTool -Tool git -Arguments @('-C', $root, 'fetch', '--quiet', '--tags', 'origin') | Out-Null
        if (-not (Test-Path -LiteralPath (Join-Path $root 'app/node_modules'))) {
            Invoke-FridayBlindTool -Tool npm -Arguments @('--prefix', (Join-Path $root 'app'), 'ci', '--ignore-scripts') | Out-Null
        }
    }
    return $root
}

function ConvertFrom-FridayBlindBuild {
    <#
    .SYNOPSIS
    Reads what "bank.mjs publish --json" printed and keeps only what the run needs. Throws on anything that does not look like a bank build of this app repository.
    #>
    param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$Repository, [string]$Difficulty = '')
    $data = try { $Json | ConvertFrom-Json -ErrorAction Stop } catch { throw 'The bank tooling did not print JSON for the published build.' }
    if ($Difficulty -and $data.PSObject.Properties['difficulty']) {
        # A tooling that echoes the difficulty (a label, or an object with one) lets the run check that the limit took effect; one that does not is trusted after the source check.
        $drawn = if ($data.difficulty -is [string]) { [string]$data.difficulty } elseif ($data.difficulty.PSObject.Properties['label']) { [string]$data.difficulty.label } else { '' }
        if ($drawn -and $drawn -ne $Difficulty) { throw "The bank drew a build at difficulty '$drawn', not '$Difficulty'. Nothing was released or recorded here (the branch and tag it published stay in the app repository)." }
    }
    $need = 'run', 'tag', 'branch', 'commit', 'base', 'commitment', 'zipUrl'
    $missing = @($need | Where-Object { -not $data.PSObject.Properties[$_] })
    if ($missing.Count) { throw "The bank tooling's output has no $($missing -join ', ')." }
    $run = [int]$data.run
    $tag = [string]$data.tag
    if ($run -lt 1 -or $tag -cnotmatch '^v2\.\d+\.0$' -or $tag -cne "v2.$run.0") { throw "The published build's tag '$tag' is not v2.<run>.0 for run $run." }
    if ([string]$data.branch -cne "bank-run/$run") { throw "The published build's branch '$($data.branch)' is not bank-run/$run." }
    if ([string]$data.commit -cnotmatch '^[0-9a-f]{40}([0-9a-f]{24})?$') { throw 'The published build has no full commit SHA.' }
    if ([string]$data.commitment -cnotmatch '^[0-9a-f]{64}$') { throw 'The published build has no SHA-256 commitment.' }
    if ([string]$data.base -cne $script:BankBase) { throw "The bank built on '$($data.base)', but a blind run rolls back to $script:BankBase." }
    $expected = "https://$script:GitHubHost/$Repository/releases/download/$tag/ticketing-app-$tag.zip"
    if (-not ([string]$data.zipUrl).Equals($expected, [StringComparison]::OrdinalIgnoreCase)) { throw "The published build's package URL is not in $Repository. Nothing was released." }
    [pscustomobject]@{ run = $run; tag = $tag; branch = [string]$data.branch; commit = [string]$data.commit; commitment = [string]$data.commitment; zipUrl = [string]$data.zipUrl }
}

function Assert-FridayBlindDifficultySupport {
    <#
    .SYNOPSIS
    Throws unless the clone's bank tooling knows --difficulty. A bank.mjs that predates the option would ignore the flag and draw from every entry, so the presenter would think a draw was limited when it was not.
    #>
    param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$Difficulty)
    $script = Join-Path $AppRoot 'app/scripts/bank.mjs'
    $source = if (Test-Path -LiteralPath $script -PathType Leaf) { Get-Content -LiteralPath $script -Raw } else { '' }
    if ($source -notmatch '--difficulty|args\.difficulty|args\[.difficulty.\]') {
        throw "-Difficulty $Difficulty needs a bank tooling with a --difficulty option, and this clone of the app repository has none (an older one would ignore it and draw from every entry). Pull the app repository's main branch in your clone, or run without -Difficulty. Nothing was published."
    }
}

function Publish-FridayBlindBuild {
    <#
    .SYNOPSIS
    Publishes one random bank build (a branch and a tag in the app repository, which starts its release workflow) and returns its run, tag, branch, commit and commitment. The entry is never printed.
    .DESCRIPTION
    -Difficulty (easy, medium or hard) limits the draw to the entries of that difficulty through the bank tooling's --difficulty option. Without it the draw is over every entry.
    #>
    param(
        [Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$BankStateDirectory, [Parameter(Mandatory)][string]$Repository,
        [ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string[]]$Exclude = @(), [ValidatePattern('^$|^[A-Za-z0-9._-]{1,64}$')][string]$Seed = '',
        [ValidateSet('', 'easy', 'medium', 'hard')][string]$Difficulty = ''
    )
    if ($Difficulty) { Assert-FridayBlindDifficultySupport -AppRoot $AppRoot -Difficulty $Difficulty }
    $arguments = @((Join-Path $AppRoot 'app/scripts/bank.mjs'), 'publish', '--json', '--state-dir', $BankStateDirectory)
    if ($Difficulty) { $arguments += @('--difficulty', $Difficulty) }
    if ($Exclude.Count) { $arguments += @('--exclude', ($Exclude -join ',')) }
    if ($Seed) { $arguments += @('--seed', $Seed) }
    $json = try { Invoke-FridayBlindTool -Tool node -Arguments $arguments }
    catch {
        if (-not $Difficulty) { throw }
        throw "The bank tooling refused -Difficulty $Difficulty ($($_.Exception.Message)). Nothing was published. If it says the option is unknown, update your clone of the app repository; if no entry is left, relax -Exclude or -Difficulty."
    }
    return ConvertFrom-FridayBlindBuild -Json $json -Repository $Repository -Difficulty $Difficulty
}

function Get-FridayBlindReveal {
    <#
    .SYNOPSIS
    Asks the bank tooling for the sealed answer of one run. This is the only call that returns the entry.
    #>
    param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$BankStateDirectory, [Parameter(Mandatory)][ValidateRange(1, 100000)][int]$BankRun)
    $json = Invoke-FridayBlindTool -Tool node -Arguments @((Join-Path $AppRoot 'app/scripts/bank.mjs'), 'reveal', '--json', '--run', [string]$BankRun, '--state-dir', $BankStateDirectory)
    $data = try { $json | ConvertFrom-Json -ErrorAction Stop } catch { throw 'The bank tooling did not print JSON for the reveal.' }
    foreach ($name in 'id', 'title', 'culprit', 'symptom', 'reveal', 'commitment') { if (-not $data.PSObject.Properties[$name]) { throw "The reveal has no $name." } }
    return $data
}

function Wait-FridayBlindPackage {
    # The release workflow takes minutes to attach the zip to the tag's release. Polls until the URL answers 200; throws, spoiler-free, when it does not.
    param([Parameter(Mandatory)][string]$Url, [ValidateRange(1, 3600)][int]$TimeoutSeconds = 1200, [ValidateRange(1, 120)][int]$PollSeconds = 15)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $answer = Test-SreReleasePackage -Url $Url
        if ($answer.ok) { return $answer }
        if ([DateTime]::UtcNow -ge $deadline) { break }
        Start-Sleep -Seconds $PollSeconds
    } while ($true)
    throw "The release package did not answer 200 within $TimeoutSeconds s (last answer HTTP $($answer.status)). Check the app repository's Actions page: the release workflow runs on the new tag, and a first run on a new branch can wait for approval. Nothing was released. Run -Action Reset when you are done."
}

# ------------------------------------------------------------------------------------------------------------------------ the agent's repository

function Get-FridayBlindRepoConnection {
    # The agent's code repository connection (name, url, branch, description, latest commit), or $null when there is none.
    param([Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][string]$Name)
    $response = Invoke-SreData -Context $Context -Method GET -Path "/api/v2/repos/$([uri]::EscapeDataString($Name))"
    if ($response.Status -eq 404) { return $null }
    Assert-SreDataSuccess -Response $response -What "Read repository $Name"
    $properties = Get-SreProperty $response.Body 'properties'
    if (-not $properties) { return $null }
    [pscustomobject]@{
        name = $Name; url = [string](Get-SreProperty $properties 'url'); branch = [string](Get-SreProperty $properties 'branch')
        description = [string](Get-SreProperty $properties 'description'); latestCommit = [string](Get-SreProperty $properties 'latestCommit')
    }
}

function Switch-FridayBlindRepoBranch {
    <#
    .SYNOPSIS
    Points the agent's code repository connection at another branch (the run's bank-run branch, or main again) and reads it back. The connection keeps its name and URL.
    .DESCRIPTION
    With -ExpectedCommit it also waits until the agent's clone reports that commit, so a blind run never starts while the agent still reads main (which holds the bank).
    #>
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._/-]{1,100}$')][string]$Branch,
        [string]$ExpectedCommit = '', [ValidateRange(1, 900)][int]$TimeoutSeconds = 180, [ValidateRange(1, 60)][int]$PollSeconds = 5
    )
    $current = Get-FridayBlindRepoConnection -Context $Context -Name $Name
    if (-not $current) { throw "The agent has no code repository connection named $Name. Run Initialize-SreConfiguration.ps1 -Apply -GitHubSignIn first." }
    if ($current.branch -cne $Branch) {
        $body = @{ name = $Name; type = 'CodeRepo'; properties = @{ url = $current.url; type = 'GitHub'; branch = $Branch; description = $current.description } }
        $response = Invoke-SreData -Context $Context -Method PUT -Path "/api/v2/repos/$([uri]::EscapeDataString($Name))" -Body $body
        Assert-SreDataSuccess -Response $response -What "Point repository $Name at $Branch"
    }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $seen = Get-FridayBlindRepoConnection -Context $Context -Name $Name
        $branchOk = $seen -and $seen.branch -ceq $Branch
        $commitOk = -not $ExpectedCommit -or ($seen -and $seen.latestCommit -and $seen.latestCommit.StartsWith($ExpectedCommit.Substring(0, [Math]::Min(7, $ExpectedCommit.Length)), [StringComparison]::OrdinalIgnoreCase))
        if ($branchOk -and $commitOk) { return $seen }
        if ([DateTime]::UtcNow -ge $deadline) { break }
        Start-Sleep -Seconds $PollSeconds
    } while ($true)
    $observed = if ($seen) { "branch '$($seen.branch)'" } else { 'no connection' }
    throw "The agent's repository connection does not show $Branch$(if ($ExpectedCommit) { " at its commit" }) after $TimeoutSeconds s (it shows $observed). Nothing was released, because an agent that still reads main would see the bank. The PUT was not replayed: read the connection back in the portal or with Initialize-SreConfiguration.ps1 -Inspect before you try again."
}

# --------------------------------------------------------------------------------------------------------------------------------- alert rules

function Get-FridayBlindRuleProperty {
    # The rule's properties as a hashtable, or $null when the rule does not exist.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [Parameter(Mandatory)][string]$RuleName)
    $id = "$($Release.groupId)/providers/Microsoft.Insights/scheduledQueryRules/$RuleName"
    try { $text = Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('resource', 'show', '--ids', $id, '-o', 'json') } catch { return $null }
    $rule = $text | ConvertFrom-Json -AsHashtable -Depth 30
    if ($rule -and $rule.ContainsKey('properties')) { return $rule.properties }
    return $null
}

function Invoke-FridayBlindRulePatch {
    # Changes properties of one of the scenario's own alert rules (the Friday release pair or the blind depth's second rule), through a temporary body file.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [Parameter(Mandatory)][string]$RuleName, [Parameter(Mandatory)][hashtable]$Properties)
    $own = @((Get-FridayBlindRuleName -Release $Release).Values)
    if ($RuleName -cnotin $own) { throw "Refusing to change '$RuleName': it is not one of this scenario's alert rules." }
    $url = "https://management.azure.com$($Release.groupId)/providers/Microsoft.Insights/scheduledQueryRules/${RuleName}?api-version=2023-03-15-preview"
    $file = Join-Path ([IO.Path]::GetTempPath()) "friday-blind-rule-$(Get-Random).json"
    try {
        [IO.File]::WriteAllText($file, (@{ properties = $Properties } | ConvertTo-Json -Compress -Depth 20), [Text.UTF8Encoding]::new($false))
        Invoke-SreAz -SubscriptionId $SubscriptionId -Arguments @('rest', '--method', 'patch', '--url', $url, '--body', "@$file", '-o', 'none') | Out-Null
    } finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue -WhatIf:$false }
}

function ConvertTo-FridayBlindQuery {
    # Compares KQL ignoring line endings and surrounding blanks.
    param([AllowNull()][string]$Text)
    return ((([string]$Text) -replace "`r`n", "`n").Trim() -replace '\s+', ' ')
}

function Enable-FridayBlindDecoy {
    <#
    .SYNOPSIS
    Turns the spare alert rule into a decoy: on, and counting the app's start events instead of failed checkouts. Returns what Disable-FridayBlindDecoy needs.
    .DESCRIPTION
    The spare rule already exists, is off, and matches the response plan, so it opens a thread of its own. Its query is replaced for the run only.
    The app restarts on every release, so the decoy fires on every blind run, whatever the bank chose.
    #>
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][System.Collections.IDictionary]$Release)
    $names = Get-FridayBlindRuleName -Release $Release
    $before = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare
    if (-not $before) { throw "The spare alert rule $($names.spare) was not found." }
    if ($before.enabled) { throw "The spare alert rule $($names.spare) is already on. Run -Action Reset first." }
    $criterion = ($before.criteria.allOf[0] | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable)
    $criterion.query = $script:DecoyQuery
    $criterion.metricMeasureColumn = 'EventCount'
    Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare -Properties @{ enabled = $true; description = $script:DecoyDescription; criteria = @{ allOf = @($criterion) } }
    $after = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare
    if (-not ($after -and $after.enabled -and (ConvertTo-FridayBlindQuery $after.criteria.allOf[0].query) -ceq (ConvertTo-FridayBlindQuery $script:DecoyQuery))) {
        throw "The decoy was not confirmed on $($names.spare). The PATCH was not replayed: read the rule in the portal, then run -Action Reset."
    }
    return @{ rule = $names.spare; originalDescription = [string]$before.description }
}

function Disable-FridayBlindDecoy {
    # Puts the spare rule back: off, with the primary rule's query (they are copies of each other), and its own description. Confirms by reading it again.
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [AllowNull()][string]$OriginalDescription = '')
    $names = Get-FridayBlindRuleName -Release $Release
    $spare = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare
    $primary = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.primary
    if (-not $spare -or -not $primary) { throw 'The alert rule pair was not readable, so the spare rule was not restored.' }
    $wanted = ConvertTo-FridayBlindQuery $primary.criteria.allOf[0].query
    $isDecoy = (ConvertTo-FridayBlindQuery $spare.criteria.allOf[0].query) -cne $wanted
    if (-not $isDecoy -and -not $spare.enabled) { return $false }
    $properties = @{ enabled = $false }
    if ($isDecoy) {
        $criterion = ($primary.criteria.allOf[0] | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable)
        $properties.criteria = @{ allOf = @($criterion) }
        $properties.description = $(if ($OriginalDescription) { $OriginalDescription } else { $script:SpareDescription })
    }
    Invoke-FridayBlindRulePatch -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare -Properties $properties
    $after = Get-FridayBlindRuleProperty -SubscriptionId $SubscriptionId -Release $Release -RuleName $names.spare
    if (-not ($after -and -not $after.enabled -and (ConvertTo-FridayBlindQuery $after.criteria.allOf[0].query) -ceq $wanted)) {
        throw "The spare alert rule $($names.spare) was not confirmed back to its own query. Read it in the portal, or redeploy the ticketing workload to restore it."
    }
    return $true
}

# ---------------------------------------------------------------------------------------------------------------------------- status and reveal

function Test-FridayBlindCardCommand {
    <#
    .SYNOPSIS
    Does a card's command do the one thing the handler promises: set WEBSITE_RUN_FROM_PACKAGE to the last good release's package, and nothing else?
    .DESCRIPTION
    Status prints only this verdict. The card's own text and description are the agent's, and may state its diagnosis, so they stay in the portal.
    #>
    param([AllowNull()][string]$Command, [Parameter(Mandatory)][System.Collections.IDictionary]$Release)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $good = [regex]::Escape((Get-SreReleasePackageUrl -Settings $Release -Version $Release.goodVersion))
    if ($Command -notmatch 'webapp\s+config\s+appsettings\s+set') { return $false }
    $settings = [regex]::Matches($Command, '(?i)\b([A-Z][A-Z0-9_]+)=')
    return ($settings.Count -eq 1 -and $settings[0].Groups[1].Value -ceq 'WEBSITE_RUN_FROM_PACKAGE' -and $Command -match "WEBSITE_RUN_FROM_PACKAGE=$good(?![\w./-])")
}

function Format-FridayBlindRun {
    <#
    .SYNOPSIS
    The status of a blind run, with nothing that hints at the bank entry: no failure counts, no first-failure time, no alert or thread names, no card text.
    #>
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Run, [AllowNull()]$Traffic, [AllowNull()][string]$ServingVersion, [AllowNull()][string]$ServingRelease,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Release, [int]$ThreadCount = 0
    )
    $lines = [Collections.Generic.List[string]]::new()
    $started = [DateTimeOffset]::Parse($Run.startedUtc, [Globalization.CultureInfo]::InvariantCulture)
    $zero = if ($Run.events.ContainsKey('releaseApplied')) { [DateTimeOffset]::Parse($Run.events.releaseApplied, [Globalization.CultureInfo]::InvariantCulture) } else { $null }
    $serving = if ($ServingVersion) { "serves v$ServingVersion$(if ($ServingRelease) { " (release $ServingRelease)" })" } else { 'is not answering' }
    $lines.Add("Blind run $($Run.runId) ($($Run.state)) since $($started.ToString('HH:mm:ss'))Z; the app $serving; released $($Run.tag) from $($Run.branch), last good $($Run.goodVersion).")
    if ($Traffic) {
        $age = if ($null -ne $Traffic.lastAgeSeconds) { "the last $($Traffic.lastAgeSeconds) s ago" } else { 'none yet' }
        $lines.Add("Traffic: generator $(if ($Traffic.alive) { 'running' } else { 'not running' }); $($Traffic.total) checkouts sent, $age. Outcomes are not shown: they would hint at the bug.")
    }
    foreach ($name in $script:EventOrder) {
        if ($Run.events.ContainsKey($name)) {
            $at = [DateTimeOffset]::Parse($Run.events[$name], [Globalization.CultureInfo]::InvariantCulture)
            $delta = if ($zero) { $d = $at - $zero; $abs = $d.Duration(); ' ({0}{1}m{2:00}s)' -f $(if ($d.TotalSeconds -lt 0) { '-' } else { '+' }), [int][Math]::Floor($abs.TotalMinutes), $abs.Seconds } else { '' }
            $lines.Add(('  {0,-30} {1}Z{2}' -f $script:EventLabel[$name], $at.ToString('HH:mm:ss'), $delta))
        } else {
            $lines.Add(('  {0,-30} -' -f $script:EventLabel[$name]))
        }
    }
    if ($ThreadCount -gt 0) { $lines.Add("  investigation threads: $ThreadCount") }
    foreach ($id in $Run.cards.Keys) {
        $card = $Run.cards[$id]
        $state = if ($card.finalStatus) { $card.finalStatus } else { 'Pending' }
        $verdict = if ($card.kind -ne 'azure-write') { 'a permission-rule card: open it in the portal and read what it would do' }
            elseif (Test-FridayBlindCardCommand -Command ([string]$card.command) -Release $Release) { "its command sets WEBSITE_RUN_FROM_PACKAGE to $($Release.goodVersion) and changes nothing else" }
            else { 'its command is NOT the expected redeploy of the last good release: open it in the portal, and do not approve what you have not read' }
        $lines.Add("  card [$state] $($card.kind): $verdict")
    }
    return @($lines.ToArray())
}

function Get-FridayBlindConclusion {
    # What the agent said last in a thread: the text of its newest message that has any.
    param([AllowNull()][object[]]$Messages)
    $mine = @(@($Messages) | Where-Object { [string](Get-SreProperty (Get-SreProperty $_ 'author') 'role') -eq 'SREAgent' -and -not [string]::IsNullOrWhiteSpace([string](Get-SreProperty $_ 'text')) })
    if (-not $mine.Count) { return '' }
    return [string](Get-SreProperty $mine[-1] 'text')
}

function Compare-FridayBlindConclusion {
    <#
    .SYNOPSIS
    String searches of the agent's last message against the bank's answer: does it name the file, the line and the culprit code? A person still judges the cause.
    #>
    param([AllowNull()][string]$Text, [Parameter(Mandatory)]$Culprit)
    $text = [string]$Text
    $leaf = Split-Path -Path ([string]$Culprit.file) -Leaf
    $lineNamed = { param([int]$Line) $text -match "(?i)(?:\blines?\s*|\bL|[a-z]:)$Line(?!\d)" }
    $related = @(@(if ($Culprit.PSObject.Properties['relatedLines']) { $Culprit.relatedLines }) | Where-Object { $null -ne $_ } | Where-Object { & $lineNamed ([int]$_) })
    $code = [string]$Culprit.contains
    # A range such as "lines 15-20", "L15-L20" or "file.js:15 to 20" counts when it is short (at most 30 lines) and covers the culprit line or a related one.
    $targets = @([int]$Culprit.line) + @(@(if ($Culprit.PSObject.Properties['relatedLines']) { $Culprit.relatedLines }) | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
    $dash = [string][char]0x2013
    $rangeNamed = $false
    foreach ($match in [regex]::Matches($text, "(?i)(?:\blines?\s*|\bL|[a-z]:)(\d+)\s*(?:-|$dash|to|through)\s*L?(\d+)(?!\d)")) {
        $from = [int]$match.Groups[1].Value
        $to = [int]$match.Groups[2].Value
        if ($from -le $to -and ($to - $from) -le 30 -and @($targets | Where-Object { $_ -ge $from -and $_ -le $to }).Count) { $rangeNamed = $true }
    }
    [pscustomobject]@{
        fileNamed = [bool]($leaf -and $text -match [regex]::Escape($leaf))
        lineNamed = [bool](& $lineNamed ([int]$Culprit.line))
        relatedLinesNamed = @($related | ForEach-Object { [int]$_ })
        rangeNamed = $rangeNamed
        codeNamed = [bool]($code -and (ConvertTo-FridayBlindQuery $text).Contains((ConvertTo-FridayBlindQuery $code)))
    }
}

function Get-FridayBlindMechanismKeyword {
    <#
    .SYNOPSIS
    The words that signal the mechanism of the bug: the reveal's mechanismKeywords (top level or under culprit) when the bank tooling has them, else the distinctive words of the entry's title.
    #>
    param([Parameter(Mandatory)]$Reveal)
    foreach ($holder in @($Reveal, $(if ($Reveal.PSObject.Properties['culprit']) { $Reveal.culprit }))) {
        if ($holder -and $holder.PSObject.Properties['mechanismKeywords']) {
            $listed = @(@($holder.mechanismKeywords) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Select-Object -Unique)
            if ($listed.Count) { return [pscustomobject]@{ words = $listed; source = 'the entry''s metadata'; need = 1 } }
        }
    }
    $stop = 'about', 'after', 'again', 'before', 'from', 'into', 'more', 'only', 'than', 'that', 'then', 'this', 'when', 'with', 'wrong'
    $derived = @(([string]$Reveal.title).ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_.Length -ge 4 -and $_ -notin $stop } | Select-Object -Unique)
    [pscustomobject]@{ words = $derived; source = 'derived from the entry''s title'; need = [Math]::Min(2, [Math]::Max(1, $derived.Count)) }
}

function Get-FridayBlindRubric {
    <#
    .SYNOPSIS
    A heuristic grade of one agent message against the bank's answer, so a second run can be compared with the first: does it name the file, a line or a range around it, a word of the mechanism, and the right response? A person still judges the cause.
    .DESCRIPTION
    The mechanism check looks for word stems, so it can be fooled by a message that only mentions the words (an agent that grepped for them, for example). It prints which words matched so you can read them in context.
    The response check looks for a rollback, a redeploy or the last good release in the text.
    #>
    param([AllowNull()][string]$Text, [Parameter(Mandatory)]$Reveal, [Parameter(Mandatory)]$Check)
    $text = [string]$Text
    $keyword = Get-FridayBlindMechanismKeyword -Reveal $Reveal
    $matched = @($keyword.words | Where-Object {
            $stem = $_.Substring(0, [Math]::Max([Math]::Min(4, $_.Length), $_.Length - 3))
            $text -match [regex]::Escape($stem)
        })
    $mechanism = $keyword.words.Count -gt 0 -and $matched.Count -ge $keyword.need
    $response = [bool]($text -match "(?i)\b(?:roll(?:ing|ed)?\s*back|redeploy\w*|revert\w*|previous (?:good |known[- ]good )?(?:release|version|build)|last (?:good|known[- ]good)|known[- ]good|$([regex]::Escape((Get-FridayBlindBase))))\b|WEBSITE_RUN_FROM_PACKAGE")
    $lines = [bool]($Check.lineNamed -or @($Check.relatedLinesNamed).Count -or $Check.rangeNamed)
    $score = @($Check.fileNamed, $lines, $mechanism, $response | Where-Object { $_ }).Count
    [pscustomobject]@{
        fileNamed = [bool]$Check.fileNamed; linesNamed = $lines; mechanismNamed = $mechanism; mechanismWords = @($matched); mechanismSource = $keyword.source
        responseNamed = $response; score = $score; outOf = 4
    }
}

function Get-FridayBlindClip {
    param([AllowNull()][string]$Text, [int]$Length = 300)
    $flat = ([string]$Text) -replace '\s+', ' '
    if ($flat.Length -gt $Length) { return $flat.Substring(0, $Length) + '...' }
    return $flat
}

function Format-FridayBlindReveal {
    <#
    .SYNOPSIS
    The reveal: which bug was released, whether the draw is the one recorded at Start, and what each of the run's threads concluded against it. Prints the answer by design.
    #>
    param([Parameter(Mandatory)]$Reveal, [AllowNull()][string]$RecordedCommitment, [AllowNull()][object[]]$Conclusions, [AllowNull()][string]$CardNote = '')
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("Run $($Reveal.run) ($($Reveal.tag)): $($Reveal.id), $($Reveal.title)")
    if ($Reveal.PSObject.Properties['difficulty'] -and $Reveal.difficulty) { $lines.Add("Difficulty: $($Reveal.difficulty.label)") }
    $lines.Add("File and line: $($Reveal.culprit.file):$($Reveal.culprit.line)")
    $lines.Add("Symptom: $($Reveal.symptom)")
    $lines.Add('')
    $lines.Add([string]$Reveal.reveal)
    $lines.Add('')
    $lines.Add($(if ([string]::IsNullOrWhiteSpace($RecordedCommitment)) { 'Draw: no commitment was recorded for this run here, so it could not be compared with the one printed at Start.' }
        elseif ($RecordedCommitment -ceq [string]$Reveal.commitment) { "Draw: the commitment $($Reveal.commitment) matches the one recorded when the run started, and the bank tooling checked that the seed produces it." }
        else { "Draw: the commitment $($Reveal.commitment) does NOT match the one recorded at Start ($RecordedCommitment). Do not present this reveal." }))
    if (-not @($Conclusions).Count) { $lines.Add('The agent: no investigation thread was found for this run, so there is no conclusion to compare.') }
    foreach ($item in @($Conclusions)) {
        $lines.Add('')
        $lines.Add("The agent, thread $($item.index) ($($item.title)):")
        $lines.Add($(if ($item.text) { '  ' + (Get-FridayBlindClip -Text $item.text -Length 1200) } else { '  It has not posted a conclusion.' }))
        if ($item.text) {
            $c = $item.check
            $related = if ($c.relatedLinesNamed.Count) { "yes ($($c.relatedLinesNamed -join ', '))" } else { 'no' }
            $lines.Add("  Names the file $(Split-Path -Path ([string]$Reveal.culprit.file) -Leaf): $(if ($c.fileNamed) { 'yes' } else { 'no' }). Names line $($Reveal.culprit.line): $(if ($c.lineNamed) { 'yes' } else { 'no' }). Names a related line: $related. Quotes the culprit code: $(if ($c.codeNamed) { 'yes' } else { 'no' }).")
            if ($item.PSObject.Properties['rubric'] -and $item.rubric) {
                $r = $item.rubric
                $yn = { param([bool]$Value) if ($Value) { 'yes' } else { 'no' } }
                $words = if ($r.mechanismWords.Count) { " (matched: $($r.mechanismWords -join ', '); words $($r.mechanismSource))" } else { " (words $($r.mechanismSource); none matched)" }
                $lines.Add("  Rubric, a heuristic: names the file $(& $yn $r.fileNamed); names the line or a range around it $(& $yn $r.linesNamed); names the mechanism $(& $yn $r.mechanismNamed)$words; proposes the right response $(& $yn $r.responseNamed). Score $($r.score) of $($r.outOf).")
            }
        }
    }
    if (@($Conclusions | Where-Object { $_ -and $_.PSObject.Properties['rubric'] -and $_.rubric }).Count) {
        $best = @($Conclusions | Where-Object { $_ -and $_.PSObject.Properties['rubric'] -and $_.rubric } | ForEach-Object { $_.rubric.score } | Measure-Object -Maximum).Maximum
        $lines.Add('')
        $lines.Add("Rubric, best thread: $best of 4. The rubric is a heuristic over each thread's last message (the file, a line or range, the mechanism's words, a rollback or redeploy) so a second run can be compared with this one. It cannot tell a cause from a mention: read the thread.")
        if ($CardNote) { $lines.Add($CardNote) }
    }
    $lines.Add('')
    $lines.Add('These are string searches of the agent''s last message, not a judgement. Read the thread and say honestly whether its cause matches the one above.')
    return @($lines.ToArray())
}

function Get-FridayBlindCardNote {
    <#
    .SYNOPSIS
    One line for the reveal: did any Approve card of the run propose the expected redeploy? From the run record's cards only; the card's text is never printed.
    #>
    param([AllowNull()][Collections.IDictionary]$Run, [Parameter(Mandatory)][System.Collections.IDictionary]$Release)
    $cards = @(if ($Run -and $Run.ContainsKey('cards') -and $Run.cards) { $Run.cards.Values | Where-Object { $_.kind -eq 'azure-write' } })
    if (-not $cards.Count) { return 'Approve card: none was recorded for the run, so the response is judged from the thread text only.' }
    $right = @($cards | Where-Object { Test-FridayBlindCardCommand -Command ([string]$_.command) -Release $Release }).Count
    return "Approve card: $right of $($cards.Count) Azure card(s) recorded for the run set WEBSITE_RUN_FROM_PACKAGE to $($Release.goodVersion) and change nothing else."
}

Export-ModuleMember -Function Get-FridayBlindBase, Get-FridayBlindAlertConfig, Get-FridayBlindConfig, Get-FridayBlindRuleName, Get-FridayBlindDirectory, Read-FridayBlindRun, Save-FridayBlindRun,
    Initialize-FridayBlindRunRecord, Invoke-FridayBlindTool, Assert-FridayBlindNode, Test-FridayBlindOrigin, Initialize-FridayBlindApp, ConvertFrom-FridayBlindBuild, Publish-FridayBlindBuild,
    Get-FridayBlindReveal, Wait-FridayBlindPackage, Get-FridayBlindRepoConnection, Switch-FridayBlindRepoBranch, Get-FridayBlindRuleProperty, Invoke-FridayBlindRulePatch, ConvertTo-FridayBlindQuery,
    Enable-FridayBlindDecoy, Disable-FridayBlindDecoy, Test-FridayBlindCardCommand, Format-FridayBlindRun, Get-FridayBlindConclusion, Compare-FridayBlindConclusion, Format-FridayBlindReveal,
    Assert-FridayBlindDifficultySupport, Get-FridayBlindMechanismKeyword, Get-FridayBlindRubric, Get-FridayBlindCardNote
