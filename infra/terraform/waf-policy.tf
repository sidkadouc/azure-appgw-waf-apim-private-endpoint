# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# WAF policy (associated at gateway level)
# -----------------------------------------------------------------------------

resource "azurerm_web_application_firewall_policy" "this" {
  name                = local.names.waf_policy
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags

  policy_settings {
    enabled                     = true
    mode                        = var.waf_mode
    request_body_check          = true
    request_body_enforcement    = true
    max_request_body_size_in_kb = var.max_request_body_size_in_kb
    file_upload_enforcement     = true
    file_upload_limit_in_mb     = var.file_upload_limit_in_mb
  }

  # Example: block a client IP that exceeds N requests per minute. The negated
  # match on 255.255.255.255/32 matches all traffic (documented pattern).
  dynamic "custom_rules" {
    for_each = var.enable_rate_limit_rule ? [1] : []

    content {
      name                 = "RateLimitPerClientIp"
      priority             = 10
      rule_type            = "RateLimitRule"
      rate_limit_duration  = "OneMin"
      rate_limit_threshold = var.rate_limit_threshold_per_minute
      group_rate_limit_by  = "ClientAddr"
      action               = "Block"
      enabled              = true

      match_conditions {
        match_variables {
          variable_name = "RemoteAddr"
        }
        operator           = "IPMatch"
        negation_condition = true
        match_values       = ["255.255.255.255/32"]
      }
    }
  }

  managed_rules {
    managed_rule_set {
      type    = "Microsoft_DefaultRuleSet"
      version = var.default_rule_set_version
    }

    managed_rule_set {
      type    = "Microsoft_BotManagerRuleSet"
      version = var.bot_manager_rule_set_version
    }

    # Add targeted exclusions only after reviewing AGWFirewallLogs, for example:
    #
    # exclusion {
    #   match_variable          = "RequestHeaderNames"
    #   selector_match_operator = "Equals"
    #   selector                = "x-example-token"
    #
    #   excluded_rule_set {
    #     type    = "Microsoft_DefaultRuleSet"
    #     version = var.default_rule_set_version
    #     rule_group {
    #       rule_group_name = "SQLI"
    #       excluded_rules  = ["942100"]
    #     }
    #   }
    # }
  }
}
