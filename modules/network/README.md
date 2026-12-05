# Virtual network module

Creates a virtual network, subnets, and one network security group per subnet.
Each subnet accepts its own security rules. The map keys `bastion` and
`private-endpoints` have special handling for Azure Bastion's subnet name and
private endpoint network policies.

```hcl
module "network" {
  source              = "../../modules/network"
  name                = "example-dev"
  location            = "eastus"
  resource_group_name = "rg-example-dev-eastus-001"
  address_space       = ["10.10.0.0/16"]
  tags                = { Environment = "dev", ManagedBy = "Terraform" }

  subnets = {
    workload = {
      address_prefixes = ["10.10.1.0/24"]
      security_rules   = []
    }
  }
}
```

Set `name`, `location`, `resource_group_name`, `address_space`, `subnets` and
`tags` for each environment. Security rules accept a name, priority, direction,
access and protocol, with optional source and destination ports and address
prefixes. Omitted ports and prefixes default to `*`; specify narrower values
when access is required.

Outputs are `vnet_id`, `subnet_ids`, `subnet_cidrs` and `nsg_ids`, so other
modules can attach resources without duplicating network identifiers.

Run module tests with `terraform -chdir=modules/network init -backend=false`
followed by `terraform -chdir=modules/network test`. The tests use a mocked
provider and do not create Azure resources.
