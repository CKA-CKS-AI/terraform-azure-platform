locals {
  tags = {
    Environment = "foundation"
    Application = var.application
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}
module "backend" {
  source      = "../modules/backend"
  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags
}
module "identity" {
  source         = "../modules/identity"
  display_name   = "${var.name_prefix}-deployer"
  identifier_uri = "api://${var.name_prefix}-deployer"
}
module "federated_identity" {
  source                = "../modules/federated-identity"
  application_object_id = module.identity.application_object_id
  repository_owner      = var.github_owner
  repository_owner_id   = var.github_owner_id
  repository_name       = var.github_repository
  repository_id         = var.github_repository_id
  environments          = ["dev", "prod"]
  branches              = ["main"]
}
module "roles" {
  source                     = "../modules/role-assignment"
  subscription_id            = var.subscription_id
  principal_id               = module.identity.service_principal_object_id
  role_scope                 = var.role_scope
  backend_storage_account_id = module.backend.storage_account_id
}
module "github" {
  source                      = "../modules/github"
  owner                       = var.github_owner
  repository_name             = var.github_repository
  description                 = var.github_description
  visibility                  = var.repository_visibility
  application_client_id       = module.identity.application_client_id
  service_principal_object_id = module.identity.service_principal_object_id
  tenant_id                   = var.tenant_id
  subscription_id             = var.subscription_id
  backend_resource_group      = module.backend.resource_group_name
  backend_storage_account     = module.backend.storage_account_name
  backend_container           = module.backend.container_name
  approver_team_slug          = var.github_approver_team_slug
  location                    = var.location
  project                     = var.project
  cost_center                 = var.cost_center
}

resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "budget-${var.name_prefix}-subscription-monthly"
  subscription_id = var.subscription_id
  amount          = var.subscription_monthly_budget
  time_grain      = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01T00:00:00Z", timestamp())
  }

  notification {
    enabled        = false
    threshold      = 100
    threshold_type = "Actual"
    operator       = "GreaterThanOrEqualTo"
    contact_roles  = ["Owner"]
  }

  lifecycle {
    ignore_changes = [time_period[0].start_date]
  }
}
