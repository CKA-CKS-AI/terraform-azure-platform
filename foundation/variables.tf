variable "subscription_id" {
  type      = string
  sensitive = true
}

variable "tenant_id" {
  type      = string
  sensitive = true
}

variable "location" {
  type    = string
  default = "centralindia"
}

variable "name_prefix" {
  type    = string
  default = "assign-tf"
}

variable "github_owner" {
  type = string
}

variable "github_owner_id" {
  type        = string
  description = "Immutable numeric ID of the GitHub organization that owns the repository."
}

variable "github_repository" {
  type    = string
  default = "terraform-enterprise-platform"
}

variable "github_repository_id" {
  type        = string
  description = "Immutable numeric ID of the GitHub repository."
}

variable "github_description" {
  type    = string
  default = "Enterprise Azure platform managed by Terraform"
}

variable "repository_visibility" {
  type    = string
  default = "public"
}

variable "owner" {
  type = string
}

variable "cost_center" {
  type = string
}

variable "application" {
  type    = string
  default = "azure-platform"
}

variable "project" {
  type    = string
  default = "assign-infrastructure"
}

variable "role_scope" {
  type        = string
  description = "Existing workload resource-group scope for the deployer role assignments."
  validation {
    condition     = can(regex("^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+$", var.role_scope))
    error_message = "role_scope must be an existing resource-group ARM ID, not a subscription or resource scope."
  }
}

variable "github_approver_team_slug" {
  type    = string
  default = null
}

variable "subscription_monthly_budget" {
  type        = number
  default     = 100
  description = "Subscription-wide monthly budget in the subscription billing currency."
  validation {
    condition     = var.subscription_monthly_budget > 0
    error_message = "subscription_monthly_budget must be greater than zero."
  }
}
