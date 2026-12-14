// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

// -----------------------------------------------------------------------------
// Azure Application Gateway WAF_v2 in front of an EXISTING Azure API Management
// instance (classic tier, not VNet-injected), reached through an inbound
// private endpoint (sub-resource "Gateway").
//
// Deploys, in the target resource group:
//   - VNet with a dedicated Application Gateway subnet and a private endpoint subnet (+ NSGs)
//   - Private DNS zone privatelink.azure-api.net (+ VNet link), unless an existing zone is supplied
//   - Private endpoint to the existing API Management instance (+ DNS zone group)
//   - Zone-redundant Standard public IP (optional DDoS IP Protection)
//   - User-assigned managed identity + "Key Vault Secrets User" on the existing Key Vault
//   - WAF policy (Prevention, DRS + Bot Manager, rate-limit example)
//   - Application Gateway WAF_v2 (autoscale, zones, HTTP/2, TLS policy, HTTPS probe)
//   - Diagnostic settings to an existing Log Analytics workspace
//
// API Management itself is NOT modified. Disabling its public network access is a
// separate, reversible cutover step documented in README.md.
// -----------------------------------------------------------------------------

targetScope = 'resourceGroup'

// ----------------------------------------------------------------------------
// Types
// ----------------------------------------------------------------------------

@description('Address plan for the virtual network created by this deployment.')
type networkConfigType = {
  @description('Address space of the virtual network, for example 10.20.0.0/16.')
  vnetAddressPrefix: string

  @description('Dedicated Application Gateway subnet. /24 is recommended for WAF_v2 autoscaling.')
  appGatewaySubnetPrefix: string

  @description('Subnet hosting the API Management private endpoint, for example a /27.')
  privateEndpointSubnetPrefix: string
}

// ----------------------------------------------------------------------------
// General parameters
// ----------------------------------------------------------------------------

@description('Azure region for all resources created by this deployment. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Short workload name used to build resource names, for example "contoso-api".')
@minLength(3)
@maxLength(24)
param workloadName string

@description('Environment name used to build resource names.')
@allowed([
  'dev'
  'test'
  'prod'
])
param environmentName string

@description('Tags applied to every resource created by this deployment.')
param tags object = {}

// ----------------------------------------------------------------------------
// Networking
// ----------------------------------------------------------------------------

@description('Address plan for the virtual network.')
param network networkConfigType = {
  vnetAddressPrefix: '10.20.0.0/16'
  appGatewaySubnetPrefix: '10.20.0.0/24'
  privateEndpointSubnetPrefix: '10.20.1.0/27'
}

@description('Source allowed to reach the Application Gateway listeners (service tag or CIDR). Use "Internet" for a public API.')
param allowedClientSourceAddressPrefix string = 'Internet'

@description('Private DNS zone name for the API Management gateway private endpoint. Change only for sovereign clouds.')
param privateDnsZoneName string = 'privatelink.azure-api.net'

@description('Resource ID of an existing privatelink.azure-api.net private DNS zone (for example in a hub subscription). Leave empty to create one in this resource group and link it to the VNet.')
param existingPrivateDnsZoneId string = ''

@description('Availability zones for the Application Gateway and its public IP. Use [] in regions without availability zones.')
param availabilityZones array = [
  '1'
  '2'
  '3'
]

@description('Enable Azure DDoS IP Protection on the Application Gateway public IP (billed per protected IP).')
param enableDdosIpProtection bool = false

// ----------------------------------------------------------------------------
// Existing API Management instance
// ----------------------------------------------------------------------------

@description('Name of the existing API Management instance (classic Developer, Basic, Standard or Premium tier, not VNet-injected).')
param apimName string

@description('Resource group of the existing API Management instance (same subscription).')
param apimResourceGroupName string = resourceGroup().name

@description('Host name sent to API Management (Host header and SNI). Leave empty to use the default gateway host name (<apim>.azure-api.net); set it to a custom domain already configured on the API Management gateway, for example api.contoso.com.')
param apimBackendHostName string = ''

@description('Optional Base64-encoded (DER/CER) public root certificate used to validate the API Management gateway certificate when it is issued by a private PKI. Leave empty for publicly trusted certificates.')
param backendTrustedRootCertificateData string = ''

// ----------------------------------------------------------------------------
// TLS certificate (existing Key Vault)
// ----------------------------------------------------------------------------

@description('Name of the existing Key Vault (Azure RBAC permission model) that stores the listener certificate.')
param keyVaultName string

@description('Resource group of the existing Key Vault (same subscription).')
param keyVaultResourceGroupName string = resourceGroup().name

@description('Name of the Key Vault certificate (or PFX secret) used by the HTTPS listener. Referenced without version so that renewals are picked up automatically.')
param tlsCertificateName string

@description('Create the "Key Vault Secrets User" role assignment for the gateway identity on the Key Vault. Set to false if your security team grants it out of band (the deployment identity then does not need role assignment rights).')
param assignKeyVaultRole bool = true

// ----------------------------------------------------------------------------
// Application Gateway
// ----------------------------------------------------------------------------

@description('Public host name served by the HTTPS listener, for example api.contoso.com. Must match the certificate.')
param frontendHostName string

@description('Minimum autoscale instance count. Use at least 2 in production.')
@minValue(0)
@maxValue(125)
param minCapacity int = 2

@description('Maximum autoscale instance count.')
@minValue(2)
@maxValue(125)
param maxCapacity int = 10

@description('Predefined TLS policy. AppGwSslPolicy20220101S enforces TLS 1.2+ (TLS 1.3 enabled) with strong ciphers only.')
@allowed([
  'AppGwSslPolicy20220101S'
  'AppGwSslPolicy20220101'
])
param sslPolicyName string = 'AppGwSslPolicy20220101S'

@description('Create an HTTP (80) listener that permanently redirects to HTTPS.')
param enableHttpToHttpsRedirect bool = true

@description('Backend request timeout in seconds.')
@minValue(1)
@maxValue(86400)
param requestTimeoutInSeconds int = 60

// ----------------------------------------------------------------------------
// WAF policy
// ----------------------------------------------------------------------------

@description('WAF mode. Prevention blocks matching requests; Detection only logs them (use it for tuning).')
@allowed([
  'Prevention'
  'Detection'
])
param wafMode string = 'Prevention'

@description('Microsoft_DefaultRuleSet version.')
@allowed([
  '2.2'
  '2.1'
])
param defaultRuleSetVersion string = '2.2'

@description('Microsoft_BotManagerRuleSet version.')
@allowed([
  '1.1'
  '1.0'
])
param botManagerRuleSetVersion string = '1.1'

@description('Maximum request body size (KB) enforced by the WAF. The inspection limit keeps its platform default (128 KB).')
@minValue(8)
@maxValue(2000)
param maxRequestBodySizeInKb int = 128

@description('Maximum file upload size (MB) enforced by the WAF.')
@minValue(1)
@maxValue(4000)
param fileUploadLimitInMb int = 100

@description('Enable the example rate-limit custom rule (per client IP, per minute).')
param enableRateLimitRule bool = true

@description('Requests per minute allowed per client IP before the rate-limit rule blocks.')
@minValue(1)
param rateLimitThresholdPerMinute int = 1000

// ----------------------------------------------------------------------------
// Monitoring
// ----------------------------------------------------------------------------

@description('Resource ID of the existing Log Analytics workspace receiving Application Gateway logs (access, firewall) and metrics.')
param logAnalyticsWorkspaceId string

// ----------------------------------------------------------------------------
// Variables
// ----------------------------------------------------------------------------

var baseName = '${workloadName}-${environmentName}'

var names = {
  vnet: 'vnet-${baseName}'
  appGatewaySubnet: 'snet-appgw'
  privateEndpointSubnet: 'snet-pe'
  appGatewayNsg: 'nsg-${baseName}-appgw'
  privateEndpointNsg: 'nsg-${baseName}-pe'
  publicIp: 'pip-${baseName}-agw'
  identity: 'id-${baseName}-agw'
  wafPolicy: 'waf-${baseName}'
  appGateway: 'agw-${baseName}'
  privateEndpoint: 'pe-${baseName}-apim'
  privateDnsZone: privateDnsZoneName
}

// Fixed sub-resource names inside the Application Gateway.
var agw = {
  gatewayIpConfig: 'gwipc-default'
  frontendIp: 'fip-public'
  httpsPort: 'port-443'
  httpPort: 'port-80'
  certificate: 'cert-listener'
  trustedRoot: 'root-backend'
  backendPool: 'pool-apim'
  backendSettings: 'bes-apim-https'
  probe: 'probe-apim-status'
  httpsListener: 'lst-https'
  httpListener: 'lst-http'
  redirect: 'redir-http-to-https'
  httpsRule: 'rule-https'
  httpRule: 'rule-http-redirect'
}

// API Management built-in health endpoint: returns 200 without a subscription key.
var apimHealthProbePath = '/status-0123456789abcdef'

var keyVaultSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

var createPrivateDnsZone = empty(existingPrivateDnsZoneId)
var privateDnsZoneId = createPrivateDnsZone ? privateDnsZone.id : existingPrivateDnsZoneId

var logAnalyticsIdSegments = split(logAnalyticsWorkspaceId, '/')

// ----------------------------------------------------------------------------
// Existing resources
// ----------------------------------------------------------------------------

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
  scope: resourceGroup(apimResourceGroupName)
}

resource keyVault 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: keyVaultName
  scope: resourceGroup(keyVaultResourceGroupName)
}

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2026-03-01' existing = {
  name: last(logAnalyticsIdSegments)
  scope: resourceGroup(logAnalyticsIdSegments[2], logAnalyticsIdSegments[4])
}

// Default gateway host name, e.g. apim-contoso.azure-api.net. Resolves to the private
// endpoint IP inside the VNet through the privatelink.azure-api.net zone.
var apimGatewayHostName = replace(apim.properties.gatewayUrl, 'https://', '')
var backendHostName = empty(apimBackendHostName) ? apimGatewayHostName : apimBackendHostName

// Versionless secret identifier: Application Gateway polls Key Vault and rotates automatically.
var tlsCertificateSecretId = '${keyVault.properties.vaultUri}secrets/${tlsCertificateName}'

// ----------------------------------------------------------------------------
// Network security groups
// ----------------------------------------------------------------------------

// Required rules for Application Gateway v2 (non network-isolated deployment):
// https://learn.microsoft.com/azure/application-gateway/configuration-infrastructure#network-security-groups
var appGatewayListenerPorts = enableHttpToHttpsRedirect ? [ '443', '80' ] : [ '443' ]

resource appGatewayNsg 'Microsoft.Network/networkSecurityGroups@2026-05-01' = {
  name: names.appGatewayNsg
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowGatewayManagerInbound'
        properties: {
          description: 'Application Gateway v2 infrastructure ports (backend health, control plane).'
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'GatewayManager'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '65200-65535'
        }
      }
      {
        name: 'AllowAzureLoadBalancerInbound'
        properties: {
          description: 'Azure Load Balancer probes. Must not be overridden by a deny rule.'
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'AllowClientListenerInbound'
        properties: {
          description: 'Client traffic to the Application Gateway listeners.'
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: allowedClientSourceAddressPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: network.appGatewaySubnetPrefix
          destinationPortRanges: appGatewayListenerPorts
        }
      }
    ]
  }
}

// Only the Application Gateway subnet may reach the private endpoint, on 443.
// Effective because privateEndpointNetworkPolicies is Enabled on the subnet.
resource privateEndpointNsg 'Microsoft.Network/networkSecurityGroups@2026-05-01' = {
  name: names.privateEndpointNsg
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowAppGatewayToApimHttps'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: network.appGatewaySubnetPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: network.privateEndpointSubnetPrefix
          destinationPortRange: '443'
        }
      }
      {
        name: 'DenyAllOtherInbound'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// ----------------------------------------------------------------------------
// Virtual network
// ----------------------------------------------------------------------------

resource vnet 'Microsoft.Network/virtualNetworks@2026-05-01' = {
  name: names.vnet
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        network.vnetAddressPrefix
      ]
    }
    subnets: [
      {
        name: names.appGatewaySubnet
        properties: {
          addressPrefix: network.appGatewaySubnetPrefix
          networkSecurityGroup: {
            id: appGatewayNsg.id
          }
          defaultOutboundAccess: false
        }
      }
      {
        name: names.privateEndpointSubnet
        properties: {
          addressPrefix: network.privateEndpointSubnetPrefix
          networkSecurityGroup: {
            id: privateEndpointNsg.id
          }
          privateEndpointNetworkPolicies: 'Enabled'
          defaultOutboundAccess: false
        }
      }
    ]
  }
}

resource appGatewaySubnet 'Microsoft.Network/virtualNetworks/subnets@2026-05-01' existing = {
  parent: vnet
  name: names.appGatewaySubnet
}

resource privateEndpointSubnet 'Microsoft.Network/virtualNetworks/subnets@2026-05-01' existing = {
  parent: vnet
  name: names.privateEndpointSubnet
}

// ----------------------------------------------------------------------------
// Private DNS + private endpoint to API Management
// ----------------------------------------------------------------------------

resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createPrivateDnsZone) {
  name: names.privateDnsZone
  location: 'global'
  tags: tags
}

resource privateDnsZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = if (createPrivateDnsZone) {
  parent: privateDnsZone
  name: 'link-${names.vnet}'
  location: 'global'
  tags: tags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnet.id
    }
  }
}

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2026-05-01' = {
  name: names.privateEndpoint
  location: location
  tags: tags
  properties: {
    subnet: {
      id: privateEndpointSubnet.id
    }
    customNetworkInterfaceName: 'nic-${names.privateEndpoint}'
    privateLinkServiceConnections: [
      {
        name: 'apim-gateway'
        properties: {
          privateLinkServiceId: apim.id
          groupIds: [
            'Gateway'
          ]
        }
      }
    ]
  }
}

// NIC created by the private endpoint (named through customNetworkInterfaceName).
resource privateEndpointNic 'Microsoft.Network/networkInterfaces@2026-05-01' existing = {
  name: 'nic-${names.privateEndpoint}'
  dependsOn: [
    privateEndpoint
  ]
}

resource privateEndpointDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2026-05-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'privatelink-azure-api-net'
        properties: {
          privateDnsZoneId: privateDnsZoneId
        }
      }
    ]
  }
}

// ----------------------------------------------------------------------------
// Public IP
// ----------------------------------------------------------------------------

resource publicIp 'Microsoft.Network/publicIPAddresses@2026-05-01' = {
  name: names.publicIp
  location: location
  tags: tags
  zones: availabilityZones
  sku: {
    name: 'Standard'
    tier: 'Regional'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
    ddosSettings: {
      protectionMode: enableDdosIpProtection ? 'Enabled' : 'VirtualNetworkInherited'
    }
  }
}

// ----------------------------------------------------------------------------
// Identity and Key Vault access
// ----------------------------------------------------------------------------

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: names.identity
  location: location
  tags: tags
}

module keyVaultRoleAssignment 'modules/key-vault-role-assignment.bicep' = if (assignKeyVaultRole) {
  name: 'kv-secrets-user-${uniqueString(identity.id)}'
  scope: resourceGroup(keyVaultResourceGroupName)
  params: {
    keyVaultName: keyVaultName
    principalId: identity.properties.principalId
    roleDefinitionId: keyVaultSecretsUserRoleId
  }
}

// ----------------------------------------------------------------------------
// WAF policy
// ----------------------------------------------------------------------------

// Example: block a client IP that exceeds N requests per minute. The negated
// match on 255.255.255.255/32 matches all traffic (documented pattern).
var rateLimitRule = {
  name: 'RateLimitPerClientIp'
  priority: 10
  ruleType: 'RateLimitRule'
  rateLimitDuration: 'OneMin'
  rateLimitThreshold: rateLimitThresholdPerMinute
  groupByUserSession: [
    {
      groupByVariables: [
        {
          variableName: 'ClientAddr'
        }
      ]
    }
  ]
  matchConditions: [
    {
      matchVariables: [
        {
          variableName: 'RemoteAddr'
        }
      ]
      operator: 'IPMatch'
      negationConditon: true
      matchValues: [
        '255.255.255.255/32'
      ]
    }
  ]
  action: 'Block'
  state: 'Enabled'
}

resource wafPolicy 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2026-05-01' = {
  name: names.wafPolicy
  location: location
  tags: tags
  properties: {
    policySettings: {
      state: 'Enabled'
      mode: wafMode
      requestBodyCheck: true
      requestBodyEnforcement: true
      maxRequestBodySizeInKb: maxRequestBodySizeInKb
      fileUploadEnforcement: true
      fileUploadLimitInMb: fileUploadLimitInMb
    }
    customRules: enableRateLimitRule ? [
      rateLimitRule
    ] : []
    managedRules: {
      managedRuleSets: [
        {
          ruleSetType: 'Microsoft_DefaultRuleSet'
          ruleSetVersion: defaultRuleSetVersion
        }
        {
          ruleSetType: 'Microsoft_BotManagerRuleSet'
          ruleSetVersion: botManagerRuleSetVersion
        }
      ]
      // Add targeted exclusions only after reviewing AGWFirewallLogs, for example:
      // {
      //   matchVariable: 'RequestHeaderNames'
      //   selectorMatchOperator: 'Equals'
      //   selector: 'x-example-token'
      //   exclusionManagedRuleSets: [
      //     {
      //       ruleSetType: 'Microsoft_DefaultRuleSet'
      //       ruleSetVersion: defaultRuleSetVersion
      //       ruleGroups: [
      //         {
      //           ruleGroupName: 'SQLI'
      //           rules: [ { ruleId: '942100' } ]
      //         }
      //       ]
      //     }
      //   ]
      // }
      exclusions: []
    }
  }
}

// ----------------------------------------------------------------------------
// Application Gateway WAF_v2
// ----------------------------------------------------------------------------

var frontendPorts = concat(
  [
    {
      name: agw.httpsPort
      properties: {
        port: 443
      }
    }
  ],
  enableHttpToHttpsRedirect ? [
    {
      name: agw.httpPort
      properties: {
        port: 80
      }
    }
  ] : []
)

var trustedRootCertificates = empty(backendTrustedRootCertificateData) ? [] : [
  {
    name: agw.trustedRoot
    properties: {
      data: backendTrustedRootCertificateData
    }
  }
]

var backendTrustedRootReferences = empty(backendTrustedRootCertificateData) ? [] : [
  {
    id: resourceId('Microsoft.Network/applicationGateways/trustedRootCertificates', names.appGateway, agw.trustedRoot)
  }
]

var httpsListener = {
  name: agw.httpsListener
  properties: {
    frontendIPConfiguration: {
      id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', names.appGateway, agw.frontendIp)
    }
    frontendPort: {
      id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', names.appGateway, agw.httpsPort)
    }
    protocol: 'Https'
    sslCertificate: {
      id: resourceId('Microsoft.Network/applicationGateways/sslCertificates', names.appGateway, agw.certificate)
    }
    hostNames: [
      frontendHostName
    ]
    requireServerNameIndication: true
  }
}

var httpListener = {
  name: agw.httpListener
  properties: {
    frontendIPConfiguration: {
      id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', names.appGateway, agw.frontendIp)
    }
    frontendPort: {
      id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', names.appGateway, agw.httpPort)
    }
    protocol: 'Http'
    hostNames: [
      frontendHostName
    ]
  }
}

var httpsRule = {
  name: agw.httpsRule
  properties: {
    ruleType: 'Basic'
    priority: 100
    httpListener: {
      id: resourceId('Microsoft.Network/applicationGateways/httpListeners', names.appGateway, agw.httpsListener)
    }
    backendAddressPool: {
      id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', names.appGateway, agw.backendPool)
    }
    backendHttpSettings: {
      id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', names.appGateway, agw.backendSettings)
    }
  }
}

var httpRedirectRule = {
  name: agw.httpRule
  properties: {
    ruleType: 'Basic'
    priority: 200
    httpListener: {
      id: resourceId('Microsoft.Network/applicationGateways/httpListeners', names.appGateway, agw.httpListener)
    }
    redirectConfiguration: {
      id: resourceId('Microsoft.Network/applicationGateways/redirectConfigurations', names.appGateway, agw.redirect)
    }
  }
}

var redirectConfiguration = {
  name: agw.redirect
  properties: {
    redirectType: 'Permanent'
    targetListener: {
      id: resourceId('Microsoft.Network/applicationGateways/httpListeners', names.appGateway, agw.httpsListener)
    }
    includePath: true
    includeQueryString: true
  }
}

resource appGateway 'Microsoft.Network/applicationGateways@2026-05-01' = {
  name: names.appGateway
  location: location
  tags: tags
  zones: availabilityZones
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identity.id}': {}
    }
  }
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
    }
    autoscaleConfiguration: {
      minCapacity: minCapacity
      maxCapacity: maxCapacity
    }
    enableHttp2: true
    firewallPolicy: {
      id: wafPolicy.id
    }
    forceFirewallPolicyAssociation: true
    sslPolicy: {
      policyType: 'Predefined'
      policyName: sslPolicyName
    }
    gatewayIPConfigurations: [
      {
        name: agw.gatewayIpConfig
        properties: {
          subnet: {
            id: appGatewaySubnet.id
          }
        }
      }
    ]
    frontendIPConfigurations: [
      {
        name: agw.frontendIp
        properties: {
          publicIPAddress: {
            id: publicIp.id
          }
        }
      }
    ]
    frontendPorts: frontendPorts
    sslCertificates: [
      {
        name: agw.certificate
        properties: {
          keyVaultSecretId: tlsCertificateSecretId
        }
      }
    ]
    trustedRootCertificates: trustedRootCertificates
    backendAddressPools: [
      {
        name: agw.backendPool
        properties: {
          backendAddresses: [
            {
              fqdn: apimGatewayHostName
            }
          ]
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: agw.backendSettings
        properties: {
          port: 443
          protocol: 'Https'
          cookieBasedAffinity: 'Disabled'
          pickHostNameFromBackendAddress: false
          hostName: backendHostName
          requestTimeout: requestTimeoutInSeconds
          probe: {
            id: resourceId('Microsoft.Network/applicationGateways/probes', names.appGateway, agw.probe)
          }
          trustedRootCertificates: backendTrustedRootReferences
        }
      }
    ]
    // A custom probe is mandatory: API Management answers 404 on "/", so the
    // default probe would mark the backend unhealthy and return 502 to clients.
    probes: [
      {
        name: agw.probe
        properties: {
          protocol: 'Https'
          path: apimHealthProbePath
          interval: 30
          timeout: 30
          unhealthyThreshold: 3
          pickHostNameFromBackendHttpSettings: true
          minServers: 0
          match: {
            statusCodes: [
              '200-399'
            ]
          }
        }
      }
    ]
    httpListeners: enableHttpToHttpsRedirect ? [
      httpsListener
      httpListener
    ] : [
      httpsListener
    ]
    redirectConfigurations: enableHttpToHttpsRedirect ? [
      redirectConfiguration
    ] : []
    requestRoutingRules: enableHttpToHttpsRedirect ? [
      httpsRule
      httpRedirectRule
    ] : [
      httpsRule
    ]
  }
  dependsOn: [
    // The backend FQDN must resolve to the private endpoint, and the identity
    // must be able to read the certificate, before the gateway is provisioned.
    privateEndpointDnsZoneGroup
    privateDnsZoneLink
    keyVaultRoleAssignment
  ]
}

// ----------------------------------------------------------------------------
// Diagnostics (access + firewall logs, metrics) to Log Analytics
// ----------------------------------------------------------------------------

resource appGatewayDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${names.appGateway}'
  scope: appGateway
  properties: {
    workspaceId: logAnalytics.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      {
        categoryGroup: 'allLogs'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

// ----------------------------------------------------------------------------
// Outputs (no secrets)
// ----------------------------------------------------------------------------

@description('Resource ID of the Application Gateway.')
output appGatewayId string = appGateway.id

@description('Public IP address of the Application Gateway. Point the public DNS record of the API host name here at cutover.')
output appGatewayPublicIpAddress string = publicIp.properties.ipAddress

@description('Resource ID of the WAF policy.')
output wafPolicyId string = wafPolicy.id

@description('Resource ID of the API Management private endpoint.')
output privateEndpointId string = privateEndpoint.id

@description('Private IP address of the API Management private endpoint.')
output privateEndpointIpAddress string = privateEndpointNic.properties.ipConfigurations[0].properties.privateIPAddress

@description('Default API Management gateway host name used as backend FQDN.')
output apimGatewayHostName string = apimGatewayHostName

@description('Principal ID of the Application Gateway user-assigned identity.')
output appGatewayIdentityPrincipalId string = identity.properties.principalId
