variable "owner" { type = string }
variable "repository_name" { type = string }
variable "description" { type = string }
variable "visibility" { type = string }
variable "application_client_id" { type = string }
variable "tenant_id" { type = string }
variable "subscription_id" { type = string }
variable "backend_resource_group" { type = string }
variable "backend_storage_account" { type = string }
variable "backend_container" { type = string }
variable "approver_team_slug" {
  type     = string
  nullable = true
  default  = null
}
variable "location" { type = string }
variable "project" { type = string }
variable "vm_login_group_object_id" {
  type        = string
  default     = null
  nullable    = true
  description = "Optional Microsoft Entra group object ID used for VM administrator access."
}

locals {
  actions_variables = merge(
    {
      AZURE_CLIENT_ID         = var.application_client_id
      AZURE_TENANT_ID         = var.tenant_id
      AZURE_SUBSCRIPTION_ID   = var.subscription_id
      AZURE_BACKEND_RG        = var.backend_resource_group
      AZURE_BACKEND_STORAGE   = var.backend_storage_account
      AZURE_BACKEND_CONTAINER = var.backend_container
      AZURE_LOCATION          = var.location
      AZURE_PROJECT           = var.project
      AZURE_OWNER             = var.owner
      AZURE_COST_CENTER       = var.cost_center
    },
    try(trimspace(var.vm_login_group_object_id), "") == "" ? {} : {
      AZURE_VM_LOGIN_GROUP_OBJECT_ID = var.vm_login_group_object_id
    }
  )
}

data "github_team" "approvers" {
  count        = var.approver_team_slug == null ? 0 : 1
  slug         = var.approver_team_slug
  summary_only = true
}
resource "github_repository" "this" {
  name                   = var.repository_name
  description            = var.description
  visibility             = var.visibility
  default_branch         = "main"
  has_issues             = true
  has_projects           = false
  has_wiki               = false
  vulnerability_alerts   = true
  delete_branch_on_merge = true
  auto_init              = true
}

resource "github_branch_protection" "main" {
  repository_id  = github_repository.this.node_id
  pattern        = "main"
  enforce_admins = true

  required_status_checks {
    strict   = true
    contexts = ["Terraform checks"]
  }

  required_pull_request_reviews {
    dismiss_stale_reviews           = true
    required_approving_review_count = 1
  }
}
resource "github_repository_environment" "this" {
  for_each            = toset(["dev", "prod"])
  repository          = github_repository.this.name
  environment         = each.key
  prevent_self_review = each.key == "prod"
  can_admins_bypass   = false
  wait_timer          = each.key == "prod" ? 5 : 0

  dynamic "reviewers" {
    for_each = var.approver_team_slug == null ? [] : [var.approver_team_slug]
    content {
      teams = [data.github_team.approvers[0].id]
    }
  }

  deployment_branch_policy {
    protected_branches     = true
    custom_branch_policies = false
  }
}
resource "github_actions_variable" "values" {
  for_each      = local.actions_variables
  repository    = github_repository.this.name
  variable_name = each.key
  value         = each.value
}
output "repository_full_name" { value = github_repository.this.full_name }
