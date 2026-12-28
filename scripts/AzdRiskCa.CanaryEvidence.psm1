#Requires -Version 7.6
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'AzdRiskCa.Canary.psm1') -Scope Local -ErrorAction Stop

function Assert-EvidenceMember {
    param([Text.Json.JsonElement]$Value)
    switch ($Value.ValueKind) {
        Object {
            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($member in $Value.EnumerateObject()) {
                if (-not $names.Add($member.Name)) { throw 'Ambiguous JSON member.' }
                Assert-EvidenceMember $member.Value
            }
        }
        Array { foreach ($item in $Value.EnumerateArray()) { Assert-EvidenceMember $item } }
        Number {
            if ($Value.GetRawText() -cnotmatch '\A(0|[1-9][0-9]{0,8})\z') { throw 'Invalid evidence count or status.' }
        }
    }
}

function Assert-EvidenceMatch {
    param([Text.Json.JsonElement]$Actual, $Expected)
    $reference = [Text.Json.JsonElement]::Parse((ConvertTo-Json -InputObject $Expected -Depth 32 -Compress -WarningAction Stop))
    if (-not [Text.Json.JsonElement]::DeepEquals($Actual, $reference)) {
        throw 'Evidence differs from the expected record.'
    }
}

function Read-EvidenceObject {
    param([Text.Json.JsonElement]$Value)
    if ($Value.ValueKind -ne 'Object') { throw 'Expected a single JSON object.' }
    $map = ConvertFrom-Json -InputObject $Value.GetRawText() -AsHashtable -DateKind String -Depth 32
    # Never accept a lossy conversion (including special JSON.NET properties).
    Assert-EvidenceMatch $Value $map
    return $map
}

function Assert-EvidenceFieldSet {
    param($Map, [string[]]$Names)
    if ($Map -isnot [Collections.IDictionary] -or $Map.get_Count() -ne $Names.Count) { throw 'Invalid field set.' }
    foreach ($name in $Names) {
        if (-not $Map.Contains($name)) { throw 'Missing required field.' }
    }
}

function Assert-EvidenceId {
    param($Value)
    if ($Value -isnot [string] -or $Value -cnotmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
        [guid]$Value -eq [guid]::Empty) { throw 'Expected a canonical nonempty ID.' }
}

function Read-EvidenceTime {
    param($Value)
    if ($Value -isnot [string] -or $Value -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z\z') {
        throw 'Expected a UTC timestamp.'
    }
    [datetimeoffset]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-CanonicalCanaryPolicy {
    param([Text.Json.JsonElement]$ServicePolicy, [string]$PolicyId)
    $body = Read-EvidenceObject $ServicePolicy
    if (-not [string]::Equals($ServicePolicy.GetProperty('id').GetString(), $PolicyId, [StringComparison]::Ordinal)) {
        throw 'Inconsistent service policy ID.'
    }
    $body.Remove('id')
    # Only these plan fields are unordered sets. Preserve every other condition and control.
    foreach ($field in 'includeUsers', 'excludeUsers', 'excludeGroups', 'includeApplications') {
        $section = if ($field -eq 'includeApplications') { $body.conditions.applications } else { $body.conditions.users }
        $ids = $section[$field]
        if ($ids -isnot [array]) { throw 'Expected an ID array.' }
        foreach ($id in $ids) { Assert-EvidenceId $id }
        $section[$field] = @($ids | Sort-Object)
    }
    return $body
}

function ConvertTo-AzdRiskCaCanaryReadbackJson {
    <#
    .SYNOPSIS
    Converts a supplied service observation to the existing snapshot format without verifying it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateLength(1, 32768)][string]$ObservationJson)

    $ErrorActionPreference = 'Stop'
    try {
        $observation = [Text.Json.JsonElement]::Parse($ObservationJson)
        Assert-EvidenceMember $observation
        $snapshot = Read-EvidenceObject $observation
        $ids = 'subscriptionId','tenantId','principalId','policyId'
        Assert-EvidenceFieldSet $snapshot ($ids + 'observedAt' + 'policy')
        foreach ($key in $ids) { Assert-EvidenceId $snapshot[$key] }
        $snapshot.observedAt = (Read-EvidenceTime $snapshot.observedAt).ToUniversalTime().ToString('o')
        $snapshot.policy = ConvertTo-CanonicalCanaryPolicy $observation.GetProperty('policy') $snapshot.policyId
        ConvertTo-Json -InputObject $snapshot -Depth 32 -Compress -WarningAction Stop
    } catch {
        throw 'Invalid supplied service observation.'
    }
}

function Confirm-AzdRiskCaCanaryEvidence {
    <#
    .SYNOPSIS
    Compares supplied historical evidence with independent expectations. Does not authenticate its origin.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateLength(1, 32768)][string]$ExpectedJson,
        [Parameter(Mandatory)][ValidateLength(1, 262144)][string]$EvidenceJson
    )

    $ErrorActionPreference = 'Stop'
    $stage = 'expectations'
    try {
        $manifest = [Text.Json.JsonElement]::Parse($ExpectedJson)
        Assert-EvidenceMember $manifest
        $e = Read-EvidenceObject $manifest
        $ids = @(
            'approvalId', 'runId', 'tenantId', 'subscriptionId', 'principalId', 'policyId',
            'signInId', 'userId', 'appId', 'riskEventId', 'routeId', 'recipientId', 'witnessId',
            'workflowRunId', 'actionId', 'messageId', 'rollbackOwnerId',
            'rollbackExecutorId', 'terminalObserverId', 'deleteRequestId', 'readRequestId', 'auditId'
        )
        $targets = 'userIds', 'applicationClientIds', 'emergencyUserIds', 'emergencyGroupIds'
        Assert-EvidenceFieldSet $e ($ids + $targets + @('approvedAt','windowStart','windowEnd','route','result','sha256'))
        foreach ($key in $ids) { Assert-EvidenceId $e[$key] }
        foreach ($key in $targets) {
            if ($e[$key] -isnot [array]) { throw 'Missing selector list.' }
            foreach ($id in $e[$key]) { Assert-EvidenceId $id }
        }
        if ($e.userId -cnotin $e.userIds -or $e.appId -cnotin $e.applicationClientIds -or
            $e.witnessId -in @($e.principalId, $e.rollbackOwnerId, $e.rollbackExecutorId, $e.terminalObserverId) -or
            $e.route -isnot [string] -or $e.route -cnotmatch '\A(admin|user)\z' -or
            ($e.route -ceq 'user' -and $e.recipientId -cne $e.userId) -or
            $e.result -isnot [string] -or $e.result -cnotmatch '\AreportOnly(Success|Failure|Interrupted)\z') {
            throw 'Invalid independent expectations.'
        }
        $references = @($e.approvalId, $e.runId, $e.signInId, $e.riskEventId, $e.workflowRunId,
            $e.actionId, $e.messageId, $e.deleteRequestId, $e.readRequestId, $e.auditId)
        if (($references | Sort-Object -Unique).Count -ne $references.Count) { throw 'Reused reference.' }

        $start = Read-EvidenceTime $e.windowStart
        $end = Read-EvidenceTime $e.windowEnd
        if ((Read-EvidenceTime $e.approvedAt) -ge $start -or $start -ge $end -or $end -gt [datetimeoffset]::UtcNow) {
            throw 'Invalid approved window.'
        }
        $plan = New-AzdRiskCaCanaryPlan -SubscriptionId $e.subscriptionId -TenantId $e.tenantId -PrincipalId $e.principalId `
            -UserIds $e.userIds -ApplicationClientIds $e.applicationClientIds `
            -EmergencyUserIds $e.emergencyUserIds -EmergencyGroupIds $e.emergencyGroupIds

        # Hash the original object text before any sorting or timestamp conversion.
        $stage = 'artifact set'
        $packet = [Text.Json.JsonElement]::Parse($EvidenceJson)
        Assert-EvidenceMember $packet
        $kinds = 'plan','before','signIn','risk','workflow','receipt','after','rollback','terminal','audit'
        Assert-EvidenceFieldSet $e.sha256 $kinds
        if ($packet.ValueKind -ne 'Object' -or @($packet.EnumerateObject()).Count -ne $kinds.Count) {
            throw 'Expected exactly one artifact per role.'
        }
        $times = @{}
        foreach ($kind in $kinds) {
            $stage = "$kind digest"
            $artifact = $packet.GetProperty($kind)
            $bytes = [Text.UTF8Encoding]::new($false, $true).GetBytes($artifact.GetRawText())
            $digest = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
            if ($e.sha256[$kind] -isnot [string] -or -not $digest.Equals($e.sha256[$kind])) { throw 'Digest mismatch.' }
            $stage = "$kind timestamp"
            $times[$kind] = Read-EvidenceTime $artifact.GetProperty('observedAt').GetString()
        }

        $stage = 'chronology'
        if ($times.plan -ne (Read-EvidenceTime $e.approvedAt) -or
            $times.before -lt $start -or $times.before -ge $times.signIn -or $times.signIn -ge $times.after -or
            $times.signIn -gt $times.risk -or $times.risk -gt $times.workflow -or $times.workflow -gt $times.receipt -or
            $times.receipt -gt $times.after -or $times.after -ge $times.rollback -or
            $times.rollback -ge $times.terminal -or $times.terminal -gt $end -or
            $times.audit -lt $end -or $times.audit -gt [datetimeoffset]::UtcNow) { throw 'Invalid event order.' }

        $scope = @{
            approvalId = $e.approvalId; runId = $e.runId; tenantId = $e.tenantId
            subscriptionId = $e.subscriptionId; principalId = $e.principalId; policyId = $e.policyId
        }
        $signIn = @{ signInId = $e.signInId; userId = $e.userId; appId = $e.appId }
        $route = @{ route = $e.route; routeId = $e.routeId; recipientId = $e.recipientId }
        $riskEvent = $signIn + @{ riskEventId = $e.riskEventId }
        $message = $riskEvent + $route + @{
            workflowRunId = $e.workflowRunId; actionId = $e.actionId; messageId = $e.messageId
        }
        $window = @{ windowStart = $e.windowStart; windowEnd = $e.windowEnd }
        $rollback = @{ rollbackOwnerId = $e.rollbackOwnerId; deleteRequestId = $e.deleteRequestId }
        $records = @{
            plan = $window + $route + @{
                policy = $plan.policy; observedAt = $e.approvedAt; witnessId = $e.witnessId
                userId = $e.userId; appId = $e.appId
                rollbackOwnerId = $e.rollbackOwnerId; rollbackAction = 'delete'
                rollbackExecutorId = $e.rollbackExecutorId; terminalObserverId = $e.terminalObserverId
            }
            before = @{ enforced = $false }
            after = @{ enforced = $false }
            signIn = $signIn + @{
                signInRiskLevel = 'high'; evaluatedPolicyId = $e.policyId; result = $e.result; enforced = $false
            }
            risk = $riskEvent + @{ signInSha256 = $e.sha256.signIn; riskLevel = 'high' }
            workflow = $message + @{ riskSha256 = $e.sha256.risk; actionStatus = 'Succeeded' }
            receipt = $message + @{
                workflowSha256 = $e.sha256.workflow; witnessId = $e.witnessId
                redacted = $true; recipientVisible = $true
            }
            rollback = $rollback + @{
                rollbackExecutorId = $e.rollbackExecutorId
                method = 'DELETE'; status = 204; afterSha256 = $e.sha256.after
            }
            terminal = $rollback + @{
                terminalObserverId = $e.terminalObserverId
                method = 'GET'; status = 404; errorCode = 'Request_ResourceNotFound'; present = $false
                readRequestId = $e.readRequestId; rollbackSha256 = $e.sha256.rollback
            }
            audit = $window + @{
                auditId = $e.auditId; complete = $true; gaps = @(); enforcementCount = 0
                signInSha256 = $e.sha256.signIn; rollbackSha256 = $e.sha256.rollback
                unexpectedChangeCount = 0; enforced = $false; deleteRequestId = $e.deleteRequestId
                beforeSha256 = $e.sha256.before; afterSha256 = $e.sha256.after; terminalSha256 = $e.sha256.terminal
            }
        }
        foreach ($kind in $kinds) {
            $stage = "$kind record"
            $artifact = $packet.GetProperty($kind)
            $expected = $scope + $records[$kind]
            if ($kind -ne 'plan') {
                $expected.planSha256 = $e.sha256.plan
                $expected.observedAt = $artifact.GetProperty('observedAt').GetString()
            }
            if ($kind -in 'before','after') {
                $policy = $artifact.GetProperty('policy')
                $canonical = ConvertTo-CanonicalCanaryPolicy $policy $e.policyId
                Assert-EvidenceMatch ([Text.Json.JsonElement]::Parse(($canonical | ConvertTo-Json -Depth 32))) $plan.policy
                $expected.policy = Read-EvidenceObject $policy
            }
            Assert-EvidenceMatch $artifact $expected
        }
    } catch {
        throw "Supplied canary evidence rejected at $stage."
    }

    [pscustomobject]@{
        disposition = 'supplied-report-only-evidence-matched'
        nativeProofAuthenticated = $false
        runId = $e.runId
        planSha256 = $e.sha256.plan
    }
}

Export-ModuleMember -Function Confirm-AzdRiskCaCanaryEvidence, ConvertTo-AzdRiskCaCanaryReadbackJson
