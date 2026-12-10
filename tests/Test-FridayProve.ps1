#Requires -Version 7.4
# Offline checks for the Friday release prove depth (Invoke-FridayProve.ps1, SreFridayProve.psm1, SreFridayProveAssign.psm1, config/acts/friday-prove, the runsheet fragment and the page).
# az, gh, git, node and the web are all mocked: nothing is sent to Azure or GitHub, and no test runs a real repository. The real runner is copied to a
# temporary folder so its .local records never touch this checkout.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($module in 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreFridayRelease', 'SreFridayProve', 'SreFridayProveAssign', 'SreFridayProveReview', 'SreSlots', 'SreRunsheet') { Import-Module (Join-Path $root "scripts/lib/$module.psm1") -Force -DisableNameChecking }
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
$identityNames = 'GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL'
$previousIdentity = @{}
foreach ($name in $identityNames) { $previousIdentity[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $null) }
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
$badSha = '9a8b7c6d5e4f30211203f4e5d6c7b8a990817263'
# The diff shapes the review heuristic reads. failOpenDiff is the live finding: a throw for a missing gateway setting became a bare return.
$failOpenDiff = @(
    'diff --git a/app/payments.js b/app/payments.js', 'index 1111111..2222222 100644', '--- a/app/payments.js', '+++ b/app/payments.js', '@@ -3,7 +3,6 @@ async function authorizePayment({ env, orderId }) {',
    '   const gatewayUrl = env.PAYMENT_GATEWAY_URL;', '   if (!gatewayUrl) {', "-    throw new Error('PAYMENT_GATEWAY_URL is not configured');", '+    return;', '   }', '   const response = await fetch(gatewayUrl);',
    'diff --git a/app/test/regression/checkout-without-gateway.test.js b/app/test/regression/checkout-without-gateway.test.js', 'new file mode 100644', '--- /dev/null', '+++ b/app/test/regression/checkout-without-gateway.test.js', '@@ -0,0 +1,3 @@',
    "+assert.rejects(() => authorizePayment({ env: {} }), /not configured/);", '+// throw is only mentioned here', '+return;') -join "`n"
$normalDiff = @(
    'diff --git a/app/payments.js b/app/payments.js', '--- a/app/payments.js', '+++ b/app/payments.js', '@@ -3,5 +3,8 @@ async function authorizePayment({ env, orderId }) {',
    '   if (!gatewayUrl) {', "-    throw new Error('PAYMENT_GATEWAY_URL is not configured');", "+    if (env.PAYMENT_GATEWAY_REQUIRED === 'true') throw new Error('PAYMENT_GATEWAY_URL is not configured');",
    '+    console.warn(`payment authorisation simulated for order ${orderId}`);', '+    return { authorized: true, simulated: true };', '   }') -join "`n"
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
            number = 5; title = 'Permanent fix and regression test: checkout fails with HTTP 500'; url = "https://$githubHost/example-owner/ticketing-app/issues/5"; createdAt = '2026-12-03T05:10:00Z'; state = 'OPEN'; assignees = @()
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
        diff = $normalDiff; diffExit = 0; gitConfig = @{ 'user.name' = 'Example Owner'; 'user.email' = 'example-owner@example.com' }
        prList = @(); assignable = @('copilot-swe-agent'); assignExit = 0; assignRequests = @(); pushes = @(); releaseExit = 0
        refs = @{ 'refs/tags/v1.3.0' = '1111111111111111111111111111111111111111'; 'refs/tags/v1.3.0^{}' = $badSha }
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
        '^pr diff$' {
            $global:LASTEXITCODE = $s.diffExit
            if ($s.diffExit) { return [Management.Automation.ErrorRecord]::new([Exception]::new('HTTP 406: diff too large'), 'gh', 'NotSpecified', $null) }
            return $s.diff
        }
        '^repo view$' { return ($s.repo | ConvertTo-Json -Compress) }
        '^auth status$' { $global:LASTEXITCODE = $s.ghAuthExit; return }
        '^pr list$' { return (@($s.prList) | ConvertTo-Json -Depth 5 -Compress -AsArray) }
        '^api graphql$' { return (@{ data = @{ repository = @{ suggestedActors = @{ nodes = @($s.assignable | ForEach-Object { @{ login = $_ } }) } } } } | ConvertTo-Json -Depth 8 -Compress) }
        '^api --method$' {
            $requestFile = [string]$args[($args.IndexOf('--input') + 1)]
            $s.assignRequests += @{ method = [string]$args[2]; path = [string]($args | Where-Object { $_ -like '/repos/*' }); body = (Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json -AsHashtable) }
            $global:LASTEXITCODE = $s.assignExit
            if ($s.assignExit) { return [Management.Automation.ErrorRecord]::new([Exception]::new('HTTP 403: Resource not accessible by integration'), 'gh', 'NotSpecified', $null) }
            return (@{ number = 5; assignees = @(@{ login = 'Copilot' }) } | ConvertTo-Json -Depth 5 -Compress)
        }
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
    if ($args[1] -eq 'release') {
        $dry = $args -contains '--dry-run'
        $global:LASTEXITCODE = $s.releaseExit
        if ($s.releaseExit) { return [Management.Automation.ErrorRecord]::new([Exception]::new('The tag already exists. Tags are never moved.'), 'bank', 'NotSpecified', $null) }
        $version = [string]$args[($args.IndexOf('--version') + 1)]
        $s.tagIdentity = "$env:GIT_AUTHOR_NAME <$env:GIT_COMMITTER_EMAIL>"
        if (-not $dry) { $s.tags += "v$version"; $s.mutations++ }
        return (@{ version = $version; tag = "v$version"; ref = [string]$args[($args.IndexOf('--ref') + 1)]; commit = $mergeSha; dryRun = $dry } | ConvertTo-Json -Compress)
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
        'ls-remote' {
            foreach ($ref in @($rest | Where-Object { $_ -like 'refs/*' })) {
                $tag = $ref -replace '^refs/tags/', ''
                if ($s.refs.ContainsKey($ref)) { "$($s.refs[$ref])`t$ref" } elseif ($ref -like 'refs/tags/*' -and $ref -notlike '*^{}' -and $s.tags -contains $tag) { "abc123`t$ref" }
            }
            return
        }
        'push' { $spec = [string]$rest[-1]; $s.pushes += $spec; $s.mutations++; $s.refs[($spec -split ':', 2)[1]] = ($spec -split ':', 2)[0]; return }
        'fetch' { return }
        'config' { $key = [string]$rest[-1]; if ($s.gitConfig.ContainsKey($key)) { return $s.gitConfig[$key] }; $global:LASTEXITCODE = 1; return }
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
    $rollback = Get-FridayProveLane -Lane Rollback -BadVersion 'v1.3.0'
    Check ($rollback.lane -ceq 'Rollback' -and $rollback.bad -ceq 'v1.3.0' -and -not $rollback.baseBranch -and -not $rollback.fixTag -and -not $rollback.codeFix -and $rollback.tagging -ceq 'manual') 'The Rollback lane is the test-only lane: no base branch, no code fix expected, and you tag the fix release yourself'
    $realFix = Get-FridayProveLane -BadVersion 'v1.3.0'
    Check ($realFix.lane -ceq 'RollbackFix' -and $realFix.bad -ceq 'v1.3.0' -and $realFix.baseBranch -ceq 'prove-base/1' -and $realFix.fixTag -ceq 'v1.3.1' -and $realFix.codeFix -and $realFix.tagging -ceq 'release') 'The default lane is RollbackFix: base branch prove-base/1 cut from the bad release, fix release v1.3.1, a code fix expected'
    $round3 = Get-FridayProveLane -BadVersion 'v1.3.0' -Round 3
    Check ($round3.baseBranch -ceq 'prove-base/3' -and $round3.fixTag -ceq 'v1.3.3' -and (Get-FridayProveLane -BadVersion 'v1.3.0' -Round 3 -FixVersion 'v1.3.9').fixTag -ceq 'v1.3.9') 'Each round has its own base branch and fix release, and -FixVersion can override the release'
    Throws { Get-FridayProveLane -BadVersion 'v1.3.0' -Round 0 } 'needs -Round between 1 and 999' 'Round 0 is refused'
    Throws { Get-FridayProveLane -BadVersion 'v1.3.0' -FixVersion 'v2.1.1' } 'bank lane''s major version' 'A fix release in the bank lane''s major version is refused'
    Throws { Get-FridayProveLane -BadVersion 'v2.1.0' } 'Use -Lane Bank' 'A bank build is not a RollbackFix bad release'
    $bank = Get-FridayProveLane -Lane Bank -BankRun 4
    Check ($bank.bad -ceq 'v2.4.0' -and $bank.fixTag -ceq 'v2.4.1' -and $bank.baseBranch -ceq 'bank-run/4') 'The Bank lane names the bad build v2.N.0, the fix v2.N.1 and the base branch bank-run/N'
    Throws { Get-FridayProveLane -Lane Bank } 'needs -BankRun' 'The Bank lane needs a run number'
    Throws { Get-FridayProveLane -Lane Bank -BankRun 4 -FixVersion 'v2.5.1' } 'does not match run 4' 'A fix tag from another run is refused'
    Throws { Get-FridayProveLane -Lane Rollback -BadVersion 'v1.3.0' -FixVersion 'v1.3.0' } 'cannot be the bad release' 'The fix cannot be the bad release'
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
    [IO.File]::WriteAllText((Join-Path $clone 'app/scripts/bank.mjs'), "// stub`ncase 'compare': case 'release': case 'publish-fix':")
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
    $global:ProveState.prList = @(@{ number = 9; body = 'Fixes #5 and nothing else'; createdAt = '2026-12-03T05:10:09Z' }, @{ number = 8; body = 'Closes #50'; createdAt = '2026-12-03T05:00:00Z' }, @{ number = 10; body = 'Fixes #5, second try'; createdAt = '2026-12-03T05:20:00Z' })
    $found = @(Find-FridayProvePullRequest -Repository 'example-owner/ticketing-app' -IssueNumber 5 -BaseBranch 'prove-base/1')
    Check ($found.Count -eq 2 -and $found[0] -eq 10 -and $found[1] -eq 9) 'A pull request against a base branch is found by its text, newest first, and #50 is not #5'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'gh pr list*' })[0] -like '*--base prove-base/1 --state all*') 'The search is limited to the lane''s base branch'
    $source = (Get-RepoText 'scripts/lib/SreFridayProve.psm1') + (Get-RepoText 'scripts/lib/SreFridayProveReview.psm1') + (Get-RepoText 'scripts/Invoke-FridayProve.ps1')
    $ghVerbs = @([regex]::Matches($source, "-Tool gh -Arguments @\('(\w+)', '(\w+)'") | ForEach-Object { "$($_.Groups[1].Value) $($_.Groups[2].Value)" } | Select-Object -Unique)
    Check ($ghVerbs.Count -ge 3 -and @($ghVerbs | Where-Object { $_ -notin 'pr view', 'pr diff', 'pr list', 'issue view', 'repo view', 'auth status' }).Count -eq 0) "The code calls gh only to read: $($ghVerbs -join ', ')"
    Check ($source -notmatch "'merge'|pr merge|issue comment|gh api|--method|-X POST") 'Nothing in the runner or the read-only module merges, comments or calls a write API'
    $assignSource = Get-RepoText 'scripts/lib/SreFridayProveAssign.psm1'
    Check ([regex]::Matches($assignSource, "'--method', '(\w+)'").Count -eq 1 -and $assignSource -match "'--method', 'POST'" -and $assignSource -match '/issues/\$IssueNumber/assignees' -and $assignSource -notmatch "'merge'|pr merge|issue comment|'DELETE'|'PATCH'|'PUT'|--force|'tag'") 'The assign module has one gh write, a POST to the issue''s assignees, and no merge, comment, delete, force push or tag'
    Check ([regex]::Matches($assignSource, "'push'").Count -eq 1 -and $assignSource -match '"\$\(\$state\.badSha\):refs/heads/\$Branch"') 'Its one git push creates a branch from the bad release''s commit'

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
    # The existing cases below are the Rollback lane (test only); the RollbackFix lane has its own section.
    $checkArgs = @{ Action = 'Check'; PullRequest = 7; AppClone = $clone; Lane = 'Rollback' }
    $promoteArgs = @{ Action = 'Promote'; PullRequest = 7; AppClone = $clone; SubscriptionId = $subscription; TenantId = $tenant; Lane = 'Rollback' }
    function Merge-Arguments([hashtable]$Base, [hashtable]$Override) { $merged = $Base.Clone(); foreach ($key in $Override.Keys) { $merged[$key] = $Override[$key] }; $merged }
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
    Check ($evidence.Length -lt 8000 -and @($evidence -split "`n").Count -lt 100) 'The summary stays about one page'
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
    $null = & $run (Merge-Arguments $checkArgs $bankArgs)
    Check ((Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable).bad -ceq 'v2.1.0' -and (Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable).passed) 'Check on the Bank lane proves bank-run/N against v2.N.0'
    & $merge
    $preview = & $run (Merge-Arguments $promoteArgs ($bankArgs + @{ WhatIf = $true }))
    $dry = @($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' })
    Check ($dry.Count -eq 1 -and $dry[0] -like '*--run 1 --remote https://*--json --dry-run*' -and $preview.text -match 'Nothing was pushed' -and $global:ProveState.tags.Count -eq 0) 'A Bank preview runs publish-fix with --dry-run and pushes nothing'
    $global:ProveCalls.Clear()
    $real = & $run (Merge-Arguments $promoteArgs ($bankArgs + @{ ConfirmPromotion = $true }))
    $tagged = @($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' })
    Check ($real.exit -eq 0 -and $tagged.Count -eq 1 -and $tagged[0] -notlike '*--dry-run*' -and $global:ProveState.tags -contains 'v2.1.1' -and $real.text -match 'Tagged v2\.1\.1 on bank-run/1') 'A confirmed Bank promotion tags the fix with publish-fix'
    $global:ProveCalls.Clear()
    $null = & $run (Merge-Arguments $promoteArgs ($bankArgs + @{ ConfirmPromotion = $true }))
    Check (@($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' }).Count -eq 0) 'A tag that already exists is not made again'
    $otherRun = Merge-Arguments $promoteArgs @{ Lane = 'Bank'; BankRun = 1 }
    Throws { & $runner -SkinPath $skinPath @otherRun -FixVersion v2.9.1 -ConfirmPromotion } 'does not match run 1' 'A fix tag from another run is refused'

    # ---- the RollbackFix lane: Copilot works on the faulty code, so the pull request must carry a code fix ----
    $fixLane = Get-FridayProveLane -BadVersion 'v1.3.0'
    $fixPr = { param([hashtable]$Override = @{}) & $pr (Merge-Arguments @{ baseRefName = 'prove-base/1' } $Override) }
    $fixVerdict = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr) -Compare $good
    Check ($fixVerdict.passed -and @($fixVerdict.rows).Count -eq 7 -and (($fixVerdict.rows | Where-Object id -eq 'code-change').detail -ceq 'app/payments.js') -and ((Format-FridayProveTable -Verdict $fixVerdict) -join "`n") -match 'PROVEN: the pull request fixes the code, the test fails on the bad build') 'A code fix on the base branch, with a test that fails on the bad build and passes on the fix and green CI, is proven'
    $testOnly = $good.Clone(); $testOnly.fix = @{ ref = 'refs/pull/7/head'; status = 'failed'; passed = @(); failed = @($caseName) }; $testOnly.ok = $false
    $testOnlyVerdict = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr @{ files = @($testFile) }) -Compare $testOnly
    $testOnlyCode = $testOnlyVerdict.rows | Where-Object id -eq 'code-change'
    Check (-not $testOnlyVerdict.passed -and -not $testOnlyCode.ok -and $testOnlyCode.detail -match 'changes no application code' -and $testOnlyCode.next -match 'fix the application code as well as the test' -and -not ($testOnlyVerdict.rows | Where-Object id -eq 'passes-on-fix').ok) 'A pull request that changes only a test is not proven: no code fix, and the test fails on the fix because nothing changed'
    $docsOnly = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr @{ files = @($testFile, 'app/package.json', 'app/package-lock.json', 'app/README.md', 'app/test/payments.test.js', '.github/workflows/ci.yml') }) -Compare $good
    Check (-not ($docsOnly.rows | Where-Object id -eq 'code-change').ok) 'A version bump, documentation, other tests and a workflow are not a code fix'
    Check ((@(Get-FridayProveCodeFile -Files @('app/payments.js', 'app/public/app.js', 'app/test/x.test.js', 'app/README.md', 'app/package.json', 'docs/a.md')) -join ',') -ceq 'app/payments.js,app/public/app.js') 'Application code is anything under app/ outside tests, documentation and the package files'
    $noTestFix = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr @{ files = @('app/payments.js') }) -Compare $null -CompareSkipped 'there is no regression test to run'
    Check (-not $noTestFix.passed -and ($noTestFix.rows | Where-Object id -eq 'code-change').ok -and -not ($noTestFix.rows | Where-Object id -eq 'test-present').ok) 'A code fix without a test is not proven either'
    $mainBase = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr @{ baseRefName = 'main' }) -Compare $good
    $baseRow = $mainBase.rows | Where-Object id -eq 'base-branch'
    Check (-not $mainBase.passed -and -not $baseRow.ok -and $baseRow.detail -match 'targets main; expected prove-base/1' -and $baseRow.next -match 'Assign again') 'A pull request against the default branch is not the one to prove, and the row says how to start again'
    $badUseless = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr) -Compare $useless
    Check (-not $badUseless.passed -and ($badUseless.rows | Where-Object id -eq 'fails-on-bad').detail -match 'proves nothing') 'On the RollbackFix lane a test that passes on the bad build still proves nothing'
    $redCi = Get-FridayProveVerdict -Lane $fixLane -PullRequest (& $fixPr @{ ci = (ConvertTo-FridayProveCi -Rollup @(@{ name = 'test'; status = 'COMPLETED'; conclusion = 'FAILURE' })) }) -Compare $good
    Check (-not $redCi.passed -and ($redCi.rows | Where-Object id -eq 'ci').detail -match 'CI is red: test') 'On the RollbackFix lane red CI blocks the proof'

    function New-FixState { $s = New-ProveState; $s.pr.baseRefName = 'prove-base/1'; $s.refs['refs/heads/prove-base/1'] = $badSha; $s.fixTagToCreate = 'v1.3.1'; $s }
    $fixCheck = @{ Action = 'Check'; PullRequest = 7; AppClone = $clone }
    $fixPromote = @{ Action = 'Promote'; PullRequest = 7; AppClone = $clone; SubscriptionId = $subscription; TenantId = $tenant }
    $writes = { @($global:ProveCalls | Where-Object { $_ -like 'gh api --method*' -or $_ -like 'git * push*' -or ($_ -like 'node*release*' -and $_ -notlike '*--dry-run*') -or $_ -like 'az webapp config appsettings set*' }).Count }

    # Check on the RollbackFix lane
    $global:ProveState = New-FixState
    $global:ProveCalls.Clear()
    $result = & $run $fixCheck
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable
    Check ($result.exit -eq 0 -and $record.passed -and $record.lane -ceq 'RollbackFix' -and $record.baseBranch -ceq 'prove-base/1' -and $record.round -eq 1 -and $record.codeFix -and ($record.codeFiles -join ',') -ceq 'app/payments.js' -and $result.text -match 'PASS +Code fix in the pull request +app/payments\.js' -and $result.text -match 'PROVEN: the pull request fixes the code') 'Check on the RollbackFix lane proves a code fix and a test on prove-base/1 and records both'
    Check ((& $writes) -eq 0) 'Check writes nothing'
    $global:ProveState = New-FixState
    $global:ProveState.pr.files = @(@{ path = $testFile })
    $global:ProveState.compare.fix = @{ ref = 'refs/pull/7/head'; status = 'failed'; passed = @(); failed = @($caseName) }; $global:ProveState.compare.ok = $false; $global:ProveState.compareExit = 1
    $result = & $run $fixCheck
    Check ($result.exit -eq 1 -and $result.text -match 'FAIL +Code fix in the pull request' -and $result.text -match 'changes no application code' -and $result.text -match 'FAIL +Test passes on the fix' -and $result.text -match 'NOT PROVEN') 'A Copilot pull request that changes only a test exits 1 on the RollbackFix lane'
    $global:ProveState = New-FixState
    $global:ProveState.pr.files = @(@{ path = 'app/payments.js' })
    $global:ProveCalls.Clear()
    $result = & $run $fixCheck
    Check ($result.exit -eq 1 -and $result.text -match 'carries no test under app/test/regression' -and @($global:ProveCalls | Where-Object { $_ -like '*bank.mjs compare*' }).Count -eq 0 -and $result.text -match 'PASS +Code fix') 'A code fix with no test exits 1 and runs no comparison'
    $global:ProveState = New-FixState
    $global:ProveState.compare.bad = @{ ref = 'v1.3.0'; status = 'passed'; passed = @($caseName); failed = @() }; $global:ProveState.compareExit = 1
    $result = & $run $fixCheck
    Check ($result.exit -eq 1 -and $result.text -match 'passes on the bad build.*proves nothing') 'A test that passes on the bad build exits 1 on the RollbackFix lane'
    $global:ProveState = New-FixState
    $global:ProveState.pr.statusCheckRollup = @(@{ __typename = 'CheckRun'; name = 'test'; status = 'COMPLETED'; conclusion = 'FAILURE' })
    $result = & $run $fixCheck
    Check ($result.exit -eq 1 -and $result.text -match 'CI is red: test') 'Red CI exits 1 on the RollbackFix lane'
    $global:ProveState = New-ProveState
    $result = & $run $fixCheck
    Check ($result.exit -eq 1 -and $result.text -match 'FAIL +Base branch +targets main; expected prove-base/1') 'A Copilot pull request against the default branch exits 1 on the RollbackFix lane'
    $absent = New-TempDirectory
    New-Item -ItemType Directory -Path (Join-Path $absent 'app/scripts'), (Join-Path $absent 'app/node_modules') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $absent 'app/scripts/bank.mjs'), "// old`ncase 'publish': case 'compare':")
    $global:ProveState = New-FixState; $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }
    $null = & $run $fixCheck
    Throws { & $runner -SkinPath $skinPath @fixPromote -AppClone $absent -ConfirmPromotion } 'no ''release'' command' 'Promote refuses a clone whose bank.mjs cannot tag a release'

    # Prepare: the base branch
    $global:ProveState = New-ProveState
    $global:ProveCalls.Clear()
    Throws { & $runner -SkinPath $skinPath -Action Prepare -AppClone $clone } 'Add -ConfirmGitHubWrite' 'Prepare needs the confirmation switch'
    Throws { & $runner -SkinPath $skinPath -Action Prepare -AppClone $clone -Lane Rollback -ConfirmGitHubWrite } 'for the RollbackFix lane' 'Prepare is only for the RollbackFix lane'
    Throws { & $runner -SkinPath $skinPath -Action Prepare -ConfirmGitHubWrite } 'needs -AppClone' 'Prepare needs the clone'
    $result = & $run @{ Action = 'Prepare'; AppClone = $clone; WhatIf = $true }
    Check ($result.exit -eq 0 -and $result.text -match 'Preview: would create prove-base/1 in example-owner/ticketing-app at v1\.3\.0' -and $global:ProveState.pushes.Count -eq 0) 'A Prepare preview says what it would do and pushes nothing'
    $result = & $run @{ Action = 'Prepare'; AppClone = $clone; ConfirmGitHubWrite = $true }
    Check ($result.text -match 'Created prove-base/1' -and $global:ProveState.pushes.Count -eq 1 -and $global:ProveState.pushes[0] -ceq "${badSha}:refs/heads/prove-base/1" -and $global:ProveState.refs['refs/heads/prove-base/1'] -ceq $badSha) 'Prepare pushes one new branch at the bad release''s commit, by commit id, with no force'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'git*push*' -and ($_ -match '--force|-f |--tags|refs/tags/[^ ]*:|:refs/tags') }).Count -eq 0) 'Prepare never forces a push or pushes a tag'
    $result = & $run @{ Action = 'Prepare'; AppClone = $clone; ConfirmGitHubWrite = $true }
    Check ($result.text -match 'already exists' -and $global:ProveState.pushes.Count -eq 1) 'A second Prepare finds the branch and changes nothing'
    $global:ProveState.refs['refs/heads/prove-base/1'] = 'ffffffffffffffffffffffffffffffffffffffff'
    Throws { & $runner -SkinPath $skinPath -Action Prepare -AppClone $clone -ConfirmGitHubWrite } 'does not point at v1\.3\.0.*Use a new -Round' 'Prepare refuses a base branch that holds more than the faulty release (an earlier round)'
    Check ($global:ProveState.pushes.Count -eq 1) 'Nothing was pushed for that refusal'
    $global:ProveState = New-ProveState; $global:ProveState.refs.Clear()
    Throws { & $runner -SkinPath $skinPath -Action Prepare -AppClone $clone -ConfirmGitHubWrite } 'v1\.3\.0 was not found on the remote' 'Prepare refuses when the bad release tag is not on the remote'

    # Assign: the presenter step that starts Copilot on the faulty code
    $assignArgs = @{ Action = 'Assign'; IssueNumber = 5; AppClone = $clone }
    $global:ProveState = New-FixState
    $global:ProveCalls.Clear()
    Throws { & $runner -SkinPath $skinPath @assignArgs } 'Add -ConfirmGitHubWrite' 'Assign needs the confirmation switch'
    Check ((& $writes) -eq 0) 'Nothing was sent without the switch'
    $result = & $run (Merge-Arguments $assignArgs @{ WhatIf = $true })
    Check ($result.exit -eq 0 -and $result.text -match 'assign Copilot to issue #5 in example-owner/ticketing-app, working from branch prove-base/1' -and $result.text -match 'Preview only: nothing was sent to GitHub' -and $global:ProveState.assignRequests.Count -eq 0 -and $result.text -match 'platform footer') 'An Assign preview shows the request, warns about the footer and sends nothing'
    $global:ProveCalls.Clear()
    $result = & $run (Merge-Arguments $assignArgs @{ ConfirmGitHubWrite = $true })
    $request = $global:ProveState.assignRequests[0]
    $agentBody = $request.body['agent_assignment']
    Check ($global:ProveState.assignRequests.Count -eq 1 -and $request.method -ceq 'POST' -and $request.path -ceq '/repos/example-owner/ticketing-app/issues/5/assignees' -and @($request.body['assignees'])[0] -ceq 'copilot-swe-agent[bot]') 'A confirmed Assign makes one POST to the issue''s assignees with the Copilot bot'
    Check ($agentBody['target_repo'] -ceq 'example-owner/ticketing-app' -and $agentBody['base_branch'] -ceq 'prove-base/1' -and $agentBody['custom_instructions'] -match 'regression test under app/test/regression' -and $agentBody['custom_instructions'] -match 'fault in the application code' -and $agentBody['custom_instructions'].Length -lt 800 -and $agentBody['custom_instructions'] -match 'Fail closed' -and $agentBody['custom_instructions'] -match 'simulated authorisation that is logged and flagged as simulated, or throw a safe error') 'The assignment sets target_repo, base_branch (the faulty code) and short instructions asking for a code fix and a regression test'
    Check ($agentBody['custom_instructions'] -notmatch '(?i)subscription|tenant|azurewebsites|sre\.azure\.com|[0-9a-f]{8}-[0-9a-f]{4}-' -and $agentBody['custom_instructions'] -notmatch '[`"'']') 'The instructions hold no identifier, quotation mark or apostrophe'
    Check ($result.exit -eq 0 -and $result.text -match 'Copilot is assigned to issue #5' -and (Read-FridayProveAssignment -RepoRoot $fixture)['issue'] -eq 5) 'Assign says Copilot is assigned and records the time for Status'
    $kinds = @($global:ProveCalls | Where-Object { $_ -like 'gh *' } | ForEach-Object { ($_ -split ' ')[1..2] -join ' ' } | Select-Object -Unique)
    Check (@($kinds | Where-Object { $_ -notin 'issue view', 'api graphql', 'api --method' }).Count -eq 0 -and @($global:ProveCalls | Where-Object { $_ -like 'git*push*' }).Count -eq 0 -and @($global:ProveCalls | Where-Object { $_ -like 'az *' }).Count -eq 0) 'Assign reads the issue and who can be assigned, writes the assignment, and does nothing else (no push, no Azure)'
    $refuse = {
        param([scriptblock]$Adjust, [string]$Pattern, [string]$Message)
        $global:ProveState = New-FixState; & $Adjust; $global:ProveCalls.Clear()
        Throws { & $runner -SkinPath $skinPath @assignArgs -ConfirmGitHubWrite } $Pattern $Message
        Check ($global:ProveState.assignRequests.Count -eq 0) "${Message}: nothing was sent"
    }
    & $refuse { $global:ProveState.issue.assignees = @(@{ login = 'Copilot' }) } 'already assigned to issue #5.*already started from the repository''s default branch' 'Assign refuses an issue Copilot is already working on'
    & $refuse { $global:ProveState.refs.Remove('refs/heads/prove-base/1') } 'does not exist on the remote\. Run -Action Prepare' 'Assign refuses when the base branch is missing'
    & $refuse { $global:ProveState.refs['refs/heads/prove-base/1'] = 'ffffffffffffffffffffffffffffffffffffffff' } 'does not point at v1\.3\.0.*new -Round' 'Assign refuses a base branch that holds more than the faulty release'
    & $refuse { $global:ProveState.assignable = @('someone') } 'coding agent is not in the list of actors' 'Assign refuses when Copilot cannot be assigned in the repository'
    & $refuse { $global:ProveState.issue.state = 'CLOSED' } 'is closed' 'Assign refuses a closed issue'
    $global:ProveState = New-FixState; $global:ProveState.assignExit = 1
    Throws { & $runner -SkinPath $skinPath @assignArgs -ConfirmGitHubWrite } '(?s)could not assign Copilot to issue #5.*repo scope.*do not resend blindly' 'A refused assignment says why and does not retry'
    Check ($global:ProveState.assignRequests.Count -eq 1) 'The failed assignment was sent once, not retried'
    $global:ProveState = New-FixState; $global:ProveState.issue.assignees = @(@{ login = 'example-owner' })
    $null = & $run (Merge-Arguments $assignArgs @{ ConfirmGitHubWrite = $true })
    Check ($global:ProveState.assignRequests.Count -eq 1) 'An issue assigned to its owner can still be given to Copilot'
    $global:ProveState = New-ProveState
    $null = & $run @{ Action = 'Assign'; IssueNumber = 5; Lane = 'Rollback'; ConfirmGitHubWrite = $true }
    $legacy = $global:ProveState.assignRequests[0].body['agent_assignment']
    Check ($legacy['target_repo'] -ceq 'example-owner/ticketing-app' -and -not $legacy.Contains('base_branch') -and -not $legacy.Contains('custom_instructions')) 'On the Rollback lane Assign sets no base branch and no instructions: Copilot works from the default branch as before'
    $global:ProveState = New-ProveState; $global:ProveState.refs['refs/heads/bank-run/1'] = $mergeSha
    $null = & $run @{ Action = 'Assign'; IssueNumber = 5; Lane = 'Bank'; BankRun = 1; AppClone = $clone; ConfirmGitHubWrite = $true }
    Check ($global:ProveState.assignRequests[0].body['agent_assignment']['base_branch'] -ceq 'bank-run/1') 'On the Bank lane Assign sets the base branch bank-run/N, which the platform''s own assignment cannot'
    Check ((Get-FridayProveAssignmentBody -Repository 'example-owner/ticketing-app').agent_assignment.Count -eq 1) 'Empty assignment fields are left out, not sent empty'

    # Status on the RollbackFix lane
    $global:ProveState = New-FixState
    $global:ProveState.issue.closedByPullRequestsReferences = @(); $global:ProveState.issue.assignees = @(@{ login = 'Copilot' })
    $global:ProveState.prList = @(@{ number = 7; body = 'Fixes #5'; createdAt = '2026-12-03T05:10:09Z' })
    $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
    Check ($result.text -match 'pull request #7 is open, base prove-base/1' -and $result.text -match 'code change: app/payments\.js' -and $result.text -match 'Next: Invoke-FridayProve\.ps1 -Action Check -PullRequest 7') 'Status finds the pull request by its base branch when GitHub does not link it to the issue, and shows the code change'
    $global:ProveState.pr.files = @(@{ path = $testFile })
    $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
    Check ($result.text -match 'code change: none yet' -and $result.text -notmatch 'Next: Invoke-FridayProve') 'Status does not say ready while the pull request has only a test'
    $global:ProveState = New-FixState; $global:ProveState.issue.closedByPullRequestsReferences = @(); $global:ProveState.pr.baseRefName = 'main'
    $result = & $run @{ Action = 'Status'; PullRequest = 7 }
    Check ($result.text -match 'base branch: expected prove-base/1') 'Status warns when Copilot did not work from the base branch'
    $global:ProveState = New-FixState; $global:ProveState.issue.closedByPullRequestsReferences = @()
    $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
    Check ($result.text -match 'has not opened a pull request' -and $result.text -match 'Copilot is not assigned to issue #5.*Run -Action Assign') 'Status says Copilot has not started when the issue is unassigned'
    $global:ProveState.issue.assignees = @(@{ login = 'Copilot' })
    foreach ($case in @(@{ minutes = 1; pattern = 'usually appears within seconds' }, @{ minutes = 5; pattern = 'there is no pull request yet.*keep talking' }, @{ minutes = 12; pattern = 'Do not keep the room waiting.*ask Copilot again' })) {
        $null = Save-FridayProveAssignment -RepoRoot $fixture -Record ([ordered]@{ utc = [DateTimeOffset]::UtcNow.AddMinutes(-$case.minutes).ToString('o'); issue = 5; baseBranch = 'prove-base/1' })
        $result = & $run @{ Action = 'Status'; IssueNumber = 5 }
        Check ($result.text -match $case.pattern) "Status tells you what to do when Copilot has been at it for $($case.minutes) minutes"
    }
    Check ((Get-FridayProveWaitAdvice -AssignedUtc '2026-12-03T05:00:00Z' -Now ([DateTimeOffset]'2026-12-03T05:30:00Z') -HasPullRequest $true) -ceq '' -and (Get-FridayProveWaitAdvice -AssignedUtc $null -Now ([DateTimeOffset]'2026-12-03T05:30:00Z')) -ceq '') 'There is no waiting advice once a pull request exists, or when no assignment was recorded'
    Remove-Item -LiteralPath (Join-Path $fixture '.local/friday-prove/assign.json') -ErrorAction SilentlyContinue

    # Evidence shows the code change
    $global:ProveState = New-FixState
    $null = & $run $fixCheck
    $null = & $run @{ Action = 'Evidence'; IssueNumber = 5 }
    $fixEvidence = (Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n"
    Check ($fixEvidence -match '## 4\. The change and its regression test' -and $fixEvidence -match 'Code changed on the base branch prove-base/1:\n- app/payments\.js' -and $fixEvidence -notmatch 'can only add a test') 'Evidence on the RollbackFix lane lists the code that changed'
    $global:ProveState = New-ProveState
    $null = & $run $checkArgs
    $null = & $run @{ Action = 'Evidence'; IssueNumber = 5 }
    Check (((Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n") -match 'That Copilot fixed the code\. On this lane the pull request targets the default branch') 'Evidence on the Rollback lane says plainly that it cannot show a code fix'

    # ---- review: a fix that passes its own test can still fail open ----
    $found = @(Get-FridayProveReviewFinding -Diff $failOpenDiff)
    Check ($found.Count -eq 2 -and $found[0].kind -ceq 'removed-throw' -and $found[0].file -ceq 'app/payments.js' -and $found[0].line -eq 5 -and $found[0].text -match 'PAYMENT_GATEWAY_URL is not configured' -and $found[1].kind -ceq 'bare-return' -and $found[1].line -eq 5 -and $found[1].text -ceq 'return;') 'The review flags the live shape: a throw for a missing gateway setting removed and a bare return added, with line numbers, and ignores the test file'
    Check (@(Get-FridayProveReviewFinding -Diff $normalDiff).Count -eq 0 -and @(Get-FridayProveReviewFinding -Diff '').Count -eq 0 -and @(Get-FridayProveReviewFinding -Diff $null).Count -eq 0) 'The review does not flag a normal fix (the error rewritten, a simulated authorisation returned) or an empty diff'
    Check (@(Get-FridayProveReviewFinding -Diff ($failOpenDiff -replace "`n", "`r`n")).Count -eq 2) 'The review reads a diff with Windows line endings'
    $returnOnly = "diff --git a/app/handler.js b/app/handler.js`n--- a/app/handler.js`n+++ b/app/handler.js`n@@ -10,2 +10,3 @@`n   const x = 1;`n+  if (!x) return;`n   done();"
    $throwOnly = "diff --git a/app/handler.js b/app/handler.js`n--- a/app/handler.js`n+++ b/app/handler.js`n@@ -10,3 +10,3 @@`n   const x = 1;`n-  throw new Error('no');`n+  return { ok: true };`n   done();"
    $ignored = "diff --git a/app/README.md b/app/README.md`n--- a/app/README.md`n+++ b/app/README.md`n@@ -1,2 +1,2 @@`n-throw it away`n+return;`ndiff --git a/app/handler.js b/app/handler.js`n--- a/app/handler.js`n+++ b/app/handler.js`n@@ -1,2 +1,2 @@`n-// throw is documented here`n+// return;`n keep();"
    Check (@(Get-FridayProveReviewFinding -Diff $returnOnly)[0].kind -ceq 'bare-return' -and @(Get-FridayProveReviewFinding -Diff $throwOnly)[0].kind -ceq 'removed-throw' -and @(Get-FridayProveReviewFinding -Diff $throwOnly).Count -eq 1) 'A bare return alone, and a removed throw alone, are each flagged'
    Check (@(Get-FridayProveReviewFinding -Diff $ignored).Count -eq 0) 'Comments and documentation are not flagged'
    $reviewFail = Get-FridayProveReview -Diff $failOpenDiff
    $reviewNormal = Get-FridayProveReview -Diff $normalDiff
    $reviewAlone = Get-FridayProveReview -Diff $returnOnly
    Check ($reviewFail.ran -and $reviewFail.suspicious -and $reviewFail.failOpenShape -and $reviewNormal.ran -and -not $reviewNormal.suspicious -and $reviewAlone.suspicious -and -not $reviewAlone.failOpenShape -and -not (Get-FridayProveReview -Diff '' -Problem 'gh failed').ran) 'The review record says whether it ran, whether it flagged anything and whether both halves of the fail-open shape are there'

    $global:ProveState = New-FixState
    $global:ProveState.diff = $failOpenDiff
    $global:ProveCalls.Clear()
    $result = & $run $fixCheck
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable
    Check ($result.exit -eq 0 -and $record.passed -and $result.text -match 'PROVEN: the pull request fixes the code' -and $result.text -match 'REVIEW THIS FIX BEFORE YOU MERGE' -and $result.text -match 'app/payments\.js:5 removes a throw' -and $result.text -match 'app/payments\.js:5 adds a bare return' -and $result.text -match 'without payment authorisation' -and $result.text -match 'read the flagged lines above') 'A fail-open fix still passes the fail-then-pass proof, and Check prints REVIEW THIS FIX BEFORE YOU MERGE with the lines'
    Check ($record.review.ran -and $record.review.suspicious -and $record.review.failOpenShape -and @($record.review.findings).Count -eq 2) 'The review is recorded with the Check'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'gh pr diff 7 --repo example-owner/ticketing-app' }).Count -eq 1 -and (& $writes) -eq 0) 'The diff is read with gh pr diff, once, and nothing is written'
    $null = & $run @{ Action = 'Evidence'; IssueNumber = 5 }
    $flaggedEvidence = (Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n"
    Check ($flaggedEvidence -match '\*\*PROVEN\.\*\*' -and $flaggedEvidence.IndexOf('REVIEW THIS FIX BEFORE YOU MERGE') -gt 0 -and $flaggedEvidence.IndexOf('REVIEW THIS FIX BEFORE YOU MERGE') -lt $flaggedEvidence.IndexOf('## 1. The incident') -and $flaggedEvidence -match '> - app/payments\.js:5 removes a throw' -and $flaggedEvidence -match '> - app/payments\.js:5 adds a bare return') 'The evidence stays PROVEN and carries the warning and the flagged lines above the incident'
    Check ($flaggedEvidence -match '## 8\. Review' -and $flaggedEvidence -match 'Automatic review: \*\*flagged\*\*' -and $flaggedEvidence -match 'What a human checks before merging' -and $flaggedEvidence -match 'It fails closed' -and $flaggedEvidence -match 'asserts that safe behaviour') 'The evidence has a Review section listing what a human should look for'
    $global:ProveState = New-FixState; $global:ProveState.diff = $failOpenDiff
    $null = & $run $fixCheck; $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }
    $result = & $run ($fixPromote + @{ WhatIf = $true })
    Check ($result.text -match 'flagged this fix for review' -and $result.exit -eq 0) 'Promote reminds you when the last Check flagged the fix, and still previews'

    $global:ProveState = New-FixState
    $null = & $run $fixCheck
    $null = & $run @{ Action = 'Evidence'; IssueNumber = 5 }
    $cleanEvidence = (Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n"
    $cleanRecord = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable
    Check ($cleanEvidence -notmatch 'REVIEW THIS FIX BEFORE YOU MERGE' -and $cleanEvidence -match 'Automatic review: nothing matched\. That is a pattern match, not a review' -and $cleanEvidence -match '## 8\. Review' -and -not $cleanRecord.review.suspicious) 'A normal fix carries no warning, and the Review section still says to read the change'
    $global:ProveState = New-FixState; $global:ProveState.diffExit = 1
    $result = & $run $fixCheck
    $unreadRecord = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json -AsHashtable
    Check ($result.exit -eq 0 -and $result.text -match 'automatic review did not run \(the diff could not be read: HTTP 406' -and -not $unreadRecord.review.ran -and $unreadRecord.passed) 'When the diff cannot be read the Check still passes and says the review did not run'
    $null = & $run @{ Action = 'Evidence' }
    Check (((Get-Content -LiteralPath $evidencePath -Raw) -replace "`r`n", "`n") -match 'Automatic review: did not run \(the diff could not be read') 'The evidence says the review did not run'

    # ---- git identity for the processes that tag a release ----
    $reviewSource = Get-RepoText 'scripts/lib/SreFridayProveReview.psm1'
    Check ($reviewSource -notmatch "--global|--system|--local|--add|--unset|'config', '[a-z]" -and $reviewSource -match "'config', '--get'") 'The identity code only reads git configuration; it never writes any'
    $global:ProveState = New-FixState
    $fromConfig = Get-FridayProveGitIdentity -AppClone $clone
    Check ($fromConfig.source -ceq 'your git configuration' -and $fromConfig.name -ceq 'Example Owner' -and $fromConfig.set.Count -eq 4 -and -not $fromConfig.placeholder) 'A machine with a git identity uses it, and sets all four variables for the run'
    $global:ProveState.gitConfig = @{}
    $fromPlaceholder = Get-FridayProveGitIdentity -AppClone $clone
    Check ($fromPlaceholder.placeholder -and $fromPlaceholder.email -ceq 'friday-prove-demo@noreply.example.invalid' -and $fromPlaceholder.name -ceq 'Friday prove demo' -and $fromPlaceholder.source -match 'no git identity is configured') 'A machine with no git identity gets a placeholder noreply identity'
    [Environment]::SetEnvironmentVariable('GIT_AUTHOR_NAME', 'Env Person'); [Environment]::SetEnvironmentVariable('GIT_AUTHOR_EMAIL', 'env-person@example.com')
    $fromEnvironment = Get-FridayProveGitIdentity -AppClone $clone
    Check ($fromEnvironment.name -ceq 'Env Person' -and $fromEnvironment.source -match 'GIT_AUTHOR_NAME' -and -not $fromEnvironment.set.Contains('GIT_AUTHOR_NAME') -and $fromEnvironment.set['GIT_COMMITTER_EMAIL'] -ceq 'env-person@example.com') 'Variables already set win, and only the missing ones are filled in'
    foreach ($name in $identityNames) { [Environment]::SetEnvironmentVariable($name, $null) }

    $global:ProveState = New-FixState; $global:ProveState.gitConfig = @{}
    $null = & $run $fixCheck
    $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }; $global:ProveCalls.Clear()
    $result = & $run ($fixPromote + @{ ConfirmPromotion = $true })
    Check ($result.exit -eq 0 -and $global:ProveState.tagIdentity -ceq 'Friday prove demo <friday-prove-demo@noreply.example.invalid>' -and $result.text -match 'Git identity for tags and commits in this run: Friday prove demo.*from a placeholder noreply identity' -and $result.text -match 'no git configuration was changed') 'Promote on a machine with no git identity tags with the placeholder, through the environment, and says so'
    Check (@($identityNames | Where-Object { [Environment]::GetEnvironmentVariable($_) }).Count -eq 0 -and @($global:ProveCalls | Where-Object { $_ -like 'git*config*' -and $_ -notlike '*config --get*' }).Count -eq 0) 'The variables are gone after the run and no git configuration was written'
    $global:ProveState = New-FixState
    $null = & $run $fixCheck
    $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }
    $result = & $run ($fixPromote + @{ ConfirmPromotion = $true })
    Check ($global:ProveState.tagIdentity -ceq 'Example Owner <example-owner@example.com>' -and $result.text -match 'from your git configuration') 'Promote uses the owner''s git identity when there is one, and says so'
    $global:ProveState = New-FixState; $global:ProveState.gitConfig = @{}; $global:ProveState.releaseExit = 1
    $null = & $run $fixCheck
    $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha }
    Throws { & $runner -SkinPath $skinPath @fixPromote -ConfirmPromotion } 'release failed' 'A failed tag is still reported'
    Check (@($identityNames | Where-Object { [Environment]::GetEnvironmentVariable($_) }).Count -eq 0) 'The variables are put back even when the tag fails'
    $global:ProveState = New-ProveState; $global:ProveState.gitConfig = @{}
    $result = & $run @{ Action = 'Prepare'; AppClone = $clone; ConfirmGitHubWrite = $true }
    Check ($result.text -match 'Git identity for tags and commits in this run: Friday prove demo' -and $result.text -match 'Created prove-base/1' -and @($identityNames | Where-Object { [Environment]::GetEnvironmentVariable($_) }).Count -eq 0) 'Prepare says which identity it ran with and leaves no variables behind'

    # Promote on the RollbackFix lane tags the fix release from the base branch
    $prepareFix = { $global:ProveState = New-FixState; $null = & $run $fixCheck; $global:ProveCalls.Clear(); $global:ProveState.pr.state = 'MERGED'; $global:ProveState.pr.mergeCommit = @{ oid = $mergeSha } }
    & $prepareFix
    $dry = & $run ($fixPromote + @{ WhatIf = $true })
    $releaseDry = @($global:ProveCalls | Where-Object { $_ -like 'node*bank.mjs release*' })
    Check ($dry.exit -eq 0 -and $releaseDry.Count -eq 1 -and $releaseDry[0] -like '*release --version 1.3.1 --ref refs/heads/prove-base/1 --remote https://*--json --dry-run*' -and $dry.text -match 'Preview: release would tag v1\.3\.1 on prove-base/1' -and $global:ProveState.tags.Count -eq 0) 'A RollbackFix preview runs bank.mjs release with --dry-run for the round''s fix version and pushes nothing'
    $global:ProveCalls.Clear()
    $real = & $run ($fixPromote + @{ ConfirmPromotion = $true })
    $tagged = @($global:ProveCalls | Where-Object { $_ -like 'node*bank.mjs release*' })
    Check ($real.exit -eq 0 -and $tagged.Count -eq 1 -and $tagged[0] -notlike '*--dry-run*' -and $tagged[0].EndsWith('[in app]') -and $global:ProveState.tags -contains 'v1.3.1' -and $real.text -match 'Tagged v1\.3\.1 on prove-base/1' -and $real.text -match 'package for v1\.3\.1 downloads') 'A confirmed RollbackFix promotion tags the fix release from the base branch with bank.mjs release, which pushes the tag only'
    Check (@($global:ProveCalls | Where-Object { $_ -like 'node*publish-fix*' -or $_ -like 'git*push*' }).Count -eq 0 -and @($global:ProveCalls | Where-Object { $_ -like 'az *' -and $_ -notlike 'az account show*' -and $_ -notlike 'az resource show*' }).Count -eq 0) 'It uses no publish-fix, no git push of its own and, with scope Release, no Azure change'
    $global:ProveCalls.Clear()
    $again = & $run ($fixPromote + @{ ConfirmPromotion = $true })
    Check ($again.text -match 'already exists on the remote; not tagging again' -and @($global:ProveCalls | Where-Object { $_ -like 'node*bank.mjs release*' }).Count -eq 0) 'A fix release that already exists is not tagged again'
    & $prepareFix; $global:ProveState.releaseExit = 1
    Throws { & $runner -SkinPath $skinPath @fixPromote -ConfirmPromotion } 'release failed: The tag already exists' 'A failing bank.mjs release is reported, not hidden'
    & $prepareFix; $global:ProveState.ancestorExit = 1; $global:ProveState.tags = @('v1.3.1')
    Throws { & $runner -SkinPath $skinPath @fixPromote -ConfirmPromotion } 'does not contain the merged fix' 'A fix release that lacks the merged fix is refused on the RollbackFix lane too'
    & $prepareFix; $global:ProveState.pr.baseRefName = 'main'
    Throws { & $runner -SkinPath $skinPath @fixPromote -ConfirmPromotion } 'targets main, not prove-base/1' 'Promote refuses a pull request that was merged somewhere else'
    & $prepareFix
    Throws { & $runner -SkinPath $skinPath @fixPromote -Round 2 -ConfirmPromotion } 'base branch .prove-base/1.*prove-base/2' 'A Check from another round does not carry over'
    & $prepareFix; $global:ProveState.pr.state = 'OPEN'; $global:ProveState.pr.mergeCommit = $null
    Throws { & $runner -SkinPath $skinPath @fixPromote -ConfirmPromotion } 'never merges' 'Promote still refuses until a person has merged the pull request'
    Check ((& $writes) -eq 0) 'None of those refusals changed anything'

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
    Check ($skill -match 'Every GitHub write needs a person''s approval' -and $skill -match 'one CreateGithubIssue call, the approval card' -and $skill -match 'no pull request tool and no GitHub credential') 'The skill keeps GitHub writes behind approval and says the agent has no pull request tool or credential'
    Check ($skill -match 'Leave the assignee empty' -and $skill -match 'Assign copilot yourself only if the person asks you to' -and $skill -match 'do not guess one' -and $skill -match 'say that no one is assigned yet' -and $skill -match 'do not try to assign, open, review, approve or merge' -and $config.instructions['friday-prove'] -match 'leave the assignee empty') 'The agent leaves the issue unassigned, never assigns Copilot unless asked, and does not guess a login: a person assigns Copilot with the script that sets the branch'
    Check ($skill -match 'Fix the application code, not only a test' -and $skill -match 'A test without a code fix is not what is being asked for') 'The issue asks for a code fix as well as a test'
    Check ($skill -match 'app/test/regression/<short-incident-name>\.test\.js' -and $skill -match 'must each fail on' -and $skill -match 'Suspected cause' -and $skill -match 'Top application frame' -and $skill -match 'bank-run/N') 'The issue asks for a permanent fix with a regression test in app/test/regression, the failing cases, the evidence and the suspected file and line'
    Check ($skill -match 'Under 2,000 characters' -and $skill -match 'at most 20 backticks' -and $skill -match 'not the alert instance ID') 'The skill states the size limit and does not use the alert instance ID as the marker'
    Check ($skill -match 'Do not propose this until a person tells you' -and $skill -match 'Never propose this in the same turn as the issue' -and $skill -match 'example-owner/ticketing-app' -and $skill -match 'WEBSITE_RUN_FROM_PACKAGE=https://github\.com/example-owner/ticketing-app/releases/download/<tag>') 'The promotion card waits for the evidence and is pinned to the one repository and one setting'
    Check ($skill -notmatch '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|/subscriptions/|azurewebsites|sre\.azure\.com' -or $skill -match 'Never write a subscription') 'The skill carries no identifier of its own'
    Check ($skill -match 'The fix must fail closed' -and $skill -match 'Fail closed: a missing payment gateway setting must never let an order complete without payment authorisation' -and $skill -match 'Do not return early or skip it' -and $skill -match 'explicit simulated authorisation, logged and flagged as simulated' -and $skill -match 'else throw a safe error' -and $skill -match 'flagged simulated or an error, never a plain success') 'The issue tells Copilot to fail closed: no early return, an explicit flagged simulated authorisation or a safe error, and a test case that asserts it'
    Check ($skill -match 'all four of these' -and $skill -match 'read the change and it fails closed' -and $config.instructions['friday-prove'] -match 'fails closed' -and $config.instructions['friday-prove'] -match 'read the change') 'The agent proposes the promotion only after a person says they read the change and it fails closed'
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
    $owned = @('scripts/Invoke-FridayProve.ps1', 'scripts/lib/SreFridayProve.psm1', 'scripts/lib/SreFridayProveReview.psm1', 'tests/Test-FridayProve.ps1', 'docs/friday-prove.md', 'config/runsheet/friday-prove.md', 'config/acts/friday-prove/README.md', 'config/acts/friday-prove/instructions.txt', 'config/acts/friday-prove/skills/friday-prove-handoff.md')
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
    foreach ($name in $identityNames) { [Environment]::SetEnvironmentVariable($name, $previousIdentity[$name]) }
    foreach ($path in $temps) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }
}
