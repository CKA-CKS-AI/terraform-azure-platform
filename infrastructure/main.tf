locals {
  name_prefix = "opella-${var.environment}"
  tags = {
    Environment = var.environment
    Application = var.project
    Project     = var.project
    Owner       = var.owner
    ManagedBy   = "Terraform"
    CostCenter  = var.cost_center
  }
}

resource "azurerm_resource_group" "this" {
  name     = "rg-opella-${var.environment}-${var.location}-001"
  location = var.location
  tags     = local.tags
}

resource "azurerm_management_lock" "resource_group" {
  name       = "protect-${azurerm_resource_group.this.name}"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Environment resource group is protected from accidental deletion."
}

module "network" {
  source              = "../modules/network"
  name                = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = var.address_space
  subnets = {
    workload = {
      address_prefixes = [var.workload_subnet_cidr]
      security_rules   = []
    }
    private-endpoints = {
      address_prefixes = [var.private_endpoint_subnet_cidr]
      security_rules   = []
    }
  }
  tags = local.tags
}

module "storage" {
  source              = "../modules/storage"
  name                = "opella${var.environment}${var.storage_account_suffix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  container_name      = var.container_name
  tags                = local.tags
}

module "keyvault" {
  source              = "../modules/keyvault"
  name                = "kvopella${var.environment}${var.storage_account_suffix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  tenant_id           = var.tenant_id
  tags                = local.tags
}

module "private_endpoint" {
  source              = "../modules/private-endpoint"
  name                = "pe-${local.name_prefix}-blob"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = module.network.subnet_ids["private-endpoints"]
  target_resource_id  = module.storage.id
  vnet_id             = module.network.vnet_id
  tags                = local.tags
}

module "compute" {
  source                   = "../modules/compute"
  name                     = "vm-opella-${var.environment}-${var.location}-001"
  location                 = var.location
  resource_group_name      = azurerm_resource_group.this.name
  subnet_id                = module.network.subnet_ids["workload"]
  admin_username           = var.admin_username
  bootstrap_ssh_public_key = var.bootstrap_ssh_public_key
  vm_login_group_object_id = var.vm_login_group_object_id
  vm_size                  = var.vm_size
  storage_account_id       = module.storage.id
  tags                     = local.tags
}

module "monitoring" {
  source              = "../modules/monitoring"
  name                = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  diagnostic_resource_ids = {
    storage  = module.storage.id
    keyvault = module.keyvault.id
    compute  = module.compute.id
  }
  tags = local.tags
}

module "recovery_vault" {
  source              = "../modules/recovery-vault"
  name                = "rsv-${local.name_prefix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}
