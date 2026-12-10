Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'SreFridayProve.psm1')

# Two helpers for the Friday release prove depth that sit beside the proof, kept apart from SreFridayProve.psm1:
#   1. A review heuristic. A passing proof says the test fails on the bad build and passes on the fix. It does not say the fix is safe: a live run showed
#      Copilot turning a throw into a bare return, which made checkout succeed without authorising payment (it fails open). The heuristic reads the pull
#      request's diff (gh pr diff, read-only) and flags that shape so a person reads it before merging. It is a pattern match, never a verdict.
#   2. The git identity for the processes that tag a release. A machine with no git identity cannot create the annotated tag, so the runner supplies one
#      through GIT_* variables for its own process only. It never writes a git configuration file.

$script:ReviewCodeFile = '\.(c|m)?[jt]sx?$'
$script:ReviewTestFile = '(^|/)(test|tests|__tests__)/|\.(test|spec)\.[cm]?[jt]sx?$'
$script:GitIdentityVariables = 'GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL'
$script:PlaceholderName = 'Friday prove demo'
$script:PlaceholderEmail = 'friday-prove-demo@noreply.example.invalid'

function Get-FridayProveReviewFinding {
    <#
    .SYNOPSIS
    Heuristic: lines of a pull request's diff that can turn a fix into one that fails open.
    .DESCRIPTION
    Reads a unified diff and, in each changed application file that is not a test (JavaScript or TypeScript), reports a removed throw statement and an added
    bare return (return; with no value). A bare return in place of a throw is the live shape: the code stops raising an error for a missing setting and
    carries on without the step it guarded. Comments are ignored, and a throw the file adds back (a rewritten error) is not counted as removed. Each finding has the file, the kind (removed-throw or bare-return), the line number
    (in the old file for a removed throw, in the new file for a bare return) and the line itself. This is a pattern match and can be wrong both ways.
    #>
    param([AllowNull()][string]$Diff)
    $findings = [Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($Diff)) { return @() }
    $file = ''
    $inHunk = $false
    $oldLine = 0
    $newLine = 0
    $skip = $true
    $addedThrows = @{}
    foreach ($raw in ($Diff -split "`r?`n")) {
        if ($raw -match '^diff --git a/.+ b/(.+)$') {
            $file = $Matches[1].Trim()
            $inHunk = $false
            $skip = ($file -cnotmatch $script:ReviewCodeFile -or $file -cmatch $script:ReviewTestFile)
            continue
        }
        if ($raw -match '^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@') {
            $oldLine = [int]$Matches[1]; $newLine = [int]$Matches[2]; $inHunk = $true
            continue
        }
        if (-not $inHunk) { continue }
        $marker = if ($raw.Length) { $raw[0] } else { ' ' }
        $text = if ($raw.Length) { $raw.Substring(1) } else { '' }
        $isComment = ($text -match '^\s*(//|/\*|\*)')
        switch ($marker) {
            '-' {
                if (-not $skip -and -not $isComment -and $text -match '\bthrow\b') { $findings.Add([pscustomobject]@{ file = $file; kind = 'removed-throw'; line = $oldLine; text = $text.Trim() }) }
                $oldLine++
            }
            '+' {
                if (-not $skip -and -not $isComment -and $text -match '\bthrow\b') { $addedThrows[$file] = 1 + $(if ($addedThrows.ContainsKey($file)) { $addedThrows[$file] } else { 0 }) }
                if (-not $skip -and -not $isComment -and $text -match '(^|[){};]|\belse\b)\s*return\s*;\s*(//.*)?$') { $findings.Add([pscustomobject]@{ file = $file; kind = 'bare-return'; line = $newLine; text = $text.Trim() }) }
                $newLine++
            }
            '\' { }
            default { $oldLine++; $newLine++ }
        }
    }
    # A throw that is rewritten (the file still adds one) is a change to the error, not the loss of it.
    $removedByFile = @{}
    foreach ($item in @($findings | Where-Object kind -ceq 'removed-throw')) { $removedByFile[$item.file] = 1 + $(if ($removedByFile.ContainsKey($item.file)) { $removedByFile[$item.file] } else { 0 }) }
    $kept = @($findings | Where-Object { $_.kind -cne 'removed-throw' -or -not $addedThrows.ContainsKey($_.file) -or $addedThrows[$_.file] -lt $removedByFile[$_.file] })
    return $kept
}

function Get-FridayProveReview {
    <#
    .SYNOPSIS
    The review record stored with a Check: whether the heuristic ran, whether it flagged anything, and the lines it flagged.
    .DESCRIPTION
    A removed throw next to an added bare return in the same file is the strongest shape (failOpenShape). Either one alone is flagged too. When the diff
    could not be read the record says so (ran is false) and the person reads the change; the Check still goes ahead.
    #>
    param([AllowNull()][string]$Diff, [string]$Problem = '')
    if ($Problem) { return [ordered]@{ ran = $false; suspicious = $false; failOpenShape = $false; findings = @(); problem = $Problem } }
    $found = @(Get-FridayProveReviewFinding -Diff $Diff)
    $clean = foreach ($item in $found) { [ordered]@{ file = $item.file; kind = $item.kind; line = $item.line; text = (Protect-FridayProveText $(if ($item.text.Length -gt 140) { $item.text.Substring(0, 140) + '...' } else { $item.text })) } }
    $shape = @($found | Group-Object file | Where-Object { @($_.Group | Where-Object kind -ceq 'removed-throw').Count -and @($_.Group | Where-Object kind -ceq 'bare-return').Count }).Count -gt 0
    [ordered]@{ ran = $true; suspicious = ($found.Count -gt 0); failOpenShape = $shape; findings = @($clean); problem = '' }
}

function Get-FridayProveDiff {
    <#
    .SYNOPSIS
    Reads a pull request's diff with gh pr diff (read-only). Returns the text, or the reason it could not be read.
    #>
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][int]$Number)
    $result = Invoke-FridayProveTool -Tool gh -Arguments @('pr', 'diff', [string]$Number, '--repo', $Repository)
    # A diff gh cannot read is not a failed Check: do not let its exit code become the runner's.
    if ($result.exitCode -ne 0) { $global:LASTEXITCODE = 0; return [pscustomobject]@{ ok = $false; text = ''; problem = (Protect-FridayProveText ($result.error + ' ' + $result.output)).Trim() } }
    [pscustomobject]@{ ok = $true; text = $result.output; problem = '' }
}

function Get-FridayProveGitIdentity {
    <#
    .SYNOPSIS
    Decides the git identity for the processes that tag a release, and where it came from. Read-only.
    .DESCRIPTION
    Order: the GIT_* variables already set, then the owner's git configuration (git config user.name and user.email, as the clone sees them), then a
    placeholder noreply identity. The result lists the variables to set for the run (only the ones that are missing). It never writes a git configuration.
    #>
    param([Parameter(Mandatory)][string]$AppClone)
    $current = @{}
    foreach ($name in $script:GitIdentityVariables) { $value = [Environment]::GetEnvironmentVariable($name); if ($value) { $current[$name] = $value } }
    $read = {
        param([string]$Key)
        $out = Invoke-FridayProveTool -Tool git -Arguments @('-C', $AppClone, 'config', '--get', $Key)
        if ($out.exitCode -eq 0 -and $out.output) { $out.output.Trim() } else { '' }
    }
    $configName = & $read 'user.name'
    $configEmail = & $read 'user.email'
    $name = ''; $email = ''; $source = ''
    if ($current.ContainsKey('GIT_AUTHOR_NAME') -and $current.ContainsKey('GIT_AUTHOR_EMAIL')) { $name = $current['GIT_AUTHOR_NAME']; $email = $current['GIT_AUTHOR_EMAIL']; $source = 'the GIT_AUTHOR_NAME and GIT_AUTHOR_EMAIL variables' }
    elseif ($configName -and $configEmail) { $name = $configName; $email = $configEmail; $source = 'your git configuration' }
    else { $name = $script:PlaceholderName; $email = $script:PlaceholderEmail; $source = 'a placeholder noreply identity, because no git identity is configured on this machine' }
    $set = [ordered]@{}
    $wanted = [ordered]@{ GIT_AUTHOR_NAME = $name; GIT_AUTHOR_EMAIL = $email; GIT_COMMITTER_NAME = $(if ($current.ContainsKey('GIT_COMMITTER_NAME')) { $current['GIT_COMMITTER_NAME'] } else { $name }); GIT_COMMITTER_EMAIL = $(if ($current.ContainsKey('GIT_COMMITTER_EMAIL')) { $current['GIT_COMMITTER_EMAIL'] } else { $email }) }
    foreach ($key in $wanted.Keys) { if (-not $current.ContainsKey($key)) { $set[$key] = $wanted[$key] } }
    [pscustomobject]@{ name = $name; email = $email; source = $source; placeholder = ($source -like 'a placeholder*'); set = $set }
}

function Enter-FridayProveGitIdentity {
    <#
    .SYNOPSIS
    Sets the missing GIT_* variables for this PowerShell process (and so for the git and node it starts) and returns what to hand to Exit-FridayProveGitIdentity.
    #>
    param([Parameter(Mandatory)][string]$AppClone)
    $identity = Get-FridayProveGitIdentity -AppClone $AppClone
    $previous = @{}
    foreach ($key in $identity.set.Keys) { $previous[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, [string]$identity.set[$key]) }
    [pscustomobject]@{ identity = $identity; previous = $previous }
}

function Exit-FridayProveGitIdentity {
    # Puts the variables back as they were (unset, for the ones the run added).
    param([AllowNull()]$State)
    if (-not $State) { return }
    foreach ($key in @($State.previous.Keys)) { [Environment]::SetEnvironmentVariable($key, $State.previous[$key]) }
}

function Format-FridayProveGitIdentityLine {
    param([Parameter(Mandatory)]$State)
    $identity = $State.identity
    "Git identity for tags and commits in this run: $($identity.name) <$($identity.email)>, from $($identity.source). It is set for this run only; no git configuration was changed."
}

Export-ModuleMember -Function Get-FridayProveReviewFinding, Get-FridayProveReview, Get-FridayProveDiff, Get-FridayProveGitIdentity,
Enter-FridayProveGitIdentity, Exit-FridayProveGitIdentity, Format-FridayProveGitIdentityLine
