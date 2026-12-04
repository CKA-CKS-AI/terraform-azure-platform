# Environment configuration

Each environment owns its Terraform input values and remote-state key.

```text
environments/
├── foundation/
│   └── backend.hcl       # foundation.tfstate (use only for a new foundation state)
├── dev/
│   ├── backend.hcl       # dev.tfstate
│   └── terraform.tfvars  # dev network, Bastion, access group, and naming values
├── prod/
│   ├── backend.hcl       # prod.tfstate
│   └── terraform.tfvars  # prod network, Bastion, access group, and naming values
└── shared.tfvars         # local-only common test values; ignored by Git
```

GitHub Actions selects `dev` or `prod` and reads the matching directory. Shared deployment values are supplied to GitHub Actions through repository variables and secrets. `shared.tfvars` is only for local testing and must not be committed. The Bastion subnet must remain at least `/26` and non-overlapping with the other subnets. The VM administrator group object ID is supplied as the GitHub Actions repository variable `AZURE_VM_LOGIN_GROUP_OBJECT_ID`, not stored in the environment `.tfvars` files.

Before running the deployment workflow, add the intended VM bootstrap OpenSSH public key as the repository Actions secret `AZURE_VM_BOOTSTRAP_SSH_PUBLIC_KEY` under **Settings > Secrets and variables > Actions > Repository secrets**. The plan job does not use a GitHub Environment, so an environment secret alone is not available to it. Supply the public key only, keep its private key secure, and reuse the intended key for subsequent plans: changing it can replace the VM. After configuring the secret, rerun the failed workflow.
