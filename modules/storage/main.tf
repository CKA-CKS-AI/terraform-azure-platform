resource "azurerm_storage_account" "this" {
  #checkov:skip=CKV_AZURE_33:This workload account does not use the Queue service.
  #checkov:skip=CKV_AZURE_206:LRS is the selected development cost profile; higher redundancy needs separate approval.
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed encryption keys are retained; CMK lifecycle is out of scope.
  #checkov:skip=CKV2_AZURE_33:The Blob private endpoint is provisioned by the infrastructure root in a sibling module.
  name                            = var.name
  resource_group_name             = var.resource_group_name
  location                        = var.location
  account_kind                    = "StorageV2"
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  public_network_access_enabled   = false
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
  }
  blob_properties {
    versioning_enabled = true
    delete_retention_policy { days = 7 }
    container_delete_retention_policy { days = 7 }
  }
  tags = var.tags
}
resource "azurerm_storage_container" "this" {
  #checkov:skip=CKV2_AZURE_21:StorageRead diagnostics target blobServices/default in the infrastructure root; this scan does not resolve that cross-module setting.
  name                  = var.container_name
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}
