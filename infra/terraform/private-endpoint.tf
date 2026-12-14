# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# Private DNS + inbound private endpoint to the existing API Management instance
# -----------------------------------------------------------------------------

resource "azurerm_private_dns_zone" "apim" {
  count = local.create_private_dns_zone ? 1 : 0

  name                = var.private_dns_zone_name
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "apim" {
  count = local.create_private_dns_zone ? 1 : 0

  name                 = "link-${local.names.vnet}"
  private_dns_zone_id  = azurerm_private_dns_zone.apim[0].id
  virtual_network_id   = azurerm_virtual_network.this.id
  registration_enabled = false
  tags                 = var.tags
}

resource "azurerm_private_endpoint" "apim" {
  name                          = local.names.private_endpoint
  location                      = var.location
  resource_group_name           = data.azurerm_resource_group.this.name
  subnet_id                     = azurerm_subnet.private_endpoint.id
  custom_network_interface_name = "nic-${local.names.private_endpoint}"
  tags                          = var.tags

  private_service_connection {
    name                           = "apim-gateway"
    private_connection_resource_id = data.azurerm_api_management.this.id
    subresource_names              = ["Gateway"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [local.private_dns_zone_id]
  }

  depends_on = [
    azurerm_subnet_network_security_group_association.private_endpoint,
  ]
}
