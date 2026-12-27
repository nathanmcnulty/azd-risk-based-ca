BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/AzdRiskCa.Authentication.psm1') -Force

    # Supply mockable commands in the module under test without loading the Graph SDK.
    InModuleScope AzdRiskCa.Authentication {
        function script:Connect-MgGraph {
            [CmdletBinding()]
            param([string] $TenantId, [string[]] $Scopes, [string] $ContextScope,
                [switch] $NoWelcome, [switch] $UseDeviceAuthentication, [securestring] $AccessToken)

            throw 'Unexpected unmocked Connect-MgGraph call.'
        }

        function script:Get-MgContext {
            [CmdletBinding()]
            param()

            throw 'Unexpected unmocked Get-MgContext call.'
        }

        function script:Invoke-MgGraphRequest {
            [CmdletBinding()]
            param([string] $Method, [string] $Uri, [string] $OutputType)

            throw 'Unexpected unmocked Invoke-MgGraphRequest call.'
        }
    }
}
Describe 'Least-privilege delegated scopes' {
    It 'includes historical-impact scopes only when requested' {
        (Get-AzdRiskCaGraphPermissionScope none -SkipGroups) | Should -Be @('Policy.Read.All','Policy.ReadWrite.ConditionalAccess','RoleManagement.Read.Directory','User.Read')
        (Get-AzdRiskCaGraphPermissionScope none -IncludeHistoricalImpact) | Should -Be @('AuditLog.Read.All','Group.Read.All','IdentityRiskyUser.Read.All','Policy.Read.All','Policy.ReadWrite.ConditionalAccess','RoleManagement.Read.Directory','User.Read')
    }
    It 'requests app assignment permissions only for Graph polling' { Get-AzdRiskCaGraphPermissionScope graph | Should -Contain 'AppRoleAssignment.ReadWrite.All'; Get-AzdRiskCaGraphPermissionScope none | Should -Not -Contain 'AppRoleAssignment.ReadWrite.All'; Get-AzdRiskCaGraphPermissionScope logAnalytics | Should -Not -Contain 'Application.Read.All' }
}

Describe 'Standard cached Graph authentication' {
    BeforeEach {
        $script:riskContext = [pscustomobject]@{
            TenantId = '11111111-1111-1111-1111-111111111111'
            AuthType = 'Delegated'
            TokenCredentialType = 'InteractiveBrowser'
            Environment = 'Global'
            Scopes = @(Get-AzdRiskCaGraphPermissionScope none)
        }
        Mock Get-MgContext -ModuleName AzdRiskCa.Authentication { $script:riskContext }
    }

    It 'uses only the fixed process token in a noninteractive hook' {
        $script:riskContext.AuthType = 'UserProvidedAccessToken'
        $script:riskContext.TokenCredentialType = 'UserProvidedAccessToken'
        $script:riskContext | Add-Member NoteProperty ContextScope Process
        $script:riskContext | Add-Member NoteProperty Account admin@example.invalid
        Mock az -ModuleName AzdRiskCa.Authentication {
            $global:LASTEXITCODE = 0
            'synthetic-token'
        }
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication {}
        $configuration = [pscustomobject]@{ NotificationMode = 'none' }
        Connect-AzdRiskCaGraph ([guid]$script:riskContext.TenantId) $configuration -ExpectedAccount admin@example.invalid -NonInteractive | Out-Null
        Should -Invoke Connect-MgGraph -ModuleName AzdRiskCa.Authentication -Times 1 -Exactly -ParameterFilter {
            $null -ne $AccessToken -and -not $Scopes -and -not $UseDeviceAuthentication
        }
        Should -Invoke Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication -Times 1 -Exactly
    }

    It 'always hydrates the current process with ordinary Connect-MgGraph' {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication {}
        $configuration=[pscustomobject]@{NotificationMode='none'}
        Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration | Out-Null
        Should -Invoke Connect-MgGraph -ModuleName AzdRiskCa.Authentication -Times 1 -ParameterFilter {
            $TenantId -eq '11111111-1111-1111-1111-111111111111' -and
            $ContextScope -eq 'CurrentUser' -and
            $null -eq $UseDeviceAuthentication
        }
    }
    It 'fails clearly when standard WAM authentication cannot initialize in the host' {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication { throw 'InteractiveBrowserCredential authentication failed: A window handle must be configured.' }
        $configuration=[pscustomobject]@{NotificationMode='none'}
        { Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration } | Should -Throw '*interactive terminal*Device-code authentication is not supported*'
    }
    It 'explains how to complete administrator consent when Entra requires it' {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication { throw 'AADSTS65001: The user or administrator has not consented.' }
        $configuration=[pscustomobject]@{NotificationMode='none'}
        { Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration } | Should -Throw '*administrator consent*standard WAM/browser consent prompt*'
    }
    It 'uses Get-MgContext as the connection and scope validation source' {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication {}
        $configuration=[pscustomobject]@{NotificationMode='none'}
        Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration | Out-Null
        Should -Invoke Get-MgContext -ModuleName AzdRiskCa.Authentication -Times 1
        Should -Invoke Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication -Times 1 -ParameterFilter {
            $Method -eq 'GET' -and $Uri -eq 'https://graph.microsoft.com/v1.0/me?$select=id'
        }
    }
    It 'fails before planning when cached context metadata has no usable token' {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication { throw 'InteractiveBrowserCredential authentication failed: User canceled authentication.' }
        $configuration=[pscustomobject]@{NotificationMode='none'}
        { Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration } | Should -Throw '*usable Microsoft Graph token*Device-code authentication is not supported*'
    }

    It 'rejects <label> before the Graph probe' -ForEach @(
        @{ label = 'a device-code credential'; field = 'TokenCredentialType'; value = 'DeviceCode'; expected = '*delegated browser or broker*' }
        @{ label = 'an app-only context'; field = 'AuthType'; value = 'AppOnly'; expected = '*delegated browser or broker*' }
        @{ label = 'a foreign Graph cloud'; field = 'Environment'; value = 'USGov'; expected = '*Global environment*' }
        @{ label = 'an empty tenant array'; field = 'TenantId'; value = @(); expected = '*requested tenant*' }
        @{ label = 'a matching singleton tenant array'; field = 'TenantId'; value = @('11111111-1111-1111-1111-111111111111'); expected = '*requested tenant*' }
        @{ label = 'a matching singleton credential array'; field = 'TokenCredentialType'; value = @('InteractiveBrowser'); expected = '*delegated browser or broker*' }
        @{ label = 'a missing credential type'; field = 'TokenCredentialType'; value = $null; expected = '*incomplete authentication context*' }
        @{ label = 'non-string scope entries'; field = 'Scopes'; value = @(1, 2); expected = '*invalid delegated scope metadata*' }
    ) {
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication { throw 'Unexpected Graph probe.' }
        if ($null -eq $value) { $script:riskContext.PSObject.Properties.Remove($field) }
        else { $script:riskContext.$field = $value }

        $configuration = [pscustomobject]@{ NotificationMode = 'none' }
        { Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration } |
            Should -Throw $expected
        Should -Invoke Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication -Times 0 -Exactly
    }
}
