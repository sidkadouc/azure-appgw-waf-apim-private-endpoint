# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# General
# -----------------------------------------------------------------------------

variable "subscription_id" {
  description = "Subscription ID of the deployment. Leave null to use the ARM_SUBSCRIPTION_ID environment variable."
  type        = string
  default     = null
  sensitive   = true
}

variable "resource_group_name" {
  description = "Existing resource group that receives the resources created by this configuration."
  type        = string
}

variable "location" {
  description = "Azure region for all resources, for example westeurope or francecentral."
  type        = string
}

variable "workload_name" {
  description = "Short workload name used to build resource names, for example contoso-api."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,22}[a-z0-9]$", var.workload_name))
    error_message = "workload_name must be 3-24 lowercase alphanumeric characters or hyphens."
  }
}

variable "environment_name" {
  description = "Environment name used to build resource names."
  type        = string

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment_name)
    error_message = "environment_name must be one of: dev, test, prod."
  }
}

variable "tags" {
  description = "Tags applied to every resource created by this configuration."
  type        = map(string)
  default     = {}
}

# -----------------------------------------------------------------------------
# Networking
# -----------------------------------------------------------------------------

variable "network" {
  description = "Address plan: VNet space, dedicated Application Gateway subnet (/24 recommended) and private endpoint subnet."
  type = object({
    vnet_address_prefix            = string
    app_gateway_subnet_prefix      = string
    private_endpoint_subnet_prefix = string
  })
  default = {
    vnet_address_prefix            = "10.20.0.0/16"
    app_gateway_subnet_prefix      = "10.20.0.0/24"
    private_endpoint_subnet_prefix = "10.20.1.0/27"
  }

  validation {
    condition = alltrue([
      can(cidrhost(var.network.vnet_address_prefix, 0)),
      can(cidrhost(var.network.app_gateway_subnet_prefix, 0)),
      can(cidrhost(var.network.private_endpoint_subnet_prefix, 0)),
    ])
    error_message = "All network prefixes must be valid CIDR blocks."
  }
}

variable "allowed_client_source_address_prefix" {
  description = "Source allowed to reach the Application Gateway listeners (service tag or CIDR). Use \"Internet\" for a public API."
  type        = string
  default     = "Internet"
}

variable "private_dns_zone_name" {
  description = "Private DNS zone name for the API Management gateway private endpoint. Change only for sovereign clouds."
  type        = string
  default     = "privatelink.azure-api.net"
}

variable "existing_private_dns_zone_id" {
  description = "Resource ID of an existing privatelink.azure-api.net zone (for example in a hub). Null creates a zone in the resource group and links it to the VNet."
  type        = string
  default     = null
}

variable "availability_zones" {
  description = "Availability zones for the Application Gateway and its public IP. Use [] in regions without zones."
  type        = list(string)
  default     = ["1", "2", "3"]
}

variable "enable_ddos_ip_protection" {
  description = "Enable Azure DDoS IP Protection on the Application Gateway public IP (billed per protected IP)."
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# Existing API Management instance
# -----------------------------------------------------------------------------

variable "apim_name" {
  description = "Name of the existing API Management instance (classic Developer, Basic, Standard or Premium tier, not VNet-injected)."
  type        = string
}

variable "apim_resource_group_name" {
  description = "Resource group of the existing API Management instance (same subscription)."
  type        = string
}

variable "apim_backend_host_name" {
  description = "Host name sent to API Management (Host header and SNI). Null uses the default gateway host name; set a custom domain already configured on the gateway, for example api.contoso.com."
  type        = string
  default     = null
}

variable "backend_trusted_root_certificate_data" {
  description = "Optional Base64-encoded (DER/CER) public root certificate to validate the API Management gateway certificate when issued by a private PKI."
  type        = string
  default     = null
}

# -----------------------------------------------------------------------------
# TLS certificate (existing Key Vault)
# -----------------------------------------------------------------------------

variable "key_vault_name" {
  description = "Name of the existing Key Vault (Azure RBAC permission model) that stores the listener certificate."
  type        = string
}

variable "key_vault_resource_group_name" {
  description = "Resource group of the existing Key Vault (same subscription)."
  type        = string
}

variable "tls_certificate_name" {
  description = "Name of the Key Vault certificate (or PFX secret) used by the HTTPS listener. Referenced without version for automatic rotation."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-Za-z-]{1,127}$", var.tls_certificate_name))
    error_message = "tls_certificate_name must be a valid Key Vault object name (alphanumerics and hyphens)."
  }
}

variable "assign_key_vault_role" {
  description = "Create the \"Key Vault Secrets User\" role assignment for the gateway identity on the Key Vault."
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# Application Gateway
# -----------------------------------------------------------------------------

variable "frontend_host_name" {
  description = "Public host name served by the HTTPS listener, for example api.contoso.com. Must match the certificate."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,}$", var.frontend_host_name))
    error_message = "frontend_host_name must be a lowercase fully qualified domain name."
  }
}

variable "min_capacity" {
  description = "Minimum autoscale instance count. Use at least 2 in production."
  type        = number
  default     = 2

  validation {
    condition     = var.min_capacity >= 0 && var.min_capacity <= 125
    error_message = "min_capacity must be between 0 and 125."
  }
}

variable "max_capacity" {
  description = "Maximum autoscale instance count."
  type        = number
  default     = 10

  validation {
    condition     = var.max_capacity >= 2 && var.max_capacity <= 125 && var.max_capacity >= var.min_capacity
    error_message = "max_capacity must be between 2 and 125 and greater than or equal to min_capacity."
  }
}

variable "ssl_policy_name" {
  description = "Predefined TLS policy. AppGwSslPolicy20220101S enforces TLS 1.2+ (TLS 1.3 enabled) with strong ciphers only."
  type        = string
  default     = "AppGwSslPolicy20220101S"

  validation {
    condition     = contains(["AppGwSslPolicy20220101S", "AppGwSslPolicy20220101"], var.ssl_policy_name)
    error_message = "ssl_policy_name must be AppGwSslPolicy20220101S or AppGwSslPolicy20220101."
  }
}

variable "enable_http_to_https_redirect" {
  description = "Create an HTTP (80) listener that permanently redirects to HTTPS."
  type        = bool
  default     = true
}

variable "request_timeout_in_seconds" {
  description = "Backend request timeout in seconds."
  type        = number
  default     = 60

  validation {
    condition     = var.request_timeout_in_seconds >= 1 && var.request_timeout_in_seconds <= 86400
    error_message = "request_timeout_in_seconds must be between 1 and 86400."
  }
}

# -----------------------------------------------------------------------------
# WAF policy
# -----------------------------------------------------------------------------

variable "waf_mode" {
  description = "WAF mode. Prevention blocks matching requests; Detection only logs them (use it for tuning)."
  type        = string
  default     = "Prevention"

  validation {
    condition     = contains(["Prevention", "Detection"], var.waf_mode)
    error_message = "waf_mode must be Prevention or Detection."
  }
}

variable "default_rule_set_version" {
  description = "Microsoft_DefaultRuleSet version."
  type        = string
  default     = "2.2"

  validation {
    condition     = contains(["2.2", "2.1"], var.default_rule_set_version)
    error_message = "default_rule_set_version must be 2.2 or 2.1."
  }
}

variable "bot_manager_rule_set_version" {
  description = "Microsoft_BotManagerRuleSet version."
  type        = string
  default     = "1.1"

  validation {
    condition     = contains(["1.1", "1.0"], var.bot_manager_rule_set_version)
    error_message = "bot_manager_rule_set_version must be 1.1 or 1.0."
  }
}

variable "max_request_body_size_in_kb" {
  description = "Maximum request body size (KB) enforced by the WAF. The inspection limit keeps its platform default (128 KB)."
  type        = number
  default     = 128

  validation {
    condition     = var.max_request_body_size_in_kb >= 8 && var.max_request_body_size_in_kb <= 2000
    error_message = "max_request_body_size_in_kb must be between 8 and 2000."
  }
}

variable "file_upload_limit_in_mb" {
  description = "Maximum file upload size (MB) enforced by the WAF."
  type        = number
  default     = 100

  validation {
    condition     = var.file_upload_limit_in_mb >= 1 && var.file_upload_limit_in_mb <= 4000
    error_message = "file_upload_limit_in_mb must be between 1 and 4000."
  }
}

variable "enable_rate_limit_rule" {
  description = "Enable the example rate-limit custom rule (per client IP, per minute)."
  type        = bool
  default     = true
}

variable "rate_limit_threshold_per_minute" {
  description = "Requests per minute allowed per client IP before the rate-limit rule blocks."
  type        = number
  default     = 1000

  validation {
    condition     = var.rate_limit_threshold_per_minute >= 1
    error_message = "rate_limit_threshold_per_minute must be at least 1."
  }
}

# -----------------------------------------------------------------------------
# Monitoring
# -----------------------------------------------------------------------------

variable "log_analytics_workspace_id" {
  description = "Resource ID of the existing Log Analytics workspace receiving Application Gateway logs and metrics."
  type        = string

  validation {
    condition     = can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.OperationalInsights/workspaces/[^/]+$", var.log_analytics_workspace_id))
    error_message = "log_analytics_workspace_id must be a Log Analytics workspace resource ID."
  }
}
