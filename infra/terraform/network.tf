# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# Network security groups
# -----------------------------------------------------------------------------

# Required rules for Application Gateway v2 (non network-isolated deployment):
# https://learn.microsoft.com/azure/application-gateway/configuration-infrastructure#network-security-groups
resource "azurerm_network_security_group" "app_gateway" {
  name                = local.names.app_gateway_nsg
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags

  security_rule {
    name                       = "AllowGatewayManagerInbound"
    description                = "Application Gateway v2 infrastructure ports (backend health, control plane)."
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = "GatewayManager"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "65200-65535"
  }

  security_rule {
    name                       = "AllowAzureLoadBalancerInbound"
    description                = "Azure Load Balancer probes. Must not be overridden by a deny rule."
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_address_prefix      = "AzureLoadBalancer"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }

  security_rule {
    name                       = "AllowClientListenerInbound"
    description                = "Client traffic to the Application Gateway listeners."
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = var.allowed_client_source_address_prefix
    source_port_range          = "*"
    destination_address_prefix = var.network.app_gateway_subnet_prefix
    destination_port_ranges    = local.app_gateway_listener_ports
  }
}

# Only the Application Gateway subnet may reach the private endpoint, on 443.
# Effective because private_endpoint_network_policies is Enabled on the subnet.
resource "azurerm_network_security_group" "private_endpoint" {
  name                = local.names.private_endpoint_nsg
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags

  security_rule {
    name                       = "AllowAppGatewayToApimHttps"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = var.network.app_gateway_subnet_prefix
    source_port_range          = "*"
    destination_address_prefix = var.network.private_endpoint_subnet_prefix
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "DenyAllOtherInbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

# -----------------------------------------------------------------------------
# Virtual network and subnets
# -----------------------------------------------------------------------------

resource "azurerm_virtual_network" "this" {
  name                = local.names.vnet
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  address_space       = [var.network.vnet_address_prefix]
  tags                = var.tags
}

resource "azurerm_subnet" "app_gateway" {
  name                            = local.names.app_gateway_subnet
  resource_group_name             = data.azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [var.network.app_gateway_subnet_prefix]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "private_endpoint" {
  name                              = local.names.private_endpoint_subnet
  resource_group_name               = data.azurerm_resource_group.this.name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [var.network.private_endpoint_subnet_prefix]
  private_endpoint_network_policies = "Enabled"
  default_outbound_access_enabled   = false
}

resource "azurerm_subnet_network_security_group_association" "app_gateway" {
  subnet_id                 = azurerm_subnet.app_gateway.id
  network_security_group_id = azurerm_network_security_group.app_gateway.id
}

resource "azurerm_subnet_network_security_group_association" "private_endpoint" {
  subnet_id                 = azurerm_subnet.private_endpoint.id
  network_security_group_id = azurerm_network_security_group.private_endpoint.id
}

# -----------------------------------------------------------------------------
# Public IP (Standard, static, zone-redundant)
# -----------------------------------------------------------------------------

resource "azurerm_public_ip" "app_gateway" {
  name                 = local.names.public_ip
  location             = var.location
  resource_group_name  = data.azurerm_resource_group.this.name
  sku                  = "Standard"
  sku_tier             = "Regional"
  allocation_method    = "Static"
  zones                = var.availability_zones
  ddos_protection_mode = var.enable_ddos_ip_protection ? "Enabled" : "VirtualNetworkInherited"
  tags                 = var.tags
}
