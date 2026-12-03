#Requires -Version 7.4
# Offline checks for the scenario catalog reader (scripts/lib/SreScenarios.psm1), the selector (scripts/Select-SreScenarios.ps1) and what the
# catalog drives: switch lists, dependency rules, defaults, docs pages, runsheet fragments and diagrams. No Azure, no network.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Scenario assertion failed: $Message" }
    $script:count++
}
function Reject([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch {
        Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"
        return
    }
    throw "Scenario assertion failed: $Message (nothing was thrown)"
}
Import-Module (Join-Path $root 'scripts\lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreActs.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreRelease.psm1') -Force
$catalog = Get-SreScenarioCatalog
$select = Join-Path $root 'scripts\Select-SreScenarios.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) ('sre-scenarios-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
function Get-Path($Object, [string]$Path) {
    foreach ($part in $Path -split '\.') {
        if ($Object -is [Collections.IDictionary] -and $Object.Contains($part)) { $Object = $Object[$part] } else { return $null }
    }
    return $Object
}
function Copy-Catalog { ConvertTo-DemoHashtable -InputObject ((Get-Content -LiteralPath (Get-SreScenarioCatalogPath) -Raw) | ConvertFrom-Json -Depth 100) }
function Get-Scenario([object]$Cat, [string]$Id) { @($Cat.scenarios | Where-Object { $_.id -eq $Id })[0] }
try {
    # ---- the reader and its checks ----
    Check (@(Test-SreScenarioCatalog -Catalog $catalog -RepoRoot $root).Count -eq 0) 'The shipped catalog passes every structural check'
    Check ($catalog.scenarios.Count -eq 9) 'All nine scenarios are in the catalog'
    Check ((@(Get-SreScenarioDefaultSwitch) -join ',') -ceq 'T09,T11') 'The default is T09 and T11, as a skin with no scenarios always built'
    $byId = @{}; foreach ($s in $catalog.scenarios) { $byId[$s.id] = $s }
    $expectedSwitches = @{ 'friday-release' = 'T12'; 'cross-layer' = 'T13'; 'front-door' = 'FRONTDOOR'; 'red-team' = 'REDTEAM'; 'server-room' = 'T11,ARC'; 'ask-anything' = 'ASK'; 'it-remembers' = 'MEMORY'; 'nothing-broken' = 'PROACTIVE'; 'base-investigations' = 'T09,SQL' }
    foreach ($id in $expectedSwitches.Keys) { Check (($byId[$id].switches -join ',') -ceq $expectedSwitches[$id]) "Switches for $id" }
    Check ((Get-SreScenarioForSwitch -Switch 'SQL').id -ceq 'base-investigations' -and (Get-SreScenarioForSwitch -Switch 'ARC').id -ceq 'server-room' -and $null -eq (Get-SreScenarioForSwitch -Switch 'T10')) 'A switch maps to its scenario, and the legacy T10 belongs to none'

    $broken = @(
        @{ Name = 'a missing required field'; Mutate = { param($c) $c.scenarios[0].Remove('pitch') }; Pattern = 'missing pitch' },
        @{ Name = 'a switch used twice'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').switches = @('T12') }; Pattern = 'switch T12 appears in more than one scenario' },
        @{ Name = 'a duplicate scenario id'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').id = 'friday-release' }; Pattern = 'duplicate scenario ids' },
        @{ Name = 'an unknown requires id'; Mutate = { param($c) (Get-Scenario $c 'nothing-broken').needs.requires = @('no-such-scenario') }; Pattern = 'needs.requires references unknown scenario no-such-scenario' },
        @{ Name = 'an unknown worksBestWith id'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').needs.worksBestWith = @('nope') }; Pattern = 'needs.worksBestWith references unknown scenario nope' },
        @{ Name = 'a scenario that requires itself'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').needs.requires = @('ask-anything') }; Pattern = 'references itself' },
        @{ Name = 'a step in an unknown lane'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').steps[0].lane = 'backstage' }; Pattern = 'unknown lane backstage' },
        @{ Name = 'a bad state'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').status.state = 'proven' }; Pattern = 'status.state must be one of existing, to-build' },
        @{ Name = 'run history in the status text'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').status.summary = 'Ran live twice on 11 November.' }; Pattern = 'status.summary carries run history' },
        @{ Name = 'a last-run date'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').status.lastRunLive = '11/11/2026' }; Pattern = 'status.lastRunLive is run history' },
        @{ Name = 'a default switch with no traits'; Mutate = { param($c) $c.defaultSwitches = @('T09', 'NOPE') }; Pattern = 'defaultSwitches names NOPE' },
        @{ Name = 'a trait that needs an unknown switch'; Mutate = { param($c) $c.switchTraits.ARC.needs[0].switch = 'NOPE' }; Pattern = 'needs unknown switch NOPE' },
        @{ Name = 'a runsheet fragment that does not exist'; Mutate = { param($c) (Get-Scenario $c 'ask-anything').runsheet.parts[0].file = 'missing-fragment.md' }; Pattern = 'config/runsheet/missing-fragment.md is missing' },
        @{ Name = 'a runsheet fragment claimed twice'; Mutate = { param($c) (Get-Scenario $c 'it-remembers').runsheet.parts[0].file = 'ask-anything.md' }; Pattern = 'claimed twice' }
    )
    foreach ($case in $broken) {
        $copy = Copy-Catalog
        & $case.Mutate $copy
        $errors = @(Test-SreScenarioCatalog -Catalog $copy -RepoRoot $root)
        Check (@($errors | Where-Object { $_ -match $case.Pattern }).Count -ge 1) "The catalog check reports $($case.Name): $($errors -join ' | ')"
    }
    $tmpCatalog = Join-Path $work 'catalog.json'
    Copy-Item -LiteralPath (Get-SreScenarioCatalogPath) -Destination $tmpCatalog
    $first = Get-SreScenarioCatalog -Path $tmpCatalog
    (Get-Content -LiteralPath $tmpCatalog -Raw).Replace('"asOf": "2/12/2026"', '"asOf": "3/12/2026"') | Set-Content -LiteralPath $tmpCatalog -NoNewline
    (Get-Item -LiteralPath $tmpCatalog).LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(1)
    Check ((Get-SreScenarioCatalog -Path $tmpCatalog).asOf -ceq '3/12/2026' -and $first.asOf -ceq '2/12/2026') 'The catalog cache reloads when the file changes'

    # ---- the catalog and the skin schema say the same thing ----
    $schema = Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.schema.json') -Raw | ConvertFrom-Json -AsHashtable -Depth 50
    $schemaEnum = @($schema.properties.sre.properties.requiredScenarios.items.enum)
    $traitKeys = @($catalog.switchTraits.Keys)
    Check ((@($schemaEnum | Sort-Object) -join ',') -ceq (@($traitKeys | Sort-Object) -join ',')) "The skin schema accepts exactly the catalog's switches ($($schemaEnum -join ', '))"
    foreach ($rule in $schema.allOf) {
        $when = Get-Path $rule 'if.properties.sre.properties.requiredScenarios.contains.const'
        $needs = Get-Path $rule 'then.properties.sre.properties.requiredScenarios.contains.const'
        if ($when -and $needs) {
            Check (@($catalog.switchTraits[$when].needs | Where-Object { $_.switch -ceq $needs }).Count -eq 1) "The schema rule '$when needs $needs' is declared in the catalog"
        }
    }
    foreach ($switch in $traitKeys) {
        foreach ($need in @(@($catalog.switchTraits[$switch]['needs']) | Where-Object { $_ })) {
            $rule = @($schema.allOf | Where-Object { (Get-Path $_ 'if.properties.sre.properties.requiredScenarios.contains.const') -ceq $switch -and
                    ((Get-Path $_ 'then.properties.sre.properties.requiredScenarios.contains.const') -ceq $need.switch) })
            Check ($rule.Count -eq 1) "The catalog's '$switch needs $($need.switch)' is enforced by the skin schema"
        }
    }

    # ---- skins behave as before: the lists the scripts used to hard-code ----
    Check ((@(Get-SreSwitchList -Kind module) -join ',') -ceq 'ASK,MEMORY,PROACTIVE,ARC') 'The act modules are ASK, MEMORY, PROACTIVE and ARC, in that order'
    Check ((@(Get-SreSwitchList -Trait baseHandler) -join ',') -ceq 'T09,T10,T11,SQL') 'The base handler covers T09, T10, T11 and SQL'
    Check ((@(Get-SreSwitchList -Trait responsePlan) -join ',') -ceq 'T09,T11,SQL') 'Response plans belong to T09, T11 and SQL'
    Check ((@(Get-SreSwitchList -Trait arcMachine) -join ',') -ceq 'T10,T11') 'The Arc machine is read for T10 and T11'
    $skinFiles = @('config\demo-skin.json', 'config\dummy-customer.demo-skin.json')
    foreach ($file in $skinFiles) {
        $skin = Get-DemoSkin -Path (Join-Path $root $file)
        $legacy = @(Get-DemoSkinValue -Skin $skin -Path 'sre.requiredScenarios' -Default @('T09', 'T11'))
        Check ((@(Get-SreSkinSwitchList -Skin $skin) -join ',') -ceq ($legacy -join ',')) "$file keeps the switches it always had"
        Check ((@(Get-SreActsModules -Skin $skin) -join ',') -ceq (@($legacy | Where-Object { $_ -in @('ASK', 'MEMORY', 'PROACTIVE', 'ARC') }) -join ',')) "$file keeps the same act modules"
        Check ((Test-SreReleaseScenario -Skin $skin) -eq ('T12' -in $legacy)) "$file keeps the same T12 answer"
    }
    Check ((@(Get-SreSkinSwitchList -Skin @{ sre = @{} }) -join ',') -ceq 'T09,T11') 'A skin that names no scenarios builds T09 and T11'
    Check ((@(Get-SreActsModules -Skin @{ sre = @{ requiredScenarios = @('T12', 'ARC', 'ASK') } }) -join ',') -ceq 'ARC,ASK') 'Act modules keep the order the skin lists them in'
    $messages = @(Get-SreSwitchRequirementError -Switches @('PROACTIVE', 'ARC') | ForEach-Object { $_.Message })
    Check ($messages[0] -ceq 'PROACTIVE scans the ticketing workload, so the skin must also require T12 (docs/proactive-checks.md).') 'The PROACTIVE dependency message is unchanged'
    Check ($messages[1] -ceq 'ARC repairs the LOB app on the Arc server, so the skin must also require T11 (docs/arc-server-room.md).') 'The ARC dependency message is unchanged'
    Check (@(Get-SreSwitchRequirementError -Switches @('PROACTIVE', 'T12', 'ARC', 'T11')).Count -eq 0) 'No message when the required switches are on'
    $actsSkin = @{ azure = @{ namePrefix = 'x' }; customer = @{ name = 'x' }; sre = @{ requiredScenarios = @('ARC'); accessLevel = 'High' } }
    Reject { Get-SreActsDesired -Skin $actsSkin -SubscriptionId '00000000-0000-0000-0000-000000000001' } 'ARC repairs the LOB app on the Arc server, so the skin must also require T11 \(docs/arc-server-room\.md\)' 'The acts module still refuses ARC without T11 with the same words'
    $actsSkin.sre.requiredScenarios = @('PROACTIVE')
    Reject { Get-SreActsDesired -Skin $actsSkin -SubscriptionId '00000000-0000-0000-0000-000000000001' } 'PROACTIVE scans the ticketing workload, so the skin must also require T12 \(docs/proactive-checks\.md\)' 'The acts module still refuses PROACTIVE without T12 with the same words'

    # No script keeps its own copy of the switch lists.
    $sources = Get-ChildItem -LiteralPath (Join-Path $root 'scripts') -Recurse -Include *.ps1, *.psm1
    foreach ($source in $sources) {
        $text = Get-Content -LiteralPath $source.FullName -Raw
        Check ($text -notmatch "@\('T09',\s*'T11'\)") "$($source.Name) has no hard-coded default switch list"
        Check ($text -notmatch "'ASK',\s*'MEMORY'") "$($source.Name) has no hard-coded act module list"
        Check ($text -notmatch "'T09',\s*'T10',\s*'T11'") "$($source.Name) has no hard-coded base handler list"
    }

    # ---- resolving a selection ----
    $nothing = Resolve-SreScenarioSelection -Ids @('nothing-broken')
    Check ((@($nothing.Scenarios.Id) -join ',') -ceq 'friday-release,nothing-broken' -and (@($nothing.Switches) -join ',') -ceq 'T12,PROACTIVE' -and $nothing.Errors.Count -eq 0) 'nothing-broken pulls in the Friday release it requires'
    Check (($nothing.Scenarios | Where-Object Id -eq 'friday-release').Reason -ceq 'needed by nothing-broken') 'The reason a scenario was added is reported'
    $both = Resolve-SreScenarioSelection -Ids @('base-investigations', 'server-room', 'ask-anything')
    Check ((@($both.Switches) -join ',') -ceq 'T11,ARC,ASK,T09,SQL' -and $both.Errors.Count -eq 0) 'Switches come back in catalog order with every switch of each scenario'
    Check ((@((Resolve-SreScenarioSelection -Ids @('ask-anything', 'ask-anything')).Scenarios).Count) -eq 1) 'Naming a scenario twice selects it once'
    Check ((Resolve-SreScenarioSelection -Ids @('nope')).Errors[0] -match "Unknown scenario 'nope'\. Known scenarios: friday-release") 'An unknown id lists the known ones'
    $front = Resolve-SreScenarioSelection -Ids @('front-door')
    Check ($front.Errors.Count -ge 1 -and ($front.Errors -join ' ') -match 'front-door cannot be built: it is marked to build, so it is not built yet' -and ($front.Scenarios.Id -contains 'friday-release')) 'A not-built scenario is refused with the reason'
    $red = Resolve-SreScenarioSelection -Ids @('red-team')
    Check (($red.Errors -join ' ') -match 'red-team cannot be built: it is marked to build, so it is not built yet') 'Red-team is refused for the same reason as every other scenario that is still to build'
    Check (@('friday-release', 'server-room', 'ask-anything', 'it-remembers', 'nothing-broken', 'base-investigations' | Where-Object { $byId[$_].status.state -ne 'existing' }).Count -eq 0 -and @('red-team', 'cross-layer', 'front-door' | Where-Object { $byId[$_].status.state -ne 'to-build' }).Count -eq 0) 'Six scenarios exist and three are to build'
    Check (@($byId['friday-release'].depths | Where-Object state -eq 'to-build' | ForEach-Object { $_.id }) -join ',' -ceq 'blind,prove') 'The Friday release depths blind and prove are to build'
    $allowed = Resolve-SreScenarioSelection -Ids @('front-door', 'ask-anything') -AllowUnbuilt
    Check ($allowed.Errors.Count -eq 0 -and (@($allowed.BuildableSwitches) -join ',') -ceq 'T12,ASK' -and $allowed.Switches -contains 'FRONTDOOR' -and $allowed.Unbuilt.Count -eq 1) 'AllowUnbuilt plans with a not-built scenario but never lists its switch as buildable'
    $conflictCatalog = Copy-Catalog
    (Get-Scenario $conflictCatalog 'ask-anything').needs.conflicts = @('it-remembers')
    Check ((@((Resolve-SreScenarioSelection -Ids @('ask-anything', 'it-remembers') -Catalog $conflictCatalog).Errors) -join ' ') -match 'ask-anything conflicts with it-remembers') 'Conflicting scenarios are reported'
    Check ((((@(Get-SreArcDependentScenario -Switches @('T09', 'T11', 'T12')).id) | Sort-Object) -join ',') -ceq 'base-investigations,friday-release,server-room') 'Scenarios that need the Arc estate are found from the switches'
    Check (@(Get-SreArcDependentScenario -Switches @()).Count -eq 0) 'No switches, no Arc dependency'

    # ---- signals ----
    $ranking = @(Get-SreScenarioRanking -Tokens @('infra', 'servers-arc'))
    Check ($ranking[0].Id -ceq 'server-room' -and $ranking.Count -eq 9) 'Infrastructure with Arc servers puts the server room first'
    $none = @(Get-SreScenarioRanking -Tokens @())
    Check ((@($none | Select-Object -First 3 | ForEach-Object { $_.Id }) -join ',') -ceq 'friday-release,server-room,ask-anything' -and ($none | Where-Object { $_.State -eq 'to-build' } | ForEach-Object { $_.Total } | Sort-Object -Unique) -contains -1) 'With no answers only readiness scores, ties keep catalog order and unbuilt scenarios lose a point'
    Check ((@(Get-SreScenarioRanking -Tokens @('no-preview', 'github-no')) | Where-Object Id -eq 'front-door').Total -le -4) 'No preview and no GitHub both count against the front door'
    Reject { Get-SreScenarioRanking -Tokens @('made-up-signal') } "Unknown signal 'made-up-signal'" 'An unknown signal is rejected with the valid choices'
    Check (((@(Get-SreScenarioRanking -Tokens @('time:5') | Where-Object Id -eq 'friday-release')).Parts.Text -join ' ') -match 'longer than the slot') 'A 5 minute slot rules out the 6 minute short form of the Friday release'

    # ---- the selector script ----
    $list = @(& $select -List)
    $blocks = @(for ($i = 0; $i + 7 -lt $list.Count; $i += 8) { , @($list[$i..($i + 6)]) })
    Check ($blocks.Count -eq 9 -and $list.Count -eq 72) '-List prints a short block of seven lines and a blank line for each of the nine scenarios'
    Check ($blocks[0][0] -ceq 'The Friday release (friday-release)' -and $blocks[0][1] -match '^  A release that looks routine' -and $blocks[0][2] -ceq '  State: Existing' -and $blocks[0][3] -match '^  Needs: the Arc estate, a GitHub account' -and
        $blocks[0][4] -match '^  Build: ' -and $blocks[0][5] -match '^  Run: ' -and $blocks[0][6] -match '^  Approve clicks: 1') '-List shows name, id, pitch, state, needs, build and run time and clicks'
    Check (@($list | Where-Object { $_.Length -gt 330 }).Count -eq 0) '-List has no very long lines'
    Check ((@(& $select) | Measure-Object).Count -eq 72) 'No parameters lists too'
    $listText = $list -join "`n"
    Check ($listText -match 'The front door \(front-door\)\s+\S[^\n]*\n  State: To build, preview feature' -and $listText -match 'Data and containers \(base-investigations\)[\s\S]*?Run: Container App: [^\n]*SQL: ') '-List says which scenarios are to build and use a preview feature, and the base investigations run time names both the Container App and SQL'
    $described = (& $select -Describe server-room) -join "`n"
    foreach ($needle in 'Questions to ask the customer:', 'Do you run servers on-premises', 'Good when:', 'Poor when:', 'Cost: No extra resource', 'Lead time: Arc estate awake for at least 40 minutes', 'You can claim:', 'You must not claim:', 'Page: docs/arc-server-room.md', 'Diagram: docs/scenarios/out/server-room.html') {
        Check ($described.Contains($needle)) "-Describe shows: $needle"
    }
    Check (((& $select -Describe red-team) -join "`n") -match 'Page: not written yet' -and ((& $select -Describe red-team) -join "`n") -match 'not built as a switch yet') '-Describe says a page is not written and a switch is missing'
    Reject { & $select -Describe nope } "Unknown scenario 'nope'" '-Describe rejects an unknown id'
    $signalsOut = (& $select -Signals ops, infra, servers-arc) -join "`n"
    Check ($signalsOut -match '1\. server-room \| The server room \(Arc\) \| score \d+' -and $signalsOut -match '\+\d+: Matches "Infrastructure and hybrid" through its signals') '-Signals ranks and shows how each score was made'
    Check (((& $select -Signals 'ops,infra') -join "`n") -match '^Ranked for: ops, infra') '-Signals accepts a comma-separated list'

    $skinPath = Join-Path $work 'sre-skin.json'
    $original = Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.json') -Raw
    Set-Content -LiteralPath $skinPath -Value $original -NoNewline
    $preview = (& $select -Select ask-anything, it-remembers -SkinPath $skinPath -WhatIf 6>&1 4>&1) -join "`n"
    Check ((Get-Content -LiteralPath $skinPath -Raw) -ceq $original -and $preview -match 'Preview only') '-Select with -WhatIf changes nothing'
    $written = (& $select -Select ask-anything, it-remembers -SkinPath $skinPath) -join "`n"
    $newText = Get-Content -LiteralPath $skinPath -Raw
    Check ($newText -match '"requiredScenarios": \["ASK", "MEMORY"\]' -and $newText.Replace('["ASK", "MEMORY"]', '["T09", "T11"]') -ceq $original) '-Select changes only the requiredScenarios line of the skin'
    foreach ($needle in 'sre.requiredScenarios: ASK, MEMORY', 'What will be built', 'Lead times', 'Azure Agent Units', 'Approve clicks', 'Still to build', 'Preview features', 'Wrote ') {
        Check ($written.Contains($needle)) "-Select prints: $needle"
    }
    Check (((Get-SreSkinSwitchList -Skin (Get-DemoSkin -Path $skinPath)) -join ',') -ceq 'ASK,MEMORY') 'The written skin loads and names only what was chosen'
    $dependent = (& $select -Select nothing-broken -SkinPath $skinPath) -join "`n"
    Check ($dependent -match 'needed by nothing-broken' -and (Get-Content -LiteralPath $skinPath -Raw) -match '"requiredScenarios": \["T12", "PROACTIVE"\]' -and $dependent -match 'Required properties \["release"\]') '-Select adds what a scenario requires and says which skin section is still missing'
    $before = Get-Content -LiteralPath $skinPath -Raw
    Reject { & $select -Select front-door -SkinPath $skinPath } 'front-door cannot be built: it is marked to build, so it is not built yet' '-Select refuses a not-built scenario'
    Reject { & $select -Select red-team -SkinPath $skinPath } 'red-team cannot be built: it is marked to build' '-Select refuses red-team like any other scenario that is still to build'
    $planned = (& $select -Select front-door, ask-anything -SkinPath $skinPath -AllowUnbuilt) -join "`n"
    Check ($planned -match 'Not written, because the skin does not accept them yet: FRONTDOOR' -and (Get-Content -LiteralPath $skinPath -Raw) -match '"requiredScenarios": \["T12", "ASK"\]' -and $planned -match 'Connector Triggers') '-AllowUnbuilt plans with it, names the preview feature and never writes a switch the skin rejects'
    Reject { & $select -Select ask-anything -SkinPath (Join-Path $work 'missing.json') } 'Skin file not found' '-Select needs an existing skin'
    Reject { & $select -Select ask-anything -SkinPath (Join-Path (Join-Path $root 'config') 'demo-skin.json') } 'Refusing to write to config.demo-skin.json: it is a skin this repo ships as a template' '-Select never writes to a shipped template skin'
    Check ((Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.json') -Raw) -match '"requiredScenarios": \["T09", "T11"\]') 'The tracked default skin is untouched'
    Reject { & $select -Select 'ask-anything,nope' -SkinPath $skinPath } "Unknown scenario 'nope'" '-Select rejects an unknown id'
    $noKey = Join-Path $work 'no-key.json'
    $withoutKey = $original -replace '(?m)^\s*"requiredScenarios":.*\r?\n', ''
    Set-Content -LiteralPath $noKey -Value $withoutKey -NoNewline
    Check ($withoutKey -notmatch 'requiredScenarios') 'The fixture skin has no requiredScenarios'
    $null = & $select -Select ask-anything -SkinPath $noKey
    Check (((Get-SreSkinSwitchList -Skin (Get-DemoSkin -Path $noKey)) -join ',') -ceq 'ASK') '-Select adds sre.requiredScenarios when the skin has none'

    # ---- every switch has a docs page (or a marker), a runsheet fragment and a diagram ----
    foreach ($s in $catalog.scenarios) {
        $doc = Get-SreScenarioDocPath -Scenario $s
        if ($doc) { Check (Test-Path -LiteralPath (Join-Path $root $doc) -PathType Leaf) "$($s.id): its docs page $doc exists" }
        else { Check ($s.links.doc -match '\(not yet written\)') "$($s.id): a missing docs page carries the 'not yet written' marker" }
        Check (Test-Path -LiteralPath (Join-Path $root "docs\scenarios\out\$($s.id).html") -PathType Leaf) "$($s.id): it has a diagram"
        foreach ($switch in $s.switches) {
            $parts = @($s.runsheet.parts | Where-Object { $switch -in $_.switches })
            $selfOwned = $parts.Count -gt 0
            $covered = $selfOwned -or @($catalog.scenarios | ForEach-Object { $_.runsheet.parts } | Where-Object { $switch -in $_.switches }).Count -gt 0
            Check $covered "Switch $switch ($($s.id)) has a runsheet fragment"
        }
        foreach ($part in $s.runsheet.parts) { Check (Test-Path -LiteralPath (Join-Path $root "config\runsheet\$($part.file)") -PathType Leaf) "$($s.id): fragment $($part.file) exists" }
        if ($s.status.state -eq 'to-build') {
            $text = Get-Content -LiteralPath (Join-Path $root "config\runsheet\$($s.runsheet.parts[0].file)") -Raw
            Check ($text -match 'not built yet' -and $text.Contains("{{diagram:$($s.id)}}")) "$($s.id): its runsheet fragment is a stub that says so and links the diagram"
        }
    }
    Check ($catalog.scenarios.Count -eq @(Get-ChildItem -LiteralPath (Join-Path $root 'docs\scenarios\out') -Filter '*.html' | Where-Object { $_.Name -notin 'index.html', 'gallery-bundle.html' }).Count) 'Every diagram page has a scenario'

    # ---- the write guard fails closed ----
    function New-RepoCopy([string]$Name, [switch]$Git) {
        $copy = Join-Path $work $Name
        New-Item -ItemType Directory -Path $copy | Out-Null
        foreach ($folder in 'scripts', 'config') { Copy-Item -LiteralPath (Join-Path $root $folder) -Destination (Join-Path $copy $folder) -Recurse }
        [IO.File]::WriteAllText((Join-Path $copy '.gitignore'), ".local/`n")
        if ($Git) {
            & git -C $copy init -q 2>$null | Out-Null
            & git -C $copy add -A 2>$null | Out-Null
        }
        return $copy
    }
    $plainSkin = Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.json') -Raw
    # A copy of the repo with no .git (a zip download or an exported copy): git cannot say what is tracked, so only .local is writable.
    $noGit = New-RepoCopy 'no-git'
    $noGitSelect = Join-Path $noGit 'scripts\Select-SreScenarios.ps1'
    $shippedBefore = Get-Content -LiteralPath (Join-Path $noGit 'config\demo-skin.json') -Raw
    Reject { & $noGitSelect -Select ask-anything -SkinPath (Join-Path $noGit 'config\demo-skin.json') } 'ships as a template' 'Without .git the shipped template skin is still refused, by name'
    Check ((Get-Content -LiteralPath (Join-Path $noGit 'config\demo-skin.json') -Raw) -ceq $shippedBefore) 'The shipped template skin in a copy without .git is untouched'
    $otherShipped = Join-Path $noGit 'config\dummy-customer.demo-skin.json'
    Reject { & $noGitSelect -Select ask-anything -SkinPath $otherShipped } 'ships as a template' 'The other shipped skin is refused too'
    $insideCopy = Join-Path $noGit 'my-skin.json'
    Set-Content -LiteralPath $insideCopy -Value $plainSkin -NoNewline
    Reject { & $noGitSelect -Select ask-anything -SkinPath $insideCopy } 'not a git repository' 'Without .git any other file under the repo is refused'
    New-Item -ItemType Directory -Path (Join-Path $noGit '.local') | Out-Null
    $localSkin = Join-Path $noGit '.local\sre-skin.json'
    Set-Content -LiteralPath $localSkin -Value $plainSkin -NoNewline
    $null = & $noGitSelect -Select ask-anything -SkinPath $localSkin
    Check ((Get-Content -LiteralPath $localSkin -Raw) -match '"requiredScenarios": \["ASK"\]') 'Without .git a skin under .local is still writable'
    # The same file in another form must be refused too: relative paths with '..', and (on Windows) 8.3 short names.
    $here = Get-Location
    try {
        Set-Location -LiteralPath $work
        Reject { & $noGitSelect -Select ask-anything -SkinPath (Join-Path 'no-git' 'config\..\config\demo-skin.json') } 'ships as a template' 'A relative path with .. segments to the shipped skin is refused'
        Reject { & $noGitSelect -Select ask-anything -SkinPath (Join-Path 'no-git' 'scripts\..\my-skin.json') } 'not a git repository' 'A relative path with .. segments to a file in the repo is refused'
        Set-Location -LiteralPath (Join-Path $noGit 'scripts')
        Reject { & $noGitSelect -Select ask-anything -SkinPath '..\config\demo-skin.json' } 'ships as a template' 'A path relative to the scripts folder is refused'
    } finally { Set-Location -LiteralPath $here }
    if ($IsWindows) {
        $fso = New-Object -ComObject Scripting.FileSystemObject
        $shortShipped = $fso.GetFile((Join-Path $noGit 'config\demo-skin.json')).ShortPath
        $shortMine = $fso.GetFile($insideCopy).ShortPath
        if ($shortShipped -notmatch '~' -or $shortMine -eq $insideCopy) {
            Write-Host 'SKIPPED: 8.3 short names are disabled on this volume, so the short-path guard cases did not run.'
        } else {
            Reject { & $noGitSelect -Select ask-anything -SkinPath $shortShipped } 'ships as a template' 'The shipped skin given as an 8.3 short path is refused'
            Reject { & $noGitSelect -Select ask-anything -SkinPath $shortMine } 'not a git repository' 'A file in the repo given as an 8.3 short path is refused'
            Check ((Get-Content -LiteralPath (Join-Path $noGit 'config\demo-skin.json') -Raw) -ceq $shippedBefore) 'The shipped skin is untouched after the short-path attempts'
        }
    }
    if (-not $IsWindows) {
        $link = Join-Path $work 'link-to-copy'
        New-Item -ItemType SymbolicLink -Path $link -Target $noGit | Out-Null
        Reject { & $noGitSelect -Select ask-anything -SkinPath (Join-Path $link 'config/demo-skin.json') } 'ships as a template' 'The shipped skin reached through a symbolic link is refused'
        Reject { & $noGitSelect -Select ask-anything -SkinPath (Join-Path $link 'my-skin.json') } 'not a git repository' 'A file in the repo reached through a symbolic link is refused'
    }
    $outside = Join-Path $work 'outside-skin.json'
    Set-Content -LiteralPath $outside -Value $plainSkin -NoNewline
    $null = & $noGitSelect -Select ask-anything -SkinPath $outside
    Check ((Get-Content -LiteralPath $outside -Raw) -match '"requiredScenarios": \["ASK"\]') 'A skin outside the repo is writable without .git'
    # A real git repository: tracked files and unignored files are refused, ignored ones are not.
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $withGit = New-RepoCopy 'with-git' -Git
        $gitSelect = Join-Path $withGit 'scripts\Select-SreScenarios.ps1'
        $trackedSkin = Join-Path $withGit 'config\team-skin.json'
        Set-Content -LiteralPath $trackedSkin -Value $plainSkin -NoNewline
        & git -C $withGit add -- 'config/team-skin.json' 2>$null | Out-Null
        Reject { & $gitSelect -Select ask-anything -SkinPath $trackedSkin } 'git tracks it' 'A tracked file is refused'
        $untracked = Join-Path $withGit 'scratch-skin.json'
        Set-Content -LiteralPath $untracked -Value $plainSkin -NoNewline
        Reject { & $gitSelect -Select ask-anything -SkinPath $untracked } 'git does not ignore it' 'An untracked file git does not ignore is refused'
        New-Item -ItemType Directory -Path (Join-Path $withGit '.local') | Out-Null
        $ignored = Join-Path $withGit '.local\sre-skin.json'
        Set-Content -LiteralPath $ignored -Value $plainSkin -NoNewline
        $null = & $gitSelect -Select ask-anything -SkinPath $ignored
        Check ((Get-Content -LiteralPath $ignored -Raw) -match '"requiredScenarios": \["ASK"\]') 'A file in a git-ignored folder is writable'
    }

    # ---- editing the skin: only sre.requiredScenarios changes ----
    $twoKeys = Join-Path $work 'two-keys.json'
    $data = $plainSkin | ConvertFrom-Json -AsHashtable
    $ordered = [ordered]@{ extra = [ordered]@{ requiredScenarios = @('KEEP') }; Other = [ordered]@{ RequiredScenarios = @('CASE') } }
    foreach ($key in $data.Keys) { $ordered[$key] = $data[$key] }
    [IO.File]::WriteAllText($twoKeys, ($ordered | ConvertTo-Json -Depth 30))
    $null = & $select -Select ask-anything -SkinPath $twoKeys
    $after = Get-Content -LiteralPath $twoKeys -Raw | ConvertFrom-Json -AsHashtable
    Check (($after.sre.requiredScenarios -join ',') -ceq 'ASK' -and ($after.extra.requiredScenarios -join ',') -ceq 'KEEP' -and ($after.Other.RequiredScenarios -join ',') -ceq 'CASE') 'With two keys of that name only sre.requiredScenarios changes; the other key and a differently cased key keep their values'
    $oneKey = Join-Path $work 'one-key.json'
    $ordered2 = [ordered]@{ Other = [ordered]@{ RequiredScenarios = @('CASE') } }
    foreach ($key in $data.Keys) { $ordered2[$key] = $data[$key] }
    $oneText = $ordered2 | ConvertTo-Json -Depth 30
    [IO.File]::WriteAllText($oneKey, $oneText)
    $null = & $select -Select ask-anything, it-remembers -SkinPath $oneKey
    $oneAfter = Get-Content -LiteralPath $oneKey -Raw
    Check (($oneAfter | ConvertFrom-Json -AsHashtable).Other.RequiredScenarios -join ',' -ceq 'CASE' -and ($oneAfter | ConvertFrom-Json -AsHashtable).sre.requiredScenarios.Count -eq 2) 'A differently cased key is not touched when the real key is replaced in place'
    $noSre = Join-Path $work 'no-sre.json'
    [IO.File]::WriteAllText($noSre, '{ "azure": { "namePrefix": "demo" } }')
    $noSreOutput = (& $select -Select ask-anything -SkinPath $noSre) -join "`n"
    $noSreAfter = Get-Content -LiteralPath $noSre -Raw | ConvertFrom-Json -AsHashtable
    Check (($noSreAfter.sre.requiredScenarios -join ',') -ceq 'ASK' -and $noSreAfter.azure.namePrefix -ceq 'demo' -and $noSreOutput -match 'had no "sre" section') 'A skin with no sre section gets one with requiredScenarios, and -Select says what else to copy'

    Write-Output "$count scenario catalog, selector and switch assertions passed; offline only."
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
