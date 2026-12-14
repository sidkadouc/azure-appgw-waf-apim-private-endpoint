# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

output "app_gateway_id" {
  description = "Resource ID of the Application Gateway."
  value       = azurerm_application_gateway.this.id
}

output "app_gateway_public_ip_address" {
  description = "Public IP address of the Application Gateway. Point the public DNS record of the API host name here at cutover."
  value       = azurerm_public_ip.app_gateway.ip_address
}

output "waf_policy_id" {
  description = "Resource ID of the WAF policy."
  value       = azurerm_web_application_firewall_policy.this.id
}

output "private_endpoint_id" {
  description = "Resource ID of the API Management private endpoint."
  value       = azurerm_private_endpoint.apim.id
}

output "private_endpoint_ip_address" {
  description = "Private IP address of the API Management private endpoint."
  value       = azurerm_private_endpoint.apim.private_service_connection[0].private_ip_address
}

output "apim_gateway_host_name" {
  description = "Default API Management gateway host name used as backend FQDN."
  value       = local.apim_gateway_host_name
}

output "app_gateway_identity_principal_id" {
  description = "Principal ID of the Application Gateway user-assigned identity."
  value       = azurerm_user_assigned_identity.app_gateway.principal_id
}
