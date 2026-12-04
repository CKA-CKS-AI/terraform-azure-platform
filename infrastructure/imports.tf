variable "existing_diagnostic_imports" {
  description = "Diagnostic settings known to exist in Azure but not in this Terraform state."
  type        = set(string)
  default     = []

  validation {
    condition = alltrue([
      for name in var.existing_diagnostic_imports :
      contains(["compute", "keyvault", "storage", "storage_blob_read"], name)
    ])
    error_message = "Diagnostic imports must be compute, keyvault, storage, or storage_blob_read."
  }
}

locals {
  import_resource_group = "/subscriptions/${var.subscription_id}/resourceGroups/rg-opella-${var.environment}-${var.location}-001"
  import_prefix         = "opella-${var.environment}"
  import_storage        = "${local.import_resource_group}/providers/Microsoft.Storage/storageAccounts/opella${var.environment}${var.storage_account_suffix}"
  diagnostic_import_ids = {
    compute           = "${local.import_resource_group}/providers/Microsoft.Compute/virtualMachines/vm-opella-${var.environment}-${var.location}-001|${local.import_prefix}-compute-diagnostics"
    keyvault          = "${local.import_resource_group}/providers/Microsoft.KeyVault/vaults/kvopella${var.environment}${var.storage_account_suffix}|${local.import_prefix}-keyvault-diagnostics"
    storage           = "${local.import_storage}|${local.import_prefix}-storage-diagnostics"
    storage_blob_read = "${local.import_storage}/blobServices/default|${local.import_prefix}-storage-blob-read"
  }
}

import {
  for_each = setsubtract(var.existing_diagnostic_imports, toset(["storage_blob_read"]))
  to       = module.monitoring.azurerm_monitor_diagnostic_setting.this[each.value]
  id       = local.diagnostic_import_ids[each.value]
}

import {
  for_each = contains(var.existing_diagnostic_imports, "storage_blob_read") ? toset(["storage_blob_read"]) : toset([])
  to       = azurerm_monitor_diagnostic_setting.storage_blob_read
  id       = local.diagnostic_import_ids[each.value]
}
