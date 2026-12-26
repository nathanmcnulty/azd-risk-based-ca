# Development

## Local validation

PowerShell tests and Bicep validation do not authenticate to or mutate a tenant:

```powershell
./scripts/Test-Repository.ps1
```

The validation entry point parses and analyzes PowerShell, validates tracked JSON and the component inventory against its checked-in schema, runs the Pester and Node test suites, audits production npm dependencies, compiles Bicep without restoring external modules, and checks both committed and working changes for whitespace errors. It requires PowerShell 7.6 or later, the latest Node.js 26.x LTS (Lithium) patch with its bundled npm, Azure CLI with exactly Bicep v0.46.1, Pester 6.2.0 or later, and PSScriptAnalyzer 1.25.0 or later. These are contributor/test dependencies and are not administrator deployment prerequisites.

The root `.nvmrc` selects major 26. Both operating systems in the validation matrix request the latest 26.x patch. Record `node --version` and `npm --version` when qualifying a change. For a focused poller run from the repository root, use a populated npm cache and run

```sh
npm ci --offline --ignore-scripts --engine-strict --prefix src/risk-notification-poller
npm test --offline --prefix src/risk-notification-poller
```

An offline run cannot establish current npm advisory status. Keep the registry audit in normal repository validation.

The repository-level `azd-components.lock.json` is the inventory used by `azd-reference` governance tooling. It pins the adopted `azure-monitor-scheduled-query-notifications` and `flex-scheduled-poller-host` components with their versions, immutable source revisions, and per-file hashes. Keep those records aligned with the vendored files; do not list merely similar solution-owned code as an adopted component.

## Function packaging

The postprovision hook creates a temporary ZIP from the checked-in Function source and excludes any local `node_modules` or `dist` directory. Azure Functions Flex receives `package.json` and `package-lock.json` and performs the remote build through `az functionapp deployment source config-zip --build-remote true`. The remote publish completes before the `IdentityRiskEvent.Read.All` app-role grant and both happen before Conditional Access reconciliation.

### Graph poller runtime hold

**Hold deployment and release of this candidate.** The poller manifest and lock require Node.js 26.x. The [component lock](../azd-components.lock.json) still pins `flex-scheduled-poller-host` 0.1.0 at `a79ed9ab9ae2ec10ff3d3c50a011d878c9524592`. Its [FC1 host](../infra/vendor/Azd.FlexScheduledPoller/flex-scheduled-poller-host.bicep) fixes Node.js 22 without a caller override. The remote-build ZIP carries both package files, so its engine range excludes the pinned runtime.

Adopt a reviewed Node.js 26 host through the supported component sync and qualify the combined consumer before lifting the hold. Verify platform support, remote build, worker startup, identity, checkpoint and replay behavior, notification delivery and rollback separately. Local tests provide no hosted evidence.

Keep release tags and the public quickstart aligned. Run the full local validation and inspect the final diff before opening a pull request or publishing a release.

## Source releases

See [Verify a source release](release-attestation.md) for tag, provenance, and publication prerequisites.

## Microsoft references

- [Legacy risk-policy migration](https://learn.microsoft.com/entra/id-protection/howto-identity-protection-configure-risk-policies)
- [Teams Workflows incoming webhooks](https://support.microsoft.com/office/send-messages-in-teams-using-incoming-webhooks-8ae491c7-0394-4861-ba59-055e33f75498)
