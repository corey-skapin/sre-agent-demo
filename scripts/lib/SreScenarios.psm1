Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')

# The scenario catalog reader. config/scenarios/catalog.json (built from config/scenarios/src by docs/scenarios/build-catalog.py)
# is the one list of scenarios, their switches (the values of sre.requiredScenarios), what each needs and how each is run.
# Nothing here calls Azure. Python is not needed to read or check the catalog: Test-SreScenarioCatalog repeats the structural
# checks build-catalog.py makes. CI runs both against the repo's catalog.
$script:CatalogCache = @{}
$script:States = @('existing', 'to-build')
$script:StepEvidence = @('measured', 'estimate', 'not-measured', 'not-built')
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Get-SreScenarioCatalogPath {
    param([string]$RepoRoot = $script:RepoRoot)
    Join-Path $RepoRoot 'config\scenarios\catalog.json'
}

function Get-SreScenarioCatalog {
    <#
    .SYNOPSIS
    Loads the scenario catalog as ordered hashtables. Cached until the file changes. Does not validate; see Test-SreScenarioCatalog.
    #>
    [CmdletBinding()]
    param([string]$Path = (Get-SreScenarioCatalogPath))
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Scenario catalog not found: $Path" }
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    $stamp = (Get-Item -LiteralPath $full).LastWriteTimeUtc.Ticks
    $hit = $script:CatalogCache[$full]
    if ($hit -and $hit.stamp -eq $stamp) { return $hit.catalog }
    $catalog = ConvertTo-DemoHashtable -InputObject ((Get-Content -LiteralPath $full -Raw) | ConvertFrom-Json -Depth 100)
    $script:CatalogCache[$full] = @{ stamp = $stamp; catalog = $catalog }
    return $catalog
}

function Test-SreScenarioCatalog {
    <#
    .SYNOPSIS
    Structural checks without Python: required fields, unknown ids, switch uniqueness, requires/worksBestWith/conflicts ids,
    step lanes, switch traits and runsheet fragments. Returns a list of error strings; empty means valid.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Catalog, [string]$RepoRoot = $script:RepoRoot)
    $errors = [Collections.Generic.List[string]]::new()
    function Has($Table, [string]$Key) { $Table -is [Collections.IDictionary] -and $Table.Contains($Key) -and $null -ne $Table[$Key] }
    foreach ($key in 'schemaVersion', 'lanes', 'stateLevels', 'evidenceLevels', 'impressiveTests', 'defaultSwitches', 'switchTraits', 'chooser', 'scenarios') {
        if (-not (Has $Catalog $key)) { $errors.Add("catalog: missing $key") }
    }
    if ($errors.Count) { return @($errors) }
    if ($Catalog.schemaVersion -ne 1) { $errors.Add('catalog: schemaVersion must be 1') }
    $laneIds = @($Catalog.lanes | ForEach-Object { $_.id })
    $testIds = @($Catalog.impressiveTests | ForEach-Object { $_.id })
    $scenarios = @($Catalog.scenarios)
    $ids = @($scenarios | ForEach-Object { $_.id })
    if (@($ids | Select-Object -Unique).Count -ne $ids.Count) { $errors.Add('catalog: duplicate scenario ids') }
    $switches = @($scenarios | ForEach-Object { @($_.switches) })
    foreach ($duplicate in @($switches | Group-Object | Where-Object Count -GT 1)) { $errors.Add("catalog: switch $($duplicate.Name) appears in more than one scenario") }
    $traits = $Catalog.switchTraits
    foreach ($switch in $Catalog.defaultSwitches) {
        if (-not (Has $traits $switch)) { $errors.Add("catalog: defaultSwitches names $switch, which has no switchTraits entry") }
    }
    foreach ($switch in $traits.Keys) {
        $trait = $traits[$switch]
        if (-not (Has $trait 'kind') -or $trait.kind -cnotin 'workload', 'module', 'legacy') { $errors.Add("catalog: switchTraits $switch needs a kind of workload, module or legacy"); continue }
        if ($switch -cnotin $switches -and $trait.kind -ne 'legacy') { $errors.Add("catalog: switchTraits $switch is in no scenario's switches and is not legacy") }
        foreach ($need in @($trait['needs'])) {
            if ($need -and -not (Has $traits $need.switch)) { $errors.Add("catalog: switchTraits $switch needs unknown switch $($need.switch)") }
        }
        if (Has $trait 'slot') {
            $owner = @($scenarios | Where-Object { $switch -cin @($_.switches) } | ForEach-Object { [string]$_.id }) | Select-Object -First 1
            if ([string]$trait.slot -cnotmatch '^[a-z][a-z0-9-]*$' -or [string]$trait.slot -cne $owner) { $errors.Add("catalog: switchTraits $switch slot must be the id of the scenario that lists it ($owner)") }
        }
    }
    $slotNames = @(@($traits.Keys | Where-Object { Has $traits[$_] 'slot' } | ForEach-Object { [string]$traits[$_].slot }) +
        @($scenarios | ForEach-Object { @($_['depths']) } | Where-Object { Has $_ 'slot' } | ForEach-Object { [string]$_.slot }))
    foreach ($duplicate in @($slotNames | Group-Object | Where-Object Count -GT 1)) { $errors.Add("catalog: slot $($duplicate.Name) is used twice") }
    $signals = @($scenarios | ForEach-Object { @($_.fit.signals) })
    foreach ($group in @($Catalog.chooser.audience) + @($Catalog.chooser.story)) {
        foreach ($signal in $group.signals) { if ($signal -cnotin $signals) { $errors.Add("catalog: chooser $($group.id) names unknown signal $signal") } }
    }
    $orders = [Collections.Generic.List[int]]::new()
    $fragments = [Collections.Generic.List[string]]::new()
    foreach ($s in $scenarios) {
        $sid = [string]$s.id
        foreach ($key in 'id', 'name', 'pitch', 'status', 'switches', 'value', 'fit', 'needs', 'run', 'steps', 'build', 'runsheet') {
            if (-not (Has $s $key)) { $errors.Add("${sid}: missing $key") }
        }
        if (-not (Has $s 'status') -or -not (Has $s 'switches') -or -not (Has $s 'steps') -or -not (Has $s 'needs') -or -not (Has $s 'runsheet') -or
            -not (Has $s 'value') -or -not (Has $s 'fit')) { continue }
        if ($sid -cnotmatch '^[a-z0-9-]+$') { $errors.Add("${sid}: id must be lower-case letters, digits and hyphens") }
        if (-not (Has $s.status 'state') -or $s.status.state -cnotin $script:States) { $errors.Add("${sid}: status.state must be one of $($script:States -join ', ')") }
        if ($s.status.Contains('lastRunLive')) { $errors.Add("${sid}: status.lastRunLive is run history; keep it in docs/status-and-evidence.md") }
        if ([string]$s.status['summary'] -match '(?i)\d{1,2}/\d{1,2}/\d{4}|\b(November|December)\b|\b(once|twice|five times|ran live|run live)\b') { $errors.Add("${sid}: status.summary carries run history; keep that in docs/status-and-evidence.md") }
        if (-not (Has $s.status 'summary')) { $errors.Add("${sid}: missing status.summary") }
        if (@($s.switches).Count -lt 1) { $errors.Add("${sid}: needs at least one switch") }
        foreach ($key in 'audience', 'goodWhen', 'poorWhen', 'questions') { if (-not (Has $s.fit $key)) { $errors.Add("${sid}: missing fit.$key") } }
        if (-not (Has $s.needs 'arc') -or -not (Has $s.needs.arc 'today') -or -not (Has $s.needs.arc 'target')) { $errors.Add("${sid}: needs.arc needs today and target") }
        foreach ($key in 'requires', 'worksBestWith', 'conflicts') {
            foreach ($ref in @($s.needs[$key])) {
                if ($ref -and $ref -cnotin $ids) { $errors.Add("${sid}: needs.$key references unknown scenario $ref") }
                if ($ref -ceq $sid) { $errors.Add("${sid}: needs.$key references itself") }
            }
        }
        $stepIds = @($s.steps | ForEach-Object { $_.id })
        if (@($stepIds | Select-Object -Unique).Count -ne $stepIds.Count) { $errors.Add("${sid}: duplicate step ids") }
        foreach ($step in $s.steps) {
            if ($step.lane -cnotin $laneIds) { $errors.Add("${sid}/$($step.id): unknown lane $($step.lane)") }
            if ($step.evidence -cnotin $script:StepEvidence) { $errors.Add("${sid}/$($step.id): unknown evidence $($step.evidence)") }
        }
        foreach ($item in @($s.value.impressive)) { if ($item.test -cnotin $testIds) { $errors.Add("${sid}: unknown impressive test $($item.test)") } }
        if ($s.runsheet -isnot [Collections.IDictionary] -or -not (Has $s.runsheet 'order') -or -not (Has $s.runsheet 'parts')) { $errors.Add("${sid}: runsheet needs order and parts"); continue }
        $orders.Add([int]$s.runsheet.order)
        foreach ($part in @($s.runsheet.parts)) {
            $file = [string]$part.file
            $fragments.Add($file)
            if ($file -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\.md$') { $errors.Add("${sid}: runsheet part file name is not a plain .md name: $file"); continue }
            if ($RepoRoot -and -not (Test-Path -LiteralPath (Join-Path $RepoRoot "config\runsheet\$file") -PathType Leaf)) { $errors.Add("${sid}: runsheet fragment config/runsheet/$file is missing") }
            foreach ($switch in @($part.switches) + @($part['with']) + @($part['without'])) { if ($switch -and $switch -cnotin $switches) { $errors.Add("${sid}: runsheet part $file names unknown switch $switch") } }
            if ($part['depth'] -and [string]$part.depth -cnotin @($s['depths'] | ForEach-Object { [string]$_.id })) { $errors.Add("${sid}: runsheet part $file names unknown depth $($part.depth)") }
        }
    }
    if (@($orders | Select-Object -Unique).Count -ne $orders.Count) { $errors.Add('catalog: two scenarios share a runsheet order') }
    if (@($fragments | Select-Object -Unique).Count -ne $fragments.Count) { $errors.Add('catalog: a runsheet fragment is claimed twice') }
    return @($errors)
}

function Get-SreScenarioDefaultSwitch {
    param([object]$Catalog = (Get-SreScenarioCatalog))
    return @($Catalog.defaultSwitches)
}

function Get-SreSkinSwitchList {
    <#
    .SYNOPSIS
    The switches a skin turns on: sre.requiredScenarios, or the catalog's default switches when the skin names none.
    #>
    param([Parameter(Mandatory)][object]$Skin, [object]$Catalog = (Get-SreScenarioCatalog))
    return @(Get-DemoSkinValue -Skin $Skin -Path 'sre.requiredScenarios' -Default (Get-SreScenarioDefaultSwitch -Catalog $Catalog))
}

function Get-SreSwitchTrait {
    param([Parameter(Mandatory)][string]$Switch, [object]$Catalog = (Get-SreScenarioCatalog))
    $traits = $Catalog.switchTraits
    if ($traits.Contains($Switch)) { return $traits[$Switch] }
    return $null
}

function Get-SreSwitchList {
    <#
    .SYNOPSIS
    Switches by kind (workload, module, legacy) or by a true boolean trait (baseHandler, responsePlan, arcMachine, walkthrough), in catalog order.
    #>
    [CmdletBinding()]
    param([ValidateSet('workload', 'module', 'legacy')][string]$Kind, [string]$Trait, [object]$Catalog = (Get-SreScenarioCatalog))
    @(foreach ($name in $Catalog.switchTraits.Keys) {
            $t = $Catalog.switchTraits[$name]
            if ($Kind -and $t.kind -ne $Kind) { continue }
            if ($Trait -and $t[$Trait] -ne $true) { continue }
            $name
        })
}

function Test-SreSwitchTrait {
    param([Parameter(Mandatory)][string]$Switch, [Parameter(Mandatory)][string]$Trait, [object]$Catalog = (Get-SreScenarioCatalog))
    $t = Get-SreSwitchTrait -Switch $Switch -Catalog $Catalog
    return [bool]($t -and $t[$Trait] -eq $true)
}

function Get-SreSwitchRequirementError {
    <#
    .SYNOPSIS
    One message per switch whose required switch is missing from the list. Empty when the list is consistent.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Switches, [object]$Catalog = (Get-SreScenarioCatalog))
    # In the catalog's trait order, so the first message does not depend on the order the skin lists its switches.
    @(foreach ($switch in $Catalog.switchTraits.Keys) {
            if ($switch -notin $Switches) { continue }
            $t = $Catalog.switchTraits[$switch]
            foreach ($need in @($t['needs'])) {
                if ($need -and $need.switch -notin $Switches) {
                    [pscustomobject]@{ Switch = $switch; Needs = $need.switch; Doc = $need.doc; Message = "$switch $($need.because), so the skin must also require $($need.switch) ($($need.doc))." }
                }
            }
        })
}

function Get-SreScenarioForSwitch {
    param([Parameter(Mandatory)][string]$Switch, [object]$Catalog = (Get-SreScenarioCatalog))
    @($Catalog.scenarios | Where-Object { $Switch -in @($_.switches) }) | Select-Object -First 1
}

function Get-SreScenarioForSwitchSet {
    <#
    .SYNOPSIS
    The scenarios a list of switches touches, in catalog order, each with the switches of it that are on and a Complete flag.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Switches, [object]$Catalog = (Get-SreScenarioCatalog))
    @(foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
            $on = @($s.switches | Where-Object { $_ -in $Switches })
            if ($on.Count) { [pscustomobject]@{ Scenario = $s; SwitchesOn = $on; Complete = ($on.Count -eq @($s.switches).Count) } }
        })
}

function Test-SreScenarioBuilt {
    <#
    .SYNOPSIS
    A scenario can be built when its state is existing and every switch it lists is one the skin schema accepts today.
    #>
    param([Parameter(Mandatory)][object]$Scenario, [object]$Catalog = (Get-SreScenarioCatalog))
    $reasons = [Collections.Generic.List[string]]::new()
    if ($Scenario.status.state -eq 'to-build') { $reasons.Add("it is marked to build, so it is not built yet. Catalog status: $(([string]$Scenario.status.summary).TrimEnd('.'))") }
    $missing = @($Scenario.switches | Where-Object { -not $Catalog.switchTraits.Contains($_) })
    if ($missing.Count -and $Scenario.status.state -ne 'to-build') {
        $reasons.Add("it has no switch yet (the skin does not accept $($missing -join ', ')), so there is nothing to build")
    }
    [pscustomobject]@{ Built = ($reasons.Count -eq 0); Reasons = @($reasons) }
}

function Resolve-SreScenarioSelection {
    <#
    .SYNOPSIS
    Turns scenario ids into the scenarios to build: adds what each one requires, reports conflicts, unknown ids and scenarios that are not built.
    Switches come back in catalog order, ready for sre.requiredScenarios. Errors is empty when the selection can be built.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Ids, [switch]$AllowUnbuilt, [object]$Catalog = (Get-SreScenarioCatalog))
    $errors = [Collections.Generic.List[string]]::new()
    $byId = @{}
    foreach ($s in $Catalog.scenarios) { $byId[[string]$s.id] = $s }
    $known = @($Catalog.scenarios | Sort-Object { [int]$_.order } | ForEach-Object { $_.id })
    $reason = [ordered]@{}
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($id in $Ids) {
        if (-not $byId.ContainsKey($id)) { $errors.Add("Unknown scenario '$id'. Known scenarios: $($known -join ', ')."); continue }
        if (-not $reason.Contains($id)) { $reason[$id] = 'asked for'; $queue.Enqueue($id) }
    }
    while ($queue.Count) {
        $id = $queue.Dequeue()
        foreach ($required in @($byId[$id].needs['requires'])) {
            if ($required -and -not $reason.Contains($required)) { $reason[$required] = "needed by $id"; $queue.Enqueue($required) }
        }
    }
    $chosen = @($Catalog.scenarios | Where-Object { $reason.Contains([string]$_.id) } | Sort-Object { [int]$_.order })
    foreach ($s in $chosen) {
        foreach ($other in @($s.needs['conflicts'])) {
            if ($other -and $reason.Contains($other) -and [string]$s.id -lt $other) { $errors.Add("$($s.id) conflicts with $other. Pick one of them.") }
        }
    }
    $unbuilt = @()
    foreach ($s in $chosen) {
        $state = Test-SreScenarioBuilt -Scenario $s -Catalog $Catalog
        if (-not $state.Built) {
            $unbuilt += [pscustomobject]@{ Id = $s.id; Reasons = $state.Reasons }
            if (-not $AllowUnbuilt) {
                $errors.Add("$($s.id) cannot be built: $($state.Reasons -join '; '). Pass -AllowUnbuilt to plan with it anyway; it is never written to your skin.")
            }
        }
    }
    $switches = @(foreach ($s in $chosen) { foreach ($switch in $s.switches) { $switch } })
    # A registered switch of a scenario that is not built is still refused: it is never written to a skin until its catalog state is existing.
    $buildable = @(foreach ($s in $chosen) {
            if (-not (Test-SreScenarioBuilt -Scenario $s -Catalog $Catalog).Built) { continue }
            foreach ($switch in $s.switches) { if ($Catalog.switchTraits.Contains($switch) -and $Catalog.switchTraits[$switch].kind -ne 'legacy') { $switch } }
        })
    [pscustomobject]@{
        Scenarios = @($chosen | ForEach-Object { [pscustomobject]@{ Id = $_.id; Name = $_.name; Reason = $reason[[string]$_.id]; Scenario = $_ } })
        Switches = $switches
        BuildableSwitches = $buildable
        Unbuilt = $unbuilt
        Errors = @($errors)
    }
}

function Get-SreArcDependentScenario {
    <#
    .SYNOPSIS
    Scenarios a switch list turns on that need the Arc estate today (needs.arc.today).
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Switches, [object]$Catalog = (Get-SreScenarioCatalog))
    @(Get-SreScenarioForSwitchSet -Switches $Switches -Catalog $Catalog | Where-Object { $_.Scenario.needs.arc.today -eq $true } | ForEach-Object { $_.Scenario })
}

function Get-SreScenarioScore {
    <#
    .SYNOPSIS
    Ranks scenarios for a set of answers. This is a port of the "Help me choose" score in docs/scenarios/out/src/gallery.js (function score),
    reading the same mapping from the catalog's chooser block, so the gallery and Select-SreScenarios.ps1 -Signals agree.
    tests/Test-SreScenarioScoreParity.ps1 runs the JavaScript and checks that the totals match.
    Tokens: an audience or story id from the chooser (exec, security, dev, platform, ops, infra, data, security-story, business-story,
    opener-story, proactive-story, knowledge-story, incident-story); servers-arc, servers-cloud, github-yes, github-no, no-preview, existing-only,
    time:<minutes>; or any fit.signals tag, which scores +1 when the scenario lists it and +2 when a fit.audience line names it as a word
    (that last part is an addition to the gallery, which only offers the chips).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Tokens, [object]$Catalog = (Get-SreScenarioCatalog))
    $chooser = $Catalog.chooser
    $audienceChips = @{}; foreach ($c in $chooser.audience) { $audienceChips[[string]$c.id] = $c }
    $storyChips = @{}; foreach ($c in $chooser.story) { $storyChips[[string]$c.id] = $c }
    $allSignals = @($Catalog.scenarios | ForEach-Object { @($_.fit.signals) } | Select-Object -Unique)
    $answers = @{ aud = @(); story = @(); raw = @(); servers = 'unsure'; github = 'unsure'; preview = $true; existing = $false; time = 'any' }
    $unknown = @()
    foreach ($token in $Tokens) {
        $t = $token.Trim()
        if (-not $t) { continue }
        if ($audienceChips.ContainsKey($t)) { $answers.aud += $t }
        elseif ($storyChips.ContainsKey($t)) { $answers.story += $t }
        elseif ($t -eq 'servers-arc') { $answers.servers = 'arc' }
        elseif ($t -eq 'servers-cloud') { $answers.servers = 'cloud' }
        elseif ($t -eq 'github-yes') { $answers.github = 'yes' }
        elseif ($t -eq 'github-no') { $answers.github = 'no' }
        elseif ($t -eq 'no-preview') { $answers.preview = $false }
        elseif ($t -eq 'existing-only') { $answers.existing = $true }
        elseif ($t -match '^time:(?<m>\d+(\.\d+)?)$') { $answers.time = [double]::Parse($Matches.m, [Globalization.CultureInfo]::InvariantCulture) }
        elseif ($t -in $allSignals) { $answers.raw += $t }
        else { $unknown += $t }
    }
    if ($unknown.Count) {
        throw "Unknown signal '$($unknown -join "', '")'. Use a chooser id (audience: $($audienceChips.Keys | Sort-Object | Join-String -Separator ', '); story: $($storyChips.Keys | Sort-Object | Join-String -Separator ', ')), servers-arc, servers-cloud, github-yes, github-no, no-preview, existing-only, time:<minutes>, or a signal tag from the catalog."
    }
    $reWord = { param([string]$Word) '(?i)(^|[^A-Za-z0-9-])' + [regex]::Escape($Word) + '($|[^A-Za-z0-9-])' }
    $shortest = @{}; foreach ($q in $chooser.shortest) { $shortest[[string]$q.scenario] = $q }
    $index = 0
    foreach ($s in $Catalog.scenarios | Sort-Object { [int]$_.order }) {
        $parts = [Collections.Generic.List[object]]::new()
        $used = @{}
        $sigs = @($s.fit['signals'])
        $addSignals = {
            param([string]$Label, [string[]]$ChipSignals, [string[]]$Words, [bool]$MatchAudience)
            $matched = @($ChipSignals | Where-Object { $_ -in $sigs -and -not $used.ContainsKey($_) })
            foreach ($m in $matched) { $used[$m] = $true }
            if ($matched.Count) { $parts.Add([pscustomobject]@{ Points = $matched.Count; Text = "Matches `"$Label`" through its signals: $($matched -join ', ')" }) }
            if ($MatchAudience) {
                $hit = $null
                foreach ($w in $Words) {
                    $pattern = & $reWord $w
                    $hit = @($s.fit.audience | Where-Object { $_ -match $pattern }) | Select-Object -First 1
                    if ($hit) { break }
                }
                if ($hit) { $parts.Add([pscustomobject]@{ Points = 2; Text = "Its audience list names `"$hit`"" }) }
            }
        }
        foreach ($c in $chooser.audience) { if ($c.id -in $answers.aud) { & $addSignals $c.label @($c.signals) @($c.words) $true } }
        foreach ($c in $chooser.story) { if ($c.id -in $answers.story) { & $addSignals $c.label @($c.signals) @() $false } }
        if ($answers.servers -eq 'arc') { & $addSignals 'They run Arc or on-premises servers' @($chooser.serversArc.signals) @() $false }
        if ($answers.servers -eq 'cloud' -and ('arc' -in $sigs -or 'on-premises' -in $sigs)) { $parts.Add([pscustomobject]@{ Points = -2; Text = 'Centres on Arc or on-premises servers, and they are cloud only' }) }
        if ($answers.github -eq 'yes') { & $addSignals 'They use GitHub' @($chooser.githubYes.signals) @() $false }
        if ($answers.github -eq 'no' -and $s.needs['github'] -eq $true) { $parts.Add([pscustomobject]@{ Points = -1; Text = 'Needs a GitHub account and they do not use GitHub' }) }
        $preview = [bool]($s.status['preview'] -or @($s.needs['previewFeatures']).Count)
        if (-not $answers.preview -and $preview) { $parts.Add([pscustomobject]@{ Points = -3; Text = 'Relies on a preview feature and they are not comfortable with that' }) }
        $state = [string]$s.status.state
        if ($answers.existing -and $state -ne 'existing') { $parts.Add([pscustomobject]@{ Points = -3; Text = 'To build, and you only want demos that exist' }) }
        $readiness = if ($chooser.readiness.Contains($state)) { [int]$chooser.readiness[$state] } else { 0 }
        if ($readiness) { $parts.Add([pscustomobject]@{ Points = $readiness; Text = $(if ($readiness -gt 0) { 'Existing, so ready to run' } else { 'To build, so not ready to run' }) }) }
        if ($answers.time -ne 'any') {
            $q = $shortest[[string]$s.id]
            if (-not $q) { $parts.Add([pscustomobject]@{ Points = 0; Text = 'No measured run time, so the time slot cannot be checked' }) }
            elseif ([double]$q.minutes -le $answers.time) { $parts.Add([pscustomobject]@{ Points = 1; Text = "Has a form of about $($q.minutes) minutes, which fits the slot" }) }
            else { $parts.Add([pscustomobject]@{ Points = -2; Text = "Shortest form is about $($q.minutes) minutes, longer than the slot" }) }
        }
        foreach ($tag in $answers.raw) {
            if ($tag -in $sigs -and -not $used.ContainsKey($tag)) { $used[$tag] = $true; $parts.Add([pscustomobject]@{ Points = 1; Text = "Lists the signal `"$tag`"" }) }
            $pattern = & $reWord $tag
            $hit = @($s.fit.audience | Where-Object { $_ -match $pattern }) | Select-Object -First 1
            if ($hit) { $parts.Add([pscustomobject]@{ Points = 2; Text = "Its audience list names `"$hit`"" }) }
        }
        $total = 0; foreach ($p in $parts) { $total += $p.Points }
        [pscustomobject]@{ Id = [string]$s.id; Name = [string]$s.name; State = $state; Total = $total; Parts = @($parts); Index = $index++; Scenario = $s }
    }
}

function Get-SreScenarioRanking {
    # Highest total first; ties keep catalog order, as the gallery does.
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Tokens, [object]$Catalog = (Get-SreScenarioCatalog))
    @(Get-SreScenarioScore -Tokens $Tokens -Catalog $Catalog | Sort-Object @{ Expression = 'Total'; Descending = $true }, Index)
}

function Get-SreStateLabel {
    param([Parameter(Mandatory)][string]$State, [object]$Catalog = (Get-SreScenarioCatalog))
    $level = @($Catalog.stateLevels | Where-Object { $_.id -eq $State }) | Select-Object -First 1
    if ($level) { [string]$level.label } else { $State }
}

function Get-SreFirstSentence {
    # Up to the first full stop that ends a sentence (a decimal point does not).
    param([AllowNull()][string]$Text)
    if (-not $Text) { return '' }
    $m = [regex]::Match($Text, '^.*?[.!?](?=\s|$)')
    if ($m.Success) { $m.Value } else { $Text }
}

function Get-SreScenarioNeedsText {
    <#
    .SYNOPSIS
    What a scenario needs from you, as a short list of phrases read from needs.* in the catalog.
    #>
    param([Parameter(Mandatory)][object]$Scenario)
    $needs = $Scenario.needs
    $items = [Collections.Generic.List[string]]::new()
    if ($needs.arc.today) { $items.Add('the Arc estate') }
    if ($needs['github']) { $items.Add('a GitHub account') }
    if ($needs['appServiceQuota']) { $items.Add('App Service quota') }
    if ($needs['accessLevel']) {
        $level = [regex]::Replace([string]$needs['accessLevel'], '\s*\(.*$', '')
        $items.Add("$level access")
    }
    foreach ($id in @($needs['requires'])) {
        if (-not $id) { continue }
        $items.Add("the $id scenario")
    }
    foreach ($feature in @($needs['previewFeatures'])) { if ($feature) { $items.Add("a preview feature: $feature") } }
    if (-not $items.Count) { return 'nothing extra' }
    return ($items -join ', ')
}

function Get-SreScenarioDocPath {
    # The docs page a scenario links, or $null when the catalog marks it "not yet written".
    param([Parameter(Mandatory)][object]$Scenario)
    $doc = [string]$Scenario.links['doc']
    if (-not $doc -or $doc -match '\(not yet written\)') { return $null }
    return $doc
}

function ConvertTo-SrePascalCase {
    # red-team -> RedTeam. Slot names are lower-case words joined by hyphens.
    param([Parameter(Mandatory)][string]$Name)
    -join @($Name -split '-' | ForEach-Object { if ($_) { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) } })
}

function Get-SreSlot {
    <#
    .SYNOPSIS
    The scenario slots the catalog registers: a switch trait with a "slot" (red-team, cross-layer, front-door) or a depth with a "slot"
    (friday-blind, friday-prove). Each slot has files at fixed paths, so a scenario adds files instead of editing shared lists.
    Registered does not mean built: Built is the catalog state of the scenario, or of the depth, being existing.
    #>
    [CmdletBinding()]
    param([object]$Catalog = (Get-SreScenarioCatalog))
    $slots = [Collections.Generic.List[object]]::new()
    $make = {
        param([string]$Id, [string]$Switch, [string]$Depth, [object]$Scenario, [bool]$Built, [string]$Doc)
        $pascal = ConvertTo-SrePascalCase -Name $Id
        $camel = $pascal.Substring(0, 1).ToLowerInvariant() + $pascal.Substring(1)
        [pscustomobject][ordered]@{
            Id = $Id; Pascal = $pascal; Switch = $Switch; Depth = $Depth; ScenarioId = [string]$Scenario.id; Built = $Built
            Module = "scripts/lib/Sre$pascal.psm1"; Runner = "scripts/Invoke-$pascal.ps1"; Test = "tests/Test-$pascal.ps1"
            Acts = "config/acts/$Id"; Bicep = "infra/ticketing/modules/$Id.bicep"; Runsheet = "config/runsheet/$Id.md"; Doc = $Doc
            DeployParameter = "deploy$pascal"; SettingsParameter = "${camel}Settings"
        }
    }
    foreach ($switch in $Catalog.switchTraits.Keys) {
        $trait = $Catalog.switchTraits[$switch]
        if (-not ($trait -is [Collections.IDictionary] -and $trait.Contains('slot') -and $trait.slot)) { continue }
        $scenario = Get-SreScenarioForSwitch -Switch $switch -Catalog $Catalog
        $slots.Add((& $make ([string]$trait.slot) $switch '' $scenario ([bool]((Test-SreScenarioBuilt -Scenario $scenario -Catalog $Catalog).Built)) (([string]$scenario.links['doc'] -split ' ')[0])))
    }
    foreach ($scenario in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        foreach ($depth in @($scenario['depths'])) {
            if (-not ($depth -is [Collections.IDictionary] -and $depth.Contains('slot') -and $depth.slot)) { continue }
            $slots.Add((& $make ([string]$depth.slot) ([string]@($scenario.switches)[0]) ([string]$depth.id) $scenario ([bool]($depth.state -eq 'existing' -and $scenario.status.state -eq 'existing')) "docs/$($depth.slot).md"))
        }
    }
    return @($slots.ToArray())
}

function Get-SreSkinFridayDepth {
    <#
    .SYNOPSIS
    The Friday release depth a skin asks for: sre.fridayDepth, or rollback (today's demo) when the skin names none.
    #>
    param([Parameter(Mandatory)][object]$Skin)
    return [string](Get-DemoSkinValue -Skin $Skin -Path 'sre.fridayDepth' -Default 'rollback')
}

function Get-SreSkinSlot {
    <#
    .SYNOPSIS
    The slots a skin turns on: those of its switches, and the one for its Friday depth. Built or not; see Assert-SreSkinBuilt.
    #>
    param([Parameter(Mandatory)][object]$Skin, [object]$Catalog = (Get-SreScenarioCatalog))
    $switches = @(Get-SreSkinSwitchList -Skin $Skin -Catalog $Catalog)
    $depth = Get-SreSkinFridayDepth -Skin $Skin
    @(Get-SreSlot -Catalog $Catalog | Where-Object { if ($_.Depth) { 'T12' -in $switches -and $_.Depth -ceq $depth } else { $_.Switch -in $switches } })
}

function Assert-SreSkinBuilt {
    <#
    .SYNOPSIS
    Refuses a skin that turns on a scenario or Friday depth that is registered but not built (catalog state to-build), so a build never
    half-applies it. A scenario's own pull request lifts the refusal by flipping its catalog state to existing.
    #>
    param([Parameter(Mandatory)][object]$Skin, [object]$Catalog = (Get-SreScenarioCatalog))
    $unbuilt = @(Get-SreSkinSlot -Skin $Skin -Catalog $Catalog | Where-Object { -not $_.Built })
    if ($unbuilt.Count) {
        $names = @($unbuilt | ForEach-Object { if ($_.Depth) { "sre.fridayDepth '$($_.Depth)'" } else { "$($_.Switch) ($($_.ScenarioId))" } })
        throw "Not built yet: $($names -join ', '). The skin accepts the name so the build can be developed in parallel, but nothing is deployed or applied for it until its catalog state is existing (docs/contributing.md, Adding a scenario). Remove it from the skin, or run -List on Select-SreScenarios.ps1 to see what is built."
    }
}

Export-ModuleMember -Function Get-SreScenarioCatalogPath, Get-SreScenarioCatalog, Test-SreScenarioCatalog, Get-SreScenarioDefaultSwitch,
Get-SreSkinSwitchList, Get-SreSwitchTrait, Get-SreSwitchList, Test-SreSwitchTrait, Get-SreSwitchRequirementError,
Get-SreScenarioForSwitch, Get-SreScenarioForSwitchSet, Test-SreScenarioBuilt, Resolve-SreScenarioSelection,
Get-SreArcDependentScenario, Get-SreScenarioScore, Get-SreScenarioRanking, Get-SreStateLabel, Get-SreFirstSentence,
Get-SreScenarioNeedsText, Get-SreScenarioDocPath, ConvertTo-SrePascalCase, Get-SreSlot, Get-SreSkinFridayDepth, Get-SreSkinSlot,
Assert-SreSkinBuilt
