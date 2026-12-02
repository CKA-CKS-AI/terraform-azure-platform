# Opella Azure platform

This repository deploys the Azure workload foundation from GitHub Actions. Terraform is not intended to be run from a developer workstation. Pull requests run validation checks; a merge to `main` creates a plan and applies that exact reviewed plan after GitHub Environment approval.

The execution model, required values, state strategy, resource flow, and foundation prerequisites are documented in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

The active Terraform root is [infrastructure/](infrastructure/). The repository contains one deployable platform path; obsolete duplicate roots were removed to prevent drift and invalid configurations from entering review.

Environment configuration is held in `environments/<environment>/`: `terraform.tfvars` contains only environment-specific values and `backend.hcl` defines that environment's separate remote state key. Local-only common test values stay in the Git-ignored `environments/shared.tfvars` file.

For a one-time local state-backend bootstrap, use [scripts/bootstrap-state-backend.sh](scripts/bootstrap-state-backend.sh). To permanently delete that backend, its Terraform state, and its resource group, use [scripts/remove-state-backend.sh](scripts/remove-state-backend.sh). With no arguments, it targets the configured default subscription, storage account, and resource group without prompting. It verifies bootstrap ownership tags and refuses to delete a resource group containing other resources. These scripts use Azure CLI only for backend management; normal infrastructure deployment remains Terraform-driven.

Linux VM access uses a system-assigned managed identity, the `AADSSHLoginForLinux` extension, and Microsoft Entra ID RBAC. No SSH public key is stored in Terraform value files or GitHub repository variables. AzureRM requires an initial Linux VM credential; the one-time provisioning public key is therefore supplied only through the `AZURE_VM_BOOTSTRAP_SSH_PUBLIC_KEY` GitHub Actions secret and is not used for normal operator access.
