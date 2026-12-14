# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# Diagnostics (access + firewall logs, metrics) to Log Analytics.
# WAF events are emitted by the Application Gateway (AGWFirewallLogs table).
# -----------------------------------------------------------------------------

resource "azurerm_monitor_diagnostic_setting" "app_gateway" {
  name                           = "diag-${local.names.app_gateway}"
  target_resource_id             = azurerm_application_gateway.this.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category_group = "allLogs"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}
