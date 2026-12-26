BeforeAll {
    Import-Module "$PSScriptRoot/../scripts/AzdRiskCa.Canary.psm1" -Force
    Import-Module "$PSScriptRoot/../scripts/AzdRiskCa.CanaryEvidence.psm1" -Force

    function Get-TestDigest($Record) {
        $json = ConvertTo-Json -InputObject $Record -Depth 32 -Compress
        [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
    }

    function Get-TestPacket {
        param([switch]$SharedActor, [string]$WitnessRole = 'witnessId')

        # Stable synthetic IDs and historical timestamps make the example reproducible.
        $expected = [ordered]@{
            approvedAt = '2025-01-01T09:50:00Z'
            windowStart = '2025-01-01T10:00:00Z'
            windowEnd = '2025-01-01T10:30:00Z'
            route = 'admin'
            result = 'reportOnlyFailure'
            sha256 = @{}
        }
        $i = 0
        foreach ($key in 'approvalId','runId','tenantId','subscriptionId','principalId','policyId','signInId',
            'userId','appId','riskEventId','routeId','recipientId','witnessId','workflowRunId','actionId',
            'messageId','rollbackOwnerId','deleteRequestId','readRequestId','auditId') {
            $expected[$key] = '00000000-0000-4000-8000-{0:d12}' -f (++$i)
        }
        $expected.userIds = @($expected.userId, '00000000-0000-4000-8000-000000000021')
        $expected.applicationClientIds = @($expected.appId, '00000000-0000-4000-8000-000000000022')
        $expected.emergencyGroupIds = @('00000000-0000-4000-8000-000000000023')
        $expected.emergencyUserIds = @()
        $expected.rollbackExecutorId = '00000000-0000-4000-8000-000000000025'
        $expected.terminalObserverId = '00000000-0000-4000-8000-000000000026'
        if ($SharedActor) {
            $expected.rollbackExecutorId = $expected.rollbackOwnerId
            $expected.terminalObserverId = $expected.rollbackOwnerId
        }
        # Set the witness before building the plan, receipt and all digest links.
        $expected.witnessId = $expected[$WitnessRole]
        $selectors = @{}
        foreach ($key in 'subscriptionId','tenantId','principalId','userIds','applicationClientIds',
            'emergencyGroupIds','emergencyUserIds') { $selectors[$key] = $expected[$key] }
        $policy = (New-AzdRiskCaCanaryPlan @selectors).policy
        $artifacts = [ordered]@{}
        $schedule = [ordered]@{
            plan = $expected.approvedAt; before = '2025-01-01T10:01:00Z'
            signIn = '2025-01-01T10:02:00.125Z'; risk = '2025-01-01T10:03:00Z'
            workflow = '2025-01-01T10:04:00Z'; receipt = '2025-01-01T10:05:00Z'
            after = '2025-01-01T10:06:00Z'; rollback = '2025-01-01T10:07:00Z'
            terminal = '2025-01-01T10:08:00Z'; audit = '2025-01-01T10:31:00Z'
        }
        foreach ($kind in $schedule.Keys) {
            $record = [ordered]@{ observedAt = $schedule[$kind] }
            foreach ($key in 'runId','approvalId','tenantId','subscriptionId','principalId','policyId') {
                $record[$key] = $expected[$key]
            }
            if ($kind -ne 'plan') { $record.planSha256 = $expected.sha256.plan }
            if ($kind -in 'plan','audit') {
                $record.windowStart = $expected.windowStart
                $record.windowEnd = $expected.windowEnd
            }
            if ($kind -in 'plan','workflow','receipt') {
                $record.routeId = $expected.routeId
                $record.route = 'admin'
                $record.recipientId = $expected.recipientId
            }
            if ($kind -in 'signIn','risk','workflow','receipt') {
                $record.signInId = $expected.signInId
                $record.userId = $expected.userId
                $record.appId = $expected.appId
            }
            if ($kind -in 'risk','workflow','receipt') { $record.riskEventId = $expected.riskEventId }
            if ($kind -in 'workflow','receipt') {
                $record.workflowRunId = $expected.workflowRunId
                $record.actionId = $expected.actionId
                $record.messageId = $expected.messageId
            }
            switch ($kind) {
                plan {
                    $record.policy = $policy
                    $record.userId = $expected.userId
                    $record.appId = $expected.appId
                    $record.rollbackOwnerId = $expected.rollbackOwnerId
                    $record.rollbackExecutorId = $expected.rollbackExecutorId
                    $record.terminalObserverId = $expected.terminalObserverId
                    $record.rollbackAction = 'delete'
                    $record.witnessId = $expected.witnessId
                }
                { $_ -in 'before','after' } {
                    $record.policy = $policy | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
                    $record.policy.id = $expected.policyId
                    [array]::Reverse($record.policy.conditions.users.includeUsers)
                    [array]::Reverse($record.policy.conditions.applications.includeApplications)
                    $record.enforced = $false
                }
                signIn {
                    $record.evaluatedPolicyId = $expected.policyId
                    $record.signInRiskLevel = 'high'
                    $record.result = 'reportOnlyFailure'
                    $record.enforced = $false
                }
                risk {
                    $record.signInSha256 = $expected.sha256.signIn
                    $record.riskLevel = 'high'
                }
                workflow {
                    $record.riskSha256 = $expected.sha256.risk
                    $record.actionStatus = 'Succeeded'
                }
                receipt {
                    $record.workflowSha256 = $expected.sha256.workflow
                    $record.redacted = $true
                    $record.recipientVisible = $true
                    $record.witnessId = $expected.witnessId
                }
                rollback {
                    $record.rollbackExecutorId = $expected.rollbackExecutorId
                    $record.rollbackOwnerId = $expected.rollbackOwnerId
                    $record.deleteRequestId = $expected.deleteRequestId
                    $record.method = 'DELETE'
                    $record.status = 204
                    $record.afterSha256 = $expected.sha256.after
                }
                terminal {
                    $record.terminalObserverId = $expected.terminalObserverId
                    $record.rollbackOwnerId = $expected.rollbackOwnerId
                    $record.deleteRequestId = $expected.deleteRequestId
                    $record.readRequestId = $expected.readRequestId
                    $record.rollbackSha256 = $expected.sha256.rollback
                    $record.method = 'GET'
                    $record.status = 404
                    $record.errorCode = 'Request_ResourceNotFound'
                    $record.present = $false
                }
                audit {
                    $record.auditId = $expected.auditId
                    $record.signInSha256 = $expected.sha256.signIn
                    $record.rollbackSha256 = $expected.sha256.rollback
                    $record.complete = $true
                    $record.enforcementCount = 0
                    $record.enforced = $false
                    $record.unexpectedChangeCount = 0
                    $record.gaps = @()
                    $record.deleteRequestId = $expected.deleteRequestId
                    $record.beforeSha256 = $expected.sha256.before
                    $record.afterSha256 = $expected.sha256.after
                    $record.terminalSha256 = $expected.sha256.terminal
                }
            }
            $artifacts[$kind] = $record
            $expected.sha256[$kind] = Get-TestDigest $record
        }
        @{ Expected = $expected; Artifacts = $artifacts }
    }

    function Confirm-TestPacket($Packet) {
        Confirm-AzdRiskCaCanaryEvidence -ExpectedJson ($Packet.Expected | ConvertTo-Json -Depth 32 -Compress) `
            -EvidenceJson ($Packet.Artifacts | ConvertTo-Json -Depth 32 -Compress)
    }
}

Describe 'Offline canary evidence' {
    It 'matches historical supplied records with service IDs, reversed sets and UTC timestamps' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $result = Confirm-TestPacket $packet
        $result.disposition | Should -BeExactly 'supplied-report-only-evidence-matched'
        $result.nativeProofAuthenticated | Should -BeFalse
        $result.runId | Should -BeExactly $expected.runId
        $result.planSha256 | Should -BeExactly $expected.sha256.plan
        $result.PSObject.Properties.Name.Count | Should -Be 4
    }

    It 'accepts explicitly approved <Roles> without claiming native proof' -ForEach @(
        @{ Roles = 'separate executor and observer'; Shared = $false }
        @{ Roles = 'owner executing and observing'; Shared = $true }
    ) {
        $packet = Get-TestPacket -SharedActor:$Shared
        $plan = $packet.Artifacts.plan
        ($plan.rollbackExecutorId -eq $plan.rollbackOwnerId) | Should -Be $Shared
        ($plan.terminalObserverId -eq $plan.rollbackExecutorId) | Should -Be $Shared
        $packet.Artifacts.rollback.rollbackExecutorId | Should -BeExactly $plan.rollbackExecutorId
        $packet.Artifacts.terminal.terminalObserverId | Should -BeExactly $plan.terminalObserverId
        $result = Confirm-TestPacket $packet
        $result.disposition | Should -BeExactly 'supplied-report-only-evidence-matched'
        $result.nativeProofAuthenticated | Should -BeFalse
    }

    It 'rejects <Role> as recipient witness with every digest recomputed' -ForEach @(
        @{ Role = 'rollbackExecutorId' }
        @{ Role = 'terminalObserverId' }
    ) {
        $packet = Get-TestPacket -WitnessRole $Role
        $actor = $packet.Expected[$Role]
        $packet.Expected.witnessId | Should -BeExactly $actor
        $packet.Artifacts.plan.witnessId | Should -BeExactly $actor
        $packet.Artifacts.receipt.witnessId | Should -BeExactly $actor
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
    }

    It 'rejects an internally consistent chain under a different <Actor> approval' -ForEach @(
        @{ Actor = 'rollbackExecutorId' }
        @{ Actor = 'terminalObserverId' }
    ) {
        $packet = Get-TestPacket
        # The plan, operation records and all digest links still agree with one another.
        $packet.Expected[$Actor] = $packet.Expected.rollbackOwnerId
        { Confirm-TestPacket $packet } | Should -Throw '*plan record*'
        $packet.Expected[$Actor] = [guid]::Empty.ToString()
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
    }

    It 'rejects a substituted <Kind> actor after recomputing all dependent digests' -ForEach @(
        @{ Kind = 'rollback' }
        @{ Kind = 'terminal' }
    ) {
        $packet = Get-TestPacket
        $records = $packet.Artifacts
        $pins = $packet.Expected.sha256
        if ($Kind -eq 'rollback') {
            $records.rollback.rollbackExecutorId = $records.plan.terminalObserverId
            $pins.rollback = Get-TestDigest $records.rollback
            $records.terminal.rollbackSha256 = $pins.rollback
            $records.audit.rollbackSha256 = $pins.rollback
        } else {
            $records.terminal.terminalObserverId = $records.plan.rollbackExecutorId
        }
        $pins.terminal = Get-TestDigest $records.terminal
        $records.audit.terminalSha256 = $pins.terminal
        $pins.audit = Get-TestDigest $records.audit
        { Confirm-TestPacket $packet } | Should -Throw "*$Kind record*"
    }

    It 'requires each artifact and its independent exact digest' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        foreach ($kind in @($artifacts.Keys)) {
            $original = $artifacts[$kind]
            $artifacts.Remove($kind)
            { Confirm-TestPacket $packet } | Should -Throw '*artifact set*'
            $artifacts[$kind] = $original
            $digest = $expected.sha256[$kind]
            $expected.sha256.Remove($kind)
            { Confirm-TestPacket $packet } | Should -Throw '*artifact set*'
            $expected.sha256[$kind] = 'a' * 64
            { Confirm-TestPacket $packet } | Should -Throw "*$kind digest*"
            $expected.sha256[$kind] = $digest
        }
    }

    It 'rejects <Kind>.<Field> even with a recomputed digest' -ForEach @(
        foreach ($case in @(
            'plan.rollbackExecutorId','plan.terminalObserverId','rollback.rollbackExecutorId','terminal.terminalObserverId',
            'plan.approvalId','plan.rollbackAction','before.runId','before.tenantId','before.enforced',
            'signIn.signInId','signIn.userId','signIn.appId','signIn.evaluatedPolicyId','signIn.signInRiskLevel',
            'signIn.result','signIn.enforced','risk.signInId','risk.signInSha256','risk.riskEventId','risk.riskLevel',
            'workflow.route','workflow.recipientId','workflow.riskEventId','workflow.actionId','workflow.actionStatus',
            'workflow.riskSha256','receipt.routeId','receipt.workflowRunId','receipt.actionId','receipt.messageId',
            'receipt.workflowSha256','receipt.witnessId','receipt.redacted','receipt.recipientVisible',
            'after.subscriptionId','after.planSha256','after.enforced','rollback.rollbackOwnerId','rollback.principalId',
            'rollback.deleteRequestId','rollback.method','rollback.afterSha256','terminal.policyId','terminal.method',
            'terminal.errorCode','terminal.present','terminal.readRequestId','terminal.rollbackSha256','audit.complete',
            'audit.enforced','audit.windowStart','audit.windowEnd','audit.terminalSha256','audit.deleteRequestId'
        )) { @{ Kind = $case.Split('.')[0]; Field = $case.Split('.')[1] } }
    ) {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        $record = $artifacts[$Kind]
        $value = $record[$Field]
        $record.Remove($Field)
        $expected.sha256[$Kind] = Get-TestDigest $record
        { Confirm-TestPacket $packet } | Should -Throw "*$Kind record*"
        $record[$Field] = if ($value -is [bool]) { !$value } else { '00000000-0000-4000-8000-000000000099' }
        $expected.sha256[$Kind] = Get-TestDigest $record
        { Confirm-TestPacket $packet } | Should -Throw "*$Kind record*"
    }

    It 'rejects <Case> with the matching digest' -ForEach @(
        @{ Case = 'enabled'; Kind = 'before' }
        @{ Case = 'nested ID'; Kind = 'before' }
        @{ Case = 'condition'; Kind = 'after' }
        @{ Case = 'duplicate user'; Kind = 'after' }
        @{ Case = 'exclusion'; Kind = 'plan' }
        @{ Case = 'raw recipient'; Kind = 'receipt' }
        @{ Case = 'HTTP acceptance only'; Kind = 'workflow' }
        @{ Case = 'unevaluated'; Kind = 'signIn' }
        @{ Case = 'string boolean'; Kind = 'signIn' }
        @{ Case = 'unconfirmed delete'; Kind = 'rollback' }
        @{ Case = 'coerced status'; Kind = 'rollback' }
        @{ Case = 'read forbidden'; Kind = 'terminal' }
        @{ Case = 'audit gap'; Kind = 'audit' }
        @{ Case = 'transient enforcement'; Kind = 'audit' }
        @{ Case = 'unexpected change'; Kind = 'audit' }
    ) {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        $record = $artifacts[$Kind]
        switch ($Case) {
            'enabled' { $record.policy.state = 'enabled' }
            'nested ID' { $record.policy.id = $expected.runId }
            'condition' { $record.policy.conditions['extra'] = $null }
            'duplicate user' { $record.policy.conditions.users.includeUsers = @($expected.userId, $expected.userId) }
            'exclusion' { $record.policy.conditions.users.excludeGroups = @() }
            'raw recipient' { $record.rawRecipient = 'synthetic' }
            'HTTP acceptance only' { $record.actionStatus = 'Accepted' }
            'unevaluated' { $record.result = 'reportOnlyNotApplied' }
            'string boolean' { $record.enforced = 'false' }
            'unconfirmed delete' { $record.status = 202 }
            'coerced status' { $record.status = '204' }
            'read forbidden' { $record.status = 403 }
            'audit gap' { $record.gaps = @('gap') }
            'transient enforcement' { $record.enforcementCount = 1 }
            'unexpected change' { $record.unexpectedChangeCount = 1 }
        }
        $expected.sha256[$Kind] = Get-TestDigest $record
        { Confirm-TestPacket $packet } | Should -Throw "*$Kind record*"
    }

    It 'rejects invalid ordering at <Kind>' -ForEach @(
        @{ Kind = 'before'; Time = '2025-01-01T09:59:59Z' }
        @{ Kind = 'signIn'; Time = '2025-01-01T10:01:00Z' }
        @{ Kind = 'risk'; Time = '2025-01-01T10:02:00Z' }
        @{ Kind = 'receipt'; Time = '2025-01-01T10:03:00Z' }
        @{ Kind = 'after'; Time = '2025-01-01T10:07:00Z' }
        @{ Kind = 'terminal'; Time = '2025-01-01T10:07:00Z' }
        @{ Kind = 'terminal'; Time = '2025-01-01T10:30:01Z' }
        @{ Kind = 'audit'; Time = '2025-01-01T10:29:59Z' }
        @{ Kind = 'audit'; Time = '9999-01-01T10:00:00Z' }
    ) {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        $artifacts[$Kind].observedAt = $Time
        $expected.sha256[$Kind] = Get-TestDigest $artifacts[$Kind]
        { Confirm-TestPacket $packet } | Should -Throw '*chronology*'
    }

    It 'requires independent selectors, exact approval, distinct witnesses and requests' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        foreach ($key in @($expected.Keys)) {
            $saved = $expected[$key]
            $expected.Remove($key)
            { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
            $expected[$key] = $saved
        }
        foreach ($key in 'principalId','rollbackOwnerId') {
            $expected.witnessId = $expected[$key]
            { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
        }
        $expected.witnessId = $artifacts.plan.witnessId
        $expected.readRequestId = $expected.deleteRequestId
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
        $expected.readRequestId = $artifacts.terminal.readRequestId
        $expected.appId = $expected.policyId
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
        $expected.appId = $artifacts.signIn.appId
        $expected.approvedAt = $expected.windowStart
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
    }

    It 'rejects unapproved, empty or extra manifest fields' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $expected['Count'] = $expected.Count
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
        $expected.Remove('Count')
        $expected.route = 'user'
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
        $expected.route = 'admin'
        $expected.userId = [guid]::Empty.ToString()
        { Confirm-TestPacket $packet } | Should -Throw '*expectations*'
    }

    It 'rejects an unzoned service timestamp even with the pinned digest' {
        $packet = Get-TestPacket
        $packet.Artifacts.before.observedAt = '2025-01-01T10:01:00'
        $packet.Expected.sha256.before = Get-TestDigest $packet.Artifacts.before
        { Confirm-TestPacket $packet } | Should -Throw '*before timestamp*'
    }

    It 'rejects a consistent replacement run under the original approval' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        foreach ($key in $artifacts.Keys) {
            $artifacts[$key].runId = '00000000-0000-4000-8000-000000000024'
            $expected.sha256[$key] = Get-TestDigest $artifacts[$key]
        }
        { Confirm-TestPacket $packet } | Should -Throw '*plan record*'
    }

    It 'rejects ambiguous or malformed evidence and pins original bytes before normalization' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        $json = $artifacts | ConvertTo-Json -Depth 32 -Compress
        $manifest = $expected | ConvertTo-Json -Depth 32 -Compress
        foreach ($bad in @(
            $json.Replace('"state":','"st\u0061te":"enabled","state":')
            $json.Replace('"userId":','"USERID":null,"userId":')
            $json.Replace('"status":204','"status":204.0')
            $json.Insert(1, '"extra":{},')
            "[$json]"
            "$json{}"
        )) {
            { Confirm-AzdRiskCaCanaryEvidence $manifest $bad } | Should -Throw '*artifact set*'
        }
        $bad = $json.Replace('"status":204','"status": 204')
        { Confirm-AzdRiskCaCanaryEvidence $manifest $bad } | Should -Throw '*rollback digest*'
        $duplicate = $manifest.Insert(1, '"witnessId":null,')
        { Confirm-AzdRiskCaCanaryEvidence $duplicate $json } | Should -Throw '*expectations*'
    }

    It 'converts a service projection for the unchanged snapshot checker without hiding drift' {
        $packet = Get-TestPacket
        $expected = $packet.Expected
        $artifacts = $packet.Artifacts
        $service = @{ policy = $artifacts.before.policy; observedAt = [datetime]::UtcNow.AddSeconds(-5).ToString('yyyy-MM-ddTHH:mm:ssZ') }
        $selectors = @{}
        foreach ($key in 'tenantId','subscriptionId','principalId','policyId') { $service[$key] = $expected[$key] }
        foreach ($key in 'tenantId','subscriptionId','principalId','policyId','userIds','applicationClientIds',
            'emergencyGroupIds','emergencyUserIds') { $selectors[$key] = $expected[$key] }
        $snapshot = ConvertTo-AzdRiskCaCanaryReadbackJson ($service | ConvertTo-Json -Depth 32)
        (Confirm-AzdRiskCaCanaryReadback @selectors -ReadbackJson $snapshot).disposition |
            Should -BeExactly 'supplied-report-only-readback-matched'
        $service.policy.conditions['extra'] = 'unapproved'
        $snapshot = ConvertTo-AzdRiskCaCanaryReadbackJson ($service | ConvertTo-Json -Depth 32)
        { Confirm-AzdRiskCaCanaryReadback @selectors -ReadbackJson $snapshot } | Should -Throw '*differs*'
        $service.policy.id = $expected.runId
        { ConvertTo-AzdRiskCaCanaryReadbackJson ($service | ConvertTo-Json -Depth 32) } | Should -Throw
        { ConvertTo-AzdRiskCaCanaryReadbackJson ($artifacts.before | ConvertTo-Json -Depth 32) } | Should -Throw
    }
}
