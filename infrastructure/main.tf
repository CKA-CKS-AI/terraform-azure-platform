locals {
  name_prefix         = "assign-${var.environment}"
  resource_group_name = "rg-${local.name_prefix}-${var.location}-001"
  storage_name        = "assign${var.environment}${var.storage_account_suffix}"
  key_vault_name      = "kv${local.storage_name}"
  vm_name             = "vm-${local.name_prefix}-${var.location}-001"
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
  name     = local.resource_group_name
  location = var.location
  tags     = local.tags
}

resource "azurerm_management_lock" "resource_group" {
  name       = "protect-${azurerm_resource_group.this.name}"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Environment resource group is protected from accidental deletion."
  depends_on = [
    module.network,
    module.bastion,
    module.storage,
    module.keyvault,
    module.private_endpoint,
    module.private_endpoint_keyvault,
    module.compute,
    module.monitoring,
    module.recovery_vault,
  ]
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
      security_rules = [{
        name                   = "AllowSshFromBastion"
        priority               = 100
        direction              = "Inbound"
        access                 = "Allow"
        protocol               = "Tcp"
        source_address_prefix  = var.bastion_subnet_cidr
        destination_port_range = "22"
      }]
    }
    private-endpoints = {
      address_prefixes = [var.private_endpoint_subnet_cidr]
      security_rules   = []
    }
    bastion = {
      address_prefixes = [var.bastion_subnet_cidr]
      security_rules = [
        {
          name                   = "AllowHttpsInbound"
          priority               = 100
          direction              = "Inbound"
          access                 = "Allow"
          protocol               = "Tcp"
          source_address_prefix  = "Internet"
          destination_port_range = "443"
        },
        {
          name                   = "AllowGatewayManagerInbound"
          priority               = 110
          direction              = "Inbound"
          access                 = "Allow"
          protocol               = "Tcp"
          source_address_prefix  = "GatewayManager"
          destination_port_range = "443"
        },
        {
          name                       = "AllowBastionInbound8080"
          priority                   = 120
          direction                  = "Inbound"
          access                     = "Allow"
          protocol                   = "*"
          source_address_prefix      = "VirtualNetwork"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "8080"
        },
        {
          name                       = "AllowBastionInbound5701"
          priority                   = 130
          direction                  = "Inbound"
          access                     = "Allow"
          protocol                   = "*"
          source_address_prefix      = "VirtualNetwork"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "5701"
        },
        {
          name                   = "AllowAzureLoadBalancerInbound"
          priority               = 140
          direction              = "Inbound"
          access                 = "Allow"
          protocol               = "Tcp"
          source_address_prefix  = "AzureLoadBalancer"
          destination_port_range = "443"
        },
        {
          name                       = "AllowSshOutbound"
          priority                   = 100
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "*"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "22"
        },
        {
          name                       = "AllowRdpOutbound"
          priority                   = 110
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "*"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "3389"
        },
        {
          name                       = "AllowAzureCloudOutbound"
          priority                   = 120
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "Tcp"
          destination_address_prefix = "AzureCloud"
          destination_port_range     = "443"
        },
        {
          name                       = "AllowBastionOutbound8080"
          priority                   = 130
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "*"
          source_address_prefix      = "VirtualNetwork"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "8080"
        },
        {
          name                       = "AllowBastionOutbound5701"
          priority                   = 140
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "*"
          source_address_prefix      = "VirtualNetwork"
          destination_address_prefix = "VirtualNetwork"
          destination_port_range     = "5701"
        },
        {
          name                       = "AllowHttpOutbound"
          priority                   = 150
          direction                  = "Outbound"
          access                     = "Allow"
          protocol                   = "*"
          destination_address_prefix = "Internet"
          destination_port_range     = "80"
        }
      ]
    }
  }
  tags = local.tags
}

module "bastion" {
  source              = "../modules/bastion"
  name                = "bas-${local.name_prefix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = module.network.subnet_ids["bastion"]
  tags                = local.tags
}

module "storage" {
  source              = "../modules/storage"
  name                = local.storage_name
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  container_name      = var.container_name
  tags                = local.tags
}

module "keyvault" {
  source              = "../modules/keyvault"
  name                = local.key_vault_name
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

module "private_endpoint_keyvault" {
  source                      = "../modules/private-endpoint"
  name                        = "pe-${local.name_prefix}-vault"
  location                    = var.location
  resource_group_name         = azurerm_resource_group.this.name
  subnet_id                   = module.network.subnet_ids["private-endpoints"]
  target_resource_id          = module.keyvault.id
  vnet_id                     = module.network.vnet_id
  private_dns_zone_group_name = "vault-dns-zone-group"
  subresource_name            = "vault"
  private_dns_zone_name       = "privatelink.vaultcore.azure.net"
  tags                        = local.tags
}

module "compute" {
  source                   = "../modules/compute"
  name                     = local.vm_name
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
  compute_resource_id = module.compute.id
  tags                = local.tags
}

resource "azurerm_monitor_diagnostic_setting" "storage_blob_read" {
  name                       = "${local.name_prefix}-storage-blob-read"
  target_resource_id         = "${module.storage.id}/blobServices/default"
  log_analytics_workspace_id = module.monitoring.workspace_id

  enabled_log {
    category = "StorageRead"
  }
}

module "recovery_vault" {
  source              = "../modules/recovery-vault"
  name                = "rsv-${local.name_prefix}"
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  virtual_machine_id  = module.compute.id
  tags                = local.tags
}
