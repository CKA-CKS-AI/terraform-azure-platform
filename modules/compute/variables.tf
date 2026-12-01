variable "name" { type = string }
variable "location" { type = string }
variable "resource_group_name" { type = string }
variable "subnet_id" { type = string }
variable "admin_username" { type = string }
variable "bootstrap_ssh_public_key" {
  type        = string
  sensitive   = true
  description = "Temporary provisioning key supplied at execution time. Normal access uses Microsoft Entra ID."
}
variable "vm_login_group_object_id" {
  type        = string
  default     = null
  nullable    = true
  description = "Microsoft Entra group object ID granted Virtual Machine Administrator Login."
}
variable "vm_size" { type = string }
variable "storage_account_id" { type = string }
variable "tags" { type = map(string) }
