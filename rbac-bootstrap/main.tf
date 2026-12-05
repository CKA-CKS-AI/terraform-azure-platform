terraform {
  required_version = ">= 1.11.4"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.0" }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

variable "subscription_id" {
  type = string
}

variable "principal_id" {
  type        = string
  description = "Object ID of the existing deployment service principal (Enterprise application object ID)."
}

variable "resource_group_name" {
  type        = string
  description = "Existing resource group the deployer is granted access to."
}

variable "assignable_role_names" {
  type        = list(string)
  description = "Built-in role names the deployer may assign."
  default     = ["Virtual Machine Administrator Login", "Storage Blob Data Reader"]
}

data "azurerm_resource_group" "target" {
  name = var.resource_group_name
}

data "azurerm_role_definition" "assignable" {
  for_each = toset(var.assignable_role_names)
  name     = each.value
  scope    = "/subscriptions/${var.subscription_id}"
}

locals {
  assignable_role_ids = [for r in data.azurerm_role_definition.assignable : basename(r.role_definition_id)]
}

resource "azurerm_role_assignment" "contributor" {
  scope                = data.azurerm_resource_group.target.id
  role_definition_name = "Contributor"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "rbac_administrator" {
  scope                = data.azurerm_resource_group.target.id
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

resource "azurerm_role_assignment" "locks_contributor" {
  scope                = data.azurerm_resource_group.target.id
  role_definition_name = "Locks Contributor"
  principal_id         = var.principal_id
  principal_type       = "ServicePrincipal"
}
