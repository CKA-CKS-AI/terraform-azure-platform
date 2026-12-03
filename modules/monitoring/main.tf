variable "name" { type = string }
variable "location" { type = string }
variable "resource_group_name" { type = string }
variable "tags" { type = map(string) }
variable "diagnostic_resource_ids" {
  type    = map(string)
  default = {}
}
variable "compute_resource_id" {
  type = string
}
resource "azurerm_log_analytics_workspace" "this" {
  name                = "${var.name}-law"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = var.tags
}
data "azurerm_monitor_diagnostic_categories" "this" {
  for_each    = var.diagnostic_resource_ids
  resource_id = each.value
}
resource "azurerm_monitor_diagnostic_setting" "this" {
  for_each                   = var.diagnostic_resource_ids
  name                       = "${var.name}-${each.key}-diagnostics"
  target_resource_id         = each.value
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  dynamic "enabled_log" {
    for_each = data.azurerm_monitor_diagnostic_categories.this[each.key].log_category_groups
    content {
      category_group = enabled_log.value
    }
  }

  dynamic "enabled_metric" {
    for_each = data.azurerm_monitor_diagnostic_categories.this[each.key].metrics
    content {
      category = enabled_metric.value
    }
  }
}

resource "azurerm_monitor_metric_alert" "vm_cpu_high" {
  name                = "${var.name}-vm-cpu-high"
  resource_group_name = var.resource_group_name
  scopes              = [var.compute_resource_id]
  description         = "Average VM CPU usage is above 80% for 15 minutes."
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"
  auto_mitigate       = true

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachines"
    metric_name      = "Percentage CPU"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 80
  }
}

output "workspace_id" { value = azurerm_log_analytics_workspace.this.id }
output "workspace_name" { value = azurerm_log_analytics_workspace.this.name }
output "vm_cpu_alert_id" { value = azurerm_monitor_metric_alert.vm_cpu_high.id }
