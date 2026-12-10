#Requires -Version 7.4
<#
.SYNOPSIS
    The Friday release, prove depth: hand the agent's issue to Copilot on the faulty code, check that Copilot's permanent fix works (its regression test fails on the bad build and passes on the fix), write the evidence, and promote the fix release.

.DESCRIPTION
    Prepare   RollbackFix lane, once per round. Creates the base branch prove-base/<round> in your app repository at the bad release's commit, so Copilot has the
              faulty code to fix (the default branch already holds the fix). One new branch: no force, no tag, never the default branch. Needs -ConfirmGitHubWrite (-WhatIf previews).
    Assign    Assigns the agent's issue to the Copilot coding agent through the issues API, with the lane's base branch set (agent_assignment.base_branch), because the
              agent's own tool cannot set one. The agent files the issue unassigned; this is the presenter step that starts Copilot. Refuses if Copilot is already on
              the issue. Needs -ConfirmGitHubWrite (-WhatIf previews). It writes nothing else.
    Status    Read-only. Shows whether Copilot has opened a pull request for the agent's issue, whether it carries a regression test and what CI says.
              With -Wait it keeps polling. Use it while you wait for Copilot.
    Check     The prove step. Takes the pull request number, runs the app repository's own proof (node app/scripts/bank.mjs compare) on the bad build and on
              the pull request, reads the pull request's CI with gh, and prints a plain table: the test is in the pull request, it fails on the bad build,
              it passes on the fix, CI is green. Records the result in .local\friday-prove\check.json. Exit code 0 only when every row passes.
              It also reads the pull request's diff and, when a changed application file removes a throw or adds a bare return, prints REVIEW THIS FIX BEFORE YOU MERGE
              with the lines (a heuristic that never changes the result: a fix that fails open can still pass its own test).
    Evidence  Writes .local\prove-evidence.md: a one-page summary you can show the room (the incident, what the agent concluded, the pull request, the
              regression test, fail then pass, CI, and a Review section with the warning on top when the review flagged the change). It reads the last Check,
              the Friday release run record and, with -IssueNumber, the agent's issue.
    Promote   Puts the fix release in service. It refuses unless the last Check passed for this pull request and is still true, a person has merged the
              pull request, and you give -ConfirmPromotion (-WhatIf previews without it). It never merges anything. On the Bank lane it tags the fix with
              publish-fix; on the Rollback lane the fix tag must already exist (you create it). -Scope Release (the default) tags where it can and waits for the
              release package; -Scope App points the web app at it with your own credentials, the same change the agent's second Review card proposes, and
              -Scope Both does both. Use the agent's card or -Scope App, never both.

    Lanes: RollbackFix (the default) proves a real code fix for the release the Friday release scenario already breaks (release.badVersion, v1.3.0): Copilot works on
    prove-base/<round> and the fix release is tagged from it with bank.mjs release. Rollback is the earlier lane: the pull request targets the default branch, which
    already holds the fix, so it can only carry a test. Bank proves a fix for a blind bank run (-BankRun N: bad build v2.N.0, fix release v2.N.1).
    Prepare and Promote run git and node, and tagging needs a git identity. If none is configured, they use your git configuration or else a placeholder
    noreply identity through GIT_* variables for that run only, say which, and never write a git configuration.
    GitHub writes here are only Prepare (one new branch), Assign (one assignment) and the git push that tags the fix release; no merge, comment or edit.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Status', 'Check', 'Evidence', 'Promote', 'Prepare', 'Assign')]
    [string]$Action,

    # Needed only by Promote, which reads and changes the web app.
    [string]$SubscriptionId = '',
    [string]$TenantId = '',

    [string]$SkinPath = '',

    [ValidateSet('RollbackFix', 'Rollback', 'Bank')]
    [string]$Lane = 'RollbackFix',

    # RollbackFix: which base branch to use, prove-base/<round>. Use a new round for each run: a branch that already holds a merged fix cannot be reused.
    [ValidateRange(1, 999)]
    [int]$Round = 1,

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

    # Prepare and Assign write to GitHub (a branch, an assignment), so they need this unless you only preview with -WhatIf.
    [switch]$ConfirmGitHubWrite,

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
Import-Module (Join-Path $PSScriptRoot 'lib/SreFridayProveAssign.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/SreFridayProveReview.psm1') -Force

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
if (-not (Test-SreReleaseScenario -Skin $skin)) { throw 'This skin does not require T12. See docs/friday-prove.md.' }
if ((Get-SreSkinFridayDepth -Skin $skin) -cne 'prove') { throw 'This skin does not set sre.fridayDepth to prove. See docs/friday-prove.md.' }
$repository = [string](Get-DemoSkinValue -Skin $skin -Path 'release.appRepository' -Default '')
$goodVersion = [string](Get-DemoSkinValue -Skin $skin -Path 'release.goodVersion' -Default '')
$badVersion = [string](Get-DemoSkinValue -Skin $skin -Path 'release.badVersion' -Default '')
$laneInfo = Get-FridayProveLane -Lane $Lane -BankRun $BankRun -Round $Round -BadVersion $badVersion -FixVersion $FixVersion

function Assert-Given([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

# One line per string, on the information stream so a caller can capture it and the console still shows it.
function Write-Line([string[]]$Text = @('')) { foreach ($line in $Text) { Write-Information $line -InformationAction Continue } }

switch ($Action) {
    'Prepare' {
        Assert-Given ($laneInfo.lane -eq 'RollbackFix') 'Prepare is for the RollbackFix lane, which works on a base branch cut from the bad release. The Bank lane''s branch is made by bank.mjs publish, and the Rollback lane has none.'
        Assert-Given ($AppClone -ne '') 'Prepare needs -AppClone, your local clone of the app repository.'
        $preview = [bool]$WhatIfPreference
        Assert-Given ($preview -or $ConfirmGitHubWrite) 'Prepare creates one branch in your app repository. Add -ConfirmGitHubWrite, or -WhatIf to preview.'
        $origin = Assert-FridayProveClone -AppClone $AppClone -Repository $repository -RequireCommand @()
        $gitIdentity = Enter-FridayProveGitIdentity -AppClone $AppClone
        try {
            Write-Line (Format-FridayProveGitIdentityLine -State $gitIdentity)
            $created = Publish-FridayProveBaseBranch -AppClone $AppClone -Remote $origin -Branch $laneInfo.baseBranch -BadTag $laneInfo.bad -DryRun:($preview -or -not $PSCmdlet.ShouldProcess("$repository $($laneInfo.baseBranch)", "Create the base branch at $($laneInfo.bad) (a new branch only)"))
        } finally { Exit-FridayProveGitIdentity -State $gitIdentity }
        switch ($created.result) {
            'exists' { Write-Line "$($laneInfo.baseBranch) already exists in $repository and points at $($laneInfo.bad). Nothing was changed." }
            'preview' { Write-Line "Preview: would create $($laneInfo.baseBranch) in $repository at $($laneInfo.bad) ($($created.sha.Substring(0, [Math]::Min(7, $created.sha.Length)))). Nothing was pushed." }
            default { Write-Line "Created $($laneInfo.baseBranch) in $repository at $($laneInfo.bad)." }
        }
        Write-Line 'Next: ask the agent for the follow-up issue and leave it unassigned (see docs/friday-prove.md), then run -Action Assign.'
    }
    'Assign' {
        Assert-Given ($IssueNumber -gt 0) 'Assign needs -IssueNumber, the number of the agent''s issue.'
        Assert-Given ($AppClone -ne '' -or -not $laneInfo.baseBranch) 'Assign needs -AppClone, your local clone of the app repository, to read the base branch.'
        $preview = [bool]$WhatIfPreference
        $issue = Get-FridayProveIssue -Repository $repository -Number $IssueNumber
        $baseState = $null
        if ($laneInfo.baseBranch) {
            $origin = Assert-FridayProveClone -AppClone $AppClone -Repository $repository -RequireCommand @()
            $baseState = Get-FridayProveBaseState -AppClone $AppClone -Remote $origin -Branch $laneInfo.baseBranch -BadTag $laneInfo.bad
        }
        $assignable = @(Get-FridayProveAssignableActor -Repository $repository)
        $problems = @(Get-FridayProveAssignProblem -Lane $laneInfo -Issue $issue -BaseState $baseState -Assignable $assignable -Confirmed:$ConfirmGitHubWrite -Preview:$preview)
        if ($problems.Count) { throw ("Refused. Nothing was changed:`n  - " + ($problems -join "`n  - ")) }
        $body = Get-FridayProveAssignmentBody -Repository $repository -BaseBranch $laneInfo.baseBranch -Instructions (Get-FridayProveAssignInstructions -Lane $laneInfo)
        $branchText = if ($laneInfo.baseBranch) { "working from branch $($laneInfo.baseBranch)" } else { 'working from the default branch' }
        Write-Line "Assignment plan ($($laneInfo.lane) lane): assign Copilot to issue #$IssueNumber in $repository, $branchText."
        Write-Line ("  request: " + ($body | ConvertTo-Json -Depth 5 -Compress))
        if ($issue.hadFooter) { Write-Warning 'The issue still carries the platform footer, a link that holds your subscription ID, and Copilot will read it. Edit it out in GitHub now if you can; the first revision stays in the edit history until you delete it.' }
        if ($PSCmdlet.ShouldProcess("$repository issue #$IssueNumber", "Assign Copilot, $branchText")) {
            $assigned = Invoke-FridayProveAssign -Repository $repository -IssueNumber $IssueNumber -Body $body -RepoRoot $repoRoot
            $record = [ordered]@{ utc = [DateTimeOffset]::UtcNow.ToString('o'); repository = $repository; issue = $IssueNumber; lane = $laneInfo.lane; baseBranch = $laneInfo.baseBranch; assignees = @($assigned.assignees) }
            $null = Save-FridayProveAssignment -RepoRoot $repoRoot -Record $record
            if ($assigned.copilot) { Write-Line "Copilot is assigned to issue #$IssueNumber. Next: Invoke-FridayProve.ps1 -Action Status -IssueNumber $IssueNumber -Wait." }
            else { Write-Warning "GitHub answered, but its assignees ($($assigned.assignees -join ', ')) do not include Copilot. Read issue #$IssueNumber in GitHub and see whether Copilot started; do not assign twice." }
        } else {
            Write-Line 'Preview only: nothing was sent to GitHub.'
        }
    }
    'Status' {
        Assert-Given ($PullRequest -gt 0 -or $IssueNumber -gt 0) 'Status needs -IssueNumber (the agent''s issue) or -PullRequest.'
        $assignment = Read-FridayProveAssignment -RepoRoot $repoRoot
        $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
        do {
            $number = $PullRequest
            $issue = $null
            if (-not $number -and $IssueNumber) {
                $issue = Get-FridayProveIssue -Repository $repository -Number $IssueNumber
                if ($issue.pullRequests.Count) { $number = [int]$issue.pullRequests[0] }
                elseif ($laneInfo.baseBranch) {
                    $found = @(Find-FridayProvePullRequest -Repository $repository -IssueNumber $IssueNumber -BaseBranch $laneInfo.baseBranch)
                    if ($found.Count) { $number = $found[0] }
                }
            }
            $ready = $false
            if ($number) {
                $pr = Get-FridayProvePullRequest -Repository $repository -Number $number
                $files = Get-FridayProveTestFile -Files $pr.files
                $code = @(Get-FridayProveCodeFile -Files $pr.files)
                Write-Line ("{0}Z  pull request #{1} is {2}{3}, base {4}" -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $pr.number, $pr.state.ToLowerInvariant(), $(if ($pr.isDraft) { ' (draft)' } else { '' }), $pr.baseRefName)
                if ($laneInfo.baseBranch -and $pr.baseRefName -cne $laneInfo.baseBranch) { Write-Line "  base branch: expected $($laneInfo.baseBranch). Copilot did not work from the faulty code; Check will not pass." }
                if ($laneInfo.codeFix) { Write-Line ("  code change: {0}" -f $(if ($code.Count) { $code -join ', ' } else { 'none yet' })) }
                Write-Line ("  regression test: {0}" -f $(if ($files.regression.Count) { $files.regression -join ', ' } else { 'none yet' }))
                Write-Line ("  CI: {0} ({1} passed, {2} failing, {3} pending, {4} waiting for approval)" -f $pr.ci.state, $pr.ci.passed.Count, $pr.ci.failing.Count, $pr.ci.pending.Count, $pr.ci.approval.Count)
                $ready = ($files.regression.Count -gt 0 -and ($code.Count -gt 0 -or -not $laneInfo.codeFix) -and $pr.ci.state -notin 'pending')
                if ($pr.ci.state -in 'approval', 'none') { Write-Line '  GitHub may be holding the workflows until you click Approve and run workflows on the pull request.' }
            } else {
                Write-Line ("{0}Z  Copilot has not opened a pull request for issue #{1} yet. Its first draft usually appears within seconds and finishes in 3 to 5 minutes; give it up to about 10 before you worry." -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $IssueNumber)
                if ($issue -and @($issue.assignees | Where-Object { Test-FridayProveCopilotLogin -Login $_ }).Count -eq 0) { Write-Line "  Copilot is not assigned to issue #$IssueNumber, so it has not started. Run -Action Assign first." }
                elseif ($assignment -and [int]$assignment['issue'] -eq $IssueNumber) {
                    $advice = Get-FridayProveWaitAdvice -AssignedUtc $assignment['utc'] -Now ([DateTimeOffset]::UtcNow) -HasPullRequest $false
                    if ($advice) { Write-Line "  $advice" }
                }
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
        # The review never changes the verdict: a fix that fails open can pass its own test. It only puts a warning in front of the person who merges.
        $diff = Get-FridayProveDiff -Repository $repository -Number $PullRequest
        $review = Get-FridayProveReview -Diff $diff.text -Problem $(if ($diff.ok) { '' } else { "the diff could not be read: $($diff.problem)" })
        $record = [ordered]@{
            schema = 1; utc = [DateTimeOffset]::UtcNow.ToString('o'); lane = $laneInfo.lane; bankRun = $laneInfo.bankRun; round = $laneInfo.round; bad = $laneInfo.bad
            repository = $repository; pullRequest = $pr.number; headSha = $pr.headSha; baseBranch = $laneInfo.baseBranch
            passed = [bool]$verdict.passed; rows = @($verdict.rows); compare = $compare; testFiles = @($files.regression)
            codeFix = [bool]$laneInfo.codeFix; codeFiles = @(Get-FridayProveCodeFile -Files $pr.files); review = $review
            ci = [ordered]@{ state = $pr.ci.state; total = $pr.ci.total; passed = @($pr.ci.passed); failing = @($pr.ci.failing); pending = @($pr.ci.pending); approval = @($pr.ci.approval) }
            pr = [ordered]@{ number = $pr.number; title = $pr.title; url = $pr.url; state = $pr.state; isDraft = $pr.isDraft; baseRefName = $pr.baseRefName; createdAt = $pr.createdAt; mergedAt = $pr.mergedAt }
        }
        $null = Save-FridayProveCheck -RepoRoot $repoRoot -Record $record
        Write-Line ''
        Write-Line "The proof for pull request #$PullRequest ($($laneInfo.lane) lane, bad build $($laneInfo.bad)):"
        Write-Line (Format-FridayProveTable -Verdict $verdict)
        $warning = @(Format-FridayProveReviewWarning -Review $review)
        if ($warning.Count) { Write-Line ''; Write-Line $warning }
        elseif (-not $review.ran) { Write-Line ''; Write-Line "The automatic review did not run ($($review.problem)). Read the pull request's diff yourself before you merge." }
        if ($verdict.passed) { Write-Line $(if ($warning.Count) { 'Next: read the flagged lines above, then Invoke-FridayProve.ps1 -Action Evidence. Merge only if you are satisfied the fix fails closed.' } else { 'Next: Invoke-FridayProve.ps1 -Action Evidence, show the room, read the change as the Review section says, then merge the pull request yourself in GitHub.' }) }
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
        if ($check['review'] -is [Collections.IDictionary] -and $check['review']['suspicious']) { Write-Warning 'REVIEW THIS FIX BEFORE YOU MERGE: the automatic review flagged the change. The evidence page carries the lines.' }
        if ($issue -and $issue.hadFooter) { Write-Warning 'The agent''s issue still carries the platform footer with a link that holds your subscription ID. Edit it out in GitHub before you share the issue.' }
    }
    'Promote' {
        Assert-Given ($PullRequest -gt 0) 'Promote needs -PullRequest, the pull request whose fix you are releasing.'
        Assert-Given ($AppClone -ne '') 'Promote needs -AppClone, your local clone of the app repository.'
        Assert-Given ($SubscriptionId -ne '' -and $TenantId -ne '') 'Promote needs -SubscriptionId and -TenantId.'
        $preview = [bool]$WhatIfPreference
        $origin = Assert-FridayProveClone -AppClone $AppClone -Repository $repository -RequireCommand $(if ($laneInfo.tagging -eq 'release') { @('compare', 'release') } else { @('compare') })
        Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
        $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $SubscriptionId
        $check = Read-FridayProveCheck -RepoRoot $repoRoot
        $live = Get-FridayProvePullRequest -Repository $repository -Number $PullRequest
        $problems = @(Get-FridayPromotionProblem -Check $check -Lane $laneInfo -PullRequestNumber $PullRequest -PullRequest $live -GoodVersion $goodVersion -Confirmed:$ConfirmPromotion -Preview:$preview)
        if ($problems.Count) { throw ("Refused. Nothing was changed:`n  - " + ($problems -join "`n  - ")) }
        $tag = $laneInfo.fixTag
        Write-Line "Promotion plan ($($laneInfo.lane) lane): fix release $tag from pull request #$PullRequest (merged), scope $Scope."
        if ($check['review'] -is [Collections.IDictionary] -and $check['review']['suspicious']) { Write-Warning 'The last Check flagged this fix for review (a removed throw or an added bare return). Make sure you read it and that it fails closed before you rely on this release.' }
        $record = [ordered]@{ utc = [DateTimeOffset]::UtcNow.ToString('o'); lane = $laneInfo.lane; pullRequest = $PullRequest; fixTag = $tag; scope = $Scope; preview = $preview; steps = @() }
        $gitIdentity = Enter-FridayProveGitIdentity -AppClone $AppClone
        Write-Line (Format-FridayProveGitIdentityLine -State $gitIdentity)
        try {
            $state = Get-FridayProveFixRelease -AppClone $AppClone -Remote $origin -Tag $tag -MergeCommit $live.mergeCommit
            if ($Scope -in 'Release', 'Both') {
                if (-not $state.exists) {
                    if ($laneInfo.tagging -in 'publish-fix', 'release') {
                        $isRelease = ($laneInfo.tagging -eq 'release')
                        $what = if ($isRelease) { "Tag the fix release $tag from $($laneInfo.baseBranch) with bank.mjs release (pushes the tag only)" } else { "Tag the fix release $tag with publish-fix (pushes the branch and the tag)" }
                        $dry = -not $PSCmdlet.ShouldProcess("$repository $($laneInfo.baseBranch)", $what)
                        $arguments = if ($isRelease) { @('scripts/bank.mjs', 'release', '--version', $tag.TrimStart('v'), '--ref', "refs/heads/$($laneInfo.baseBranch)", '--remote', $origin, '--json') }
                        else { @('scripts/bank.mjs', 'publish-fix', '--run', [string]$laneInfo.bankRun, '--remote', $origin, '--json') }
                        if ($dry) { $arguments += '--dry-run' }
                        $result = Invoke-FridayProveTool -Tool node -Arguments $arguments -WorkingDirectory (Join-Path $AppClone 'app')
                        $toolName = if ($isRelease) { 'release' } else { 'publish-fix' }
                        if ($result.exitCode -ne 0) { throw "$toolName failed: $(Protect-FridayProveText ($result.error + ' ' + $result.output))" }
                        Write-Line $(if ($dry) { "Preview: $toolName would tag $tag on $($laneInfo.baseBranch). Nothing was pushed." } else { "Tagged $tag on $($laneInfo.baseBranch)." })
                        $record.steps += $(if ($dry) { "$toolName dry run" } else { "tagged $tag" })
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
            Exit-FridayProveGitIdentity -State $gitIdentity
            if (-not $preview) {
                $target = Join-Path (Get-FridayProveDirectory -RepoRoot $repoRoot) "promotion-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))-$([guid]::NewGuid().ToString('N').Substring(0, 8)).json"
                [IO.File]::WriteAllText($target, ($record | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
                Write-Line "Recorded the promotion in $target."
            }
        }
    }
}
