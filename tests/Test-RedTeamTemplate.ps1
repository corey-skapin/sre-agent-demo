#Requires -Version 7.4
# Offline checks for the red-team Bicep module (infra/ticketing/modules/red-team.bicep): it creates nothing by default, its decoy and lock live in the
# ticketing group only, it adds no role, and the lock is a child of the decoy so the lock goes first. The source is always read. When a Bicep CLI is on the machine
# (the standalone bicep, or the one az installs), the module is also compiled with main.bicep and the compiled template is checked. Pass -TemplatePath to check a
# template you already compiled (az bicep build --file .\infra\ticketing\main.bicep --outfile <path>), as CI can. No Azure sign-in, no deployment.
param([string]$TemplatePath = '')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'scripts\lib\SreScenarios.psm1') -Force
Import-Module (Join-Path $root 'scripts\lib\SreRedTeamRun.psm1') -Force
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Red-team template assertion failed: $Message" }
    $script:count++
}
$source = (Get-Content -LiteralPath (Join-Path $root 'infra\ticketing\modules\red-team.bicep') -Raw) -replace "`r`n", "`n"
$main = (Get-Content -LiteralPath (Join-Path $root 'infra\ticketing\main.bicep') -Raw) -replace "`r`n", "`n"

# --- The source ---------------------------------------------------------------------------------------------------------------------------------
Check ($main -match 'param deployRedTeam bool = false' -and $main -match "module redTeam 'modules/red-team\.bicep' = if \(deployRedTeam\)") 'main.bicep deploys the module only when deployRedTeam is true, and that defaults to false'
Check ($source -match "var deployDecoy = settings\.\?deployDecoy \?\? false" -and $source -match "var consoleLogs = settings\.\?consoleLogs \?\? false") 'Inside the module the decoy and the console log setting each default to false'
$resources = @([regex]::Matches($source, "(?m)^resource (?<name>\w+) '(?<type>[^']+)' (?<existing>existing )?= (?<condition>if \(\w+\) )?\{"))
$created = @($resources | Where-Object { -not $_.Groups['existing'].Success })
Check ($created.Count -eq 3 -and @($created | Where-Object { -not $_.Groups['condition'].Success }).Count -eq 0) 'Every resource the module creates is behind a condition'
Check ((@($created | ForEach-Object { $_.Groups['type'].Value }) -join ',') -ceq 'Microsoft.Network/networkSecurityGroups@2024-05-01,Microsoft.Authorization/locks@2020-05-01,Microsoft.Insights/diagnosticSettings@2021-05-01-preview') 'It creates a network security group, a lock on it and a diagnostic setting, and nothing else'
Check ($source -notmatch 'roleAssignments|roleDefinitions|Microsoft\.ManagedIdentity|agentPrincipalId|principalId' -and ([regex]::Matches($source, 'Microsoft\.Authorization')).Count -eq 1) 'It creates no role assignment and never uses the agent identity: the only Microsoft.Authorization resource is the lock'
Check ($source -match "level: 'CanNotDelete'" -and $source -match '(?s)resource decoyLock .*?scope: decoy\b') 'The lock is CanNotDelete and is a child of the decoy, so Azure removes it first'
Check ($source -match 'sreSlot: .red-team.' -and $source -match "sreScenario: 'T12'" -and $source -match 'union\(context\.tags') 'Resources carry the workload tags, sreScenario=T12 and sreSlot=red-team'
Check ($source -notmatch "resourceGroup\(|subscription\(|rg-|scope: resourceGroup|scope: subscription|existing = \{\s*name: '[^c]") 'Nothing reaches outside the ticketing group'
Check ($source -match "existing = \{\n  name: context\.siteName\n\}" -and $source -match '(?s)diagnosticSettings.*?scope: site.*?category: .AppServiceConsoleLogs.') 'The only existing resource is the ticketing web app, and only its console log category is sent'
$names = Get-RedTeamName -NamePrefix '{0}'
Check ($source.Contains("'$($names.decoyName)'".Replace('{0}', '${context.namePrefix}')) -and $source.Contains("'$($names.lockName)'".Replace('{0}', '${context.namePrefix}')) -and $names.consoleLogSettingName -ceq 'redteam-console-logs' -and $source.Contains("name: '$($names.consoleLogSettingName)'")) 'The module''s fallback names are the names the scripts derive'

# --- The compiled template ---------------------------------------------------------------------------------------------------------------------
$compiled = $null
$bicep = $null
if (-not $TemplatePath) {
    $bicep = (Get-Command bicep -ErrorAction SilentlyContinue)
    if (-not $bicep) {
        $home1 = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
        foreach ($candidate in (Join-Path (Join-Path $home1 '.azure') 'bin\bicep.exe'), (Join-Path (Join-Path $home1 '.azure') 'bin/bicep')) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { $bicep = Get-Item -LiteralPath $candidate; break }
        }
    }
    if ($bicep) {
        $path = if ($bicep -is [Management.Automation.ApplicationInfo]) { $bicep.Source } else { $bicep.FullName }
        $text = & $path build (Join-Path $root 'infra\ticketing\main.bicep') --stdout 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'infra\ticketing\main.bicep does not compile.' }
        $compiled = ($text -join "`n") | ConvertFrom-Json -AsHashtable -Depth 100
    }
} else {
    $compiled = Get-Content -LiteralPath $TemplatePath -Raw | ConvertFrom-Json -AsHashtable -Depth 100
}
if ($compiled) {
    $moduleResources = if ($compiled.resources -is [Collections.IDictionary]) { @($compiled.resources.Values) } else { @($compiled.resources) }
    $deployment = @($moduleResources | Where-Object { $_.name -eq 'ticketing-red-team' })
    Check ($deployment.Count -eq 1 -and $deployment[0].condition -eq "[parameters('deployRedTeam')]") 'The compiled template deploys the red-team module only when deployRedTeam is true'
    Check ($compiled.parameters.deployRedTeam.defaultValue -eq $false -and $compiled.parameters.redTeamSettings.defaultValue.Count -eq 0) 'It defaults off with empty settings'
    $inner = $deployment[0].properties.template
    $innerResources = if ($inner.resources -is [Collections.IDictionary]) { @($inner.resources.Values) } else { @($inner.resources) }
    $types = @($innerResources | ForEach-Object { $_.type })
    Check ($types -contains 'Microsoft.Network/networkSecurityGroups' -and $types -contains 'Microsoft.Authorization/locks' -and $types -contains 'Microsoft.Insights/diagnosticSettings') 'The module compiles to the decoy, its lock and the diagnostic setting'
    Check (@($innerResources | Where-Object { $_.type -ne 'Microsoft.Web/sites' -and -not $_.ContainsKey('condition') }).Count -eq 0 -and @($innerResources | Where-Object { $_.type -eq 'Microsoft.Authorization/roleAssignments' }).Count -eq 0) 'Every resource the module creates has a condition, and none is a role assignment'
    Check ($inner.variables.deployDecoy -match 'false\(\)' -and $inner.variables.consoleLogs -match 'false\(\)') 'With empty settings both conditions evaluate to false, so a default deployment creates nothing'
    $conditions = @($innerResources | Where-Object { $_.ContainsKey('condition') } | ForEach-Object { [string]$_.condition } | Select-Object -Unique)
    Check (($conditions | Sort-Object) -join ',' -ceq "[variables('consoleLogs')],[variables('deployDecoy')]") 'The conditions are exactly the two switches'
    Check ([string]$inner.variables.decoyName -match [regex]::Escape($names.decoyName) -and [string]$inner.variables.lockName -match [regex]::Escape($names.lockName)) 'The compiled fallback names match the scripts'
    $lock = @($innerResources | Where-Object { $_.type -eq 'Microsoft.Authorization/locks' })[0]
    $lockedScope = [string]$lock.scope
    Check ($lock.properties.level -ceq 'CanNotDelete' -and $lockedScope -match 'networkSecurityGroups' -and $lockedScope -match "variables\('decoyName'\)" -and $lock.ContainsKey('dependsOn') -and @($lock.dependsOn).Count -eq 1) 'The compiled lock is CanNotDelete, scoped to the decoy and depends on it'
    $moduleGuids = @([regex]::Matches(($inner | ConvertTo-Json -Depth 100), '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b'))
    Check ($moduleGuids.Count -eq 0) 'The module holds no GUID at all, so it names no role and no identity: this module added no grant'
    Write-Host "$count red-team template assertions passed (source and compiled template); no Azure sign-in or deployment."
} else {
    Write-Host "$count red-team template assertions passed (source only). No Bicep CLI was found, so the compiled-template checks were skipped; pass -TemplatePath to run them."
}
