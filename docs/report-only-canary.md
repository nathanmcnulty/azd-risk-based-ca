# Offline report-only canary

Issue #29 requires one separately approved, named test-user policy. The standard
deployment continues to reconcile its nine policies. The canary module has no
deployment entrypoint, provider transport, notification sender, or rollback action.

Import `scripts/AzdRiskCa.Canary.psm1`. Supply the independently approved subscription,
tenant and operator principal IDs, one to five test-user object IDs, and one to
five application client IDs (`appId`) to `New-AzdRiskCaCanaryPlan`. Also supply
the approved emergency user and group object IDs through `EmergencyUserIds`
and `EmergencyGroupIds`, with at least one exclusion and no directly included
emergency user. Independently verify directory identity and group membership.
The policy models
high sign-in risk with MFA in report-only state. It has no group, role, all-user
or all-application assignment. The plan does not resolve directory objects or
establish approval.

`Confirm-AzdRiskCaCanaryReadback` accepts the same independent selectors, the exact
approved policy ID, and one JSON object supplied by the evidence owner. The
object contains `subscriptionId`, `tenantId`, `principalId`, `policyId`,
`observedAt` (offset-aware round-trip timestamp from the last 15 minutes),
and `policy`. Keep the full policy body fields and values from the exact
observation in `policy`. Keep service metadata, including the policy ID, outside
that body. Use the plan's sorted order for user and application ID arrays. Do
not discard any condition or control when preparing the evidence. The verifier
rejects extra or duplicate fields and any difference from the planned body.

A match confirms the supplied observation agrees with the plan. Independently
authenticated readback, report observation, recipient and delivery approval,
and rollback ownership and verification are separate native evidence.
