variable "subscription_id" {
  type      = string
  sensitive = true
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "storage_account_name" {
  type = string
}

variable "container_name" {
  type = string
}

variable "terraform_principal_object_id" {
  type = string
}

variable "owner" {
  type = string
}

variable "cost_center" {
  type = string
}
