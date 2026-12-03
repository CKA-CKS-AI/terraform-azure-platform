variable "subscription_id" {
  type        = string
  description = "Azure subscription ID. Supplied by the execution environment."
  sensitive   = true
}
variable "tenant_id" {
  type        = string
  description = "Microsoft Entra tenant ID."
  sensitive   = true
}
variable "location" {
  type        = string
  description = "Azure region for all regional resources."
}
variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}
variable "project" {
  type     = string
  nullable = false
  validation {
    condition     = trimspace(var.project) != ""
    error_message = "project must not be empty."
  }
}
variable "owner" {
  type     = string
  nullable = false
  validation {
    condition     = trimspace(var.owner) != ""
    error_message = "owner must not be empty."
  }
}
variable "cost_center" {
  type     = string
  nullable = false
  validation {
    condition     = trimspace(var.cost_center) != ""
    error_message = "cost_center must not be empty."
  }
}
variable "address_space" { type = list(string) }
variable "workload_subnet_cidr" { type = string }
variable "private_endpoint_subnet_cidr" { type = string }
variable "bastion_subnet_cidr" {
  type        = string
  description = "CIDR for the AzureBastionSubnet; must be /26 or larger."
  validation {
    condition = can(cidrhost(var.bastion_subnet_cidr, 0)) && try(
      tonumber(split("/", var.bastion_subnet_cidr)[1]) <= 26,
      false
    )
    error_message = "bastion_subnet_cidr must be a valid CIDR with a /26 or larger address range."
  }
}
variable "admin_username" {
  type    = string
  default = "azureadmin"
}
variable "bootstrap_ssh_public_key" {
  type        = string
  sensitive   = true
  description = "Temporary Linux VM provisioning key. Supply only at execution time from a GitHub Actions secret; do not store it in tfvars files."
}

variable "vm_login_group_object_id" {
  type        = string
  default     = null
  nullable    = true
  description = "Optional Microsoft Entra group object ID granted Virtual Machine Administrator Login on the VM."
}
variable "vm_size" {
  type    = string
  default = "Standard_F1as_v7"
}
variable "storage_account_suffix" {
  type        = string
  description = "Globally unique lowercase suffix, 3-8 characters."
  validation {
    condition     = can(regex("^[a-z0-9]{3,8}$", var.storage_account_suffix))
    error_message = "storage_account_suffix must contain only lowercase letters and digits and be 3-8 characters long."
  }
}
variable "container_name" {
  type    = string
  default = "application-data"
}
