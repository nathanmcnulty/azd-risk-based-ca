# azd-risk-based-ca

[![Validation](https://github.com/nathanmcnulty/azd-risk-based-ca/actions/workflows/validate.yml/badge.svg)](https://github.com/nathanmcnulty/azd-risk-based-ca/actions/workflows/validate.yml)
[![License: Unlicense](https://img.shields.io/badge/license-Unlicense-blue.svg)](LICENSE)

Deploy a safe, report-only-first baseline of nine Microsoft Entra Conditional Access risk policies with Azure Developer CLI. Optional Teams notifications and a guided migration from the legacy Identity Protection risk policies are included.

This template helps an administrator:

- establish a report-only baseline for nine risk policies;
- optionally estimate tenant risk exposure from the previous 30 days of user sign-ins plus a current risky-user snapshot;
- deliver optional administrator and user notifications; and
- migrate from legacy Identity Protection risk policies with rollback coverage.

> This template changes tenant security policy. Read the [safety and policy guide](docs/policies-and-safety.md), prepare an emergency access path, and test the report-only results before enabling enforcement.

## Quickstart

### Before you begin

Install:

- [Azure Developer CLI](https://learn.microsoft.com/azure/developer/azure-developer-cli/install-azd)
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- PowerShell 7.6 or later
- Microsoft Graph PowerShell authentication:

```powershell
Install-PSResource Microsoft.Graph.Authentication -Version 2.42.0 -Scope CurrentUser
```

Use a feature operator with Conditional Access Administrator or Security Administrator as described in [identity and permissions](docs/identity-and-permissions.md), and Azure permission to deploy to the selected subscription. Notification modes also create Azure role assignments and therefore need permission to assign roles. Some environments already have the required Microsoft Graph permissions consented. If Graph consent has not been completed previously, the deployment may require a **Global Administrator or Privileged Role Administrator**. Entra ID P2 or Entra Suite licensing is required for risk-based Conditional Access.

### Deploy

```powershell
azd init -t nathanmcnulty/azd-risk-based-ca .
az login --tenant <tenant-id>
azd up
```

From a clone, run `azd init` without `-t`. Let azd sign in if needed and select the Azure CLI tenant. The first run asks about emergency access and defaults to nine report-only policies with notifications, TAP and historical risk counts off. Select the optional setup questions only if needed. Rerun `azd up` to reconcile the same environment.

After deployment, review the plan and applied report, Conditional Access What If results, and the emergency access path. To include a risk-exposure summary, set `AZD_CA_INCLUDE_HISTORICAL_IMPACT=true` before deployment. The counts are tenant-wide upper bounds. Follow [operations and cleanup](docs/operations-and-cleanup.md) for verification and teardown.

## What this deploys

- Nine normalized Conditional Access policies covering administrator sign-in risk, user risk remediation, security-info registration, and device registration.
- Optional Teams delivery through a tenant-local managed connection or an existing Teams Workflow webhook.
- Optional Graph risk-detection polling through an Azure Functions Flex Consumption app, or Log Analytics scheduled alerting when the workspace already receives the required risk tables.
- Local deployment reports and ownership-aware state for reconciliation and cleanup.
- An optional read-only, batched risk-exposure summary based on previous-30-day sign-in risk events and current risky-user counts.

The default is report-only policy state and no notification backend. See [configuration](docs/configuration.md) to choose notification and enforcement settings.

## Documentation

| Guide | Purpose |
| --- | --- |
| [Policies and safety](docs/policies-and-safety.md) | Policy behavior, report-only defaults, exclusions, adoption, and enablement gates |
| [Historical impact](docs/historical-impact.md) | Batched Graph risk counts, Identity Protection links, policy mapping, and limitations |
| [Identity and permissions](docs/identity-and-permissions.md) | Azure roles, Graph consent, authentication, and emergency access expectations |
| [Configuration](docs/configuration.md) | Environment values, notification choices, and common deployment examples |
| [Notifications](docs/notifications.md) | Graph polling, Log Analytics, Teams delivery, consent, and testing |
| [Legacy migration](docs/legacy-migration.md) | Capture, stage, cut over, and retire the legacy risk policies |
| [Operations and cleanup](docs/operations-and-cleanup.md) | Verification, troubleshooting, reruns, and safe teardown |
| [Development](docs/development.md) | Local validation, packaging model, release, and publishing guidance |
| [Agent-assisted deployment](docs/agent-assisted-deployment.md) | Guardrails for using an agent to inspect or operate this template |

## Cleanup

```powershell
azd down
```

This preserves Entra policies and other tenant objects by default. Set `AZD_CA_CLEANUP=true` only after reviewing the recorded ownership state and explicitly approving deletion. See [operations and cleanup](docs/operations-and-cleanup.md).

## Security and license

Keep at least one tested emergency access path outside normal Conditional Access dependencies. Report vulnerabilities through [SECURITY.md](SECURITY.md). This project is released under the [Unlicense](LICENSE).

## Reuse a Log Analytics workspace

With azd 1.40 and PowerShell 7.6, initialize the project and select a separately managed workspace in the same
subscription. Set the target environment's `AZURE_SUBSCRIPTION_ID` and
`AZURE_RESOURCE_GROUP` first. Verify the required logs, retention and
permissions for your notification mode. Listing reflects your current Azure
CLI access and may be incomplete.

```powershell
./scripts/Select-SharedWorkspace.ps1 -Environment dev
./scripts/Select-SharedWorkspace.ps1 -Environment dev -ResourceId $workspaceId -Apply
```

Omit `-Apply` to preview. Applying saves the workspace ID and location together in the named local environment. The selector rejects the deployment group and groups tagged as azd-owned. Select the notification mode separately when you are ready to deploy its billable resources.

## Upgrade an existing project

Use a trusted clone outside the installed project, with both stable release tags. From your
initialized project, review release notes and preview with
`./scripts/Update-Solution.ps1 -Source ../upstream -From $oldTag -To $newTag`.
Use tags such as `v1.2.3` matching the versions in the templates. Resolve any
conflicts manually. Repeat with `-Apply` to patch local files in a Git-backed or Gitless installation. The upgrade preserves `.azure/` and `reports/`. Review the changed files, permissions and configuration before running `azd up`. For older installations without the helper, stay in the installed project root and invoke the script by path from the reviewed checkout. If tag and template versions differ, use manual migration.
