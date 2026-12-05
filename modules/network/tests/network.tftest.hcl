mock_provider "azurerm" {}

variables {
  name                = "example-dev"
  location            = "eastus"
  resource_group_name = "rg-example-dev"
  address_space       = ["10.10.0.0/16"]
  tags                = { Environment = "dev" }
  subnets = {
    workload = {
      address_prefixes = ["10.10.1.0/24"]
      security_rules = [{
        name                   = "allow-ssh"
        priority               = 100
        direction              = "Inbound"
        access                 = "Allow"
        protocol               = "Tcp"
        source_address_prefix  = "10.10.2.0/24"
        destination_port_range = "22"
      }]
    }
    bastion = {
      address_prefixes = ["10.10.2.0/26"]
      security_rules   = []
    }
  }
}

run "configures_subnets_and_rules" {
  command = plan

  assert {
    condition     = toset(keys(azurerm_subnet.this)) == toset(["workload", "bastion"])
    error_message = "The module must create each configured subnet."
  }
  assert {
    condition     = azurerm_subnet.this["bastion"].name == "AzureBastionSubnet"
    error_message = "The Bastion subnet must use Azure's required name."
  }
  assert {
    condition     = azurerm_network_security_rule.this["workload.allow-ssh"].source_address_prefix == "10.10.2.0/24"
    error_message = "Subnet rules must retain their configured source."
  }
  assert {
    condition     = output.subnet_cidrs["workload"] == tolist(["10.10.1.0/24"])
    error_message = "Subnet CIDR outputs must reflect the input."
  }
}

run "rejects_invalid_address_space" {
  command = plan
  variables {
    address_space = ["not-a-cidr"]
  }
  expect_failures = [var.address_space]
}
