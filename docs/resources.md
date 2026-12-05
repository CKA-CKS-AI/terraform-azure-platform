# Resources and Terraform workflows

This page explains what the configuration creates, why it is there, what would be different without it, and how the GitHub Actions jobs deploy and import resources. For commands and rebuild order, see [EXECUTION.md](EXECUTION.md).

## How the project fits together

```text
GitHub Actions --OIDC--> Microsoft Entra deployment identity
       |                         |
       |                         +--> Azure management permissions
       +--> Azure Blob state: dev.tfstate / rbac-dev.tfstate
       |
       +--> workload resource group
              +--> VNet, subnets, NSGs, Bastion and private VM
              +--> Storage and Key Vault via private endpoints and DNS
              +--> monitoring and VM backup
```

`infrastructure/` is the workload root. `rbac-pipeline/` manages workload permissions in a separate state and calls `rbac-bootstrap/` as a module. `foundation/` defines an optional, separate foundation for a backend, identity, permissions and GitHub configuration. These roots are not all applied by the deploy workflow.

The tables describe **configured resources**, not a guarantee that every optional resource currently exists in Azure. For example, the VM login group assignment is conditional, and an existing backend or identity may have been bootstrapped rather than created by `foundation/`.

The dev configuration uses `10.10.0.0/16` and prod uses `10.20.0.0/16`. Resource names incorporate environment, location and, for Storage and Key Vault, a configured suffix. Values and secrets are supplied by environment files and GitHub Actions settings.

## Workload resources

### Resource group and network

Source: `infrastructure/main.tf`, `modules/network/main.tf`, `modules/bastion/main.tf`.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| Workload resource group | Groups environment resources under a common Azure management and permission scope. | Resources need another group and permissions must be scoped differently. |
| Resource-group `CanNotDelete` lock | Blocks accidental deletion of the group and inherited resources. It does not prevent normal updates. | An authorized user could delete the group more easily. Intentional teardown requires dealing with the lock. |
| Virtual network (VNet) | Gives the workload a private IP address space. | There is no project network for the VM, Bastion and private endpoints. |
| Workload subnet | Places the VM in a dedicated subnet. | The VM cannot attach to the intended network segment. |
| Private-endpoint subnet | Places Storage and Key Vault endpoints in a separate subnet. Private endpoint network policies are disabled on this subnet in the current configuration. | The configured endpoints have no intended subnet; NSG policy enforcement for endpoints needs separate design. |
| `AzureBastionSubnet` | Dedicated subnet required for the Bastion host. Dev and prod use a `/26` subnet. | Bastion cannot be deployed as configured. |
| Network security groups, rules and subnet associations | Attach one NSG to each subnet. Workload SSH is allowed from the Bastion subnet; Bastion has its required inbound and outbound rules. Azure's default NSG rules also apply. | The explicit traffic controls and subnet associations would not be enforced. Private endpoint network policies remain disabled as noted above. |
| Bastion public IP | A static Standard public IP provides the entry point to Bastion, not to the VM. | The configured Bastion host has no public entry point. |
| Azure Bastion | Provides browser-based access to the private VM without giving the VM a public IP. This configuration uses Standard SKU, two scale units, and disables features including file copy and tunneling. | Operators need another secure access path, such as a VPN or private management network. |

Bastion accepts HTTPS from the `Internet` service tag in this configuration. That is not equivalent to restricting access to a specific corporate IP range.

### Compute and identity

Source: `modules/compute/main.tf`.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| VM network interface | Connects the VM to the workload subnet with a dynamically allocated private IP. | The VM cannot connect to the configured VNet. No public VM IP is configured. |
| Ubuntu 22.04 Linux VM and OS disk | Provides the private compute host. The default size is `Standard_F1as_v7`; the OS disk uses Standard LRS. Password authentication is disabled and a bootstrap SSH public key is required. | There is no workload compute host or OS disk. A bootstrap key change can cause a VM replacement, so review the plan. |
| VM boot diagnostics | Enables boot diagnostics using the VM's configured managed diagnostics storage. | Diagnosing startup problems is harder. |
| VM system-assigned managed identity | Gives the VM an Entra identity tied to its lifecycle. | Applications need another identity or credential to access Azure services. |
| `AADSSHLoginForLinux` VM extension | Enables Entra-based SSH sign-in on the VM. | Entra SSH sign-in is unavailable; the configured bootstrap SSH key remains a separate access mechanism. |
| VM Administrator Login role assignment | Grants the configured Entra group administrator login at VM scope. Created **only** when `vm_login_group_object_id` is supplied. | That group is not granted administrator login by this configuration. The extension alone does not grant access. |
| Storage Blob Data Reader assignment | Grants the VM's managed identity Blob read access on the workload storage account. | That identity cannot read blobs through this role; network access alone does not grant authorization. |

### Data services and private access

Source: `modules/storage/main.tf`, `modules/keyvault/main.tf`, `modules/private-endpoint/main.tf`, `infrastructure/main.tf`.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| Workload Storage account | Holds application blob data. It uses Standard LRS, TLS 1.2 minimum, HTTPS, no public network access, no shared-key access, Blob versioning and seven-day blob/container soft-delete retention. | The application has no configured Blob account. LRS is not geo-redundancy; soft delete does not protect against every account-loss scenario. |
| Private Blob container | Provides the `application-data` container by default, without anonymous public access. | There is no configured application container. |
| Key Vault | Provides an RBAC-authorized vault for secrets, keys and certificates, with public network access disabled, 90-day soft delete and purge protection. This configuration does not create secrets or give the VM a Key Vault role. | There is no configured vault. Access to an alternative secret store would need to be designed separately. |
| Blob and vault private endpoints and service connections | Give the VNet private connectivity to the Blob service and Key Vault. | The private-only services need another approved network path; clients cannot rely on their public endpoints. |
| Blob and vault private DNS zones | Resolve the private-link service names to private endpoints for clients using the linked VNet DNS path. | Clients may resolve public addresses or fail to reach the private-only services. |
| Private DNS zone groups and VNet links | Associate each endpoint with its zone and link each zone to the VNet. | The configured automatic DNS association or VNet resolution is missing; a different DNS integration would be needed. |

The private endpoints provide network connectivity, not permission to read blobs or secrets. Key Vault purge protection can prevent immediate reuse of a deleted vault name.

### Monitoring and recovery

Source: `modules/monitoring/main.tf`, `modules/recovery-vault/main.tf`, `infrastructure/main.tf`.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| Log Analytics workspace | Stores diagnostic data with a configured 30-day retention period. | The configured diagnostics have no workspace destination for centralized queries. |
| Diagnostic settings for VM, Storage and Key Vault | Send available diagnostic category groups and metrics for those resources to the workspace. | Those configured logs and metrics are not routed to the workspace. |
| Blob `StorageRead` diagnostic setting | Sends Blob service read logs to the workspace. | Blob read activity is not sent by this setting. |
| VM CPU metric alert | Evaluates average CPU above 80% over 15 minutes every five minutes, at severity 2. | This configured high-CPU alert is absent. No action group is configured, so do not assume email or other notifications are sent. |
| Recovery Services vault and its managed identity | Provides the VM backup vault; this configuration selects geo-redundant vault storage. | There is no configured vault for this VM backup. Geo-redundancy is not a substitute for testing restores. |
| Daily VM backup policy | Schedules backup at 23:00 UTC and retains daily recovery points for 30 days. | There is no configured schedule or retention rule for the protected VM. |
| Protected VM association | Connects the VM to the vault and backup policy. | Creating a vault and policy alone would not protect this VM. Verify that backup jobs actually succeed. |
| Vault `CanNotDelete` lock | Helps protect the Recovery Services vault from accidental deletion. | An authorized user could delete the vault more easily; backup and soft-delete restrictions may still apply. |

The monitoring module reads Azure's diagnostic categories using a Terraform **data source**. Reading those categories does not create a separate Azure resource.

## Foundation and deployment permissions

### State backend

Terraform state maps resource addresses to Azure IDs. It can contain sensitive values and must be protected. The workload and permissions workflows use different blob keys, for example `dev.tfstate` and `rbac-dev.tfstate`; prod uses corresponding prod keys.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| Backend resource group | Gives the state account a separate management scope from the workload. | State and workload lifecycles are harder to separate. |
| Backend storage account and private container | Store remote state and provide a Blob lease for state locking. The foundation module configures ZRS, Blob versioning, 30-day soft delete and disables shared-key access. | Terraform must use another backend or local state; shared state and safe coordination are lost. |
| Backend account `CanNotDelete` lock | Helps prevent accidental deletion of the state account. | An authorized user could delete the account and lose its state. This is different from a Terraform state lease. |
| Backend Blob Data Contributor role | Allows the deployment identity to read and write state using Entra authentication. | Terraform can authenticate to Azure but receive 403 when accessing the state blob. |

The existing backend can instead be created by `scripts/bootstrap-state-backend.sh`: its defaults use `stateresourcegroup`, `devoplstate2026`, and `dev-tfstate`, with Standard LRS and a firewall. The foundation backend module has different names and settings, including disabled public network access. Do not assume the script-created backend and the foundation module describe the same Azure account.

Blob versioning and soft delete help recover data **within an existing account**; they do not automatically restore a deleted storage account. Keep separate state backups. An empty replacement backend does not recover old state.

### Identity, authorization and GitHub configuration

Source: `foundation/main.tf`, `modules/identity/`, `modules/federated-identity/`, `modules/role-assignment/`, `modules/github/`, `rbac-bootstrap/main.tf`.

| Resource | Why it is deployed / with it | Without it |
|---|---|---|
| Entra application and service principal | Represent the deployment identity in Entra and Azure. | GitHub needs another Azure identity to authenticate and receive permissions. |
| Federated credentials for `main`, `dev` and `prod` | Allow matching GitHub OIDC tokens to be exchanged for Azure credentials without a stored client secret. The configured subjects include repository owner/repository IDs. | OIDC login for those subjects fails unless another matching credential exists. |
| Foundation custom deployer role definition and assignment | Define and grant a set of Azure management actions at the configured scope. | An alternative role must provide the required resource-management permissions. The configured custom actions do **not** include Microsoft Compute write actions, so VM deployment also needs suitable additional permissions. |
| Conditional Role Based Access Control Administrator assignment | Permits the deployment principal to manage only the configured Virtual Machine Administrator Login and Storage Blob Data Reader role assignments under the condition. `rbac-bootstrap/` manages a resource-group-scoped version. | Terraform may fail with 403 when creating those workload role assignments. The condition is not unrestricted role administration. |
| Locks Contributor assignment | Allows the deployment principal to manage Azure resource locks at its assigned scope. | Creating or changing the configured management locks can fail with 403. |
| Subscription monthly budget | Foundation defines a subscription budget, defaulting to 100 in the subscription billing currency. | This configured spending threshold is absent. Its notification is disabled, so it does not currently send a budget alert. |
| GitHub repository and default `main` branch | Foundation can define the repository and its default branch. The configured default visibility is public. | Source and automation need to be hosted and configured elsewhere. |
| Vulnerability alerts and branch protection | Foundation enables repository vulnerability alerts and configures signed commits, a pull-request review and the `Terraform checks` status check for `main`. | Those configured repository safeguards would not be enforced. |
| GitHub `dev` and `prod` environments | Scope deployment protection and environment-specific OIDC subjects. The foundation config sets protected-branch policies; prod has a five-minute wait and prevents self-review. Team reviewers are configured only when a team is supplied. | Those environment-specific policies and subjects are absent. An approval is required only when environment protection is actually configured. |
| GitHub Actions variables | Supply non-secret Azure IDs, backend and project settings to the workflows. The VM bootstrap public key is supplied as a repository Actions secret; other variables needed by the workflows must also be configured. | Jobs can fail validation, authentication or backend initialization. Do not put credentials into repository variables or state documentation. |

The permission workflow cannot grant itself its first administrative privileges: an authorized administrator must establish the required Azure role-assignment and backend access first. The assignment demo may use a broader existing identity and `demo-open` backend networking; these are not a production least-privilege design.

The `github_team`, Azure resource-group, role-definition and diagnostic-category **data sources** look up existing information; Terraform does not create those looked-up objects. A system-assigned identity, managed OS disk and private endpoint DNS zone group are configured as parts of their parent resources, not separate standalone Terraform declarations.

## How the GitHub Actions workflows run

### 1. Terraform pull request checks

`.github/workflows/terraform-pr-checks.yml` runs for relevant pull-request changes targeting `main`; it does not deploy:

1. Checks out the code, installs Terraform 1.11.4 and checks formatting.
2. Initializes without a backend and validates the workload, foundation and permissions roots.
3. Runs Terraform diagnostic-import tests and mocked discovery tests.
4. Runs TFLint, tfsec and Checkov.

These checks do not prove that a live Azure deployment, quota, permissions or network access will succeed.

### 2. Terraform deploy

`.github/workflows/terraform-deploy.yml` runs for relevant pushes to `main` (dev) or manual dispatch (`dev` or `prod`). Manual `action=deploy` runs plan and apply; `action=recover_lock` runs only the separate recovery job.

Before the final plan, the workflow creates or reconciles the resource group, runs the protected permissions workflow, and, when needed, plans and applies the missing diagnostic parents. These narrowly targeted bootstrap plans are reviewed separately; prerequisite plans with updates, replacements or deletions are rejected. The final plan remains untargeted. The deployment identity must already have authority outside a deleted group to create it and grant roles.

**Plan job**

1. Checks out the commit, validates the repository SSH public-key secret, installs Terraform 1.11.4, and logs in to Azure through OIDC.
2. Temporarily opens backend network access and probes Blob data-plane access. `restricted` mode allowlists the runner IP; optional `demo-open` temporarily permits all public IPs, but still requires Azure authentication. Cleanup is attempted, not guaranteed if a runner is interrupted.
3. Initializes the chosen Azure backend, retrying certain transient 403 errors. It then discovers the four matching diagnostic settings described below.
4. Runs `terraform validate`, checks the environment contract, and creates a saved plan with the environment's `.tfvars` and a five-minute state-lock timeout.
5. Renders a readable plan and uploads both the binary and text plan as an artifact for seven days. The cleanup step attempts to restore backend networking.

**Apply job**

1. Runs only after plan succeeds, targets the selected GitHub environment, and is subject to that environment's configured protection rules.
2. Checks out the same code, logs in, opens backend access and initializes the backend again.
3. Downloads the plan for the **same run attempt** and applies that exact saved plan with a five-minute lock timeout. If the artifact is missing on a failed-job-only rerun, start a fresh run or rerun all jobs to create and review a new plan.
4. Verifies expected outputs, uploads the deployment outputs for 30 days and attempts to restore backend networking.

Plan files can contain sensitive data even when console output hides it. Limit artifact access and do not commit plan or state files.

**Recover state lock job**

This job runs only when manually requested on `main`. It validates the selected state, exact lock ID and confirmation that no other Terraform writers exist, waits for the selected environment's configured protection, initializes the selected backend and runs `terraform force-unlock`. It does not deploy. A normal deployment never force-unlocks automatically; a stale lease may require this manual recovery.

### 3. Terraform workload permissions

`.github/workflows/terraform-rbac.yml` runs as part of deployment after the group exists, or can be manually dispatched on `main` for `dev` or `prod`.

1. The **plan** job targets the selected protected environment, checks out code, installs Terraform and logs in with OIDC. It opens backend access and initializes `rbac-<environment>.tfstate`.
2. Azure CLI looks for the three expected role assignments for the deployment principal at the **exact resource-group scope**. Multiple matching assignments for the same role cause discovery to fail rather than choosing one.
3. Terraform validates, creates and renders a saved permissions plan, and uploads it for seven days. Cleanup attempts to restore the backend network settings.
4. After the plan succeeds, the **apply** job targets the same environment, initializes the backend, downloads the same-attempt plan and applies it. Both jobs are subject to configured environment protection rules.

All deployment and permissions workflows use the `terraform-main` concurrency group; it coordinates these GitHub runs, not Terraform processes on other machines. Plans and applies wait up to five minutes for locks, but a stale lease is not automatically removed.

## How Terraform imports work

Terraform normally creates a configured resource that is missing from its state. If that Azure object already exists, creation can fail with an **already exists** error. An `import` block tells Terraform which existing Azure ID belongs at a configured Terraform address:

1. The workflow discovers a supported, exact match using Azure CLI and passes its ID selection to Terraform as an input variable.
2. Terraform reads the existing resource and includes an **import** in the saved plan. It may also propose updates or replacements to make the object match the configuration.
3. A reviewer checks the import and all proposed changes. On apply, Terraform records the address-to-ID mapping in the selected state and applies the approved changes.
4. Future plans refresh and compare the managed object to configuration. An already-managed address does not need to be imported again.

Import does **not** automatically move an object out of another state, recreate missing resources, or guarantee a no-change plan. Never manage the same Azure object from two active Terraform states. Verify ownership and resolve duplicates before approval.

### Automatic diagnostic imports

The workload plan derives the expected IDs and names from `infrastructure/imports.tf` and checks Azure for exactly these settings:

| Selection | Terraform address |
|---|---|
| `compute` | `module.monitoring.azurerm_monitor_diagnostic_setting.this["compute"]` |
| `keyvault` | `module.monitoring.azurerm_monitor_diagnostic_setting.this["keyvault"]` |
| `storage` | `module.monitoring.azurerm_monitor_diagnostic_setting.this["storage"]` |
| `storage_blob_read` | `azurerm_monitor_diagnostic_setting.storage_blob_read` |

The diagnostic import ID combines the target resource ID and setting name with `|`. A missing target is treated as not yet created; authorization and other unexpected discovery errors fail the job. The discovery step retries state-lock contention before planning. It checks these configured names only: it does not discover or import every diagnostic setting in Azure.

### Automatic role-assignment imports

The permissions plan discovers only the deployment service principal's **Contributor**, **Role Based Access Control Administrator**, and **Locks Contributor** assignments at the exact workload resource-group scope. `rbac-pipeline/main.tf` maps matching IDs to `module.rbac` import blocks. Inherited assignments are not imported as resource-group assignments. If matching assignments are ambiguous or discovery is unauthorized, the plan job fails for investigation.

### Other existing resources

The automatic discovery above covers only those four diagnostic settings and three role assignments. Existing resource groups, VMs, networks, storage accounts, vaults, locks and other resources are **not** automatically imported. If state is lost while resources remain, recover the original state or deliberately reconcile and import all surviving resources before applying. For a full rebuild and lock recovery, follow [EXECUTION.md](EXECUTION.md).
