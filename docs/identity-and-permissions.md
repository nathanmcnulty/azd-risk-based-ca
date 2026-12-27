# Identity and permissions

## Azure access

The operator needs Azure CLI access to the target subscription and permission to create or update the selected resource group. Notification modes deploy managed identities and Azure role assignments, so the operator also needs `Microsoft.Authorization/roleAssignments/write`, such as through Owner, User Access Administrator, or Role Based Access Control Administrator in addition to resource deployment permission. The Azure subscription tenant and the Microsoft Graph tenant must match.

## Microsoft Graph access

The baseline setup scopes are `Policy.Read.All`, `Policy.ReadWrite.ConditionalAccess`, `RoleManagement.Read.Directory`, and `User.Read`. Configured groups add `Group.Read.All`. Historical impact adds `AuditLog.Read.All` and `IdentityRiskyUser.Read.All` during preprovision only. Graph polling adds `Application.Read.All` and `AppRoleAssignment.ReadWrite.All` to grant the Function identity `IdentityRiskEvent.Read.All`.

Conditional Access policy and authentication-strength writes support Conditional Access Administrator or Security Administrator as the least-privileged built-in roles. Security Administrator can also read the sign-in and risky-user APIs used by the exposure summary. To generate the optional summary, a Conditional Access Administrator needs additional supported read roles such as Reports Reader for sign-ins and Security Reader for risky users.

Graph notification mode has a separate consent boundary. It assigns the Microsoft Graph application permission `IdentityRiskEvent.Read.All` to the Function service principal. Tenant-wide consent or assignment for that Microsoft Graph app role must be completed by a **Global Administrator or Privileged Role Administrator**; Security Administrator, Conditional Access Administrator, and Azure RBAC roles do not confer that authority. The postprovision hook also requests delegated `Application.Read.All` and `AppRoleAssignment.ReadWrite.All` in the deploying administrator's Graph context to inspect and assign the role. Those client permissions are a separate consent prerequisite and are not supplied by the feature-operation roles.

Interactive setup initializes Microsoft Graph PowerShell through its standard broker or browser connection and checks the account against Azure CLI for the azd subscription. Before issuing the read-only `/me` probe, the hook requires the selected tenant, the Global Graph environment, a delegated browser or broker credential, and the requested scopes. Microsoft Graph PowerShell can initiate device-code fallback internally. The hook rejects a returned device-code context before making Graph requests. The probe confirms the process has a usable token before planning. Unattended setup requests the required scopes from the Azure CLI user cache and uses the resulting token only in the current Graph PowerShell process. Azure CLI must already be eligible and consented for the exact scopes. A tenant that permits those scopes only for the Graph PowerShell client requires interactive setup.

## Emergency access

Prepare and test at least one emergency access path that is independent of the policies being deployed. A dedicated exclusion group is preferred. Treat group membership and existing policy adoption as security decisions, not convenience settings.

## Boundaries

Runtime notification resources use managed identity where applicable. Callback URLs are bearer secrets. Do not commit them, print them, or place them in deployment outputs.

## Microsoft references

- [Create a Conditional Access policy](https://learn.microsoft.com/graph/api/conditionalaccessroot-post-policies)
- [Create an authentication strength policy](https://learn.microsoft.com/graph/api/authenticationstrengthroot-post-policies)
- [Grant an app role to a service principal](https://learn.microsoft.com/graph/api/serviceprincipal-post-approleassignments)
- [Combine Graph requests with JSON batching](https://learn.microsoft.com/graph/json-batching)
- [List sign-ins](https://learn.microsoft.com/graph/api/signin-list)
- [List risky users](https://learn.microsoft.com/graph/api/riskyuser-list)

## Optional feature comparison

See [the notification feature matrix](notification-feature-matrix.md) for mode and route differences, source-derived permission metadata, failure fixtures and remaining live acceptance gates. The partial inventory never authorizes a grant.
