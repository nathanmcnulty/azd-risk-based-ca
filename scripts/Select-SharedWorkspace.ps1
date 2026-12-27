#Requires -Version 7.6
<#
.SYNOPSIS
List visible Log Analytics workspaces or bind an independently managed workspace to this azd environment.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({
        $_ -cmatch '\A[A-Za-z0-9_.()-]{1,64}\z' -and $_ -notmatch '\A\.+\z' -and
            -not ($IsWindows -and ($_.EndsWith('.') -or
                $_ -match '\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|\z)'))
    }, ErrorMessage = 'Specify a valid azd environment name.')]
    [string] $Environment,
    [string] $ResourceId,
    [switch] $Apply
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$projectRoot = Split-Path -Parent $PSScriptRoot

function Get-Setting([string] $Key) {
    $value = azd -C $projectRoot env get-value $Key -e $Environment --no-prompt 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $value) { throw "Missing $Key in the selected environment." }
    return "$value".Trim()
}
$subscription = [guid](Get-Setting AZURE_SUBSCRIPTION_ID)
$kind = 'Microsoft.OperationalInsights/workspaces'
if (-not $ResourceId) {
    if ($Apply) { throw 'Select an explicit workspace resource ID to apply.' }
    $rows = az resource list --subscription "$subscription" --resource-type $kind --query '[].{id:id,location:location,solution:tags.solution}' -o json --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw 'Workspace listing failed. Supply an accessible resource ID directly.' }
    $rows | ConvertFrom-Json
    return
}

if ($ResourceId -notmatch "^/subscriptions/$subscription/resourceGroups/([^/]+)/providers/Microsoft\.OperationalInsights/workspaces/[A-Za-z0-9-]+$") {
    throw 'Choose a workspace in the selected subscription.'
}
$group = $Matches[1]
$targetGroup = Get-Setting AZURE_RESOURCE_GROUP
if ($targetGroup -eq $group) { throw 'The deployment group cannot own the shared workspace.' }
$groupInfo = az group show --name $group --subscription "$subscription" --query '{environment:tags."azd-env-name"}' -o json --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'Cannot verify workspace resource group.' }
if (($groupInfo | ConvertFrom-Json).environment) { throw 'Choose an independently managed group outside azd teardown.' }
$raw = az resource show --ids $ResourceId --query '{id:id,location:location,state:properties.provisioningState}' -o json --only-show-errors
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the selected workspace.' }
$workspace = $raw | ConvertFrom-Json
if ($workspace.id -ne $ResourceId -or $workspace.state -ne 'Succeeded' -or $workspace.location -notmatch '^[a-zA-Z0-9]+$') {
    throw 'Workspace identity, provisioning or location could not be validated.'
}
$solution = (Select-String -LiteralPath (Join-Path $projectRoot 'azure.yaml') -Pattern '^name:\s+([\w-]+)\s*$').Matches.Groups[1].Value
$prefix = switch ($solution) {
    'azd-pim' { 'AZD_PIM_SENTINEL_WORKSPACE' }
    'azd-risk-based-ca' { 'AZD_CA_LOG_ANALYTICS_WORKSPACE' }
    default { throw 'This template has no shared workspace input.' }
}
if ($Apply) {
    azd -C $projectRoot env set "${prefix}_RESOURCE_ID=$ResourceId" "${prefix}_LOCATION=$($workspace.location)" -e $Environment --no-prompt
    if ($LASTEXITCODE -ne 0) { throw 'Failed to save workspace settings.' }
}
$workspace
