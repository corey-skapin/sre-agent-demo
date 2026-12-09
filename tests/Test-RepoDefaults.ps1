#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$count = 0
function Check([bool]$Value, [string]$Message) {
    if (-not $Value) { throw "Repo defaults assertion failed: $Message" }
    $script:count++
}
$files = @(& git -C $root ls-files)
if ($LASTEXITCODE -ne 0) { throw 'Unable to enumerate tracked repo files.' }
$publicRoleIds = @(
    '73c42c96-874c-492b-b04d-ab87d138a893', '749f88d5-cbae-40b8-bcfc-e573ddc772fa',
    '92aaf0da-9dab-42b6-94a3-d43ce8d16293', 'acdd72a7-3385-48ef-bd42-f606fba81ae7',
    'b24988ac-6180-42a0-ab88-20f7382dd24c', 'de139f84-1756-47ae-9be6-808fbbe84772', 'e79298df-d852-4c6d-84f9-5d13249d1e55',
    'ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'b12aa53e-6015-4669-85d0-8515ebb3ae7f', # Storage Blob Data Contributor and Private DNS Zone Contributor (T13)
    '21090545-7ca7-4776-b22c-e363652d74d2', '4633458b-17de-408a-b874-0445c86b69e6', 'a4417e6f-fecd-4de8-b567-7b0420556985' # Key Vault Reader, Key Vault Secrets User and Key Vault Certificates Officer (CERTEXP)
)
foreach ($file in $files) {
    $text = Get-Content -LiteralPath (Join-Path $root $file) -Raw
    $unknownIds = @([regex]::Matches($text, '(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b') | Where-Object {
        $_.Value -notin $publicRoleIds -and $_.Value -notmatch '^00000000-0000-0000-0000-0000000000[0-9]{2}$'
    })
    Check ($unknownIds.Count -eq 0) "$file contains only known public role IDs or synthetic test UUIDs; review unexpected identifiers privately"
    $contacts = @([regex]::Matches($text, '(?i)[a-z0-9._%+-]+@(?<domain>[a-z0-9.-]+\.[a-z]{2,})') | Where-Object {
        $_.Groups['domain'].Value -notmatch '(?i)(^|\.)(example\.(com|net|org)|[^.]+\.invalid|[^.]+\.test)$'
    })
    Check ($contacts.Count -eq 0) "$file contains no real contact email"
    Check ($text -notmatch '(?i)[a-z]:[\\/](Users|src)[\\/][^\\/\s"'']+') "$file contains no workstation home or checkout path"
    $owners = @([regex]::Matches($text, '(?i)https://github\.com/(?<owner>[^/\s<>()"''`]+)(?<repo>/[^/\s<>()"''`]+)?') | Where-Object {
        $_.Groups['owner'].Value -notin @('microsoft', 'Azure') -and $_.Value -notmatch '(?i)^https://github\.com/corey-skapin/arc-demo$'
    })
    Check ($owners.Count -eq 0) "$file source links contain only reviewed public upstream organizations, not personal defaults"
}
foreach ($name in @('demo-skin.json', 'dummy-customer.demo-skin.json')) {
    $skin = Get-DemoSkin -Path (Join-Path $root "config\$name")
    Check ($skin.customer.name -in @('Contoso', 'Fabrikam')) "$name is explicitly fictional"
    Check ($skin.codeContext.lobRepositoryUrl -eq '' -and $skin.codeContext.lobSourceCommit -eq '') "$name does not imply external repository ownership or access"
}
$manifest = Get-Content (Join-Path $root 'samples\lob-arc-app\source-context.example.json') -Raw | ConvertFrom-Json
Check ($manifest.repositoryUrl -eq '' -and $manifest.commit -eq '') 'Sample manifest requires you to supply external source context'
$docsRoot = Join-Path $root 'docs'
$instructions = Get-Content -LiteralPath (Join-Path $root 'AGENTS.md')
Check ($instructions.Count -le 100) 'AGENTS.md stays short (100 lines or fewer)'
Check (($instructions -join "`n") -notmatch '\b20\d\d-\d\d-\d\d\b') 'Dated run diaries stay out of AGENTS.md'
$docsIndex = Get-Content -LiteralPath (Join-Path $docsRoot 'README.md') -Raw
foreach ($document in $files | Where-Object { $_.StartsWith('docs/') -and $_.EndsWith('.md') }) {
    $link = $document.Substring('docs/'.Length)
    Check ($docsIndex.Contains("]($link)")) "Docs index links every Markdown document: $link"
}
Write-Host "$count repo-default assertions passed across $($files.Count) tracked files. This checks reusable defaults, not all possible identifying text or secrets."
