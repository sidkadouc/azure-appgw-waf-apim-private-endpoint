// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

// Grants a role on an existing Key Vault (deployed at the Key Vault resource group scope).

targetScope = 'resourceGroup'

@description('Name of the existing Key Vault.')
param keyVaultName string

@description('Object (principal) ID of the managed identity receiving the role.')
param principalId string

@description('Built-in role definition GUID, for example Key Vault Secrets User.')
param roleDefinitionId string

resource keyVault 'Microsoft.KeyVault/vaults@2026-05-15' existing = {
  name: keyVaultName
}

resource roleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, principalId, roleDefinitionId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}

@description('Resource ID of the role assignment.')
output roleAssignmentId string = roleAssignment.id
