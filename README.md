# Azure infrastructure assignment

I built this Terraform project for an Azure infrastructure assignment. I deployed the dev workload environment; the Terraform configuration also includes a separate prod environment. The workload combines a private Linux VM, private access to Blob Storage and Key Vault, Entra ID access, monitoring, and VM backup.

The `infrastructure/` root composes the workload modules into one resource group and virtual network. The repository also has a separate `foundation/` Terraform root for managing additional backend and GitHub identity resources; the workflows below do not apply it. GitHub Actions uses OIDC to authenticate to Azure, creates a plan, then applies that saved plan through a protected GitHub Environment.

The `state-backend/` Terraform root calls only `modules/backend` and manages the state resource group, storage account, container, deletion lock, and deployment identity's Blob role. On its first run, **Bootstrap Terraform state backend** uses temporary runner-local state to create or import those resources, then migrates that state to `bootstrap.tfstate` in the same private state container. Later runs use that remote state directly. The workflow temporarily allows the GitHub runner through the storage firewall and restores the firewall afterward; it does not call `scripts/bootstrap-state-backend.sh` or apply the separate `foundation/` root.

Before the first run, an Azure administrator must grant the deployment identity subscription `Contributor`, `Locks Contributor`, and `Role Based Access Control Administrator` constrained to assigning only `Storage Blob Data Contributor` to itself. The latter two subscription-scoped grants are broad; the role-assignment condition is essential. The workflow cannot create its own administrative permissions. Dispatch it from `main` before **Terraform deploy**. The deploy workflow stores environment state separately as `dev.tfstate` or `prod.tfstate` and requires an Actions secret named `AZURE_VM_BOOTSTRAP_SSH_PUBLIC_KEY` containing the full SSH public key.

## Backend RBAC setup

The bootstrap workflow checks for **direct subscription-scoped** assignments on the service principal identified by the GitHub repository variable `AZURE_TERRAFORM_PRINCIPAL_OBJECT_ID` (its object ID, not its application/client ID). If the check reports missing roles, an Azure administrator with permission to manage subscription role assignments must sign in with Azure CLI and grant them. The workflow identity cannot grant these permissions to itself.

Set these values to the same subscription and principal used by the GitHub repository variables:

```bash
subscription_id="<AZURE_SUBSCRIPTION_ID>"
principal_id="<AZURE_TERRAFORM_PRINCIPAL_OBJECT_ID>"
scope="/subscriptions/$subscription_id"
az account set --subscription "$subscription_id"

az role assignment list --assignee-object-id "$principal_id" --all \
  --subscription "$subscription_id" \
  --query "[?scope=='$scope'].{role:roleDefinitionName,condition:condition,version:conditionVersion}" \
  --output json
```

Create only assignments that are missing from that list:

```bash
az role assignment create --assignee-object-id "$principal_id" \
  --assignee-principal-type ServicePrincipal --role "Contributor" --scope "$scope"
az role assignment create --assignee-object-id "$principal_id" \
  --assignee-principal-type ServicePrincipal --role "Locks Contributor" --scope "$scope"
```

If `Role Based Access Control Administrator` is missing, create it with the following condition, which restricts both creation and deletion of assignments to `Storage Blob Data Contributor` for this principal:

```bash
condition=$(cat <<EOF
(
  (!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'}))
  OR
  (
    @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ba92f5b4-2d11-453d-a403-e96b0029c9fe}
    AND @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {$principal_id}
  )
)
AND
(
  (!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'}))
  OR
  (
    @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {ba92f5b4-2d11-453d-a403-e96b0029c9fe}
    AND @Resource[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {$principal_id}
  )
)
EOF
)
az role assignment create --assignee-object-id "$principal_id" \
  --assignee-principal-type ServicePrincipal \
  --role "Role Based Access Control Administrator" --scope "$scope" \
  --condition "$condition" --condition-version "2.0"
```

If that assignment already exists but its condition is incorrect, have the administrator correct the existing assignment instead of adding another grant. Review the condition itself; the workflow's prerequisite check only checks for the version and the presence of the role and principal IDs, not the condition's full semantics. After Azure RBAC changes propagate, dispatch **Bootstrap Terraform state backend** from `main` again.

## Deployed architecture

```mermaid
flowchart LR
    Operator[Operator] -->|HTTPS| BastionIP[Public IP]

    subgraph RG[Workload resource group]
        subgraph VNet[Virtual network]
            subgraph BastionSubnet[AzureBastionSubnet]
                Bastion[Azure Bastion]
            end
            subgraph WorkloadSubnet[Workload subnet]
                VM[Ubuntu Linux VM<br/>private NIC]
            end
            subgraph PEsubnet[Private-endpoint subnet]
                BlobPE[Blob private endpoint]
                VaultPE[Key Vault private endpoint]
            end
        end

        BlobDNS[Private DNS zone<br/>privatelink.blob.core.windows.net]
        VaultDNS[Private DNS zone<br/>privatelink.vaultcore.azure.net]
        Storage[Storage account<br/>private Blob container]
        Vault[Azure Key Vault]
        Logs[Log Analytics workspace]
        Alert[VM CPU metric alert]
        Backup[Recovery Services vault<br/>daily backup policy]
    end

    BastionIP --> Bastion
    Bastion -->|SSH on port 22| VM
    VM -->|Blob over HTTPS| BlobPE
    BlobPE -->|Private Link| Storage
    VaultPE -->|Private Link| Vault
    BlobDNS -. linked to VNet; resolves Blob endpoint .-> BlobPE
    VaultDNS -. linked to VNet .-> VaultPE

    VM -. system-assigned identity<br/>Storage Blob Data Reader .-> Storage
    EntraGroup[Microsoft Entra admin group] -->|Virtual Machine Administrator Login| VM

    VM -. diagnostics .-> Logs
    Storage -. diagnostics .-> Logs
    Vault -. diagnostics .-> Logs
    VM -. CPU metric .-> Alert
    VM -. protected by daily policy .-> Backup
```

The VM has a private network interface and no public IP. An operator connects through Azure Bastion; the workload subnet's network security group allows SSH from the Bastion subnet. The Bastion subnet currently allows HTTPS from the `Internet` service tag.

Blob Storage and Key Vault each have a private endpoint in the VNet's private-endpoint subnet and a private DNS zone linked to the VNet. The VM's system-assigned identity receives the Storage Blob Data Reader role on the storage account. Terraform creates a private endpoint for Key Vault, but it does not assign the VM a Key Vault role.

## Main design choices

- **Private workload and data access:** The VM has no public IP. Storage and Key Vault have public network access disabled; Storage also disables shared-key access and uses a private container.
- **Identity-based access:** Entra ID is used for VM administrator login, and the VM identity is used for Blob read access. A bootstrap SSH public key is still required when provisioning the Linux VM.
- **Monitoring and recovery:** Diagnostic settings send VM, storage, and Key Vault data to Log Analytics. A metric alert is configured for sustained VM CPU above 80%; no action group is configured. The Recovery Services vault uses a daily 23:00 UTC backup policy with 30-day retention.
- **Deletion protection:** The workload resource group and Recovery Services vault have `CanNotDelete` locks. Storage uses locally redundant storage, and the Key Vault has soft delete and purge protection enabled.
