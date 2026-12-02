# Saved presenter contexts the runsheet golden files are rendered from. Dot-source it, then call Get-RunsheetGoldenContexts.
function Get-RunsheetGoldenContexts {
    param([Parameter(Mandatory)][string]$CompanionPath)
    $subscription = '00000000-0000-0000-0000-000000000001'
    $siteName = 'app-demo-ticketing-0a1b2c3d'
    $base = {
        [ordered]@{
            schemaVersion = 1; subscriptionId = $subscription
            tenantId = '00000000-0000-0000-0000-000000000002'
            recordedAtUtc = '2026-10-27T00:00:00Z'
            resourceGroups = @{ arc = 'rg-demo'; infra = 'rg-demo-infra'; sre = 'rg-demo-sre' }
            agentName = 'sre-demo'; agentUrl = 'https://sre.azure.com'
            applicationUrl = 'https://app.example.test'
            applicationInsightsResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo-sre/providers/Microsoft.Insights/components/sre-demo-appi"
            logAnalyticsWorkspaceId = "/subscriptions/$subscription/resourceGroups/rg-demo/providers/Microsoft.OperationalInsights/workspaces/law-demo"
            containerAppResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo-infra/providers/Microsoft.App/containerApps/ca-demo"
            arcMachineResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo/providers/Microsoft.HybridCompute/machines/win-demo"
            containerResponsePlan = 'container-review'; lobResponsePlan = 'lob-review'
            lobAlertTitleContains = 'lob-fault'; lobEventSource = 'LobSample'
            companionArcRunsheetPath = $CompanionPath
        }
    }
    $sql = @{
        machineResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo/providers/Microsoft.HybridCompute/machines/win-sql-demo"
        alertResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo/providers/Microsoft.Insights/scheduledQueryRules/al-demo-sql-lock-timeout"
        responsePlan = 'sql-review'; alertTitleContains = 'Arc SQL lock timeout'; eventSource = 'ArcSqlEngineDemo'
    }
    $release = @{
        appResourceId = "/subscriptions/$subscription/resourceGroups/rg-demo-ticketing/providers/Microsoft.Web/sites/$siteName"
        appUrl = "https://$siteName.azurewebsites.net"; repository = 'contoso/ticketing-app'
        goodVersion = 'v1.2.0'; badVersion = 'v1.3.0'; responsePlan = 'ticketing-release-review-v1'
    }
    $configs = [ordered]@{}
    $configs['default'] = & $base
    $all = & $base; $all.sql = $sql; $all.release = $release; $all.acts = @('ASK', 'MEMORY', 'PROACTIVE', 'ARC')
    $configs['all-switches'] = $all
    $t12 = & $base; $t12.release = $release
    $configs['t12-only'] = $t12
    $askMemory = & $base; $askMemory.acts = @('ASK', 'MEMORY')
    $configs['ask-memory'] = $askMemory
    $arc = & $base; $arc.acts = @('ARC')
    $configs['t11-arc'] = $arc
    $sqlOnly = & $base; $sqlOnly.sql = $sql
    $configs['sql-only'] = $sqlOnly
    $executive = & $base; $executive.release = $release; $executive.acts = @('ASK', 'PROACTIVE')
    $configs['t12-proactive'] = $executive
    $configs
}
