# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# Application Gateway WAF_v2
# -----------------------------------------------------------------------------

resource "azurerm_application_gateway" "this" {
  name                = local.names.app_gateway
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  zones               = var.availability_zones
  http2_enabled       = true
  tags                = var.tags

  firewall_policy_id                = azurerm_web_application_firewall_policy.this.id
  force_firewall_policy_association = true

  sku {
    name = "WAF_v2"
    tier = "WAF_v2"
  }

  autoscale_configuration {
    min_capacity = var.min_capacity
    max_capacity = var.max_capacity
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app_gateway.id]
  }

  ssl_policy {
    policy_type = "Predefined"
    policy_name = var.ssl_policy_name
  }

  gateway_ip_configuration {
    name      = local.agw.gateway_ip_config
    subnet_id = azurerm_subnet.app_gateway.id
  }

  frontend_ip_configuration {
    name                 = local.agw.frontend_ip
    public_ip_address_id = azurerm_public_ip.app_gateway.id
  }

  frontend_port {
    name = local.agw.https_port
    port = 443
  }

  dynamic "frontend_port" {
    for_each = var.enable_http_to_https_redirect ? [1] : []

    content {
      name = local.agw.http_port
      port = 80
    }
  }

  ssl_certificate {
    name                = local.agw.certificate
    key_vault_secret_id = local.tls_certificate_secret_id
  }

  dynamic "trusted_root_certificate" {
    for_each = var.backend_trusted_root_certificate_data == null ? [] : [var.backend_trusted_root_certificate_data]

    content {
      name = local.agw.trusted_root
      data = trusted_root_certificate.value
    }
  }

  backend_address_pool {
    name  = local.agw.backend_pool
    fqdns = [local.apim_gateway_host_name]
  }

  backend_http_settings {
    name                                = local.agw.backend_settings
    port                                = 443
    protocol                            = "Https"
    cookie_based_affinity               = "Disabled"
    pick_host_name_from_backend_address = false
    host_name                           = local.backend_host_name
    request_timeout                     = var.request_timeout_in_seconds
    probe_name                          = local.agw.probe
    trusted_root_certificate_names      = local.trusted_root_names
  }

  # A custom probe is mandatory: API Management answers 404 on "/", so the
  # default probe would mark the backend unhealthy and return 502 to clients.
  probe {
    name                                      = local.agw.probe
    protocol                                  = "Https"
    path                                      = local.apim_health_probe_path
    interval                                  = 30
    timeout                                   = 30
    unhealthy_threshold                       = 3
    pick_host_name_from_backend_http_settings = true
    minimum_servers                           = 0

    match {
      status_code = ["200-399"]
    }
  }

  http_listener {
    name                           = local.agw.https_listener
    frontend_ip_configuration_name = local.agw.frontend_ip
    frontend_port_name             = local.agw.https_port
    protocol                       = "Https"
    ssl_certificate_name           = local.agw.certificate
    host_names                     = [var.frontend_host_name]
    require_sni                    = true
  }

  dynamic "http_listener" {
    for_each = var.enable_http_to_https_redirect ? [1] : []

    content {
      name                           = local.agw.http_listener
      frontend_ip_configuration_name = local.agw.frontend_ip
      frontend_port_name             = local.agw.http_port
      protocol                       = "Http"
      host_names                     = [var.frontend_host_name]
    }
  }

  dynamic "redirect_configuration" {
    for_each = var.enable_http_to_https_redirect ? [1] : []

    content {
      name                 = local.agw.redirect
      redirect_type        = "Permanent"
      target_listener_name = local.agw.https_listener
      include_path         = true
      include_query_string = true
    }
  }

  request_routing_rule {
    name                       = local.agw.https_rule
    rule_type                  = "Basic"
    priority                   = 100
    http_listener_name         = local.agw.https_listener
    backend_address_pool_name  = local.agw.backend_pool
    backend_http_settings_name = local.agw.backend_settings
  }

  dynamic "request_routing_rule" {
    for_each = var.enable_http_to_https_redirect ? [1] : []

    content {
      name                        = local.agw.http_rule
      rule_type                   = "Basic"
      priority                    = 200
      http_listener_name          = local.agw.http_listener
      redirect_configuration_name = local.agw.redirect
    }
  }

  # The backend FQDN must resolve to the private endpoint, and the identity must
  # be able to read the certificate, before the gateway is provisioned.
  depends_on = [
    azurerm_private_endpoint.apim,
    azurerm_private_dns_zone_virtual_network_link.apim,
    azurerm_subnet_network_security_group_association.app_gateway,
    time_sleep.rbac_propagation,
  ]
}
