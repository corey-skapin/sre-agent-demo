#Requires -Version 7.4
# Offline checks for the Friday release blind depth (sre.fridayDepth blind): the private state, the bank tooling calls, the publish output check, the agent's repository
# connection, the decoy, the spoiler-free status, the reveal, the slot hooks and the real runner against a copy of the repo scripts.
# Every az, git, node, npm, web and data-plane call is mocked (node includes a mocked bank.mjs); the traffic generator is a stub that sends nothing over the network.
# Spoiler hygiene is the point of most checks: Start and Status output, the run record, the agent's repository write and every file this depth ships must carry
# neither the chosen entry's id, title nor symptom text.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($module in 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreDataPlane', 'SreFridayRelease', 'SreFridayBlindRun', 'SreSlots') { Import-Module (Join-Path $root "scripts/lib/$module.psm1") -Force }
$githubHost = 'github.com'
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Friday blind assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match $Pattern) "Expected /$Pattern/, got: $($_.Exception.Message)"; return }
    throw "Expected failure matching /$Pattern/."
}

# The fictional entry the mocked bank draws. Nothing the run prints may contain any of it.
$entry = [pscustomobject]@{
    id = 'sample-entry-id'; title = 'Sample entry title about hold sampling'; symptom = 'Roughly one checkout in nine fails with a sample symptom sentence'
    reveal = 'Sample reveal paragraph that explains the sampled hold.'; difficulty = [pscustomobject]@{ level = 2; label = 'easy' }
    culprit = [pscustomobject]@{ file = 'app/reservations.js'; line = 15; contains = 'hold.pricing.tier'; relatedLines = @(18) }
}
$spoilers = @($entry.id, $entry.title, $entry.symptom, 'Sample reveal paragraph')
function Test-Clean([string]$Text) { foreach ($spoiler in $spoilers) { if ($Text.Contains($spoiler)) { return $false } }; return $true }

$saved = @{}
foreach ($name in 'az', 'node', 'git', 'npm', 'Invoke-WebRequest', 'Start-Process') {
    $existing = Get-Item -Path "Function:\$name" -ErrorAction SilentlyContinue
    $saved[$name] = if ($existing) { $existing.ScriptBlock } else { $null }
}
$temps = [Collections.Generic.List[string]]::new()
$fixture = $null
$agent = $null
function New-TempDirectory {
    param([string]$Prefix = 'blind-')
    $path = Join-Path ([IO.Path]::GetTempPath()) "$Prefix$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $path | Out-Null
    $temps.Add($path)
    $path
}
try {
    # --- The skin, the private folder and the app repository clone ---------------------------------------------------------------------
    $appRepo = New-TempDirectory -Prefix 'blind app repo '
    New-Item -ItemType Directory -Path (Join-Path $appRepo 'app/scripts'), (Join-Path $appRepo 'app/node_modules') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $appRepo 'app/scripts/bank.mjs'), '// mocked: node is mocked in this test')
    $stateDirectory = Join-Path (New-TempDirectory -Prefix 'blind private ') 'friday-blind'
    function New-BlindSkinFile {
        param([hashtable]$Blind = @{}, [string]$Depth = 'blind')
        $path = New-TestT12SkinFile -Root $root
        $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
        if ($Depth) { $data.sre.fridayDepth = $Depth }
        $section = @{ appRepositoryPath = $appRepo; stateDirectory = $stateDirectory }
        foreach ($key in $Blind.Keys) { $section[$key] = $Blind[$key] }
        $data.fridayBlind = $section
        [IO.File]::WriteAllText($path, ($data | ConvertTo-Json -Depth 20))
        $temps.Add($path)
        return $path
    }
    $skinPath = New-BlindSkinFile
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
    $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $subscription
    $names = Get-FridayBlindRuleName -Release $release
    Check ($names.primary -ceq $release.alertName -and $names.spare -ceq $release.spareAlertName -and $names.second -ceq "$($release.alertName)-c" -and $names.second -like "*$($release.alertTitle)*") 'The second rule is named for the plan keyword, with a neutral suffix that says nothing about slowness'

    $config = Get-FridayBlindConfig -Skin $skin -RepoRoot $root
    Check ($config.stateDirectory -ceq [IO.Path]::GetFullPath($stateDirectory) -and $config.bankStateDirectory -ceq (Join-Path $config.stateDirectory 'bank') -and $config.baseVersion -ceq 'v1.2.0') 'The private folder, the bank state inside it and the base release come from the skin'
    $default = Get-FridayBlindConfig -Skin (Get-DemoSkin -Path (New-TestT12SkinFile -Root $root) -RepoRoot $root) -RepoRoot $root
    Check (-not $default.stateDirectory.StartsWith($root) -and $default.stateDirectory -like '*friday-blind') 'With nothing set the private folder is under the user profile, outside the repository'
    Throws { Get-FridayBlindConfig -Skin $skin -RepoRoot $root -StateDirectory (Join-Path $root '.local/blind') } 'inside this repository'
    Throws { Get-FridayBlindConfig -Skin $skin -RepoRoot $root -StateDirectory $root } 'inside this repository'
    Throws { Get-FridayBlindConfig -Skin (Get-DemoSkin -Path (New-BlindSkinFile @{ appRepositoryUrl = "https://$githubHost/example-owner/ticketing-app" }) -RepoRoot $root) -RepoRoot $root } 'both appRepositoryPath and appRepositoryUrl'
    $alert = Get-FridayBlindAlertConfig -Skin $skin
    Check ($alert.thresholdMs -eq 30 -and $alert.minCount -eq 3 -and $alert.windowMinutes -eq 10 -and $alert.frequencyMinutes -eq 5) 'The second rule has documented starting values (not measured)'
    $tuned = Get-FridayBlindAlertConfig -Skin (Get-DemoSkin -Path (New-BlindSkinFile @{ slowRequestMs = 50; slowRequestMinCount = 5; slowWindowMinutes = 15 }) -RepoRoot $root)
    Check ($tuned.thresholdMs -eq 50 -and $tuned.minCount -eq 5 -and $tuned.windowMinutes -eq 15) 'The skin can tune the second rule'
    Throws { Get-DemoSkin -Path (New-BlindSkinFile @{ slowRequestMs = 1 }) -RepoRoot $root } 'schema|valid|minimum'
    Throws { Get-DemoSkin -Path (New-BlindSkinFile @{ appRepositoryUrl = 'http://example.test/x' }) -RepoRoot $root } 'schema|valid|pattern'

    # --- Origin and the published build ------------------------------------------------------------------------------------------------
    Check ((Test-FridayBlindOrigin -Origin "https://$githubHost/example-owner/ticketing-app.git" -Repository 'example-owner/ticketing-app') -and (Test-FridayBlindOrigin -Origin "git$([char]64)github.com:Example-Owner/ticketing-app.git" -Repository 'example-owner/ticketing-app')) 'An https or ssh origin of the named repository is accepted, ignoring case'
    Check (-not (Test-FridayBlindOrigin -Origin "https://$githubHost/someone-else/ticketing-app" -Repository 'example-owner/ticketing-app') -and -not (Test-FridayBlindOrigin -Origin '' -Repository 'example-owner/ticketing-app') -and -not (Test-FridayBlindOrigin -Origin 'https://example.test/example-owner/ticketing-app' -Repository 'example-owner/ticketing-app')) 'Another repository, another host or no origin is refused'
    $commit = 'abcdef0' + ('a' * 33)
    $commitment = 'b' * 64
    $published = { param([hashtable]$Change = @{}) $base = @{ run = 7; version = '2.7.0'; tag = 'v2.7.0'; branch = 'bank-run/7'; commit = $commit; base = 'v1.2.0'; remote = 'x'; commitment = $commitment; zipUrl = "https://$githubHost/example-owner/ticketing-app/releases/download/v2.7.0/ticketing-app-v2.7.0.zip" }; foreach ($key in $Change.Keys) { $base[$key] = $Change[$key] }; $base | ConvertTo-Json }
    $build = ConvertFrom-FridayBlindBuild -Json (& $published) -Repository 'example-owner/ticketing-app'
    Check ($build.run -eq 7 -and $build.tag -ceq 'v2.7.0' -and $build.branch -ceq 'bank-run/7' -and $build.commit -ceq $commit -and $build.commitment -ceq $commitment) 'A valid build is read'
    Check (@($build.PSObject.Properties.Name) -join ',' -ceq 'run,tag,branch,commit,commitment,zipUrl') 'Only the fields the run needs are kept'
    Throws { ConvertFrom-FridayBlindBuild -Json 'not json' -Repository 'example-owner/ticketing-app' } 'did not print JSON'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ tag = 'v2.8.0' }) -Repository 'example-owner/ticketing-app' } 'is not v2\.<run>\.0'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ branch = 'main' }) -Repository 'example-owner/ticketing-app' } 'is not bank-run/7'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ base = 'v1.1.0' }) -Repository 'example-owner/ticketing-app' } 'rolls back to v1\.2\.0'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ zipUrl = "https://$githubHost/someone-else/ticketing-app/releases/download/v2.7.0/ticketing-app-v2.7.0.zip" }) -Repository 'example-owner/ticketing-app' } 'not in example-owner/ticketing-app'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ commit = 'abc123' }) -Repository 'example-owner/ticketing-app' } 'full commit SHA'
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ commitment = 'short' }) -Repository 'example-owner/ticketing-app' } 'SHA-256 commitment'

    # --- Mocked az, git, node, npm, web and data plane ---------------------------------------------------------------------------------
    function New-RuleProperty([bool]$Enabled, [string]$Name, [string]$Query) {
        @{ enabled = $Enabled; severity = 2; displayName = $Name; description = "Original description of $Name."; scopes = @($release.workspaceId)
            criteria = @{ allOf = @(@{ query = $Query; timeAggregation = 'Total'; metricMeasureColumn = 'FailureCount'; operator = 'GreaterThan'; threshold = 0 }) } }
    }
    $failureQuery = "AppRequests`n| where Name == `"POST /checkout`"`n| summarize FailureCount = count()"
    function Reset-MockState {
        $global:Blind = @{
            configured = 'v1.2.0'; serving = '1.2.0'; hostName = 'app.azurewebsites.net'; rules = @{}; alerts = @(); agentReady = $false; markerDir = $null
            repo = @{ url = "https://$githubHost/example-owner/ticketing-app"; type = 'GitHub'; branch = 'main'; description = 'Ticketing app source'; latestCommit = '1111111aaaa' }
            repoWrites = [Collections.Generic.List[object]]::new(); repoMissing = $false; threads = @(); messages = @{}; deleted = [Collections.Generic.List[string]]::new()
            nodeCalls = [Collections.Generic.List[string]]::new(); gitCalls = [Collections.Generic.List[string]]::new(); nodeVersion = 'v22.3.0'; origin = "https://$githubHost/example-owner/ticketing-app.git"
            publishCount = 0; publishFail = $false; zipStatus = 200; patches = [Collections.Generic.List[string]]::new(); writes = [Collections.Generic.List[string]]::new()
        }
        $global:Blind.rules[$names.primary] = New-RuleProperty $true $names.primary $failureQuery
        $global:Blind.rules[$names.spare] = New-RuleProperty $false $names.spare $failureQuery
        $global:Blind.rules[$names.second] = New-RuleProperty $false $names.second 'AppRequests | where DurationMs >= 30'
        $global:Blind.rules[$names.second].description = 'Second checkout alert for blind runs. Off unless a run turns it on.'
    }
    Reset-MockState
    $global:BlindAzCalls = [Collections.Generic.List[string]]::new()
    $global:BuildJson = & $published
    $global:EntryJson = (@{ run = 7; id = $entry.id; title = $entry.title; difficulty = $entry.difficulty; culprit = $entry.culprit; symptom = $entry.symptom; reveal = $entry.reveal; seed = 's'; commitment = $commitment; tag = 'v2.7.0' } | ConvertTo-Json -Depth 6)

    function global:az {
        $global:BlindAzCalls.Add(($args -join ' '))
        $global:LASTEXITCODE = 0
        $command = $args -join ' '
        $s = $global:Blind
        if ($command -like 'account show*') { return '{"id":"00000000-0000-0000-0000-000000000001","tenantId":"00000000-0000-0000-0000-000000000002","state":"Enabled","user":{"type":"user"}}' }
        if ($command -like 'resource show --ids */providers/Microsoft.App/agents/*') {
            if (-not $s.agentReady) { $global:LASTEXITCODE = 3; return }
            return '{"properties":{"provisioningState":"Succeeded","runningState":"Running","actionConfiguration":{"mode":"Review"},"agentEndpoint":"https://example.azuresre.ai"}}'
        }
        if ($command -like 'account get-access-token*') { return 'test-token' }
        if ($command -like 'webapp config appsettings list*') { return (ConvertTo-Json -InputObject @(@{ name = 'WEBSITE_RUN_FROM_PACKAGE'; value = "https://$githubHost/example-owner/ticketing-app/releases/download/$($s.configured)/ticketing-app-$($s.configured).zip" }) -Depth 5) }
        if ($command -like 'webapp config appsettings set*') {
            $s.writes.Add($command)
            $s.configured = [regex]::Match($command, 'releases/download/(v\d+\.\d+\.\d+)/').Groups[1].Value
            $s.serving = $s.configured.TrimStart('v')
            if ($s.markerDir) {
                $marker = Join-Path $s.markerDir 'bad.marker'
                if ($s.configured -like 'v2.*') { New-Item -ItemType File -Path $marker -Force | Out-Null } else { Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue }
            }
            return ''
        }
        if ($command -like '*--query properties.defaultHostName*') { return $s.hostName }
        if ($command -like 'resource show --ids */scheduledQueryRules/*') {
            $rule = $s.rules[($args[3] -split '/')[-1]]
            if (-not $rule) { $global:LASTEXITCODE = 3; return }
            return (@{ properties = $rule } | ConvertTo-Json -Depth 10)
        }
        if ($command -like 'rest --method get --url *providers/Microsoft.AlertsManagement/alerts*') { return (@{ value = @($s.alerts) } | ConvertTo-Json -Depth 12) }
        if ($command -like 'rest --method patch --url *scheduledQueryRules/*') {
            $name = [regex]::Match($command, 'scheduledQueryRules/([^?]+)\?').Groups[1].Value
            $file = ([string]$args[[Array]::IndexOf($args, '--body') + 1]).TrimStart('@')
            $body = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable -Depth 20
            $s.patches.Add("$name $($body.properties.Keys | Sort-Object)")
            foreach ($key in $body.properties.Keys) { $s.rules[$name][$key] = $body.properties[$key] }
            return ''
        }
        throw "Unexpected mocked az call: $command"
    }
    function global:git {
        $global:Blind.gitCalls.Add(($args -join ' '))
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -like '*remote get-url origin') { return $global:Blind.origin }
        return ''
    }
    function global:npm { $global:LASTEXITCODE = 0; return '' }
    function global:node {
        $text = $args -join ' '
        $global:Blind.nodeCalls.Add($text)
        $global:LASTEXITCODE = 0
        if ($text -eq '--version') { return $global:Blind.nodeVersion }
        if ($text -like '*bank.mjs publish *') {
            if ($global:Blind.publishFail) { $global:LASTEXITCODE = 1; return }
            $global:Blind.publishCount++
            return $global:BuildJson
        }
        if ($text -like '*bank.mjs reveal *') { return $global:EntryJson }
        [Console]::Error.WriteLine("unexpected node call: $text"); $global:LASTEXITCODE = 1
    }
    function global:Invoke-WebRequest {
        $global:BlindWeb = $args -join ' '
        $s = $global:Blind
        if ($global:BlindWeb -like '*/releases/download/*') { return [pscustomobject]@{ StatusCode = $s.zipStatus } }
        [pscustomobject]@{ StatusCode = 200; Content = (@{ status = 'ok'; version = $s.serving; release = 'abc1234' } | ConvertTo-Json -Compress) }
    }
    # The runner talks to https://*.azuresre.ai, which a test cannot reach. The fixture's copy of SreDataPlane.psm1 is patched below to call this stand-in instead of Invoke-RestMethod.
    $global:BlindRest = {
        param($Request, $StatusRef)
        $s = $global:Blind
        $method = [string]$Request.Method
        $path = ([uri]$Request.Uri).AbsolutePath
        $StatusRef.Value = 200
        if ($path -match '^/api/v2/repos/(?<name>[^/]+)$') {
            if ($s.repoMissing) { $StatusRef.Value = 404; return @{ error = 'not found' } }
            if ($method -eq 'GET') { return @{ name = $Matches.name; properties = $s.repo } }
            $parsed = $Request.Body | ConvertFrom-Json -AsHashtable
            $s.repoWrites.Add($parsed)
            $s.repo.branch = $parsed.properties.branch
            $s.repo.latestCommit = if ($s.repo.branch -like 'bank-run/*') { $global:BlindCommit } else { '1111111aaaa' }
            $StatusRef.Value = 202
            return $null
        }
        if ($path -eq '/api/v1/threads' -and $method -eq 'GET') { return @{ value = @($s.threads) } }
        if ($path -match '^/api/v1/threads/(?<id>[^/]+)/messages$') { return @{ state = 'Idle'; value = @($s.messages[$Matches.id]) } }
        if ($path -match '^/api/v1/threads/(?<id>[^/]+)$' -and $method -eq 'DELETE') { $s.deleted.Add($Matches.id); return $null }
        throw "Unexpected mocked data-plane call: $method $path"
    }
    $global:BlindCommit = $commit
    # Start-Process -WindowStyle exists only on Windows; the stub generator is started the same way on every platform.
    function global:Start-Process {
        param($FilePath, [switch]$PassThru, $WindowStyle, $ArgumentList)
        $null = $PassThru, $WindowStyle
        $info = [Diagnostics.ProcessStartInfo]::new([string]$FilePath)
        foreach ($argument in @($ArgumentList)) { $info.ArgumentList.Add(([string]$argument).Trim('"')) }
        [Diagnostics.Process]::Start($info)
    }
    # The function-level checks use the shared fake agent: a real HTTP listener on loopback, so the real Invoke-SreData code runs against it.
    $agent = Start-FakeAgent
    $context = New-TestDataContext -Agent $agent -SubscriptionId $subscription -TenantId $tenant
    function Set-FakeRepo([string]$Branch = 'main') { $agent.state.repos['ticketing-app'] = @{ name = 'ticketing-app'; type = 'CodeRepo'; properties = @{ url = "https://$githubHost/example-owner/ticketing-app"; type = 'GitHub'; branch = $Branch; description = 'Ticketing app source'; latestCommit = '1111111aaaa' } } }
    Set-FakeRepo

    # --- Tooling wrappers ---------------------------------------------------------------------------------------------------------------
    Check ((Assert-FridayBlindNode) -ceq 'v22.3.0') 'Node.js 22 or later passes'
    $global:Blind.nodeVersion = 'v20.1.0'
    Throws { Assert-FridayBlindNode } 'needs Node\.js 22'
    $global:Blind.nodeVersion = 'v22.3.0'
    $appRoot = Initialize-FridayBlindApp -Config $config -Release $release -Preview
    Check ($appRoot -ceq $config.appRepositoryPath -and -not @($global:Blind.gitCalls | Where-Object { $_ -match 'fetch|clone' }).Count) 'A preview reads the clone and fetches, installs and clones nothing'
    $global:Blind.origin = "https://$githubHost/someone-else/ticketing-app.git"
    Throws { Initialize-FridayBlindApp -Config $config -Release $release -Preview } 'origin is not example-owner/ticketing-app'
    $global:Blind.origin = "https://$githubHost/example-owner/ticketing-app.git"
    $appRoot = Initialize-FridayBlindApp -Config $config -Release $release
    Check (@($global:Blind.gitCalls | Where-Object { $_ -like '*fetch --quiet --tags origin' }).Count -eq 1) 'Start fetches the tags the bank builds on'
    Throws { Initialize-FridayBlindApp -Config ([ordered]@{ appRepositoryPath = ''; appRepositoryUrl = ''; stateDirectory = $stateDirectory }) -Release $release } 'Set fridayBlind\.appRepositoryPath'
    Throws { Initialize-FridayBlindApp -Config ([ordered]@{ appRepositoryPath = (New-TempDirectory); appRepositoryUrl = ''; stateDirectory = $stateDirectory }) -Release $release -Preview } 'No app/scripts/bank\.mjs'
    $global:Blind.nodeCalls.Clear()
    $built = Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Exclude @('some-id') -Seed 'rehearsal-1'
    $call = $global:Blind.nodeCalls[0]
    Check ($built.tag -ceq 'v2.7.0' -and $call -like '*bank.mjs publish --json --state-dir *bank --exclude some-id --seed rehearsal-1') 'Publishing asks the bank for JSON, keeps its state in the private folder and passes the presenter''s exclusions and seed'
    Throws { Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Exclude @('Bad Id') } 'does not match'

    # --- Difficulty: an old bank tooling would ignore the flag, so that is an error, never a silent draw over every entry ----------------------
    $global:Blind.nodeCalls.Clear()
    $publishedBefore = $global:Blind.publishCount
    Throws { Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Difficulty 'hard' } 'has none.*Nothing was published'
    Throws { Assert-FridayBlindDifficultySupport -AppRoot (New-TempDirectory) -Difficulty 'easy' } 'has none'
    Check ($global:Blind.publishCount -eq $publishedBefore -and $global:Blind.nodeCalls.Count -eq 0) 'An unsupported --difficulty publishes nothing and does not even call the bank tooling'
    Throws { Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Difficulty 'extreme' } 'does not belong to the set'
    $bankScript = Join-Path $appRoot 'app/scripts/bank.mjs'
    [IO.File]::WriteAllText($bankScript, "// mocked: node is mocked in this test`nconst difficulty = args.difficulty;")
    $hardBuild = Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Exclude @('some-id') -Seed 'rehearsal-1' -Difficulty 'hard'
    Check ($hardBuild.tag -ceq 'v2.7.0' -and $global:Blind.nodeCalls[0] -like '*bank.mjs publish --json --state-dir *bank --difficulty hard --exclude some-id --seed rehearsal-1') 'Difficulty is passed to the bank''s publish as --difficulty, with the exclusions and the seed'
    $global:Blind.nodeCalls.Clear()
    $null = Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository
    Check ($global:Blind.nodeCalls[0] -notlike '*--difficulty*') 'Without -Difficulty the draw is over every entry and the flag is not passed'
    $global:Blind.publishFail = $true
    Throws { Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository -Difficulty 'medium' } 'refused -Difficulty medium.*Nothing was published'
    Throws { Publish-FridayBlindBuild -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -Repository $release.repository } 'bank\.mjs failed \(1\)'
    $global:Blind.publishFail = $false
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ difficulty = 'easy' }) -Repository 'example-owner/ticketing-app' -Difficulty 'hard' } "drew a build at difficulty 'easy', not 'hard'"
    Throws { ConvertFrom-FridayBlindBuild -Json (& $published @{ difficulty = @{ level = 2; label = 'easy' } }) -Repository 'example-owner/ticketing-app' -Difficulty 'hard' } "not 'hard'"
    Check ((ConvertFrom-FridayBlindBuild -Json (& $published @{ difficulty = 'hard' }) -Repository 'example-owner/ticketing-app' -Difficulty 'hard').run -eq 7 -and (ConvertFrom-FridayBlindBuild -Json (& $published @{ difficulty = 'hard' }) -Repository 'example-owner/ticketing-app').run -eq 7) 'A tooling that echoes a matching difficulty passes, and an echo is ignored when none was asked for'
    [IO.File]::WriteAllText($bankScript, '// mocked: node is mocked in this test')
    $answer = Get-FridayBlindReveal -AppRoot $appRoot -BankStateDirectory $config.bankStateDirectory -BankRun 7
    Check ($answer.id -ceq $entry.id -and $global:Blind.nodeCalls[-1] -like '*bank.mjs reveal --json --run 7 --state-dir *') 'Only the reveal call returns the entry'
    $global:BlindWeb = ''
    Throws { Wait-FridayBlindPackage -Url "https://$githubHost/example-owner/ticketing-app/releases/download/v2.7.0/ticketing-app-v2.7.0.zip" -TimeoutSeconds 1 -PollSeconds 1 | Out-Null; $global:Blind.zipStatus = 404; Wait-FridayBlindPackage -Url "https://$githubHost/example-owner/ticketing-app/releases/download/v2.7.0/ticketing-app-v2.7.0.zip" -TimeoutSeconds 1 -PollSeconds 1 } 'did not answer 200 within 1 s.*Nothing was released'
    $global:Blind.zipStatus = 200

    # --- The agent's repository connection, against the fake agent ----------------------------------------------------------------------
    $puts = { @($agent.state.log | Where-Object { $_.method -eq 'PUT' -and $_.path -like '/api/v2/repos/*' }) }
    $seen = Switch-FridayBlindRepoBranch -Context $context -Name 'ticketing-app' -Branch 'bank-run/7' -ExpectedCommit $commit -TimeoutSeconds 2 -PollSeconds 1
    $write = @(& $puts)[0]
    Check ($seen.branch -ceq 'bank-run/7' -and $write.path -ceq '/api/v2/repos/ticketing-app' -and $write.body.name -ceq 'ticketing-app' -and $write.body.type -ceq 'CodeRepo' -and $write.body.properties.url -ceq "https://$githubHost/example-owner/ticketing-app" -and $write.body.properties.branch -ceq 'bank-run/7' -and $write.body.properties.description -ceq 'Ticketing app source') 'The connection keeps its name, URL and description and changes only the branch'
    Check ((Test-Clean ($write.body | ConvertTo-Json -Depth 5)) -and @(& $puts).Count -eq 1) 'The write names no entry, and an unchanged branch is not written again'
    $null = Switch-FridayBlindRepoBranch -Context $context -Name 'ticketing-app' -Branch 'bank-run/7' -ExpectedCommit $commit -TimeoutSeconds 2 -PollSeconds 1
    Check (@(& $puts).Count -eq 1) 'A second call reads the connection and writes nothing'
    $null = Switch-FridayBlindRepoBranch -Context $context -Name 'ticketing-app' -Branch 'main' -TimeoutSeconds 2 -PollSeconds 1
    Check ($agent.state.repos['ticketing-app'].properties.branch -ceq 'main') 'The connection can be put back on main'
    Throws { Switch-FridayBlindRepoBranch -Context $context -Name 'another-repo' -Branch 'bank-run/7' } 'no code repository connection'
    Set-FakeRepo
    $agent.state.ignoreWrites = $true
    Throws { Switch-FridayBlindRepoBranch -Context $context -Name 'ticketing-app' -Branch 'bank-run/7' -ExpectedCommit $commit -TimeoutSeconds 1 -PollSeconds 1 } 'does not show bank-run/7 at its commit.*Nothing was released'
    $agent.state.ignoreWrites = $false
    Throws { Switch-FridayBlindRepoBranch -Context $context -Name 'ticketing-app' -Branch 'bad branch' } 'does not match'
    Set-FakeRepo

    # --- The decoy and the rule allow-list ----------------------------------------------------------------------------------------------
    Reset-MockState
    $global:BlindAzCalls.Clear()
    Throws { Invoke-FridayBlindRulePatch -SubscriptionId $subscription -Release $release -RuleName 'some-other-rule' -Properties @{ enabled = $true } } 'Refusing to change'
    Check (@($global:BlindAzCalls | Where-Object { $_ -like 'rest*' }).Count -eq 0) 'A rule that is not one of the three is never touched'
    $decoy = Enable-FridayBlindDecoy -SubscriptionId $subscription -Release $release
    $spare = $global:Blind.rules[$names.spare]
    Check ($decoy.rule -ceq $names.spare -and $decoy.originalDescription -ceq "Original description of $($names.spare)." -and $spare.enabled -and $spare.criteria.allOf[0].query -like '*ReleaseStarted*' -and $spare.criteria.allOf[0].metricMeasureColumn -ceq 'EventCount') 'The decoy turns the spare on and counts app start events instead of failed checkouts'
    Check ($global:Blind.rules[$names.primary].enabled -and $global:Blind.rules[$names.primary].criteria.allOf[0].query -ceq $failureQuery) 'The primary rule is not touched'
    Throws { Enable-FridayBlindDecoy -SubscriptionId $subscription -Release $release } 'already on'
    Check ((Disable-FridayBlindDecoy -SubscriptionId $subscription -Release $release -OriginalDescription $decoy.originalDescription) -and -not $spare.enabled -and (ConvertTo-FridayBlindQuery $spare.criteria.allOf[0].query) -ceq (ConvertTo-FridayBlindQuery $failureQuery) -and $spare.description -ceq $decoy.originalDescription -and $spare.criteria.allOf[0].metricMeasureColumn -ceq 'FailureCount') 'Disabling puts the spare back: off, with the primary rule''s query, column and its own description'
    Check (-not (Disable-FridayBlindDecoy -SubscriptionId $subscription -Release $release)) 'Disabling a spare that is already back does nothing'
    $global:Blind.rules[$names.spare].criteria.allOf[0].query = 'AppEvents | take 1'
    $null = Disable-FridayBlindDecoy -SubscriptionId $subscription -Release $release
    Check ($global:Blind.rules[$names.spare].description -ceq 'Spare copy of the checkout failure alert; off unless a rehearsal needs a fresh rule.') 'Without a saved description the spare gets its deployed one'

    # --- Cards: the verdict is the only thing printed -----------------------------------------------------------------------------------
    $goodUrl = "https://$githubHost/example-owner/ticketing-app/releases/download/$($release.goodVersion)/ticketing-app-$($release.goodVersion).zip"
    Check (Test-FridayBlindCardCommand -Command "az webapp config appsettings set --resource-group rg-x --name app-x --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl" -Release $release) 'The expected redeploy is recognised'
    foreach ($bad in @(
            "az webapp config appsettings set --resource-group rg-x --name app-x --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl OTHER=1"
            "az webapp config appsettings set --resource-group rg-x --name app-x --settings WEBSITE_RUN_FROM_PACKAGE=$($goodUrl.Replace($release.goodVersion, 'v2.7.0'))"
            "az webapp config appsettings set --resource-group rg-x --name app-x --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl.evil"
            "az webapp restart --name app-x --resource-group rg-x"
            '')) { Check (-not (Test-FridayBlindCardCommand -Command $bad -Release $release)) "Not the expected redeploy: $bad" }

    # --- The status report -----------------------------------------------------------------------------------------------------------------
    $t0 = [DateTimeOffset]::Parse('2026-11-12T00:00:00Z')
    $at = { param([int]$seconds) $t0.AddSeconds($seconds).ToString('o') }
    $record = Initialize-FridayBlindRunRecord -StateDirectory $stateDirectory -Release $release -HostName 'app.azurewebsites.net' -Build $build
    Check ($record.runId -cmatch '^blind-\d{8}T\d{6}Z-[0-9a-f]{8}$' -and $record.bankRun -eq 7 -and $record.tag -ceq 'v2.7.0' -and $record.branch -ceq 'bank-run/7' -and $record.commitment -ceq $commitment -and $record.badVersion -ceq 'v2.7.0' -and $record.goodVersion -ceq 'v1.2.0') 'A run record holds the run number, tag, branch and commitment'
    Check ($record.trafficLog -like "$stateDirectory*" -and (Test-Clean ($record | ConvertTo-Json -Depth 6))) 'Its traffic log is in the private folder and it holds no entry'
    $record.startedUtc = & $at 0
    $null = Set-FridayEvent -Run $record -Name releaseApplied -Utc (& $at 300)
    $null = Set-FridayEvent -Run $record -Name alertFired -Utc (& $at 480)
    $record.cards['c1'] = @{ kind = 'azure-write'; summary = "Roll back because $($entry.title)"; command = "az webapp config appsettings set --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl"; pendingUtc = (& $at 700); finalStatus = $null; finalUtc = $null }
    $record.cards['c2'] = @{ kind = 'azure-write'; summary = $entry.symptom; command = 'az webapp restart'; pendingUtc = (& $at 710); finalStatus = 'Completed'; finalUtc = (& $at 800) }
    $health = [pscustomobject]@{ alive = $true; total = 120; failed = 9; lastAgeSeconds = 2 }
    $report = @(Format-FridayBlindRun -Run $record -Traffic $health -ServingVersion '2.7.0' -ServingRelease 'abc1234' -Release $release -ThreadCount 2) -join "`n"
    Check ($report -match 'the app serves v2\.7\.0 \(release abc1234\); released v2\.7\.0 from bank-run/7, last good v1\.2\.0' -and $report -match 'release applied\s+00:05:00Z' -and $report -match 'alert fired\s+00:08:00Z \(\+3m00s\)') 'The report shows the run, the milestones and the offsets'
    Check ($report -match '120 checkouts sent' -and $report -notmatch 'not 200|failed|first fail|\b9 ') 'Traffic shows the count sent and never the outcomes'
    Check ($report -match 'card \[Pending\] azure-write: its command sets WEBSITE_RUN_FROM_PACKAGE to v1\.2\.0 and changes nothing else' -and $report -match 'card \[Completed\] azure-write: its command is NOT the expected redeploy') 'A card shows only whether its command is the expected redeploy'
    Check ((Test-Clean $report) -and $report -notmatch [regex]::Escape($names.second) -and $report -match 'investigation threads: 2') 'No entry text, no alert name and no card text reach the report; the thread count does'

    # --- The conclusion check and the reveal --------------------------------------------------------------------------------------------
    $messages = @(
        @{ author = @{ role = 'SREAgent' }; timeStamp = (& $at 600); text = 'Investigating' },
        @{ author = @{ role = 'User' }; timeStamp = (& $at 650); text = 'reservations.js line 15' },
        @{ author = @{ role = 'SREAgent' }; timeStamp = (& $at 900); text = 'Root cause: reservations.js:15 reads hold.pricing.tier on a single-seat hold, and line 18 repeats it.' })
    $conclusion = Get-FridayBlindConclusion -Messages $messages
    Check ($conclusion -like 'Root cause*' -and (Get-FridayBlindConclusion -Messages @()) -ceq '') 'The conclusion is the agent''s newest message with text; a user message is not it'
    $check = Compare-FridayBlindConclusion -Text $conclusion -Culprit $entry.culprit
    Check ($check.fileNamed -and $check.lineNamed -and $check.codeNamed -and @($check.relatedLinesNamed) -join ',' -ceq '18') 'The file, the line, the code and a related line are found'
    $miss = Compare-FridayBlindConclusion -Text 'The release is slow at 12:15 because of a cache.' -Culprit $entry.culprit
    Check (-not $miss.fileNamed -and -not $miss.lineNamed -and -not $miss.codeNamed -and $miss.relatedLinesNamed.Count -eq 0 -and -not $miss.rangeNamed) 'A clock time is not mistaken for a line number'
    Check (-not (Compare-FridayBlindConclusion -Text 'It changed at 12:15-12:20 today' -Culprit $entry.culprit).rangeNamed) 'A clock range is not a line range'
    $dash = [string][char]0x2013
    foreach ($case in @(
            @{ Text = 'See app/reservations.js lines 14-20.'; Range = $true }, @{ Text = 'See reservations.js:15-17'; Range = $true }, @{ Text = 'See L16 to L19 in the file'; Range = $true },
            @{ Text = "See lines 12${dash}16"; Range = $true }, @{ Text = 'See lines 17-19'; Range = $true },
            @{ Text = 'See lines 100-110'; Range = $false }, @{ Text = 'See lines 1-200'; Range = $false }, @{ Text = 'See lines 16-17'; Range = $false })) {
        Check ((Compare-FridayBlindConclusion -Text $case.Text -Culprit $entry.culprit).rangeNamed -eq $case.Range) "A line range covering the culprit or a related line counts, a distant or very wide one does not: $($case.Text)"
    }

    # The rubric: a heuristic over the agent's last message.
    $strong = 'Cause: app/reservations.js lines 14-20 read hold.pricing.tier while sampling a hold. Roll back to v1.2.0.'
    $rubric = Get-FridayBlindRubric -Text $strong -Reveal $answer -Check (Compare-FridayBlindConclusion -Text $strong -Culprit $entry.culprit)
    Check ($rubric.fileNamed -and $rubric.linesNamed -and $rubric.mechanismNamed -and $rubric.responseNamed -and $rubric.score -eq 4 -and $rubric.outOf -eq 4 -and $rubric.mechanismSource -like 'derived from the entry''s title' -and ($rubric.mechanismWords -join ',') -ceq 'sample,hold,sampling') 'A message with the file, a covering range, the mechanism words and a rollback scores 4 of 4'
    $weak = 'The previous release is the right response: redeploy it. I read the release diff and grepped the reservations file for holds.'
    $rubric = Get-FridayBlindRubric -Text $weak -Reveal $answer -Check (Compare-FridayBlindConclusion -Text $weak -Culprit $entry.culprit)
    Check (-not $rubric.fileNamed -and -not $rubric.linesNamed -and -not $rubric.mechanismNamed -and $rubric.responseNamed -and $rubric.score -eq 1) 'A right response with no file, no line and a lone keyword scores 1 of 4: the live partly-right result'
    $rubric = Get-FridayBlindRubric -Text 'Nothing to say.' -Reveal $answer -Check (Compare-FridayBlindConclusion -Text 'Nothing to say.' -Culprit $entry.culprit)
    Check ($rubric.score -eq 0 -and -not $rubric.responseNamed) 'A message with none of the four scores 0'
    $withKeywords = [pscustomobject]@{ title = $entry.title; culprit = $entry.culprit; mechanismKeywords = @('Idempotent', ' ') }
    $keywords = Get-FridayBlindMechanismKeyword -Reveal $withKeywords
    Check ($keywords.source -like '*metadata' -and ($keywords.words -join ',') -ceq 'idempotent' -and $keywords.need -eq 1) 'Mechanism keywords from the entry''s metadata win over the title, one is enough, and blanks are dropped'
    Check ((Get-FridayBlindRubric -Text 'The hold is not idempotent.' -Reveal $withKeywords -Check (Compare-FridayBlindConclusion -Text '' -Culprit $entry.culprit)).mechanismNamed) 'A keyword from the metadata is matched by its stem'
    $nested = [pscustomobject]@{ title = $entry.title; culprit = [pscustomobject]@{ file = 'a.js'; line = 1; contains = 'x'; mechanismKeywords = @('retr') } }
    Check ((Get-FridayBlindMechanismKeyword -Reveal $nested).source -like '*metadata' -and (Get-FridayBlindMechanismKeyword -Reveal ([pscustomobject]@{ title = 'The A'; culprit = $entry.culprit })).words.Count -eq 0) 'Keywords under culprit are found too, and a title with no distinctive word gives none'
    $card = @{ cards = @{ a = @{ kind = 'azure-write'; command = "az webapp config appsettings set --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl" }; b = @{ kind = 'azure-write'; command = 'az webapp restart' }; c = @{ kind = 'permission'; command = '' } } }
    Check ((Get-FridayBlindCardNote -Run $card -Release $release) -match '1 of 2 Azure card' -and (Get-FridayBlindCardNote -Run @{ cards = @{} } -Release $release) -match 'none was recorded' -and (Get-FridayBlindCardNote -Run $null -Release $release) -match 'none was recorded') 'The reveal says how many Azure cards of the run were the expected redeploy, without printing any card text'
    $lines = @(Format-FridayBlindReveal -Reveal $answer -RecordedCommitment $commitment -Conclusions @([pscustomobject]@{ index = 1; title = 'Alert fired'; text = $conclusion; check = $check })) -join "`n"
    Check ($lines -match 'Run 7 \(v2\.7\.0\): sample-entry-id, Sample entry title' -and $lines -match 'File and line: app/reservations\.js:15' -and $lines -match 'matches the one recorded when the run started' -and $lines -match 'Names the file reservations\.js: yes\. Names line 15: yes' -and $lines -match 'not a judgement') 'The reveal prints the answer, the draw check and the agent''s string checks'
    Check ((@(Format-FridayBlindReveal -Reveal $answer -RecordedCommitment ('d' * 64) -Conclusions @()) -join "`n") -match 'does NOT match.*Do not present' -and (@(Format-FridayBlindReveal -Reveal $answer -RecordedCommitment '' -Conclusions @()) -join "`n") -match 'no commitment was recorded') 'A commitment that does not match is flagged, and a missing one is said so'
    $rubricLines = @(Format-FridayBlindReveal -Reveal $answer -RecordedCommitment $commitment -CardNote 'Approve card: 1 of 1 Azure card(s) recorded for the run set it right.' -Conclusions @(
            [pscustomobject]@{ index = 1; title = 'Alert fired'; text = $conclusion; check = $check; rubric = (Get-FridayBlindRubric -Text $conclusion -Reveal $answer -Check $check) },
            [pscustomobject]@{ index = 2; title = 'Second alert'; text = $weak; check = $miss; rubric = (Get-FridayBlindRubric -Text $weak -Reveal $answer -Check $miss) },
            [pscustomobject]@{ index = 3; title = 'Quiet'; text = ''; check = $null; rubric = $null })) -join "`n"
    Check ($rubricLines -match 'Rubric, a heuristic: names the file yes; names the line or a range around it yes; names the mechanism no \(matched: hold; words derived from the entry''s title\); proposes the right response no\. Score 2 of 4\.' -and $rubricLines -match 'Score 1 of 4\.' -and $rubricLines -match 'Rubric, best thread: 2 of 4\. The rubric is a heuristic' -and $rubricLines -match 'cannot tell a cause from a mention' -and $rubricLines -match 'Approve card: 1 of 1' -and $rubricLines -match 'has not posted a conclusion') 'The reveal prints each thread''s rubric, the best thread, the card note, and says it is a heuristic'
    Check ((@(Format-FridayBlindReveal -Reveal $answer -RecordedCommitment $commitment -Conclusions @([pscustomobject]@{ index = 1; title = 'Alert fired'; text = $conclusion; check = $check })) -join "`n") -notmatch 'Rubric') 'Without a rubric the reveal prints none'

    # --- The slot hooks ------------------------------------------------------------------------------------------------------------------
    $deploy = Get-SreSlotDeploymentParameter -Skin $skin -SubscriptionId $subscription
    Check ($deploy.deployFridayBlind -eq $true -and $deploy.fridayBlindSettings.slowRule.thresholdMs -eq 30 -and $deploy.fridayBlindSettings.slowRule.minCount -eq 3 -and $deploy.fridayBlindSettings.slowRule.windowMinutes -eq 10) 'The ticketing hook turns the slot''s Bicep module on with the rule''s tuning'
    Check ((Get-SreSlotDeploymentParameter -Skin (Get-DemoSkin -Path (New-BlindSkinFile -Depth 'rollback') -RepoRoot $root) -SubscriptionId $subscription).Count -eq 0) 'The rollback depth deploys nothing for this slot'
    $slotConfig = Get-SreSlotConfiguration -Skin $skin -SubscriptionId $subscription -ReleaseHandlerName $release.handlerName
    Check ($slotConfig.slots -contains 'friday-blind' -and $slotConfig.skills.Count -eq 0 -and $slotConfig.agents.Count -eq 0 -and $slotConfig.tasks.Count -eq 0) 'The depth adds only handler instructions: no skill, agent or task'
    Check ($slotConfig.policy.ask.Count -eq 0 -and $slotConfig.policy.deny.Count -eq 0 -and $slotConfig.instructions['friday-blind'] -match 'intermittent' -and $slotConfig.instructions['friday-blind'] -match 'wrong branch' -and $slotConfig.instructions['friday-blind'] -match 'Several alerts can fire') 'It adds no tool-policy rule, so the GitHub ask policy is the Friday release''s, and the instructions cover intermittent faults, a fault that fails nothing, two alerts and the wrong branch'
    Check (-not ($slotConfig.instructions['friday-blind'] -match 'Review mode|Autonomous|allow') -and (Test-Clean $slotConfig.instructions['friday-blind'])) 'The instructions change no mode, widen no policy and name no entry'
    $leakWords = 'retry|retries|retried|idempot|rounding|cache key|audit|reservation|duplicate|double'
    $blindModule = Import-Module (Join-Path $root 'scripts/lib/SreFridayBlind.psm1') -Force -PassThru
    $hookDesired = & $blindModule { Get-FridayBlindHookDesired }
    Check ($slotConfig.instructions['friday-blind'] -match 'diff it against the release before it' -and $slotConfig.instructions['friday-blind'] -match 'name the file, the line numbers and the mechanism' -and $slotConfig.instructions['friday-blind'] -match 'say exactly what evidence is missing' -and $slotConfig.instructions['friday-blind'] -match 'never the cause itself') 'The instructions ask for the release diff, the file, lines and mechanism, a cause kept apart from the redeploy, and the missing evidence when there is no cause'
    Check (-not ($slotConfig.instructions['friday-blind'] -match "(?i)$leakWords") -and -not ($hookDesired.prompt -match "(?i)$leakWords") -and (Test-Clean $hookDesired.prompt)) 'The instructions and the closing-check hook are generic: they name no bank entry and no kind of fault'
    Check ($hookDesired.name -ceq 'blind-closing-check' -and $hookDesired.eventType -ceq 'Stop' -and $hookDesired.activationMode -ceq 'always' -and $hookDesired.timeout -eq 30 -and $hookDesired.maxRejections -eq 2 -and $hookDesired.prompt -notmatch "`r" -and $hookDesired.prompt -match 'file path and the line numbers' -and $hookDesired.prompt -match 'hypothesis' -and $hookDesired.prompt -match 'return \{"ok": true, "reason": null\} immediately') 'The blind closing check is a Stop hook that returns ok for anything but a release closing summary, and asks for a file, lines, a mechanism or the missing evidence'
    Check ($hookDesired.name -cne (Get-SreReleaseDesired -Skin $skin -SubscriptionId $subscription).hook.name) 'It is a second hook: the Friday release''s own closing check is not replaced'

    $hookRoot = New-TempDirectory -Prefix 'blind hook backup '
    $logStart = $agent.state.log.Count
    $hookWrites = { @(Get-FakeAgentWrites -Agent $agent -Since $logStart | Where-Object { $_ -like '* /api/v2/extendedAgent/hooks/*' }) }
    $plan = Get-SreSlotPlan -Context $context -Desired @{ slots = @('friday-blind') }
    Check ($plan['friday-blind'].hook.name -ceq 'blind-closing-check' -and $plan['friday-blind'].hook.action -ceq 'create' -and @(& $hookWrites).Count -eq 0) 'The plan says the hook would be created and writes nothing'
    $preview = Invoke-SreSlotStage -Context $context -Desired @{ slots = @('friday-blind') } -BackupPath (Join-Path $hookRoot 'preview') -Preview
    Check ($preview['friday-blind'].changed -eq $false -and $preview['friday-blind'].preview -ceq 'create' -and @(& $hookWrites).Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $hookRoot 'preview.friday-blind.json'))) 'A preview writes no hook and no backup'
    $applied = Invoke-SreSlotStage -Context $context -Desired @{ slots = @('friday-blind') } -BackupPath (Join-Path $hookRoot 'first')
    $stored = $agent.state.hooks['blind-closing-check']
    Check ($applied['friday-blind'].changed -and $applied['friday-blind'].verified -and (& $hookWrites) -join ',' -ceq 'PUT /api/v2/extendedAgent/hooks/blind-closing-check' -and $stored.type -ceq 'GlobalHook' -and $stored.properties.eventType -ceq 'Stop' -and $stored.properties.enabled -eq $true -and $stored.properties.hook.type -ceq 'prompt' -and $stored.properties.hook.prompt -ceq $hookDesired.prompt -and $stored.properties.hook.maxRejections -eq 2) 'Apply writes exactly one Stop hook, and no other hook, skill, policy or instruction'
    Check ((Test-Path -LiteralPath (Join-Path $hookRoot 'first.friday-blind.json')) -and -not $agent.state.hooks.ContainsKey((Get-SreReleaseDesired -Skin $skin -SubscriptionId $subscription).hook.name) -and @(Get-FakeAgentWrites -Agent $agent -Since $logStart | Where-Object { $_ -notlike 'PUT /api/v2/extendedAgent/hooks/blind-closing-check' }).Count -eq 0) 'It backed up what it read first, and the Friday release''s own hook and the tool policy were not touched'
    $applied = Invoke-SreSlotStage -Context $context -Desired @{ slots = @('friday-blind') } -BackupPath (Join-Path $hookRoot 'second')
    Check ($applied['friday-blind'].changed -eq $false -and @(& $hookWrites).Count -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $hookRoot 'second.friday-blind.json')) -and (Get-SreSlotPlan -Context $context -Desired @{ slots = @('friday-blind') })['friday-blind'].hook.action -ceq 'none') 'A second apply changes nothing, backs up nothing and the plan says none'
    $agent.state.hooks['blind-closing-check'].properties.hook.prompt = 'edited on the agent'
    $applied = Invoke-SreSlotStage -Context $context -Desired @{ slots = @('friday-blind') } -BackupPath (Join-Path $hookRoot 'third')
    Check ($applied['friday-blind'].changed -and $agent.state.hooks['blind-closing-check'].properties.hook.prompt -ceq $hookDesired.prompt -and (Test-Path -LiteralPath (Join-Path $hookRoot 'third.friday-blind.json'))) 'A hook that drifted is put back, after a backup'
    $agent.state.hooks.Remove('blind-closing-check')
    $agent.state.ignoreWrites = $true
    Throws { Invoke-SreFridayBlindApply -Context $context -Desired @{} -BackupPath (Join-Path $hookRoot 'fifth') -ReadBackSeconds 1 } 'Read-back does not show hook:blind-closing-check.*Nothing was replayed'
    $agent.state.ignoreWrites = $false
    Throws { Invoke-SreFridayBlindApply -Context $context -Desired @{} -BackupPath (Join-Path $root 'inside-repo') } 'outside the repository'
    $null = Invoke-SreSlotStage -Context $context -Desired @{ slots = @('friday-blind') } -BackupPath (Join-Path $hookRoot 'sixth')
    Check ($agent.state.hooks.ContainsKey('blind-closing-check')) 'A hook that was never written is written on the next apply'
    $global:BlindAzCalls.Clear()
    $untouched = Join-Path (New-TempDirectory -Prefix 'blind untouched ') 'never-created'
    $readySkin = Get-DemoSkin -Path (New-BlindSkinFile @{ stateDirectory = $untouched }) -RepoRoot $root
    $rows = @(Get-SreSlotReadinessCheck -Skin $readySkin -SubscriptionId $subscription -DataContext $context)
    Check (($rows | ForEach-Object { $_.id }) -join ',' -ceq 'T12-BLIND-base,T12-BLIND-node,T12-BLIND-app-repo,T12-BLIND-state,T12-BLIND-second-alert,T12-BLIND-repo-connection,T12-BLIND-closing-check' -and @($rows | Where-Object { $_.status -ne 'pass' }).Count -eq 0) 'Every readiness row passes on a healthy depth, and each id starts T12-BLIND-'
    Check (@($global:BlindAzCalls | Where-Object { $_ -match 'patch|set|delete|put|create' }).Count -eq 0 -and -not (Test-Path -LiteralPath $untouched)) 'The readiness rows read only: no az write and no private folder created'
    Check (@($rows | Where-Object { $_.id -eq 'T12-BLIND-app-repo' })[0].observed -ceq 'set' -and -not ($rows | ConvertTo-Json -Depth 6).Contains($appRepo)) 'The clone path is not echoed'
    $global:Blind.rules.Remove($names.second)
    $agent.state.repos.Remove('ticketing-app')
    $failing = @(Get-SreSlotReadinessCheck -Skin $readySkin -SubscriptionId $subscription -DataContext $context)
    Check (@($failing | Where-Object { $_.status -eq 'fail' } | ForEach-Object { $_.id }) -join ',' -ceq 'T12-BLIND-second-alert,T12-BLIND-repo-connection') 'A missing second rule or repository connection fails its row'
    Set-FakeRepo
    Check (@(Get-SreSlotReadinessCheck -Skin $readySkin -SubscriptionId $subscription -DataContext $null | Where-Object { $_.id -eq 'T12-BLIND-repo-connection' })[0].status -ceq 'skipped') 'Without the agent the repository row is skipped'
    Check (@(Get-SreSlotReadinessCheck -Skin $readySkin -SubscriptionId $subscription -DataContext $null | Where-Object { $_.id -eq 'T12-BLIND-closing-check' })[0].status -ceq 'skipped') 'Without the agent the closing-check row is skipped'
    $savedHook = $agent.state.hooks['blind-closing-check']
    $agent.state.hooks.Remove('blind-closing-check')
    $noHook = @(Get-SreSlotReadinessCheck -Skin $readySkin -SubscriptionId $subscription -DataContext $context | Where-Object { $_.id -eq 'T12-BLIND-closing-check' })[0]
    Check ($noHook.status -ceq 'fail' -and $noHook.required -eq $false) 'A missing closing-check hook fails its row, which is not required: the run works without it'
    $agent.state.hooks['blind-closing-check'] = $savedHook

    # --- The real runner, against a copy of the repo scripts ----------------------------------------------------------------------------
    $fixture = New-TempDirectory -Prefix 'blind fixture '
    Copy-Item -LiteralPath (Join-Path $root 'scripts') -Destination (Join-Path $fixture 'scripts') -Recurse
    Copy-Item -LiteralPath (Join-Path $root 'config') -Destination (Join-Path $fixture 'config') -Recurse
    $runner = Join-Path $fixture 'scripts/Invoke-FridayBlind.ps1'
    $dataPlane = Join-Path $fixture 'scripts/lib/SreDataPlane.psm1'
    $dataSource = Get-Content -LiteralPath $dataPlane -Raw
    $dataPatched = $dataSource.Replace('$parsed = Invoke-RestMethod @request', '$parsed = & $global:BlindRest $request ([ref]$status)')
    Check ($dataPatched -cne $dataSource) 'The fixture copy of the data plane is pointed at the stand-in (the shipped file is untouched)'
    [IO.File]::WriteAllText($dataPlane, $dataPatched, [Text.UTF8Encoding]::new($false))
    $generator = Join-Path $fixture 'scripts/Send-ReleaseTraffic.ps1'
    $stubGenerator = @'
param([string]$AppUrl, [string]$LogPath, [int]$IntervalSeconds, [int]$DurationSeconds)
if (-not (Test-Path -LiteralPath $LogPath)) { 'utc,status,ms' | Set-Content -LiteralPath $LogPath -Encoding utf8 }
$marker = Join-Path (Split-Path -Parent $LogPath) 'bad.marker'
$end = [DateTimeOffset]::UtcNow.AddSeconds(90)
while ([DateTimeOffset]::UtcNow -lt $end) {
    $status = if (Test-Path -LiteralPath $marker) { 500 } else { 200 }
    ('{0:o},{1},5' -f [DateTimeOffset]::UtcNow, $status) | Add-Content -LiteralPath $LogPath -Encoding utf8
    Start-Sleep -Milliseconds 50
}
'@
    [IO.File]::WriteAllText($generator, $stubGenerator, [Text.UTF8Encoding]::new($false))
    $stateDirectory = Join-Path (New-TempDirectory -Prefix 'blind private ') 'run'
    $skinPath = New-BlindSkinFile
    $decoySkin = $skinPath
    Reset-MockState
    $global:Blind.markerDir = $stateDirectory
    New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
    $text = { param($records) (@($records | ForEach-Object { [string]$_ }) -join "`n") }
    $run = { param([hashtable]$Arguments) @(& $runner -SubscriptionId $subscription -TenantId $tenant -SkinPath $skinPath @Arguments 6>&1 3>&1) }
    $ready = { param([hashtable]$Arguments) $global:Blind.agentReady = $true; try { & $run $Arguments } finally { $global:Blind.agentReady = $false } }
    $mutations = { @($global:BlindAzCalls | Where-Object { $_ -match 'appsettings set|--method patch| delete' }).Count }
    $currentFile = Join-Path $stateDirectory 'current.json'

    Throws { & $run @{ Action = 'Status' } } 'No run is recorded'
    Throws { & $run @{ Action = 'Reveal' } } 'Add -ShowAnswer'
    Throws { & $runner -SubscriptionId $subscription -TenantId $tenant -SkinPath (New-BlindSkinFile -Depth 'rollback') -Action Status } 'does not select the blind depth'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0; Exclude = @('Bad Id') } } 'does not match'

    # Start refuses before it publishes anything.
    $global:BlindAzCalls.Clear()
    $global:Blind.serving = '1.3.0'; $global:Blind.configured = 'v1.3.0'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'not serving the last good release'
    $global:Blind.serving = '1.2.0'; $global:Blind.configured = 'v1.2.0'
    $global:Blind.rules[$names.primary].enabled = $false
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'primary alert rule on and the spare off'
    $global:Blind.rules[$names.primary].enabled = $true
    $global:Blind.rules[$names.second].enabled = $true
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'already on'
    $global:Blind.rules[$names.second].enabled = $false
    $secondRule = $global:Blind.rules[$names.second]; $global:Blind.rules.Remove($names.second)
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'not deployed.*-NoSecondRule'
    $global:Blind.rules[$names.second] = $secondRule
    Throws { & $run @{ Action = 'Start'; BaselineMinutes = 0 } } 'SRE agent is not ready'
    $global:Blind.repoMissing = $true
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'no code repository connection'
    $global:Blind.repoMissing = $false
    $global:Blind.nodeVersion = 'v18.0.0'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'needs Node\.js 22'
    $global:Blind.nodeVersion = 'v22.3.0'
    $global:Blind.origin = "https://$githubHost/someone-else/ticketing-app.git"
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'origin is not'
    $global:Blind.origin = "https://$githubHost/example-owner/ticketing-app.git"
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0; Difficulty = 'hard' } } 'has none.*Nothing was published'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0; Difficulty = 'hard'; WhatIf = $true } } 'has none.*Nothing was published'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0; Difficulty = 'extreme' } } 'does not belong to the set'
    Check ($global:Blind.publishCount -eq 0 -and (& $mutations) -eq 0 -and $global:Blind.repoWrites.Count -eq 0 -and -not (Test-Path -LiteralPath $currentFile)) 'Every refusal comes before anything is published, written or recorded'

    $previewText = & $text (& $ready @{ Action = 'Start'; BaselineMinutes = 0; WhatIf = $true })
    Check ($global:Blind.publishCount -eq 0 -and (& $mutations) -eq 0 -and -not (Test-Path -LiteralPath $currentFile) -and $previewText -notmatch 'published') 'Start -WhatIf publishes nothing, changes nothing and records nothing'

    # Start, for real.
    $global:Blind.nodeCalls.Clear(); $global:BlindAzCalls.Clear()
    $startText = & $text (& $ready @{ Action = 'Start'; BaselineMinutes = 0; PackageTimeoutMinutes = 1 })
    $started = Read-FridayBlindRun -StateDirectory $stateDirectory
    $nodeCalls = @($global:Blind.nodeCalls)
    Check (@($nodeCalls | Where-Object { $_ -like '*bank.mjs publish *' -and $_ -notlike '*--difficulty*' }).Count -eq 1) 'Without -Difficulty Start draws over every entry and passes no difficulty'
    Check ($startText -match 'published v2\.7\.0 on branch bank-run/7' -and $startText -match 'chosen entry is sealed and is not printed' -and $startText -match 'Released v2\.7\.0 at') 'Start says what it published and that the entry is sealed'
    Check ((Test-Clean $startText) -and $startText -notmatch 'audit|sample symptom' -and $startText -notmatch [regex]::Escape($commitment)) 'Start output carries no entry id, title or symptom, and not even the commitment'
    Check (@($nodeCalls | Where-Object { $_ -like '*bank.mjs publish *' }).Count -eq 1 -and @($nodeCalls | Where-Object { $_ -match 'reveal|\blist\b|verify|\bbuild\b' }).Count -eq 0) 'Start publishes once and never reveals, lists, verifies or builds'
    Check ($started.state -ceq 'running' -and $started.bankRun -eq 7 -and $started.commitment -ceq $commitment -and $started.tag -ceq 'v2.7.0' -and $started.events.ContainsKey('releaseApplied') -and $started.events.ContainsKey('badServing') -and $started.secondRule -eq $true -and $started.repoBefore.branch -ceq 'main') 'The run record holds the run number, the commitment and the milestones, and where the repository was'
    Check (-not (Test-Path -LiteralPath (Join-Path $fixture '.local')) -and (Test-Path -LiteralPath $started.trafficLog) -and -not (Get-Content -LiteralPath $currentFile -Raw).Contains($entry.id)) 'The record and the traffic log are in the private folder, not the repository, and name no entry'
    $releases = @($global:BlindAzCalls | Where-Object { $_ -like 'webapp config appsettings set*' })
    Check ($releases.Count -eq 1 -and $releases[0] -like "*--settings WEBSITE_RUN_FROM_PACKAGE=https://$githubHost/example-owner/ticketing-app/releases/download/v2.7.0/ticketing-app-v2.7.0.zip -o none*") 'The web app is pointed at the bank build with the safe pattern: one setting, no output of the others'
    Check ($global:Blind.repoWrites.Count -eq 1 -and $global:Blind.repoWrites[0].properties.branch -ceq 'bank-run/7' -and (Test-Clean ($global:Blind.repoWrites[0] | ConvertTo-Json -Depth 5))) 'The agent''s repository is pointed at the run''s branch before the release'
    $order = @($global:BlindAzCalls | Where-Object { $_ -match 'appsettings set|--method patch' })
    Check ($global:Blind.rules[$names.second].enabled -and $order[0] -like '*scheduledQueryRules/*-c*' -and $order[-1] -like 'webapp config appsettings set*') 'The second rule is on before the release, which is the last write'
    Check (-not $global:Blind.rules[$names.spare].enabled) 'Without -Decoy the spare rule stays off'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'blind run is recorded'

    # Status shows nothing about the bug, even when the log holds failures and a card carries the agent's diagnosis.
    $sinceUtc = [DateTimeOffset]::Parse($started.events.releaseApplied)
    $alertTime = $sinceUtc.AddMinutes(2).ToString('o')
    $global:Blind.alerts = @(@{ properties = @{ essentials = @{ alertRule = "/x/$($names.second)"; startDateTime = $alertTime; monitorCondition = 'Fired'; alertState = 'New' } } })
    $global:Blind.threads = @(@{ id = 't1'; title = "$($release.alertTitle) fired"; createdTimestamp = $sinceUtc.AddMinutes(3).ToString('o') })
    $global:Blind.messages['t1'] = @(
        @{ author = @{ role = 'SREAgent' }; timeStamp = $sinceUtc.AddMinutes(4).ToString('o'); text = "I think it is $($entry.title)." },
        @{ azCliExecution = @{ id = 'card-1'; status = 'Pending'; description = "Roll back: $($entry.symptom)"; createdTimestamp = $sinceUtc.AddMinutes(5).ToString('o'); originalFunctionCall = @{ name = 'RunAzCliWriteCommands'; command = "az webapp config appsettings set --resource-group rg-arc-demo-ticketing --name app --settings WEBSITE_RUN_FROM_PACKAGE=$goodUrl" } } })
    $global:Blind.nodeCalls.Clear()
    $statusText = & $text (& $ready @{ Action = 'Status' })
    $logText = Get-Content -LiteralPath $started.trafficLog -Raw
    Check ($logText -match ',500,') 'The stub traffic log does hold failures, so the next checks are not vacuous'
    Check ((Test-Clean $statusText) -and $statusText -notmatch ',500|\b500\b|not 200|failed|failure' -and $statusText -notmatch [regex]::Escape($names.second) -and $statusText -notmatch [regex]::Escape($commitment)) 'Status shows no failure counts, no alert name, no card text and no entry'
    Check ($statusText -match 'alert fired' -and $statusText -match 'investigation thread created' -and $statusText -match 'Approve card pending\s+\d\d:\d\d:\d\dZ' -and $statusText -match 'card \[Pending\] azure-write: its command sets WEBSITE_RUN_FROM_PACKAGE to v1\.2\.0 and changes nothing else' -and $statusText -match 'An Approve card is waiting|investigation threads: 1') 'Status shows the milestones and the verdict on the card''s command'
    Check ($global:Blind.nodeCalls.Count -eq 0) 'Status never calls the bank tooling'
    $waitText = & $text (& $ready @{ Action = 'Status'; Wait = $true; TimeoutMinutes = 1 })
    Check ($waitText -match 'This script never approves') 'Status -Wait stops at the Approve card and never approves'

    # Reveal.
    $global:Blind.messages['t1'] += @(@{ author = @{ role = 'SREAgent' }; timeStamp = $sinceUtc.AddMinutes(8).ToString('o'); text = 'Cause: reservations.js:15 reads hold.pricing.tier.' })
    $revealText = & $text (& $ready @{ Action = 'Reveal'; ShowAnswer = $true })
    Check ($revealText -match 'sample-entry-id, Sample entry title' -and $revealText -match 'matches the one recorded when the run started' -and $revealText -match 'Names the file reservations\.js: yes\. Names line 15: yes' -and $global:Blind.nodeCalls[-1] -like '*bank.mjs reveal --json --run 7*') 'Reveal prints the answer, checks the draw against the recorded commitment and compares the agent''s conclusion'
    Check ($revealText -match 'Rubric, a heuristic: names the file yes; names the line or a range around it yes; names the mechanism no' -and $revealText -match 'Score 2 of 4' -and $revealText -match 'Rubric, best thread: 2 of 4' -and $revealText -match 'Approve card: 1 of 1 Azure card\(s\) recorded for the run set WEBSITE_RUN_FROM_PACKAGE to v1\.2\.0' -and $revealText -match 'heuristic') 'Reveal prints the rubric next to the answer, says it is a heuristic, and says whether the run''s card was the expected redeploy'
    $global:Blind.messages['t1'] = @()
    Check ((& $text (& $ready @{ Action = 'Reveal'; ShowAnswer = $true })) -match 'has not posted a conclusion') 'Reveal says when the agent has posted no conclusion'

    # Reset.
    $global:Blind.agentReady = $false
    $resetText = & $text (& $run @{ Action = 'Reset'; WhatIf = $true })
    Check ($global:Blind.configured -ceq 'v2.7.0' -and (Test-Path -LiteralPath $currentFile) -and $resetText -match 'bank branch, tag and release stay in the app repository') 'Reset -WhatIf changes nothing and keeps the record'
    $generatorPid = [int]$started.trafficPid
    $resetText = & $text (& $ready @{ Action = 'Reset'; DeleteThreads = $true })
    $stopped = $false
    for ($wait = 0; $wait -lt 25 -and -not $stopped; $wait++) { $stopped = -not (Get-Process -Id $generatorPid -ErrorAction SilentlyContinue); if (-not $stopped) { Start-Sleep -Milliseconds 200 } }
    Check ($stopped -and $global:Blind.configured -ceq 'v1.2.0' -and $resetText -match 'Reset complete') 'Reset stops the generator and puts the last good release back'
    Check ($global:Blind.repo.branch -ceq 'main' -and $global:Blind.repoWrites[-1].properties.branch -ceq 'main') 'Reset points the agent''s repository back at main'
    Check (-not $global:Blind.rules[$names.second].enabled -and $global:Blind.rules[$names.primary].enabled -and -not $global:Blind.rules[$names.spare].enabled) 'Reset leaves the primary rule on and the others off'
    Check ($global:Blind.deleted -contains 't1' -and -not (Test-Path -LiteralPath $currentFile) -and @(Get-ChildItem -LiteralPath (Join-Path $stateDirectory 'archive') -Filter '*.json').Count -eq 1) 'Reset deletes the run''s threads and clears the record, keeping an archived copy'
    $archived = (Get-ChildItem -LiteralPath (Join-Path $stateDirectory 'archive') -Filter '*.json')[0]
    Check (-not (Get-Content -LiteralPath $archived.FullName -Raw).Contains($entry.id)) 'The archived record names no entry'
    $late = & $text (& $ready @{ Action = 'Reveal'; ShowAnswer = $true; BankRun = 7 })
    Check ($late -match 'matches the one recorded when the run started') 'A reveal after Reset still finds the archived commitment'

    # A decoy run, then Reset restores the spare rule.
    Reset-MockState
    $global:Blind.markerDir = $stateDirectory
    $global:BlindAzCalls.Clear()
    [IO.File]::WriteAllText($bankScript, "// mocked: node is mocked in this test`nconst difficulty = args.difficulty;")
    $global:Blind.nodeCalls.Clear()
    $difficultyPreview = & $text (& $ready @{ Action = 'Start'; BaselineMinutes = 0; Difficulty = 'hard'; WhatIf = $true })
    Check ($difficultyPreview -notmatch 'published' -and $global:Blind.publishCount -eq 0 -and @($global:Blind.nodeCalls | Where-Object { $_ -like '*publish*' }).Count -eq 0 -and (& $mutations) -eq 0) 'Start -WhatIf -Difficulty on a tooling that supports it publishes nothing and changes nothing'
    $decoyText = & $text (& $ready @{ Action = 'Start'; BaselineMinutes = 0; Decoy = $true; Difficulty = 'hard' })
    Check (@($global:Blind.nodeCalls | Where-Object { $_ -like '*bank.mjs publish --json --state-dir *bank --difficulty hard' }).Count -eq 1 -and $decoyText -notmatch 'hard') 'Start -Difficulty passes it to the bank''s publish and does not print it back'
    $decoyRun = Read-FridayBlindRun -StateDirectory $stateDirectory
    Check ($decoyText -match 'decoy alert is on' -and $global:Blind.rules[$names.spare].enabled -and $global:Blind.rules[$names.spare].criteria.allOf[0].query -like '*ReleaseStarted*' -and $decoyRun.decoy.originalDescription -ceq "Original description of $($names.spare)." -and (Test-Clean $decoyText)) 'Start -Decoy turns the spare rule into a second, unrelated alert before the release'
    $null = & $text (& $ready @{ Action = 'Reset' })
    Check ($global:Blind.configured -ceq 'v1.2.0' -and -not $global:Blind.rules[$names.spare].enabled -and (ConvertTo-FridayBlindQuery $global:Blind.rules[$names.spare].criteria.allOf[0].query) -ceq (ConvertTo-FridayBlindQuery $failureQuery) -and $global:Blind.rules[$names.spare].description -ceq "Original description of $($names.spare).") 'Reset puts the spare rule back to its own query, state and description'

    # A baseline that sees an alert aborts before the release.
    Reset-MockState
    $global:Blind.markerDir = $stateDirectory
    $global:Blind.alerts = @(@{ properties = @{ essentials = @{ alertRule = "/x/$($names.second)"; startDateTime = [DateTimeOffset]::UtcNow.AddMinutes(5).ToString('o'); monitorCondition = 'Fired'; alertState = 'New' } } })
    $global:BlindAzCalls.Clear()
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'an alert fired on the last good release.*aborted'
    $aborted = Read-FridayBlindRun -StateDirectory $stateDirectory
    Check ($aborted.state -ceq 'aborted' -and -not $global:Blind.rules[$names.second].enabled -and @($global:BlindAzCalls | Where-Object { $_ -like 'webapp config appsettings set*' }).Count -eq 0 -and $global:Blind.configured -ceq 'v1.2.0') 'A baseline alert releases nothing, stops the traffic, turns the second rule off and marks the run aborted'
    Throws { & $ready @{ Action = 'Start'; BaselineMinutes = 0 } } 'blind run is recorded'
    $global:Blind.alerts = @()
    $null = & $text (& $ready @{ Action = 'Reset' })
    Check (-not (Test-Path -LiteralPath $currentFile) -and $global:Blind.repo.branch -ceq 'main') 'Reset clears an aborted run and puts the repository back'

    # A half-written record is moved aside by Reset.
    [IO.File]::WriteAllText($currentFile, '{"runId": "half-written", "events": {')
    Throws { & $run @{ Action = 'Status' } } 'cannot be read'
    $unreadable = & $text (& $ready @{ Action = 'Reset' })
    Check ($unreadable -match 'could not be read' -and $unreadable -match 'Reset complete' -and -not (Test-Path -LiteralPath $currentFile) -and @(Get-ChildItem -LiteralPath $stateDirectory -Filter 'unreadable-*.json').Count -eq 1) 'Reset moves a record it cannot read aside and carries on'

    # --- What this depth ships names no entry ---------------------------------------------------------------------------------------------
    $bankIds = @('audit-sample', 'quote-cache-key', 'retry-double-hold', 'fee-rounding')
    $shipped = @('docs/friday-blind.md', 'config/runsheet/friday-blind.md', 'config/acts/friday-blind/instructions.txt', 'config/acts/friday-blind/README.md', 'config/acts/friday-blind/hooks/blind-closing-check.md', 'infra/ticketing/modules/friday-blind.bicep',
        'scripts/Invoke-FridayBlind.ps1', 'scripts/lib/SreFridayBlind.psm1', 'scripts/lib/SreFridayBlindRun.psm1')
    foreach ($file in $shipped) {
        $content = (Get-Content -LiteralPath (Join-Path $root $file) -Raw) -replace "`r`n", "`n"
        Check (-not ($bankIds | Where-Object { $content -match [regex]::Escape($_) })) "$file names no bank entry"
        Check (-not $content.Contains([string][char]0x2014)) "$file has no em dash"
    }
    Check ((Get-ChildItem -LiteralPath (Join-Path $root 'config/acts/friday-blind') -Recurse -File | ForEach-Object { $_.Name } | Sort-Object) -join ',' -ceq ((@('instructions.txt', 'README.md', 'blind-closing-check.md') | Sort-Object) -join ',')) 'The depth ships instructions and one hook file, and no tool-policy, skill, agent or task file'
    $schema = Get-Content -LiteralPath (Join-Path $root 'config/demo-skin.schema.json') -Raw | ConvertFrom-Json -AsHashtable -Depth 50
    Check ($schema.properties.fridayBlind.additionalProperties -eq $false -and @($schema.properties.fridayBlind.properties.Keys).Count -eq 6) 'The skin section is closed to other properties'
    $existing = (Get-Content -LiteralPath (Join-Path $root 'config/scenarios/src/friday-release.json') -Raw | ConvertFrom-Json).depths | Where-Object id -EQ 'blind'
    Check ($existing.state -ceq 'existing' -and $existing.tested) 'The catalog says existing and says what was tested'
    Write-Host "$count Friday blind depth assertions passed. Azure, git, node, npm, web and data-plane calls were mocked; no traffic was sent and nothing was published."
} finally {
    if ($fixture) {
        # A stub generator that outlived a failed test: found by the unique fixture path in its command line.
        foreach ($process in @(Get-Process -Name pwsh, powershell -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID })) {
            $commandLine = try { if ($IsWindows) { (Get-CimInstance Win32_Process -Filter "ProcessId = $($process.Id)" -ErrorAction Stop).CommandLine } else { (Get-Content -LiteralPath "/proc/$($process.Id)/cmdline" -Raw -ErrorAction Stop) -replace "`0", ' ' } } catch { '' }
            if ($commandLine -and $commandLine.Contains($fixture)) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
        }
    }
    foreach ($name in $saved.Keys) {
        if ($saved[$name]) { Set-Item -Path "Function:\global:$name" -Value $saved[$name] } else { Remove-Item -Path "Function:\$name" -ErrorAction SilentlyContinue }
    }
    foreach ($path in $temps) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }
    if ($agent) { Stop-FakeAgent -Agent $agent }
    Remove-Variable -Name Blind, BlindAzCalls, BlindWeb, BuildJson, EntryJson, BlindRest, BlindCommit -Scope Global -ErrorAction SilentlyContinue
}
