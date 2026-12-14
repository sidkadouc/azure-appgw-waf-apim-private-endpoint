# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.13"
    }
  }

  # Remote state is strongly recommended. Uncomment and adapt, or pass the values
  # with `terraform init -backend-config=<file>`. Entra ID authentication is used,
  # so no storage account key is needed.
  #
  # backend "azurerm" {
  #   resource_group_name  = "rg-contoso-tfstate"
  #   storage_account_name = "stcontosotfstate"
  #   container_name       = "tfstate"
  #   key                  = "appgw-waf-apim/prod.tfstate"
  #   use_azuread_auth     = true
  # }
}

provider "azurerm" {
  # Required since azurerm 4.0. Can also be supplied with ARM_SUBSCRIPTION_ID.
  subscription_id = var.subscription_id

  # azurerm 5.x registers no resource providers by default. Register
  # Microsoft.Network, Microsoft.ManagedIdentity, Microsoft.Insights and
  # Microsoft.KeyVault once per subscription (see README), or uncomment:
  # resource_providers_to_register = ["Microsoft.Network", "Microsoft.ManagedIdentity", "Microsoft.Insights"]

  features {}
}
