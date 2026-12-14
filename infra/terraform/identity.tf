# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

# -----------------------------------------------------------------------------
# User-assigned identity used by Application Gateway to read the certificate
# -----------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "app_gateway" {
  name                = local.names.identity
  location            = var.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_role_assignment" "key_vault_secrets_user" {
  count = var.assign_key_vault_role ? 1 : 0

  scope                = data.azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app_gateway.principal_id
  principal_type       = "ServicePrincipal"
}

# Azure RBAC is eventually consistent: give the role assignment time to propagate
# before Application Gateway tries to read the certificate from Key Vault.
resource "time_sleep" "rbac_propagation" {
  count = var.assign_key_vault_role ? 1 : 0

  create_duration = "60s"

  depends_on = [azurerm_role_assignment.key_vault_secrets_user]
}
