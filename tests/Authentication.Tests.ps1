BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/AzdRiskCa.Authentication.psm1') -Force

    # Supply mockable commands in the module under test without loading the Graph SDK.
    InModuleScope AzdRiskCa.Authentication {
        function script:Connect-MgGraph {
            [CmdletBinding()]
            param([string] $TenantId, [string[]] $Scopes, [string] $ContextScope,
                [switch] $NoWelcome, [switch] $UseDeviceAuthentication)

            throw 'Unexpected unmocked Connect-MgGraph call.'
        }

        function script:Get-MgContext {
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
    It 'includes the read scopes required for historical impact and operator fallback resolution' {
        (Get-AzdRiskCaGraphPermissionScope none) | Should -Be @('AuditLog.Read.All','Group.Read.All','IdentityRiskyUser.Read.All','Policy.Read.All','Policy.ReadWrite.ConditionalAccess','RoleManagement.Read.Directory','User.Read')
    }
    It 'requests app assignment permissions only for Graph polling' { Get-AzdRiskCaGraphPermissionScope graph | Should -Contain 'AppRoleAssignment.ReadWrite.All'; Get-AzdRiskCaGraphPermissionScope none | Should -Not -Contain 'AppRoleAssignment.ReadWrite.All'; Get-AzdRiskCaGraphPermissionScope logAnalytics | Should -Not -Contain 'Application.Read.All' }
}

Describe 'Standard cached Graph authentication' {
    It 'always hydrates the current process with ordinary Connect-MgGraph' {
        $scopes=Get-AzdRiskCaGraphPermissionScope none
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication {}
        Mock Get-MgContext -ModuleName AzdRiskCa.Authentication {
            [pscustomobject]@{TenantId='11111111-1111-1111-1111-111111111111';Scopes=$scopes}
        }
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
        $scopes=Get-AzdRiskCaGraphPermissionScope none
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication {}
        Mock Get-MgContext -ModuleName AzdRiskCa.Authentication { [pscustomobject]@{TenantId='11111111-1111-1111-1111-111111111111';Scopes=$scopes} }
        $configuration=[pscustomobject]@{NotificationMode='none'}
        Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration | Out-Null
        Should -Invoke Get-MgContext -ModuleName AzdRiskCa.Authentication -Times 1
        Should -Invoke Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication -Times 1 -ParameterFilter {
            $Method -eq 'GET' -and $Uri -eq 'https://graph.microsoft.com/v1.0/me?$select=id'
        }
    }
    It 'fails before planning when cached context metadata has no usable token' {
        $scopes=Get-AzdRiskCaGraphPermissionScope none
        Mock Connect-MgGraph -ModuleName AzdRiskCa.Authentication {}
        Mock Get-MgContext -ModuleName AzdRiskCa.Authentication { [pscustomobject]@{TenantId='11111111-1111-1111-1111-111111111111';Scopes=$scopes} }
        Mock Invoke-MgGraphRequest -ModuleName AzdRiskCa.Authentication { throw 'InteractiveBrowserCredential authentication failed: User canceled authentication.' }
        $configuration=[pscustomobject]@{NotificationMode='none'}
        { Connect-AzdRiskCaGraph ([guid]'11111111-1111-1111-1111-111111111111') $configuration } | Should -Throw '*usable Microsoft Graph token*Device-code authentication is not supported*'
    }
}
