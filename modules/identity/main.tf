variable "display_name" { type = string }
variable "identifier_uri" { type = string }
variable "tags" { type = map(string) }
resource "azuread_application" "this" {
  display_name     = var.display_name
  identifier_uris  = [var.identifier_uri]
  sign_in_audience = "AzureADMyOrg"
}
resource "azuread_service_principal" "this" {
  client_id = azuread_application.this.client_id
}
output "application_object_id" { value = azuread_application.this.object_id }
output "application_client_id" { value = azuread_application.this.client_id }
output "service_principal_object_id" { value = azuread_service_principal.this.object_id }
