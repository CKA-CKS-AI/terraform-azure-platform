mock_provider "azurerm" {}

variables {
  subscription_id              = "00000000-0000-0000-0000-000000000001"
  tenant_id                    = "00000000-0000-0000-0000-000000000002"
  location                     = "eastus"
  environment                  = "dev"
  project                      = "test"
  owner                        = "test"
  cost_center                  = "test"
  address_space                = ["10.10.0.0/16"]
  workload_subnet_cidr         = "10.10.1.0/24"
  private_endpoint_subnet_cidr = "10.10.2.0/24"
  bastion_subnet_cidr          = "10.10.3.0/26"
  storage_account_suffix       = "dev002"
  bootstrap_ssh_public_key     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
}

run "no_diagnostic_imports" {
  command = plan
  assert {
    condition     = nonsensitive(local.diagnostic_import_ids["compute"]) == "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-assign-dev-eastus-001/providers/Microsoft.Compute/virtualMachines/vm-assign-dev-eastus-001|assign-dev-compute-diagnostics"
    error_message = "The compute diagnostic import ID must match the configured VM."
  }
  assert {
    condition     = nonsensitive(local.import_storage) == "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-assign-dev-eastus-001/providers/Microsoft.Storage/storageAccounts/assigndevdev002"
    error_message = "The blob diagnostic import target must match the configured storage account."
  }
  assert {
    condition     = nonsensitive(local.diagnostic_import_ids["keyvault"]) == "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-assign-dev-eastus-001/providers/Microsoft.KeyVault/vaults/kvassigndevdev002|assign-dev-keyvault-diagnostics"
    error_message = "The vault diagnostic import ID must match the configured vault."
  }
  assert {
    condition     = nonsensitive(local.diagnostic_import_ids["storage_blob_read"]) == "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-assign-dev-eastus-001/providers/Microsoft.Storage/storageAccounts/assigndevdev002/blobServices/default|assign-dev-storage-blob-read"
    error_message = "The blob diagnostic import ID must match the configured blob service."
  }
}

run "invalid_diagnostic_import" {
  command = plan
  variables {
    existing_diagnostic_imports = ["unknown"]
  }
  expect_failures = [var.existing_diagnostic_imports]
}
