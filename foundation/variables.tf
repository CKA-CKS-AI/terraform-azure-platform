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
  default = "opella-tf"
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
  default = "opella-infrastructure"
}

variable "vm_login_group_object_id" {
  type        = string
  default     = null
  nullable    = true
  description = "Optional Microsoft Entra group object ID for VM administrator login."
}

variable "role_scope" {
  type    = string
  default = null
}

variable "github_approver_team_slug" {
  type    = string
  default = null
}
