#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Graph.psm1') -Scope Local -ErrorAction Stop

function New-AzdRiskCaCanaryPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][guid]$SubscriptionId,
        [Parameter(Mandatory)][guid]$TenantId,
        [Parameter(Mandatory)][guid]$PrincipalId,
        [Parameter(Mandatory)][ValidateCount(1, 5)][guid[]]$UserIds,
        [guid[]]$EmergencyUserIds = @(),
        [guid[]]$EmergencyGroupIds = @(),
        [Parameter(Mandatory)][ValidateCount(1, 5)][guid[]]$ApplicationClientIds
    )

    if ([guid]::Empty -in @($SubscriptionId, $TenantId, $PrincipalId) -or
        [guid]::Empty -in $UserIds -or [guid]::Empty -in $ApplicationClientIds -or
        @($UserIds | Select-Object -Unique).Count -ne $UserIds.Count -or
        @($ApplicationClientIds | Select-Object -Unique).Count -ne $ApplicationClientIds.Count) {
        throw 'Use nonempty approved identifiers and distinct user and application targets.'
    }

    if (($EmergencyUserIds.Count + $EmergencyGroupIds.Count) -eq 0 -or
        [guid]::Empty -in $EmergencyUserIds -or [guid]::Empty -in $EmergencyGroupIds -or
        @($EmergencyUserIds | Select-Object -Unique).Count -ne $EmergencyUserIds.Count -or
        @($EmergencyGroupIds | Select-Object -Unique).Count -ne $EmergencyGroupIds.Count -or
        @($UserIds | Where-Object { $_ -in $EmergencyUserIds -or $_ -in $EmergencyGroupIds }).Count -gt 0 -or
        @($EmergencyUserIds | Where-Object { $_ -in $EmergencyGroupIds }).Count -gt 0) {
        throw 'Use exact approved emergency exclusions with no duplicate identifiers or included emergency users.'
    }

    # Start with empty admin coverage, then supply only the approved named users and applications.
    $policy = New-AzdRiskCaPolicyBody -DisplayName 'Risk CA report-only named-user canary' -Scope admin `
        -RiskType signIn -RiskLevels high -Control mfa -State reportOnly `
        -ExcludeUsers @($EmergencyUserIds | ForEach-Object { $_.ToString('D') }) `
        -ExcludeGroups @($EmergencyGroupIds | ForEach-Object { $_.ToString('D') })
    $policy.conditions.users.includeUsers = @($UserIds | ForEach-Object { $_.ToString('D') } | Sort-Object)
    $policy.conditions.applications.includeApplications = @($ApplicationClientIds | ForEach-Object { $_.ToString('D') } | Sort-Object)
    [pscustomobject]@{
        subscriptionId = $SubscriptionId.ToString('D')
        tenantId = $TenantId.ToString('D')
        principalId = $PrincipalId.ToString('D')
        policy = $policy
    }
}

function Assert-CanaryJsonMembers {
    param([Text.Json.JsonElement]$Element)
    if ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($member in $Element.EnumerateObject()) {
            if (-not $names.Add($member.Name)) { throw 'Canary readback has ambiguous fields.' }
            Assert-CanaryJsonMembers $member.Value
        }
    } elseif ($Element.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
        foreach ($item in $Element.EnumerateArray()) { Assert-CanaryJsonMembers $item }
    }
}

function Confirm-AzdRiskCaCanaryReadback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][guid]$SubscriptionId,
        [Parameter(Mandatory)][guid]$TenantId,
        [Parameter(Mandatory)][guid]$PrincipalId,
        [Parameter(Mandatory)][ValidateCount(1, 5)][guid[]]$UserIds,
        [guid[]]$EmergencyUserIds = @(),
        [guid[]]$EmergencyGroupIds = @(),
        [Parameter(Mandatory)][ValidateCount(1, 5)][guid[]]$ApplicationClientIds,
        [Parameter(Mandatory)][guid]$PolicyId,
        [Parameter(Mandatory)][ValidateLength(1, 16384)][string]$ReadbackJson
    )

    if ($PolicyId -eq [guid]::Empty) { throw 'An approved nonempty policy identifier is required.' }
    $plan = New-AzdRiskCaCanaryPlan -SubscriptionId $SubscriptionId -TenantId $TenantId -PrincipalId $PrincipalId `
        -UserIds $UserIds -ApplicationClientIds $ApplicationClientIds `
        -EmergencyUserIds $EmergencyUserIds -EmergencyGroupIds $EmergencyGroupIds
    $document = [Text.Json.JsonDocument]::Parse($ReadbackJson)
    try {
        $root = $document.RootElement
        if ($root.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'Canary readback must be a single object.' }
        Assert-CanaryJsonMembers $root
        $timestamp = [Text.Json.JsonElement]::new()
        $observed = [datetimeoffset]::MinValue
        $now = [datetimeoffset]::UtcNow
        if (-not $root.TryGetProperty('observedAt', [ref]$timestamp) -or
            $timestamp.ValueKind -ne [Text.Json.JsonValueKind]::String -or
            -not [datetimeoffset]::TryParseExact($timestamp.GetString(), 'o', [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$observed) -or
            $observed -gt $now -or $observed -lt $now.AddMinutes(-15)) {
            throw 'Canary readback observation is outside the current evidence window.'
        }

        $expected = [ordered]@{
            subscriptionId = $plan.subscriptionId
            tenantId = $plan.tenantId
            principalId = $plan.principalId
            observedAt = $timestamp.GetString()
            policyId = $PolicyId.ToString('D')
            policy = $plan.policy
        }
        $reference = [Text.Json.JsonDocument]::Parse(($expected | ConvertTo-Json -Depth 20 -Compress))
        try {
            if (-not [Text.Json.JsonElement]::DeepEquals($root, $reference.RootElement)) {
                throw 'Canary readback differs from the approved scope or report-only policy.'
            }
        } finally { $reference.Dispose() }
    } finally { $document.Dispose() }

    [pscustomobject]@{
        subscriptionId = $plan.subscriptionId
        tenantId = $plan.tenantId
        principalId = $plan.principalId
        policyId = $PolicyId.ToString('D')
        observedAt = $observed.ToUniversalTime().ToString('o')
        disposition = 'supplied-report-only-readback-matched'
    }
}

Export-ModuleMember -Function New-AzdRiskCaCanaryPlan, Confirm-AzdRiskCaCanaryReadback
