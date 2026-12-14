// Example parameters for a non-production environment. Replace every value marked "<...>".
using '../main.bicep'

param workloadName = 'contoso-api'
param environmentName = 'dev'
param tags = {
  workload: 'contoso-api'
  environment: 'dev'
}

param network = {
  vnetAddressPrefix: '10.20.0.0/16'
  appGatewaySubnetPrefix: '10.20.0.0/24'
  privateEndpointSubnetPrefix: '10.20.1.0/27'
}

// Existing API Management instance (classic tier, not VNet-injected).
param apimName = 'apim-contoso-dev'
param apimResourceGroupName = 'rg-contoso-apim-dev'
param apimBackendHostName = ''

// Existing Key Vault (Azure RBAC) holding the listener certificate.
param keyVaultName = 'kv-contoso-dev'
param keyVaultResourceGroupName = 'rg-contoso-security-dev'
param tlsCertificateName = 'api-dev-contoso-com'

param frontendHostName = 'api-dev.contoso.com'

// Non-production sizing: scale to zero is not recommended, keep at least 1.
param minCapacity = 1
param maxCapacity = 3

// Detection mode is convenient while tuning exclusions in dev.
param wafMode = 'Detection'

param logAnalyticsWorkspaceId = '/subscriptions/<subscription-id>/resourceGroups/rg-contoso-monitoring/providers/Microsoft.OperationalInsights/workspaces/log-contoso-dev'

param enableDdosIpProtection = false
