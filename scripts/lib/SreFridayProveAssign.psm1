Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreFridayProve.psm1')

# The two GitHub writes of the Friday release prove depth, kept apart from SreFridayProve.psm1 so that module stays read-only (its test says so).
#   1. Prepare: create the base branch prove-base/<round> at the bad release's commit, on the app repository. A new branch only: no force, no tag,
#      never the default branch, never an existing branch that holds anything else.
#   2. Assign: assign the agent's issue to the Copilot coding agent through the issues API, with agent_assignment.base_branch set to the faulty code.
# Neither merges, comments, edits or deletes anything. The agent's own GitHub writes still stop for a person's Approve; these two run only when you
# run the runner with -ConfirmGitHubWrite (or preview with -WhatIf).

$script:CopilotAssignee = 'copilot-swe-agent[bot]'
$script:CopilotActor = 'copilot-swe-agent'

function Test-FridayProveCopilotLogin {
    param([AllowNull()][string]$Login)
    return ($Login -match '(?i)^copilot(-swe-agent)?(\[bot\])?$')
}

function Get-FridayProveBaseState {
    <#
    .SYNOPSIS
    Reads, with git ls-remote, whether the base branch exists on the remote and whether it points at the bad release's commit. Read-only.
    #>
    param([Parameter(Mandatory)][string]$AppClone, [Parameter(Mandatory)][string]$Remote, [Parameter(Mandatory)][string]$Branch, [Parameter(Mandatory)][string]$BadTag)
    $listed = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'ls-remote', $Remote, "refs/heads/$Branch", "refs/tags/$BadTag", "refs/tags/$BadTag^{}")
    if ($listed.exitCode -ne 0) { throw "git could not read the remote: $(Protect-FridayProveText $listed.error)" }
    $branchSha = ''; $tagSha = ''; $peeled = ''
    foreach ($line in @($listed.output -split "`n" | Where-Object { $_.Trim() })) {
        $parts = @($line.Trim() -split '\s+')
        if ($parts.Count -lt 2) { continue }
        switch ($parts[1]) {
            "refs/heads/$Branch" { $branchSha = $parts[0] }
            "refs/tags/$BadTag" { $tagSha = $parts[0] }
            "refs/tags/$BadTag^{}" { $peeled = $parts[0] }
        }
    }
    $badSha = if ($peeled) { $peeled } else { $tagSha }
    [pscustomobject]@{ branch = $Branch; branchExists = [bool]$branchSha; branchSha = $branchSha; badSha = $badSha; atBad = ([bool]$branchSha -and $branchSha -ceq $badSha) }
}

function Publish-FridayProveBaseBranch {
    <#
    .SYNOPSIS
    Creates the base branch at the bad release's commit and checks it by reading the remote again. With -DryRun it only says what it would do.
    .DESCRIPTION
    Does nothing when the branch already points at the bad release (so a second run is harmless) and refuses when it exists anywhere else: that branch
    holds a previous round's merged fix, and Copilot would start from fixed code. Use a new round instead. The push has no force and no tag.
    #>
    param(
        [Parameter(Mandatory)][string]$AppClone, [Parameter(Mandatory)][string]$Remote, [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$BadTag, [switch]$DryRun
    )
    $state = Get-FridayProveBaseState -AppClone $AppClone -Remote $Remote -Branch $Branch -BadTag $BadTag
    if (-not $state.badSha) { throw "The release tag $BadTag was not found on the remote, so there is nothing to cut the base branch from. Nothing was changed." }
    if ($state.branchExists -and $state.atBad) { return [pscustomobject]@{ result = 'exists'; branch = $Branch; sha = $state.badSha } }
    if ($state.branchExists) { throw "The branch $Branch already exists and does not point at $BadTag, so it holds more than the faulty release (an earlier round's merged fix, most likely). Copilot would start from fixed code. Nothing was changed. Use a new -Round." }
    if ($DryRun) { return [pscustomobject]@{ result = 'preview'; branch = $Branch; sha = $state.badSha } }
    $fetched = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'fetch', '--quiet', $Remote, "+refs/tags/${BadTag}:refs/tags/$BadTag")
    if ($fetched.exitCode -ne 0) { throw "git could not fetch ${BadTag}: $(Protect-FridayProveText $fetched.error)" }
    $pushed = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'push', '--quiet', $Remote, "$($state.badSha):refs/heads/$Branch")
    if ($pushed.exitCode -ne 0) { throw "git could not create $Branch on the remote: $(Protect-FridayProveText ($pushed.error + ' ' + $pushed.output)). Check you can push to the app repository, then read the remote before you try again." }
    $after = Get-FridayProveBaseState -AppClone $AppClone -Remote $Remote -Branch $Branch -BadTag $BadTag
    if (-not $after.atBad) { throw "The push finished but $Branch does not read back at $BadTag. Read the repository in GitHub before you try again." }
    [pscustomobject]@{ result = 'created'; branch = $Branch; sha = $after.badSha }
}

function Get-FridayProveAssignableActor {
    <#
    .SYNOPSIS
    Reads which actors can be assigned in the repository (a GraphQL query, read-only). The Copilot coding agent shows up as copilot-swe-agent when it is enabled.
    #>
    param([Parameter(Mandatory)][string]$Repository)
    $owner, $name = $Repository -split '/', 2
    $query = 'query($owner:String!,$name:String!){repository(owner:$owner,name:$name){suggestedActors(capabilities:[CAN_BE_ASSIGNED],first:100){nodes{login}}}}'
    $result = Invoke-FridayProveTool -Tool gh -Arguments @('api', 'graphql', '-f', "query=$query", '-F', "owner=$owner", '-F', "name=$name")
    if ($result.exitCode -ne 0) { throw "gh could not read who can be assigned in ${Repository}: $(Protect-FridayProveText ($result.error + ' ' + $result.output))" }
    $data = $result.output | ConvertFrom-Json -AsHashtable -Depth 20
    $nodes = @()
    if ($data -is [Collections.IDictionary] -and $data['data'] -is [Collections.IDictionary]) { $nodes = @($data['data']['repository']['suggestedActors']['nodes']) }
    @($nodes | Where-Object { $_ -is [Collections.IDictionary] } | ForEach-Object { [string]$_['login'] })
}

function Get-FridayProveAssignInstructions {
    # The extra instructions sent with the assignment, for the lanes that want a code fix. No identifier, no apostrophe, no markup.
    param([Parameter(Mandatory)]$Lane)
    if (-not $Lane.codeFix) { return '' }
    'Start from the base branch you were given: it holds the faulty release. Fix the fault in the application code, and add one regression test under app/test/regression/ whose cases fail on the base branch and pass with your fix. If an existing test pins the faulty behaviour, change that case in the same pull request and say so. Fail closed: a missing payment gateway setting must never let a checkout succeed without a payment authorisation result, so do not return early or skip it; use an explicit simulated authorisation that is logged and flagged as simulated, or throw a safe error, and assert that in the test. Keep the change small. Do not change workflows, versions or documentation.'
}

function Get-FridayProveAssignmentBody {
    <#
    .SYNOPSIS
    The body of the issues API call that assigns Copilot: POST /repos/{owner}/{repo}/issues/{n}/assignees with an agent_assignment object.
    The keys are the REST names (target_repo, base_branch, custom_instructions); an empty one is left out rather than sent empty.
    #>
    param([Parameter(Mandatory)][string]$Repository, [string]$BaseBranch = '', [string]$Instructions = '')
    $agent = [ordered]@{ target_repo = $Repository }
    if ($BaseBranch) { $agent['base_branch'] = $BaseBranch }
    if ($Instructions) { $agent['custom_instructions'] = $Instructions }
    [ordered]@{ assignees = @($script:CopilotAssignee); agent_assignment = $agent }
}

function Get-FridayProveAssignProblem {
    <#
    .SYNOPSIS
    Everything that stops the assignment, as sentences; an empty list means it may go ahead.
    .DESCRIPTION
    The issue must be open and not already assigned to Copilot (Copilot would already be working from the default branch), the base branch must exist and,
    on the RollbackFix lane, still point at the bad release, Copilot must be assignable in the repository, and, outside a preview, the write is confirmed.
    #>
    param(
        [Parameter(Mandatory)]$Lane, [Parameter(Mandatory)]$Issue, [AllowNull()]$BaseState, [AllowNull()][string[]]$Assignable,
        [switch]$Confirmed, [switch]$Preview
    )
    $problems = [Collections.Generic.List[string]]::new()
    if ($Issue.state -and $Issue.state -ne 'OPEN') { $problems.Add("Issue #$($Issue.number) is $($Issue.state.ToLowerInvariant()). Assign Copilot to the open issue the agent created.") }
    if (@($Issue.assignees | Where-Object { Test-FridayProveCopilotLogin -Login $_ }).Count) {
        $problems.Add("Copilot is already assigned to issue #$($Issue.number), so it has already started from the repository's default branch. Close its pull request unmerged, take Copilot off the issue's assignees in GitHub, and run Assign again. Assigning twice is not something this script does.")
    }
    if ($Lane.baseBranch) {
        if (-not $BaseState -or -not $BaseState.branchExists) {
            $problems.Add($(if ($Lane.lane -eq 'RollbackFix') { "The base branch $($Lane.baseBranch) does not exist on the remote. Run -Action Prepare first (-WhatIf to preview)." } else { "The base branch $($Lane.baseBranch) does not exist on the remote. Publish the bank run first." }))
        } elseif ($Lane.lane -eq 'RollbackFix' -and -not $BaseState.atBad) {
            $problems.Add("The base branch $($Lane.baseBranch) does not point at $($Lane.bad), so it holds more than the faulty release and Copilot would start from changed code. Use a new -Round and run Prepare.")
        }
    }
    if (@($Assignable | Where-Object { $_ -ceq $script:CopilotActor }).Count -eq 0) {
        $problems.Add('The Copilot coding agent is not in the list of actors that can be assigned in this repository. Turn it on for the repository (its Copilot settings) and check that you signed in with gh as an account that can use it.')
    }
    if (-not $Preview -and -not $Confirmed) { $problems.Add('Add -ConfirmGitHubWrite. Assigning Copilot starts a Copilot session and a pull request, so it needs your explicit yes (use -WhatIf to preview first).') }
    return @($problems.ToArray())
}

function Invoke-FridayProveAssign {
    <#
    .SYNOPSIS
    Sends the assignment (the one GitHub write of Assign) and returns the assignees GitHub reports back.
    .DESCRIPTION
    The JSON body goes through a file in .local/friday-prove, because gh api reads a body from a file or from standard input, not from an argument.
    #>
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][int]$IssueNumber, [Parameter(Mandatory)][Collections.IDictionary]$Body, [Parameter(Mandatory)][string]$RepoRoot)
    $request = Join-Path (Get-FridayProveDirectory -RepoRoot $RepoRoot) 'assign-request.json'
    [IO.File]::WriteAllText($request, ($Body | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    $result = Invoke-FridayProveTool -Tool gh -Arguments @(
        'api', '--method', 'POST', '-H', 'Accept: application/vnd.github+json', '-H', 'X-GitHub-Api-Version: 2022-11-28',
        "/repos/$Repository/issues/$IssueNumber/assignees", '--input', $request)
    if ($result.exitCode -ne 0) {
        $text = Protect-FridayProveText ($result.error + ' ' + $result.output)
        $hint = if ($text -match '404|Not Found') { ' The repository or the issue was not found, or your sign-in cannot write issues there.' } elseif ($text -match '403|Resource not accessible') { ' Your sign-in is not allowed to assign Copilot. A classic token needs the repo scope; a fine-grained token needs read and write on actions, contents, issues and pull requests.' } elseif ($text -match '422') { ' GitHub refused the assignment: check that Copilot is enabled for the repository and that the base branch exists.' } else { '' }
        throw "gh could not assign Copilot to issue #${IssueNumber}: $text.$hint Read the issue in GitHub before you try again; do not resend blindly."
    }
    $response = $null
    try { $response = $result.output | ConvertFrom-Json -AsHashtable -Depth 20 -ErrorAction Stop } catch { $response = $null }
    $logins = @()
    if ($response -is [Collections.IDictionary]) { $logins = @(@($response['assignees']) | Where-Object { $_ -is [Collections.IDictionary] } | ForEach-Object { [string]$_['login'] }) }
    [pscustomobject]@{ assignees = $logins; copilot = (@($logins | Where-Object { Test-FridayProveCopilotLogin -Login $_ }).Count -gt 0) }
}

function Save-FridayProveAssignment {
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][Collections.IDictionary]$Record)
    $path = Join-Path (Get-FridayProveDirectory -RepoRoot $RepoRoot) 'assign.json'
    [IO.File]::WriteAllText($path, ($Record | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    return $path
}

function Read-FridayProveAssignment {
    param([Parameter(Mandatory)][string]$RepoRoot)
    $path = Join-Path (Get-FridayProveDirectory -RepoRoot $RepoRoot) 'assign.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable -Depth 10 } catch { return $null }
    if ($record -is [Collections.IDictionary] -and $record.Contains('utc')) { $record['utc'] = ConvertTo-FridayUtc $record['utc'] }
    return $record
}

function Get-FridayProveWaitAdvice {
    <#
    .SYNOPSIS
    What to tell the room while Copilot works, from the time you assigned it. Empty when there is nothing to add.
    #>
    param([AllowNull()][string]$AssignedUtc, [Parameter(Mandatory)][DateTimeOffset]$Now, [bool]$HasPullRequest = $false)
    if ($HasPullRequest -or [string]::IsNullOrWhiteSpace($AssignedUtc)) { return '' }
    $minutes = ($Now - [DateTimeOffset]::Parse($AssignedUtc, [Globalization.CultureInfo]::InvariantCulture)).TotalMinutes
    if ($minutes -lt 0) { return '' }
    $shown = [Math]::Floor($minutes)
    if ($minutes -lt 3) { return "Copilot was assigned about $shown min ago. Its first draft pull request usually appears within seconds and it finishes in 3 to 5 minutes." }
    if ($minutes -lt 10) { return "Copilot was assigned $shown min ago and there is no pull request yet. Open the issue in GitHub to see what it is doing, and keep talking: the rollback summary, the issue, what the proof will check." }
    "Copilot was assigned $shown min ago and there is still no pull request. Do not keep the room waiting: say so, show the issue and what the proof would check, ask Copilot again with a comment on the issue in GitHub, or run the proof afterwards."
}

Export-ModuleMember -Function Test-FridayProveCopilotLogin, Get-FridayProveBaseState, Publish-FridayProveBaseBranch, Get-FridayProveAssignableActor, Get-FridayProveAssignInstructions,
Get-FridayProveAssignmentBody, Get-FridayProveAssignProblem, Invoke-FridayProveAssign, Save-FridayProveAssignment, Read-FridayProveAssignment, Get-FridayProveWaitAdvice
