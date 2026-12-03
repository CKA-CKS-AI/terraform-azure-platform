variable "name" { type = string }
variable "location" { type = string }
variable "resource_group_name" { type = string }
variable "virtual_machine_id" { type = string }
variable "tags" { type = map(string) }

resource "azurerm_recovery_services_vault" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard"
  storage_mode_type   = "GeoRedundant"
  identity {
    type = "SystemAssigned"
  }
  tags = var.tags
}

resource "azurerm_management_lock" "this" {
  name       = "protect-${var.name}"
  scope      = azurerm_recovery_services_vault.this.id
  lock_level = "CanNotDelete"
  notes      = "Recovery Services Vault is protected from accidental deletion."
  depends_on = [azurerm_backup_protected_vm.this]
}

resource "azurerm_backup_policy_vm" "daily" {
  name                = "${var.name}-daily-policy"
  resource_group_name = var.resource_group_name
  recovery_vault_name = azurerm_recovery_services_vault.this.name
  timezone            = "UTC"

  backup {
    frequency = "Daily"
    time      = "23:00"
  }

  retention_daily {
    count = 30
  }
}

resource "azurerm_backup_protected_vm" "this" {
  resource_group_name = var.resource_group_name
  recovery_vault_name = azurerm_recovery_services_vault.this.name
  source_vm_id        = var.virtual_machine_id
  backup_policy_id    = azurerm_backup_policy_vm.daily.id
}

output "id" {
  value = azurerm_recovery_services_vault.this.id
}

output "name" {
  value = azurerm_recovery_services_vault.this.name
}

output "backup_policy_id" {
  value = azurerm_backup_policy_vm.daily.id
}
