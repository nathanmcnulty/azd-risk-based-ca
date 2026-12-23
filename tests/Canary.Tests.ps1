BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/AzdRiskCa.Canary.psm1') -Force
}

Describe 'Independent offline report-only canary' {
    BeforeEach {
        $approved = @{
            SubscriptionId = [guid]::NewGuid()
            TenantId = [guid]::NewGuid()
            PrincipalId = [guid]::NewGuid()
            UserIds = @([guid]::NewGuid())
            EmergencyUserIds = @([guid]::NewGuid())
            EmergencyGroupIds = @([guid]::NewGuid())
            ApplicationClientIds = @([guid]::NewGuid())
        }
        $plan = New-AzdRiskCaCanaryPlan @approved
        $policyId = [guid]::NewGuid()
        $readback = [ordered]@{
            subscriptionId = $plan.subscriptionId
            tenantId = $plan.tenantId
            principalId = $plan.principalId
            policyId = $policyId.ToString('D')
            observedAt = [datetimeoffset]::UtcNow.ToString('o')
            policy = $plan.policy
        }
    }

    It 'builds one policy confined to the approved users and applications' {
        $plan.policy.state | Should -BeExactly 'enabledForReportingButNotEnforced'
        $plan.policy.conditions.users.includeUsers | Should -BeExactly $approved.UserIds[0].ToString('D')
        $plan.policy.conditions.users.includeGroups | Should -BeNullOrEmpty
        $plan.policy.conditions.users.includeRoles | Should -BeNullOrEmpty
        $plan.policy.conditions.users.excludeUsers | Should -BeExactly $approved.EmergencyUserIds[0].ToString('D')
        $plan.policy.conditions.users.excludeGroups | Should -BeExactly $approved.EmergencyGroupIds[0].ToString('D')
        $plan.policy.conditions.applications.includeApplications | Should -BeExactly $approved.ApplicationClientIds[0].ToString('D')
        $plan.policy.grantControls.builtInControls | Should -BeExactly 'mfa'
    }

    It 'matches fresh supplied evidence without claiming rollback or delivery' {
        $result = Confirm-AzdRiskCaCanaryReadback @approved -PolicyId $policyId -ReadbackJson ($readback | ConvertTo-Json -Depth 20)
        $result.disposition | Should -BeExactly 'supplied-report-only-readback-matched'
        $result.policyId | Should -BeExactly $policyId.ToString('D')
        $result.PSObject.Properties.Name | Should -Not -Contain 'rollback'
        $result.PSObject.Properties.Name | Should -Not -Contain 'notification'
    }

    It 'rejects missing, broad, empty and repeated approved selectors' {
        $invalid = $approved.Clone()
        foreach ($key in 'SubscriptionId', 'TenantId', 'PrincipalId', 'UserIds', 'ApplicationClientIds') {
            $invalid[$key] = [guid]::Empty
            { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw
            $invalid[$key] = $approved[$key]
        }
        foreach ($targets in @(@(), @('All'), @($approved.UserIds[0], $approved.UserIds[0]))) {
            $invalid.UserIds = $targets
            { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw
        }
    }

    It 'requires explicit emergency exclusions and rejects an included emergency user' {
        $invalid = $approved.Clone()
        $invalid.EmergencyUserIds = @()
        $invalid.EmergencyGroupIds = @()
        { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw '*emergency exclusions*'
        $invalid.EmergencyUserIds = $approved.UserIds
        { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw '*included emergency users*'
    }

    It 'rejects contradictory user and group identities' {
        $invalid = $approved.Clone()
        $invalid.EmergencyGroupIds = $approved.EmergencyUserIds
        { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw '*emergency exclusions*'
        $invalid.EmergencyGroupIds = $approved.UserIds
        { New-AzdRiskCaCanaryPlan @invalid } | Should -Throw '*emergency exclusions*'
    }

    It 'rejects <Change> in supplied readback' -ForEach @(
        @{ Change = 'tenant' }, @{ Change = 'principal' }, @{ Change = 'subscription' }, @{ Change = 'policy ID' },
        @{ Change = 'enforcement' }, @{ Change = 'all users' }, @{ Change = 'all applications' },
        @{ Change = 'group' }, @{ Change = 'role' }, @{ Change = 'missing emergency exclusion' }, @{ Change = 'unknown condition' }, @{ Change = 'stale observation' },
        @{ Change = 'future observation' }, @{ Change = 'case alias' }, @{ Change = 'array envelope' }
    ) {
        switch ($Change) {
            'tenant' { $readback.tenantId = [guid]::NewGuid().ToString('D') }
            'principal' { $readback.principalId = [guid]::NewGuid().ToString('D') }
            'subscription' { $readback.subscriptionId = [guid]::NewGuid().ToString('D') }
            'policy ID' { $readback.policyId = [guid]::NewGuid().ToString('D') }
            'enforcement' { $readback.policy.state = 'enabled' }
            'all users' { $readback.policy.conditions.users.includeUsers = @('All') }
            'all applications' { $readback.policy.conditions.applications.includeApplications = @('All') }
            'group' { $readback.policy.conditions.users.includeGroups = @([guid]::NewGuid().ToString('D')) }
            'missing emergency exclusion' { $readback.policy.conditions.users.excludeGroups = @() }
            'role' { $readback.policy.conditions.users.includeRoles = @([guid]::NewGuid().ToString('D')) }
            'unknown condition' { $readback.policy.conditions['unexpected'] = $null }
            'stale observation' { $readback.observedAt = [datetimeoffset]::UtcNow.AddMinutes(-16).ToString('o') }
            'future observation' { $readback.observedAt = [datetimeoffset]::UtcNow.AddMinutes(1).ToString('o') }
        }
        $json = $readback | ConvertTo-Json -Depth 20 -Compress
        if ($Change -eq 'case alias') { $json = $json.Replace('"state":','"STATE":"enabled","state":') }
        if ($Change -eq 'array envelope') { $json = "[$json]" }
        { Confirm-AzdRiskCaCanaryReadback @approved -PolicyId $policyId -ReadbackJson $json } | Should -Throw
    }
}
