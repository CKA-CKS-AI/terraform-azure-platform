output "backend_resource_group" { value = module.backend.resource_group_name }
output "backend_storage_account" { value = module.backend.storage_account_name }
output "backend_container" { value = module.backend.container_name }
output "client_id" { value = module.identity.application_client_id }
output "tenant_id" {
  value     = var.tenant_id
  sensitive = true
}
output "subscription_id" {
  value     = var.subscription_id
  sensitive = true
}
output "repository" { value = module.github.repository_full_name }
output "subscription_budget_id" { value = azurerm_consumption_budget_subscription.monthly.id }
