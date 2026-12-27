#Requires -Version 7.6

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Wizard.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Authentication.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Graph.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Impact.psm1') -Force

Import-AzdEnvironment
Clear-AzdRiskCaEnforcementReview
Invoke-AzdRiskCaFirstRunWizard | Out-Null
$module = Get-Module -ListAvailable Microsoft.Graph.Authentication | Sort-Object Version -Descending | Select-Object -First 1
if (-not $module -or $module.Version -lt [version]'2.42.0') { throw 'Microsoft.Graph.Authentication 2.42.0 or later is required. Install-PSResource Microsoft.Graph.Authentication -Scope CurrentUser' }
Import-Module Microsoft.Graph.Authentication -MinimumVersion 2.42.0 -Force
$configuration=Get-AzdRiskCaConfiguration
$interactive = Test-AzdRiskCaInteractiveSetup
$operator = Get-AzdRiskCaAzureOperatorContext
$tenantId = $operator.TenantId
$includeImpact = ConvertTo-AzdRiskCaBoolean $env:AZD_CA_INCLUDE_HISTORICAL_IMPACT $false 'AZD_CA_INCLUDE_HISTORICAL_IMPACT'
if (-not $interactive) { Confirm-AzdRiskCaEnabledSetup $configuration $tenantId }
if ($configuration.NotificationMode -ne 'none' -and $configuration.AdminTeamsDeliveryMode -eq 'adminConfigured') {
    if (-not $configuration.AdminTeamsChannelLink -and (-not $configuration.AdminTeamsTeamId -or -not $configuration.AdminTeamsChannelId)) {
        if ($interactive) {
            Write-Host 'In Microsoft Teams, right-click the target channel, select Copy link, then paste it here.'
            $channelLink=Read-Host 'Teams channel link'
            if ($channelLink) {
                Set-AzdEnvironmentValue AZD_CA_ADMIN_TEAMS_CHANNEL_LINK $channelLink
                $configuration.AdminTeamsChannelLink=$channelLink
            }
        }
    }
    if ($configuration.AdminTeamsChannelLink) {
        $target=ConvertFrom-AzdRiskCaTeamsChannelLink $configuration.AdminTeamsChannelLink ([guid]$tenantId)
        if ($configuration.AdminTeamsTeamId -ne $target.TeamId -or $configuration.AdminTeamsChannelId -ne $target.ChannelId) {
            $selection = if ($env:AZURE_ENV_NAME) { @('-e', $env:AZURE_ENV_NAME) }
            azd -C (Split-Path -Parent $PSScriptRoot) env set "AZD_CA_ADMIN_TEAMS_TEAM_ID=$($target.TeamId)" "AZD_CA_ADMIN_TEAMS_CHANNEL_ID=$($target.ChannelId)" @selection --no-prompt | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Unable to save the Teams team and channel IDs.' }
        }
        $configuration.AdminTeamsTeamId=$target.TeamId
        $configuration.AdminTeamsChannelId=$target.ChannelId
    }
    if (-not $configuration.AdminTeamsTeamId -or -not $configuration.AdminTeamsChannelId) { throw 'Admin-configured Teams delivery could not resolve the team and channel IDs.' }
}
$usesGroups = $configuration.EmergencyAccessGroupId -or $configuration.AdminCoverageGroupId -or $configuration.AdditionalExcludeGroupIds.Count
Connect-AzdRiskCaGraph $tenantId $configuration -ExpectedAccount $operator.Account `
    -NonInteractive:(-not $interactive) -IncludeHistoricalImpact:$includeImpact -SkipGroups:(-not $usesGroups) | Out-Null
$plan=New-AzdRiskCaPlan $configuration (Get-AzdRiskCaState)
$reportPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'reports/azd-risk-ca-plan.json'
Save-AzdRiskCaJson $plan $reportPath
if ($includeImpact) {
    $impactReportPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'reports/azd-risk-ca-historical-impact.json'
    try {
        $impact=Get-AzdRiskCaHistoricalImpact $plan
        Save-AzdRiskCaJson $impact $impactReportPath
        Write-Host $impact.estimate.summary
        Write-Host "Historical impact report: $impactReportPath"
    } catch {
        Write-Warning "Historical impact analysis was unavailable and did not block the Conditional Access plan. $($_.Exception.Message)"
    }
}
$identityProtectionLinks=Get-AzdRiskCaIdentityProtectionLinks
Write-Host "Risky users report: $($identityProtectionLinks.riskyUsers)"
Write-Host "Risky sign-ins report: $($identityProtectionLinks.riskySignIns)"

Write-Host "Conditional Access plan for tenant ${tenantId}: $(@($plan.policies | Where-Object action -eq 'create').Count) create, $(@($plan.policies | Where-Object action -eq 'update').Count) update, $(@($plan.policies | Where-Object action -eq 'none').Count) unchanged."
foreach ($warning in $plan.warnings) { Write-Warning $warning }
Write-Host "Full plan: $reportPath"
if ($interactive -and $configuration.PolicyState -eq 'enabled') {
    Confirm-AzdRiskCaEnabledSetup $configuration $tenantId -AllowPrompt
    Save-AzdRiskCaEnforcementReview $plan $operator.Account
}
