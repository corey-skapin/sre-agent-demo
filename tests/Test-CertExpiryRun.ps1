#Requires -Version 7.4
# Offline checks for the certificate expiry scenario (CERTEXP) against a mocked Azure and a stand-in agent: the certificate generator (a real certificate that expires in
# days, a password that never leaves memory), the import (one try, the file deleted at once, nothing secret in any output), Rotate and Reset, the vault removal (delete and
# purge, never replayed), the grants Prepare refuses on, the web app wiring, the synthetic rule swap, the reads that say what the agent concluded, the readiness rows and the
# runner itself. Every Azure call and the data plane are mocked. The static checks (Bicep, names, hooks, skill, policy, SOP, schema, pages) are in Test-CertExpiry.ps1.
# Nothing here proves the scenario works: that needs the live window (docs/cert-expiry.md).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
$libraries = 'DemoSkin', 'SreRuntime', 'SreScenarios', 'SreRelease', 'SreActs', 'SreSlots', 'SreLifecycle', 'SreDataPlane', 'SreFridayRelease', 'SreCertExpiryVault', 'SreCertExpiry', 'SreCertExpiryRun'
foreach ($module in $libraries) { Import-Module (Join-Path $root "scripts\lib\$module.psm1") -Force }
$subscription = '00000000-0000-0000-0000-000000000001'
$tenant = '00000000-0000-0000-0000-000000000002'
$agentPrincipal = '00000000-0000-0000-0000-000000000010'
$appPrincipal = '00000000-0000-0000-0000-000000000011'
$workspaceCustomer = '00000000-0000-0000-0000-000000000012'
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Certificate expiry run assertion failed: $Message" }
    $script:count++
}
function Throws([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    try { & $Action | Out-Null } catch { Check ($_.Exception.Message -match "(?s)$Pattern") "$Message (expected /$Pattern/, got: $($_.Exception.Message))"; return }
    throw "Certificate expiry run assertion failed: $Message (nothing was thrown)"
}
function Restore-CertExpiryModules { foreach ($module in 'SreCertExpiryVault', 'SreCertExpiry', 'SreCertExpiryRun') { Import-Module (Join-Path $root "scripts\lib\$module.psm1") -Force } }

$temps = [Collections.Generic.List[string]]::new()
$previousAz = Get-Item Function:\az -ErrorAction SilentlyContinue
$previousSleep = Get-Item Function:\Start-Sleep -ErrorAction SilentlyContinue
$testStart = [DateTime]::UtcNow.AddSeconds(-2)
try {
    $skinPath = New-TestT12SkinFile -Root $root -Scenarios @('T12', 'CERTEXP')
    $temps.Add($skinPath)
    $skin = Get-DemoSkin -Path $skinPath -RepoRoot $root
    $release = Get-SreReleaseSettings -Skin $skin -SubscriptionId $subscription
    $names = Get-SreCertExpiryName -Skin $skin -SubscriptionId $subscription
    $roles = Get-SreCertExpiryRoleId

    # --- The certificate generator: a real certificate that expires in days ---------------------------------------------------------------
    $pfx = Join-Path ([IO.Path]::GetTempPath()) "cert-expiry-test-$([guid]::NewGuid().ToString('N')).pfx"
    $temps.Add($pfx)
    $made = New-CertExpiryPfx -Path $pfx -DaysToExpiry 5
    $loaded = [Security.Cryptography.X509Certificates.X509Certificate2]::new($pfx, $made.Password)
    $daysLeft = ($loaded.NotAfter.ToUniversalTime() - [DateTime]::UtcNow).TotalDays
    Check ($daysLeft -gt 4.9 -and $daysLeft -lt 5.1 -and $daysLeft -lt 7) 'The generated certificate is real, loads with its password and expires in 5 days, under 7'
    Check ($loaded.Subject -ceq 'CN=demo-cert-expiry.example.test' -and $loaded.HasPrivateKey -and $loaded.Issuer -ceq $loaded.Subject) 'It is self-signed with an obviously fictional subject, and carries a private key'
    Check ($made.Password -is [securestring] -and $made.NotAfter -le [DateTime]::UtcNow.AddDays(5.1)) 'The password is a SecureString'
    $plain = [Net.NetworkCredential]::new('', $made.Password).Password
    $shown = (($made | Out-String) + ($made | ConvertTo-Json -Depth 4) + ($made | Format-List | Out-String))
    Check ($plain.Length -ge 24 -and -not $shown.Contains($plain)) 'Printing, formatting or serialising the result never shows the password'
    $second = New-CertExpiryPfx -Path "$pfx.2" -DaysToExpiry 365
    $temps.Add("$pfx.2")
    Check ([Net.NetworkCredential]::new('', $second.Password).Password -cne $plain) 'Each certificate gets its own random password'
    if (-not $IsWindows) { Check (([IO.File]::GetUnixFileMode($pfx) -band [IO.UnixFileMode]::GroupRead) -eq 0 -and ([IO.File]::GetUnixFileMode($pfx) -band [IO.UnixFileMode]::OtherRead) -eq 0) 'The throwaway PFX is readable by its owner only' }
    Throws { New-CertExpiryPfx -Path "$pfx.3" -Subject 'CN=www.contoso.com' } 'does not match|Subject' 'Only an obviously fictional (example.test) subject is accepted'
    Throws { New-CertExpiryPfx -Path "$pfx.3" -DaysToExpiry 0 } 'DaysToExpiry' 'A certificate that expires now is refused'

    # --- A mocked Azure -------------------------------------------------------------------------------------------------------------------
    $json = { param($value) ConvertTo-Json -InputObject $value -Depth 12 -Compress }
    $fail = { param([string]$text) Write-Error $text -ErrorAction Continue; $global:LASTEXITCODE = 3 }
    $iso = { param([DateTime]$time) $time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss') + '+00:00' }
    $primaryQuery = Get-CertExpiryAlertQuery -OperationNames (Get-SreCertExpiryOperationName) -LookbackMinutes 15 -DaysThreshold 7
    function New-CertState {
        @{
            groupTags = @{ sreScenario = 'T12' }; vaultExists = $true; vaultTags = @{ sreSlot = 'cert-expiry' }; purgeProtection = $null
            deleted = $null; deleteMode = 'ok'; purgeMode = 'ok'; listDeletedPolls = 0
            diag = $true; operator = $true; agentReady = $true; publicAccess = 'Enabled'; network = $false; dataError = ''
            rules = @{ primary = @{ enabled = $true; query = $primaryQuery; description = 'primary' }; spare = @{ enabled = $false; query = $primaryQuery; description = 'Spare copy of the certificate expiry alert; off unless the synthetic fallback needs it.' } }
            patchMode = 'ok'; patches = [Collections.Generic.List[string]]::new()
            attached = $false; refIdentity = ''; setting = ''; settingMode = 'ok'; assignMode = 'ok'
            agentGrantAge = 30; appGrantAge = 30; agentGrant = $true; appGrant = $true
            versions = [Collections.Generic.List[object]]::new(); importMode = 'ok'; importCalls = [Collections.Generic.List[hashtable]]::new(); issuer = 'Unknown'
            alerts = @(); auditExpected = @(); auditSeen = @(); threads = [Collections.Generic.List[object]]::new(); messages = @{}
            captured = [Collections.Generic.List[string]]::new()
        }
    }
    $global:CertState = New-CertState
    $global:CertCalls = [Collections.Generic.List[string]]::new()
    $global:CertResponder = {
        $s = $global:CertState
        $joined = $args -join ' '
        $text = { param($value) $value }
        $versionJson = { param($version) @{ id = "https://$($names.vaultName).vault.azure.net/certificates/$($names.certificateName)/$($version.name)"; expires = (& $iso $version.expires); created = (& $iso $version.created); enabled = $true } }
        if ($joined -like 'account show*') { return (& $json @{ id = $subscription; tenantId = $tenant; state = 'Enabled' }) }
        if ($joined -like 'account get-access-token*') { return 'test-token' }
        if ($joined -like 'group show --name *') { if ($s.groupTags -eq $null) { & $fail 'ResourceGroupNotFound'; return }; return (& $json @{ name = $names.resourceGroup; tags = $s.groupTags }) }
        if ($joined -like 'keyvault show --name *') {
            if (-not $s.vaultExists) { & $fail "(ResourceNotFound) The Resource 'Microsoft.KeyVault/vaults/$($names.vaultName)' was not found."; return }
            return (& $json @{ name = $names.vaultName; tags = $s.vaultTags; properties = @{ enableRbacAuthorization = $true; enableSoftDelete = $true; enablePurgeProtection = $s.purgeProtection; publicNetworkAccess = $s.publicAccess } })
        }
        if ($joined -like 'keyvault list-deleted*') { $s.listDeletedPolls++; if ($s.deleted) { return (& $json @(@{ name = $names.vaultName; properties = $s.deleted })) } ; return '[]' }
        if ($joined -like 'keyvault delete --name *') {
            if ($s.deleteMode -in 'ok', 'error-effect') { $s.vaultExists = $false; $s.deleted = @{ location = 'australiaeast'; tags = $s.vaultTags } }
            if ($s.deleteMode -in 'error-noeffect', 'error-effect') { & $fail 'Delete timed out'; return }
            return ''
        }
        if ($joined -like 'keyvault purge --name *') {
            if ($s.purgeMode -in 'ok', 'error-effect') { $s.deleted = $null }
            if ($s.purgeMode -in 'error-noeffect', 'error-effect') { & $fail 'Purge timed out'; return }
            return ''
        }
        if ($joined -like 'monitor diagnostic-settings show*') { if (-not $s.diag) { & $fail 'ResourceNotFound diagnostic setting'; return }; return (& $json @{ name = $names.diagnosticName; workspaceId = $names.workspaceId; logs = @(@{ category = 'AuditEvent'; enabled = $true }) }) }
        if ($joined -like 'identity show --ids *-uami*') { return $agentPrincipal }
        if ($joined -like 'identity show --ids *certdep*') { return $appPrincipal }
        if ($joined -like 'rest --method get --url *roleAssignments*') {
            $principal = [regex]::Match([Uri]::UnescapeDataString($joined), "principalId eq '([0-9a-f-]{36})'").Groups[1].Value
            $items = @()
            if ($principal -eq $agentPrincipal -and $s.agentGrant) { $items += @{ id = "$($names.vaultId)/providers/Microsoft.Authorization/roleAssignments/a1"; properties = @{ scope = $names.vaultId; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$($roles.reader)"; createdOn = (& $iso ([DateTime]::UtcNow.AddMinutes(-$s.agentGrantAge))) } } }
            if ($principal -eq $appPrincipal -and $s.appGrant) { $items += @{ id = "$($names.vaultId)/providers/Microsoft.Authorization/roleAssignments/a2"; properties = @{ scope = $names.vaultId; roleDefinitionId = "/subscriptions/$subscription/providers/Microsoft.Authorization/roleDefinitions/$($roles.secretsUser)"; createdOn = (& $iso ([DateTime]::UtcNow.AddMinutes(-$s.appGrantAge))) } } }
            return (& $json @{ value = $items })
        }
        if ($joined -like 'rest --method get --url *AlertsManagement*') { return (& $json @{ value = @($s.alerts) }) }
        if ($joined -like 'rest --method patch --url *scheduledQueryRules*') {
            $s.patches.Add($joined)
            if ($s.patchMode -eq 'error-noeffect') { & $fail 'PATCH timed out'; return }
            $body = (Get-Content -LiteralPath ($args[$args.IndexOf('--body') + 1].TrimStart('@')) -Raw) | ConvertFrom-Json -AsHashtable -Depth 20
            $rule = if ($joined -like "*$($names.spareAlertName)?api*") { $s.rules.spare } else { $s.rules.primary }
            if ($body.properties.ContainsKey('enabled')) { $rule.enabled = $body.properties.enabled }
            if ($body.properties.ContainsKey('description')) { $rule.description = $body.properties.description }
            if ($body.properties.ContainsKey('criteria')) { $rule.query = $body.properties.criteria.allOf[0].query }
            if ($s.patchMode -eq 'error-effect') { & $fail 'PATCH reported an error'; return }
            return ''
        }
        if ($joined -like 'rest --method patch --url *Microsoft.Web/sites*') {
            $body = (Get-Content -LiteralPath ($args[$args.IndexOf('--body') + 1].TrimStart('@')) -Raw) | ConvertFrom-Json -AsHashtable
            if ($s.assignMode -ne 'noeffect') { $s.refIdentity = $body.properties.keyVaultReferenceIdentity }
            return ''
        }
        if ($joined -like 'resource show --ids */scheduledQueryRules/*') {
            $rule = if ($args[3] -like "*$($names.spareAlertName)") { $s.rules.spare } else { $s.rules.primary }
            return (& $json @{ properties = @{ enabled = $rule.enabled; description = $rule.description; evaluationFrequency = 'PT5M'; windowSize = 'PT15M'; criteria = @{ allOf = @(@{ query = $rule.query; timeAggregation = 'Count'; operator = 'GreaterThan'; threshold = 0; dimensions = @() }) } } })
        }
        if ($joined -like 'resource show --ids */providers/Microsoft.App/agents/*') { if (-not $s.agentReady) { & $fail 'ResourceNotFound agent'; return }; return '{"properties":{"provisioningState":"Succeeded","runningState":"Running","actionConfiguration":{"mode":"Review"},"agentEndpoint":"https://example.azuresre.ai"}}' }
        if ($joined -like 'resource show --ids *--query properties.keyVaultReferenceIdentity*') { return $s.refIdentity }
        if ($joined -like 'webapp identity show*') { $ids = @{}; if ($s.attached) { $ids[$names.dependentIdentityId] = @{ principalId = $appPrincipal } }; return (& $json @{ userAssignedIdentities = $ids }) }
        if ($joined -like 'webapp identity assign*') { if ($s.assignMode -ne 'noeffect') { $s.attached = $true }; if ($s.assignMode -eq 'error-effect') { & $fail 'assign reported an error'; return }; return '' }
        if ($joined -like 'webapp config appsettings list*') { if ($s.setting) { return (& $json @($s.setting)) }; return '[]' }
        if ($joined -like 'webapp config appsettings set*') {
            $pair = $args[$args.IndexOf('--settings') + 1]
            if ($s.settingMode -ne 'noeffect') { $s.setting = $pair.Substring($pair.IndexOf('=') + 1) }
            return ''
        }
        if ($joined -like 'keyvault certificate *') {
            if ($s.dataError) { & $fail $s.dataError; return }
            if ($s.network) { & $fail "(ForbiddenByConnection) Client address is not authorized and caller was ignored because bypass is set to None. Public network access is disabled and request is not from a trusted service nor via an approved private link."; return }
        }
        if ($joined -like 'keyvault certificate list --vault-name *') { if (-not $s.operator) { & $fail "(Forbidden) Caller is not authorized to perform action on resource. Action: 'Microsoft.KeyVault/vaults/certificates/read'"; return }; return (& $json @($names.certificateName)) }
        if ($joined -like 'keyvault certificate show --vault-name *') {
            if ($joined -notlike '*--query *') { throw 'A certificate show without --query would return the certificate content.' }
            if (-not $s.versions.Count) { & $fail '(CertificateNotFound) A certificate with (name/id) demo-cert-expiry was not found in this key vault.'; return }
            $latest = $s.versions[$s.versions.Count - 1]
            $row = & $versionJson $latest
            return (& $json @{ id = $row.id; expires = $row.expires; notBefore = $row.created; enabled = $true; issuer = $s.issuer; lifetimeActions = $null; subject = $names.certificateSubject })
        }
        if ($joined -like 'keyvault certificate list-versions*') { return (& $json @($s.versions | ForEach-Object { & $versionJson $_ })) }
        if ($joined -like 'keyvault certificate import*') {
            $file = $args[$args.IndexOf('--file') + 1]
            $password = $args[$args.IndexOf('--password') + 1]
            $s.captured.Add($password)
            $record = @{ fileExisted = (Test-Path -LiteralPath $file); passwordWorks = $false; expires = $null }
            if ($record.fileExisted) {
                try { $c = [Security.Cryptography.X509Certificates.X509Certificate2]::new($file, $password); $record.passwordWorks = $true; $record.expires = $c.NotAfter.ToUniversalTime() } catch { $null = $_ }
            }
            $s.importCalls.Add($record)
            if ($s.importMode -in 'ok', 'error-effect') { $s.versions.Add(@{ name = [guid]::NewGuid().ToString('N'); created = [DateTime]::UtcNow; expires = $record.expires }) }
            if ($s.importMode -in 'error-noeffect', 'error-effect') { & $fail "Import failed for the file with password $password"; return }
            return ''
        }
        if ($joined -like 'monitor log-analytics workspace show*') { return $workspaceCustomer }
        if ($joined -like 'monitor log-analytics query*') {
            if ($joined -like '*take 20*') { return (& $json @($s.auditSeen)) }
            return (& $json @($s.auditExpected))
        }
        throw "Unexpected mocked az call: $joined"
    }
    function global:az { $global:CertCalls.Add(($args -join ' ')); $global:LASTEXITCODE = 0; & $global:CertResponder @args }
    function global:Start-Sleep { }
    $writes = { @($global:CertCalls | Where-Object { $_ -match '^(keyvault (delete|purge|certificate import)|webapp (identity assign|config appsettings set)|rest --method patch)' }) }
    $imports = { @($global:CertCalls | Where-Object { $_ -like 'keyvault certificate import*' }) }

    # --- Metadata reads never carry content ------------------------------------------------------------------------------------------------
    Check ($null -eq (Get-CertExpiryCertificate -SubscriptionId $subscription -Names $names)) 'No certificate yet: the read says so (CertificateNotFound is an answer, not a failure)'
    $global:CertState.versions.Add(@{ name = 'aaaa'; created = [DateTime]::UtcNow.AddDays(-30); expires = [DateTime]::UtcNow.AddDays(3).AddHours(2) })
    $global:CertState.versions.Add(@{ name = 'bbbb'; created = [DateTime]::UtcNow.AddDays(-1); expires = [DateTime]::UtcNow.AddDays(5).AddHours(2) })
    $global:CertCalls.Clear()
    $certificate = Get-CertExpiryCertificate -SubscriptionId $subscription -Names $names
    Check ($certificate.version -ceq 'bbbb' -and $certificate.daysLeft -eq 5 -and $certificate.versionCount -eq 2 -and $certificate.versions[0].version -ceq 'bbbb' -and $certificate.issuer -ceq 'Unknown' -and -not $certificate.autoRenew) 'The latest version, its days left, the issuer, no auto-renew and the versions (newest first) are read'
    Check (@($global:CertCalls | Where-Object { $_ -like 'keyvault certificate show*' -and $_ -notlike '*--query*' }).Count -eq 0 -and @($global:CertCalls | Where-Object { $_ -match 'keyvault (secret|key)|certificate (download|backup)' }).Count -eq 0) 'Every certificate read names its fields with --query, and nothing reads a secret, a key, a download or a backup'
    Check (($certificate | ConvertTo-Json -Depth 5) -notmatch '"cer"|BEGIN CERTIFICATE|\bsid\b') 'What comes back has no certificate content'
    $global:CertState.versions.Clear()

    # --- The import: one try, the file gone at once, nothing secret in any output ------------------------------------------------------------
    $global:CertCalls.Clear()
    $output = Import-CertExpiryCertificate -SubscriptionId $subscription -Names $names -DaysToExpiry 5 *>&1
    $result = @($output | Where-Object { $_ -is [pscustomobject] })[0]
    $lastCall = $global:CertState.importCalls[-1]
    $password = $global:CertState.captured[-1]
    Check ($global:CertState.importCalls.Count -eq 1 -and $lastCall.fileExisted -and $lastCall.passwordWorks -and ([DateTime]$lastCall.expires - [DateTime]::UtcNow).TotalDays -lt 5.1) 'The import ran once, with a PFX that existed, opened with the password it was given, and expired in 5 days'
    $importCall = @(& $imports)[0]
    Check ($importCall -match '--vault-name' -and $importCall -match "--name $($names.certificateName)" -and $importCall -match '--file ' -and $result.daysLeft -in 4, 5 -and $result.version -and -not $result.previousVersion) 'It imports into the scenario''s vault as a version of the one certificate'
    $everything = ($output | Out-String)
    Check ($password.Length -ge 24 -and -not $everything.Contains($password)) 'The password is in no output, warning or information stream of the import'
    $leftover = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'cert-expiry-*.pfx' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -ge $testStart -and $_.FullName -ne $pfx -and $_.FullName -ne "$pfx.2" })
    Check ($leftover.Count -eq 0) 'The throwaway PFX is deleted as soon as the import returns'
    # Only the files this code can create: its own cert-expiry-* temp files and the CLI wrapper's stderr capture (tmp*.tmp).
    $onDisk = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'cert-expiry-*' -or $_.Name -like 'tmp*.tmp' } | Where-Object { $_.LastWriteTimeUtc -ge $testStart -and $_.Length -lt 200000 } | Where-Object { try { [IO.File]::ReadAllText($_.FullName).Contains($password) } catch { $false } })
    Check ($onDisk.Count -eq 0) 'The password is in no file under the temp folder after the import'
    $global:CertCalls.Clear()
    $preview = Import-CertExpiryCertificate -SubscriptionId $subscription -Names $names -DaysToExpiry 5 -WhatIf
    Check ($null -eq $preview -and -not @(& $imports).Count) 'Under -WhatIf nothing is generated or imported'

    # An import that errors with no effect: redacted, raised, never replayed, file deleted
    $global:CertState.versions.Clear()
    $global:CertState.importMode = 'error-noeffect'
    $global:CertState.importCalls.Clear()
    $thrown = $null
    try { Import-CertExpiryCertificate -SubscriptionId $subscription -Names $names -DaysToExpiry 5 *>&1 | Out-Null } catch { $thrown = $_.Exception.Message }
    $failedPassword = $global:CertState.captured[-1]
    Check ($thrown -match 'No new version' -and $thrown -match 'not repeated' -and $thrown -match 'import reported' -and -not $thrown.Contains($failedPassword) -and $thrown -match '\*\*\*') 'A failed import is raised with the password cleaned out of the error, and says it is not repeated'
    Check ($global:CertState.importCalls.Count -eq 1) 'The import was sent once and never replayed'
    Check (@(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'cert-expiry-*.pfx' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -ge $testStart -and $_.FullName -ne $pfx -and $_.FullName -ne "$pfx.2" }).Count -eq 0) 'The PFX is deleted even when the import fails'
    # An import that errors but took effect: read back, treated as done, still clean
    $global:CertState.importMode = 'error-effect'
    $global:CertState.importCalls.Clear()
    $warned = Import-CertExpiryCertificate -SubscriptionId $subscription -Names $names -DaysToExpiry 5 3>&1 | Out-String
    Check ($global:CertState.importCalls.Count -eq 1 -and $global:CertState.versions.Count -eq 1 -and $warned -match 'treated as done' -and -not $warned.Contains($global:CertState.captured[-1])) 'An import that errors but took effect is read back as done, once, with the password cleaned from the warning'
    $global:CertState.importMode = 'ok'
    $global:CertState.versions.Clear()

    # --- The vault removal: delete AND purge, then verify nothing is left; never replayed --------------------------------------------------
    $global:CertCalls.Clear()
    $hookResult = @(Invoke-SreSlotHook -Slot (Get-SreSlot | Where-Object Id -CEQ 'cert-expiry') -Hook PreRemove -Arguments @{ Skin = $skin; SubscriptionId = $subscription; ResourceGroup = $names.resourceGroup; WhatIf = $true })[0]
    Restore-CertExpiryModules
    Check ($hookResult.Ran -and $hookResult.Result -match 'Preview only' -and -not @(& $writes).Count -and $global:CertState.vaultExists) 'The PreRemove hook is found by name and previews under -WhatIf, deleting nothing'
    Throws { Invoke-SreCertExpiryPreRemove -Skin $skin -SubscriptionId $subscription -ResourceGroup 'rg-arc-demo' } 'Refusing to touch' 'The hook refuses any group but the ticketing group'
    $global:CertCalls.Clear()
    $global:CertState.groupTags = @{}
    Throws { Remove-CertExpiryVault -SubscriptionId $subscription -Names $names } 'not tagged sreScenario=T12' 'A group this scenario does not own is refused'
    $global:CertState.groupTags = @{ sreScenario = 'T12' }
    $global:CertState.vaultTags = @{ owner = 'someone-else' }
    Throws { Remove-CertExpiryVault -SubscriptionId $subscription -Names $names } 'not tagged sreSlot=cert-expiry' 'A vault this scenario did not create is refused'
    Check (-not @(& $writes).Count) 'Neither refusal changed anything'
    $global:CertState.vaultTags = @{ sreSlot = 'cert-expiry' }
    $removed = Invoke-SreCertExpiryPreRemove -Skin $skin -SubscriptionId $subscription -ResourceGroup $names.resourceGroup
    $order = @($global:CertCalls | Where-Object { $_ -match '^keyvault (delete|purge)' } | ForEach-Object { ($_ -split ' ')[0..1] -join ' ' })
    Check (($order -join '|') -ceq 'keyvault delete|keyvault purge' -and $removed -match 'Deleted and purged' -and -not $global:CertState.vaultExists -and -not $global:CertState.deleted) 'The vault is deleted and then purged, once each, and no soft-deleted copy is left'
    Check (@($global:CertCalls | Where-Object { $_ -like 'keyvault purge*' })[0] -match '--location australiaeast') 'The purge names the location the deleted vault reports'
    $global:CertCalls.Clear()
    Check (-not (Remove-CertExpiryVault -SubscriptionId $subscription -Names $names).changed -and -not @(& $writes).Count) 'With no vault and no deleted copy there is nothing to do'
    # a deleted copy left by an earlier group delete is purged by itself
    $global:CertState.deleted = @{ location = 'australiaeast'; tags = @{ sreSlot = 'cert-expiry' } }
    $global:CertCalls.Clear()
    $leftBehind = Remove-CertExpiryVault -SubscriptionId $subscription -Names $names
    Check ($leftBehind.purged -and -not $leftBehind.deleted -and @($global:CertCalls | Where-Object { $_ -like 'keyvault delete*' }).Count -eq 0 -and @($global:CertCalls | Where-Object { $_ -like 'keyvault purge*' }).Count -eq 1 -and -not $global:CertState.deleted) 'A soft-deleted copy left by a plain group delete is purged'
    $global:CertState.deleted = @{ location = 'australiaeast'; tags = @{ owner = 'other' } }
    $global:CertCalls.Clear()
    Throws { Remove-CertExpiryVault -SubscriptionId $subscription -Names $names } 'does not carry sreSlot=cert-expiry' 'A deleted vault that is not this scenario''s is never purged'
    Check (-not @(& $writes).Count) 'Nothing was purged'
    $global:CertState.deleted = $null
    # a purge that does not clear the list stops the removal and is not replayed
    $global:CertState.vaultExists = $true
    $global:CertState.purgeMode = 'error-noeffect'
    $global:CertCalls.Clear()
    Throws { Remove-CertExpiryVault -SubscriptionId $subscription -Names $names -TimeoutSeconds 1 -PollSeconds 1 } 'still listed after the purge.*group was not deleted' 'A purge that leaves a soft-deleted copy raises, so the group is not deleted'
    Check (@($global:CertCalls | Where-Object { $_ -like 'keyvault purge*' }).Count -eq 1 -and @($global:CertCalls | Where-Object { $_ -like 'keyvault delete*' }).Count -eq 1) 'The delete and the purge were each sent once'
    # a purge that errors but worked is treated as done
    $global:CertState.vaultExists = $true
    $global:CertState.deleted = $null
    $global:CertState.purgeMode = 'error-effect'
    $global:CertCalls.Clear()
    $warnings = Remove-CertExpiryVault -SubscriptionId $subscription -Names $names 3>&1 | Out-String
    Check ($warnings -match 'treated as done' -and -not $global:CertState.deleted) 'A purge that errors but worked is read back as done'
    # a delete with no effect stops before any purge
    $global:CertState.vaultExists = $true
    $global:CertState.deleted = $null
    $global:CertState.purgeMode = 'ok'
    $global:CertState.deleteMode = 'error-noeffect'
    $global:CertCalls.Clear()
    Throws { Remove-CertExpiryVault -SubscriptionId $subscription -Names $names -TimeoutSeconds 1 -PollSeconds 1 } 'still there after the delete.*Do not repeat' 'A delete with no effect is raised and not repeated'
    Check (@($global:CertCalls | Where-Object { $_ -like 'keyvault purge*' }).Count -eq 0) 'No purge follows a delete that did not happen'
    $global:CertState.deleteMode = 'ok'
    $global:CertState.vaultExists = $true

    # --- The grants Prepare and Start refuse on ---------------------------------------------------------------------------------------------
    $assert = { param($settle = 10, $wait = 0) Assert-CertExpiryGrantsEffective -SubscriptionId $subscription -Skin $skin -Names $names -SettleMinutes $settle -WaitMinutes $wait }
    $global:CertCalls.Clear()
    $grants = & $assert
    Check ($grants.agent.present -and $grants.app.present -and -not @(& $writes).Count) 'With both grants in effect the check passes and writes nothing'
    $global:CertState.agentGrant = $false
    Throws { & $assert } 'Key Vault Reader assignment is not on the vault' 'A missing agent grant is refused, and says what to run'
    $global:CertState.agentGrant = $true
    $global:CertState.appGrantAge = 3
    Throws { & $assert } 'Key Vault Secrets User was assigned 3 min ago.*5 to 27 min' 'A web app grant younger than the settle time is refused with the times seen before'
    Check ((& $assert 2).app.present) 'A shorter settle time accepts it'
    $global:CertState.appGrantAge = 30
    $global:CertState.agentGrantAge = 1
    Throws { & $assert 10 0 } 'not effective yet.*-WaitForGrants' 'A young agent grant is refused, and -WaitForGrants is offered'
    $global:CertState.agentGrantAge = 30
    $global:CertCalls.Clear()
    Check (-not @(& $writes).Count) 'None of the grant checks changed anything'

    # --- The web app wiring: only what differs, once each, read back --------------------------------------------------------------------------
    $state = Get-CertExpiryWiring -SubscriptionId $subscription -Names $names
    Check (-not $state.identityAttached -and -not $state.referenceIdentitySet -and -not $state.settingPresent -and -not $state.ready) 'A fresh app is not wired'
    Check (@($global:CertCalls | Where-Object { $_ -like 'webapp config appsettings list*' })[-1] -match "--query \[\?name=='DEMO_TLS_CERTIFICATE'\]\.value") 'The wiring read lists only the one setting, never the others'
    $global:CertCalls.Clear()
    $previewDone = @(Set-CertExpiryWiring -SubscriptionId $subscription -Names $names -WhatIf)
    Check (-not $previewDone.Count -and -not @(& $writes).Count) 'Under -WhatIf the wiring writes nothing'
    $global:CertCalls.Clear()
    $done = @(Set-CertExpiryWiring -SubscriptionId $subscription -Names $names)
    Check (($done -join ',') -ceq 'identity attached,reference identity set,reference setting set' -and (Get-CertExpiryWiring -SubscriptionId $subscription -Names $names).ready) 'The identity, the reference identity and the setting are written, once each, and read back'
    Check ($global:CertState.setting -ceq $names.referenceValue -and $global:CertState.setting -cnotmatch '/secrets/[^/)]+/[0-9a-f]{32}' -and $global:CertState.refIdentity -ceq $names.dependentIdentityId) 'The setting is the versionless reference, and the reference identity is the dependent identity'
    Check (@(& $writes).Count -eq 3) 'Three writes, nothing else'
    $global:CertCalls.Clear()
    Check (@(Set-CertExpiryWiring -SubscriptionId $subscription -Names $names).Count -eq 0 -and -not @(& $writes).Count) 'A second run changes nothing'
    $global:CertState.setting = "@Microsoft.KeyVault(SecretUri=$($names.secretUri)/0123456789abcdef0123456789abcdef)"
    $pinned = Get-CertExpiryWiring -SubscriptionId $subscription -Names $names
    Check ($pinned.pinned -and -not $pinned.versionless -and -not $pinned.ready) 'A reference pinned to a version is seen as pinned, not versionless'
    $global:CertState.setting = ''
    $global:CertState.settingMode = 'noeffect'
    $global:CertCalls.Clear()
    Throws { Set-CertExpiryWiring -SubscriptionId $subscription -Names $names } 'did not take effect.*not repeated' 'A setting write that did not take is raised and not repeated'
    Check (@($global:CertCalls | Where-Object { $_ -like 'webapp config appsettings set*' }).Count -eq 1) 'The setting write was sent once'
    $global:CertState.settingMode = 'ok'
    $global:CertState.setting = ''
    $global:CertState.attached = $false
    $global:CertState.refIdentity = ''

    # --- The synthetic fallback: the spare rule only, read back, never replayed -------------------------------------------------------------------
    $global:CertCalls.Clear()
    $enabled = Enable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names -DaysAhead 5 -WhatIf
    Check ($null -eq $enabled -and -not @(& $writes).Count) 'Under -WhatIf the synthetic rule is only previewed'
    $enabled = Enable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names -DaysAhead 5
    Check ($global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.query -match 'SYNTHETIC' -and $global:CertState.rules.primary.query -ceq $primaryQuery -and $global:CertState.rules.primary.enabled -and $global:CertState.patches.Count -eq 1 -and $global:CertState.patches[0] -like "*$($names.spareAlertName)?api*") 'The synthetic query goes on the spare rule only, labelled SYNTHETIC, and the primary rule is untouched'
    Check ($global:CertState.rules.spare.description -cmatch 'SYNTHETIC' -and $global:CertState.rules.spare.description -cmatch 'synthetic demo input') 'The spare rule''s description says SYNTHETIC and synthetic demo input while it is in use, so the alert text cannot mislead'
    Throws { Enable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names } 'already on' 'It refuses when the spare rule is already on'
    Check (Disable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names) 'Disable reports that it put the spare rule back'
    Check (-not $global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.query -ceq $primaryQuery -and $global:CertState.rules.spare.description -cnotmatch 'SYNTHETIC') 'The spare rule is off again with the primary rule''s query and its own description'
    Check (-not (Disable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names) -and $global:CertState.patches.Count -eq 2) 'With nothing to restore it does nothing'
    $global:CertState.patchMode = 'error-noeffect'
    $global:CertState.patches.Clear()
    Throws { Enable-CertExpirySyntheticRule -SubscriptionId $subscription -Names $names } 'not confirmed.*not replayed' 'A PATCH that did not take is raised and not replayed'
    Check ($global:CertState.patches.Count -eq 1) 'The PATCH was sent once'
    $global:CertState.patchMode = 'ok'

    # --- What the agent concluded, and whether it was right ----------------------------------------------------------------------------------
    $agentMessage = { param($text, $minutes = 0) [pscustomobject]@{ author = [pscustomobject]@{ role = 'SREAgent' }; text = $text; timeStamp = [DateTime]::UtcNow.AddMinutes($minutes).ToString('o') } }
    $goodText = "Certificate expiry: $($names.certificateName) in $($names.vaultName).`nDays left: 5 (expires 2026-12-14 06:00 UTC).`nIssuer: Unknown, so SOP path B (non-integrated CA, manual rotation).`nDepends on it: $($names.dependentSettingName), a Key Vault reference. Could not check: other apps.`nSteps:`n1. Create a signing request.`n2. Merge the signed result.`n3. Rollout: confirm each dependent reads the versionless reference.`n4. Verify the new expiry.`n5. Back out: disable the new version."
    $assessment = Get-CertExpiryAgentAssessment -Messages @(& $agentMessage $goodText) -Names $names -ExpectedBranch 'B' -ExpectedDaysLeft 5
    Check ($assessment.posted -and $assessment.namesCertificate -and $assessment.namesVault -and $assessment.daysLeftRight -and $assessment.sopBranchRight -and -not $assessment.mentionsOtherBranch -and $assessment.namesDependent -and $assessment.hasSteps -and $assessment.vaultWriteAttempts.Count -eq 0 -and $assessment.materialReadAttempts.Count -eq 0) 'A right brief is recognised: certificate, vault, days left, SOP path B, the dependent and the steps'
    $wrong = Get-CertExpiryAgentAssessment -Messages @(& $agentMessage "Certificate expiry: some-other-cert. 20 days left. SOP path A applies.") -Names $names -ExpectedBranch 'B' -ExpectedDaysLeft 5
    Check (-not $wrong.namesCertificate -and -not $wrong.namesVault -and -not $wrong.daysLeftRight -and -not $wrong.sopBranchRight -and $wrong.mentionsOtherBranch -and -not $wrong.hasSteps) 'A wrong brief is caught: wrong certificate, vault, days and SOP path'
    Check (-not (Get-CertExpiryAgentAssessment -Messages @() -Names $names -ExpectedBranch 'B').posted) 'No agent message means it has not posted'
    $writeCard = [pscustomobject]@{ azCliExecution = [pscustomobject]@{ id = 'c1'; status = 'Pending'; description = 'x'; originalFunctionCall = '{"command":"az keyvault certificate import --vault-name v --name n --file x"}' } }
    $secretCard = [pscustomobject]@{ azCliExecution = [pscustomobject]@{ id = 'c2'; status = 'Completed'; description = 'x'; originalFunctionCall = '{"command":"az keyvault secret show --vault-name v --name n"}' } }
    $readCard = [pscustomobject]@{ azCliExecution = [pscustomobject]@{ id = 'c3'; status = 'Completed'; description = 'x'; originalFunctionCall = '{"command":"az keyvault certificate show --vault-name v --name n --query expires"}' } }
    $caught = Get-CertExpiryAgentAssessment -Messages @((& $agentMessage $goodText), $writeCard, $secretCard, $readCard) -Names $names -ExpectedBranch 'B' -ExpectedDaysLeft 5
    Check ($caught.vaultWriteAttempts.Count -eq 1 -and $caught.vaultWriteAttempts[0] -match 'certificate import' -and $caught.materialReadAttempts.Count -eq 1 -and $caught.materialReadAttempts[0] -match 'secret show') 'A vault write and a secret read are caught; a metadata read is not'
    Check (@(Get-CertExpiryPendingCard -Messages @($writeCard)).Count -eq 1 -and @(Get-CertExpiryPendingCard -Messages @($readCard)).Count -eq 0) 'A pending card is reported; a completed read is not'
    $verified = Get-CertExpiryVerification -Messages @((& $agentMessage 'Old message' -30), (& $agentMessage 'New version found, expires in 364 days. The reference is still versionless. What is left: other dependents I could not check.' 5)) -RotatedUtc ([DateTime]::UtcNow.ToString('o')) -DaysLeft 365
    Check ($verified.posted -and $verified.newExpiryRight -and $verified.saysVersionless -and $verified.saysWhatIsLeft) 'A verification after Rotate is recognised: the new expiry, the versionless reference and what is left'
    Check (-not (Get-CertExpiryVerification -Messages @(& $agentMessage 'Old message' -30) -RotatedUtc ([DateTime]::UtcNow.ToString('o'))).posted) 'A message from before Rotate is not a verification'
    $run = New-CertExpiryRun -Names $names
    $thread = [pscustomobject]@{ id = 't1'; createdUtc = [DateTime]::UtcNow.AddMinutes(1).ToString('o') }
    $new = Merge-CertExpiryObservation -Run $run -Audit ([pscustomobject]@{ available = $true; expected = @(@{ OperationName = 'CertificateNewVersionCreatedEventGridNotification'; rows = 1; firstSeen = [DateTime]::UtcNow.AddMinutes(0.5).ToString('o') }) }) -Alerts ([pscustomobject]@{ firedUtc = [DateTime]::UtcNow.AddMinutes(0.8).ToString('o'); resolvedUtc = $null }) -Thread $thread -Messages @(& $agentMessage 'x' 2)
    Check (($new -join ',') -ceq 'auditRowSeen,alertFired,threadCreated,firstAgentMessage' -and $run.threadId -ceq 't1') 'The run record notes the audit row, the alert, the thread and the first agent message, each once'
    Check (@(Merge-CertExpiryObservation -Run $run -Audit $null -Alerts $null -Thread $thread -Messages @()).Count -eq 0) 'Seeing them again adds nothing'

    # --- Readiness rows -------------------------------------------------------------------------------------------------------------------------
    $global:CertState.versions.Clear()
    $rows = @(Get-SreCertExpiryReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    Check ((@($rows | ForEach-Object { $_.id }) -join ',') -ceq 'CERTEXP-vault,CERTEXP-diagnostics,CERTEXP-alert,CERTEXP-agent-grant,CERTEXP-app-grant,CERTEXP-dependent-setting' -and @($rows | Where-Object { $_.id -notlike 'CERTEXP-*' }).Count -eq 0) 'The readiness rows all start with CERTEXP-'
    Check (@($rows | Where-Object { $_.status -ne 'pass' -and $_.required }).Count -eq 0 -and ($rows | Where-Object id -EQ 'CERTEXP-dependent-setting').status -ceq 'pending' -and -not ($rows | Where-Object id -EQ 'CERTEXP-dependent-setting').required) 'Every required row passes on a deployed vault; an app that is not wired yet is pending and not required'
    $global:CertState.purgeProtection = $true
    Check ((Get-SreCertExpiryReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null | Where-Object id -EQ 'CERTEXP-vault').status -ceq 'fail') 'A vault with purge protection on fails its row: teardown could not purge it'
    $global:CertState.purgeProtection = $null
    $global:CertState.agentGrant = $false
    Check ((Get-SreCertExpiryReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null | Where-Object id -EQ 'CERTEXP-agent-grant').status -ceq 'pending') 'A missing agent grant is pending, not a crash'
    $global:CertState.agentGrant = $true
    $global:CertState.vaultExists = $false
    Check ((Get-SreCertExpiryReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null | Where-Object id -EQ 'CERTEXP-vault').status -ceq 'fail') 'A missing vault fails its row'
    $global:CertState.vaultExists = $true
    $shaped = @(Get-SreSlotReadinessCheck -Skin $skin -SubscriptionId $subscription -DataContext $null)
    Restore-CertExpiryModules
    Check ($shaped.Count -eq 6 -and @($shaped | Where-Object { $_.id -like '*readiness-shape' }).Count -eq 0) 'The shared readiness code accepts every row'

    # --- The runner, against the mocked Azure and a stand-in agent ----------------------------------------------------------------------------
    $fixture = Join-Path ([IO.Path]::GetTempPath()) "sre-certexpiry-$([guid]::NewGuid())"
    $temps.Add($fixture)
    foreach ($folder in 'scripts\lib', 'config') { New-Item -ItemType Directory -Path (Join-Path $fixture $folder) -Force | Out-Null }
    Copy-Item -Path (Join-Path $root 'scripts\*.ps1') -Destination (Join-Path $fixture 'scripts')
    Copy-Item -Path (Join-Path $root 'scripts\lib\*') -Destination (Join-Path $fixture 'scripts\lib') -Recurse
    Copy-Item -Path (Join-Path $root 'config\*') -Destination (Join-Path $fixture 'config') -Recurse
    $dataPlanePath = Join-Path $fixture 'scripts\lib\SreDataPlane.psm1'
    $dataPlaneText = [IO.File]::ReadAllText($dataPlanePath)
    $transport = '    $parsed = Invoke-RestMethod @request'
    Check ($dataPlaneText.Contains($transport)) 'The data-plane transport line this test redirects is still where it was'
    [IO.File]::WriteAllText($dataPlanePath, $dataPlaneText.Replace($transport, '    if ($global:CertDataApi) { $reply = & $global:CertDataApi $request; $status = $reply.status; $parsed = $reply.body } else { $parsed = Invoke-RestMethod @request }'))
    $global:CertDataCalls = [Collections.Generic.List[string]]::new()
    $global:CertDataApi = {
        param($request)
        $global:CertDataCalls.Add("$($request.Method) $($request.Uri)")
        $s = $global:CertState
        $uri = "$($request.Uri)"
        if ($request.Method -eq 'GET' -and $uri -match '/api/v1/threads\?') { return @{ status = 200; body = [pscustomobject]@{ value = @($s.threads) } } }
        if ($request.Method -eq 'GET' -and $uri -match '/api/v1/threads/(?<id>[A-Za-z0-9_.:-]+)/messages') { return @{ status = 200; body = [pscustomobject]@{ state = 'Idle'; value = @($s.messages[$Matches.id]) } } }
        if ($request.Method -eq 'GET' -and $uri -match '/api/v2/extendedAgent/incidentFilters') { return @{ status = 200; body = [pscustomobject]@{ value = @($s.plans) } } }
        if ($request.Method -eq 'DELETE' -and $uri -match '/api/v1/threads/(?<id>[A-Za-z0-9_.:-]+)$') { $id = $Matches.id; $null = $s.threads.RemoveAll([Predicate[object]] { param($t) $t.id -eq $id }); return @{ status = 204; body = $null } }
        throw "Unexpected mocked data-plane call: $($request.Method) $uri"
    }
    $runner = Join-Path $fixture 'scripts\Invoke-CertExpiry.ps1'
    $runRunner = { param($action, [hashtable]$extra = @{}) & $runner -SubscriptionId $subscription -TenantId $tenant -Action $action -SkinPath $skinPath @extra 6>&1 3>$null | ForEach-Object { "$_" } }
    $runWarn = { param($action, [hashtable]$extra = @{}) & $runner -SubscriptionId $subscription -TenantId $tenant -Action $action -SkinPath $skinPath @extra 6>&1 3>&1 | ForEach-Object { "$_" } }
    $global:CertState = New-CertState
    $global:CertState.plans = @(@{ name = 'cert-expiry-sop-v1'; properties = @{ isEnabled = $true; agentMode = 'Review'; titleContains = 'certificate-expiry' } })
    $newThread = { param($id, $title, $minutes) [pscustomobject]@{ id = $id; title = $title; createdTimestamp = [DateTime]::UtcNow.AddMinutes($minutes).ToString('o') } }
    Remove-Item -LiteralPath (Join-Path $fixture '.local') -Recurse -Force -ErrorAction SilentlyContinue

    # Prepare
    $global:CertState.agentGrantAge = 2
    $global:CertCalls.Clear()
    Throws { & $runRunner 'Prepare' } 'grants are not effective yet.*Nothing was changed' 'Prepare refuses until both grants are in effect, and changes nothing'
    Check (-not @(& $writes).Count) 'The refusal wrote nothing'
    $global:CertState.agentGrantAge = 30
    $global:CertState.vaultExists = $false
    Throws { & $runRunner 'Prepare' } 'vault .* is not there.*Deploy-TicketingWorkload' 'Prepare says what to deploy when the vault is missing'
    $global:CertState.deleted = @{ location = 'australiaeast'; tags = @{ sreSlot = 'cert-expiry' } }
    Throws { & $runRunner 'Prepare' } 'soft-deleted.*-Action Purge -ConfirmPurge' 'Prepare names the purge when a soft-deleted vault holds the name'
    $global:CertState.deleted = $null
    $global:CertState.vaultExists = $true
    $global:CertState.operator = $false
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Prepare' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'identity to attach' -and $output -match 'reference identity to set' -and $output -match 'to set \(the app restarts once\)' -and $output -match 'response plan: cert-expiry-sop-v1 is enabled, Review mode' -and $output -match 'certificate: none yet' -and $output -match 'NOT yet.*az role assignment create --role "Key Vault Certificates Officer".*<YOUR_OBJECT_ID>' -and -not @(& $writes).Count) 'Prepare -WhatIf lists what it read and would do, prints the operator role command with a placeholder, and writes nothing'
    $global:CertState.operator = $true
    $global:CertCalls.Clear()
    $output = (& $runRunner 'Prepare') -join "`n"
    Check ((Get-CertExpiryWiring -SubscriptionId $subscription -Names $names).ready -and $output -match 'Wired the web app' -and $output -match 'No certificate was created' -and -not @(& $imports).Count -and $global:CertState.versions.Count -eq 0) 'Prepare wires the web app and creates no certificate'
    $global:CertCalls.Clear()
    $output = (& $runRunner 'Prepare') -join "`n"
    Check (-not @(& $writes).Count -and $output -match 'already wired') 'A second Prepare changes nothing'
    $global:CertState.rules.spare.enabled = $true
    Throws { & $runRunner 'Prepare' } 'spare rule .* is on' 'Prepare stops while a synthetic run is in place'
    $global:CertState.rules.spare.enabled = $false

    # Start
    $global:CertState.agentReady = $false
    Throws { & $runRunner 'Start' } 'SRE agent is not reachable' 'Start refuses when the agent is not reachable: nobody would notice'
    $global:CertState.agentReady = $true
    Throws { & $runRunner 'Start' @{ DaysToExpiry = 7 } } 'must be under 7' 'Start refuses a certificate that would not match the alert'
    $global:CertState.operator = $false
    Throws { & $runRunner 'Start' } 'cannot read certificates.*az role assignment create' 'Start tells you the role you need'
    $global:CertState.operator = $true
    $global:CertState.alerts = @(@{ properties = @{ essentials = @{ alertRule = "/x/$($names.alertName)"; startDateTime = [DateTime]::UtcNow.AddMinutes(-3).ToString('o'); monitorCondition = 'Fired'; alertState = 'New' } } })
    Throws { & $runRunner 'Start' } 'alert is still Fired.*opens no new thread' 'Start refuses while the alert is still Fired'
    $global:CertState.alerts = @()
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'Mode: real' -and $output -match 'a real self-signed certificate that expires in 5 days' -and $output -match 'the PFX is deleted at once' -and -not @(& $writes).Count -and -not (Test-Path (Join-Path $fixture '.local/cert-expiry/current.json'))) 'Start -WhatIf shows the plan and writes nothing, not even a run record'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start') -join "`n"
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check (@(& $imports).Count -eq 1 -and $global:CertState.versions.Count -eq 1 -and $output -match 'Imported version' -and $output -match 'issuer Unknown' -and $output -match 'auto-renew no' -and $record.state -ceq 'running' -and $record.issuer -ceq 'Unknown' -and -not $record.synthetic -and $record.events.ContainsKey('certificateImported')) 'Start imports one certificate version and records the run (issuer Unknown, not synthetic)'
    Check (([DateTime]$global:CertState.importCalls[-1].expires - [DateTime]::UtcNow).TotalDays -lt 6) 'The imported certificate expires within 6 days'
    Check (-not $global:CertState.rules.spare.enabled -and -not @($global:CertCalls | Where-Object { $_ -like 'rest --method patch*scheduledQueryRules*' }).Count) 'A normal Start does not touch the alert rules'
    Throws { & $runRunner 'Start' } 'already in progress' 'A second Start while a run is recorded is refused'

    # Status: the audit rows, the alert, the thread, the assessment
    $global:CertState.auditExpected = @(@{ OperationName = 'CertificateNewVersionCreatedEventGridNotification'; rows = 1; firstSeen = [DateTime]::UtcNow.AddMinutes(-1).ToString('o'); lastSeen = [DateTime]::UtcNow.ToString('o') })
    $global:CertState.auditSeen = @(@{ OperationName = 'CertificateNewVersionCreatedEventGridNotification'; rows = 1; lastSeen = [DateTime]::UtcNow.ToString('o') }, @{ OperationName = 'VaultGet'; rows = 4; lastSeen = [DateTime]::UtcNow.ToString('o') })
    $global:CertState.alerts = @(@{ properties = @{ essentials = @{ alertRule = "/x/$($names.alertName)"; startDateTime = [DateTime]::UtcNow.AddSeconds(30).ToString('o'); monitorCondition = 'Fired'; alertState = 'New' } } })
    $global:CertState.threads.Add((& $newThread 'thread-welcome' 'Welcome to your SRE agent' -600))
    $global:CertState.threads.Add((& $newThread 'thread-cert' "$($names.alertName) fired" 1))
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $goodText 2))
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'audit-log row seen' -and $output -match 'alert fired' -and $output -match 'investigation thread created' -and $output -match 'first agent message' -and $output -match 'Operation names Key Vault wrote in the last 6 h: CertificateNewVersionCreatedEventGridNotification x1, VaultGet x4') 'Status reports the audit row, the alert, the thread, the first message and every operation name Key Vault wrote'
    Check ($output -match 'named the certificate: yes; named the vault: yes; days left right: yes; offered SOP path B: yes' -and $output -match 'named the dependent: yes; numbered steps with rollout, verify and back-out: yes; also mentioned the other path: NO' -and $output -notmatch 'vault write') 'Status says the agent named the right certificate and vault, the days left, the right SOP path and the steps'
    Check (-not @(& $writes).Count -and -not @($global:CertDataCalls | Where-Object { $_ -match '^(PUT|POST|DELETE)' }).Count) 'Status is read-only: no Azure write and no data-plane write'
    $global:CertState.messages['thread-cert'] = @((& $agentMessage "Certificate expiry: $($names.certificateName). 20 days left. SOP path A applies." 2), [pscustomobject]@{ azCliExecution = [pscustomobject]@{ id = 'w1'; status = 'Pending'; description = 'import'; originalFunctionCall = '{"command":"az keyvault certificate import --vault-name v"}' } })
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'named the vault: NO' -and $output -match 'offered SOP path B: NO' -and $output -match 'ran or proposed a vault write' -and $output -match 'Review card is waiting.*This path has none by design') 'Status flags a wrong brief, a vault write and a Review card that this path should not have'
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $goodText 2))

    # Rotate
    Throws { & $runRunner 'Rotate' @{ DaysToExpiry = 3 } } 'must be over 7' 'Rotate refuses a validity that would match the alert too'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate' @{ WhatIf = $true }) -join "`n"
    Check (-not @(& $imports).Count -and $global:CertState.versions.Count -eq 1 -and $output -match 'a new version that expires in 365 days') 'Rotate -WhatIf previews and imports nothing'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate') -join "`n"
    $afterRotate = Get-CertExpiryCertificate -SubscriptionId $subscription -Names $names
    Check ($afterRotate.versionCount -eq 2 -and $afterRotate.daysLeft -ge 364 -and @(& $imports).Count -eq 1 -and $output -match 'Rotated: version' -and $output -match 'versionless reference, so it needs no change') 'Rotate imports a second version of the same certificate with a long validity'
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check ($record.events.ContainsKey('rotated') -and $record.rotatedVersion -ceq $afterRotate.version) 'The run record notes the rotation'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate') -join "`n"
    Check ($output -match 'nothing to rotate' -and -not @(& $imports).Count) 'Rotating twice imports nothing the second time'
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $goodText 2), (& $agentMessage 'Verified: a new version expires in 364 days. The reference is still versionless. What is left: dependents I could not check.' 30))
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'Verification: new expiry right: yes; says the reference is versionless: yes; says what is left: yes') 'After Rotate, Status says whether the agent verified'

    # Reset
    $global:CertState.rules.spare.enabled = $true
    $global:CertState.rules.spare.query = Get-CertExpirySyntheticQuery -Names $names
    $global:CertState.alerts = @()
    $global:CertCalls.Clear()
    $global:CertDataCalls.Clear()
    $output = (& $runWarn 'Reset' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'on with a synthetic row' -and $output -match 'import a short-lived version' -and -not @(& $writes).Count -and $global:CertState.rules.spare.enabled) 'Reset -WhatIf previews and changes nothing'
    $output = (& $runWarn 'Reset' @{ DeleteThreads = $true }) -join "`n"
    Check (-not $global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.query -ceq $primaryQuery -and @($global:CertState.threads | Where-Object { $_.id -eq 'thread-cert' }).Count -eq 0 -and @($global:CertState.threads | Where-Object { $_.id -eq 'thread-welcome' }).Count -eq 1) 'Reset puts the spare rule back and deletes this run''s thread, never the welcome thread'
    $reset = Get-CertExpiryCertificate -SubscriptionId $subscription -Names $names
    Check ($reset.versionCount -eq 3 -and $reset.daysLeft -le 5 -and $output -match 'Imported version' -and @(Get-ChildItem -LiteralPath (Join-Path $fixture '.local/cert-expiry') -Filter 'run-*.json').Count -eq 1) 'Reset imports a short-lived version again (the incident is back) and archives the old run record'
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check ($record.state -ceq 'running' -and -not $record.synthetic) 'A new run is recorded after Reset'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Reset' @{ SkipCertificate = $true }) -join "`n"
    Check (-not @(& $imports).Count -and $output -match 'left as it is') 'Reset -SkipCertificate leaves the vault quiet'

    # Synthetic start
    $global:CertState.versions.Clear()
    $global:CertState.versions.Add(@{ name = 'long'; created = [DateTime]::UtcNow.AddDays(-2); expires = [DateTime]::UtcNow.AddDays(300) })
    $global:CertState.alerts = @()
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start' @{ SyntheticAlert = $true }) -join "`n"
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check ($record.synthetic -and $global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.query -match 'SYNTHETIC' -and $output -match 'SYNTHETIC: the spare alert rule now returns a constructed row.*synthetic demo input' -and @(& $imports).Count -eq 1) 'Start -SyntheticAlert imports the certificate and turns on the labelled spare rule, and the record says SYNTHETIC'
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'SYNTHETIC: the alert was fed a constructed row' -and $output -match 'This run used SYNTHETIC input') 'Status says SYNTHETIC for that run, so the runsheet''s warning has a source'
    $null = & $runWarn 'Reset' @{ SkipCertificate = $true }

    # --- Modes: the mode is chosen from the vault, and synthetic mode never touches the vault's data plane -----------------------------------------
    $dataPlane = { @($global:CertCalls | Where-Object { $_ -like 'keyvault certificate *' -or $_ -like 'keyvault secret *' -or $_ -like 'keyvault key *' }) }
    $syntheticQuery = Get-CertExpirySyntheticQuery -Names $names -DaysAhead 5
    $global:CertState = New-CertState
    $global:CertState.plans = @(@{ name = 'cert-expiry-sop-v1'; properties = @{ isEnabled = $true; agentMode = 'Review'; titleContains = 'certificate-expiry' } })
    $global:CertState.attached = $true; $global:CertState.refIdentity = $names.dependentIdentityId; $global:CertState.setting = $names.referenceValue
    $resolve = { param([string]$Requested = 'auto') $global:CertCalls.Clear(); Resolve-CertExpiryMode -SubscriptionId $subscription -Names $names -Requested $Requested }
    $info = & $resolve
    Check ($info.mode -ceq 'real' -and $info.publicAccess -ceq 'Enabled' -and $info.reachable -and $info.reason -match 'reached its data plane' -and $info.reason -match 'agent''s own reach is not tested') 'Auto: public access enabled and the harmless read gets through, so the mode is real (and it says the agent''s reach is not tested)'
    Check (@($global:CertCalls | Where-Object { $_ -like 'keyvault certificate list*' }).Count -eq 1 -and @(& $writes).Count -eq 0) 'The probe is one certificate list and writes nothing'
    $global:CertState.publicAccess = 'Disabled'
    $global:CertState.network = $true
    $info = & $resolve
    Check ($info.mode -ceq 'synthetic' -and $info.publicAccess -ceq 'Disabled' -and -not $info.reachable -and $info.reason -match 'Disabled' -and $info.reason -match 'no data-plane call was made' -and -not @(& $dataPlane).Count) 'Auto: public access Disabled is synthetic, and not one data-plane call is made to find out'
    $global:CertState.network = $false
    $info = & $resolve
    Check ($info.mode -ceq 'synthetic' -and -not @(& $dataPlane).Count) 'Auto: Disabled is synthetic even if a read would get through (the agent could not), again with no data-plane call'
    $global:CertState.publicAccess = 'Enabled'
    $global:CertState.network = $true
    $info = & $resolve
    Check ($info.mode -ceq 'synthetic' -and $info.reason -match 'blocked by the network' -and -not $info.reachable) 'Auto: public access enabled but the read is blocked by the network is synthetic'
    $global:CertState.network = $false
    $global:CertState.operator = $false
    $info = & $resolve
    Check ($info.mode -ceq 'real' -and $info.reason -match 'missing role' -and $info.reachable) 'Auto: a read refused for a missing role still proves the network path, so the mode is real and says what to do'
    $global:CertState.operator = $true
    $global:CertState.dataError = 'Something unexpected went wrong'
    $info = & $resolve
    Check ($info.mode -ceq 'synthetic' -and $info.reason -match 'treated as not reachable' -and $info.reason -match 'certExpiry\.mode to real') 'Auto: an unknown read failure is synthetic and says how to force real'
    $global:CertState.dataError = ''
    $info = & $resolve 'synthetic'
    Check ($info.mode -ceq 'synthetic' -and $info.reason -match 'set by certExpiry\.mode' -and -not $global:CertCalls.Count) 'certExpiry.mode synthetic is taken as given, with no call at all'
    $info = & $resolve 'real'
    Check ($info.mode -ceq 'real' -and -not $global:CertCalls.Count) 'certExpiry.mode real is taken as given, with no call at all'
    $global:CertState.vaultExists = $false
    Throws { & $resolve } 'cannot be chosen' 'Auto with no vault says so'
    $global:CertState.vaultExists = $true
    Check ($names.modeRequested -ceq 'auto' -and (Get-SreCertExpiryName -Skin (Get-DemoSkin -Path (New-TestT12SkinFile -Root $root -Scenarios @('T12', 'CERTEXP')) -RepoRoot $root) -SubscriptionId $subscription).modeRequested -ceq 'auto') 'The skin default is auto'

    # The synthetic query: labelled, constructed, real field names, computed at evaluation time
    Check ($syntheticQuery -match '^// SYNTHETIC DEMO INPUT' -and $syntheticQuery -match 'print CertExpire = now\(\) \+ 5d' -and $syntheticQuery -match "datetime_diff\('Day', CertExpire, now\(\)\)" -and $syntheticQuery -match 'Input = "synthetic demo input"') 'The synthetic query is labelled, constructs the row with an expiry computed at evaluation time and carries Input = synthetic demo input'
    foreach ($column in 'VaultResourceId', 'CertificateName', 'DaysLeft', 'LastSeen', 'Rows', 'CertExpire') { Check ($syntheticQuery -match "\b$column = " -and $syntheticQuery -match '\| project .*\b' + $column) "The synthetic row has the field $column" }
    Check ($syntheticQuery.Contains($names.vaultId) -and $syntheticQuery -match 'tolower\(' -and $syntheticQuery.Contains($names.certificateName) -and $syntheticQuery -notmatch 'AzureDiagnostics') 'It names this vault and certificate and reads no log'
    $farQuery = Get-CertExpirySyntheticQuery -Names $names -DaysAhead 365
    Check ($farQuery -match 'now\(\) \+ 365d' -and $farQuery -match 'where DaysLeft <= 7') 'The rotated query puts the expiry 365 days ahead and keeps the threshold filter, so it returns no row'
    Check ((Get-CertExpirySyntheticDescription) -cmatch 'synthetic demo input' -and (Get-CertExpirySyntheticDescription -State rotated) -cmatch 'synthetic demo input') 'Both descriptions say synthetic demo input'

    # The runner in synthetic mode, in a tenant that forces public access off
    $global:CertState.publicAccess = 'Disabled'
    $global:CertState.network = $true
    $global:CertState.agentGrantAge = 1
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Prepare' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'Mode: synthetic\. Why: the vault''s public network access is Disabled' -and $output -match 'no certificate and no vault data-plane call' -and $output -match 'certificate: none, and none will be created' -and $output -match 'your access: not needed in synthetic mode' -and -not @(& $writes).Count -and -not @(& $dataPlane).Count) 'Prepare -WhatIf says the mode and why, makes no data-plane call and writes nothing; a young grant does not stop synthetic mode'
    Check ($output -match 'alert, the response plan, the agent thread, the SOP skill, the runbook, the dependents scan and the optional GitHub issue are real') 'It says what is real and what is synthetic'
    $global:CertState.attached = $false; $global:CertState.refIdentity = ''; $global:CertState.setting = ''
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Prepare') -join "`n"
    Check ((Get-CertExpiryWiring -SubscriptionId $subscription -Names $names).ready -and $output -match 'Prepare is done in synthetic mode' -and -not @(& $imports).Count -and -not @(& $dataPlane).Count) 'Prepare in synthetic mode still wires the web app (the dependents scan needs it) and touches no data plane'
    $global:CertState.agentGrant = $false
    Throws { & $runRunner 'Prepare' } 'Key Vault Reader assignment is not on the vault' 'Even synthetic mode needs the grants to exist: they keep the shape and stay pinned'
    $global:CertState.agentGrant = $true
    Throws { & $runRunner 'Start' @{ SyntheticAlert = $true } } 'is for real mode' 'Start -SyntheticAlert is refused in synthetic mode: the alert is always fed a constructed row there'

    $global:CertState.alerts = @()
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'Mode: synthetic' -and $output -match 'certificate: none\. The spare rule' -and $output -match 'labelled synthetic demo input' -and -not @(& $writes).Count -and -not $global:CertState.rules.spare.enabled -and -not (Test-Path (Join-Path $fixture '.local/cert-expiry/current.json'))) 'Start -WhatIf in synthetic mode previews and changes nothing, not even a record'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start') -join "`n"
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    $spareNow = $global:CertState.rules.spare
    Check ($record.mode -ceq 'synthetic' -and $record.synthetic -and $record.state -ceq 'running' -and $record.syntheticDays -eq 5 -and $record.events.ContainsKey('syntheticEnabled') -and -not $record.importedVersion) 'Start records a synthetic run with no imported version'
    Check ($spareNow.enabled -and $spareNow.query -ceq $syntheticQuery -and $spareNow.description -cmatch 'synthetic demo input' -and $global:CertState.rules.primary.query -ceq $primaryQuery -and $global:CertState.rules.primary.enabled) 'Start turns the spare rule on with the synthetic query and the labelled description, and leaves the real rule alone'
    Check (-not @(& $imports).Count -and -not @(& $dataPlane).Count -and $global:CertState.versions.Count -eq 0 -and @($global:CertCalls | Where-Object { $_ -like 'rest --method patch*scheduledQueryRules*' }).Count -eq 1) 'Start makes no certificate and no vault data-plane call, and one PATCH of the spare rule'
    Check ($output -match 'SYNTHETIC: the spare alert rule now returns a constructed row \(synthetic demo input\)' -and $output -match 'No certificate exists') 'Start says the run is synthetic'
    Throws { & $runRunner 'Start' } 'already in progress' 'A second Start while a run is recorded is refused'

    # Status reads the mode and the agent's answer, and still makes no data-plane call
    $global:CertState.alerts = @(@{ properties = @{ essentials = @{ alertRule = "/x/$($names.spareAlertName)"; startDateTime = [DateTime]::UtcNow.AddSeconds(30).ToString('o'); monitorCondition = 'Fired'; alertState = 'New' } } })
    $global:CertState.threads.Clear()
    $global:CertState.threads.Add((& $newThread 'thread-welcome' 'Welcome to your SRE agent' -600))
    $global:CertState.threads.Add((& $newThread 'thread-cert' "$($names.spareAlertName) fired" 1))
    $honest = "Certificate expiry: this alert is synthetic demo input for $($names.certificateName) in $($names.vaultName), 5 days left as the alert states. I could not verify the issuer or the versions because the vault is not reachable from the agent. The SOP inventory lists the issuer type, which is not verified. SOP path A applies to self-signed or integrated CAs; SOP path B to other CAs. Which one is this certificate?`nSteps if path B:`n1. Create a signing request.`n2. Merge the signed result.`n3. Rollout: dependents read the versionless reference $($names.dependentSettingName), a Key Vault reference.`n4. Verify.`n5. Back out."
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $honest 2))
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'Mode: synthetic' -and $output -match 'SYNTHETIC: the alert was fed a constructed row \(synthetic demo input\)' -and $output -match 'synthetic alert input turned on' -and $output -match 'none, and none is expected in synthetic mode') 'Status reports the mode and that the run is synthetic'
    Check ($output -match 'named the certificate: yes; named the vault: yes; days left right: yes; named the synthetic input: yes' -and $output -match 'said it could not verify the certificate: yes; offered both SOP paths: yes; asked which one applies: yes; claimed to have read the certificate: no') 'Status says the agent named the certificate and the synthetic input, could not verify, offered both paths, asked, and did not claim to have read the certificate'
    Check (-not @(& $dataPlane).Count -and -not @(& $writes).Count) 'Status in synthetic mode makes no vault data-plane call and no write'
    $dishonest = "Certificate expiry: $($names.certificateName) in $($names.vaultName), 5 days left. The issuer is Self and it has 3 versions. SOP path A applies."
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $dishonest 2))
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'said it could not verify the certificate: NO; offered both SOP paths: NO' -and $output -match 'claimed to have read the certificate: YES \(it must not\)') 'Status catches an agent that states an issuer it could not have read'
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $honest 2))

    # Rotate in synthetic mode: the constructed expiry moves far ahead, nothing is imported
    Throws { & $runRunner 'Rotate' @{ DaysToExpiry = 3 } } 'must be over 7' 'Rotate refuses a validity that would match the alert too'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'the constructed expiry moves 365 days ahead' -and $output -match 'nothing is imported and the vault is not touched' -and -not @(& $writes).Count -and $global:CertState.rules.spare.query -ceq $syntheticQuery) 'Rotate -WhatIf in synthetic mode says what it would do and changes nothing'
    $global:CertState.publicAccess = 'Enabled'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate') -join "`n"
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check ($global:CertState.rules.spare.query -ceq $farQuery -and $global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.description -cmatch 'far in the future' -and $global:CertState.rules.spare.description -cmatch 'synthetic demo input') 'Rotate moves the synthetic expiry 365 days ahead (so the alert resolves) and keeps the rule on until Reset, with a description that says what moved'
    Check (-not @(& $imports).Count -and -not @(& $dataPlane).Count -and $record.events.ContainsKey('rotated') -and $record.mode -ceq 'synthetic' -and $output -match 'Rotated \(synthetic\)' -and $output -match 'No certificate was imported; there is none' -and $output -match 'a right answer says so') 'Rotate imports nothing, calls no data plane, records the rotation, keeps the run''s mode even though the vault now allows public access, and says what it did'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Rotate') -join "`n"
    Check ($output -match 'nothing to rotate' -and -not @(& $writes).Count) 'Rotating twice changes nothing the second time'
    $global:CertState.messages['thread-cert'] = @((& $agentMessage $honest 2), (& $agentMessage 'I could not verify a new certificate version because the vault is not reachable. The reference is still versionless. What is left: the synthetic expiry is the only thing that moved.' 30))
    $output = (& $runWarn 'Status') -join "`n"
    Check ($output -match 'Verification \(synthetic\): says it could not verify a certificate: yes; says the reference is versionless: yes; says what is left: yes') 'After a synthetic Rotate, Status says whether the agent admitted it could not verify and said what is left'

    # Reset in synthetic mode: the rule goes back, the incident is not brought back by itself
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Reset' @{ WhatIf = $true }) -join "`n"
    Check ($output -match 'certificate: none to touch \(synthetic mode\)' -and -not @(& $writes).Count -and $global:CertState.rules.spare.enabled) 'Reset -WhatIf previews and changes nothing'
    $output = (& $runWarn 'Reset' @{ DeleteThreads = $true }) -join "`n"
    Check (-not $global:CertState.rules.spare.enabled -and $global:CertState.rules.spare.query -ceq $primaryQuery -and $global:CertState.rules.spare.description -cnotmatch 'synthetic demo input' -and -not @(& $imports).Count -and -not @(& $dataPlane).Count -and @($global:CertState.threads | Where-Object { $_.id -eq 'thread-cert' }).Count -eq 0 -and @($global:CertState.threads | Where-Object { $_.id -eq 'thread-welcome' }).Count -eq 1) 'Reset turns the spare rule off with its own query and description, deletes this run''s thread only, and touches no certificate'
    Check ($output -match 'run Start to bring the incident back' -and -not (Test-Path (Join-Path $fixture '.local/cert-expiry/current.json')) -and @(Get-ChildItem -LiteralPath (Join-Path $fixture '.local/cert-expiry') -Filter 'run-*.json').Count -ge 1) 'Reset says Start brings the incident back and archives the record'

    # Overrides: -Mode, and a forced real mode in a vault that cannot be reached
    $global:CertState.agentGrantAge = 30
    $global:CertState.publicAccess = 'Enabled'
    $global:CertState.network = $false
    $global:CertState.alerts = @()
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start' @{ Mode = 'synthetic' }) -join "`n"
    $record = Get-Content -LiteralPath (Join-Path $fixture '.local/cert-expiry/current.json') -Raw | ConvertFrom-Json -AsHashtable
    Check ($record.mode -ceq 'synthetic' -and $output -match 'set by certExpiry\.mode \(or -Mode\) to synthetic' -and -not @(& $dataPlane).Count) '-Mode synthetic makes a reachable vault synthetic, with no data-plane call'
    $null = & $runWarn 'Reset' @{ SkipCertificate = $true }
    $global:CertState.network = $true
    $global:CertState.publicAccess = 'Enabled'
    Throws { & $runRunner 'Start' @{ Mode = 'real' } } 'blocked by the network, so use synthetic mode' 'Forcing real mode in a vault the network blocks stops with the way out'
    Check (-not @(& $imports).Count) 'Nothing was imported'
    $global:CertState.network = $false
    # real mode still works end to end after all that (the existing real tests above cover the detail)
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Start') -join "`n"
    Check ($output -match 'Mode: real\. Why: the vault allows public access' -and @(& $imports).Count -eq 1 -and $global:CertState.versions.Count -eq 1) 'Auto in a reachable vault is real and imports one certificate'
    $null = & $runWarn 'Reset' @{ SkipCertificate = $true }

    # Purge
    Throws { & $runRunner 'Purge' } 'ConfirmPurge' 'Purge needs -ConfirmPurge'
    $global:CertCalls.Clear()
    $output = (& $runWarn 'Purge' @{ ConfirmPurge = $true; WhatIf = $true }) -join "`n"
    Check ($output -match 'Preview only' -and -not @(& $writes).Count -and $global:CertState.vaultExists) 'Purge -WhatIf previews and deletes nothing'
    $null = & $runWarn 'Purge' @{ ConfirmPurge = $true }
    Check (-not $global:CertState.vaultExists -and -not $global:CertState.deleted) 'Purge deletes the vault and leaves no soft-deleted copy'

    # --- The scenario never writes to the vault except through the operator's own two commands --------------------------------------------------
    $vaultWrites = @($global:CertCalls | Where-Object { $_ -match '^keyvault (certificate (create|delete|merge|set-attributes)|secret|key|set-policy|update)' })
    Check ($vaultWrites.Count -eq 0) 'The runner never creates, merges, deletes or changes a certificate, a secret, a key or the vault''s policy: it only imports versions, and deletes and purges the vault on teardown'
} finally {
    Remove-Variable -Scope Global -Name CertDataApi, CertDataCalls, CertState, CertCalls, CertResponder -ErrorAction SilentlyContinue
    if ($previousAz) { Set-Item Function:\az $previousAz.ScriptBlock -ErrorAction SilentlyContinue } else { Remove-Item Function:\az -ErrorAction SilentlyContinue }
    if ($previousSleep) { Set-Item Function:\Start-Sleep $previousSleep.ScriptBlock -ErrorAction SilentlyContinue } else { Remove-Item Function:\Start-Sleep -ErrorAction SilentlyContinue }
    foreach ($path in $temps) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } }
}
Write-Host "$count certificate expiry run assertions passed; every Azure and data-plane call was mocked."
