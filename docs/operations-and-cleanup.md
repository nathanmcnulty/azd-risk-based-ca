# Operations and cleanup

## Verify

Review `reports/azd-risk-ca-plan.json` before enablement and `reports/azd-risk-ca-applied.json` after deployment. Confirm all nine policies in the Conditional Access portal, run What If tests, review sign-in logs, and validate the emergency access path.

When historical impact is enabled, preprovision writes `reports/azd-risk-ca-historical-impact.json` with batched Graph counts and Identity Protection investigation links. Unavailable count endpoints are recorded as unavailable rather than zero and do not block the report-only plan. Postprovision rereads every managed policy by recorded object ID and compares normalized desired request shape with actual Graph state. It writes `reports/azd-risk-ca-applied.json` and fails on any difference. Policy application is compensating-transactional: a later Graph write restores objects changed during that run in reverse order. If compensation is incomplete, the checkpoint remains for explicit cleanup and the deployment reports affected actions.

## Rerun and troubleshoot

Rerun `azd up` after correcting configuration or consent. A missing Graph module means the local prerequisite was not installed. A Teams connection that is not ready requires the normal browser authorization and another `azd hooks run postprovision`. If Graph app-role assignment returns 403, involve a **Global Administrator or Privileged Role Administrator** for the Microsoft Graph application permission and ensure the deploying context has its delegated Graph scopes. A Graph notification build failure is reported before Conditional Access policy application; rerun after the local or Azure deployment issue is resolved.

For Graph polling, monitor Function warnings containing `AZD_POLLER_RECOVERY_GAP` and the persistent `recoveryGap` field in `risk-notification-state.json`. Its `from` and `to` values bound the interval that the seven-day replay could not cover; `missingWatermark` means the previous successful query time is unknown. Reconcile that interval against available Graph/Identity Protection records and destination evidence. Retain the gap marker until the review is complete, then document any missed notifications before clearing it. A successful later poll does not silently erase the gap.

## Cleanup

```powershell
azd down
```

The default preserves Entra policies and other tenant objects. For ownership-aware cleanup:

```powershell
azd env set AZD_CA_CLEANUP true
azd down
```

Review the plan and state first. Cleanup deletes only solution-owned resources and restores adopted objects where the recorded state supports it. It does not revoke an underlying Teams connector grant that may be shared by other automation.
