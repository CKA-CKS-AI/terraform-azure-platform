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
variable "resource_group_name" {
  type    = string
  default = null
}
variable "storage_account_name" {
  type    = string
  default = null
}
variable "container_name" {
  type    = string
  default = "tfstate"
}
variable "account_replication_type" {
  type    = string
  default = "ZRS"
}
variable "public_network_access_enabled" {
  type    = bool
  default = false
}
variable "terraform_principal_object_id" {
  type    = string
  default = null
}

locals {
  resource_group_name = coalesce(var.resource_group_name, "${var.name_prefix}-backend-rg")
  storage_account_name = coalesce(
    var.storage_account_name,
    substr(replace("${var.name_prefix}tfstate", "-", ""), 0, 24)
  )
}

resource "azurerm_resource_group" "this" {
  name     = local.resource_group_name
  location = var.location
  tags     = var.tags
}

resource "azurerm_storage_account" "this" {
  #checkov:skip=CKV_AZURE_33:This backend does not use the Queue service.
  #checkov:skip=CKV_AZURE_206:Backend replication is selected per deployment; geo-redundancy is not approved.
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed encryption keys are retained; CMK lifecycle is out of scope.
  #checkov:skip=CKV2_AZURE_33:CI temporarily allowlists its runner IP while the firewall default remains Deny.
  #checkov:skip=CKV2_AZURE_41:Terraform uses Azure AD auth and shared-key access is disabled; no SAS is issued.
  name                            = local.storage_account_name
  resource_group_name             = azurerm_resource_group.this.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = var.account_replication_type
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  public_network_access_enabled   = var.public_network_access_enabled
  shared_access_key_enabled       = false

  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
    ip_rules       = []
  }

  blob_properties {
    versioning_enabled = true
    delete_retention_policy { days = 30 }
    container_delete_retention_policy { days = 30 }
  }

  lifecycle {
    ignore_changes = [network_rules]
  }

  tags = var.tags
}

resource "azurerm_storage_container" "this" {
  #checkov:skip=CKV2_AZURE_21:Central diagnostic logging for the bootstrap state account is not provisioned in this root.
  name                  = var.container_name
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"

  depends_on = [azurerm_role_assignment.terraform_state]
}

resource "azurerm_management_lock" "this" {
  name       = "protect-tfstate"
  scope      = azurerm_storage_account.this.id
  lock_level = "CanNotDelete"
  notes      = "Terraform state backend must not be deleted."
}

resource "azurerm_role_assignment" "terraform_state" {
  count                = var.terraform_principal_object_id == null ? 0 : 1
  scope                = azurerm_storage_account.this.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.terraform_principal_object_id
  principal_type       = "ServicePrincipal"
}

output "resource_group_name" { value = azurerm_resource_group.this.name }
output "storage_account_name" { value = azurerm_storage_account.this.name }
output "storage_account_id" { value = azurerm_storage_account.this.id }
output "container_name" { value = azurerm_storage_container.this.name }
