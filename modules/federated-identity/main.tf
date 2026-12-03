variable "application_object_id" { type = string }
variable "repository_owner" { type = string }
variable "repository_owner_id" { type = string }
variable "repository_name" { type = string }
variable "repository_id" { type = string }
variable "environments" { type = set(string) }
variable "branches" {
  type    = set(string)
  default = []
}
resource "azuread_application_federated_identity_credential" "environment" {
  #checkov:skip=CKV_AZURE_249:Subject is restricted to this repository's immutable owner/repository IDs and named environment.
  for_each       = var.environments
  application_id = var.application_object_id
  display_name   = "github-${each.key}"
  description    = "GitHub Actions OIDC for ${each.key}"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.repository_owner}@${var.repository_owner_id}/${var.repository_name}@${var.repository_id}:environment:${each.key}"
}
resource "azuread_application_federated_identity_credential" "branch" {
  #checkov:skip=CKV_AZURE_249:Subject is restricted to this repository's immutable owner/repository IDs and an explicit branch.
  for_each       = var.branches
  application_id = var.application_object_id
  display_name   = "github-branch-${each.key}"
  description    = "GitHub Actions OIDC for the ${each.key} branch"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.repository_owner}@${var.repository_owner_id}/${var.repository_name}@${var.repository_id}:ref:refs/heads/${each.key}"
}
