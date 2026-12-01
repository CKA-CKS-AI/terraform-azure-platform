output "vnet_id" { value = azurerm_virtual_network.this.id }
output "subnet_ids" { value = { for name, subnet in azurerm_subnet.this : name => subnet.id } }
output "subnet_cidrs" { value = { for name, subnet in var.subnets : name => subnet.address_prefixes } }
output "nsg_ids" { value = { for name, nsg in azurerm_network_security_group.this : name => nsg.id } }
