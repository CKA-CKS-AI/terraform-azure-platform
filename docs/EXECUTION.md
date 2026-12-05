# Execution guide

This guide answers two questions:

1. If someone deleted resources in the portal, what do I run, and in what order?
2. Why does each script exist, and what problem does it solve?

## Renaming an existing deployment

Changing the resource prefix requires replacement; Azure resource group, VM,
storage account and Key Vault names cannot be renamed in place. Recover the
original workload and permissions state before proceeding. An empty backend
cannot identify resources left in Azure.

The deployment bootstrap stage refuses resource-group replacement; it must
not be used to delete a populated group. Back up state and data, then
decommission the old workload using its original state and a reviewed destroy
plan before deploying the renamed resources.
Resource locks, backup retention and Key Vault recovery can require additional
manual work. If the original state cannot be recovered, inventory and
reconcile the surviving resources before taking action.

## 1. Mental model: four layers, each depends on the one above

```text
Layer 1  State backend      Storage account that holds Terraform state
            |
Layer 2  Identity + trust   Entra app / service principal, GitHub OIDC federation
            |
Layer 3  Permissions        RBAC the pipeline needs inside the dev resource group
            |
Layer 4  Workload           Resource group, network, Bastion, VM, storage, Key Vault,
                            monitoring, recovery vault (GitHub Actions: plan -> approve -> apply)
```

Each layer is created by a different tool because each one has a different bootstrap problem:

| Layer | Created by | Why not the pipeline? |
|---|---|---|
| 1. State backend | `scripts/bootstrap-state-backend.sh` | Terraform needs somewhere to store state before it can manage anything, including the place it stores state. |
| 2. Identity and trust | `foundation/` Terraform, or created manually once | The pipeline cannot log in until a trusted identity exists. |
| 3. Permissions | GitHub Actions `terraform-rbac.yml` runs `rbac-pipeline/`, which uses the `rbac-bootstrap/` Terraform module. | The identity needs role-assignment privileges granted independently before this pipeline can manage permissions. |
| 4. Workload | GitHub Actions workflow `terraform-deploy.yml` | Reviewed, repeatable, approved, audited. Nobody deploys by hand. |

## 2. What to run if resources were deleted in the portal

Find the highest deleted layer, then run from there downwards.

| What was deleted | What to run, in order |
|---|---|
| Some workload resources (VM, Bastion, diagnostics, and so on) | Run the workflow only. Terraform refreshes state, sees them missing and recreates them. |
| The dev resource group (everything in it) | Sections 3 and 4 below. |
| The state storage account or `stateresourcegroup` | Recover state if possible, recreate the backend if needed, run the backend-only permission step, then the workflow. See the warning about lost state. |
| The service principal, or its roles | Restore identity and bootstrap permissions, then run the Terraform permissions workflow and workload workflow. |
| Everything | Run steps 0 to 3 in section 3, in order. |

## 3. Full rebuild, in order

Prerequisites: Azure CLI signed in as an Owner (`az login`), Terraform 1.11.x, and `gh` signed in to GitHub.

### Step 0: Clear blockers from the manual deletion
- **Locks:** the state storage account retains its `CanNotDelete` lock. Previous deployments may also have workload resource-group and Recovery Services vault locks; the reviewed Terraform plan removes those when their original state is available. If state is missing, reconcile existing locks before teardown.
- **Key Vault:** it has `purge_protection_enabled = true` and a 90-day retention (`modules/keyvault/main.tf`). After deletion, the name stays reserved. Plan recovery and state reconciliation, or choose a new globally available suffix in `environments/dev/terraform.tfvars` (`storage_account_suffix`, for example `dev003`). The suffix also changes the workload storage account name.
- **Recovery vault:** if it held backup items, delete or stop protection on those first.

### Step 1: State backend (if missing or its permissions need repair)
```bash
az login
bash scripts/bootstrap-state-backend.sh --terraform-client-id <AZURE_CLIENT_ID>
```
- Creates the resource group and storage account with TLS 1.2, no public blob access and no shared-key access.
- Turns on blob versioning and soft delete (30 days), so a bad write can be recovered.
- Enables the public endpoint with default-deny firewall rules, adds your IP without removing existing rules, grants you and the pipeline identity Storage Blob Data Contributor, creates the state container, and adds a delete lock.
- Resolves the client ID to its service principal in the signed-in tenant. Role assignment requires an administrator with `Microsoft.Authorization/roleAssignments/write` at the storage account scope.
- The container creation verifies the signed-in user's access, not the GitHub identity's access. Allow time for role propagation, then verify using the GitHub workflow.
- Safe to re-run. It checks what exists first.

Warning: if the state account was deleted, its state is unavailable. Recover the deleted account or restore state from a backup if possible; blob soft delete alone does not recreate a deleted storage account. A newly created empty backend does not restore state. Reconcile or import any surviving Azure resources before applying.

### Step 2: Identity, trust and backend permissions
- If the app or service principal is gone, restore the identity and trust using `foundation/` or your existing manual identity setup. Check the foundation state and configuration first: it also manages a backend and GitHub settings, so do not blindly apply it against a different existing backend.
- Add federated credentials with the **immutable** subject format, for the branch `main` and the environments `dev` and `prod`:
  `repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`
- Make sure the GitHub repository variables point at the current client ID (`AZURE_CLIENT_ID`) and backend (`AZURE_BACKEND_RG`, `AZURE_BACKEND_STORAGE`, `AZURE_BACKEND_CONTAINER`).
- An administrator must grant the deployment principal access to the state backend and sufficient permission to manage the target role assignments. The permissions pipeline cannot grant itself those initial rights. Set `AZURE_TERRAFORM_PRINCIPAL_OBJECT_ID` to the principal object ID and wait for Azure RBAC propagation.

### Step 3: Run the deployment
Run **Terraform deploy** for `dev`, reviewing and approving each saved plan. The workflow first creates or reconciles the resource group, then runs the permissions workflow using the separate `rbac-dev.tfstate` key. It manages these roles on the dev resource group:
- **Contributor**.
- **Role Based Access Control Administrator**, restricted by a condition to two roles: Virtual Machine Administrator Login and Storage Blob Data Reader.
- **Locks Contributor**, retained so Terraform can remove workload locks recorded in older state.

The workflow discovers matching assignments and includes Terraform imports when needed. Review the plan and ensure another Terraform state is not managing them. Discovery fails if a role has multiple matching assignments. Do not run the old local RBAC bootstrap against the same assignments afterwards.

If a diagnostic target is missing, a reviewed prerequisite plan creates the storage account, vault, VM and required dependencies first. The final plan then discovers the four configured diagnostic settings and includes Terraform imports if they exist. Review those imports and all changes before approval. Azure RBAC propagation can still delay access; a failed stage must be investigated and retried with a fresh run.

## 4. What the workflow does, step by step

```text
group bootstrap       plan and, if needed, approve and apply the resource group
permissions           review and approve the resource-group RBAC plan
prerequisites         plan and, if a diagnostic parent is missing, approve its creation
final plan job
  1. Azure login with OIDC (no stored secret)
  2. open-backend-network.sh         temporarily allows this runner's IP on the state firewall
  3. terraform-init-with-retry.sh    init, retrying while access propagates
  4. discover matching diagnostics for Terraform import
  5. terraform validate
  6. validate-contract.ps1           checks the environment files before planning
  7. terraform plan, including discovered imports -> uploaded as an artifact
  8. close-backend-network.sh        always runs; restores the firewall

apply job (waits for GitHub Environment approval)
  9. login, open firewall, init (same as above)
 10. terraform apply of the exact reviewed plan file
 11. verify-deployment.ps1           asserts expected outputs exist
 12. close-backend-network.sh        always runs
```

## 5. Scripts

| Script | Problem | Use case |
|---|---|---|
| `bootstrap-state-backend.sh` | Chicken-and-egg: state storage cannot be created by the Terraform that needs it. | First setup, or recovery after the state account is lost. Idempotent. |
| `open-backend-network.sh` / `close-backend-network.sh` | The state account is firewalled (default Deny), but GitHub-hosted runners have changing IPs. | Temporarily opens backend access and attempts to restore the previous settings; an interrupted runner may leave the firewall open. |
| `terraform-init-with-retry.sh` | Right after the firewall or a role change, Azure returns 403 for a short time. | Retries init only on authorization errors, and fails fast on anything else. |
| `validate-contract.ps1` / `verify-deployment.ps1` | Catch missing environment files before planning, and wrong outputs after applying. | Guard rails at both ends of the pipeline. |
| `destroy-environment.sh` | Teardown must remove the workload without touching the state. | Shows a destroy plan and requires typing `destroy-<env>`. Preserves the backend. |
| `remove-state-backend.sh` | Full cleanup of the backend after the workload is gone. | Checks ownership tags and refuses to delete a resource group holding other resources. |

## 6. Known limitations

- **Bootstrap authority:** group-scoped roles disappear with the group. An administrator must grant the deployment identity authority outside that group to create it and assign roles. The same identity is used for bootstrap and workload deployment here; this is not privilege separation.
- **Targeted bootstrap:** the workflow uses narrowly targeted Terraform plans only for the group and missing diagnostic parents. Prerequisite plans that include updates, replacements or deletions are rejected; reconcile those separately. A final untargeted plan is always reviewed before apply.
- **Firewall toggle:** opening the state firewall to a runner IP for a job is a compromise. The target design is a self-hosted runner in a VNet with a Blob private endpoint, which removes the toggle.
- **Contributor at subscription scope** is broader than ideal. It is the first thing to narrow for production.
- **State ownership:** permissions use a separate remote state key. Import existing assignments from the legacy local bootstrap and stop using the legacy state for them; never manage the same assignment from both states.
- **Demo identity and network:** reusing the workload identity for the privileged permissions workflow means workload jobs inherit its role-assignment privileges. `AZURE_BACKEND_NETWORK_MODE=demo-open` temporarily permits all public IPs to reach the state account, still subject to Azure authentication. This is not a production security design; runner failure can prevent cleanup.
- **Key Vault purge protection** protects the data, but it blocks reusing the name for 90 days. This is intentional.

## 7. Windows CMD rebuild procedure

These commands are for **Command Prompt (cmd.exe)**, not PowerShell or a `.bat` file. Run them from the repository root, one block at a time; stop and fix any error before continuing. They rebuild **dev** through GitHub Actions, not by running Terraform apply locally.

Prerequisites: Azure CLI, GitHub CLI, Terraform 1.11.4 and Git for Windows (Git Bash), an Azure user with permission to create the backend and assign roles, and access to approve the GitHub `dev` environment. The existing GitHub OIDC identity must still exist and have permission to create the dev resource group and manage the backend firewall. Deleting resource groups normally does not delete the Entra app, but it does delete roles scoped to those groups.

### 1. Sign in and identify the existing settings

```cmd
cd /d "REPLACE_WITH_PATH_TO_TERRAFORM_AZURE_PLATFORM"
az login
gh auth login
gh repo view
gh variable list
```

From the GitHub repository variables, copy `AZURE_SUBSCRIPTION_ID`, `AZURE_CLIENT_ID`, `AZURE_LOCATION`, `AZURE_BACKEND_RG`, `AZURE_BACKEND_STORAGE` and `AZURE_BACKEND_CONTAINER` into the commands below. Replace each `REPLACE_...` value; do not type angle brackets.

```cmd
set "SUBSCRIPTION_ID=REPLACE_SUBSCRIPTION_ID"
set "CLIENT_ID=REPLACE_AZURE_CLIENT_ID"
set "LOCATION=REPLACE_AZURE_LOCATION"
set "BACKEND_RG=REPLACE_AZURE_BACKEND_RG"
set "BACKEND_STORAGE=REPLACE_AZURE_BACKEND_STORAGE"
set "BACKEND_CONTAINER=REPLACE_AZURE_BACKEND_CONTAINER"
set "DEV_RG=rg-assign-dev-%LOCATION%-001"
az account set --subscription "%SUBSCRIPTION_ID%"
az ad sp show --id "%CLIENT_ID%" --query id --output tsv
```

Copy the last command's output (the **service principal object ID**, not the application/client ID):

```cmd
set "PRINCIPAL_ID=REPLACE_SERVICE_PRINCIPAL_OBJECT_ID"
az group show --name "%BACKEND_RG%" --output table
az group show --name "%DEV_RG%" --output table
```

If the identity lookup fails, stop and restore the identity and its GitHub OIDC trust first; the backend script does not create them. Check that the GitHub variables, repository secret `AZURE_VM_BOOTSTRAP_SSH_PUBLIC_KEY`, and `dev` environment approval are configured.

### 2. Recover state, then bootstrap the backend if it is missing

If the backend storage account was deleted, first recover the account/state or restore a state backup if possible. If no state can be recovered, an empty backend is appropriate only after checking for surviving resources and planning their import/reconciliation. Also check for remaining locks and soft-deleted Key Vaults as described in step 0. If choosing a new Key Vault suffix, update `environments/dev/terraform.tfvars` and make that change available on `main` before dispatching the workflow.

If the backend and both identities' access are already working, skip this script. If the account is missing or the pipeline's blob access needs repair, run:

```cmd
"C:\Program Files\Git\bin\bash.exe" scripts/bootstrap-state-backend.sh --subscription-id "%SUBSCRIPTION_ID%" --location "%LOCATION%" --resource-group "%BACKEND_RG%" --storage-account "%BACKEND_STORAGE%" --container "%BACKEND_CONTAINER%" --terraform-client-id "%CLIENT_ID%"
```

Use your Git Bash path if installed elsewhere. This creates or reconciles the backend and grants blob access; it does **not** recreate a lost state file. Keep the GitHub backend variables consistent with the account and container used here.

The bootstrap requires the GitHub client ID or the service principal's **object ID** by default so it cannot silently create a backend that only the local user can access. `--local-only` is an explicit opt-out for a backend not used by GitHub Actions. If the state account or its resource group is deleted, the account-scoped Blob Data Contributor assignment is also deleted; rerun bootstrap with the current `AZURE_CLIENT_ID` after recreating it. The script enables the public endpoint with default-deny rules, preserving existing IP rules; review those rules before using it on an existing account. A recreated backend does not restore lost state.

### 3. Prepare the pipeline identity and backend

An Azure administrator must ensure the app has Storage Blob Data Contributor on the backend, permission to create the dev resource group, and sufficient authority to manage the required role assignments. Set the repository variable `AZURE_TERRAFORM_PRINCIPAL_OBJECT_ID` to `%PRINCIPAL_ID%`.

For the approved GitHub-hosted demo tradeoff, set repository variable `AZURE_BACKEND_NETWORK_MODE` to `demo-open`. This temporarily allows all public IPs at the backend firewall during the job; Azure authentication still applies. The workflow attempts to restore the prior settings, but an interrupted runner may leave them open. Do not use this mode for production. Omit the variable for restricted IP mode, which may not work for runners in the storage account's Azure region.

### 4. Start the deployment

```cmd
gh workflow run terraform-deploy.yml --ref main -f environment=dev
gh run list --workflow terraform-deploy.yml --branch main --limit 5
```

Copy the new run ID from the list, then watch it:

```cmd
gh run watch REPLACE_RUN_ID --exit-status
```

Review each plan and approve the `dev` environment when required. The same run reconciles the group, permissions and missing diagnostic parents before planning the full workload. If a stage fails, inspect its logs and start a fresh run after resolving the cause.

### 5. Bootstrap authority

The workflow uses the same deployment identity to grant the resource-group roles. It cannot grant itself that authority from Contributor alone. For this demo, an administrator granted that identity an **unconditional subscription-scoped Role Based Access Control Administrator** role outside Terraform. It survives deletion of the workload resource group and allows the workflow to recreate the group-scoped assignments, but it can also grant powerful roles across the subscription. Protect the identity and GitHub environments; for production, use a separate, tightly controlled permissions identity. If the subscription-level grant is removed, an administrator must re-establish appropriate authority before this workflow can succeed.

The permissions workflow discovers existing assignments automatically. Review imports and role changes, ensure no other state manages them, and do not run the legacy local bootstrap after importing them into the permissions state. Role propagation may still take several minutes.

## 8. Recover a stale Terraform state lock

Plan and apply wait up to five minutes for a temporary lock. A cancelled or interrupted Terraform process can leave an Azure blob lease behind indefinitely; waiting or rerunning cannot safely remove it. Deleting an Azure resource lock does not release a Terraform state lease.

Before recovery, confirm that **no Terraform process anywhere** is using the selected state. The workflows share a concurrency group, but it does not prevent local or external Terraform runs. Then use **Actions > Terraform state lock recovery > Run workflow**:

1. Select the affected environment and either `workload` or `permissions` state.
2. Enter the exact lock ID from the Terraform error and confirm no other writers.
3. Approve the protected environment if required. The workflow initializes only the selected backend and uses `terraform force-unlock`; it does not apply infrastructure changes.
4. Start a fresh deployment run, review the plan and approve the apply. If the lease remains, inspect the recovery logs rather than disabling state locking.

Never automatically force-unlock a state or use `-lock=false`: doing so while another process is active can corrupt the state.

## 9. Fresh rebuild after deleting workload and backend

Before deletion, back up the Terraform state and any data you need to a secure location outside the repository. State can contain secrets. Keep the Entra deployment identity and GitHub variables and secrets. Resource locks, Recovery Services backups and soft-deleted Key Vaults may prevent complete deletion or name reuse.

If you want to recover a deleted backend account, try Azure Portal **Storage accounts > Restore** before creating another account with the same name. Recovery is best-effort and requires recreating its resource group first; see [Microsoft's recovery guide](https://learn.microsoft.com/en-us/azure/storage/common/storage-account-recover).

For an intentional fresh rebuild, after confirming all workload and backend resources are deleted, run from PowerShell:

```powershell
Set-Location "REPLACE_WITH_PATH_TO_TERRAFORM_AZURE_PLATFORM"
az login
if ($LASTEXITCODE -ne 0) { throw "Azure login failed" }
az account set --subscription 47ec0b7d-108b-4f6e-bf10-2f3334ccf901
if ($LASTEXITCODE -ne 0) { throw "Could not select the subscription" }

$client = gh variable get AZURE_CLIENT_ID -R CKA-CKS-AI/terraform-azure-platform
if ($LASTEXITCODE -ne 0 -or -not $client) { throw "GitHub deployment client ID not found" }
& "C:\Program Files\Git\bin\bash.exe" (Resolve-Path ".\scripts\bootstrap-state-backend.sh").Path --terraform-client-id $client
if ($LASTEXITCODE -ne 0) { throw "Backend bootstrap failed" }
```

Alternatively, after signing in with `az login`, run this from the repository root in **Git Bash**. Do not paste the PowerShell commands above into Git Bash:

```bash
if client="$(gh variable get AZURE_CLIENT_ID -R CKA-CKS-AI/terraform-azure-platform)" && [ -n "$client" ]; then
  bash scripts/bootstrap-state-backend.sh --terraform-client-id "$client"
else
  echo "Could not read the GitHub deployment client ID." >&2
fi
```

The script creates an **empty** backend and grants backend blob access. It does not restore state. If any workload resources survived, restore the state backup or reconcile and import them before approving a deployment.

### Pipeline order and parameters

For a normal repeat run without deleting the resource group, run **Terraform deploy** only. Select the values below, review the plan, and approve apply only if the changes are expected.

| Terraform deploy field | Normal deployment value | Purpose |
|---|---|---|
| Branch | `main` | Version of the workflow to run |
| Environment | `dev` | Targets the dev workload |

After deleting the **entire dev resource group**, restore the backend if needed and run **Terraform deploy**. Review and approve the group, permissions, prerequisite and final plans as applicable. Existing role assignments and diagnostics may be imported; ensure no other state manages them. If Azure authorization has not propagated or any stage fails, resolve the error and start a fresh run.

The separate **Terraform state lock recovery** workflow is **not** part of the normal rebuild. Use it only for a confirmed stale lock, with the appropriate state, the exact reported lock ID, and the no-other-writers confirmation; see section 8.

## 10. New repo

These steps use Git Bash on Windows and reuse an existing Entra application.
Create the new GitHub repository and copy the tracked source into it first.
Do not copy `.git`, `.terraform`, local state, plans, keys or `shared.tfvars`.
Do not run `foundation/` against the new repository without reviewing its state:
it can create a repository, backend and identity.

This is a fresh deployment procedure. Confirm the old workload is deleted
before using an empty backend; otherwise recover its state or reconcile the
surviving resources first. Key Vault soft delete can still prevent name reuse.
The deployment uses paid Azure services, including Bastion.

Install Azure CLI, GitHub CLI and Git Bash. Sign in as an Azure user who can
create backend resources and assign roles, and who can manage the existing
app's federated credentials. Run each block from the new repository root; stop
and resolve any errors before continuing.

### 1. Sign in and choose values

Replace all `REPLACE_...` values. The VM group is an existing Entra group used
for administrator login. The backend storage name must be globally unique,
3–24 lowercase letters and digits.

```bash
az login
gh auth login

REPO="REPLACE_OWNER/REPLACE_NEW_REPO"
SUBSCRIPTION_ID="REPLACE_SUBSCRIPTION_ID"
CLIENT_ID="REPLACE_EXISTING_APP_CLIENT_ID"
VM_GROUP_ID="REPLACE_ENTRA_GROUP_OBJECT_ID"

BACKEND_RG="rg-assign-tfstate"
BACKEND_STORAGE="REPLACE_GLOBALLY_UNIQUE_STORAGE_NAME"
BACKEND_CONTAINER="tfstate"
LOCATION="eastus"

az account set --subscription "$SUBSCRIPTION_ID"
TENANT_ID="$(az account show --query tenantId -o tsv)"
PRINCIPAL_ID="$(az ad sp show --id "$CLIENT_ID" --query id -o tsv)"
gh repo view "$REPO"
```

Confirm that the repository, subscription and app are the intended targets.
The app's service principal must already exist in the selected tenant.

### 2. Create the state backend

```bash
./scripts/bootstrap-state-backend.sh \
  --subscription-id "$SUBSCRIPTION_ID" \
  --location "$LOCATION" \
  --resource-group "$BACKEND_RG" \
  --storage-account "$BACKEND_STORAGE" \
  --container "$BACKEND_CONTAINER" \
  --terraform-client-id "$CLIENT_ID"
```

The script grants the signed-in user and deployment app Blob Data Contributor
on the account. It creates an empty backend, not a backup of old state.

### 3. Set repository variables and the public-key secret

```bash
gh variable set AZURE_CLIENT_ID --body "$CLIENT_ID" -R "$REPO"
gh variable set AZURE_TENANT_ID --body "$TENANT_ID" -R "$REPO"
gh variable set AZURE_SUBSCRIPTION_ID --body "$SUBSCRIPTION_ID" -R "$REPO"
gh variable set AZURE_TERRAFORM_PRINCIPAL_OBJECT_ID --body "$PRINCIPAL_ID" -R "$REPO"
gh variable set AZURE_VM_LOGIN_GROUP_OBJECT_ID --body "$VM_GROUP_ID" -R "$REPO"

gh variable set AZURE_BACKEND_RG --body "$BACKEND_RG" -R "$REPO"
gh variable set AZURE_BACKEND_STORAGE --body "$BACKEND_STORAGE" -R "$REPO"
gh variable set AZURE_BACKEND_CONTAINER --body "$BACKEND_CONTAINER" -R "$REPO"
gh variable set AZURE_LOCATION --body "$LOCATION" -R "$REPO"

gh variable set AZURE_PROJECT --body "assign" -R "$REPO"
gh variable set AZURE_OWNER --body "platform-team" -R "$REPO"
gh variable set AZURE_COST_CENTER --body "assignment" -R "$REPO"

gh secret set AZURE_VM_BOOTSTRAP_SSH_PUBLIC_KEY \
  --body "$(cat ~/.ssh/id_ed25519.pub)" -R "$REPO"
```

Change the public-key path if needed; never upload the private key. The key must
be a **repository** secret because the plan job cannot read environment-only
secrets. Create the `dev` and `prod` GitHub environments and configure their
protection rules and reviewers as appropriate.

### 4. Trust the new repository in Azure

Old federated credentials do not trust a new repository. The following
creates credentials for `main`, `dev` and `prod` on the existing app. It
assumes a newly created GitHub.com repository using the default immutable OIDC
subject format. If the repository or organization customizes OIDC subjects,
use its actual token subject instead; see
[GitHub's Azure OIDC guide](https://docs.github.com/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-azure).
Check existing app credentials first; do not create duplicates.

```bash
az ad app federated-credential list --id "$CLIENT_ID" -o table

OWNER_ID="$(gh api "repos/$REPO" --jq '.owner.id')"
REPO_ID="$(gh api "repos/$REPO" --jq '.id')"
OWNER="${REPO%/*}"
NAME="${REPO#*/}"
SUBJECT_PREFIX="repo:${OWNER}@${OWNER_ID}/${NAME}@${REPO_ID}"

for TARGET in main dev prod; do
  if [ "$TARGET" = main ]; then
    SUBJECT="${SUBJECT_PREFIX}:ref:refs/heads/main"
  else
    SUBJECT="${SUBJECT_PREFIX}:environment:${TARGET}"
  fi

  FILE="$(mktemp)"
  printf '{"name":"gh-%s-%s","issuer":"https://token.actions.githubusercontent.com","subject":"%s","audiences":["api://AzureADTokenExchange"]}' \
    "$REPO_ID" "$TARGET" "$SUBJECT" > "$FILE"
  if ! az ad app federated-credential create --id "$CLIENT_ID" --parameters "$FILE"; then
    rm -f "$FILE"
    echo "Credential creation failed; resolve the error before continuing." >&2
    break
  fi
  rm -f "$FILE"
done
```

### 5. Check permissions and deploy

```bash
az role assignment list --assignee-object-id "$PRINCIPAL_ID" --all -o table
```

The app needs authority outside the workload group to create it and assign
roles, and permission to manage the backend firewall. An Azure administrator
must grant missing permissions; the workflow cannot grant its own initial
authority. For the existing demo identity, unconditional subscription-scoped
Contributor and Role Based Access Control Administrator were used; these are
broader than production least privilege. Wait for role propagation.

Push the source to `main` and run the workflow once setup is complete. A push to
`main` can itself trigger deployment, so configure the repository first.

```bash
gh workflow run "Terraform deploy" --ref main -f environment=dev -R "$REPO"
```

Review each plan and approve the configured environment stages. The workflow
uses `environments/dev/backend.hcl`, not `environments/foundation/backend.hcl`.
Choose a new workload storage suffix in `environments/dev/terraform.tfvars`
if the Storage or Key Vault names are unavailable. This new-repository procedure
has not been verified end-to-end.
