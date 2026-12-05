# Azure infrastructure assignment

Terraform configuration for separate Azure dev and prod environments. The workload combines a private Linux VM, private access to Blob Storage and Key Vault, Entra ID access, monitoring, and VM backup.

The `infrastructure/` root composes the workload modules into one resource group and virtual network. A separate `foundation/` root provides the remote state backend and GitHub deployment identity. GitHub Actions uses OIDC to authenticate to Azure, creates a plan, then applies that saved plan through a protected GitHub Environment. The separate permissions workflow runs the Terraform RBAC module with its own remote state; existing role assignments and diagnostics can be adopted through reviewed import blocks. See [resources and workflows](docs/resources.md) for the architecture and [EXECUTION.md](docs/EXECUTION.md) for prerequisites and recovery order.

The reusable [VNet module](modules/network/README.md) documents its inputs, outputs, example usage, and mocked Terraform tests. Dev and prod have separate configuration and state.

Changing the resource prefix requires a reviewed replacement, not an in-place
rename. Recover the existing state before planning or destroying an existing
deployment; see the [migration procedure](docs/EXECUTION.md#renaming-an-existing-deployment).

## Why there are scripts

Terraform manages the workload and its permissions. The scripts support setup
and operations around Terraform:

- `bootstrap-state-backend.sh` creates or repairs the state storage and grants
  access. It is needed when the backend does not exist yet.
- `open-backend-network.sh` and `close-backend-network.sh` temporarily let a
  GitHub runner reach the state account, then attempt to restore its firewall.
- `terraform-init-with-retry.sh` retries backend initialization when Azure
  permissions or firewall changes take time to propagate.
- `validate-contract.ps1` checks environment inputs before planning;
  `verify-deployment.ps1` checks expected outputs after apply.
- `destroy-environment.sh` provides a reviewed local Terraform teardown.
  `remove-state-backend.sh` is for final backend cleanup and deletes state
  without prompting; back it up first and use it only after workload cleanup.

The workflows run the network, initialization and validation scripts
automatically. See [the execution guide](docs/EXECUTION.md) for setup and
recovery; creating a new backend does not restore lost state.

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
- **Recovery:** The state storage account has a `CanNotDelete` lock. Workload resources have no management locks, making teardown easier; Key Vault soft delete and purge protection still affect name reuse.
