terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.2" }
    azuread = { source = "hashicorp/azuread", version = "~> 3.0" }
    github  = { source = "integrations/github", version = "~> 6.0" }
  }
}
provider "azurerm" {
  features {}
}
provider "azuread" {}
provider "github" { owner = var.github_owner }
