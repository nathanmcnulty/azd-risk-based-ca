Set-StrictMode -Version Latest

function Get-AzdRiskCaGraphPermissionScope {
    [CmdletBinding()] param([ValidateSet('none','graph','logAnalytics')][string]$NotificationMode = 'none',
        [switch]$IncludeHistoricalImpact, [switch]$SkipGroups)
    $scopes = @(
        'Policy.Read.All',
        'Policy.ReadWrite.ConditionalAccess','RoleManagement.Read.Directory','User.Read'
    )
    if (-not $SkipGroups) { $scopes += 'Group.Read.All' }
    if ($IncludeHistoricalImpact) { $scopes += @('AuditLog.Read.All', 'IdentityRiskyUser.Read.All') }
    if ($NotificationMode -eq 'graph') { $scopes += @('Application.Read.All','AppRoleAssignment.ReadWrite.All') }
    return @($scopes | Sort-Object -Unique)
}

function Connect-AzdRiskCaGraph {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'Azure CLI returns the token on stdout and Connect-MgGraph requires a SecureString. The token stays in this process.')]
    [CmdletBinding()] param([Parameter(Mandatory)][guid]$TenantId, [Parameter(Mandatory)][object]$Configuration,
        [string]$ExpectedAccount, [switch]$NonInteractive, [switch]$IncludeHistoricalImpact, [switch]$SkipGroups)

    $scopes = Get-AzdRiskCaGraphPermissionScope -NotificationMode $Configuration.NotificationMode `
        -IncludeHistoricalImpact:$IncludeHistoricalImpact -SkipGroups:$SkipGroups
    if ($NonInteractive) {
        if (-not $ExpectedAccount) { throw 'Noninteractive Microsoft Graph authentication requires the Azure CLI operator account.' }
        $resourceScopes = @($scopes | ForEach-Object { "https://graph.microsoft.com/$_" })
        $target = if ($env:AZURE_SUBSCRIPTION_ID) { @('--subscription', $env:AZURE_SUBSCRIPTION_ID) } else { @('--tenant', $TenantId.Guid) }
        $token = az account get-access-token @target --scope @resourceScopes --query accessToken --output tsv --only-show-errors 2>$null
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) {
            throw "Azure CLI could not acquire the required delegated Microsoft Graph scopes silently ($($scopes -join ', ')). Use an interactive azd up to grant consent through Microsoft Graph PowerShell."
        }
        $secureToken = ConvertTo-SecureString -String $token -AsPlainText -Force
        try {
            Connect-MgGraph -AccessToken $secureToken -NoWelcome -ErrorAction Stop | Out-Null
        } catch {
            throw 'Microsoft Graph PowerShell could not initialize the Azure CLI access token.'
        } finally {
            $secureToken.Dispose()
            $token = $null
        }
    } else {
        # Each azd hook runs in a new PowerShell process. A persisted context can contain
        # matching metadata while its broker token has not been initialized in that process,
        # so always let the standard connection command hydrate or refresh the cached session.
        $parameters = @{ TenantId=$TenantId.Guid; Scopes=$scopes; ContextScope='CurrentUser'; NoWelcome=$true; ErrorAction='Stop' }
        try {
            Connect-MgGraph @parameters | Out-Null
        } catch {
            $detail=$_.Exception.Message
            if ($detail -match 'AADSTS65001|consent|required.*approval|Need admin approval') {
                throw "Microsoft Graph administrator consent is required for: $($scopes -join ', '). Run this deployment from an interactive terminal and complete the standard WAM/browser consent prompt. $detail"
            }
            if ($detail -match 'window handle|InteractiveBrowserCredential') {
                throw 'Standard cached WAM/browser authentication could not initialize in this host. Run the command from an interactive terminal so Connect-MgGraph can use the OS broker or browser. Device-code authentication is not supported.'
            }
            throw "Microsoft Graph connection failed. $detail"
        }
    }
    $context = Get-MgContext -ErrorAction Stop
    if ($null -eq $context) { throw 'Microsoft Graph did not return an authentication context.' }
    foreach ($name in @('TenantId', 'AuthType', 'TokenCredentialType', 'Environment', 'Scopes')) {
        if ($null -eq $context.PSObject.Properties[$name]) {
            throw 'Microsoft Graph returned an incomplete authentication context.'
        }
    }
    if ($context.TenantId -isnot [string] -or $context.TenantId -ine $TenantId.Guid) {
        throw 'Microsoft Graph did not connect to the requested tenant.'
    }
    if ($ExpectedAccount -and (-not $context.PSObject.Properties['Account'] -or $context.Account -isnot [string] -or
            $context.Account -ine $ExpectedAccount)) {
        throw 'Microsoft Graph did not connect as the selected Azure CLI administrator.'
    }
    if ($NonInteractive) {
        if ([string]$context.AuthType -ne 'UserProvidedAccessToken' -or [string]$context.ContextScope -ne 'Process' -or
            $context.Environment -ine 'Global') {
            throw 'Microsoft Graph did not return a process-scoped Global access token context.'
        }
    } elseif (($context.AuthType -isnot [string] -and $context.AuthType -isnot [Enum]) -or
        ($context.TokenCredentialType -isnot [string] -and $context.TokenCredentialType -isnot [Enum]) -or
        [string]$context.AuthType -ine 'Delegated' -or [string]$context.TokenCredentialType -ine 'InteractiveBrowser' -or
        $context.Environment -isnot [string] -or $context.Environment -ine 'Global') {
        throw 'Microsoft Graph did not return a delegated browser or broker session in the Global environment.'
    }
    if ($context.Scopes -is [string] -or $context.Scopes -isnot [System.Collections.IEnumerable]) {
        throw 'Microsoft Graph returned invalid delegated scope metadata.'
    }
    foreach ($scope in $context.Scopes) {
        if ($scope -isnot [string] -or [string]::IsNullOrWhiteSpace($scope)) {
            throw 'Microsoft Graph returned invalid delegated scope metadata.'
        }
    }
    $missing = @($scopes | Where-Object { $_ -notin @($context.Scopes) })
    if ($missing.Count) { throw "Microsoft Graph connected without required delegated scopes: $($missing -join ', '). Reconnect with standard Connect-MgGraph and complete administrator consent in the WAM/browser prompt." }
    # Get-MgContext can return persisted account/scope metadata before this hook's
    # process has acquired a usable access token. Materialize the token now so a
    # broker or consent interruption fails before the read-only plan begins.
    try {
        Invoke-MgGraphRequest -Method GET -Uri 'https://graph.microsoft.com/v1.0/me?$select=id' -OutputType PSObject -ErrorAction Stop | Out-Null
    } catch {
        $detail=$_.Exception.Message
        if ($detail -match 'AADSTS65001|consent|required.*approval|Need admin approval') {
            throw "Microsoft Graph administrator consent is required for: $($scopes -join ', '). Run this deployment from an interactive terminal and complete the standard WAM/browser consent prompt. $detail"
        }
        if ($detail -match 'window handle|InteractiveBrowserCredential|User canceled authentication') {
            throw 'The standard cached WAM/browser session did not provide a usable Microsoft Graph token. Run the deployment from an interactive terminal and complete the broker or browser prompt. Device-code authentication is not supported.'
        }
        throw "Microsoft Graph token validation failed. $detail"
    }
    return $context
}

Export-ModuleMember -Function *
