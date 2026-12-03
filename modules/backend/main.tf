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
  name                            = substr(replace("${var.name_prefix}tfstate", "-", ""), 0, 24)
  resource_group_name             = azurerm_resource_group.this.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  blob_properties {
    versioning_enabled = true
    delete_retention_policy { days = 30 }
    container_delete_retention_policy { days = 30 }
  }
  tags = var.tags
}
resource "azurerm_storage_container" "this" {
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
