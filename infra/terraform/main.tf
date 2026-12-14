# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# Azure Application Gateway WAF_v2 in front of an EXISTING Azure API Management
# instance (classic tier, not VNet-injected), reached through an inbound private
# endpoint (sub-resource "Gateway"). Equivalent to infra/bicep/main.bicep.
#
# API Management itself is NOT managed by this configuration. Disabling its
# public network access is a separate, reversible cutover step (see README.md).
# -----------------------------------------------------------------------------

locals {
  base_name = "${var.workload_name}-${var.environment_name}"

  names = {
    vnet                    = "vnet-${local.base_name}"
    app_gateway_subnet      = "snet-appgw"
    private_endpoint_subnet = "snet-pe"
    app_gateway_nsg         = "nsg-${local.base_name}-appgw"
    private_endpoint_nsg    = "nsg-${local.base_name}-pe"
    public_ip               = "pip-${local.base_name}-agw"
    identity                = "id-${local.base_name}-agw"
    waf_policy              = "waf-${local.base_name}"
    app_gateway             = "agw-${local.base_name}"
    private_endpoint        = "pe-${local.base_name}-apim"
  }

  # Fixed sub-resource names inside the Application Gateway.
  agw = {
    gateway_ip_config = "gwipc-default"
    frontend_ip       = "fip-public"
    https_port        = "port-443"
    http_port         = "port-80"
    certificate       = "cert-listener"
    trusted_root      = "root-backend"
    backend_pool      = "pool-apim"
    backend_settings  = "bes-apim-https"
    probe             = "probe-apim-status"
    https_listener    = "lst-https"
    http_listener     = "lst-http"
    redirect          = "redir-http-to-https"
    https_rule        = "rule-https"
    http_rule         = "rule-http-redirect"
  }

  # API Management built-in health endpoint: returns 200 without a subscription key.
  apim_health_probe_path = "/status-0123456789abcdef"

  # Default gateway host name, e.g. apim-contoso.azure-api.net. Resolves to the private
  # endpoint IP inside the VNet through the privatelink.azure-api.net zone.
  apim_gateway_host_name = trimsuffix(trimprefix(data.azurerm_api_management.this.gateway_url, "https://"), "/")
  backend_host_name      = coalesce(var.apim_backend_host_name, local.apim_gateway_host_name)

  # Versionless secret identifier: Application Gateway polls Key Vault and rotates automatically.
  tls_certificate_secret_id = "${data.azurerm_key_vault.this.vault_uri}secrets/${var.tls_certificate_name}"

  create_private_dns_zone = var.existing_private_dns_zone_id == null
  private_dns_zone_id     = local.create_private_dns_zone ? azurerm_private_dns_zone.apim[0].id : var.existing_private_dns_zone_id

  app_gateway_listener_ports = var.enable_http_to_https_redirect ? ["443", "80"] : ["443"]
  trusted_root_names         = var.backend_trusted_root_certificate_data == null ? [] : [local.agw.trusted_root]
}

# -----------------------------------------------------------------------------
# Existing resources (read-only)
# -----------------------------------------------------------------------------

data "azurerm_resource_group" "this" {
  name = var.resource_group_name
}

data "azurerm_api_management" "this" {
  name                = var.apim_name
  resource_group_name = var.apim_resource_group_name
}

data "azurerm_key_vault" "this" {
  name                = var.key_vault_name
  resource_group_name = var.key_vault_resource_group_name
}
