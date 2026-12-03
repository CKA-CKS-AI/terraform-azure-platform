variable "subscription_id" { type = string }
variable "principal_id" { type = string }
variable "role_scope" { type = string }
variable "backend_storage_account_id" {
  type     = string
  nullable = true
  default  = null
}
resource "azurerm_role_definition" "deployer" {
  name        = "Terraform Enterprise Platform Deployer"
  scope       = "/subscriptions/${var.subscription_id}"
  description = "Role for Terraform workload provisioning; review and narrow its actions and scope before production."
  permissions {
    actions = ["*/read", "Microsoft.Resources/subscriptions/resourceGroups/*", "Microsoft.Resources/deployments/*", "Microsoft.Network/*", "Microsoft.Storage/*", "Microsoft.KeyVault/*", "Microsoft.OperationalInsights/*", "Microsoft.RecoveryServices/*", "Microsoft.Insights/*", "Microsoft.Authorization/roleAssignments/*", "Microsoft.Authorization/locks/*", "Microsoft.ManagedIdentity/*"]
  }
  assignable_scopes = [var.role_scope]
}
resource "azurerm_role_assignment" "deployer" {
  scope              = var.role_scope
  role_definition_id = azurerm_role_definition.deployer.role_definition_resource_id
  principal_id       = var.principal_id
  principal_type     = "ServicePrincipal"
}
resource "azurerm_role_assignment" "backend_state" {
  count                = var.backend_storage_account_id == null ? 0 : 1
  scope                = var.backend_storage_account_id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
}
output "role_definition_id" { value = azurerm_role_definition.deployer.role_definition_resource_id }
