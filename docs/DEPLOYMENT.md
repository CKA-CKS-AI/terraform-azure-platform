# Azure platform deployment

## Purpose

The repository is a GitHub-driven Terraform deployment for a small Azure workload foundation. The deployment creates an isolated resource group for each environment and provisions:

- a virtual network with workload and private-endpoint subnets;
- a network security group per subnet;
- a private Ubuntu Linux virtual machine;
- a storage account and private blob container;
- a private endpoint and private DNS integration for Blob Storage;
- a Key Vault using RBAC, soft delete, purge protection, and private network access;
- a Log Analytics workspace and diagnostic settings;
- a Recovery Services Vault protected by a resource lock;
- a system-assigned managed identity for the VM;
- the minimum storage data-plane role required by the VM.

The active Terraform root is [infrastructure/](../infrastructure/). The reusable implementations are under [modules/](../modules/). There is one deployable platform path to prevent configuration drift.

## End-to-end execution

```mermaid
flowchart TD
    A[Developer opens pull request] --> B[terraform-pr-checks.yml]
    B --> C[fmt, init without backend, validate]
    C --> D[TFLint, tfsec, Checkov]
    D --> E[Code review]
    E -->|Merge| F[main branch]
    F --> G[Run workflow on main]
    G --> G1[Auto dev on infrastructure merge; manual prod]
    G1 --> H[OIDC login to Microsoft Entra ID]
    H --> I[Terraform init against Azure Blob state]
    I --> J[Plan selected environment]
    J --> K[Store immutable plan artifacts]
    K --> L[GitHub Environment approval]
    L --> M[Apply exactly the stored plan]
    M --> N[Verify and upload outputs]
```

Workload infrastructure changes merged to `main` automatically start a `dev` plan. The Apply job waits at the protected `dev` GitHub Environment for reviewer approval. Production remains a manual dispatch from `main` after dev validation. Both environments use the same Azure subscription through `AZURE_SUBSCRIPTION_ID`; their Terraform state keys, resource groups, network ranges, and environment approvals remain isolated. The workflow refuses to run from any branch other than `main`. The selected apply job is assigned to the matching GitHub Environment; required reviewers configured on that environment are the approval gate.

## Workflow responsibilities

### Pull request checks

[.github/workflows/terraform-pr-checks.yml](../.github/workflows/terraform-pr-checks.yml) runs without Azure credentials and without a backend. It checks the proposed source before merge:

1. checks formatting for the active Terraform root and modules;
2. initializes providers without touching remote state;
3. validates Terraform configuration;
4. runs TFLint, tfsec, and Checkov.

This job is intentionally non-mutating. It does not create Azure resources and does not acquire an Azure OIDC token.

### Deployment after merge

[.github/workflows/terraform-deploy.yml](../.github/workflows/terraform-deploy.yml) is the only active deployment workflow.

The selected `plan` job runs for only the requested environment. It:

1. checks out the merged commit;
2. authenticates to Azure through GitHub's OIDC token and Microsoft Entra federation;
3. initializes the `infrastructure/` root with the environment-specific backend configuration;
4. reads the matching environment variable file;
5. creates a binary Terraform plan;
6. uploads the plan as an artifact tied to the commit SHA.

The apply job cannot start until the selected plan finishes. GitHub pauses the job at its protected Environment approval gate. After approval, the job downloads the plan created for the same commit and runs `terraform apply` against that binary plan. It does not create a new plan after approval.

Each environment plan is published in two forms: the binary `.tfplan` file used for apply and a readable `.tfplan.txt` file generated with `terraform show -no-color`. The text file is the artifact to present during the interview; the binary file is the immutable execution input.

The workflow also runs [scripts/verify-deployment.ps1](../scripts/verify-deployment.ps1) and uploads the Terraform outputs as a deployment artifact.

## Approval and branch control

Configure the repository so that:

```text
main branch
  -> pull request checks required
  -> merge allowed
  -> deploy workflow starts
  -> selected Environment reviewers approve apply
  -> selected plan applies
```

The branch restriction is enforced in three places:

- workload infrastructure merges to `main` start a `dev` plan; production remains manually dispatched;
- both plan and apply jobs have an explicit `github.ref == 'refs/heads/main'` condition;
- the `plan` job has no GitHub Environment, so it does not request deployment approval;
- the `apply` job references the selected GitHub Environment, so approval occurs immediately before apply.
- the GitHub bootstrap creates protected `main` branch rules with one required pull-request approval and the `Terraform checks` status check.

The approval restriction is enforced by GitHub Environment protection rules, not by a Terraform variable. Configure required reviewers for both `dev` and `prod`. If production must not be deployed automatically after development, add a required reviewer group to `prod` and keep the environment gate enabled.

## GitHub configuration

### Repository variables

The workflow reads these non-secret identifiers through `vars.*`:

| Variable | Value |
|---|---|
| `AZURE_CLIENT_ID` | Application/client ID of the Entra application used by Actions |
| `AZURE_TENANT_ID` | Microsoft Entra tenant ID |
| `AZURE_SUBSCRIPTION_ID` | Target Azure subscription ID |
| `AZURE_BACKEND_RG` | Resource group containing the Terraform state storage account |
| `AZURE_BACKEND_STORAGE` | Terraform state storage account name |
| `AZURE_BACKEND_CONTAINER` | State blob container name, normally `tfstate` |

These can be repository variables when the values are common to all environments. Do not store a client secret; the workflow uses OIDC.

### Environments

Create GitHub Environments named exactly `dev` and `prod`.

For each environment:

- add the required reviewer users or team;
- restrict deployment branches to `main`;
- enable the environment protection rule;
- use the same repository variables above unless the environment has separate Azure identities or state accounts.

The workflow references the selected environment in the `apply` job:

```yaml
environment:
  name: ${{ inputs.environment }}
```

### Microsoft Entra federation

The application identified by `AZURE_CLIENT_ID` must have federated credentials whose subjects match the workflow's GitHub environment claims:

```text
repo:<GITHUB_OWNER>/<GITHUB_REPOSITORY>:environment:dev
repo:<GITHUB_OWNER>/<GITHUB_REPOSITORY>:environment:prod
```

Use audience `api://AzureADTokenExchange` and issuer `https://token.actions.githubusercontent.com`. The federated credential is a trust relationship; it does not create a password or certificate.

The identity needs enough Azure permissions to read and update the target resource group, read the state storage account, and use the backend. Keep the role scope at the resource-group level where possible. A subscription-wide Contributor assignment should be considered bootstrap-only and removed after the deployment scope is established.

## Inputs and value flow

```mermaid
flowchart LR
    V[environments/dev.tfvars or prod.tfvars] --> R[Terraform root: infrastructure]
    B[environments/dev.backend.hcl or prod.backend.hcl] --> I[terraform init]
    G[GitHub vars] --> W[Workflow environment variables]
    W --> O[ARM_USE_OIDC provider authentication]
    R --> N[Network module]
    R --> S[Storage module]
    R --> P[Private endpoint module]
    R --> C[Compute module]
    N --> P
    N --> C
    S --> P
    S --> C
```

### Environment variable files

[environments/dev.tfvars](../environments/dev.tfvars) and [environments/prod.tfvars](../environments/prod.tfvars) are the input contracts for Azure resources. Fill in the `REPLACE_WITH_*` values before committing them to the repository or provide equivalent values through a secure repository/environment variable strategy.

Required values:

| Terraform input | What to provide | Used by |
|---|---|---|
| `subscription_id` | Azure subscription GUID | AzureRM provider and resource placement |
| `tenant_id` | Microsoft Entra tenant GUID | Identity reference and provider context |
| `location` | Azure region, for example `eastus` | Resource group and regional resources |
| `project` | Application or platform name | Resource tags |
| `owner` | Team or distribution address | Resource tags and ownership |
| `cost_center` | Finance-approved cost center | Resource tags |
| `address_space` | VNet CIDR, unique for the environment | VNet |
| `workload_subnet_cidr` | CIDR inside the VNet | VM subnet |
| `private_endpoint_subnet_cidr` | CIDR inside the VNet | Private endpoint subnet |
| `ssh_public_key` | OpenSSH public key, never a private key | VM administrator access |
| `storage_account_suffix` | 3-8 lowercase letters/digits, globally unique | Storage account name |

The private key corresponding to `ssh_public_key` stays with the operator or approved access system. It is never stored in Terraform state or GitHub variables by this repository. The environment files are intentionally trackable because they contain deployment parameters, not secrets; replace placeholders before merging and review them for accidental secret material.

### Backend files

[environments/dev.backend.hcl](../environments/dev.backend.hcl) and [environments/prod.backend.hcl](../environments/prod.backend.hcl) contain the environment-specific state key and backend authentication setting.

The committed files contain only the environment-specific state key and the Azure AD authentication flag. The workflow supplies the backend resource group, storage account, and container from `AZURE_BACKEND_RG`, `AZURE_BACKEND_STORAGE`, and `AZURE_BACKEND_CONTAINER`.

The container is `tfstate`; the state keys are different:

```text
dev.terraform.tfstate
prod.terraform.tfstate
```

This keeps the state files separate while the same Terraform root and modules are reused, without committing environment-specific backend account names into the repository.

The backend uses Microsoft Entra authentication through `use_azuread_auth = true`. The bootstrap assigns the deployment service principal `Storage Blob Data Contributor` on the state storage account. This is separate from the management-plane Terraform deployment role because Azure Blob state access is a data-plane permission.

## Resource deployment flow

```mermaid
flowchart TD
    RG[Resource group<br/>rg-opella-<env>-<location>-001]
    VNET[Virtual network<br/>opella-<env>-vnet]
    WSN[Workload subnet + NSG]
    PESN[Private endpoint subnet + NSG]
    VM[NIC + private Ubuntu VM]
    SA[Storage account + blob container]
    KV[Key Vault<br/>RBAC + purge protection]
    LAW[Log Analytics workspace]
    RSV[Recovery Services Vault<br/>CanNotDelete lock]
    PE[Private endpoint: blob]
    DNS[Private DNS zone<br/>privatelink.blob.core.windows.net]
    ID[VM system-assigned identity]
    RBAC[Storage Blob Data Reader]

    RG --> VNET
    VNET --> WSN
    VNET --> PESN
    WSN --> VM
    RG --> SA
    RG --> KV
    RG --> LAW
    RG --> RSV
    PESN --> PE
    SA --> PE
    PE --> DNS
    VNET --> DNS
    VM --> ID
    ID --> RBAC
    RBAC --> SA
    SA --> LAW
    KV --> LAW
    VM --> LAW
```

### What each resource does

| Resource | Why it exists | Where it is defined | Result after apply |
|---|---|---|---|
| Resource group | Lifecycle boundary and tag scope | [infrastructure/main.tf](../infrastructure/main.tf) | One `rg-opella-<env>-<location>-001` per environment |
| VNet | Private address boundary | [modules/network/main.tf](../modules/network/main.tf) | Isolated address space for workload traffic |
| Workload subnet | Hosts compute resources | [modules/network/main.tf](../modules/network/main.tf) | VM receives a private address only |
| Private endpoint subnet | Hosts private link interfaces | [modules/network/main.tf](../modules/network/main.tf) | Private endpoint network policies disabled only here |
| NSGs | Network control boundary | [modules/network/main.tf](../modules/network/main.tf) | One NSG associated with each subnet |
| Storage account | Durable object storage | [modules/storage/main.tf](../modules/storage/main.tf) | HTTPS-only, TLS 1.2, public access disabled |
| Blob container | Application data boundary | [modules/storage/main.tf](../modules/storage/main.tf) | Private container under the storage account |
| Key Vault | Secret and key boundary | [modules/keyvault/main.tf](../modules/keyvault/main.tf) | RBAC-enabled, soft delete, purge protection, public access disabled |
| Log Analytics workspace | Central monitoring destination | [modules/monitoring/main.tf](../modules/monitoring/main.tf) | Receives resource diagnostics and metrics |
| Diagnostic settings | Sends operational telemetry to Log Analytics | [modules/monitoring/main.tf](../modules/monitoring/main.tf) | Category groups and metrics enabled for monitored resources |
| Recovery Services Vault | Backup/recovery control plane | [modules/recovery-vault/main.tf](../modules/recovery-vault/main.tf) | Geo-redundant standard vault with soft delete and delete lock |
| Private endpoint | Private network path to Blob Storage | [modules/private-endpoint/main.tf](../modules/private-endpoint/main.tf) | Blob traffic resolves to a private IP in the VNet |
| Private DNS zone | Name resolution for the private endpoint | [modules/private-endpoint/main.tf](../modules/private-endpoint/main.tf) | `*.blob.core.windows.net` resolves privately inside the VNet |
| Linux VM | Workload compute target | [modules/compute/main.tf](../modules/compute/main.tf) | Ubuntu VM with no public IP and SSH key authentication |
| Managed identity | Passwordless Azure access from the VM | [modules/compute/main.tf](../modules/compute/main.tf) | Identity is attached to the VM |
| Storage Blob Data Reader | Least-privilege data-plane access | [modules/compute/main.tf](../modules/compute/main.tf) | VM identity can read blobs, not administer the account |

## Terraform files and execution order

### Root configuration

- [infrastructure/versions.tf](../infrastructure/versions.tf) pins Terraform to `>= 1.12.0`, selects AzureRM 4.x, and declares the Azure Blob backend. The backend is configured at workflow runtime because backend blocks cannot use normal Terraform variables.
- [infrastructure/providers.tf](../infrastructure/providers.tf) configures AzureRM with the subscription ID supplied by the environment file and enables Azure AD authentication for storage operations.
- [infrastructure/variables.tf](../infrastructure/variables.tf) declares and validates the environment contract. Invalid environment names, empty tags, or malformed storage suffixes fail before resource creation.
- [infrastructure/main.tf](../infrastructure/main.tf) creates the resource group, calculates common tags, and composes the network, storage, Key Vault, private endpoint, compute, monitoring, and recovery modules. This is the composition layer; reusable Azure resources live in modules.
- [infrastructure/outputs.tf](../infrastructure/outputs.tf) exposes resource IDs, private IP, and names for verification and downstream automation.

Terraform evaluates the root configuration as a dependency graph. The practical order is resource group, network/storage foundations, private endpoint and identity-dependent compute resources. Terraform uses explicit module outputs and resource references to wait for dependencies; the workflow does not hard-code sleep intervals.

### Reusable modules

- [modules/network/](../modules/network/) creates the VNet, subnets, NSGs, rules, and associations.
- [modules/storage/](../modules/storage/) creates the storage account and private blob container with secure defaults.
- [modules/private-endpoint/](../modules/private-endpoint/) creates the private endpoint, private DNS zone, VNet link, and DNS zone group.
- [modules/compute/](../modules/compute/) creates the NIC and Linux VM, enables boot diagnostics, attaches a system identity, and assigns Blob Data Reader.
- [modules/keyvault/](../modules/keyvault/) creates the RBAC-enabled Key Vault with soft delete and purge protection.
- [modules/monitoring/](../modules/monitoring/) creates Log Analytics and diagnostic settings for the monitored resources.
- [modules/recovery-vault/](../modules/recovery-vault/) creates the Recovery Services Vault and deletion lock.

Each module receives its location, resource group, resource-specific inputs, and common tags from [infrastructure/main.tf](../infrastructure/main.tf). No module reads a GitHub value directly.

## State and change storage

```mermaid
flowchart LR
    W[GitHub runner] -->|terraform init| B[Azure Blob backend]
    B --> D[tfstate container]
    D --> DS[dev.terraform.tfstate]
    D --> PS[prod.terraform.tfstate]
    W -->|plan artifact| GA[GitHub Actions artifact storage]
    W -->|deployment outputs| OA[GitHub Actions artifact storage]
```

There are three different kinds of stored data:

1. **Terraform state** is stored remotely in the Azure Blob backend. State locking and consistency are provided by the Azure backend. It is not stored in the repository or on the runner after the job ends.
2. **The reviewed plan** is stored as a GitHub Actions artifact for seven days. The apply job downloads the artifact for the exact commit SHA that triggered the workflow.
3. **Deployment outputs** are stored as a GitHub Actions artifact for thirty days. They are operational evidence, not the source of truth for infrastructure.

Terraform source, environment `.tfvars` contracts, and backend configuration are stored in Git. The repository explicitly allows `environments/*.tfvars` because the workflow requires those files. They must contain only non-secret deployment parameters and approved public SSH keys. Never commit private SSH keys, client secrets, or state files.

## Required bootstrap before the first deployment

The first GitHub run cannot create its own OIDC identity or backend before those objects exist. A one-time bootstrap must therefore be performed by an already trusted Terraform execution identity. The bootstrap configuration is under [bootstrap/](../bootstrap/) and composes [modules/backend/](../modules/backend/), [modules/identity/](../modules/identity/), [modules/federated-identity/](../modules/federated-identity/), [modules/role-assignment/](../modules/role-assignment/), and [modules/github/](../modules/github/).

Before using it in production, reconcile the bootstrap module inputs and add federated credentials for the exact branch/environment subjects required by [terraform-deploy.yml](../.github/workflows/terraform-deploy.yml). The bootstrap identity must be allowed to create the resource group, storage backend, Entra application/service principal, federated credentials, and initial role assignments. No client secret is required.

The bootstrap itself still needs a trusted initial Azure authentication context. “Terraform-only” means the Azure and GitHub changes are declared and managed by Terraform; it does not remove the need for an initial human or platform identity to authorize the first Terraform run.

The bootstrap also needs a GitHub token with permission to create the repository, environments, repository variables, and protection settings. Supply it to the GitHub provider through the provider's supported token environment variable; do not commit it to Terraform variables or state. Set `github_approver_team_slug` to an existing organization team slug so Terraform can resolve the team ID and configure it as the environment reviewer. The challenge asks for a public submission repository, so keep `repository_visibility = "public"` and verify that no credentials, state, or private keys are committed.

## Applying the changes

After the bootstrap and GitHub configuration are complete:

1. Fill in the two environment `.tfvars` files and configure the GitHub backend variables described above.
2. Commit the Terraform and workflow changes to a feature branch.
3. Open a pull request into `main`.
4. Wait for `Terraform pull request checks` to pass and merge the pull request.
5. Open **Actions → Terraform deploy → Run workflow**.
6. Select the target branch `main`.
7. Select exactly one environment: `dev` or `prod`.
8. Review the readable plan artifact for that selected environment.
9. Approve the matching GitHub Environment gate.
10. GitHub applies the exact plan artifact and uploads deployment outputs.

There is no local `terraform apply` step in the operating procedure. If a plan fails, fix the source in a pull request; do not bypass the workflow by running an unreviewed local apply.

## Submission and interview checklist

Before sharing the repository:

1. Make the GitHub repository public as requested by the challenge.
2. Confirm that no `.tfstate`, private key, GitHub token, client secret, or certificate is present.
3. Replace all `REPLACE_WITH_*` values in the environment contracts or inject equivalent approved values through the workflow design.
4. Run the pull request checks successfully.
5. Merge to `main` and retain the generated `.tfplan.txt` artifacts.
6. Share the repository URL and the readable `dev` plan artifact with Opella.

The enterprise extension uses private endpoints, Key Vault, Log Analytics, Recovery Services, and diagnostic settings. Those services are appropriate for a production platform but are not all free-tier services; the challenge's free Azure subscription guidance should be treated as a cost-control option, not a guarantee that the complete enterprise topology is free.

## Important operational notes

- The deployment workflow deploys one selected environment per run. If production requires a separate promotion event, select `prod` only after the development deployment has been reviewed successfully.
- The original challenge requires a development environment and asks for a design that can scale. `dev` is the minimum demonstration path; `prod` is included as the enterprise extension to prove state isolation, environment approvals, and reusable configuration.
- The GitHub bootstrap module provisions protected `main` branch rules, Environment branch protection, and required reviewers when `github_approver_team_slug` is supplied. Repository settings should still be reviewed after bootstrap because GitHub organization policy can impose additional controls.
- The active root supports `dev` and `prod`; `test` is not an active environment in [infrastructure/variables.tf](../infrastructure/variables.tf) or the workflow input options.
- Review the Azure role scope in the bootstrap before production. The workload VM role is deliberately data-plane read-only; it is not a deployment identity.
