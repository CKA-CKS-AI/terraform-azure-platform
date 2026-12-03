variable "name" { type = string }
variable "location" { type = string }
variable "resource_group_name" { type = string }
variable "subnet_id" { type = string }
variable "target_resource_id" { type = string }
variable "vnet_id" { type = string }
variable "subresource_name" {
  type    = string
  default = "blob"
}
variable "private_dns_zone_name" {
  type    = string
  default = "privatelink.blob.core.windows.net"
}
variable "private_dns_zone_group_name" {
  type    = string
  default = "blob-dns-zone-group"
}
variable "tags" { type = map(string) }
