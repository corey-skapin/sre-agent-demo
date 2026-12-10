Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRuntime.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreRelease.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreFridayRelease.psm1')

# Slot module for the Friday release prove depth (sre.fridayDepth prove): the helpers behind Invoke-FridayProve.ps1 and the readiness rows.
# Prove means the permanent fix arrives with a regression test, the test is run on the bad build (it must fail) and on the fix (it must pass),
# and only then is the fix release promoted. Pure helpers take data in and return data out so the offline tests can feed them recorded shapes.
# This module only reads GitHub (gh pr view, gh issue view, gh repo view, git ls-remote). It never merges, comments or edits anything there:
# a person merges the pull request in GitHub, and a person approves the agent's promotion card.

$script:TagPattern = '^v\d+\.\d+\.\d+$'
$script:RegressionPattern = '^app/test/regression/[^/]+\.test\.js$'
$script:MinimumNodeMajor = 22
$script:EventLabels = [ordered]@{
    releaseApplied = 'bad release applied'; badServing = 'bad release serving'; firstFailure = 'first failed checkout'; alertFired = 'alert fired'
    threadCreated = 'investigation thread created'; cardPending = 'rollback card pending'; cardCompleted = 'rollback card completed'; healthyAgain = 'checkout healthy again'
}

function Get-FridayProveDirectory {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $directory = Join-Path $RepoRoot '.local/friday-prove'
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    return $directory
}

function Get-FridayProveLane {
    <#
    .SYNOPSIS
    The three ways to run the proof.
    .DESCRIPTION
    RollbackFix (the default) proves a real code fix for the release the Friday release scenario already breaks (the skin's release.badVersion, v1.3.0).
    Copilot works on a base branch, prove-base/<round>, cut from that release, because the default branch already holds the fix and a pull request
    against it could only add a test. The fix release is the next patch version for the round (v1.3.1 for round 1) and is tagged from that branch.
    Rollback is the earlier lane: the pull request targets the default branch, so it can only carry a test, and you tag the fix release yourself.
    Bank proves a fix for a blind bank run N: bad build v2.N.0, base branch bank-run/N and fix release v2.N.1, which publish-fix tags.
    #>
    param(
        [ValidateSet('RollbackFix', 'Rollback', 'Bank')][string]$Lane = 'RollbackFix', [int]$BankRun = 0, [int]$Round = 1,
        [string]$BadVersion = '', [string]$FixVersion = ''
    )
    foreach ($tag in @($BadVersion, $FixVersion) | Where-Object { $_ }) { if ($tag -cnotmatch $script:TagPattern) { throw "A release tag must look like v1.2.3, not '$tag'." } }
    if ($Lane -eq 'Bank') {
        if ($BankRun -lt 1) { throw 'The Bank lane needs -BankRun, the run number of the blind bank build (v2.<run>.0).' }
        $fix = "v2.$BankRun.1"
        if ($FixVersion -and $FixVersion -cne $fix) { throw "On the Bank lane the fix release is $fix, which publish-fix tags; -FixVersion '$FixVersion' does not match run $BankRun." }
        return [pscustomobject]@{ lane = 'Bank'; bankRun = $BankRun; round = 0; bad = "v2.$BankRun.0"; baseBranch = "bank-run/$BankRun"; fixTag = $fix; codeFix = $true; tagging = 'publish-fix' }
    }
    if (-not $BadVersion) { throw "The $Lane lane needs the bad release: set release.badVersion in the skin." }
    if ($FixVersion -and $FixVersion -ceq $BadVersion) { throw "The fix release cannot be the bad release $BadVersion." }
    if ($Lane -eq 'RollbackFix') {
        if ($Round -lt 1 -or $Round -gt 999) { throw 'The RollbackFix lane needs -Round between 1 and 999. Use a new round for each run: a base branch that already holds a merged fix cannot be reused.' }
        if ($BadVersion -cmatch '^v2\.') { throw "The RollbackFix lane takes a mainline release; $BadVersion is in the bank lane's major version (2). Use -Lane Bank." }
        $parts = [regex]::Match($BadVersion, '^v(\d+)\.(\d+)\.(\d+)$')
        $fix = if ($FixVersion) { $FixVersion } else { 'v{0}.{1}.{2}' -f $parts.Groups[1].Value, $parts.Groups[2].Value, ([int]$parts.Groups[3].Value + $Round) }
        if ($fix -cmatch '^v2\.') { throw "The fix release $fix is in the bank lane's major version (2), which the release command refuses." }
        return [pscustomobject]@{ lane = 'RollbackFix'; bankRun = 0; round = $Round; bad = $BadVersion; baseBranch = "prove-base/$Round"; fixTag = $fix; codeFix = $true; tagging = 'release' }
    }
    [pscustomobject]@{ lane = 'Rollback'; bankRun = 0; round = 0; bad = $BadVersion; baseBranch = ''; fixTag = $FixVersion; codeFix = $false; tagging = 'manual' }
}

function Invoke-FridayProveTool {
    <#
    .SYNOPSIS
    Runs one command-line tool (gh, git or node), optionally in a folder, and returns its exit code, its output text and its error text.
    #>
    param([Parameter(Mandatory)][string]$Tool, [string[]]$Arguments = @(), [string]$WorkingDirectory = '')
    if ($WorkingDirectory) { Push-Location -LiteralPath $WorkingDirectory }
    try {
        $global:LASTEXITCODE = 0
        $all = @(& $Tool @Arguments 2>&1)
        $code = $global:LASTEXITCODE
    } finally { if ($WorkingDirectory) { Pop-Location } }
    $errors = @($all | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() })
    $lines = @($all | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
    [pscustomobject]@{ exitCode = [int]$code; output = ($lines -join "`n").Trim(); error = ($errors -join "`n").Trim() }
}

function Protect-FridayProveText {
    <#
    .SYNOPSIS
    Removes what must not reach a room or a log: credentials in a URL, subscription paths, any GUID, web app host names and SRE portal links.
    #>
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $clean = [regex]::Replace($Text, '(?i)(https?://)[^/\s@]+@', '$1')
    $clean = [regex]::Replace($clean, '(?i)https?://[^\s)>\]]*sre\.azure\.com[^\s)>\]]*', '[portal link removed]')
    $clean = [regex]::Replace($clean, '(?i)/subscriptions/[^\s)>\]"'']*', '[resource path removed]')
    $clean = [regex]::Replace($clean, '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', '[id removed]')
    [regex]::Replace($clean, '(?i)\b[a-z0-9-]+\.azurewebsites\.net\b', '[host removed]')
}

function Get-FridayProveNodeMajor {
    # The major version of the node on the path, or $null when there is none.
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { return $null }
    $result = Invoke-FridayProveTool -Tool node -Arguments @('--version')
    if ($result.exitCode -ne 0 -or $result.output -cnotmatch '^v(\d+)\.') { return $null }
    return [int]$Matches[1]
}

function Assert-FridayProveClone {
    <#
    .SYNOPSIS
    Checks the local clone of the app repository can run the bank tooling and really is the skin's repository. Returns its origin URL.
    #>
    param([Parameter(Mandatory)][string]$AppClone, [Parameter(Mandatory)][string]$Repository, [string[]]$RequireCommand = @('compare'))
    if (-not (Test-Path -LiteralPath $AppClone -PathType Container)) { throw "-AppClone '$AppClone' is not a folder. Give the local clone of $Repository that you publish releases from." }
    foreach ($tool in 'git', 'node') { if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is required and is not on the path." } }
    $major = Get-FridayProveNodeMajor
    if ($null -eq $major -or $major -lt $script:MinimumNodeMajor) { throw "Node.js $script:MinimumNodeMajor or later is required (found $(if ($null -eq $major) { 'none' } else { $major }))." }
    $origin = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'remote', 'get-url', 'origin')
    if ($origin.exitCode -ne 0 -or -not $origin.output) { throw "-AppClone '$AppClone' is not a git clone with an origin remote." }
    $pattern = '(?i)[:/]' + [regex]::Escape($Repository) + '(\.git)?/?$'
    if ($origin.output -notmatch $pattern) { throw "The origin of -AppClone is not $Repository (release.appRepository in the skin). Refusing to run the proof against another repository." }
    $bank = Join-Path $AppClone 'app/scripts/bank.mjs'
    if (-not (Test-Path -LiteralPath $bank -PathType Leaf)) { throw "-AppClone has no app/scripts/bank.mjs. Update it to the app repository's main branch (git pull) first." }
    $bankText = Get-Content -LiteralPath $bank -Raw
    foreach ($command in $RequireCommand) { if ($bankText -cnotmatch "case '$([regex]::Escape($command))'") { throw "-AppClone's app/scripts/bank.mjs has no '$command' command. Update it to the app repository's main branch (git pull) first." } }
    if (-not (Test-Path -LiteralPath (Join-Path $AppClone 'app/node_modules') -PathType Container)) { throw 'The clone has no dependencies installed. Run once: cd <clone>/app, then npm ci --ignore-scripts.' }
    return $origin.output
}

function ConvertTo-FridayProveCi {
    <#
    .SYNOPSIS
    Folds the checks gh reports for a pull request (statusCheckRollup) into one state: failed, approval, pending, none or passed.
    #>
    param([AllowNull()]$Rollup)
    $passed = [Collections.Generic.List[string]]::new(); $failing = [Collections.Generic.List[string]]::new()
    $pending = [Collections.Generic.List[string]]::new(); $approval = [Collections.Generic.List[string]]::new()
    foreach ($item in @($Rollup | Where-Object { $null -ne $_ })) {
        $name = [string]$(if ($item['name']) { $item['name'] } elseif ($item['context']) { $item['context'] } else { 'check' })
        $conclusion = ([string]$item['conclusion']).ToUpperInvariant()
        $state = ([string]$item['state']).ToUpperInvariant()
        $status = ([string]$item['status']).ToUpperInvariant()
        if ($state) {
            if ($state -eq 'SUCCESS') { $passed.Add($name) } elseif ($state -in 'FAILURE', 'ERROR') { $failing.Add($name) } else { $pending.Add($name) }
        } elseif ($status -and $status -ne 'COMPLETED') {
            $pending.Add($name)
        } elseif ($conclusion -in 'SUCCESS', 'NEUTRAL', 'SKIPPED') {
            $passed.Add($name)
        } elseif ($conclusion -eq 'ACTION_REQUIRED') {
            $approval.Add($name)
        } elseif (-not $conclusion) {
            $pending.Add($name)
        } else {
            $failing.Add($name)
        }
    }
    $overall = if ($failing.Count) { 'failed' } elseif ($approval.Count) { 'approval' } elseif ($pending.Count) { 'pending' } elseif (-not $passed.Count) { 'none' } else { 'passed' }
    [pscustomobject]@{ state = $overall; total = ($passed.Count + $failing.Count + $pending.Count + $approval.Count); passed = @($passed); failing = @($failing); pending = @($pending); approval = @($approval) }
}

function Get-FridayProvePullRequest {
    <#
    .SYNOPSIS
    Reads one pull request with gh (read-only) and returns what the proof needs: state, head commit, base branch, files and the CI state.
    #>
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][int]$Number)
    $fields = 'number,title,url,state,isDraft,headRefOid,baseRefName,mergedAt,mergeCommit,createdAt,author,files,statusCheckRollup'
    $result = Invoke-FridayProveTool -Tool gh -Arguments @('pr', 'view', [string]$Number, '--repo', $Repository, '--json', $fields)
    if ($result.exitCode -ne 0) { throw "gh could not read pull request #$Number in ${Repository}: $(Protect-FridayProveText ($result.error + ' ' + $result.output)). A person signs in with gh auth login; this script only reads." }
    $pr = $result.output | ConvertFrom-Json -AsHashtable -Depth 30
    $merge = if ($pr['mergeCommit'] -is [Collections.IDictionary]) { [string]$pr['mergeCommit']['oid'] } else { '' }
    $author = if ($pr['author'] -is [Collections.IDictionary]) { [string]$pr['author']['login'] } else { '' }
    [pscustomobject]@{
        number = [int]$pr['number']; title = [string]$pr['title']; url = [string]$pr['url']; state = ([string]$pr['state']).ToUpperInvariant()
        isDraft = [bool]$pr['isDraft']; headSha = [string]$pr['headRefOid']; baseRefName = [string]$pr['baseRefName']
        mergedAt = ConvertTo-FridayUtc $pr['mergedAt']; mergeCommit = $merge; createdAt = ConvertTo-FridayUtc $pr['createdAt']; author = $author
        files = @(@($pr['files']) | Where-Object { $_ } | ForEach-Object { [string]$_['path'] })
        ci = ConvertTo-FridayProveCi -Rollup $pr['statusCheckRollup']
    }
}

function Get-FridayProveTestFile {
    <#
    .SYNOPSIS
    Splits a pull request's files into the incident regression tests (app/test/regression/*.test.js, not the example) and tests added elsewhere.
    #>
    param([AllowNull()][string[]]$Files)
    $all = @($Files | Where-Object { $_ })
    [pscustomobject]@{
        regression = @($all | Where-Object { $_ -cmatch $script:RegressionPattern -and $_ -cne 'app/test/regression/example.test.js' })
        elsewhere = @($all | Where-Object { $_ -cmatch '^app/test/.*\.test\.js$' -and $_ -cnotmatch $script:RegressionPattern })
    }
}

function Get-FridayProveCodeFile {
    <#
    .SYNOPSIS
    The files of a pull request that change the application itself: under app/, not a test, not documentation and not the package manifests
    (a version bump is not a fix).
    #>
    param([AllowNull()][string[]]$Files)
    @(@($Files | Where-Object { $_ }) | Where-Object { $_ -cmatch '^app/' -and $_ -cnotmatch '^app/test/' -and $_ -cnotmatch '\.md$' -and $_ -cnotmatch '^app/package(-lock)?\.json$' })
}

function Test-FridayProveCaseName {
    # A test runner reports a file that cannot load as one failure named for the file, not for a case. That is not the incident's symptom.
    param([Parameter(Mandatory)][string]$Name)
    return ($Name -match '\.(c|m)?js$' -or $Name -match '[\\/]')
}

function Invoke-FridayProveCompare {
    <#
    .SYNOPSIS
    Runs the app repository's own proof (node app/scripts/bank.mjs compare): the pull request's regression tests on the bad build and on the fix.
    .DESCRIPTION
    Passes the origin URL, not the word origin: compare runs in a temporary clone of your clone, where origin is your clone, which has no pull request refs.
    #>
    param([Parameter(Mandatory)][string]$AppClone, [Parameter(Mandatory)][string]$Bad, [Parameter(Mandatory)][string]$Fix, [Parameter(Mandatory)][string]$Remote)
    $result = Invoke-FridayProveTool -Tool node -WorkingDirectory (Join-Path $AppClone 'app') -Arguments @(
        'scripts/bank.mjs', 'compare', '--bad', $Bad, '--fix', $Fix, '--tests-from', 'fix', '--remote', $Remote, '--json')
    $parsed = $null
    try { $parsed = $result.output | ConvertFrom-Json -AsHashtable -Depth 10 -ErrorAction Stop } catch { $parsed = $null }
    if ($parsed -is [Collections.IDictionary] -and $parsed['bad'] -is [Collections.IDictionary] -and $parsed['fix'] -is [Collections.IDictionary]) {
        $side = { param($x) @{ ref = [string]$x['ref']; status = [string]$x['status']; passed = @(@($x['passed']) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ }); failed = @(@($x['failed']) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ }) } }
        return @{ ran = $true; exitCode = $result.exitCode; bad = (& $side $parsed['bad']); fix = (& $side $parsed['fix']); ok = [bool]$parsed['ok']; problem = '' }
    }
    $text = Protect-FridayProveText (@($result.error, $result.output | Where-Object { $_ }) -join ' ')
    if ($text.Length -gt 400) { $text = $text.Substring(0, 400) + '...' }
    @{ ran = $false; exitCode = $result.exitCode; bad = $null; fix = $null; ok = $false; problem = $(if ($text) { $text } else { "node exited with $($result.exitCode) and printed nothing" }) }
}

function Get-FridayProveVerdict {
    <#
    .SYNOPSIS
    Decides whether the proof passed, as rows of check, result and detail. Passed needs every row to pass: a regression test is in the pull request,
    it fails on the bad build, it passes on the fix, and CI is green. Each failing row says what to do next.
    #>
    param(
        [Parameter(Mandatory)]$Lane, [Parameter(Mandatory)]$PullRequest, [AllowNull()]$Compare, [string]$CompareSkipped = ''
    )
    $rows = [Collections.Generic.List[object]]::new()
    $add = { param([string]$Id, [string]$Label, [bool]$Ok, [string]$Detail, [string]$Next = '') $rows.Add([ordered]@{ id = $Id; label = $Label; ok = $Ok; detail = $Detail; next = $Next }) }
    $pr = $PullRequest
    $open = $pr.state -in 'OPEN', 'MERGED'
    & $add 'pull-request' 'Pull request' $open "#$($pr.number) is $($pr.state.ToLowerInvariant())$(if ($pr.isDraft) { ' (draft)' })" $(if ($open) { '' } else { 'The pull request was closed without merging. Find the one that replaces it, or hand the incident to Copilot again.' })
    if ($Lane.baseBranch) {
        $base = $pr.baseRefName -ceq $Lane.baseBranch
        $baseNext = "Copilot opened the pull request against $($pr.baseRefName), not the branch that holds the faulty code, so it cannot show a fix there. Close it unmerged in GitHub, take Copilot off the issue's assignees and run Invoke-FridayProve.ps1 -Action Assign again; or assign Copilot in GitHub yourself with base branch $($Lane.baseBranch)."
        & $add 'base-branch' 'Base branch' $base "targets $($pr.baseRefName); expected $($Lane.baseBranch)" $(if ($base) { '' } else { $baseNext })
    }
    $files = Get-FridayProveTestFile -Files $pr.files
    $testLabel = 'Regression test in the pull request'
    if ($files.regression.Count) {
        & $add 'test-present' $testLabel $true ($files.regression -join ', ')
    } else {
        $where = if ($files.elsewhere.Count) { " Tests were added elsewhere ($($files.elsewhere -join ', ')); the proof runs only app/test/regression." } else { '' }
        & $add 'test-present' $testLabel $false "The pull request carries no test under app/test/regression.$where" 'Comment on the pull request in GitHub asking Copilot to add the incident test under app/test/regression, or add it yourself. Run Check again.'
    }
    if ($Lane.codeFix) {
        $code = @(Get-FridayProveCodeFile -Files $pr.files)
        if ($code.Count) {
            & $add 'code-change' 'Code fix in the pull request' $true ($code -join ', ')
        } else {
            & $add 'code-change' 'Code fix in the pull request' $false 'The pull request changes no application code (nothing under app/ outside app/test, documentation and the package files). A test alone is not a fix.' 'Comment on the pull request in GitHub asking Copilot to fix the application code as well as the test. If the faulty code is not on the base branch, the pull request cannot hold a fix: check the base branch row. Run Check again.'
        }
    }
    $badLabel = "Test fails on the bad build ($($Lane.bad))"
    $fixLabel = 'Test passes on the fix'
    if (-not $Compare) {
        $why = if ($CompareSkipped) { $CompareSkipped } else { 'not run' }
        & $add 'fails-on-bad' $badLabel $false $why 'Fix the row above first, then run Check again.'
        & $add 'passes-on-fix' $fixLabel $false $why ''
    } elseif (-not $Compare.ran) {
        & $add 'fails-on-bad' $badLabel $false "The comparison could not run: $($Compare.problem)" 'Read the message, fix the cause (dependencies, network, the clone) and run Check again. Nothing was proven.'
        & $add 'passes-on-fix' $fixLabel $false 'not run' ''
    } else {
        $cases = @($Compare.bad.failed | Where-Object { -not (Test-FridayProveCaseName -Name $_) })
        $loadFailures = @($Compare.bad.failed | Where-Object { Test-FridayProveCaseName -Name $_ })
        if ($Compare.bad.status -eq 'failed' -and $cases.Count) {
            & $add 'fails-on-bad' $badLabel $true "$($cases.Count) case(s) fail: $($cases -join '; ')"
        } elseif ($Compare.bad.status -eq 'failed') {
            & $add 'fails-on-bad' $badLabel $false "Only the file failed to run ($($loadFailures -join ', ')); no case failed." 'The test file errors on the bad build for another reason (a missing module or helper). That is not the incident. Ask Copilot to drive the real handler the way example.test.js does.'
        } else {
            & $add 'fails-on-bad' $badLabel $false "The test passes on the bad build ($($Compare.bad.passed.Count) case(s) pass), so it proves nothing." 'Ask Copilot for a test that fails on the build with the incident. A test that passes on both builds is not evidence.'
        }
        if ($Compare.fix.status -eq 'passed' -and $Compare.fix.passed.Count) {
            & $add 'passes-on-fix' $fixLabel $true "$($Compare.fix.passed.Count) case(s) pass: $($Compare.fix.passed -join '; ')"
        } else {
            & $add 'passes-on-fix' $fixLabel $false "$($Compare.fix.failed.Count) case(s) fail on the fix: $($Compare.fix.failed -join '; ')" 'The fix does not satisfy its own test. Ask Copilot to repair it; do not merge.'
        }
    }
    $ci = $pr.ci
    $ciLabel = 'CI on the pull request'
    switch ($ci.state) {
        'passed' { & $add 'ci' $ciLabel $true "$($ci.total) check(s) passed" }
        'failed' { & $add 'ci' $ciLabel $false "CI is red: $($ci.failing -join ', ')" 'Open the failing check in GitHub. If a test pinned the old behaviour, Copilot should update it; otherwise ask Copilot to fix the failure. Run Check again.' }
        'approval' { & $add 'ci' $ciLabel $false "Waiting for approval: $($ci.approval -join ', ')" 'GitHub holds workflows from Copilot until a person approves them. Open the pull request, click Approve and run workflows, then run Check again.' }
        'pending' { & $add 'ci' $ciLabel $false "Still running: $($ci.pending -join ', ')" 'Wait for the checks to finish, then run Check again.' }
        default { & $add 'ci' $ciLabel $false 'No CI result is reported yet' 'GitHub may be waiting for you to click Approve and run workflows on the pull request. Open it, approve, wait, then run Check again.' }
    }
    [pscustomobject]@{ passed = (@($rows | Where-Object { -not $_.ok }).Count -eq 0); rows = @($rows.ToArray()) }
}

function Format-FridayProveTable {
    # The plain evidence table: one line per check, PASS or FAIL, then what to do for each failure.
    param([Parameter(Mandatory)]$Verdict)
    $width = (@($Verdict.rows | ForEach-Object { ([string]$_.label).Length }) | Measure-Object -Maximum).Maximum
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($row in $Verdict.rows) { $lines.Add(('{0}  {1}  {2}' -f $(if ($row.ok) { 'PASS' } else { 'FAIL' }), ([string]$row.label).PadRight($width), $row.detail)) }
    $lines.Add('')
    $codeRow = @($Verdict.rows | Where-Object { $_.id -eq 'code-change' })
    $lines.Add($(if ($Verdict.passed) { 'PROVEN: ' + $(if ($codeRow.Count) { 'the pull request fixes the code, ' } else { '' }) + 'the test fails on the bad build, passes on the fix, and CI is green.' } else { 'NOT PROVEN yet.' }))
    foreach ($row in @($Verdict.rows | Where-Object { -not $_.ok -and $_.next })) { $lines.Add("Next ($($row.label)): $($row.next)") }
    return @($lines.ToArray())
}

function Format-FridayProveReviewLine {
    # The lines the review heuristic flagged, one per finding: file:line, what it is and the line itself. Empty when nothing was flagged.
    param([AllowNull()]$Review)
    if (-not $Review -or -not $Review['suspicious']) { return @() }
    @(@($Review['findings']) | ForEach-Object {
        $what = if ($_['kind'] -ceq 'removed-throw') { 'removes a throw' } else { 'adds a bare return' }
        "$($_['file']):$($_['line']) $what`: $($_['text'])"
    })
}

function Format-FridayProveReviewWarning {
    <#
    .SYNOPSIS
    The warning printed after the Check table when the review heuristic flagged the change. Empty when it flagged nothing.
    #>
    param([AllowNull()]$Review)
    $lines = @(Format-FridayProveReviewLine -Review $Review)
    if (-not $lines.Count) { return @() }
    @('REVIEW THIS FIX BEFORE YOU MERGE') + @($lines | ForEach-Object { "  $_" }) + @(
        '  This is a pattern match on the diff, not a verdict. A throw that became a bare return can let a checkout complete without payment authorisation (it fails open).',
        '  Passing tests do not make a fix safe. Read the change; if it fails open, ask Copilot to fail closed and run Check again.')
}

function Save-FridayProveCheck {
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][Collections.IDictionary]$Record)
    $path = Join-Path (Get-FridayProveDirectory -RepoRoot $RepoRoot) 'check.json'
    $temporary = "$path.tmp"
    [IO.File]::WriteAllText($temporary, ($Record | ConvertTo-Json -Depth 20), [Text.UTF8Encoding]::new($false))
    # Local bookkeeping, written whatever -WhatIf says; the rename must not be skipped either.
    Move-Item -LiteralPath $temporary -Destination $path -Force -WhatIf:$false -Confirm:$false
    return $path
}

function Read-FridayProveCheck {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $path = Join-Path (Get-FridayProveDirectory -RepoRoot $RepoRoot) 'check.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    # ConvertFrom-Json turns ISO strings into local DateTime values; put every time back to a UTC ISO string so each parse downstream is culture- and zone-proof.
    try { $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 20 }
    catch { throw "The proof record .local/friday-prove/check.json cannot be read ($($_.Exception.Message)). Run -Action Check again." }
    if ($record.Contains('utc')) { $record['utc'] = ConvertTo-FridayUtc $record['utc'] }
    if ($record['pr'] -is [Collections.IDictionary]) { foreach ($key in 'createdAt', 'mergedAt') { if ($record['pr'].Contains($key)) { $record['pr'][$key] = ConvertTo-FridayUtc $record['pr'][$key] } } }
    return $record
}

function Get-FridayPromotionProblem {
    <#
    .SYNOPSIS
    Everything that stops a promotion, as sentences; an empty list means it may go ahead. Promotion needs a passed Check for this pull request that
    is still true (same head commit), a pull request a person has merged, a fix release tag, and the explicit confirmation (a preview needs none).
    #>
    param(
        [AllowNull()]$Check, [Parameter(Mandatory)]$Lane, [Parameter(Mandatory)][int]$PullRequestNumber, [AllowNull()]$PullRequest,
        [string]$GoodVersion = '', [switch]$Confirmed, [switch]$Preview
    )
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $Check) { $problems.Add('There is no proof record. Run -Action Check first.') }
    else {
        if (-not $Check['passed']) {
            $failed = @(@($Check['rows']) | Where-Object { -not $_['ok'] } | ForEach-Object { $_['label'] })
            $problems.Add("The last Check did not pass ($($failed -join '; ')). Fix that, then run -Action Check again.")
        }
        if ([int]$Check['pullRequest'] -ne $PullRequestNumber) { $problems.Add("The last Check was for pull request #$($Check['pullRequest']), not #$PullRequestNumber. Run -Action Check for #$PullRequestNumber.") }
        if ([string]$Check['lane'] -cne $Lane.lane -or [string]$Check['bad'] -cne $Lane.bad -or [string]$Check['baseBranch'] -cne $Lane.baseBranch) { $problems.Add("The last Check was for the $($Check['lane']) lane, bad build $($Check['bad']), base branch '$($Check['baseBranch'])'; this run is the $($Lane.lane) lane, bad build $($Lane.bad), base branch '$($Lane.baseBranch)'. Run -Action Check again.") }
    }
    if ($PullRequest) {
        if ($Check -and [string]$Check['headSha'] -cne $PullRequest.headSha) { $problems.Add('The pull request has new commits since Check passed, so what was proven is not what would be released. Run -Action Check again.') }
        if ($Lane.baseBranch -and $PullRequest.baseRefName -cne $Lane.baseBranch) { $problems.Add("The pull request targets $($PullRequest.baseRefName), not $($Lane.baseBranch). A fix merged elsewhere is not the one that was proven for this lane.") }
        if ($PullRequest.state -ne 'MERGED') { $problems.Add("Pull request #$PullRequestNumber is $($PullRequest.state.ToLowerInvariant()). A person merges it by clicking Merge in GitHub, after reading the evidence. This script never merges.") }
    }
    if (-not $Lane.fixTag) { $problems.Add('Give -FixVersion: the tag of the fix release (for example v1.4.0). On the Bank lane it is v2.<run>.1.') }
    elseif ($Lane.fixTag -ceq $Lane.bad -or ($GoodVersion -and $Lane.fixTag -ceq $GoodVersion)) { $problems.Add("The fix release $($Lane.fixTag) is the bad or the good release, not a new one.") }
    if (-not $Preview -and -not $Confirmed) { $problems.Add('Add -ConfirmPromotion. Promoting changes the app, so it needs your explicit yes (use -WhatIf to preview first).') }
    return @($problems.ToArray())
}

function Get-FridayProveFixRelease {
    <#
    .SYNOPSIS
    Reads whether the fix tag exists on the remote and whether it contains the merged pull request. Read-only.
    #>
    param([Parameter(Mandatory)][string]$AppClone, [Parameter(Mandatory)][string]$Remote, [Parameter(Mandatory)][string]$Tag, [string]$MergeCommit = '')
    $listed = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'ls-remote', '--tags', $Remote, "refs/tags/$Tag")
    if ($listed.exitCode -ne 0) { throw "git could not list tags on the remote: $(Protect-FridayProveText $listed.error)" }
    $exists = [bool]$listed.output
    $contains = $null
    if ($exists -and $MergeCommit) {
        $fetched = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'fetch', '--quiet', $Remote, "+refs/tags/${Tag}:refs/tags/$Tag")
        if ($fetched.exitCode -ne 0) { throw "git could not fetch tag ${Tag}: $(Protect-FridayProveText $fetched.error)" }
        $ancestor = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'merge-base', '--is-ancestor', $MergeCommit, "$Tag^{commit}")
        $contains = ($ancestor.exitCode -eq 0)
    }
    [pscustomobject]@{ exists = $exists; containsMerge = $contains }
}

function Wait-FridayProvePackage {
    <#
    .SYNOPSIS
    Waits until the release package for a tag downloads (the app repository's release workflow takes a few minutes). Returns $true when it does.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][string]$Tag, [int]$TimeoutMinutes = 15, [int]$PollSeconds = 15)
    $url = Get-SreReleasePackageUrl -Settings $Settings -Version $Tag
    $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
    while ($true) {
        if ((Test-SreReleasePackage -Url $url).ok) { return $true }
        if ([DateTime]::UtcNow -ge $deadline) { return $false }
        Start-Sleep -Seconds $PollSeconds
    }
}

function Get-FridayProveIssue {
    <#
    .SYNOPSIS
    Reads the agent's follow-up issue with gh (read-only). The body is cut at the platform's footer and cleaned of identifiers, so it can be quoted.
    #>
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][int]$Number)
    $result = Invoke-FridayProveTool -Tool gh -Arguments @('issue', 'view', [string]$Number, '--repo', $Repository, '--json', 'number,title,url,body,createdAt,state,assignees,closedByPullRequestsReferences')
    if ($result.exitCode -ne 0) { throw "gh could not read issue #$Number in ${Repository}: $(Protect-FridayProveText ($result.error + ' ' + $result.output))" }
    $issue = $result.output | ConvertFrom-Json -AsHashtable -Depth 30
    $body = ([string]$issue['body']) -replace "`r`n", "`n"
    $footer = [regex]::Match($body, '(?im)^.*\b(?:This issue was created by|Tracked by the SRE agent)\b')
    $kept = if ($footer.Success) { ($body.Substring(0, $footer.Index) -replace '(?s)\s*(?:-{3,}\s*)?$', '') } else { $body }
    $pulls = @(@($issue['closedByPullRequestsReferences']) | Where-Object { $_ } | ForEach-Object { [int]$_['number'] })
    $assignees = @(@($issue['assignees']) | Where-Object { $_ -is [Collections.IDictionary] } | ForEach-Object { [string]$_['login'] })
    [pscustomobject]@{
        number = [int]$issue['number']; state = ([string]$issue['state']).ToUpperInvariant(); assignees = $assignees; title = Protect-FridayProveText ([string]$issue['title']); url = [string]$issue['url']; createdAt = ConvertTo-FridayUtc $issue['createdAt']
        body = (Protect-FridayProveText $kept).Trim(); hadFooter = $footer.Success
        bodyHadIdentifier = ($kept -match '(?i)/subscriptions/|sre\.azure\.com|\.azurewebsites\.net|\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b')
        pullRequests = $pulls
    }
}

function Find-FridayProvePullRequest {
    <#
    .SYNOPSIS
    Finds the pull requests against a base branch whose description refers to the issue, newest first (gh pr list, read-only).
    .DESCRIPTION
    GitHub links a pull request to the issue it closes only when the pull request targets the default branch, so on a lane with its own base branch
    the issue's own list of closing pull requests stays empty and the pull request has to be found by its base branch and its text.
    #>
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][int]$IssueNumber, [Parameter(Mandatory)][string]$BaseBranch)
    $result = Invoke-FridayProveTool -Tool gh -Arguments @('pr', 'list', '--repo', $Repository, '--base', $BaseBranch, '--state', 'all', '--limit', '30', '--json', 'number,body,createdAt')
    if ($result.exitCode -ne 0) { throw "gh could not list pull requests against $BaseBranch in ${Repository}: $(Protect-FridayProveText ($result.error + ' ' + $result.output))" }
    $items = @()
    if ($result.output) { $items = @($result.output | ConvertFrom-Json -AsHashtable -Depth 10) }
    $pattern = "(?<![\w/])#$IssueNumber(?!\d)"
    @($items | Where-Object { $_ -is [Collections.IDictionary] -and ([string]$_['body']) -match $pattern } |
        Sort-Object { [string](ConvertTo-FridayUtc $_['createdAt']) } -Descending | ForEach-Object { [int]$_['number'] })
}

function ConvertTo-FridayProveClock {
    param([AllowNull()][string]$Utc)
    if ([string]::IsNullOrWhiteSpace($Utc)) { return '' }
    ([DateTimeOffset]::Parse($Utc, [Globalization.CultureInfo]::InvariantCulture)).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) + 'Z'
}

function Format-FridayProveEvidence {
    <#
    .SYNOPSIS
    The one-page evidence summary for the room, as Markdown: the incident, what the agent concluded, the pull request, the regression test,
    fail then pass, CI, and what the evidence does not show. Built from the Check record, the Friday release run record, and the agent's issue.
    #>
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$Check, [AllowNull()][Collections.IDictionary]$Run = $null, [AllowNull()]$Traffic = $null,
        [AllowNull()]$Issue = $null, [string]$Repository = '', [string]$GeneratedUtc = ''
    )
    $out = [Collections.Generic.List[string]]::new()
    $add = { param([string]$Line = '') $out.Add($Line) }
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $verdict = if ($Check['passed']) { 'PROVEN' } else { 'NOT PROVEN YET' }
    & $add '# The Friday release, prove depth: evidence'
    & $add
    & $add "**$verdict.** Pull request #$($Check['pullRequest']) in $Repository, checked $(ConvertTo-FridayProveClock $Check['utc']) ($($Check['lane']) lane, bad build $($Check['bad'])). Generated $GeneratedUtc."
    & $add
    $review = if ($Check.Contains('review')) { $Check['review'] } else { $null }
    $flagged = @(Format-FridayProveReviewLine -Review $review)
    if ($flagged.Count) {
        & $add '> **REVIEW THIS FIX BEFORE YOU MERGE.** The proof passing does not make the fix safe. The automatic review flagged these lines (section 8):'
        foreach ($line in $flagged) { & $add ('> - ' + ($line -replace '\|', '/')) }
        & $add
    }
    & $add '## 1. The incident'
    & $add
    if ($Run -and $Run['events'] -is [Collections.IDictionary] -and $Run['events'].Count) {
        $start = if ($Run['events'].Contains('releaseApplied')) { [DateTimeOffset]::Parse([string]$Run['events']['releaseApplied'], $invariant) } else { $null }
        & $add '| When (UTC) | Offset | What happened |'
        & $add '| --- | --- | --- |'
        foreach ($name in $script:EventLabels.Keys) {
            if (-not $Run['events'].Contains($name)) { continue }
            $at = [DateTimeOffset]::Parse([string]$Run['events'][$name], $invariant)
            $offset = ''
            if ($start) { $d = $at - $start; $offset = '{0}{1}:{2:00}' -f $(if ($d.TotalSeconds -lt 0) { '-' } else { '+' }), [Math]::Abs([int][Math]::Floor([Math]::Abs($d.TotalMinutes))), [Math]::Abs($d.Seconds) }
            & $add "| $($at.ToUniversalTime().ToString('HH:mm:ss', $invariant)) | $offset | $($script:EventLabels[$name]) |"
        }
        if ($Traffic -and $Traffic.total) { & $add; & $add "The traffic generator saw $($Traffic.failed) failed checkouts out of $($Traffic.total)." }
    } else {
        & $add "Release $($Check['bad']) broke checkout. No run record was found, so there is no timeline here: the Friday release runner writes one in .local/friday-release."
    }
    & $add
    & $add '## 2. What the agent concluded'
    & $add
    if ($Issue -and $Issue.body) {
        $text = $Issue.body
        if ($text.Length -gt 1500) { $text = $text.Substring(0, 1500).TrimEnd() + ' ...' }
        foreach ($line in ($text -split "`n")) { & $add ('> ' + $line.TrimEnd()) }
        & $add
        & $add "Quoted from issue #$($Issue.number): $($Issue.title)"
    } else {
        & $add 'Not read. Give -IssueNumber to quote the agent''s issue here.'
    }
    & $add
    & $add '## 3. The hand-off'
    & $add
    $pr = $Check['pr']
    if ($Issue) { & $add "- Issue #$($Issue.number) ($($Issue.url)), assigned to Copilot." }
    & $add "- Pull request #$($pr['number']): $($pr['title']) ($($pr['url'])). State $(([string]$pr['state']).ToLowerInvariant())$(if ($pr['isDraft']) { ', draft' }), base branch $($pr['baseRefName'])."
    if ($Issue -and $Issue.createdAt -and $pr['createdAt']) {
        $seconds = [int](([DateTimeOffset]::Parse([string]$pr['createdAt'], $invariant) - [DateTimeOffset]::Parse($Issue.createdAt, $invariant)).TotalSeconds)
        if ($seconds -ge 0) { & $add "- The pull request opened $seconds seconds after the issue." }
    }
    & $add
    & $add '## 4. The change and its regression test'
    & $add
    $code = @($Check['codeFiles'])
    if ($Check['codeFix']) {
        & $add "Code changed on the base branch $($Check['baseBranch']):"
        if ($code.Count) { foreach ($file in $code) { & $add "- $file" } } else { & $add '- None. The pull request changes no application code.' }
        & $add
    }
    & $add 'Regression test:'
    $files = @($Check['testFiles'])
    if ($files.Count) { foreach ($file in $files) { & $add "- $file" } } else { & $add '- None found in the pull request.' }
    & $add
    & $add '## 5. Fail, then pass'
    & $add
    & $add '| Build | Result | Cases |'
    & $add '| --- | --- | --- |'
    $compare = $Check['compare']
    if ($compare -is [Collections.IDictionary] -and $compare['ran']) {
        $cases = { param($side) (@($side['failed']) + @($side['passed']) | ForEach-Object { ([string]$_) -replace '\|', '/' }) -join '; ' }
        & $add "| $($compare['bad']['ref']) (bad) | $($compare['bad']['status']) | $(& $cases $compare['bad']) |"
        & $add "| $($compare['fix']['ref']) (fix) | $($compare['fix']['status']) | $(& $cases $compare['fix']) |"
    } else {
        & $add '| both | not run | The comparison did not run. |'
    }
    & $add
    & $add '## 6. CI'
    & $add
    $ci = $Check['ci']
    & $add "State: $($ci['state']). $(@($ci['passed']).Count) passed, $(@($ci['failing']).Count) failing, $(@($ci['pending']).Count) pending, $(@($ci['approval']).Count) waiting for approval."
    & $add
    & $add '## 7. The checks'
    & $add
    foreach ($row in @($Check['rows'])) { & $add "- $(if ($row['ok']) { 'PASS' } else { 'FAIL' }): $($row['label']). $($row['detail'])" }
    & $add
    & $add '## 8. Review'
    & $add
    if (-not $review -or -not $review['ran']) { & $add "Automatic review: did not run$(if ($review -and $review['problem']) { " ($($review['problem']))" } else { ' (this Check record predates it)' }). Read the diff yourself." }
    elseif ($flagged.Count) { & $add 'Automatic review: **flagged**, see the warning at the top. It is a pattern match on the diff (a removed throw, an added bare return), so it can be wrong either way.' }
    else { & $add 'Automatic review: nothing matched. That is a pattern match, not a review: read the change as below.' }
    & $add
    & $add 'What a human checks before merging:'
    & $add
    & $add '- It fails closed. A missing or invalid setting, such as the payment gateway URL, must not let an order complete without payment authorisation. A throw that became a bare return is the red flag.'
    & $add '- The safe behaviour is explicit: a clear error with a safe message, or a simulated authorisation that is logged and flagged as simulated. Not a silent success.'
    & $add '- The regression test asserts that safe behaviour, not only that checkout stops failing.'
    & $add '- A test that was changed to pin the new behaviour passes by construction. Read what changed in it.'
    & $add '- The change is small, and the response and the log show no setting value, secret or stack trace.'
    & $add
    & $add '## What this does not show'
    & $add
    if (-not $Check['codeFix']) { & $add "- That Copilot fixed the code. On this lane the pull request targets the default branch, which already holds the fix for $($Check['bad']), so it can only add a test. The RollbackFix lane proves a code fix." }
    & $add '- That the fix is the best fix: a person still reads the change.'
    & $add '- That the test captures every way the release can fail: it holds the cases listed above and no others.'
    & $add '- That production is healthy: promotion is a separate card, and recovery is read from the app and its telemetry afterwards.'
    if ($Issue -and $Issue.hadFooter) { & $add '- The agent''s issue still carries the platform footer, which links to your SRE portal and holds your subscription ID. Edit it out before you share the issue.' }
    if ($Issue -and $Issue.bodyHadIdentifier) { & $add '- The agent''s issue body itself contained something that looks like an identifier. It was removed from the quote above; check the issue.' }
    return (($out -join "`n") + "`n")
}

function Get-FridayProveHandoffTemplate {
    # The issue body template in the hand-off skill: the first fenced text block, or $null.
    param([Parameter(Mandatory)][string]$RepoRoot)
    $path = Join-Path $RepoRoot 'config/acts/friday-prove/skills/friday-prove-handoff.md'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $text = (Get-Content -LiteralPath $path -Raw) -replace "`r`n", "`n"
    $match = [regex]::Match($text, '(?s)```text\n(.*?)\n```')
    if ($match.Success) { $match.Groups[1].Value } else { $null }
}

function Test-FridayProveHandoffTemplate {
    <#
    .SYNOPSIS
    Checks the issue body template leaves room: the approval card cannot be created when the escaped body is over about 4,000 characters, where
    each backtick, quotation mark or apostrophe counts as six. The skill asks for a filled body under 2,000 characters, so the template filled with a
    30-character value per placeholder must stay under that.
    #>
    param([AllowNull()][string]$Template)
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $Template) { return @('The hand-off skill has no issue body template (a fenced text block).') }
    $filled = [regex]::Replace($Template, '<[^<>\n]+>', { 'x' * 30 })
    if ($filled.Length -ge 2000) { $problems.Add("The template filled with 30-character values is $($filled.Length) characters; the skill asks for a body under 2,000, so shorten the template.") }
    if ($Template -match '[`"'']') { $problems.Add('The template holds a backtick, quotation mark or apostrophe; each counts six toward the approval card limit.') }
    foreach ($need in 'app/test/regression', 'must each fail on', 'Suspected cause', 'Incident marker') { if ($Template -cnotmatch [regex]::Escape($need)) { $problems.Add("The template does not mention '$need'.") } }
    if ($Template -match '(?i)subscription|tenant|azurewebsites|sre\.azure\.com|/subscriptions/') { $problems.Add('The template names an identifier it should keep out.') }
    return @($problems.ToArray())
}

function Get-SreFridayProveReadinessCheck {
    <#
    .SYNOPSIS
    Readiness rows for the prove depth, from reads only: the tools the proof runs on this machine, the app repository, and the hand-off template.
    Agent-side rows (the skill, the handler, the GitHub guard) are already reported by the shared ACTS and T12 rows.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext)
    $null = $SubscriptionId, $DataContext
    $row = { param([string]$Id, [string]$Status, [string]$Expected, [string]$Observed, [string]$Message, [bool]$Required = $true) @{ id = "T12-PROVE-$Id"; resourceId = ''; status = $Status; expected = $Expected; observed = $Observed; message = $Message; required = $Required } }
    $major = Get-FridayProveNodeMajor
    if ($null -ne $major -and $major -ge $script:MinimumNodeMajor) { & $row 'node' 'pass' "Node.js $script:MinimumNodeMajor or later" "Node.js $major" 'The proof runs the app repository''s own tests with node.' }
    else { & $row 'node' 'fail' "Node.js $script:MinimumNodeMajor or later" $(if ($null -eq $major) { 'not found' } else { "Node.js $major" }) "Install Node.js $script:MinimumNodeMajor or later: Check runs the app repository's tests with it." }
    if (Get-Command git -ErrorAction SilentlyContinue) { & $row 'git' 'pass' 'git on the path' 'found' 'Check and Promote use git to read the clone and its remote.' }
    else { & $row 'git' 'fail' 'git on the path' 'not found' 'Install git.' }
    $ghReady = $false
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $auth = Invoke-FridayProveTool -Tool gh -Arguments @('auth', 'status')
        $ghReady = ($auth.exitCode -eq 0)
        if ($ghReady) { & $row 'gh' 'pass' 'gh signed in' 'signed in' 'Check reads the pull request and its CI with gh. It never writes.' }
        else { & $row 'gh' 'fail' 'gh signed in' 'not signed in' 'A person runs gh auth login once. Check only reads pull requests, issues and CI.' }
    } else { & $row 'gh' 'fail' 'gh on the path' 'not found' 'Install the GitHub CLI (gh); Check reads the pull request and its CI with it.' }
    $repository = [string](Get-DemoSkinValue -Skin $Skin -Path 'release.appRepository' -Default '')
    if ($ghReady -and $repository) {
        $view = Invoke-FridayProveTool -Tool gh -Arguments @('repo', 'view', $repository, '--json', 'isPrivate,hasIssuesEnabled')
        $info = $null
        if ($view.exitCode -eq 0) { try { $info = $view.output | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $info = $null } }
        if (-not $info) { & $row 'repository' 'fail' 'repository readable with gh' 'not readable' 'gh could not read the app repository.' }
        elseif ($info['isPrivate'] -or -not $info['hasIssuesEnabled']) { & $row 'repository' 'fail' 'public, with Issues enabled' "private=$($info['isPrivate']), issues=$($info['hasIssuesEnabled'])" 'The release packages download anonymously and the agent''s issue needs Issues on.' }
        else { & $row 'repository' 'pass' 'public, with Issues enabled' 'public, Issues on' 'The hand-off issue can be created and the packages download.' }
    } else { & $row 'repository' 'pending' 'public, with Issues enabled' 'not read' 'Needs gh signed in; checked once it is.' $false }
    $template = @(Test-FridayProveHandoffTemplate -Template (Get-FridayProveHandoffTemplate -RepoRoot (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    if ($template.Count) { & $row 'handoff-template' 'fail' 'issue body template within the size limit' ($template -join ' ') 'Fix config/acts/friday-prove/skills/friday-prove-handoff.md.' }
    else { & $row 'handoff-template' 'pass' 'issue body template within the size limit' 'within the limit' 'A filled body stays under the approval card size limit.' }
}

Export-ModuleMember -Function Get-FridayProveDirectory, Get-FridayProveLane, Invoke-FridayProveTool, Protect-FridayProveText, Get-FridayProveNodeMajor, Assert-FridayProveClone,
ConvertTo-FridayProveCi, Get-FridayProvePullRequest, Get-FridayProveTestFile, Get-FridayProveCodeFile, Test-FridayProveCaseName, Invoke-FridayProveCompare, Get-FridayProveVerdict, Format-FridayProveTable,
Save-FridayProveCheck, Read-FridayProveCheck, Get-FridayPromotionProblem, Get-FridayProveFixRelease, Wait-FridayProvePackage, Get-FridayProveIssue, Find-FridayProvePullRequest, ConvertTo-FridayProveClock,
Format-FridayProveReviewLine, Format-FridayProveReviewWarning, Format-FridayProveEvidence, Get-FridayProveHandoffTemplate, Test-FridayProveHandoffTemplate, Get-SreFridayProveReadinessCheck
