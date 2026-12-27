#Requires -Version 7.6
Describe 'Standalone Risk CA interactive enforcement review' {
    BeforeAll {
        $root = Join-Path $TestDrive 'project'
        New-Item -ItemType Directory $root | Out-Null
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../scripts') -Destination $root -Recurse
        $scripts = Join-Path $root 'scripts'
        foreach ($module in 'AzdRiskCa.Common', 'AzdRiskCa.Graph') {
            $fixtureModule = Join-Path $scripts "InteractiveReviewFixture-$module.psm1"
            Copy-Item -LiteralPath (Join-Path $scripts "$module.psm1") -Destination $fixtureModule
            Import-Module $fixtureModule -Force
        }
        function Invoke-AzdRiskCaFirstRunWizard {}
        function Connect-AzdRiskCaGraph {}
        function Get-AzdRiskCaIdentityProtectionLinks {}
        function Publish-AzdRiskCaGraphFunction {}
        function Grant-AzdRiskCaIdentityRiskPermission {}
        $pre = Join-Path $scripts 'Pre-Provision.ps1'
        $post = Join-Path $scripts 'Post-Provision.ps1'
        function Set-PendingMigration {
            $path = Get-AzdRiskCaDataPath 'legacy-migration-state.json'
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
            Set-Content -LiteralPath $path -Value '{"stage":"staged"}'
        }
    }

    AfterAll {
        Get-Module -Name 'InteractiveReviewFixture-AzdRiskCa.*' | Remove-Module -Force
    }

    BeforeEach {
        $prior = @{}
        $settings = @{
            AZURE_ENV_NAME = 'test-' + [guid]::NewGuid().ToString('N')
            AZURE_SUBSCRIPTION_ID = '22222222-2222-4222-8222-222222222222'
            AZD_CA_POLICY_STATE = 'enabled'
            AZD_CA_CONFIRM_ENABLED_TENANT_ID = $null
            AZD_CA_EMERGENCY_ACCESS_GROUP_ID = '33333333-3333-4333-8333-333333333333'
            AZD_CA_NOTIFICATION_MODE = 'none'
        }
        foreach ($key in $settings.Keys) {
            $prior[$key] = [Environment]::GetEnvironmentVariable($key)
            [Environment]::SetEnvironmentVariable($key, $settings[$key])
        }
        Mock Import-Module {}
        Mock Import-AzdEnvironment {}
        Mock Invoke-AzdRiskCaFirstRunWizard {}
        Mock Test-AzdRiskCaInteractiveSetup { $true }
        Mock Get-AzdRiskCaAzureOperatorContext { [pscustomobject]@{ TenantId = [guid]'11111111-1111-4111-8111-111111111111'; Account = 'fixture@example.invalid' } }
        Mock Connect-AzdRiskCaGraph {}
        Mock Get-AzdRiskCaConfiguration {
            [pscustomobject]@{
                PolicyState = $env:AZD_CA_POLICY_STATE; NotificationMode = $env:AZD_CA_NOTIFICATION_MODE
                AdminTeamsDeliveryMode = 'workflowWebhook'; EmergencyAccessGroupId = $env:AZD_CA_EMERGENCY_ACCESS_GROUP_ID
                AdminCoverageGroupId = ''; AdditionalExcludeGroupIds = @()
            }
        }
        Mock New-AzdRiskCaPlan {
            [pscustomobject]@{
                tenantId = '11111111-1111-4111-8111-111111111111'; generatedAt = [guid]::NewGuid()
                policyState = $Configuration.PolicyState; warnings = @(); configuration = $Configuration
                authenticationStrength = @{}
                policies = @(@{ action = 'update'; id = 'fixture-policy'; body = @{ state = $Configuration.PolicyState; group = $Configuration.EmergencyAccessGroupId } })
            }
        }
        Mock Get-AzdRiskCaState {}
        Mock Save-AzdRiskCaState {}
        Mock Get-AzdRiskCaIdentityProtectionLinks { [pscustomobject]@{ riskyUsers = ''; riskySignIns = '' } }
        Mock Read-Host -ModuleName InteractiveReviewFixture-AzdRiskCa.Common { '11111111-1111-4111-8111-111111111111' }
        Mock Test-AzdRiskCaAppliedState { [pscustomobject]@{ valid = $true; failures = @() } }
        Mock Invoke-AzdRiskCaApply { [pscustomobject]@{} }
        Mock Publish-AzdRiskCaGraphFunction {}
        Mock Grant-AzdRiskCaIdentityRiskPermission {}
    }

    AfterEach {
        foreach ($key in $prior.Keys) { [Environment]::SetEnvironmentVariable($key, $prior[$key]) }
    }

    It 'runs both reportOnly hooks with environment <_>' -ForEach @('dev.v2', 'dev(pilot)') {
        $env:AZURE_ENV_NAME = $_
        $env:AZD_CA_POLICY_STATE = 'reportOnly'
        & $pre
        & $post
        Should -Invoke Read-Host -ModuleName InteractiveReviewFixture-AzdRiskCa.Common -Times 0 -Exactly
        Should -Invoke Invoke-AzdRiskCaApply -Times 1 -Exactly
    }

    It 'rejects invalid review directory names <_>' -ForEach @('.', '..', '...', 'dev/pilot', 'dev\pilot', ('a' * 65)) {
        $env:AZURE_ENV_NAME = $_
        { Clear-AzdRiskCaEnforcementReview } | Should -Throw '*Invalid azd environment name*'
    }

    It 'uses one prompt for the matching rebuilt enabled plan and consumes the review' {
        $env:AZURE_ENV_NAME = 'enforced.v2(pilot)'
        & $pre
        & $post
        { & $post } | Should -Throw '*No pre-provision enforcement review*'
        Should -Invoke Read-Host -ModuleName InteractiveReviewFixture-AzdRiskCa.Common -Times 1 -Exactly
        Should -Invoke Invoke-AzdRiskCaApply -Times 1 -Exactly
    }

    It 'rejects report-only to enabled drift even if tenant confirmation was added later' {
        $env:AZD_CA_POLICY_STATE = 'reportOnly'
        & $pre
        $env:AZD_CA_POLICY_STATE = 'enabled'
        $env:AZD_CA_CONFIRM_ENABLED_TENANT_ID = '11111111-1111-4111-8111-111111111111'
        { & $post } | Should -Throw '*No pre-provision enforcement review*'
        Should -Invoke Invoke-AzdRiskCaApply -Times 0 -Exactly
    }

    It 'rejects a changed exclusion group before apply' {
        & $pre
        $env:AZD_CA_EMERGENCY_ACCESS_GROUP_ID = '44444444-4444-4444-8444-444444444444'
        { & $post } | Should -Throw '*plan or target changed*'
        Should -Invoke Invoke-AzdRiskCaApply -Times 0 -Exactly
    }

    It 'checks migration state again after pre-provision review' {
        & $pre
        Set-PendingMigration
        { & $post } | Should -Throw '*Legacy migration is pending*'
        Should -Invoke Invoke-AzdRiskCaApply -Times 0 -Exactly
    }

    It 'checks migration state at apply after optional work (interactive <Interactive>)' -ForEach @(
        @{ Interactive = $true }
        @{ Interactive = $false }
    ) {
        if (-not $Interactive) {
            Mock Test-AzdRiskCaInteractiveSetup { $false }
            $env:AZD_CA_CONFIRM_ENABLED_TENANT_ID = '11111111-1111-4111-8111-111111111111'
        }
        $env:AZD_CA_NOTIFICATION_MODE = 'graph'
        $oldFunction = $env:AZD_CA_GRAPH_FUNCTION_NAME
        $oldPrincipal = $env:AZD_CA_GRAPH_FUNCTION_PRINCIPAL_ID
        try {
            $env:AZD_CA_GRAPH_FUNCTION_NAME = 'synthetic'
            $env:AZD_CA_GRAPH_FUNCTION_PRINCIPAL_ID = '55555555-5555-4555-8555-555555555555'
            Mock Publish-AzdRiskCaGraphFunction { Set-PendingMigration }
            & $pre
            { & $post } | Should -Throw '*Legacy migration is pending*'
            Should -Invoke Read-Host -ModuleName InteractiveReviewFixture-AzdRiskCa.Common -Times ([int]$Interactive) -Exactly
            Should -Invoke Publish-AzdRiskCaGraphFunction -Times 1 -Exactly
            Should -Invoke Invoke-AzdRiskCaApply -Times 0 -Exactly
        } finally {
            $env:AZD_CA_GRAPH_FUNCTION_NAME = $oldFunction
            $env:AZD_CA_GRAPH_FUNCTION_PRINCIPAL_ID = $oldPrincipal
        }
    }
}
