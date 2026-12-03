#Requires -Version 7.4
# Offline checks for the Friday release prove depth (Invoke-FridayProve.ps1, SreFridayProve.psm1, config/acts/friday-prove, the runsheet fragment and the page).
# az, gh, git, node and the web are all mocked: nothing is sent to Azure or GitHub, and no test runs a real repository. The real runner is copied to a
# temporary folder so its .local records never touch this checkout.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($module in 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreFridayRelease', 'SreFridayProve', 'SreSlots', 'SreRunsheet') { Import-Module (Join-Path $root "scripts/lib/$module.psm1") -Force -DisableNameChecking }
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$githubHost = 'github.com'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Friday prove assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"; return }
    throw "Friday prove assertion failed: $Message (nothing was thrown; expected /$Pattern/)."
}
function Get-RepoText([string]$Path) { (Get-Content -LiteralPath (Join-Path $root $Path) -Raw) -replace "`r`n", "`n" }

$previousAz = Get-Item Function:\az -ErrorAction SilentlyContinue
$temps = [Collections.Generic.List[string]]::new()
function New-TempDirectory {
    $path = Join-Path ([IO.Path]::GetTempPath()) "friday-prove-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $path | Out-Null
    $temps.Add($path)
    $path
}

$testFile = 'app/test/regression/checkout-without-gateway.test.js'
$caseName = 'checkout succeeds when no payment gateway is configured'
$headSha = 'a1b2c3d4e5f60718293a4b5c6d7e8f9012345678'
$mergeSha = '0f1e2d3c4b5a69788796a5b4c3d2e1f001234567'
function New-ProveState {
    @{
        origin = 'https://example-user:example-token@example.com/example-owner/ticketing-app.git'; nodeVersion = 'v22.11.0'; ghAuthExit = 0
        pr = @{
            number = 7; title = 'Fix checkout when no payment gateway is set'; url = "https://$githubHost/example-owner/ticketing-app/pull/7"; state = 'OPEN'; isDraft = $false
            headRefOid = $headSha; baseRefName = 'main'; mergedAt = $null; mergeCommit = $null; createdAt = '2026-12-03T05:10:09Z'; author = @{ login = 'Copilot' }
            files = @(@{ path = 'app/payments.js'; additions = 2; deletions = 1 }, @{ path = $testFile; additions = 18; deletions = 0 })
            statusCheckRollup = @(@{ __typename = 'CheckRun'; name = 'test'; status = 'COMPLETED'; conclusion = 'SUCCESS' })
        }
        issue = @{
            number = 5; title = 'Permanent fix and regression test: checkout fails with HTTP 500'; url = "https://$githubHost/example-owner/ticketing-app/issues/5"; createdAt = '2026-12-03T05:10:00Z'
            body = "Incident marker: friday-prove v1.3.0 first-failure 2026-12-03 05:01 UTC`r`n`r`nWhat broke`r`nRelease v1.3.0 broke checkout. About 40 failed checkouts in 5 minutes.`r`n`r`n---`r`nThis issue was created by the agent. Tracked by the SRE agent here: https://sre.azure.com/#/agent/subscriptions/00000000-0000-0000-0000-000000000099/resourceGroups/rg-x"
            closedByPullRequestsReferences = @(@{ number = 7 })
        }
        repo = @{ isPrivate = $false; hasIssuesEnabled = $true }
        compare = @{
            bad = @{ ref = 'v1.3.0'; status = 'failed'; passed = @(); failed = @($caseName) }
            fix = @{ ref = 'refs/pull/7/head'; status = 'passed'; passed = @($caseName); failed = @() }
            ok = $true
        }
        compareExit = 0; compareStderr = ''; tags = @(); ancestorExit = 0; packageStatus = 200; configured = 'v1.3.0'; serving = 'v1.3.0'; mutations = 0
    }
}
$global:ProveCalls = [Collections.Generic.List[string]]::new()
$global:ProveState = New-ProveState
function global:gh {
    $global:ProveCalls.Add("gh $($args -join ' ')")
    $global:LASTEXITCODE = 0
    $s = $global:ProveState
    switch -Regex ("$($args[0]) $($args[1])") {
        '^pr view$' { return ($s.pr | ConvertTo-Json -Depth 10 -Compress) }
        '^issue view$' { return ($s.issue | ConvertTo-Json -Depth 10 -Compress) }
        '^repo view$' { return ($s.repo | ConvertTo-Json -Compress) }
        '^auth status$' { $global:LASTEXITCODE = $s.ghAuthExit; return }
        default { $global:LASTEXITCODE = 99; return 'unexpected gh call' }
    }
}
function global:node {
    $global:ProveCalls.Add("node $($args -join ' ') [in $(Split-Path -Leaf (Get-Location).Path)]")
    $global:LASTEXITCODE = 0
    $s = $global:ProveState
    if ($args[0] -eq '--version') { return $s.nodeVersion }
    if ($args[1] -eq 'compare') {
        $global:LASTEXITCODE = $s.compareExit
        if ($s.compareStderr) { return [Management.Automation.ErrorRecord]::new([Exception]::new($s.compareStderr), 'bank', 'NotSpecified', $null) }
        return ($s.compare | ConvertTo-Json -Depth 10 -Compress)
    }
    if ($args[1] -eq 'publish-fix') {
        $dry = $args -contains '--dry-run'
        if (-not $dry) { $s.tags += $s.fixTagToCreate; $s.mutations++ }
        return (@{ run = 1; version = '2.1.1'; tag = $s.fixTagToCreate; branch = 'bank-run/1'; commit = $mergeSha; dryRun = $dry } | ConvertTo-Json -Compress)
    }
    $global:LASTEXITCODE = 99
}
function global:git {
    $global:ProveCalls.Add("git $($args -join ' ')")
    $global:LASTEXITCODE = 0
    $s = $global:ProveState
    $rest = @($args | Select-Object -Skip 2)
    switch ($rest[0]) {
        'remote' { return $s.origin }
        'ls-remote' { $tag = ([string]$rest[-1]) -replace '^refs/tags/', ''; if ($s.tags -contains $tag) { return "abc123`trefs/tags/$tag" }; return }
        'fetch' { return }
        'merge-base' { $global:LASTEXITCODE = $s.ancestorExit; return }
        default { $global:LASTEXITCODE = 99 }
    }
}
function global:az {
    $global:ProveCalls.Add("az $($args -join ' ')")
    $global:LASTEXITCODE = 0
    $s = $global:ProveState
    $text = $args -join ' '
    if ($text -like 'account show*') { return (@{ id = '00000000-0000-0000-0000-000000000001'; tenantId = '00000000-0000-0000-0000-000000000002'; state = 'Enabled' } | ConvertTo-Json -Compress) }
    if ($text -like 'resource show --ids*') { return 'app-example.azurewebsites.net' }
    if ($text -like 'webapp config appsettings list*') { return (@(@{ name = 'WEBSITE_RUN_FROM_PACKAGE'; value = "https://$githubHost/example-owner/ticketing-app/releases/download/$($s.configured)/ticketing-app-$($s.configured).zip" }) | ConvertTo-Json -Compress -AsArray) }
    if ($text -like 'webapp config appsettings set*') {
        $s.mutations++
        $s.configured = [regex]::Match($text, '/releases/download/(v\d+\.\d+\.\d+)/').Groups[1].Value
        $s.serving = $s.configured
        return
    }
    $global:LASTEXITCODE = 99
}
function global:Invoke-WebRequest {
    $global:ProveCalls.Add("web $($args -join ' ')")
    $s = $global:ProveState
    if (($args -join ' ') -match '/healthz') { return [pscustomobject]@{ StatusCode = 200; Content = (@{ status = 'healthy'; version = $s.serving.TrimStart('v'); release = 'abc1234' } | ConvertTo-Json -Compress) } }
    [pscustomobject]@{ StatusCode = $s.packageStatus; Content = '' }
}

function New-ProveSkin([string]$Depth = 'prove') {
    $path = New-TestT12SkinFile -Root $root
    $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    if ($Depth) { $data.sre.fridayDepth = $Depth }
    [IO.File]::WriteAllText($path, ($data | ConvertTo-Json -Depth 20))
    $temps.Add($path)
    $path
}

try {
    # ---- lanes ----
    $rollback = Get-FridayProveLane -BadVersion 'v1.3.0'
    Check ($rollback.lane -ceq 'Rollback' -and $rollback.bad -ceq 'v1.3.0' -and -not $rollback.baseBranch -and -not $rollback.fixTag) 'The default lane is Rollback and its bad build is the skin''s release.badVersion'
    $bank = Get-FridayProveLane -Lane Bank -BankRun 4
    Check ($bank.bad -ceq 'v2.4.0' -and $bank.fixTag -ceq 'v2.4.1' -and $bank.baseBranch -ceq 'bank-run/4') 'The Bank lane names the bad build v2.N.0, the fix v2.N.1 and the base branch bank-run/N'
    Throws { Get-FridayProveLane -Lane Bank } 'needs -BankRun' 'The Bank lane needs a run number'
    Throws { Get-FridayProveLane -Lane Bank -BankRun 4 -FixVersion 'v2.5.1' } 'does not match run 4' 'A fix tag from another run is refused'
    Throws { Get-FridayProveLane -BadVersion 'v1.3.0' -FixVersion 'v1.3.0' } 'cannot be the bad release' 'The fix cannot be the bad release'
    Throws { Get-FridayProveLane -BadVersion 'main' } 'must look like v1.2.3' 'A branch name is not a release tag'

    # ---- text that must never reach a room ----
    $dirty = 'see https://user:secret@example.com/o/r, /subscriptions/00000000-0000-0000-0000-000000000099/resourceGroups/rg-x/providers/y, app-x-1234abcd.azurewebsites.net and https://sre.azure.com/#/agent/z'
    $clean = Protect-FridayProveText $dirty
    Check ($clean -notmatch 'secret|000000000099|rg-x|azurewebsites|sre\.azure\.com') "Credentials, subscription paths, GUIDs, app hosts and portal links are removed: $clean"
    Check ($clean -match 'https://example\.com/o/r') 'The rest of the text is kept'

    # ---- CI state ----
    $ci = { param($rollup) (ConvertTo-FridayProveCi -Rollup $rollup).state }
    Check ((& $ci @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'SUCCESS' }, @{ name = 'lint'; status = 'COMPLETED'; conclusion = 'SKIPPED' })) -ceq 'passed') 'Successful and skipped checks pass'
    Check ((& $ci @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'SUCCESS' }, @{ name = 'lint'; status = 'COMPLETED'; conclusion = 'FAILURE' })) -ceq 'failed') 'One failing check is red'
    Check ((& $ci @(@{ name = 'test'; status = 'IN_PROGRESS'; conclusion = '' })) -ceq 'pending') 'A running check is pending'
    Check ((& $ci @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'ACTION_REQUIRED' })) -ceq 'approval') 'A workflow held for approval is its own state'
    Check ((& $ci @()) -ceq 'none' -and (& $ci $null) -ceq 'none') 'No checks reported is none, never a pass'
    Check ((& $ci @(@{ context = 'ci/legacy'; state = 'SUCCESS' })) -ceq 'passed' -and (& $ci @(@{ context = 'ci/legacy'; state = 'FAILURE' })) -ceq 'failed' -and (& $ci @(@{ context = 'ci/legacy'; state = 'PENDING' })) -ceq 'pending') 'Status contexts are read the same way'

    # ---- the verdict: the happy path and every failure path ----
    $pr = {
        param([hashtable]$Override = @{})
        $base = [pscustomobject]@{ number = 7; state = 'OPEN'; isDraft = $true; baseRefName = 'main'; headSha = $headSha; files = @('app/payments.js', $testFile); ci = ConvertTo-FridayProveCi -Rollup @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'SUCCESS' }) }
        foreach ($key in $Override.Keys) { $base.$key = $Override[$key] }
        $base
    }
    $good = @{ ran = $true; exitCode = 0; ok = $true; problem = ''; bad = @{ ref = 'v1.3.0'; status = 'failed'; passed = @(); failed = @($caseName) }; fix = @{ ref = 'refs/pull/7/head'; status = 'passed'; passed = @($caseName); failed = @() } }
    $verdict = Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr) -Compare $good
    Check ($verdict.passed -and @($verdict.rows | Where-Object { -not $_.ok }).Count -eq 0 -and @($verdict.rows).Count -eq 5) 'A test that fails on the bad build and passes on the fix, with green CI, is proven'
    $table = (Format-FridayProveTable -Verdict $verdict) -join "`n"
    Check ($table -match 'PASS +Regression test in the pull request +app/test/regression/checkout-without-gateway\.test\.js' -and $table -match [regex]::Escape("1 case(s) fail: $caseName") -and $table -match 'PROVEN:') 'The table is plain text and names the test and the failing case'

    $noTest = Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr @{ files = @('app/payments.js', 'app/test/payments.test.js', 'app/test/regression/example.test.js') }) -Compare $null -CompareSkipped 'there is no regression test to run'
    $noTestRow = $noTest.rows | Where-Object id -eq 'test-present'
    Check (-not $noTest.passed -and -not $noTestRow.ok -and $noTestRow.detail -match 'carries no test under app/test/regression' -and $noTestRow.detail -match 'added elsewhere \(app/test/payments\.test\.js\)' -and $noTestRow.next -match 'ask(ing)? Copilot') 'A pull request without a regression test fails, names tests added elsewhere and says what to do (the example does not count)'
    Check (-not ($noTest.rows | Where-Object id -eq 'fails-on-bad').ok -and ($noTest.rows | Where-Object id -eq 'fails-on-bad').detail -match 'no regression test to run') 'With no test, the comparison is not run and not claimed'

    $useless = $good.Clone(); $useless.bad = @{ ref = 'v1.3.0'; status = 'passed'; passed = @($caseName); failed = @() }; $useless.ok = $false
    $uselessVerdict = Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr) -Compare $useless
    $uselessRow = $uselessVerdict.rows | Where-Object id -eq 'fails-on-bad'
    Check (-not $uselessVerdict.passed -and -not $uselessRow.ok -and $uselessRow.detail -match 'passes on the bad build.*proves nothing' -and $uselessRow.next -match 'fails on the build with the incident') 'A test that passes on the bad build is a useless test: not proven, with the next step'
    $loads = $good.Clone(); $loads.bad = @{ ref = 'v1.3.0'; status = 'failed'; passed = @(); failed = @('test/regression/checkout-without-gateway.test.js') }
    $loadRow = (Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr) -Compare $loads).rows | Where-Object id -eq 'fails-on-bad'
    Check (-not $loadRow.ok -and $loadRow.detail -match 'file failed to run' -and $loadRow.next -match 'not the incident') 'A test file that fails to load on the bad build is not a failing case'
    $fixFails = $good.Clone(); $fixFails.fix = @{ ref = 'refs/pull/7/head'; status = 'failed'; passed = @(); failed = @($caseName) }
    $fixRow = (Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr) -Compare $fixFails).rows | Where-Object id -eq 'passes-on-fix'
    Check (-not $fixRow.ok -and $fixRow.next -match 'do not merge') 'A fix that fails its own test is not proven'
    $notRun = Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr) -Compare @{ ran = $false; problem = 'Install dependencies first' }
    Check (-not $notRun.passed -and (($notRun.rows | Where-Object id -eq 'fails-on-bad').detail -match 'could not run: Install dependencies first')) 'A comparison that could not run proves nothing'
    foreach ($case in @(
        @{ rollup = @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'FAILURE' }); pattern = 'CI is red: test' }
        @{ rollup = @(@{ name = 'test'; status = 'QUEUED'; conclusion = '' }); pattern = 'Still running: test' }
        @{ rollup = @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'ACTION_REQUIRED' }); pattern = 'Waiting for approval' }
        @{ rollup = @(); pattern = 'No CI result is reported yet' })) {
        $v = Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr @{ ci = (ConvertTo-FridayProveCi -Rollup $case.rollup) }) -Compare $good
        $row = $v.rows | Where-Object id -eq 'ci'
        Check (-not $v.passed -and -not $row.ok -and $row.detail -match $case.pattern -and $row.next) "CI that is not green blocks the proof: $($case.pattern)"
    }
    $bankLane = Get-FridayProveLane -Lane Bank -BankRun 1
    $wrongBase = Get-FridayProveVerdict -Lane $bankLane -PullRequest (& $pr) -Compare $good
    Check (-not $wrongBase.passed -and (($wrongBase.rows | Where-Object id -eq 'base-branch').detail -match 'expected bank-run/1')) 'On the Bank lane a pull request against main is not the one to prove'
    Check ((Get-FridayProveVerdict -Lane $bankLane -PullRequest (& $pr @{ baseRefName = 'bank-run/1' }) -Compare $good).passed) 'On the Bank lane the base branch must be bank-run/N'
    Check (-not (Get-FridayProveVerdict -Lane $rollback -PullRequest (& $pr @{ state = 'CLOSED' }) -Compare $good).passed) 'A pull request closed without merging is not proven'

    # ---- the comparison and the clone ----
    $clone = New-TempDirectory
    New-Item -ItemType Directory -Path (Join-Path $clone 'app/scripts'), (Join-Path $clone 'app/node_modules') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $clone 'app/scripts/bank.mjs'), '// stub')
    $global:ProveState = New-ProveState
    $origin = Assert-FridayProveClone -AppClone $clone -Repository 'example-owner/ticketing-app'
    Check ($origin -match 'example\.com/example-owner/ticketing-app') 'A clone whose origin is the skin''s repository is accepted'
    $global:ProveState.origin = "https://$githubHost/someone-else/ticketing-app.git"
    Throws { Assert-FridayProveClone -AppClone $clone -Repository 'example-owner/ticketing-app' } 'not example-owner/ticketing-app' 'A clone of another repository is refused'
    $global:ProveState = New-ProveState
    $global:ProveState.nodeVersion = 'v20.1.0'
    Throws { Assert-FridayProveClone -AppClone $clone -Repository 'example-owner/ticketing-app' } 'Node\.js 22 or later' 'An old node is refused'
    $global:ProveState = New-ProveState
    Remove-Item -LiteralPath (Join-Path $clone 'app/node_modules')
    Throws { Assert-FridayProveClone -AppClone $clone -Repository 'example-owner/ticketing-app' } 'npm ci --ignore-scripts' 'A clone with no dependencies says how to install them'
    New-Item -ItemType Directory -Path (Join-Path $clone 'app/node_modules') | Out-Null

    $global:ProveCalls.Clear()
    $compared = Invoke-FridayProveCompare -AppClone $clone -Bad 'v1.3.0' -Fix 'refs/pull/7/head' -Remote $origin
    $compareCall = @($global:ProveCalls | Where-Object { $_ -like 'node scripts/bank.mjs compare*' })
    Check ($compared.ran -and $compared.ok -and $compared.bad.failed[0] -ceq $caseName -and $compared.fix.status -ceq 'passed') 'The comparison result is read from the app repository''s JSON'
    Check ($compareCall.Count -eq 1 -and $compareCall[0] -like '*--bad v1.3.0 --fix refs/pull/7/head --tests-from fix --remote https://example-user:example-token@example.com/example-owner/ticketing-app.git --json*' -and $compareCall[0].EndsWith('[in app]')) ("It runs bank.mjs compare from the clone's app folder with the origin URL, never the word origin: " + ($compareCall -join ' | '))
    $global:ProveState.compareExit = 1
    $global:ProveState.compareStderr = 'git fetch failed for https://example-user:example-token@example.com/example-owner/ticketing-app.git: could not read'
    $failed = Invoke-FridayProveCompare -AppClone $clone -Bad 'v1.3.0' -Fix 'refs/pull/7/head' -Remote $origin
    Check (-not $failed.ran -and $failed.problem -match 'git fetch failed' -and $failed.problem -notmatch 'example-token') 'A comparison that cannot run says why, with credentials removed'

    # ---- gh is read-only ----
    $global:ProveState = New-ProveState
    $global:ProveCalls.Clear()
    $read = Get-FridayProvePullRequest -Repository 'example-owner/ticketing-app' -Number 7
    Check ($read.number -eq 7 -and $read.headSha -ceq $headSha -and $read.files -contains $testFile -and $read.ci.state -ceq 'passed' -and $read.author -ceq 'Copilot' -and -not $read.mergeCommit) 'A pull request is read into state, head commit, base, files and CI'
    $issueRead = Get-FridayProveIssue -Repository 'example-owner/ticketing-app' -Number 5
    Check ($issueRead.hadFooter -and $issueRead.body -match 'Incident marker' -and $issueRead.body -notmatch 'This issue was created by|sre\.azure\.com|000000000099' -and $issueRead.pullRequests -contains 7) 'The agent''s issue is read with the platform footer cut off, and its pull request found'
    $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }; $global:ProveState.pr.state = 'MERGED'
    Check ((Get-FridayProvePullRequest -Repository 'example-owner/ticketing-app' -Number 7).mergeCommit -ceq $mergeSha) 'A merged pull request carries its merge commit'
    $allowed = @($global:ProveCalls | Where-Object { $_ -like 'gh *' } | ForEach-Object { ($_ -split ' ')[1..2] -join ' ' } | Select-Object -Unique)
    Check (@($allowed | Where-Object { $_ -notin 'pr view', 'issue view' }).Count -eq 0) 'The reads used only gh pr view and gh issue view'
    $source = (Get-RepoText 'scripts/lib/SreFridayProve.psm1') + (Get-RepoText 'scripts/Invoke-FridayProve.ps1')
    $ghVerbs = @([regex]::Matches($source, "-Tool gh -Arguments @\('(\w+)', '(\w+)'") | ForEach-Object { "$($_.Groups[1].Value) $($_.Groups[2].Value)" } | Select-Object -Unique)
    Check ($ghVerbs.Count -ge 3 -and @($ghVerbs | Where-Object { $_ -notin 'pr view', 'issue view', 'repo view', 'auth status' }).Count -eq 0) "The code calls gh only to read: $($ghVerbs -join ', ')"
    Check ($source -notmatch "'merge'|pr merge|issue comment|gh api|--method|-X POST") 'Nothing in the runner or its module merges, comments or calls a write API'

    # ---- the real runner, in a copy of the repo ----
    $fixture = New-TempDirectory
    Copy-Item -LiteralPath (Join-Path $root 'scripts') -Destination (Join-Path $fixture 'scripts') -Recurse
    Copy-Item -LiteralPath (Join-Path $root 'config') -Destination (Join-Path $fixture 'config') -Recurse
    $runner = Join-Path $fixture 'scripts/Invoke-FridayProve.ps1'
    $skinPath = New-ProveSkin
    $run = {
        param([hashtable]$Arguments)
        $global:LASTEXITCODE = 0
        $captured = & $runner -SkinPath $skinPath @Arguments *>&1
        [pscustomobject]@{ text = (@($captured | ForEach-Object { $_.ToString() }) -join "`n"); exit = $global:LASTEXITCODE }
    }
    $checkArgs = @{ Action = 'Check'; PullRequest = 7; AppClone = $clone }
    $promoteArgs = @{ Action = 'Promote'; PullRequest = 7; AppClone = $clone; SubscriptionId = $subscription; TenantId = $tenant }
    $recordPath = Join-Path $fixture '.local/friday-prove/check.json'

    Throws { & $runner -SkinPath (New-ProveSkin 'blind') -Action Check -PullRequest 7 -AppClone $clone } 'does not set sre\.fridayDepth to prove' 'A skin for another depth is refused'
    Throws { & $runner -SkinPath (New-ProveSkin '') -Action Status -PullRequest 7 } 'does not set sre\.fridayDepth to prove' 'The default (rollback) skin is refused'
    Throws { & $runner -SkinPath $skinPath -Action Check -AppClone $clone } 'needs -PullRequest' 'Check needs a pull request number'

    # Check: proven
    $global:ProveState = New-ProveState
    $global:ProveCalls.Clear()
    $result = & $run $checkArgs
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable
    Check ($result.exit -eq 0 -and $result.text -match 'PROVEN: the test fails on the bad build' -and $record.passed -and $record.headSha -ceq $headSha -and $record.pullRequest -eq 7 -and $record.bad -ceq 'v1.3.0' -and $record.lane -ceq 'Rollback') 'Check records a pass for the pull request and its head commit and exits 0'
    Check ($result.text -match 'PASS +CI on the pull request' -and $result.text -match 'PASS +Test passes on the fix') 'Check prints the plain evidence table'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'az *' }).Count -eq 0) 'Check makes no Azure call'
    Check ($result.text -notmatch 'example-token') 'Check never prints the remote''s credentials'
    $reread = Read-FridayProveCheck -RepoRoot $fixture
    Check ($reread['utc'] -is [string] -and $reread['utc'] -match '^\d{4}-\d{2}-\d{2}T' -and $reread['pr']['createdAt'] -is [string] -and $reread['pr']['createdAt'] -ceq '2026-12-03T05:10:09.0000000+00:00') 'Times in the proof record come back as UTC ISO strings, not culture-formatted dates'

    # Check: the failure paths
    $global:ProveState = New-ProveState
    $global:ProveState.pr.files = @(@{ path = 'app/payments.js' }, @{ path = 'app/test/payments.test.js' })
    $global:ProveCalls.Clear()
    $result = & $run $checkArgs
    Check ($result.exit -eq 1 -and $result.text -match 'NOT PROVEN' -and $result.text -match 'carries no test under app/test/regression' -and @($global:ProveCalls | Where-Object { $_ -like '*bank.mjs compare*' }).Count -eq 0 -and -not (Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable).passed) 'A pull request with no regression test exits 1, runs no comparison and records not proven'
    $global:ProveState = New-ProveState
    $global:ProveState.compare.bad = @{ ref = 'v1.3.0'; status = 'passed'; passed = @($caseName); failed = @() }
    $global:ProveState.compareExit = 1
    $result = & $run $checkArgs
    Check ($result.exit -eq 1 -and $result.text -match 'passes on the bad build.*proves nothing') 'A test that passes on the bad build exits 1 and says it is useless'
    $global:ProveState = New-ProveState
    $global:ProveState.pr.statusCheckRollup = @(@{ __typename = 'CheckRun'; name = 'test'; status = 'COMPLETED'; conclusion = 'FAILURE' })
    $result = & $run $checkArgs
    Check ($result.exit -eq 1 -and $result.text -match 'CI is red: test' -and $result.text -match 'PASS +Test passes on the fix') 'Red CI exits 1 even when the test fails then passes'
    $global:ProveState = New-ProveState
    $global:ProveState.compareExit = 1; $global:ProveState.compareStderr = 'Install dependencies first'
    $result = & $run $checkArgs
    Check ($result.exit -eq 1 -and $result.text -match 'could not run: Install dependencies first') 'A comparison that cannot run exits 1'
    $global:ProveState = New-ProveState
    $global:ProveState.origin = "https://$githubHost/someone-else/ticketing-app.git"
    Throws { & $runner -SkinPath $skinPath @checkArgs } 'Refusing to run the proof against another repository' 'Check refuses a clone of another repository'

    # Status: while Copilot works
    $global:ProveState = New-ProveState
    $global:ProveState.issue.closedByPullRequestsReferences = @()
    $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
    Check ($result.exit -eq 0 -and $result.text -match 'has not opened a pull request for issue #5 yet' -and $result.text -match '3 to 5 minutes') 'Status says plainly that Copilot has no pull request yet and what to expect'
    $global:ProveState = New-ProveState
    $global:ProveState.pr.statusCheckRollup = @()
    $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
    Check ($result.text -match 'pull request #7 is open' -and $result.text -match 'regression test: app/test/regression/checkout-without-gateway\.test\.js' -and $result.text -match 'CI: none' -and $result.text -match 'Approve and run workflows') 'Status finds the pull request from the issue and says GitHub may be holding the workflows'
    $global:ProveState = New-ProveState
    $result = & $run @{ Action = 'Status'; PullRequest = 7 }
    Check ($result.text -match 'Next: Invoke-FridayProve\.ps1 -Action Check -PullRequest 7') 'Status points to Check when the test and CI are there'

    # Evidence
    $global:ProveState = New-ProveState
    $null = & $run $checkArgs
    $release = Join-Path $fixture '.local/friday-release'
    New-Item -ItemType Directory -Path $release -Force | Out-Null
    $events = @{ releaseApplied = '2026-12-03T05:00:00Z'; badServing = '2026-12-03T05:01:47Z'; firstFailure = '2026-12-03T05:01:50Z'; alertFired = '2026-12-03T05:03:30Z'; cardPending = '2026-12-03T05:05:10Z'; healthyAgain = '2026-12-03T05:09:00Z' }
    [IO.File]::WriteAllText((Join-Path $release 'current.json'), (@{ runId = 'x'; state = 'running'; events = $events; trafficLog = (Join-Path $release 'traffic.csv') } | ConvertTo-Json -Depth 5))
    [IO.File]::WriteAllLines((Join-Path $release 'traffic.csv'), @('utc,status', '2026-12-03T05:00:30Z,200', '2026-12-03T05:02:00Z,500', '2026-12-03T05:02:05Z,500', '2026-12-03T05:09:30Z,200'))
    $result = & $run @{ Action = 'Evidence'; IssueNumber = 5 }
    $evidencePath = Join-Path $fixture '.local/prove-evidence.md'
    $evidence = (Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n"
    Check ($result.exit -eq 0 -and $evidence -match '\*\*PROVEN\.\*\*' -and $evidence -match '## 1\. The incident' -and $evidence -match '## 5\. Fail, then pass') 'Evidence writes .local/prove-evidence.md with its sections'
    Check ($evidence -match '\| 05:01:47 \| \+1:47 \| bad release serving \|' -and $evidence -match 'saw 2 failed checkouts out of 4') 'The incident timeline and the failed checkout count come from the run record'
    Check ($evidence -match 'Incident marker: friday-prove v1\.3\.0' -and $evidence -match 'checkout-without-gateway\.test\.js' -and $evidence -match [regex]::Escape($caseName) -and $evidence -match 'v1\.3\.0 \(bad\) \| failed' -and $evidence -match 'refs/pull/7/head \(fix\) \| passed' -and $evidence -match 'opened 9 seconds after the issue') 'It quotes the agent, names the test and cases, shows fail then pass and the hand-off time'
    Check ($evidence -notmatch '000000000099|sre\.azure\.com|This issue was created by|example-token|/subscriptions/' -and $evidence -notmatch '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}') 'The evidence holds no subscription ID, portal link, footer or credential'
    Check ($result.text -match 'platform footer' -and $evidence -match 'still carries the platform footer') 'Evidence warns that the issue still has the footer with the subscription ID'
    Check ($evidence.Length -lt 6000 -and @($evidence -split "`n").Count -lt 80) 'The summary stays about one page'
    $global:ProveState = New-ProveState
    $global:ProveState.pr.statusCheckRollup = @(@{ __typename = 'CheckRun'; name = 'test'; status = 'COMPLETED'; conclusion = 'FAILURE' })
    $null = & $run $checkArgs
    $null = & $run @{ Action = 'Evidence' }
    Check ((Get-Content -LiteralPath $evidencePath -Raw) -match 'NOT PROVEN YET') 'Evidence says so when the proof did not pass'
    Remove-Item -LiteralPath $recordPath
    Throws { & $runner -SkinPath $skinPath -Action Evidence } 'Run -Action Check first' 'Evidence needs a proof record'

    # Promote: the refusals, each changing nothing
    $mutations = { @($global:ProveCalls | Where-Object { $_ -like 'az webapp config appsettings set*' -or ($_ -like 'node*publish-fix*' -and $_ -notlike '*--dry-run*') }).Count }
    $prepare = { param([scriptblock]$Adjust) $global:ProveState = New-ProveState; $null = & $run $checkArgs; $global:ProveCalls.Clear(); if ($Adjust) { & $Adjust }; $global:ProveState.fixTagToCreate = 'v1.4.0' }
    $merge = { $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha } }
    Remove-Item -LiteralPath $recordPath -ErrorAction SilentlyContinue
    $global:ProveState = New-ProveState; $global:ProveCalls.Clear()
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } 'no proof record\. Run -Action Check first' 'Promote refuses with no Check'
    & $prepare { $global:ProveState.pr.statusCheckRollup = @(); $global:ProveState.pr.state = 'OPEN' }
    $null = & $run $checkArgs
    & $merge
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } 'last Check did not pass \(CI on the pull request\)' 'Promote refuses when the last Check did not pass'
    & $prepare { }
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } 'never merges' 'Promote refuses a pull request nobody has merged'
    Check ((& $mutations) -eq 0) 'Nothing changed when Promote refused for an unmerged pull request'
    & $prepare { }
    & $merge; $global:ProveState.pr.headRefOid = 'ffffffffffffffffffffffffffffffffffffffff'
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } 'new commits since Check passed' 'Promote refuses when the pull request changed after Check'
    & $prepare { }
    & $merge
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 } '-ConfirmPromotion' 'Promote needs the explicit confirmation switch'
    Throws { & $runner -SkinPath $skinPath @promoteArgs -ConfirmPromotion } 'Give -FixVersion' 'The Rollback lane needs the fix tag'
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } '(?s)does not exist yet.*git tag v1\.4\.0.*Then run Promote again' 'A missing fix tag on the Rollback lane says how to create it, and changes nothing'
    Check ((& $mutations) -eq 0) 'Nothing changed in any of those refusals'
    $global:ProveState.tags = @('v1.4.0'); $global:ProveState.ancestorExit = 1
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.4.0 -ConfirmPromotion } 'does not contain the merged fix' 'A fix release that lacks the merged fix is refused'
    Check ((& $mutations) -eq 0) 'Nothing changed for a release without the fix'
    Throws { & $runner -SkinPath $skinPath @promoteArgs -FixVersion v1.3.0 -ConfirmPromotion } 'cannot be the bad release' 'The fix cannot be the bad release'
    Throws { & $runner -SkinPath $skinPath -Action Promote -PullRequest 7 -AppClone $clone -FixVersion v1.4.0 -ConfirmPromotion } 'needs -SubscriptionId and -TenantId' 'Promote needs the Azure context'

    # Promote: the preview and the real run (Rollback lane)
    & $prepare { }
    & $merge; $global:ProveState.tags = @('v1.4.0')
    $result = & $run ($promoteArgs + @{ FixVersion = 'v1.4.0'; Scope = 'Both'; WhatIf = $true })
    Check ($result.exit -eq 0 -and (& $mutations) -eq 0 -and $global:ProveState.configured -ceq 'v1.3.0' -and @($global:ProveCalls | Where-Object { $_ -like 'az webapp config appsettings list*' }).Count -eq 1) 'A preview needs no confirmation switch, reads the app and changes nothing'
    $result = & $run ($promoteArgs + @{ FixVersion = 'v1.4.0'; Scope = 'Both'; ConfirmPromotion = $true })
    $sets = @($global:ProveCalls | Where-Object { $_ -like 'az webapp config appsettings set*' })
    Check ($result.exit -eq 0 -and $sets.Count -eq 1 -and $sets[0] -like "*WEBSITE_RUN_FROM_PACKAGE=https://$githubHost/example-owner/ticketing-app/releases/download/v1.4.0/ticketing-app-v1.4.0.zip -o none*" -and $global:ProveState.configured -ceq 'v1.4.0') 'A confirmed promotion makes one change: WEBSITE_RUN_FROM_PACKAGE to the fix release, printing no settings'
    $records = @(Get-ChildItem -LiteralPath (Join-Path $fixture '.local/friday-prove') -Filter 'promotion-*.json' | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable })
    $recorded = @($records | Where-Object { @($_.steps) -contains 'healthy on v1.4.0' })
    Check ($result.text -match 'The app serves v1\.4\.0' -and $recorded.Count -eq 1) ('It waits for the fix to serve and records the promotion: ' + $result.text)
    Check ($recorded[0].previousVersion -ceq 'v1.3.0' -and $recorded[0].fixTag -ceq 'v1.4.0') 'The record keeps the version the app ran before'
    Check (@($records | Where-Object { $_['error'] -match 'does not exist yet|does not contain the merged fix' }).Count -ge 1) 'A refusal after the plan is recorded too, with its reason'
    $global:ProveCalls.Clear()
    $again = & $run ($promoteArgs + @{ FixVersion = 'v1.4.0'; Scope = 'Both'; ConfirmPromotion = $true })
    Check ($again.text -match 'already configured for v1\.4\.0' -and (& $mutations) -eq 0) 'A second promotion finds the app already on the fix and changes nothing'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'gh *' } | Where-Object { $_ -notmatch '^gh (pr|issue|repo) view ' }).Count -eq 0) 'Promote only reads GitHub'
    & $prepare { }
    & $merge; $global:ProveState.tags = @('v1.4.0')
    $releaseOnly = & $run ($promoteArgs + @{ FixVersion = 'v1.4.0'; ConfirmPromotion = $true; Scope = 'Release' })
    Check ($releaseOnly.text -match 'click Approve on its second card' -and $releaseOnly.text -match 'Do not do both' -and (& $mutations) -eq 0) 'Scope Release leaves the app for the agent''s second card, and says not to do both'

    # Promote: the Bank lane tags the fix with publish-fix
    $bankArgs = @{ Lane = 'Bank'; BankRun = 1; Scope = 'Release' }
    & $prepare { }
    $global:ProveState.pr.baseRefName = 'bank-run/1'
    $global:ProveState.compare.bad.ref = 'v2.1.0'
    $global:ProveState.fixTagToCreate = 'v2.1.1'
    $global:ProveCalls.Clear()
    $null = & $run ($checkArgs + $bankArgs)
    Check ((Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable).bad -ceq 'v2.1.0' -and (Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable).passed) 'Check on the Bank lane proves bank-run/N against v2.N.0'
    & $merge
    $preview = & $run ($promoteArgs + $bankArgs + @{ WhatIf = $true })
    $dry = @($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' })
    Check ($dry.Count -eq 1 -and $dry[0] -like '*--run 1 --remote https://*--json --dry-run*' -and $preview.text -match 'Nothing was pushed' -and $global:ProveState.tags.Count -eq 0) 'A Bank preview runs publish-fix with --dry-run and pushes nothing'
    $global:ProveCalls.Clear()
    $real = & $run ($promoteArgs + $bankArgs + @{ ConfirmPromotion = $true })
    $tagged = @($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' })
    Check ($real.exit -eq 0 -and $tagged.Count -eq 1 -and $tagged[0] -notlike '*--dry-run*' -and $global:ProveState.tags -contains 'v2.1.1' -and $real.text -match 'Tagged v2\.1\.1 on bank-run/1') 'A confirmed Bank promotion tags the fix with publish-fix'
    $global:ProveCalls.Clear()
    $null = & $run ($promoteArgs + $bankArgs + @{ ConfirmPromotion = $true })
    Check (@($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' }).Count -eq 0) 'A tag that already exists is not made again'
    Throws { & $runner -SkinPath $skinPath @promoteArgs -Lane Bank -BankRun 1 -FixVersion v2.9.1 -ConfirmPromotion } 'does not match run 1' 'A fix tag from another run is refused'

    # The package wait
    $global:ProveState = New-ProveState
    $settings = Get-SreReleaseSettings -Skin (Get-DemoSkin -Path $skinPath -RepoRoot $root) -SubscriptionId $subscription
    Check (Wait-FridayProvePackage -Settings $settings -Tag 'v1.4.0' -TimeoutMinutes 0 -PollSeconds 1) 'The wait returns as soon as the package downloads'
    $global:ProveState.packageStatus = 404
    Check (-not (Wait-FridayProvePackage -Settings $settings -Tag 'v1.4.0' -TimeoutMinutes 0 -PollSeconds 1)) 'The wait gives up when the package never appears'

    # ---- readiness rows ----
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
    $global:ProveState = New-ProveState
    $rows = @(Get-SreFridayProveReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    $keys = 'id', 'resourceId', 'status', 'expected', 'observed', 'message', 'required'
    Check ($rows.Count -eq 5 -and @($rows | Where-Object { $_.id -cnotlike 'T12-PROVE-*' }).Count -eq 0 -and @($rows | Where-Object { $r = $_; @($keys | Where-Object { -not $r.ContainsKey($_) }).Count }).Count -eq 0) 'The readiness hook returns rows with the shared keys and T12-PROVE- ids'
    Check (@($rows | Where-Object status -ne 'pass').Count -eq 0) ('Every row passes with node, git, gh and a public repository with Issues on: ' + (@($rows | Where-Object status -ne 'pass' | ForEach-Object { "$($_.id)=$($_.status) $($_.observed)" }) -join '; '))
    $shared = @(Get-SreSlotReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null -RepoRoot $root)
    Check ($shared.Count -eq 5 -and @($shared | Where-Object id -like '*readiness-shape').Count -eq 0) 'The shared slot machinery finds the hook and accepts every row'
    $global:ProveState.nodeVersion = 'v20.0.0'; $global:ProveState.ghAuthExit = 1
    $bad = @(Get-SreFridayProveReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    Check (($bad | Where-Object id -eq 'T12-PROVE-node').status -ceq 'fail' -and ($bad | Where-Object id -eq 'T12-PROVE-gh').status -ceq 'fail' -and ($bad | Where-Object id -eq 'T12-PROVE-repository').status -ceq 'pending' -and -not ($bad | Where-Object id -eq 'T12-PROVE-repository').required) 'An old node and a gh that is not signed in fail; the repository row waits'
    $global:ProveState = New-ProveState; $global:ProveState.repo = @{ isPrivate = $true; hasIssuesEnabled = $true }
    Check ((Get-SreFridayProveReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null | Where-Object id -eq 'T12-PROVE-repository').status -ceq 'fail') 'A private app repository fails: the release packages download anonymously'

    # ---- the hand-off content ----
    $config = Get-SreSlotConfiguration -Skin $skin -SubscriptionId $subscription -ReleaseHandlerName 'ticketing-release-investigator' -RepoRoot $root
    $handoff = @($config.skills | Where-Object name -ceq 'friday-prove-handoff')
    Check ($handoff.Count -eq 1 -and $config.slots -contains 'friday-prove' -and $config.instructions['friday-prove'] -match 'friday-prove-handoff') 'The prove slot renders its skill and its handler instructions'
    Check ($config.policy.ask.Count -eq 0 -and $config.policy.deny.Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $root 'config/acts/friday-prove/tool-policy.json'))) 'The slot adds no tool policy: the GitHub ask rules in config/t12 stay the only ones'
    $guard = Get-RepoText 'config/t12/tool-policy.json'
    Check ($guard -match '"\*Github\*"' -and $guard -match '"bash\(gh \*\)"') 'The GitHub ask policy the hand-off relies on is still in place'
    $skill = $handoff[0].content
    Check ($skill -match 'Every GitHub write needs a person''s approval' -and $skill -match 'one CreateGithubIssue call with the assignee copilot' -and $skill -match 'no pull request tool and no GitHub credential') 'The skill keeps GitHub writes behind approval and says the agent has no pull request tool or credential'
    Check ($skill -match 'app/test/regression/<short-incident-name>\.test\.js' -and $skill -match 'must each fail on' -and $skill -match 'Suspected cause' -and $skill -match 'Top application frame' -and $skill -match 'bank-run/N') 'The issue asks for a permanent fix with a regression test in app/test/regression, the failing cases, the evidence and the suspected file and line'
    Check ($skill -match 'Under 2,000 characters' -and $skill -match 'at most 20 backticks' -and $skill -match 'not the alert instance ID') 'The skill states the size limit and does not use the alert instance ID as the marker'
    Check ($skill -match 'Do not propose this until a person tells you' -and $skill -match 'Never propose this in the same turn as the issue' -and $skill -match 'example-owner/ticketing-app' -and $skill -match 'WEBSITE_RUN_FROM_PACKAGE=https://github\.com/example-owner/ticketing-app/releases/download/<tag>') 'The promotion card waits for the evidence and is pinned to the one repository and one setting'
    Check ($skill -notmatch '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|/subscriptions/|azurewebsites|sre\.azure\.com' -or $skill -match 'Never write a subscription') 'The skill carries no identifier of its own'
    $template = Get-FridayProveHandoffTemplate -RepoRoot $root
    Check (@(Test-FridayProveHandoffTemplate -Template $template).Count -eq 0) 'The issue body template passes its own size and content checks'
    $filled = [regex]::Replace($template, '<[^<>\n]+>', { param($m) 'x' * 30 })
    $escaped = $filled.Length + 5 * ([regex]::Matches($filled, '[`"'']')).Count
    Check ($filled.Length -lt 2000 -and $escaped -lt 4000) "A template filled with 30-character values stays under the skill's 2,000 characters and the approval card limit ($($filled.Length) characters, $escaped escaped)"
    Check (@(Test-FridayProveHandoffTemplate -Template ($template + ('y' * 1200))).Count -ge 1 -and @(Test-FridayProveHandoffTemplate -Template ($template + "`nthe agent's note")).Count -ge 1 -and @(Test-FridayProveHandoffTemplate -Template $null).Count -eq 1) 'An oversized template, one with an apostrophe, or none is flagged'

    # ---- registration, the page and the runsheet fragment ----
    $slot = @(Get-SreSlot | Where-Object Id -CEQ 'friday-prove')[0]
    foreach ($path in $slot.Module, $slot.Runner, $slot.Test, $slot.Doc, $slot.Runsheet, "$($slot.Acts)/README.md", "$($slot.Acts)/instructions.txt") { Check (Test-Path -LiteralPath (Join-Path $root $path) -PathType Leaf) "The slot file $path exists" }
    $stubText = 'is not built yet|Not built yet|not built yet'
    Check ((Get-RepoText $slot.Runner) -notmatch $stubText -and (Get-RepoText $slot.Module) -notmatch $stubText -and (Get-RepoText $slot.Doc) -notmatch $stubText -and (Get-RepoText $slot.Runsheet) -notmatch $stubText) 'The stubs are replaced'
    if (-not $slot.Built) {
        Throws { Assert-SreSkinBuilt -Skin $skin } 'Not built yet: sre\.fridayDepth ''prove''' 'While the catalog says to-build, the build scripts refuse a prove skin'
    }
    $fragment = Get-RepoText 'config/runsheet/friday-prove.md'
    $known = @([regex]::Matches((Get-RepoText 'scripts/New-PresenterRunsheet.ps1'), '\$values\.(\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $used = @([regex]::Matches($fragment, '\{\{([^}]+)\}\}') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^(diagram|n|phrase|slot|inline):' } | Select-Object -Unique)
    Check (@($used | Where-Object { $_ -notin $known }).Count -eq 0) "The fragment uses only tokens the guide fills: $($used -join ', ')"
    Check ($fragment -match '^### ' -and $fragment -match 'incident' -and $fragment -match 'hand-off' -and $fragment -match 'evidence' -and $fragment -match 'Approve') 'The fragment follows the heading style and the talk track order: incident, hand-off, evidence, approval'
    $order = @('incident', 'hand-off', 'evidence', 'approv') | ForEach-Object { $fragment.ToLowerInvariant().IndexOf($_) }
    Check (@($order | Where-Object { $_ -lt 0 }).Count -eq 0 -and ($order -join ',') -eq (($order | Sort-Object) -join ',')) 'The talk track says incident, then hand-off, then evidence, then approval'
    $page = Get-RepoText 'docs/friday-prove.md'
    foreach ($needle in 'Rollback', 'Bank', 'default', 'never merges', 'does not carry a test', 'passes on the bad build', 'CI is red', 'longer than a few minutes', 'What is proven', 'Approve and run workflows') {
        Check ($page -match [regex]::Escape($needle)) "The page covers: $needle"
    }

    # ---- house rules for everything this depth owns ----
    $owned = @('scripts/Invoke-FridayProve.ps1', 'scripts/lib/SreFridayProve.psm1', 'tests/Test-FridayProve.ps1', 'docs/friday-prove.md', 'config/runsheet/friday-prove.md', 'config/acts/friday-prove/README.md', 'config/acts/friday-prove/instructions.txt', 'config/acts/friday-prove/skills/friday-prove-handoff.md')
    $emDash = [string][char]0x2014
    foreach ($path in $owned) {
        $text = Get-RepoText $path
        Check (-not $text.Contains($emDash)) "$path has no em dashes"
        Check ($text -notmatch '(?i)@[a-z0-9-]+\.(com|org|net)\b' -or $path -like 'tests/*') "$path names no email address"
    }
    Check (@(Get-Content -LiteralPath (Join-Path $root 'AGENTS.md')).Count -le 100) 'AGENTS.md stays at or under 100 lines'
    Write-Host "$count Friday release prove assertions passed. Azure, GitHub, git, node and the web were mocked."
} finally {
    foreach ($name in 'gh', 'node', 'git', 'Invoke-WebRequest') { Remove-Item "Function:\$name" -ErrorAction SilentlyContinue }
    Remove-Item Function:\az -ErrorAction SilentlyContinue
    if ($previousAz) { Set-Item Function:\az -Value $previousAz.ScriptBlock }
    Remove-Variable -Scope Global -Name ProveCalls, ProveState -ErrorAction SilentlyContinue
    foreach ($path in $temps) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }
}
