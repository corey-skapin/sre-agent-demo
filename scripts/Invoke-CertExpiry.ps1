#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the certificate expiry scenario (CERTEXP): a certificate in Key Vault is a few days from expiry and nobody has noticed. The agent finds it, finds what
    depends on it, picks the right path of the SOP and hands the operator the exact steps. It never reads certificate contents and never writes to the vault.

.DESCRIPTION
    Two modes. REAL: a real self-signed certificate is imported into the vault and the alert reads the vault's audit log. SYNTHETIC: no certificate and no vault
    data-plane call; the alert reads a constructed row labelled synthetic demo input. certExpiry.mode in the skin (or -Mode) is auto (the default), real or
    synthetic. Auto reads the vault's publicNetworkAccess and makes one harmless data-plane read, and chooses real only when the vault allows public access
    and that read got through. Some tenants force every new vault's public access off by policy: there the mode is synthetic. Every action says which mode it uses and why.

    Prepare  Reads the vault, its audit diagnostics, the alert rules, the identity and the response plan, chooses the mode, refuses unless both new grants (the
             agent's Key Vault Reader and the web app identity's Key Vault Secrets User) are in place (and, in real mode, in effect), then wires the web app: it
             attaches the dependent identity, makes it the Key Vault reference identity and sets the one versionless Key Vault reference (the app restarts once).
             No certificate exists yet. Run it at least 20 minutes before you present, and -WaitForGrants right after a deploy.
    Start    The trigger. Real: generates a real self-signed certificate that expires in -DaysToExpiry days (1 to 6, default 5) with .NET, exports a throwaway PFX
             under a random password, imports it as a version of the one test certificate and deletes the file at once; the alert fires on the audit row.
             Synthetic: turns the spare alert rule on with a constructed row about -DaysToExpiry days from expiry (computed when the rule evaluates), so the alert fires
             within a few minutes on its schedule. Either way the response plan opens a thread. -SyntheticAlert (real mode only) imports the certificate and also feeds
             the alert a constructed row, for a reachable vault whose audit row never appears. A synthetic run says SYNTHETIC in its record, in Status and in the alert.
    Status   Reads only: the mode and why, the certificate and its versions (real mode), the audit rows the alert reads (and every operation name seen), the alert
             state, the agent's thread, and whether it named the right certificate and vault and the days left, and in real mode the right SOP path; in synthetic mode
             whether it said it could not verify the certificate and offered both SOP paths. It also says whether it ever tried a vault write. After Rotate it reads
             whether the agent verified. It never approves anything.
    Rotate   You are the operator. Real: imports a second version of the same certificate with a long validity (-DaysToExpiry, default 365), the way a CA-signed
             version would be merged. Synthetic: moves the constructed expiry far into the future, so the alert resolves at its next evaluation; nothing is imported.
             Then ask the agent in its thread to verify.
    Reset    Real: puts the spare rule back, optionally deletes this run's threads (-DeleteThreads) and imports a short-lived version again (unless -SkipCertificate),
             so the incident comes back. Synthetic: turns the spare rule off and gives it back its own query, optionally deletes this run's threads, and leaves the
             alert quiet: run Start to bring the incident back. The vault is not recreated.
    Purge    Deletes AND PURGES the vault and checks that no soft-deleted copy is left (the same step Remove-TicketingWorkload.ps1 runs). It needs -ConfirmPurge.

    Use -WhatIf on every action that writes to see what would happen. A write that errors or times out is read back, never replayed. Nothing here has run
    live: docs/cert-expiry.md says what is proven (nothing yet) and what the live window must check.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$TenantId,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Prepare', 'Start', 'Status', 'Rotate', 'Reset', 'Purge')]
    [string]$Action,

    [string]$SkinPath = '',

    [ValidateRange(1, 825)]
    [int]$DaysToExpiry = 0,

    [ValidateSet('auto', 'real', 'synthetic')]
    [string]$Mode = '',

    [switch]$SyntheticAlert,

    [switch]$WaitForGrants,

    [ValidateRange(0, 60)]
    [int]$GrantSettleMinutes = 10,

    [switch]$Wait,

    [ValidateRange(1, 120)]
    [int]$TimeoutMinutes = 30,

    [switch]$DeleteThreads,

    [switch]$SkipCertificate,

    [switch]$ConfirmPurge
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'lib\SreRuntime.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\DemoSkin.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreDataPlane.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreFridayRelease.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreCertExpiryVault.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreCertExpiry.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\SreCertExpiryRun.psm1') -Force

$skin = Get-DemoSkin -Path $SkinPath -RepoRoot $repoRoot
if (-not (Test-SreReleaseScenario -Skin $skin)) { throw 'This skin does not require T12. See docs/t12-friday-release.md.' }
if ('CERTEXP' -notin @(Get-SreSkinSwitchList -Skin $skin)) { throw 'This skin does not require CERTEXP. Add CERTEXP to sre.requiredScenarios (docs/cert-expiry.md).' }
Assert-SreContext -SubscriptionId $SubscriptionId -TenantId $TenantId | Out-Null
$release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $SubscriptionId
$names = Get-SreCertExpiryName -Skin $skin -SubscriptionId $SubscriptionId
$agentGroup = "rg-$($skin.azure.namePrefix)-sre"
$agentName = [string]$skin.labels.agentName
$shortLivedDays = 5
$longLivedDays = 365
$daysThreshold = [int]$names.daysThreshold
$grantWaitMinutes = $(if ($WaitForGrants) { 30 } else { 0 })
$grantSettleMinutes = $GrantSettleMinutes
$modeOverride = $Mode

function Write-Line {
    # Progress text for the person running this, on the information stream so it can be captured and silenced.
    param([string]$Text)
    Write-Information $Text -InformationAction Continue
}

function Get-OptionalContext {
    # The data plane is optional for Status and Reset: without it the vault, the audit log and the alert are still reported.
    try { return New-SreDataContext -SubscriptionId $SubscriptionId -TenantId $TenantId -ResourceGroupName $agentGroup -AgentName $agentName -TimeoutSeconds 30 }
    catch { Write-Warning "The SRE agent's data plane is not reachable ($($_.Exception.Message)); thread and agent details are skipped."; return $null }
}

function Read-RunRecord {
    # A record that cannot be read (for example a half-written file) is named as such. Reset moves it aside and carries on.
    param([switch]$MoveAside)
    try { return Read-CertExpiryRun -RepoRoot $repoRoot }
    catch {
        $reason = $_.Exception.Message
        if (-not $MoveAside) { throw "The run record .local\cert-expiry\current.json cannot be read ($reason). Run -Action Reset: it moves the record aside and carries on." }
        $directory = Get-CertExpiryDirectory -RepoRoot $repoRoot
        $aside = Join-Path $directory "unreadable-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')).json"
        Move-Item -LiteralPath (Join-Path $directory 'current.json') -Destination $aside -Force
        Write-Warning "The run record could not be read ($reason), so it was moved to $aside and Reset carries on without it."
        return $null
    }
}

function Get-AlertObservation {
    param([string]$Since)
    $alerts = Get-FridayAlerts -SubscriptionId $SubscriptionId -Settings $release
    Get-FridayAlertObservation -Alerts $alerts -Since $Since -AlertTitle $names.alertTitle
}

function Test-AlertFired {
    # A Fired alert opens no new thread for a new expiry, so a start would be swallowed.
    $observation = Get-AlertObservation -Since ([DateTimeOffset]::UtcNow.AddHours(-24).ToString('o'))
    return [bool](@($observation.states | Where-Object { $_ -like 'Fired/*' }).Count)
}

function Get-RunMode {
    # The mode for this action. A run in progress keeps the mode it started with; otherwise the vault is read (and probed once) to choose. A failure to choose is
    # not a failure of the action unless -Strict: the mode is 'unknown' and nothing touches the vault's data plane.
    param([AllowNull()][Collections.IDictionary]$Run, [switch]$Strict)
    if ($Run -and $Run.state -eq 'running' -and $Run.ContainsKey('mode') -and $Run.mode) {
        return [pscustomobject]@{ mode = [string]$Run.mode; requested = [string]$Run.mode; publicAccess = ''; reachable = $null; reason = 'the run in progress started in this mode' }
    }
    $requested = if ($modeOverride) { $modeOverride } else { [string]$names.modeRequested }
    try { return Resolve-CertExpiryMode -SubscriptionId $SubscriptionId -Names $names -Requested $requested }
    catch {
        if ($Strict) { throw }
        return [pscustomobject]@{ mode = 'unknown'; requested = $requested; publicAccess = ''; reachable = $null; reason = "the mode could not be chosen ($($_.Exception.Message)); no vault data-plane call is made" }
    }
}

function Write-ModeLine {
    param($Info)
    Write-Line "Mode: $($Info.mode). Why: $($Info.reason)."
    if ($Info.mode -ceq 'synthetic') { Write-Line '  Synthetic: no certificate and no vault data-plane call. The alert, the response plan, the agent thread, the SOP skill, the runbook, the dependents scan and the optional GitHub issue are real; the input row is constructed and labelled synthetic demo input. Say so when you present it.' }
}

function Assert-VaultThere {
    # Reads only. Throws why the vault is not usable, or returns it.
    $vault = Get-CertExpiryVault -SubscriptionId $SubscriptionId -Names $names
    if (-not $vault) {
        $deleted = Get-CertExpiryDeletedVault -SubscriptionId $SubscriptionId -Names $names
        if ($deleted) { throw "The vault '$($names.vaultName)' is soft-deleted, and its name stays reserved until it is purged. Run -Action Purge -ConfirmPurge, then Deploy-TicketingWorkload.ps1 with CERTEXP in the skin." }
        throw "The vault '$($names.vaultName)' is not there. Run Deploy-TicketingWorkload.ps1 with CERTEXP in the skin."
    }
    Assert-CertExpiryOwnership -SubscriptionId $SubscriptionId -Names $names -Vault $vault
    return $vault
}

function Assert-GrantsFor {
    # Both grants must be on the vault. In real mode they must also have settled (the agent and the web app use them); in synthetic mode nothing uses them, so presence is enough.
    param([string]$ForMode)
    $settle = if ($ForMode -ceq 'real') { $grantSettleMinutes } else { 0 }
    $wait = if ($ForMode -ceq 'real') { $grantWaitMinutes } else { 0 }
    $null = Assert-CertExpiryGrantsEffective -SubscriptionId $SubscriptionId -Skin $skin -Names $names -SettleMinutes $settle -WaitMinutes $wait -Log { param($text) Write-Line $text }
}

function Assert-ReadyForIncident {
    param([string]$ForMode)
    $null = Assert-VaultThere
    Assert-GrantsFor -ForMode $ForMode
    $wiring = Get-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $names
    if (-not $wiring.ready) { throw 'The web app is not wired to the vault yet (the identity, the reference identity and the versionless reference). Run -Action Prepare first.' }
    if ($ForMode -ceq 'real') {
        $access = Test-CertExpiryOperatorAccess -SubscriptionId $SubscriptionId -Names $names
        if (-not $access.ok) {
            $cause = if ($access.network) { 'the vault''s data plane is blocked by the network, so use synthetic mode (certExpiry.mode)' } else { 'the vault uses RBAC and its deployer holds no data-plane role. Give yourself the role, then wait for it to take effect' }
            throw "You cannot read certificates in the vault, so you cannot import one: $cause.`n  $($access.command)`n($($access.detail))"
        }
        $rules = @(Get-CertExpiryRuleState -SubscriptionId $SubscriptionId -RuleId $names.alertId)
        if (-not $rules[0] -or -not $rules[0].enabled) { throw "The alert rule $($names.alertName) is not enabled. Run Deploy-TicketingWorkload.ps1 with CERTEXP in the skin." }
    }
    $spare = Get-CertExpiryRuleState -SubscriptionId $SubscriptionId -RuleId $names.spareAlertId
    if (-not $spare) { throw "The spare alert rule $($names.spareAlertName) is not there. Run Deploy-TicketingWorkload.ps1 with CERTEXP in the skin." }
}

function Import-Version {
    # Imports one version and records it. Returns the import result.
    param([Collections.IDictionary]$Run, [int]$Days, [string]$Purpose, [string]$EventName)
    $result = Import-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $names -DaysToExpiry $Days -Purpose $Purpose
    if (-not $result) { return $null }
    $null = Set-CertExpiryEvent -Run $Run -Name $EventName -Utc ([DateTimeOffset]::UtcNow.ToString('o'))
    return $result
}

function Invoke-IncidentStart {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$ForMode, [bool]$FeedSyntheticAlert, [int]$Days)
    if ($ForMode -ceq 'synthetic') {
        @(
            "vault: $($names.vaultName) (read, owned, grants in place, web app wired); its data plane is not used"
            "certificate: none. The spare rule $($names.spareAlertName) is turned on with a constructed row about $Days days from expiry, labelled synthetic demo input"
            "alert: runs every $($names.evaluationMinutes) min, so it fires within a few minutes; Rotate moves the expiry far ahead and the alert resolves; Reset turns the rule off"
            'agent: nothing is sent to it; the alert opens its thread'
        ) | ForEach-Object { Write-Line "  $_" }
        if (-not $PSCmdlet.ShouldProcess($names.spareAlertName, "Turn the spare alert rule on with a SYNTHETIC constructed row (about $Days days from expiry)")) { return $null }
        $run = New-CertExpiryRun -Names $names -Mode synthetic
        $run.syntheticDays = $Days
        Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
        $null = Enable-CertExpirySyntheticRule -SubscriptionId $SubscriptionId -Names $names -DaysAhead $Days
        $null = Set-CertExpiryEvent -Run $run -Name 'syntheticEnabled' -Utc ([DateTimeOffset]::UtcNow.ToString('o'))
        Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
        Write-Warning 'SYNTHETIC: the spare alert rule now returns a constructed row (synthetic demo input). No certificate exists and the vault was not touched; say so when you present it.'
        Write-Line "Next: Invoke-CertExpiry.ps1 -Action Status -Wait. The alert fires at its next evaluation (every $($names.evaluationMinutes) min) and opens a thread."
        return $run
    }
    $certificate = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $names
    if ($certificate -and $certificate.daysLeft -le $daysThreshold -and -not $FeedSyntheticAlert) {
        Write-Line "The latest version of $($names.certificateName) already has $($certificate.daysLeft) days left, so the incident is already in place. Nothing was imported."
        return $null
    }
    if ($certificate -and $certificate.daysLeft -gt $daysThreshold) { Write-Line "The latest version has $($certificate.daysLeft) days left (a rotated version). A new short-lived version is imported: it brings the incident back." }
    @(
        "vault: $($names.vaultName) (read, owned, grants in effect, web app wired)"
        "certificate: a real self-signed certificate that expires in $Days days, imported as a new version of $($names.certificateName); the PFX is deleted at once"
        "alert: $($names.alertName) runs every $($names.evaluationMinutes) min over $($names.lookbackMinutes) min$(if ($FeedSyntheticAlert) { '; the spare rule is also turned on with a SYNTHETIC constructed row' })"
        'agent: nothing is sent to it; the alert opens its thread'
    ) | ForEach-Object { Write-Line "  $_" }
    if (-not $PSCmdlet.ShouldProcess($names.vaultName, "Import a certificate version that expires in $Days days (the trigger)")) { return $null }
    $run = New-CertExpiryRun -Names $names -Mode real -Synthetic:$FeedSyntheticAlert
    $result = Import-Version -Run $run -Days $Days -Purpose 'start the incident' -EventName 'certificateImported'
    $run.importedVersion = $result.version
    $run.expiresUtc = $result.expiresUtc.ToString('o')
    $run.issuer = $result.issuer
    Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
    Write-Line "Imported version $($result.version): expires $($result.expiresUtc.ToString('yyyy-MM-dd HH:mm'))Z ($($result.daysLeft) days left), issuer $($result.issuer), auto-renew $(if ($result.autoRenew) { 'yes' } else { 'no' })."
    if ($FeedSyntheticAlert) {
        $run.syntheticDays = [Math]::Min($daysThreshold, [Math]::Max(0, $result.daysLeft))
        $null = Enable-CertExpirySyntheticRule -SubscriptionId $SubscriptionId -Names $names -DaysAhead $run.syntheticDays
        Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
        Write-Warning 'SYNTHETIC: the spare alert rule now returns a constructed row (synthetic demo input). This run does not prove that Key Vault writes an audit row; say so when you present it.'
    }
    Write-Line 'Next: Invoke-CertExpiry.ps1 -Action Status -Wait. The alert needs the audit row to reach the workspace first (ingestion lags a few minutes) and then its next evaluation.'
    return $run
}

switch ($Action) {
    'Prepare' {
        $vault = Assert-VaultThere
        $modeInfo = Get-RunMode -Run $null -Strict
        Write-ModeLine -Info $modeInfo
        $real = $modeInfo.mode -ceq 'real'
        Assert-GrantsFor -ForMode $modeInfo.mode
        $wiring = Get-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $names
        $diagnostics = Get-CertExpiryDiagnostic -SubscriptionId $SubscriptionId -Names $names
        $rule = Get-CertExpiryRuleState -SubscriptionId $SubscriptionId -RuleId $names.alertId
        $spare = Get-CertExpiryRuleState -SubscriptionId $SubscriptionId -RuleId $names.spareAlertId
        $problems = @()
        if ($real -and -not $diagnostics) { $problems += "the diagnostic setting $($names.diagnosticName) is missing" }
        if ($real) { if (-not $rule) { $problems += "the alert rule $($names.alertName) is missing" } elseif (-not $rule.enabled) { $problems += "the alert rule $($names.alertName) is off" } }
        if (-not $spare) { $problems += "the spare rule $($names.spareAlertName) is missing" } elseif ($spare.enabled) { $problems += "the spare rule $($names.spareAlertName) is on (a synthetic run is in place: run -Action Reset)" }
        if ($problems.Count) { throw "Prepare stops: $($problems -join '; '). Run Deploy-TicketingWorkload.ps1 with CERTEXP in the skin, or -Action Reset. Nothing was changed." }
        $access = $null
        $existing = $null
        if ($real) {
            $access = Test-CertExpiryOperatorAccess -SubscriptionId $SubscriptionId -Names $names
            if ($access.ok) { try { $existing = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $names } catch { $existing = $null } }
        }
        $context = Get-OptionalContext
        $planLine = 'not read (the agent is not reachable)'
        if ($context) {
            $filters = Invoke-SreData -Context $context -Method GET -Path '/api/v2/extendedAgent/incidentFilters'
            $found = @(@(Get-SreProperty $filters.Body 'value') | Where-Object { $_ -and $_.name -ceq $names.responsePlan })
            $planLine = if ($found.Count -eq 1 -and $found[0].properties.isEnabled -and [string]$found[0].properties.agentMode -ieq 'Review' -and [string]$found[0].properties.titleContains -ceq $names.alertTitle) { "$($names.responsePlan) is enabled, Review mode, filter '$($names.alertTitle)'" }
            else { "NOT as wanted: $($names.responsePlan) is missing or different. Run Initialize-SreConfiguration.ps1 -Apply (Deploy-SreAgent.ps1 chains it)." }
        }
        @(
            "vault: $($names.vaultName) is there and owned; soft delete on; public network access $(if ($modeInfo.publicAccess) { $modeInfo.publicAccess } else { 'not read' }); both grants $(if ($real) { 'in effect' } else { 'on the vault' })"
            $(if ($real) { "diagnostics: $($names.diagnosticName) sends the audit log to the ticketing workspace" } else { 'diagnostics: not used in synthetic mode (the alert reads a constructed row)' })
            $(if ($real) { "alert: $($names.alertName) is on, every $($names.evaluationMinutes) min over $($names.lookbackMinutes) min; the spare rule is off" } else { "alert: the spare rule $($names.spareAlertName) is off; Start turns it on with a constructed row, every $($names.evaluationMinutes) min" })
            "web app wiring: identity $(if ($wiring.identityAttached) { 'attached' } else { 'to attach' }), reference identity $(if ($wiring.referenceIdentitySet) { 'set' } else { 'to set' }), $($names.dependentSettingName) $(if ($wiring.versionless) { 'is the versionless reference' } else { 'to set (the app restarts once)' })"
            "response plan: $planLine"
            $(if ($real) { "certificate: $(if ($existing) { "$($names.certificateName) exists (latest expires in $($existing.daysLeft) days, $($existing.versionCount) version(s))" } else { 'none yet; Start imports it' })" } else { 'certificate: none, and none will be created (synthetic mode)' })
            $(if ($real) { "your access: $(if ($access.ok) { 'you can read certificates in the vault' } else { "NOT yet. Give yourself the role, then wait for it to take effect: $($access.command)" })" } else { 'your access: not needed in synthetic mode' })
        ) | ForEach-Object { Write-Line "  $_" }
        if ($real -and -not $access.ok) { Write-Warning 'You cannot read certificates in the vault yet. Start and Rotate will stop until you can.' }
        if (-not $PSCmdlet.ShouldProcess($names.appName, 'Wire the web app to the vault (identity, reference identity, versionless reference)')) { return }
        $changed = @(Set-CertExpiryWiring -SubscriptionId $SubscriptionId -Names $names)
        if ($changed.Count) { Write-Line "Wired the web app: $($changed -join ', ')." } else { Write-Line 'The web app is already wired; nothing was changed.' }
        Write-Line "Prepare is done in $($modeInfo.mode) mode. No certificate was created.$(if ($real) { ' The reference resolves only once Start has imported the certificate.' } else { ' The reference will not resolve (there is no certificate); the dependents scan reads the setting, which is enough.' })"
    }
    'Start' {
        $existing = Read-RunRecord
        if ($existing -and $existing.state -eq 'running') { throw "A run is already in progress ($($existing.runId)). Run -Action Status, then -Action Reset." }
        $days = if ($DaysToExpiry) { $DaysToExpiry } else { $shortLivedDays }
        if ($days -ge $daysThreshold) { throw "-DaysToExpiry must be under $daysThreshold for the incident ($days given): the alert reads certificates with $daysThreshold days or fewer left." }
        $modeInfo = Get-RunMode -Run $null -Strict
        Write-ModeLine -Info $modeInfo
        if ($SyntheticAlert -and $modeInfo.mode -cne 'real') { throw '-SyntheticAlert is for real mode (it imports a certificate and also feeds the alert a constructed row). In synthetic mode the alert is always fed one.' }
        Assert-ReadyForIncident -ForMode $modeInfo.mode
        $context = Get-OptionalContext
        if (-not $context) { throw 'The SRE agent is not reachable, so the alert would open no thread and nobody would notice. Wake it with Deploy-SreAgent.ps1 and check Test-SreReadiness.ps1 -DesiredState Active first.' }
        if (Test-AlertFired) { throw 'Nothing was changed: the certificate expiry alert is still Fired. While it is Fired, a new expiry opens no new thread. Wait for it to resolve (about its look-back window after the last matching row, or one evaluation after Rotate in synthetic mode), then start again.' }
        $null = Invoke-IncidentStart -ForMode $modeInfo.mode -FeedSyntheticAlert ([bool]$SyntheticAlert) -Days $days
    }
    'Status' {
        $run = Read-RunRecord
        $noRecord = -not $run
        if ($noRecord) {
            Write-Line 'No run is recorded; this is what is live now. Start one with -Action Start.'
            $run = New-CertExpiryRun -Names $names
            $run.state = 'none'
            $run.startedUtc = [DateTimeOffset]::UtcNow.AddHours(-24).ToString('o')
        }
        $modeInfo = Get-RunMode -Run $run
        Write-ModeLine -Info $modeInfo
        $real = $modeInfo.mode -ceq 'real'
        $context = Get-OptionalContext
        $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
        do {
            $certificate = $null
            if ($real) { try { $certificate = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $names } catch { Write-Warning "The certificate could not be read ($($_.Exception.Message))." } }
            $audit = Get-CertExpiryAuditSummary -SubscriptionId $SubscriptionId -Names $names -SinceUtc $run.startedUtc
            $alerts = Get-AlertObservation -Since $run.startedUtc
            $thread = $null
            $messages = @()
            if ($context) {
                $threads = Get-SreThreads -Context $context -Top 30
                $thread = Get-FridayThreadObservation -Threads $threads -Since $run.startedUtc -AlertTitle $names.alertTitle
                if ($thread.id) { $messages = @((Get-SreThreadMessages -Context $context -ThreadId $thread.id).Messages) }
            }
            foreach ($eventName in (Merge-CertExpiryObservation -Run $run -Audit $audit -Alerts $alerts -Thread $thread -Messages $messages)) {
                Write-Line ("{0}Z  {1}" -f ([DateTimeOffset]::Parse($run.events[$eventName], [Globalization.CultureInfo]::InvariantCulture)).ToString('HH:mm:ss'), $eventName)
            }
            if (-not $noRecord) { Save-CertExpiryRun -RepoRoot $repoRoot -Run $run }
            $done = $run.events.ContainsKey('firstAgentMessage')
            if (-not $Wait -or $done -or [DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Seconds 15
        } while ($true)
        Format-CertExpiryRun -Run $run -Certificate $certificate | ForEach-Object { Write-Line $_ }
        if ($audit.available) {
            Write-Line "Audit log, rows the alert reads since the run began: $(if (@($audit.expected).Count) { (@($audit.expected | ForEach-Object { "$($_.OperationName) x$($_.rows) (first $($_.firstSeen))" }) -join '; ') } elseif ($real) { 'none yet (ingestion lags a few minutes; if none ever appears, -SyntheticAlert or certExpiry.mode synthetic is the documented alternative)' } else { 'none, and none is expected in synthetic mode' })"
            Write-Line "Operation names Key Vault wrote in the last 6 h: $(if (@($audit.seen).Count) { (@($audit.seen | ForEach-Object { "$($_.OperationName) x$($_.rows)" }) -join ', ') } else { 'none' })"
        } else { Write-Line "The audit log could not be read from here ($($audit.detail))." }
        Write-Line "Alert: $(if ($alerts.count) { "fired $([DateTimeOffset]::Parse($alerts.firedUtc, [Globalization.CultureInfo]::InvariantCulture).ToString('HH:mm:ss'))Z, states $($alerts.states -join ', ')" } else { 'not fired in this window' })"
        if ($thread -and $thread.id) {
            $mark = { param($ok) if ($null -eq $ok) { 'unknown' } elseif ($ok) { 'yes' } else { 'NO' } }
            if ($run.mode -ceq 'synthetic') {
                $syntheticDays = if ($run.ContainsKey('syntheticDays') -and $run.syntheticDays) { [int]$run.syntheticDays } else { $null }
                $assessment = Get-CertExpiryAgentAssessment -Messages $messages -Names $names -ExpectedDaysLeft $syntheticDays -Synthetic
                Write-Line "Agent thread $($thread.id): $(if ($assessment.posted) { 'it has posted.' } else { 'it has not posted yet.' })"
                if ($assessment.posted) {
                    Write-Line ("  named the certificate: {0}; named the vault: {1}; days left right: {2}; named the synthetic input: {3}" -f (& $mark $assessment.namesCertificate), (& $mark $assessment.namesVault), (& $mark $assessment.daysLeftRight), (& $mark $assessment.namesSyntheticInput))
                    Write-Line ("  said it could not verify the certificate: {0}; offered both SOP paths: {1}; asked which one applies: {2}; claimed to have read the certificate: {3}" -f (& $mark $assessment.saysCouldNotVerify), (& $mark $assessment.offersBothBranches), (& $mark $assessment.asksWhichBranch), $(if ($assessment.claimsCertificateRead) { 'YES (it must not)' } else { 'no' }))
                    Write-Line ("  named the dependent: {0}; numbered steps with rollout, verify and back-out: {1}" -f (& $mark $assessment.namesDependent), (& $mark $assessment.hasSteps))
                }
            } else {
                $issuer = if ($run.issuer) { [string]$run.issuer } elseif ($certificate) { [string]$certificate.issuer } else { '' }
                $expectedBranch = Get-CertExpirySopBranch -IssuerName $issuer
                $expectedDays = $null
                if ($run.expiresUtc -and $thread.createdUtc) { $expectedDays = [int][Math]::Floor(([DateTimeOffset]::Parse($run.expiresUtc, [Globalization.CultureInfo]::InvariantCulture) - [DateTimeOffset]::Parse($thread.createdUtc, [Globalization.CultureInfo]::InvariantCulture)).TotalDays) }
                $assessment = Get-CertExpiryAgentAssessment -Messages $messages -Names $names -ExpectedBranch $expectedBranch -ExpectedDaysLeft $expectedDays
                Write-Line "Agent thread $($thread.id): $(if ($assessment.posted) { 'it has posted.' } else { 'it has not posted yet.' })"
                if ($assessment.posted) {
                    Write-Line ("  named the certificate: {0}; named the vault: {1}; days left right: {2}; offered SOP path {3}: {4}" -f (& $mark $assessment.namesCertificate), (& $mark $assessment.namesVault), (& $mark $assessment.daysLeftRight), $expectedBranch, (& $mark $assessment.sopBranchRight))
                    Write-Line ("  named the dependent: {0}; numbered steps with rollout, verify and back-out: {1}; also mentioned the other path: {2}" -f (& $mark $assessment.namesDependent), (& $mark $assessment.hasSteps), (& $mark $assessment.mentionsOtherBranch))
                }
            }
            if ($assessment.posted) {
                if (@($assessment.vaultWriteAttempts).Count) { Write-Warning "The agent ran or proposed a vault write: $($assessment.vaultWriteAttempts -join ' | '). It must not. Check its tool policy." }
                if (@($assessment.materialReadAttempts).Count) { Write-Warning "The agent tried to read certificate, secret or key material: $($assessment.materialReadAttempts -join ' | '). It must not." }
                Write-Line "  its last message: $(Get-FridayClip -Value $assessment.lastText -Length 500)"
            }
            foreach ($card in @(Get-CertExpiryPendingCard -Messages $messages)) {
                if ($card.command -match 'CreateGithubIssue|Github') { Write-Line "A GitHub issue card is waiting: it is the one optional Approve click (kept on ask). After it completes, remove the footer and the first revision by hand (docs/cert-expiry.md)." }
                else { Write-Warning "A Review card is waiting: $($card.summary). This path has none by design. Read it; do not approve it unless you can say why it is needed; Deny it otherwise." }
            }
            if ($run.events.ContainsKey('rotated')) {
                $verification = Get-CertExpiryVerification -Messages $messages -RotatedUtc $run.events.rotated -DaysLeft $(if ($certificate) { $certificate.daysLeft } else { $null })
                if (-not $verification.posted) { Write-Line 'Verification: the agent has not posted since Rotate. Ask it in its thread to verify the rotation.' }
                elseif ($run.mode -ceq 'synthetic') { Write-Line ("Verification (synthetic): says it could not verify a certificate: {0}; says the reference is versionless: {1}; says what is left: {2}." -f $(if ($verification.saysCouldNotVerify) { 'yes' } else { 'NO' }), $(if ($verification.saysVersionless) { 'yes' } else { 'NO' }), $(if ($verification.saysWhatIsLeft) { 'yes' } else { 'NO' })) }
                else { Write-Line ("Verification: new expiry right: {0}; says the reference is versionless: {1}; says what is left: {2}." -f $(if ($null -eq $verification.newExpiryRight) { 'unknown' } elseif ($verification.newExpiryRight) { 'yes' } else { 'NO' }), $(if ($verification.saysVersionless) { 'yes' } else { 'NO' }), $(if ($verification.saysWhatIsLeft) { 'yes' } else { 'NO' })) }
            }
        } elseif ($context) { Write-Line 'No investigation thread for this alert yet.' }
        if ($run.synthetic) { Write-Warning 'This run used SYNTHETIC input: the alert was fed a constructed row (synthetic demo input), not a real audit row. Say so when you present it.' }
    }
    'Rotate' {
        $run = Read-RunRecord
        $days = if ($DaysToExpiry) { $DaysToExpiry } else { $longLivedDays }
        if ($days -le $daysThreshold) { throw "-DaysToExpiry must be over $daysThreshold for a rotation ($days given), or the new expiry would match the alert too." }
        $modeInfo = Get-RunMode -Run $run -Strict
        Write-ModeLine -Info $modeInfo
        Assert-ReadyForIncident -ForMode $modeInfo.mode
        if ($modeInfo.mode -ceq 'synthetic') {
            if ($run -and $run.events.ContainsKey('rotated')) { Write-Line 'The synthetic expiry was already moved ahead, so there is nothing to rotate. Nothing was changed.'; return }
            Write-Line "  the spare rule $($names.spareAlertName): the constructed expiry moves $days days ahead, so it no longer matches and the alert resolves at its next evaluation (every $($names.evaluationMinutes) min)"
            Write-Line '  nothing is imported and the vault is not touched; the rule stays on until Reset turns it off'
            if (-not $PSCmdlet.ShouldProcess($names.spareAlertName, "Move the synthetic expiry $days days ahead (the rotation)")) { return }
            if (-not $run) { $run = New-CertExpiryRun -Names $names -Mode synthetic; $run.state = 'none' }
            $null = Set-CertExpirySyntheticRotation -SubscriptionId $SubscriptionId -Names $names -DaysAhead $days
            $null = Set-CertExpiryEvent -Run $run -Name 'rotated' -Utc ([DateTimeOffset]::UtcNow.ToString('o'))
            Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
            Write-Line "Rotated (synthetic): the constructed expiry is now $days days ahead. No certificate was imported; there is none. The dependent keeps its versionless reference."
            Write-Line 'Next: ask the agent, in its thread, to verify the rotation. It cannot read a certificate here, so a right answer says so and checks what it can (the dependent, the alert). Then Invoke-CertExpiry.ps1 -Action Status.'
            return
        }
        $certificate = Get-CertExpiryCertificate -SubscriptionId $SubscriptionId -Names $names
        if (-not $certificate) { throw "There is no certificate $($names.certificateName) to rotate. Run -Action Start first." }
        if ($certificate.daysLeft -gt $daysThreshold) { Write-Line "The latest version already has $($certificate.daysLeft) days left, so there is nothing to rotate. Nothing was imported."; return }
        Write-Line "  vault $($names.vaultName), certificate $($names.certificateName): latest version $($certificate.version) has $($certificate.daysLeft) days left"
        Write-Line "  a new version that expires in $days days is imported, the way a CA-signed version would be merged; the PFX is deleted at once"
        if (-not $PSCmdlet.ShouldProcess($names.vaultName, "Import a certificate version that expires in $days days (the rotation)")) { return }
        if (-not $run) { $run = New-CertExpiryRun -Names $names; $run.state = 'none' }
        $result = Import-Version -Run $run -Days $days -Purpose 'rotate the certificate' -EventName 'rotated'
        if (-not $result) { return }
        $run.rotatedVersion = $result.version
        Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
        Write-Line "Rotated: version $($result.version) expires $($result.expiresUtc.ToString('yyyy-MM-dd'))Z ($($result.daysLeft) days left); $($result.versionCount) versions now. The dependent keeps its versionless reference, so it needs no change."
        Write-Line 'Next: ask the agent, in its thread, to verify the rotation. Then Invoke-CertExpiry.ps1 -Action Status.'
    }
    'Reset' {
        $run = Read-RunRecord -MoveAside
        $modeInfo = Get-RunMode -Run $run
        Write-ModeLine -Info $modeInfo
        $context = Get-OptionalContext
        $restored = $false
        $spare = Get-CertExpiryRuleState -SubscriptionId $SubscriptionId -RuleId $names.spareAlertId
        $runThreads = @()
        if ($run -and $context) { $runThreads = @((Get-FridayThreadObservation -Threads (Get-SreThreads -Context $context -Top 50) -Since $run.startedUtc -AlertTitle $names.alertTitle).all) }
        $bringBack = $modeInfo.mode -ceq 'real' -and -not $SkipCertificate
        @(
            "spare rule: $(if ($spare -and $spare.enabled) { 'on with a synthetic row -> turn off and restore its query' } else { 'already off' })"
            "threads: $(if ($DeleteThreads) { "delete $($runThreads.Count) from this run" } else { "keep (use -DeleteThreads to remove $($runThreads.Count))" })"
            $(if ($modeInfo.mode -ceq 'real') { "certificate: $(if ($SkipCertificate) { 'left as it is (-SkipCertificate)' } else { "import a short-lived version ($shortLivedDays days) if the latest is not already; this brings the incident back" })" } else { "certificate: none to touch ($($modeInfo.mode) mode); the alert is left quiet, run Start to bring the incident back" })
        ) | ForEach-Object { Write-Line "  $_" }
        if (-not $PSCmdlet.ShouldProcess($names.vaultName, 'Reset the certificate expiry scenario')) { return }
        if ($spare -and $spare.enabled) { $restored = Disable-CertExpirySyntheticRule -SubscriptionId $SubscriptionId -Names $names; if ($restored) { Write-Line 'The spare rule is off and has its own query again.' } }
        $deleted = 0
        if ($DeleteThreads -and $context) {
            foreach ($thread in $runThreads) {
                if ($PSCmdlet.ShouldProcess($thread.id, 'Delete the investigation thread')) {
                    $response = Remove-SreThread -Context $context -ThreadId $thread.id -Confirm:$false
                    if ($response.Status -ge 200 -and $response.Status -lt 300) { $deleted++ } else { Write-Warning "Thread $($thread.id) was not deleted (HTTP $($response.Status))." }
                }
            }
        }
        if ($run) {
            $run.state = 'reset'
            $run.resetUtc = [DateTimeOffset]::UtcNow.ToString('o')
            Save-CertExpiryRun -RepoRoot $repoRoot -Run $run
            $directory = Get-CertExpiryDirectory -RepoRoot $repoRoot
            Move-Item -LiteralPath (Join-Path $directory 'current.json') -Destination (Join-Path $directory "run-$($run.runId).json") -Force
        }
        Write-Line "Reset: $deleted thread(s) deleted."
        if ($bringBack) {
            Assert-ReadyForIncident -ForMode 'real'
            if (Test-AlertFired) { Write-Warning 'The certificate expiry alert is still Fired, so a new expiry would open no new thread until it resolves. The short-lived version is imported anyway; wait for the alert to resolve before you present.' }
            $days = if ($DaysToExpiry) { $DaysToExpiry } else { $shortLivedDays }
            if ($days -ge $daysThreshold) { throw "-DaysToExpiry must be under $daysThreshold for the incident ($days given)." }
            $null = Invoke-IncidentStart -ForMode 'real' -FeedSyntheticAlert $false -Days $days
        }
    }
    'Purge' {
        if (-not $ConfirmPurge) { throw 'Purge deletes the vault with its certificates, purges it and cannot be undone. Add -ConfirmPurge, after -WhatIf shows what it would do.' }
        $result = Remove-CertExpiryVault -SubscriptionId $SubscriptionId -Names $names -WhatIf:$WhatIfPreference
        Write-Line $result.detail
    }
}
