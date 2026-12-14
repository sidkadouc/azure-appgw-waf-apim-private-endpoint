// Example parameters for production. Replace every value marked "<...>".
using '../main.bicep'

param workloadName = 'contoso-api'
param environmentName = 'prod'
param tags = {
  workload: 'contoso-api'
  environment: 'prod'
}

param network = {
  vnetAddressPrefix: '10.30.0.0/16'
  appGatewaySubnetPrefix: '10.30.0.0/24'
  privateEndpointSubnetPrefix: '10.30.1.0/27'
}

// Existing API Management instance (classic tier, not VNet-injected).
param apimName = 'apim-contoso-prod'
param apimResourceGroupName = 'rg-contoso-apim-prod'

// Custom domain already configured on the API Management gateway (Host header + SNI).
param apimBackendHostName = 'api.contoso.com'

// Existing Key Vault (Azure RBAC) holding the listener certificate.
param keyVaultName = 'kv-contoso-prod'
param keyVaultResourceGroupName = 'rg-contoso-security-prod'
param tlsCertificateName = 'api-contoso-com'

param frontendHostName = 'api.contoso.com'

param minCapacity = 2
param maxCapacity = 10

param wafMode = 'Prevention'
param defaultRuleSetVersion = '2.2'
param botManagerRuleSetVersion = '1.1'
param rateLimitThresholdPerMinute = 1000

param logAnalyticsWorkspaceId = '/subscriptions/<subscription-id>/resourceGroups/rg-contoso-monitoring/providers/Microsoft.OperationalInsights/workspaces/log-contoso-prod'

param enableDdosIpProtection = true
