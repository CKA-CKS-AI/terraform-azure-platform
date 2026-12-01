variable "name" { type = string }
variable "location" { type = string }
variable "resource_group_name" { type = string }
variable "tags" { type = map(string) }

resource "azurerm_recovery_services_vault" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard"
  soft_delete_enabled = true
  storage_mode_type   = "GeoRedundant"
  tags                = var.tags
}

resource "azurerm_management_lock" "this" {
  name       = "protect-${var.name}"
  scope      = azurerm_recovery_services_vault.this.id
  lock_level = "CanNotDelete"
  notes      = "Recovery Services Vault is protected from accidental deletion."
}

output "id" {
  value = azurerm_recovery_services_vault.this.id
}

output "name" {
  value = azurerm_recovery_services_vault.this.name
}
