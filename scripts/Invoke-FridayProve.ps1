#Requires -Version 7.4
<#
.SYNOPSIS
    The Friday release, prove depth: check that Copilot's permanent fix works (its regression test fails on the bad build and passes on the fix), write the evidence, and promote the fix release.

.DESCRIPTION
    Status    Read-only. Shows whether Copilot has opened a pull request for the agent's issue, whether it carries a regression test and what CI says.
              With -Wait it keeps polling. Use it while you wait for Copilot.
    Check     The prove step. Takes the pull request number, runs the app repository's own proof (node app/scripts/bank.mjs compare) on the bad build and on
              the pull request, reads the pull request's CI with gh, and prints a plain table: the test is in the pull request, it fails on the bad build,
              it passes on the fix, CI is green. Records the result in .local\friday-prove\check.json. Exit code 0 only when every row passes.
    Evidence  Writes .local\prove-evidence.md: a one-page summary you can show the room (the incident, what the agent concluded, the pull request, the
              regression test, fail then pass, CI). It reads the last Check, the Friday release run record and, with -IssueNumber, the agent's issue.
    Promote   Puts the fix release in service. It refuses unless the last Check passed for this pull request and is still true, a person has merged the
              pull request, and you give -ConfirmPromotion (-WhatIf previews without it). It never merges anything. On the Bank lane it tags the fix with
              publish-fix; on the Rollback lane the fix tag must already exist (you create it). -Scope Release (the default) tags where it can and waits for the
              release package; -Scope App points the web app at it with your own credentials, the same change the agent's second Review card proposes, and
              -Scope Both does both. Use the agent's card or -Scope App, never both.

    Lanes: Rollback (the default) proves a fix for the release the Friday release scenario already breaks (release.badVersion, v1.3.0). Bank proves a fix for a
    blind bank run (-BankRun N: bad build v2.N.0, fix release v2.N.1). The only GitHub access here is read-only gh and the one publish-fix push; no merge, comment or edit.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Status', 'Check', 'Evidence', 'Promote')]
    [string]$Action,

    # Needed only by Promote, which reads and changes the web app.
    [string]$SubscriptionId = '',
    [string]$TenantId = '',

    [string]$SkinPath = '',

    [ValidateSet('Rollback', 'Bank')]
    [string]$Lane = 'Rollback',

    [ValidateRange(0, 100000)]
    [int]$BankRun = 0,

    [ValidateRange(0, 10000000)]
    [int]$PullRequest = 0,

    [ValidateRange(0, 10000000)]
    [int]$IssueNumber = 0,

    # Your local clone of the app repository (the one you publish releases from), with npm ci --ignore-scripts run in its app folder.
    [string]$AppClone = '',

    [string]$FixVersion = '',

    [ValidateSet('Release', 'App', 'Both')]
    [string]$Scope = 'Release',

    [switch]$ConfirmPromotion,

    [switch]$Wait,

    [ValidateRange(1, 120)]
    [int]$TimeoutMinutes = 15,

    # Evidence: a Friday release run record to read instead of the newest one in .local\friday-release.
    [string]$RunRecord = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib/SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/SreFridayRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/SreFridayProve.psm1') -Force

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
if (-not (Test-SreReleaseScenario -Skin $skin)) { throw 'This skin does not require T12. See docs/friday-prove.md.' }
if ((Get-SreSkinFridayDepth -Skin $skin) -cne 'prove') { throw 'This skin does not set sre.fridayDepth to prove. See docs/friday-prove.md.' }
$repository = [string](Get-DemoSkinValue -Skin $skin -Path 'release.appRepository' -Default '')
$goodVersion = [string](Get-DemoSkinValue -Skin $skin -Path 'release.goodVersion' -Default '')
$badVersion = [string](Get-DemoSkinValue -Skin $skin -Path 'release.badVersion' -Default '')
$laneInfo = Get-FridayProveLane -Lane $Lane -BankRun $BankRun -BadVersion $badVersion -FixVersion $FixVersion

function Assert-Given([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

# One line per string, on the information stream so a caller can capture it and the console still shows it.
function Write-Line([string[]]$Text = @('')) { foreach ($line in $Text) { Write-Information $line -InformationAction Continue } }

switch ($Action) {
    'Status' {
        Assert-Given ($PullRequest -gt 0 -or $IssueNumber -gt 0) 'Status needs -IssueNumber (the agent''s issue) or -PullRequest.'
        $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
        do {
            $number = $PullRequest
            if (-not $number) {
                $issue = Get-FridayProveIssue -Repository $repository -Number $IssueNumber
                if ($issue.pullRequests.Count) { $number = [int]$issue.pullRequests[0] }
            }
            $ready = $false
            if ($number) {
                $pr = Get-FridayProvePullRequest -Repository $repository -Number $number
                $files = Get-FridayProveTestFile -Files $pr.files
                Write-Line ("{0}Z  pull request #{1} is {2}{3}, base {4}" -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $pr.number, $pr.state.ToLowerInvariant(), $(if ($pr.isDraft) { ' (draft)' } else { '' }), $pr.baseRefName)
                Write-Line ("  regression test: {0}" -f $(if ($files.regression.Count) { $files.regression -join ', ' } else { 'none yet' }))
                Write-Line ("  CI: {0} ({1} passed, {2} failing, {3} pending, {4} waiting for approval)" -f $pr.ci.state, $pr.ci.passed.Count, $pr.ci.failing.Count, $pr.ci.pending.Count, $pr.ci.approval.Count)
                $ready = ($files.regression.Count -gt 0 -and $pr.ci.state -notin 'pending')
                if ($pr.ci.state -in 'approval', 'none') { Write-Line '  GitHub may be holding the workflows until you click Approve and run workflows on the pull request.' }
            } else {
                Write-Line ("{0}Z  Copilot has not opened a pull request for issue #{1} yet. Its first draft usually appears within seconds and finishes in 3 to 5 minutes; give it up to about 10 before you worry." -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $IssueNumber)
            }
            if (-not $Wait -or $ready -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 20
        } while ($true)
        if ($number -and $ready) { Write-Line "Next: Invoke-FridayProve.ps1 -Action Check -PullRequest $number -AppClone <your clone>." }
        elseif ($Wait) { Write-Warning "Not ready after $TimeoutMinutes min. Open the pull request in GitHub and see what Copilot is doing." }
    }
    'Check' {
        Assert-Given ($PullRequest -gt 0) 'Check needs -PullRequest, the number of Copilot''s pull request.'
        Assert-Given ($AppClone -ne '') 'Check needs -AppClone, your local clone of the app repository.'
        $origin = Assert-FridayProveClone -AppClone $AppClone -Repository $repository
        $pr = Get-FridayProvePullRequest -Repository $repository -Number $PullRequest
        $files = Get-FridayProveTestFile -Files $pr.files
        $compare = $null
        $skipped = ''
        if ($pr.state -eq 'CLOSED') { $skipped = 'the pull request is closed' }
        elseif (-not $files.regression.Count) { $skipped = 'there is no regression test to run' }
        else {
            Write-Line "Running the app repository's proof on $($laneInfo.bad) and on pull request #$PullRequest (a minute or two)..."
            $compare = Invoke-FridayProveCompare -AppClone $AppClone -Bad $laneInfo.bad -Fix "refs/pull/$PullRequest/head" -Remote $origin
        }
        $verdict = Get-FridayProveVerdict -Lane $laneInfo -PullRequest $pr -Compare $compare -CompareSkipped $skipped
        $record = [ordered]@{
            schema = 1; utc = [DateTimeOffset]::UtcNow.ToString('o'); lane = $laneInfo.lane; bankRun = $laneInfo.bankRun; bad = $laneInfo.bad
            repository = $repository; pullRequest = $pr.number; headSha = $pr.headSha; baseBranch = $laneInfo.baseBranch
            passed = [bool]$verdict.passed; rows = @($verdict.rows); compare = $compare; testFiles = @($files.regression)
            ci = [ordered]@{ state = $pr.ci.state; total = $pr.ci.total; passed = @($pr.ci.passed); failing = @($pr.ci.failing); pending = @($pr.ci.pending); approval = @($pr.ci.approval) }
            pr = [ordered]@{ number = $pr.number; title = $pr.title; url = $pr.url; state = $pr.state; isDraft = $pr.isDraft; baseRefName = $pr.baseRefName; createdAt = $pr.createdAt; mergedAt = $pr.mergedAt }
        }
        $null = Save-FridayProveCheck -RepoRoot $repoRoot -Record $record
        Write-Line ''
        Write-Line "The proof for pull request #$PullRequest ($($laneInfo.lane) lane, bad build $($laneInfo.bad)):"
        Write-Line (Format-FridayProveTable -Verdict $verdict)
        if ($verdict.passed) { Write-Line 'Next: Invoke-FridayProve.ps1 -Action Evidence, show the room, then merge the pull request yourself in GitHub.' }
        else { $global:LASTEXITCODE = 1; exit 1 }
    }
    'Evidence' {
        $check = Read-FridayProveCheck -RepoRoot $repoRoot
        if (-not $check) { throw 'There is no proof record. Run -Action Check first.' }
        if ($PullRequest -and [int]$check['pullRequest'] -ne $PullRequest) { throw "The last Check was for pull request #$($check['pullRequest']), not #$PullRequest. Run -Action Check for #$PullRequest." }
        $run = $null
        $path = $RunRecord
        $directory = Join-Path $repoRoot '.local/friday-release'
        if (-not $path -and (Test-Path -LiteralPath $directory -PathType Container)) {
            $current = Join-Path $directory 'current.json'
            $path = if (Test-Path -LiteralPath $current -PathType Leaf) { $current } else { [string](Get-ChildItem -LiteralPath $directory -Filter 'run-*.json' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1 -ExpandProperty FullName) }
        }
        $traffic = $null
        if ($path) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "The run record '$path' does not exist." }
            $run = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 20
            foreach ($name in @($run['events'].Keys)) { $run['events'][$name] = ConvertTo-FridayUtc $run['events'][$name] }
            if ($run['trafficLog'] -and (Test-Path -LiteralPath $run['trafficLog'] -PathType Leaf) -and $run['events'].Contains('releaseApplied')) {
                $traffic = Read-FridayTraffic -LogPath $run['trafficLog'] -Since $run['events']['releaseApplied']
            }
        } else { Write-Warning 'No Friday release run record was found, so the evidence has no incident timeline.' }
        $issue = $null
        if ($IssueNumber) { $issue = Get-FridayProveIssue -Repository $repository -Number $IssueNumber }
        $text = Format-FridayProveEvidence -Check $check -Run $run -Traffic $traffic -Issue $issue -Repository $repository -GeneratedUtc ([DateTimeOffset]::UtcNow.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) + 'Z')
        $target = Join-Path (Join-Path $repoRoot '.local') 'prove-evidence.md'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force -WhatIf:$false
        # Local, ignored by git and written whatever -WhatIf says, like the run record.
        [IO.File]::WriteAllText($target, $text, [Text.UTF8Encoding]::new($false))
        Write-Line "Wrote $target ($(if ($check['passed']) { 'PROVEN' } else { 'NOT PROVEN YET' }))."
        if ($issue -and $issue.hadFooter) { Write-Warning 'The agent''s issue still carries the platform footer with a link that holds your subscription ID. Edit it out in GitHub before you share the issue.' }
    }
    'Promote' {
        Assert-Given ($PullRequest -gt 0) 'Promote needs -PullRequest, the pull request whose fix you are releasing.'
        Assert-Given ($AppClone -ne '') 'Promote needs -AppClone, your local clone of the app repository.'
        Assert-Given ($SubscriptionId -ne '' -and $TenantId -ne '') 'Promote needs -SubscriptionId and -TenantId.'
        $preview = [bool]$WhatIfPreference
        $origin = Assert-FridayProveClone -AppClone $AppClone -Repository $repository
        Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
        $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $SubscriptionId
        $check = Read-FridayProveCheck -RepoRoot $repoRoot
        $live = Get-FridayProvePullRequest -Repository $repository -Number $PullRequest
        $problems = @(Get-FridayPromotionProblem -Check $check -Lane $laneInfo -PullRequestNumber $PullRequest -PullRequest $live -GoodVersion $goodVersion -Confirmed:$ConfirmPromotion -Preview:$preview)
        if ($problems.Count) { throw ("Refused. Nothing was changed:`n  - " + ($problems -join "`n  - ")) }
        $tag = $laneInfo.fixTag
        Write-Line "Promotion plan ($($laneInfo.lane) lane): fix release $tag from pull request #$PullRequest (merged), scope $Scope."
        $record = [ordered]@{ utc = [DateTimeOffset]::UtcNow.ToString('o'); lane = $laneInfo.lane; pullRequest = $PullRequest; fixTag = $tag; scope = $Scope; preview = $preview; steps = @() }
        try {
            $state = Get-FridayProveFixRelease -AppClone $AppClone -Remote $origin -Tag $tag -MergeCommit $live.mergeCommit
            if ($Scope -in 'Release', 'Both') {
                if (-not $state.exists) {
                    if ($laneInfo.lane -eq 'Bank') {
                        $dry = -not $PSCmdlet.ShouldProcess("$repository $($laneInfo.baseBranch)", "Tag the fix release $tag with publish-fix (pushes the branch and the tag)")
                        $arguments = @('scripts/bank.mjs', 'publish-fix', '--run', [string]$laneInfo.bankRun, '--remote', $origin, '--json') + $(if ($dry) { @('--dry-run') } else { @() })
                        $result = Invoke-FridayProveTool -Tool node -Arguments $arguments -WorkingDirectory (Join-Path $AppClone 'app')
                        if ($result.exitCode -ne 0) { throw "publish-fix failed: $(Protect-FridayProveText ($result.error + ' ' + $result.output))" }
                        Write-Line $(if ($dry) { "Preview: publish-fix would tag $tag on $($laneInfo.baseBranch). Nothing was pushed." } else { "Tagged $tag on $($laneInfo.baseBranch)." })
                        $record.steps += $(if ($dry) { 'publish-fix dry run' } else { "tagged $tag" })
                        if (-not $dry) { $state = Get-FridayProveFixRelease -AppClone $AppClone -Remote $origin -Tag $tag -MergeCommit $live.mergeCommit }
                    } else {
                        throw ("The fix release $tag does not exist yet. Nothing was changed. On the Rollback lane you create it, because it is a commit to your default branch:`n" +
                            "  1. In your clone: git checkout $($live.baseRefName); git pull`n" +
                            "  2. Set the version in app/package.json to $($tag.TrimStart('v')), commit it, then git tag $tag`n" +
                            "  3. git push origin $($live.baseRefName) $tag  (the release workflow refuses a tag that does not match package.json)`n" +
                            '  Then run Promote again.')
                    }
                } else { Write-Line "The fix release $tag already exists on the remote; not tagging again." }
                if ($state.exists -and $state.containsMerge -eq $false) { throw "The fix release $tag does not contain the merged fix (merge commit $($live.mergeCommit.Substring(0, [Math]::Min(7, $live.mergeCommit.Length)))). Nothing was changed. Tag the commit that includes the merge." }
                $available = if ($preview) { (Test-SreReleasePackage -Url (Get-SreReleasePackageUrl -Settings $release -Version $tag)).ok } else { Wait-FridayProvePackage -Settings $release -Tag $tag -TimeoutMinutes $TimeoutMinutes }
                if (-not $available -and -not $preview) { throw "The release package for $tag did not download within $TimeoutMinutes min. The release workflow may still be running or may have failed: check the app repository's Actions tab, then run Promote again." }
                Write-Line $(if ($available) { "The release package for $tag downloads." } else { "Preview: the release package for $tag is not published yet (the release workflow publishes it after the tag)." })
                $record.steps += "package $tag $(if ($available) { 'available' } else { 'not yet available' })"
            }
            if ($Scope -in 'App', 'Both') {
                if (-not $preview -and -not $state.exists) { throw "The fix release $tag does not exist, so the app cannot run it. Nothing was changed." }
                $configured = Get-FridayPackageVersion -SubscriptionId $SubscriptionId -Settings $release
                $record.previousVersion = $configured
                if ($configured -ceq $tag) { Write-Line "The app is already configured for $tag." }
                elseif ($PSCmdlet.ShouldProcess($release.appName, "Point WEBSITE_RUN_FROM_PACKAGE at $tag (was $(if ($configured) { $configured } else { 'unknown' })); the app restarts")) {
                    Set-FridayPackage -SubscriptionId $SubscriptionId -Settings $release -Version $tag
                    $record.steps += "app set to $tag"
                    $hostName = Get-SreReleaseAppHost -SubscriptionId $SubscriptionId -Settings $release
                    $null = Wait-SreReleaseHealthy -HostName $hostName -Version $tag -TimeoutSeconds 600
                    Write-Line "The app serves $tag."
                    $record.steps += "healthy on $tag"
                }
            } else {
                Write-Line "Next: tell the agent the fix is merged and released as $tag and that the evidence passed, then click Approve on its second card (the settings change to $tag). Or run Promote with -Scope App to do the same change yourself. Do not do both."
            }
        } catch {
            $record.error = $_.Exception.Message
            throw
        } finally {
            if (-not $preview) {
                $target = Join-Path (Get-FridayProveDirectory -RepoRoot $repoRoot) "promotion-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))-$([guid]::NewGuid().ToString('N').Substring(0, 8)).json"
                [IO.File]::WriteAllText($target, ($record | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
                Write-Line "Recorded the promotion in $target."
            }
        }
    }
}
