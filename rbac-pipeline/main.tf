terraform {
  required_version = "~> 1.11.4"
  backend "azurerm" {}
}

variable "subscription_id" {
  type = string
}

variable "principal_id" {
  type        = string
  description = "Object ID of the workload deployment service principal."
}

variable "resource_group_name" {
  type        = string
  description = "Existing workload resource group."
}

variable "existing_role_assignment_ids" {
  type        = map(string)
  description = "Full Azure IDs of existing role assignments to import, keyed by contributor, rbac_administrator, or locks_contributor."
  default     = {}

  validation {
    condition = alltrue([
      for key, id in var.existing_role_assignment_ids :
      contains(["contributor", "rbac_administrator", "locks_contributor"], key) &&
      startswith(lower(id), lower("/subscriptions/${var.subscription_id}/resourceGroups/${var.resource_group_name}/providers/Microsoft.Authorization/roleAssignments/")) &&
      can(regex("/roleAssignments/[0-9a-fA-F-]{36}$", id))
    ])
    error_message = "Role imports must use supported keys and full assignment IDs scoped to the target resource group."
  }
}

module "rbac" {
  source              = "../rbac-bootstrap"
  subscription_id     = var.subscription_id
  principal_id        = var.principal_id
  resource_group_name = var.resource_group_name
}

import {
  for_each = contains(keys(var.existing_role_assignment_ids), "contributor") ? toset(["contributor"]) : toset([])
  to       = module.rbac.azurerm_role_assignment.contributor
  id       = var.existing_role_assignment_ids[each.value]
}

import {
  for_each = contains(keys(var.existing_role_assignment_ids), "rbac_administrator") ? toset(["rbac_administrator"]) : toset([])
  to       = module.rbac.azurerm_role_assignment.rbac_administrator
  id       = var.existing_role_assignment_ids[each.value]
}

import {
  for_each = contains(keys(var.existing_role_assignment_ids), "locks_contributor") ? toset(["locks_contributor"]) : toset([])
  to       = module.rbac.azurerm_role_assignment.locks_contributor
  id       = var.existing_role_assignment_ids[each.value]
}
