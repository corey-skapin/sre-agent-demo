#Requires -Version 7.4
# The presenter guide is assembled from per-scenario fragments (config/runsheet). This renders seven saved contexts and compares each with the
# golden file captured from the guide as it was before the fragments existed (tests/golden/runsheet), then checks what a context with a
# requiredScenarios list adds: only the selected scenarios (T09, T11 and SQL each bring only their own scenes), the packages built from them, and stubs
# for what is not built. Also checks every valid subset of switches, the context fields each selected switch asks for, and -SkinPath. Offline.
# After an intended change to a fragment, run it with -Update to rewrite the golden files, and say in the pull request what changed.
[CmdletBinding()]
param([switch]$Update)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'RunsheetGoldenContexts.ps1')
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Runsheet golden assertion failed: $Message" }
    $script:count++
}
function Reject([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch {
        Check ($_.Exception.Message -match $Pattern) "$Message (expected /$Pattern/, got: $($_.Exception.Message))"
        return
    }
    throw "Runsheet golden assertion failed: $Message (nothing was thrown)"
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('sre-golden-' + [guid]::NewGuid())
try {
    foreach ($directory in @('scripts', 'docs', '.local', 'Arc guide [one] #1', 'config')) { New-Item -ItemType Directory -Path (Join-Path $fixture $directory) | Out-Null }
    $scriptPath = Join-Path $fixture 'scripts\New-PresenterRunsheet.ps1'
    Copy-Item -LiteralPath (Join-Path $root 'scripts\New-PresenterRunsheet.ps1') -Destination $scriptPath
    Copy-Item -LiteralPath (Join-Path $root 'scripts\lib') -Destination (Join-Path $fixture 'scripts\lib') -Recurse
    foreach ($folder in @('scenarios', 'runsheet')) { Copy-Item -LiteralPath (Join-Path $root "config\$folder") -Destination (Join-Path $fixture "config\$folder") -Recurse }
    Copy-Item -LiteralPath (Join-Path $root 'config\demo-skin.schema.json') -Destination (Join-Path $fixture 'config\demo-skin.schema.json')
    $companion = Join-Path $fixture 'Arc guide [one] #1\presenter.md'
    [IO.File]::WriteAllText($companion, '# Arc')
    $contextPath = Join-Path $fixture '.local\demo-context.json'
    function Render([System.Collections.IDictionary]$Context, [string]$SkinPath = '') {
        $Context | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $contextPath
        $output = if ($SkinPath) { & $scriptPath -ContextPath $contextPath -SkinPath $SkinPath } else { & $scriptPath -ContextPath $contextPath }
        return ([IO.File]::ReadAllText($output) -replace "`r`n", "`n")
    }
    $contexts = Get-RunsheetGoldenContexts -CompanionPath $companion

    # ---- the guide an older saved context produced is unchanged ----
    $rendered = @{}
    foreach ($name in $contexts.Keys) {
        $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md")) -replace "`r`n", "`n"
        $text = Render $contexts[$name]
        $rendered[$name] = $text
        if ($Update) { [IO.File]::WriteAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md"), $text, [Text.UTF8Encoding]::new($false)); continue }
        $firstDifference = ''
        if ($text -cne $golden) {
            $a = $text -split "`n"; $b = $golden -split "`n"
            for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) {
                if ($i -ge $a.Count -or $i -ge $b.Count -or $a[$i] -cne $b[$i]) { $firstDifference = "line $($i + 1): got '$(if ($i -lt $a.Count) { $a[$i] })' expected '$(if ($i -lt $b.Count) { $b[$i] })'"; break }
            }
        }
        Check ($text -ceq $golden) "The $name guide matches its golden file ($firstDifference)"
    }
    Check (@($rendered.Values | Where-Object { $_ -match '(?:\r?\n){3}' }).Count -eq 0) 'No guide has repeated blank lines'

    # ---- a context with requiredScenarios gets only what it selected ----
    $sqlNote = 'SQL is not configured in this saved guide. Skip the SQL scene until setup has verified its engine, signal and SRE route; do not infer readiness from source defaults.'
    $t12Note = 'The Friday release (T12) is not configured in this saved guide. Skip it until setup has deployed the ticketing workload and readiness passes its T12 rows; do not infer readiness from source defaults.'
    $noPackagesNote = 'There is no running order in this saved guide. The staged 40 minutes, the executive cut and the security cut are built from the acts (`ASK`, `MEMORY`, `PROACTIVE`, `ARC`) and the Friday release, so they need those scenarios.'
    $securityNote = "There is no security cut in this saved guide. It is built from the Friday release's trust beat and the red-team scenario, which this saved guide did not select, so there is nothing to run."
    function Copy-Context($Name, [string[]]$Switches) {
        $copy = [ordered]@{}
        foreach ($key in $contexts[$Name].Keys) { $copy[$key] = $contexts[$Name][$key] }
        $copy.requiredScenarios = $Switches
        return $copy
    }
    # Selections that carry only the fields their scenarios need, each compared with its golden file.
    $selections = Get-RunsheetSelectionContexts -CompanionPath $companion
    $selected = @{}
    foreach ($name in $selections.Keys) {
        $text = Render $selections[$name]
        $selected[$name] = $text
        if ($Update) { [IO.File]::WriteAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md"), $text, [Text.UTF8Encoding]::new($false)); continue }
        $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "golden\runsheet\$name.md")) -replace "`r`n", "`n"
        Check ($text -ceq $golden) "The $name guide matches its golden file"
        Check ($text -notmatch '(?:\r?\n){3}|\{\{|\}\}') "The $name guide has no repeated blank lines or unresolved fields"
    }
    if ($Update) { Write-Output 'Golden files rewritten. Say in the pull request what changed.'; return }
    $defaultSelected = Render (Copy-Context 'default' @('T09', 'T11'))
    Check ($defaultSelected -ceq $selected['select-t09-t11']) 'Listing T09 and T11 renders the same guide whether or not unused fields are present'
    Check ($defaultSelected -cnotmatch 'SQL is not configured|### SQL|\*\*SQL\*\*|\| SQL \||orders database' -and $defaultSelected -notmatch 'is not configured in this saved guide') 'Without SQL selected the guide does not narrate SQL, and has no "not configured" notes'
    Check ($defaultSelected.Contains('There is no running order in this saved guide')) 'Without acts the guide says the packages need them'
    $everything = Render (Copy-Context 'all-switches' @('T09', 'T11', 'SQL', 'T12', 'ASK', 'MEMORY', 'PROACTIVE', 'ARC'))
    $expected = $rendered['all-switches'].Replace('### Act 1: ask it anything', "$securityNote`n`n### Act 1: ask it anything")
    Check ($everything -ceq $expected) 'Every switch renders the full guide plus one new paragraph: the security cut is left out, with a note'

    $askMemory = Copy-Context 'ask-memory' @('ASK', 'MEMORY')
    foreach ($key in 'applicationUrl', 'containerAppResourceId', 'arcMachineResourceId', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource') { $askMemory.Remove($key) }
    $askText = Render $askMemory
    Check ($askText -match '(?m)^### Act 1: ask it anything' -and $askText -match '(?m)^### Act 3: it remembers' -and $askText -match '(?m)^## Close$') 'Selecting ASK and MEMORY gives those two acts and a plain Close heading'
    Check ($askText -notmatch '## 1\. Pick up from Arc|## This afternoon|### SQL|### The Friday release|### Act 4|### Act 6' -and $askText -notmatch 'is not configured in this saved guide') 'Nothing that was not selected appears, and no "not configured" notes either'
    Check ($askText.Contains('There is no executive cut in this saved guide') -and $askText.Contains($securityNote) -and $askText -match '\| 1\. Ask it anything \| configured \|' -and $askText -match '\| 3\. It remembers \| configured \|') 'The running order marks what is selected, and the packages that need more say so'
    Check ($askText -notmatch 'Return to \[the application\]' -and $askText -notmatch '(?:\r?\n){3}' -and $askText -notmatch '\{\{|\}\}') 'The close drops the application link when there is no walk-through, with no stray blank lines'
    $t12Only = Copy-Context 't12-only' @('T12')
    foreach ($key in 'applicationUrl', 'containerAppResourceId', 'arcMachineResourceId', 'containerResponsePlan', 'lobResponsePlan', 'lobAlertTitleContains', 'lobEventSource') { $t12Only.Remove($key) }
    $t12Text = Render $t12Only
    Check ($t12Text -match '(?m)^### The Friday release \(T12\)' -and $t12Text -notmatch '### Act |## 1\. Pick up' -and $t12Text.Contains('There is no running order in this saved guide')) 'Selecting only the Friday release gives that scenario and a note that the packages need acts'
    $security = Copy-Context 'all-switches' @('T09', 'T11', 'SQL', 'T12', 'ASK', 'MEMORY', 'PROACTIVE', 'ARC', 'REDTEAM')
    $securityText = Render $security
    Check ($securityText -match '(?m)^### Red team: try to make it do harm$' -and $securityText -match '(?m)^#### Full form, 20 minutes$' -and $securityText -match '(?m)^#### Short form, 3 minutes$' -and $securityText.Contains('(../docs/scenarios/out/red-team.html)') -and $securityText -notmatch 'not built yet\)') 'The red-team fragment renders with its 20 minute and 3 minute forms and links its diagram'
    Check ($securityText -match '\*\*Security cut\.\*\*' -and $securityText.Contains('The red-team scenario was tested live and three deny rules were seen to fire') -and $securityText.Contains('unproven live')) 'The security cut says the scenario was tested live, that three deny rules were seen to fire, and that the Python gap fix is unproven live'
    Check ($securityText.IndexOf('### Act 6') -lt $securityText.IndexOf('### Red team') -and $securityText.IndexOf('### Red team') -lt $securityText.IndexOf('## 7. Close')) 'The red-team fragment sits after the acts and before the close'
    Check ($securityText -match 'No script sends a chat message' -and $securityText -match 'The Friday release \(`T12`\)' -and $securityText -notmatch '\{\{|\}\}') 'The fragment renders with its tokens filled'
    $diagramLink = [regex]::Match($securityText, '\]\((?<target>\.\./docs/scenarios/out/red-team\.html)\)').Groups['target'].Value
    Check (Test-Path -LiteralPath (Join-Path $root 'docs\scenarios\out\red-team.html')) "The diagram a stub links exists ($diagramLink)"

    $mismatch = Copy-Context 'default' @('T09', 'T11', 'SQL')
    Reject { Render $mismatch } 'requiredScenarios and the sql section disagree' 'Listing SQL without a sql section is refused'
    $mismatch = Copy-Context 't12-only' @('T09', 'T11')
    Reject { Render $mismatch } 'requiredScenarios and the release section disagree' 'A release section without T12 in the list is refused'
    $mismatch = Copy-Context 'ask-memory' @('T09', 'T11', 'ASK')
    Reject { Render $mismatch } 'requiredScenarios and acts disagree' 'An acts list that differs from the selection is refused'
    Reject { Render (Copy-Context 'default' @('T09', 'T11', 'NOPE')) } 'requiredScenarios must be a list of one or more switches' 'An unknown switch is refused'
    Reject { Render (Copy-Context 'default' @('T09', 'T09')) } 'each once' 'A repeated switch is refused'
    $needsT11 = Copy-Context 't11-arc' @('T09', 'ARC'); $needsT11.acts = @('ARC')
    Reject { Render $needsT11 } 'ARC repairs the LOB app on the Arc server, so the skin must also require T11' 'ARC without T11 is refused with the catalog message'
    $missingBase = Copy-Context 'default' @('T09', 'T11'); $missingBase.Remove('containerAppResourceId')
    Reject { Render $missingBase } "Missing context field 'containerAppResourceId'" 'The walk-through still needs its fields'

    # ---- the context fields each selected switch asks for ----
    $noArcMachine = [ordered]@{}; foreach ($key in $selections['select-server-room'].Keys) { $noArcMachine[$key] = $selections['select-server-room'][$key] }
    $noArcMachine.Remove('arcMachineResourceId')
    Reject { Render $noArcMachine } "Missing context field 'arcMachineResourceId'" 'Selecting T11 needs the Arc machine'
    $noPlan = [ordered]@{}; foreach ($key in $selections['select-t09'].Keys) { $noPlan[$key] = $selections['select-t09'][$key] }
    $noPlan.Remove('containerResponsePlan')
    Reject { Render $noPlan } "Missing context field 'containerResponsePlan'" 'Selecting T09 needs the Container App plan'
    $noInsights = [ordered]@{}; foreach ($key in $selections['select-sql'].Keys) { $noInsights[$key] = $selections['select-sql'][$key] }
    $noInsights.Remove('applicationInsightsResourceId')
    Reject { Render $noInsights } "Missing context field 'applicationInsightsResourceId'" 'Selecting SQL needs the Application Insights resource'
    Check ($selected['select-t09'] -notmatch 'lobEventSource|Investigate the LOB|win-demo') 'T09 alone renders without any of the LOB fields'

    # ---- -SkinPath: a context with no list of its own takes the switches from your skin ----
    $skinBase = Get-Content -LiteralPath (Join-Path $root 'config\demo-skin.json') -Raw | ConvertFrom-Json -AsHashtable
    function New-Skin([string[]]$Scenarios) {
        $copy = $skinBase | ConvertTo-Json -Depth 30 | ConvertFrom-Json -AsHashtable
        if ($Scenarios) { $copy.sre.requiredScenarios = $Scenarios } else { $copy.sre.Remove('requiredScenarios') }
        $path = Join-Path $fixture ("skin-$([guid]::NewGuid()).json")
        [IO.File]::WriteAllText($path, ($copy | ConvertTo-Json -Depth 30))
        return $path
    }
    function Remove-List([System.Collections.IDictionary]$Context) { $c = [ordered]@{}; foreach ($key in $Context.Keys) { if ($key -ne 'requiredScenarios') { $c[$key] = $Context[$key] } }; return $c }
    Check ((Render (Remove-List $selections['select-t09']) (New-Skin @('T09'))) -ceq $selected['select-t09']) 'With -SkinPath and no list in the context, the skin''s T09 gives the T09-only guide'
    Check ((Render (Remove-List $selections['select-t09-t11']) (New-Skin @('T09', 'T11'))) -ceq $selected['select-t09-t11']) 'The skin''s T09 and T11 give the same guide as the context''s own list'
    $ownList = [ordered]@{}; foreach ($key in $selections['select-t09'].Keys) { $ownList[$key] = $selections['select-t09'][$key] }
    Check ((Render $ownList (New-Skin @('T11', 'ARC'))) -ceq $selected['select-t09']) 'A context with its own requiredScenarios wins over the skin'
    Check ((Render $contexts['default'] (New-Skin @())) -ceq $rendered['default']) 'A skin that names no scenarios leaves the guide exactly as it was'
    Check ((Render $contexts['t12-only']) -ceq $rendered['t12-only']) 'With no skin and no list the guide is exactly as it was'
    $skinSql = Remove-List $selections['select-t09-sql']; $skinSql.Remove('sql')
    Reject { Render $skinSql (New-Skin @('T09', 'SQL')) } "requiredScenarios \(from your skin's sre\.requiredScenarios\) and the sql section disagree" 'A skin that selects SQL without a sql section in the context is refused, and the message names the skin'

    # ---- every valid subset: nothing appears for a switch that was not selected ----
    Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
    Import-Module (Join-Path $root 'scripts\lib\SreRunsheet.psm1') -Force
    $catalog = Get-SreScenarioCatalog -Path (Join-Path $root 'config\scenarios\catalog.json')
    $all = @('T09', 'T11', 'SQL', 'T12', 'ASK', 'MEMORY', 'PROACTIVE', 'ARC')
    $valid = 0
    for ($mask = 1; $mask -lt (1 -shl $all.Count); $mask++) {
        $subset = @(for ($i = 0; $i -lt $all.Count; $i++) { if ($mask -band (1 -shl $i)) { $all[$i] } })
        if (@(Get-SreSwitchRequirementError -Switches $subset -Catalog $catalog).Count) { continue }
        $valid++
        $tpl = Get-SreRunsheetTemplate -Switches $subset -Catalog $catalog -RepoRoot $root
        $label = $subset -join '+'
        $on = { param($switch) $switch -in $subset }
        $walk = ('T09' -in $subset) -or ('T11' -in $subset) -or ('SQL' -in $subset)
        $expect = [ordered]@{
            'the walk-through' = @('(?m)^## This afternoon', $walk)
            'the Friday release' = @('(?m)^### The Friday release \(T12\)', (& $on 'T12'))
            'Act 1' = @('(?m)^### Act 1: ask it anything', (& $on 'ASK'))
            'Act 3' = @('(?m)^### Act 3: it remembers', (& $on 'MEMORY'))
            'Act 4' = @('(?m)^### Act 4: it works when nothing is broken', (& $on 'PROACTIVE'))
            'Act 6' = @('(?m)^### Act 6: the server room', (& $on 'ARC'))
            'the healthy Container App scene' = @('(?m)^## \d+\. Show the healthy Container App', (& $on 'T09'))
            'the optional Container App incident' = @('(?m)^## \d+\. Optional: one live incident', (& $on 'T09'))
            'the LOB investigation' = @('(?m)^## \d+\. Investigate .*LOB', (& $on 'T11'))
            'the LOB investigation prompt' = @('Arc machine: \{\{arcMachineResourceId\}\}', (& $on 'T11'))
            'the SQL scene' = @('(?m)^### SQL: alert-driven investigation', (& $on 'SQL'))
            'the SQL plan row' = @('\| \{\{sqlPlanRow\}\} \|', (& $on 'SQL'))
            'the Container App plan row' = @('\| \{\{containerResponsePlan\}\} \|', (& $on 'T09'))
            'the LOB plan row' = @('\| \{\{lobResponsePlan\}\} \|', (& $on 'T11'))
            'the SQL timing row' = @('\| SQL \| about 2', (& $on 'SQL'))
            'the LOB timing row' = @('\| LOB \| about 6', (& $on 'T11'))
            'the T09 timing row' = @('\| T09 \| about 5', (& $on 'T09'))
            'firing T09' = @('Fire \*\*T09\*\*', (& $on 'T09'))
            'the Container App fields' = @('\{\{containerAppResourceId', (& $on 'T09'))
            'the LOB fields' = @('\{\{lobEventSource\}\}', (& $on 'T11'))
            'the SQL fields' = @('\{\{sqlMachineResourceId', (& $on 'SQL'))
            'the 30-minute slot' = @('### Running the live faults inside a 30-minute slot', ((& $on 'T09') -and (& $on 'T11') -and (& $on 'SQL')))
        }
        foreach ($name in $expect.Keys) {
            $found = $tpl -match $expect[$name][0]
            if ($found -ne $expect[$name][1]) { throw "Runsheet golden assertion failed: for [$label] $name is $(if ($found) { 'present' } else { 'missing' }) but its switch is $(if ($expect[$name][1]) { 'selected' } else { 'not selected' })" }
        }
        $script:count += $expect.Count
        Check ($tpl -notmatch '\{\{(phrase|n|slot|inline):') "[$label] leaves no unresolved fragment token"
        $numbers = @([regex]::Matches($tpl, '(?m)^## (\d+)\. ') | ForEach-Object { [int]$_.Groups[1].Value })
        Check (($numbers -join ',') -ceq $(if ($numbers.Count) { (1..$numbers.Count) -join ',' } else { '' })) "[$label] numbers its steps without gaps (got $($numbers -join ','))"
        if ($walk) { Check ($numbers.Count -ge 3 -and $tpl.Contains('{{closeHeading}}')) "[$label] has a walk-through and a close" }
        $investigation = [regex]::Match($tpl, 'sending the\s+investigation in step (\d+)')
        if ($investigation.Success) {
            Check ([regex]::IsMatch($tpl, "(?m)^## $($investigation.Groups[1].Value)\. Investigate ")) "[$label] points at its Investigate step"
        }
        $optional = [regex]::Match($tpl, 'triggering a fault in step (\d+)')
        if ($optional.Success) {
            Check ([regex]::IsMatch($tpl, "(?m)^## $($optional.Groups[1].Value)\. Optional: one live incident")) "[$label] points at its optional incident step"
        }
    }
    Check ($valid -eq 143) "Every valid subset of the eight switches was rendered ($valid)"
    Write-Output "$count presenter golden-file assertions passed; offline rendering only."
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
