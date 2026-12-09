Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'DemoSkin.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreScenarios.psm1')
Import-Module (Join-Path $PSScriptRoot 'SreActs.psm1')

# The scenario slot machinery. A slot is a scenario (or a Friday depth) that adds files instead of editing shared lists; the catalog
# registers it (Get-SreSlot in SreScenarios.psm1) and this module finds its files by convention. Nothing here calls Azure by itself.
# What a scenario adds, and what it must follow, is in docs/contributing.md, "Adding a scenario".
#
#   config/acts/<slot>/skills/*.md, agents/*.md, tasks/*.md   rendered like the PROACTIVE files and applied by the same read-first,
#                                                             back-up, read-back, never-replay stage (Invoke-SreActs)
#   config/acts/<slot>/instructions.txt                       appended to the Friday release handler's instructions
#   config/acts/<slot>/tool-policy.json                       ask and deny rules, merged into the T12 tool policy additively
#   scripts/lib/Sre<Pascal>.psm1                              optional hooks, found by name (see $script:Hooks)
#
# A slot's hooks are all optional. Each is looked up by name in the slot's module and called with only the parameters it declares.
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:Hooks = [ordered]@{
    ActsSettings = 'Get'        # tokens and flags for the slot's files in config/acts: @{ tokens = @{}; flags = @{} }
    TicketingSettings = 'Get'   # the slot's Bicep settings object; returning a hashtable (even empty) turns the slot's module on
    Plan = 'Get'                # read-only: what the slot's own Apply would write (Initialize-SreConfiguration.ps1 -Inspect)
    ResponsePlan = 'Get'        # response plans (incident filters) the slot adds to the desired configuration; the core reconcile writes and checks them
    Apply = 'Invoke'            # the slot's own agent writes, after the acts stage; follow the stage rules in docs/contributing.md
    ReadinessCheck = 'Get'      # readiness rows, from reads only
    PreRemove = 'Invoke'        # before Remove-TicketingWorkload.ps1 deletes the group (for example, take off a lock)
    KnownGrants = 'Get'         # the exact role assignments the slot's Bicep gives the SRE identity, so park, wake and readiness treat them as owned
}
# A slot may add rules that make the agent more careful, never fewer.
$script:PolicyKinds = @('ask', 'deny')

function Get-SreSlotModule {
    <#
    .SYNOPSIS
    Loads the slot's module (scripts/lib/Sre<Pascal>.psm1), or returns $null when the file is not there.
    #>
    param([Parameter(Mandatory)][object]$Slot, [string]$RepoRoot = $script:RepoRoot)
    $path = Join-Path $RepoRoot $Slot.Module
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    Import-Module -Name $path -Force -PassThru -DisableNameChecking
}

function Invoke-SreSlotHook {
    <#
    .SYNOPSIS
    Calls one hook of a slot if its module exports it, passing only the arguments the hook declares. Ran is $false when there is no such hook.
    #>
    param(
        [Parameter(Mandatory)][object]$Slot, [Parameter(Mandatory)][ValidateScript({ $_ -in $script:Hooks.Keys })][string]$Hook,
        [hashtable]$Arguments = @{}, [string]$RepoRoot = $script:RepoRoot
    )
    $module = Get-SreSlotModule -Slot $Slot -RepoRoot $RepoRoot
    $name = "$($script:Hooks[$Hook])-Sre$($Slot.Pascal)$Hook"
    $command = if ($module) { $module.ExportedCommands[$name] } else { $null }
    if (-not $command) { return [pscustomobject]@{ Ran = $false; Result = $null } }
    $splat = @{}
    foreach ($key in $Arguments.Keys) { if ($command.Parameters.ContainsKey($key)) { $splat[$key] = $Arguments[$key] } }
    [pscustomobject]@{ Ran = $true; Result = (& $command @splat) }
}

function Test-SreSlotPolicyFragment {
    # Throws unless the fragment only adds ask and deny rules, each a plain non-empty string. The one other key, narrow, lets a slot replace a broad deny
    # rule that another slot added with specific ones when both slots are on; each replacement must stay inside the rule's own command prefix.
    param([Parameter(Mandatory)][string]$SlotId, [Parameter(Mandatory)][Collections.IDictionary]$Fragment)
    foreach ($key in $Fragment.Keys) {
        if ($key -eq '_comment') { continue }
        if ($key -ceq 'narrow') {
            foreach ($entry in @($Fragment[$key])) {
                $rule = if ($entry -is [Collections.IDictionary] -and $entry.Contains('rule')) { $entry['rule'] } else { $null }
                $to = @(if ($entry -is [Collections.IDictionary] -and $entry.Contains('to')) { $entry['to'] })
                if ($rule -isnot [string] -or $rule -cnotmatch '^[^*]+\*\)$' -or -not $to.Count) { throw "config/acts/$SlotId/tool-policy.json: every 'narrow' entry needs a 'rule' that ends in a single trailing * and a non-empty 'to' list." }
                $prefix = $rule.Substring(0, $rule.Length - 2)
                foreach ($replacement in $to) {
                    if ($replacement -isnot [string] -or -not $replacement.StartsWith($prefix, [StringComparison]::Ordinal) -or $replacement -ceq $rule) { throw "config/acts/$SlotId/tool-policy.json: 'narrow' may only replace '$rule' with rules that start with '$prefix' and are more specific." }
                }
            }
            continue
        }
        if ($key -notin $script:PolicyKinds) {
            throw "config/acts/$SlotId/tool-policy.json has '$key'. A slot may only add 'ask' and 'deny' rules; the allow list stays in config/t12/tool-policy.json, and nothing is ever removed."
        }
        foreach ($rule in @($Fragment[$key])) {
            if ($rule -isnot [string] -or [string]::IsNullOrWhiteSpace($rule)) { throw "config/acts/$SlotId/tool-policy.json: every '$key' rule must be a non-empty string." }
        }
    }
}

function Get-SreSlotConfiguration {
    <#
    .SYNOPSIS
    Everything the skin's active slots put on the agent, rendered from config/acts/<slot>/ and each slot's ActsSettings hook: skills, agents,
    scheduled tasks, handler instructions and tool-policy rules. $null when the skin turns no slot on. Renders only; calls no Azure.
    #>
    param(
        [Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ReleaseHandlerName, [string]$RepoRoot = $script:RepoRoot
    )
    $slots = @(Get-SreSkinSlot -Skin $Skin)
    if (-not $slots.Count) { return $null }
    $baseSettings = Get-SreActsSettings -Skin $Skin -SubscriptionId $SubscriptionId
    $skills = [Collections.Generic.List[object]]::new()
    $agents = [Collections.Generic.List[object]]::new()
    $tasks = [Collections.Generic.List[object]]::new()
    $instructions = [ordered]@{}
    $policy = @{ ask = [Collections.Generic.List[string]]::new(); deny = [Collections.Generic.List[string]]::new() }
    $narrowings = [Collections.Generic.List[object]]::new()
    foreach ($slot in $slots) {
        $settings = @{ tokens = @{} + $baseSettings.tokens; flags = @{} + $baseSettings.flags }
        $extra = Invoke-SreSlotHook -Slot $slot -Hook ActsSettings -Arguments @{ Skin = $Skin; SubscriptionId = $SubscriptionId } -RepoRoot $RepoRoot
        if ($extra.Ran -and $extra.Result -is [Collections.IDictionary]) {
            if ($extra.Result.Contains('tokens')) { foreach ($key in $extra.Result.tokens.Keys) { $settings.tokens[$key] = [string]$extra.Result.tokens[$key] } }
            if ($extra.Result.Contains('flags')) { foreach ($key in $extra.Result.flags.Keys) { $settings.flags[$key] = [bool]$extra.Result.flags[$key] } }
        }
        $folder = Join-Path $RepoRoot ($slot.Acts)
        $names = { param([string]$Kind) @(if (Test-Path -LiteralPath (Join-Path $folder $Kind) -PathType Container) { Get-ChildItem -LiteralPath (Join-Path $folder $Kind) -Filter '*.md' -File | Sort-Object Name | ForEach-Object { $_.BaseName } }) }
        foreach ($name in (& $names 'skills')) { $skills.Add((Get-SreActsSkill -Folder $slot.Id -Name $name -Settings $settings)) }
        $slotAgents = @(foreach ($name in (& $names 'agents')) { Get-SreActsAgent -Folder $slot.Id -Name $name -Settings $settings })
        foreach ($agent in $slotAgents) { $agents.Add($agent) }
        foreach ($name in (& $names 'tasks')) {
            $task = Get-SreActsTask -Folder $slot.Id -Name $name -Settings $settings
            if ($task.agent -notin (@($slotAgents | ForEach-Object { $_.name }) + $ReleaseHandlerName)) {
                throw "Task $name of slot $($slot.Id) names an agent ($($task.agent)) that is neither one of the slot's own agents nor the Friday release handler ($ReleaseHandlerName)."
            }
            $tasks.Add($task)
        }
        if (Test-Path -LiteralPath (Join-Path $folder 'instructions.txt') -PathType Leaf) {
            $instructions[$slot.Id] = (Read-SreActsText -RelativePath "$($slot.Id)/instructions.txt" -Settings $settings).TrimEnd()
        }
        if (Test-Path -LiteralPath (Join-Path $folder 'tool-policy.json') -PathType Leaf) {
            $fragment = (Read-SreActsText -RelativePath "$($slot.Id)/tool-policy.json" -Settings $settings) | ConvertFrom-Json -AsHashtable
            Test-SreSlotPolicyFragment -SlotId $slot.Id -Fragment $fragment
            foreach ($kind in $script:PolicyKinds) { foreach ($rule in @($fragment[$kind])) { if ($rule -notin $policy[$kind]) { $policy[$kind].Add([string]$rule) } } }
            foreach ($entry in @($fragment['narrow'] | Where-Object { $_ })) { $narrowings.Add($entry) }
        }
    }
    # Applied after every slot has added its rules, so the result does not depend on the order of the slots. It only touches deny rules slots added.
    foreach ($entry in $narrowings) {
        if ([string]$entry.rule -notin $policy.deny) { continue }
        $null = $policy.deny.Remove([string]$entry.rule)
        foreach ($replacement in @($entry.to)) { if ($replacement -notin $policy.deny) { $policy.deny.Add([string]$replacement) } }
    }
    foreach ($group in @(@{ Kind = 'skill'; Items = $skills }, @{ Kind = 'agent'; Items = $agents }, @{ Kind = 'task'; Items = $tasks })) {
        $duplicate = @($group.Items | Group-Object { $_.name } | Where-Object Count -GT 1 | ForEach-Object { $_.Name })
        if ($duplicate.Count) { throw "Slot files define the $($group.Kind) name(s) $($duplicate -join ', ') more than once. Each name must be unique across the modules and slots you turn on." }
    }
    [ordered]@{
        slots = @($slots | ForEach-Object { $_.Id })
        skills = @($skills.ToArray()); agents = @($agents.ToArray()); tasks = @($tasks.ToArray())
        instructions = $instructions
        policy = [ordered]@{ ask = @($policy.ask.ToArray()); deny = @($policy.deny.ToArray()) }
    }
}

function Merge-SreSlotConfiguration {
    <#
    .SYNOPSIS
    Adds the slots' skills, agents and tasks to the acts section of the desired configuration (creating it when no act module is on), their
    instructions to the Friday release handler and their ask and deny rules to its tool policy. Returns the acts section. Adds, never removes.
    #>
    param([AllowNull()][Collections.IDictionary]$Acts, [Parameter(Mandatory)][Collections.IDictionary]$Release, [Parameter(Mandatory)][Collections.IDictionary]$Slots)
    foreach ($group in 'skills', 'agents', 'tasks') {
        $mine = @($(if ($Acts) { $Acts[$group] }) | Where-Object { $_ } | ForEach-Object { $_.name })
        $clash = @($Slots[$group] | Where-Object { $_.name -in $mine } | ForEach-Object { $_.name })
        if ($clash.Count) { throw "A slot defines the $group name(s) $($clash -join ', '), which an act module already defines." }
    }
    if (-not $Acts) { $Acts = [ordered]@{ modules = @(); skills = @(); agents = @(); tasks = @(); seed = $null; arc = $null } }
    $Acts.modules = @($Acts.modules) + @($Slots.slots)
    foreach ($group in 'skills', 'agents', 'tasks') { $Acts[$group] = @($Acts[$group]) + @($Slots[$group]) }
    if ($Slots.instructions.Count) {
        $properties = $Release.handler.properties
        $properties.instructions = ([string]$properties.instructions).TrimEnd() + "`n`n" + (@($Slots.instructions.Values) -join "`n`n") + "`n"
    }
    foreach ($kind in $script:PolicyKinds) {
        $merged = @($Release.policy[$kind])
        foreach ($rule in @($Slots.policy[$kind])) { if ($rule -notin $merged) { $merged += $rule } }
        $Release.policy[$kind] = $merged
    }
    return $Acts
}

function Get-SreSlotDeploymentParameter {
    <#
    .SYNOPSIS
    The infra/ticketing/main.bicep parameters for the skin's active slots: deploy<Pascal> (true) and <camel>Settings (the hook's object) for each
    slot whose TicketingSettings hook returns a hashtable. A slot with no hook adds nothing, so its placeholder module is not deployed.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [string]$RepoRoot = $script:RepoRoot)
    $parameters = [ordered]@{}
    foreach ($slot in @(Get-SreSkinSlot -Skin $Skin)) {
        $hook = Invoke-SreSlotHook -Slot $slot -Hook TicketingSettings -Arguments @{ Skin = $Skin; SubscriptionId = $SubscriptionId } -RepoRoot $RepoRoot
        if (-not $hook.Ran -or $null -eq $hook.Result) { continue }
        if ($hook.Result -isnot [Collections.IDictionary]) { throw "$($slot.Module): the TicketingSettings hook must return a hashtable." }
        $parameters[$slot.DeployParameter] = $true
        $parameters[$slot.SettingsParameter] = $hook.Result
    }
    return $parameters
}

function Get-SreSlotResponsePlan {
    <#
    .SYNOPSIS
    The response plans (incident filters) the skin's active slots add, from each slot's ResponsePlan hook. They join the desired configuration, so the
    core reconcile writes them with its backup and read-back, and the routing-conflict check treats them as owned. Each plan is a hashtable shaped like
    the T12 plan: scenario, name, type, tags and properties. Without a hook a slot adds none.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$ReleaseHandlerName, [string]$RepoRoot = $script:RepoRoot)
    foreach ($slot in @(Get-SreSkinSlot -Skin $Skin)) {
        $hook = Invoke-SreSlotHook -Slot $slot -Hook ResponsePlan -Arguments @{ Skin = $Skin; SubscriptionId = $SubscriptionId; HandlerName = $ReleaseHandlerName } -RepoRoot $RepoRoot
        if (-not $hook.Ran) { continue }
        foreach ($plan in @($hook.Result | Where-Object { $null -ne $_ })) {
            if ($plan -isnot [Collections.IDictionary] -or -not $plan.Contains('name') -or -not $plan.Contains('properties') -or $plan.properties.agentMode -cne 'Review') {
                throw "$($slot.Module): every response plan needs a name and properties, and runs in Review mode."
            }
            $plan
        }
    }
}

function Get-SreSlotKnownGrant {
    <#
    .SYNOPSIS
    The grants the skin's active slots give the SRE identity on purpose, from each slot's KnownGrants hook: objects with scope, roleId and purpose.
    Deploy-SreAgent.ps1 refuses a retained identity that holds a grant it does not know, and park and readiness report one as drift, so a slot that
    adds a grant must list it here. Without a hook a slot adds none.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [string]$RepoRoot = $script:RepoRoot)
    foreach ($slot in @(Get-SreSkinSlot -Skin $Skin)) {
        $hook = Invoke-SreSlotHook -Slot $slot -Hook KnownGrants -Arguments @{ Skin = $Skin; SubscriptionId = $SubscriptionId } -RepoRoot $RepoRoot
        if (-not $hook.Ran) { continue }
        foreach ($grant in @($hook.Result | Where-Object { $null -ne $_ })) {
            if (-not ($grant.PSObject.Properties['scope'] -and $grant.PSObject.Properties['roleId'] -and $grant.scope -and $grant.roleId)) {
                throw "$($slot.Module): every known grant needs a scope and a roleId."
            }
            $grant
        }
    }
}

function Get-SreSlotReadinessCheck {
    <#
    .SYNOPSIS
    The readiness rows of the skin's active slots, from each slot's ReadinessCheck hook. Every row needs the keys of the shared report and an id that
    starts with the slot's prefix (the switch, or T12-<DEPTH>), so rows from different scenarios never collide. A malformed row becomes a failing one.
    #>
    param([Parameter(Mandatory)][object]$Skin, [Parameter(Mandatory)][string]$SubscriptionId, [AllowNull()][Collections.IDictionary]$DataContext, [string]$RepoRoot = $script:RepoRoot)
    $keys = 'id', 'resourceId', 'status', 'expected', 'observed', 'message', 'required'
    foreach ($slot in @(Get-SreSkinSlot -Skin $Skin)) {
        $prefix = if ($slot.Depth) { "T12-$($slot.Depth.ToUpperInvariant())" } else { $slot.Switch }
        $hook = Invoke-SreSlotHook -Slot $slot -Hook ReadinessCheck -Arguments @{ Skin = $Skin; SubscriptionId = $SubscriptionId; DataContext = $DataContext } -RepoRoot $RepoRoot
        if (-not $hook.Ran) { continue }
        foreach ($row in @($hook.Result | Where-Object { $null -ne $_ })) {
            $missing = @($keys | Where-Object { -not ($row -is [Collections.IDictionary] -and $row.Contains($_)) })
            if ($missing.Count -or [string]$row.id -cnotlike "$prefix-*" -or $row.status -cnotin 'pass', 'fail', 'pending', 'skipped') {
                @{
                    id = "$prefix-readiness-shape"; resourceId = ''; required = $true; status = 'fail'; expected = "Rows with $($keys -join ', '), an id starting $prefix-, and a status of pass, fail, pending or skipped"
                    observed = $row; message = "The $($slot.Module) readiness hook returned a row the report cannot use."
                }
            } else { $row }
        }
    }
}

function Get-SreSlotPlan {
    <#
    .SYNOPSIS
    What each active slot's own Apply would write, from its Plan hook (read-only), for Initialize-SreConfiguration.ps1 -Inspect.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][Collections.IDictionary]$Desired, [string]$RepoRoot = $script:RepoRoot)
    $plans = [ordered]@{}
    foreach ($slot in @(Get-SreSlot | Where-Object { $_.Id -in @($Desired['slots']) })) {
        $hook = Invoke-SreSlotHook -Slot $slot -Hook Plan -Arguments @{ Context = $Context; Desired = $Desired } -RepoRoot $RepoRoot
        if ($hook.Ran) { $plans[$slot.Id] = $hook.Result }
    }
    return $plans
}

function Invoke-SreSlotStage {
    <#
    .SYNOPSIS
    Runs each active slot's own Apply hook, in catalog order, after the acts stage and before the repository stage. Each hook gets the data-plane
    context, the desired configuration, a backup path to pass to Write-SreSlotBackup and -WhatIf (true with -Preview). A hook that throws stops the stage; nothing is retried.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Context, [Parameter(Mandatory)][Collections.IDictionary]$Desired, [Parameter(Mandatory)][string]$BackupPath, [switch]$Preview, [string]$RepoRoot = $script:RepoRoot)
    $results = [ordered]@{}
    foreach ($slot in @(Get-SreSlot | Where-Object { $_.Id -in @($Desired['slots']) })) {
        $hook = Invoke-SreSlotHook -Slot $slot -Hook Apply -Arguments @{ Context = $Context; Desired = $Desired; BackupPath = $BackupPath; WhatIf = [bool]$Preview } -RepoRoot $RepoRoot
        if ($hook.Ran) { $results[$slot.Id] = $hook.Result }
    }
    return $results
}

function Write-SreSlotBackup {
    <#
    .SYNOPSIS
    Writes what a slot read before it changes anything, to "<BackupPath>.<slot>.json" outside the repository. Never overwrites a file.
    #>
    param([Parameter(Mandatory)][string]$BackupPath, [Parameter(Mandatory)][string]$SlotId, [Parameter(Mandatory)][AllowNull()][object]$Observed, [string]$RepoRoot = $script:RepoRoot)
    $fullPath = [IO.Path]::GetFullPath("$BackupPath.$SlotId.json")
    $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($fullPath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'Backups contain runtime configuration; choose a path outside the repository.' }
    if (-not (Test-Path -LiteralPath (Split-Path $fullPath -Parent) -PathType Container)) { throw 'Backup parent directory must already exist.' }
    $stream = [IO.File]::Open($fullPath, [IO.FileMode]::CreateNew)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Observed | ConvertTo-Json -Depth 30))
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { $stream.Dispose() }
    return $fullPath
}

Export-ModuleMember -Function Get-SreSlotModule, Invoke-SreSlotHook, Get-SreSlotConfiguration, Merge-SreSlotConfiguration, Get-SreSlotDeploymentParameter,
Get-SreSlotResponsePlan, Get-SreSlotKnownGrant, Get-SreSlotReadinessCheck, Get-SreSlotPlan, Invoke-SreSlotStage, Write-SreSlotBackup
