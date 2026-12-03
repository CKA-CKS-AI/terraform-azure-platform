terraform {
  required_version = "~> 1.11.4"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.2"
    }
  }
}

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "tags" { type = map(string) }
resource "azurerm_resource_group" "this" {
  name     = "${var.name_prefix}-backend-rg"
  location = var.location
  tags     = var.tags
}
resource "azurerm_storage_account" "this" {
  #checkov:skip=CKV_AZURE_33:This backend does not use the Queue service.
  #checkov:skip=CKV_AZURE_206:ZRS provides zone resilience; geo-redundancy cost is not approved.
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed encryption keys are retained; CMK lifecycle is out of scope.
  #checkov:skip=CKV2_AZURE_33:GitHub-hosted runners cannot reach a private endpoint; CI temporarily allowlists the runner IP.
  #checkov:skip=CKV2_AZURE_41:Terraform uses Azure AD auth and shared-key access is disabled; no SAS is issued.
  name                            = substr(replace("${var.name_prefix}tfstate", "-", ""), 0, 24)
  resource_group_name             = azurerm_resource_group.this.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  public_network_access_enabled   = false
  shared_access_key_enabled       = false
  blob_properties {
    versioning_enabled = true
    delete_retention_policy { days = 30 }
    container_delete_retention_policy { days = 30 }
  }
  tags = var.tags
}
resource "azurerm_storage_container" "this" {
  #checkov:skip=CKV2_AZURE_21:Central diagnostic logging for the bootstrap state account is not provisioned in this root.
  name                  = "tfstate"
  storage_account_name  = azurerm_storage_account.this.name
  container_access_type = "private"
}
resource "azurerm_management_lock" "this" {
  name       = "protect-tfstate"
  scope      = azurerm_storage_account.this.id
  lock_level = "CanNotDelete"
  notes      = "Terraform state must be retained."
}
output "resource_group_name" { value = azurerm_resource_group.this.name }
output "storage_account_name" { value = azurerm_storage_account.this.name }
output "storage_account_id" { value = azurerm_storage_account.this.id }
output "container_name" { value = azurerm_storage_container.this.name }
