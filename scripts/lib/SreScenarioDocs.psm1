Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreScenarios.psm1')

# Renders the parts of the docs that come from the scenario catalog: the demo tables in README.md and docs/README.md, the per-scenario status
# lines in docs/status-and-evidence.md (once that page carries the markers) and the whole of docs/choosing-a-demo.md.
# scripts/Update-ScenarioDocs.ps1 writes them; tests/Test-ScenarioDocs.ps1 checks the repo is up to date.

function ConvertTo-SreTableCell {
    param([AllowNull()][string]$Text)
    if (-not $Text) { return '' }
    return ($Text -replace '\|', '&#124;' -replace '\r?\n', ' ').Trim()
}

function Get-SreHeadingSlug {
    # How GitHub and markdownlint turn a heading into an anchor.
    param([Parameter(Mandatory)][string]$Heading)
    return (($Heading.ToLowerInvariant() -replace '[^a-z0-9 _-]', '') -replace ' ', '-')
}

function Get-SreScenarioLink {
    <#
    .SYNOPSIS
    Markdown for a scenario's page and diagram. -Prefix is the path from the file that holds the link to the repo root ('' from the root, '../' from docs).
    #>
    param([Parameter(Mandatory)][object]$Scenario, [string]$DocsRelativeTo = 'root')
    $doc = Get-SreScenarioDocPath -Scenario $Scenario
    $diagram = if ($DocsRelativeTo -eq 'root') { "docs/scenarios/out/$($Scenario.id).html" } else { "scenarios/out/$($Scenario.id).html" }
    $page = if ($doc) {
        $target = if ($DocsRelativeTo -eq 'root') { $doc } else { $doc -replace '^docs/', '' }
        "[Page]($target)"
    } else { 'Page not written yet' }
    [pscustomobject]@{ Page = $page; Diagram = "[Diagram]($diagram)" }
}

function Get-SreSwitchText {
    param([Parameter(Mandatory)][object]$Scenario)
    return (@($Scenario.switches | ForEach-Object { '`' + $_ + '`' }) -join ', ')
}

function Get-SreScenarioNeedsSentence {
    param([Parameter(Mandatory)][object]$Scenario, [object]$Catalog = (Get-SreScenarioCatalog))
    $text = Get-SreScenarioNeedsText -Scenario $Scenario -Catalog $Catalog
    return $text.Substring(0, 1).ToUpperInvariant() + $text.Substring(1)
}

function Get-SreEvidenceCell {
    param([Parameter(Mandatory)][object]$Scenario, [object]$Catalog = (Get-SreScenarioCatalog))
    $label = Get-SreEvidenceLabel -Evidence $Scenario.status.evidence -Catalog $Catalog
    if ($Scenario.status.preview -or @($Scenario.needs['previewFeatures']).Count) { $label += ' (preview feature)' }
    return $label
}

function Get-SrePickYourDemoTable {
    param([object]$Catalog = (Get-SreScenarioCatalog))
    $rows = [Collections.Generic.List[string]]::new()
    $rows.Add('| Demo | What happens | Needs | Evidence | Page |')
    $rows.Add('| --- | --- | --- | --- | --- |')
    foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        $links = Get-SreScenarioLink -Scenario $s
        $page = if ($s.status.evidence -eq 'not-built' -or $links.Page -eq 'Page not written yet') { "$($links.Page). $($links.Diagram)" } else { "$($links.Page), $($links.Diagram)" }
        $rows.Add("| **$(ConvertTo-SreTableCell $s.name)** ($(Get-SreSwitchText $s)) | $(ConvertTo-SreTableCell $s.pitch) | $(ConvertTo-SreTableCell (Get-SreScenarioNeedsSentence -Scenario $s -Catalog $Catalog)) | $(Get-SreEvidenceCell -Scenario $s -Catalog $Catalog) | $page |")
    }
    return ($rows -join "`n")
}

function Get-SreDocsDemosTable {
    param([object]$Catalog = (Get-SreScenarioCatalog))
    $rows = [Collections.Generic.List[string]]::new()
    $rows.Add('| Demo | Switches | What the audience sees | Evidence | Page |')
    $rows.Add('| --- | --- | --- | --- | --- |')
    foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        $links = Get-SreScenarioLink -Scenario $s -DocsRelativeTo 'docs'
        $page = if ($links.Page -eq 'Page not written yet') { "$($links.Page). $($links.Diagram)" } else { "$($links.Page), $($links.Diagram)" }
        $rows.Add("| **$(ConvertTo-SreTableCell $s.name)** | $(Get-SreSwitchText $s) | $(ConvertTo-SreTableCell $s.pitch) | $(Get-SreEvidenceCell -Scenario $s -Catalog $Catalog) | $page |")
    }
    return ($rows -join "`n")
}

function Get-SreStatusTable {
    <#
    .SYNOPSIS
    One line per scenario with the catalog's status text and last live run, for the markers in docs/status-and-evidence.md.
    #>
    param([object]$Catalog = (Get-SreScenarioCatalog))
    $rows = [Collections.Generic.List[string]]::new()
    $rows.Add('| Scenario | Evidence | Last run live | What the catalog says |')
    $rows.Add('| --- | --- | --- | --- |')
    foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        $last = if ($s.status['lastRunLive']) { $s.status.lastRunLive } else { 'Not run' }
        $rows.Add("| **$(ConvertTo-SreTableCell $s.name)** ($(Get-SreSwitchText $s)) | $(Get-SreEvidenceCell -Scenario $s -Catalog $Catalog) | $(ConvertTo-SreTableCell $last) | $(ConvertTo-SreTableCell $s.status.summary) |")
    }
    return ($rows -join "`n")
}

function Get-SreChoosingADemoPage {
    param([object]$Catalog = (Get-SreScenarioCatalog))
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# Choosing a demo')
    $lines.Add('')
    $lines.Add('<!-- Generated by scripts/Update-ScenarioDocs.ps1 from config/scenarios/catalog.json. Edit the catalog (config/scenarios/src), not this page. -->')
    $lines.Add('')
    $lines.Add('Not sure which demo to build? Tell your AI tool about your customer and it will recommend one to three, using the questions below. You can also run `.\scripts\Select-SreScenarios.ps1 -List` yourself, or open the [interactive diagrams](scenarios/out/index.html) and use "Help me choose".')
    $lines.Add('')
    $lines.Add("Every scenario needs the Arc estate today. Each says whether its target design could run without it; see [the stand-alone base](standalone-base.md). The catalog was last checked on $($Catalog.asOf).")
    $lines.Add('')
    $lines.Add('| Scenario | In one line | Evidence |')
    $lines.Add('| --- | --- | --- |')
    foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        $lines.Add("| [$(ConvertTo-SreTableCell $s.name)](#$(Get-SreHeadingSlug $s.name)) | $(ConvertTo-SreTableCell $s.pitch) | $(Get-SreEvidenceCell -Scenario $s -Catalog $Catalog) |")
    }
    foreach ($s in ($Catalog.scenarios | Sort-Object { [int]$_.order })) {
        $links = Get-SreScenarioLink -Scenario $s -DocsRelativeTo 'docs'
        $lines.Add('')
        $lines.Add("## $($s.name)")
        $lines.Add('')
        $lines.Add($s.pitch)
        $lines.Add('')
        $lines.Add("- **Switches:** $(Get-SreSwitchText $s)")
        $level = @($Catalog.evidenceLevels | Where-Object { $_.id -eq $s.status.evidence })[0]
        $lines.Add("- **Evidence:** $(Get-SreEvidenceCell -Scenario $s -Catalog $Catalog). $($level.meaning) What has and hasn't run is in [status and evidence](status-and-evidence.md).")
        $lines.Add("- **Needs:** $(Get-SreScenarioNeedsSentence -Scenario $s -Catalog $Catalog)")
        $arc = if ($s.needs.arc.today) { 'needs the Arc estate today' } else { 'does not need the Arc estate' }
        $arcTarget = if ($s.needs.arc.target) { 'the target design keeps it' } else { 'the target design can run it on a small stand-alone base' }
        $lines.Add("- **Arc estate:** $arc; $arcTarget.")
        $lines.Add("- **Time:** build: $(Get-SreFirstSentence $s.run.buildTime) Run: $(Get-SreFirstSentence $s.run.runTime)")
        $lines.Add("- **Approve clicks:** $($s.run.approveClicks)")
        $lines.Add("- **Page:** $($links.Page). $($links.Diagram).")
        $lines.Add('')
        $lines.Add('Fits when:')
        $lines.Add('')
        foreach ($item in $s.fit.goodWhen) { $lines.Add("- $item") }
        $lines.Add('')
        $lines.Add('Poor fit when:')
        $lines.Add('')
        foreach ($item in $s.fit.poorWhen) { $lines.Add("- $item") }
        $lines.Add('')
        $lines.Add('Ask the customer:')
        $lines.Add('')
        foreach ($item in $s.fit.questions) { $lines.Add("- $item") }
    }
    return (($lines -join "`n") + "`n")
}

function Get-SreMarkedBlock {
    param([Parameter(Mandatory)][string]$Name)
    @{
        Start = "<!-- scenarios:${Name}:start (generated by scripts/Update-ScenarioDocs.ps1 from the scenario catalog; edit the catalog, not this block) -->"
        End = "<!-- scenarios:${Name}:end -->"
        Pattern = "(?s)<!-- scenarios:$([regex]::Escape($Name)):start[^>]*-->\n(?:.*?\n)?<!-- scenarios:$([regex]::Escape($Name)):end -->"
    }
}

function Get-SreTextWithBlock {
    <#
    .SYNOPSIS
    Replaces what sits between a block's markers. Returns the new text, or $null when the markers are not in the text.
    Text uses LF line endings.
    #>
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Body)
    $marker = Get-SreMarkedBlock -Name $Name
    if (-not [regex]::IsMatch($Text, $marker.Pattern)) { return $null }
    $replacement = $marker.Start + "`n" + $Body + "`n" + $marker.End
    return [regex]::Replace($Text, $marker.Pattern, { param($m) $replacement }, 1)
}

Export-ModuleMember -Function ConvertTo-SreTableCell, Get-SrePickYourDemoTable, Get-SreDocsDemosTable, Get-SreStatusTable, Get-SreChoosingADemoPage, Get-SreMarkedBlock, Get-SreTextWithBlock
