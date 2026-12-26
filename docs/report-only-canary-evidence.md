# Offline canary evidence for #29

`Confirm-AzdRiskCaCanaryEvidence` checks a single supplied historical run. Its
success disposition is `supplied-report-only-evidence-matched` and
`nativeProofAuthenticated` is always false. A local author can fabricate a
consistent pair of inputs. The caller must independently establish approval,
custody, identity mapping, service provenance, audit completeness and witness
independence. Matching files can be replayed. A match grants no permissions
and cannot establish actual delivery, absence of enforcement or cleanup.

Keep the live canary, recipient and rollback holds in place. This module has
no network, authentication, deployment, notification or rollback entry point.
Use only synthetic data for review. Never commit live identities, callback
URLs, raw messages, tokens or provider exports.

## Offline review

Use PowerShell 7.6.6 with Pester 6.2.0 already installed. From the repository root
run the two synthetic suites together.

```powershell
Import-Module Pester -RequiredVersion 6.2.0
Invoke-Pester -Path ./tests/Canary.Tests.ps1, ./tests/CanaryEvidence.Tests.ps1 -Output Detailed
```

`Get-TestPacket` in [the evidence tests](../tests/CanaryEvidence.Tests.ps1)
is the complete synthetic example. The tests generate both inputs locally
to exercise comparisons, including mutations with recomputed digests.
For a comparison with independently supplied strings use the following call.

```powershell
Import-Module ./scripts/AzdRiskCa.CanaryEvidence.psm1
Confirm-AzdRiskCaCanaryEvidence -ExpectedJson $independentManifest -EvidenceJson $suppliedPacket
```

## Independent manifest

Supply a separate, trusted JSON object. Preserve the advance approval and
approved selectors independently. Pin later event references, observed
result and artifact hashes from separately reviewed records. Never build
expectations by trusting the packet under review.

- Use canonical lowercase nonzero GUIDs for `approvalId`, `runId`, `tenantId`,
  `subscriptionId`, `principalId`, `policyId`, `userId`, `appId`, `signInId`,
  `riskEventId`, `routeId`, `recipientId`, `witnessId`, `workflowRunId`,
  `actionId`, `messageId`, `rollbackOwnerId`, `rollbackExecutorId`,
  `terminalObserverId`, `deleteRequestId`, `readRequestId` and `auditId`.
  These are opaque correlations in a redacted projection. Keep any mapping
  to native references separate. The recipient witness must differ from
  the run principal, rollback owner, rollback executor and terminal observer.
- Approve the executor who performs rollback and the observer who checks
  the terminal state separately from the accountable owner. Record both
  actor IDs in the independent manifest and approved plan even when one
  person fills all three roles. The run principal remains bound throughout.
  Missing actor IDs cannot be inferred from the owner or principal.
- Include `userIds`, `applicationClientIds`, `emergencyUserIds` and
  `emergencyGroupIds` arrays for the [existing plan](report-only-canary.md).
  Use empty arrays for unused exclusions. The selected user and app must
  belong to their respective approved sets.
- Set `route` to `admin` or `user`. A user route requires the selected user
  as recipient. Pin one evaluated `result` of `reportOnlySuccess`,
  `reportOnlyFailure` or `reportOnlyInterrupted`.
- Supply `approvedAt`, `windowStart` and `windowEnd` in strictly increasing
  order. All times use UTC `yyyy-MM-ddTHH:mm:ssZ` with optional one to
  seven fractional digits before Z. Future observations fail.
- Supply a `sha256` object with the ten artifact names below as keys.
  Each value is the lowercase SHA-256 hex digest of the corresponding
  original JSON object from opening through closing brace, encoded as
  UTF-8 without BOM. Preserve internal whitespace, escaping and field order.
  Reformatting a record changes its digest.

## Supplied packet

Use exactly one object for each row. Each carries `approvalId`, `runId`,
`subscriptionId`, `tenantId`, `principalId`, `policyId` and `observedAt`.
Every record after the plan also carries `planSha256`. Each field ending
in `Sha256` references the independently pinned artifact of that name.
The verifier rejects unknown fields, duplicate or case-aliased keys,
wrong types and mismatched correlations.

| Artifact | Additional required evidence |
| --- | --- |
| `plan` | Approval time as `observedAt`, both window bounds, selected `userId` and `appId`, full report-only `policy` from the existing plan, `route`, `routeId`, `recipientId`, `witnessId`, `rollbackOwnerId`, `rollbackExecutorId`, `terminalObserverId` and `rollbackAction` equal to `delete`. |
| `before`, `after` | Full observed `policy` with matching nested `id` and explicit `enforced: false` on each record. |
| `signIn` | Exact `signInId`, `userId`, `appId`, `signInRiskLevel` high, matching `evaluatedPolicyId`, pinned `result` and `enforced: false`. |
| `risk` | Same sign-in, user and app, `riskEventId`, `riskLevel` high and `signInSha256`. |
| `workflow` | Same sign-in, user, app and risk event, selected route and recipient including `routeId`, `workflowRunId`, `actionId`, `messageId`, `riskSha256` and `actionStatus` equal to `Succeeded`. |
| `receipt` | Same sign-in, user, app, risk event, route, recipient, workflow run, action and message. Include `workflowSha256`, independent `witnessId`, `recipientVisible: true` and `redacted: true`. |
| `rollback` | Exact `rollbackOwnerId`, `rollbackExecutorId`, `deleteRequestId`, `afterSha256`, `method` DELETE and numeric `status` 204. |
| `terminal` | Same owner and delete request, approved `terminalObserverId`, distinct `readRequestId`, `rollbackSha256`, `method` GET, numeric `status` 404, `errorCode` equal to `Request_ResourceNotFound` and `present: false`. |
| `audit` | Exact `windowStart` and `windowEnd`, `auditId`, `deleteRequestId`, `complete: true`, empty `gaps` array, `enforced: false`, zero `enforcementCount` and `unexpectedChangeCount`, plus `beforeSha256`, `signInSha256`, `afterSha256`, `rollbackSha256` and `terminalSha256`. |

The window includes both observations, the sign-in, risk event, successful
action, recipient witness, rollback acknowledgment and later terminal read.
The first observation precedes the sign-in. The second follows the sign-in
and is at or after the witness, before rollback. The complete audit must be
observed at or after window end. The audit summary explicitly covers the
interval between samples. Its truth still requires native review.

This narrow contract models deletion of a dedicated canary only. It does
not cover restoration of adopted policies, legacy migration, retry or other
routes. HTTP acceptance alone cannot replace a workflow action or witness.

## Service projection and snapshot comparison

For a separate fresh snapshot, `ConvertTo-AzdRiskCaCanaryReadbackJson
-ObservationJson $json` accepts the six [snapshot fields](report-only-canary.md)
with a UTC timestamp and a mandatory matching `policy.id`. It removes that
nested ID, converts the timestamp to round-trip format and sorts only
included users, excluded users and groups, and included app IDs. It keeps
duplicates, other conditions and controls for the checker to reject on drift.
Pass its output to `Confirm-AzdRiskCaCanaryReadback` with independent selectors
and policy ID. Conversion alone makes no finding. The snapshot checker keeps
its 15-minute limit. The historical verifier uses the approved window and
the same policy conversion without discarding the surrounding evidence.
