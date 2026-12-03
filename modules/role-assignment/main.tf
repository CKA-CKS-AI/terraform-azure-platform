variable "subscription_id" { type = string }
variable "principal_id" { type = string }
variable "role_scope" { type = string }
variable "backend_storage_account_id" {
  type     = string
  nullable = true
  default  = null
}

locals {
  assignable_role_ids = [
    "1c0163c0-47e6-4577-8991-ea5c82e286e4",
    "2a2b9908-6ea1-4ae2-8e65-a410df84e7d1",
  ]
}

resource "azurerm_role_definition" "deployer" {
  name        = "Terraform Enterprise Platform Deployer"
  scope       = "/subscriptions/${var.subscription_id}"
  description = "Terraform workload provisioning within the explicitly configured resource group."
  permissions {
    actions = ["*/read", "Microsoft.Resources/subscriptions/resourceGroups/*", "Microsoft.Resources/deployments/*", "Microsoft.Network/*", "Microsoft.Storage/*", "Microsoft.KeyVault/*", "Microsoft.OperationalInsights/*", "Microsoft.RecoveryServices/*", "Microsoft.Insights/*", "Microsoft.ManagedIdentity/*"]
  }
  assignable_scopes = [var.role_scope]
}
resource "azurerm_role_assignment" "deployer" {
  scope              = var.role_scope
  role_definition_id = azurerm_role_definition.deployer.role_definition_resource_id
  principal_id       = var.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_role_assignment" "limited_role_assignments" {
  scope                = var.role_scope
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
  condition_version    = "2.0"
  condition            = <<-EOT
    (
      (!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'}))
      OR
      (
        @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId]
        ForAnyOfAnyValues:GuidEquals {${join(", ", local.assignable_role_ids)}}
      )
    )
    AND
    (
      (!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'}))
      OR
      (
        @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId]
        ForAnyOfAnyValues:GuidEquals {${join(", ", local.assignable_role_ids)}}
      )
    )
  EOT
}

resource "azurerm_role_assignment" "locks" {
  scope                = var.role_scope
  role_definition_name = "Locks Contributor"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "backend_state" {
  count                = var.backend_storage_account_id == null ? 0 : 1
  scope                = var.backend_storage_account_id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
}
output "role_definition_id" { value = azurerm_role_definition.deployer.role_definition_resource_id }
