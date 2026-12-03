locals {
  tags = {
    Environment = "platform"
    Application = "terraform-state"
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}

module "backend" {
  source = "../modules/backend"

  name_prefix                   = "opella"
  location                      = var.location
  tags                          = local.tags
  resource_group_name           = var.resource_group_name
  storage_account_name          = var.storage_account_name
  container_name                = var.container_name
  account_replication_type      = "LRS"
  public_network_access_enabled = true
  terraform_principal_object_id = var.terraform_principal_object_id
}
