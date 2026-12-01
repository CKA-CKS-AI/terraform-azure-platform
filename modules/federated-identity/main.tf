variable "application_object_id" { type = string }
variable "repository" { type = string }
variable "environments" { type = set(string) }
variable "branches" {
  type    = set(string)
  default = []
}
resource "azuread_application_federated_identity_credential" "environment" {
  for_each       = var.environments
  application_id = var.application_object_id
  display_name   = "github-${each.key}"
  description    = "GitHub Actions OIDC for ${each.key}"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.repository}:environment:${each.key}"
}
resource "azuread_application_federated_identity_credential" "branch" {
  for_each       = var.branches
  application_id = var.application_object_id
  display_name   = "github-branch-${each.key}"
  description    = "GitHub Actions OIDC for the ${each.key} branch"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.repository}:ref:refs/heads/${each.key}"
}
