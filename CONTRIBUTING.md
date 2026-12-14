# Contributing

This project welcomes contributions and suggestions. Most contributions require you to agree to a
Contributor License Agreement (CLA) declaring that you have the right to, and actually do, grant us
the rights to use your contribution. For details, visit https://cla.opensource.microsoft.com.

When you submit a pull request, a CLA bot will automatically determine whether you need to provide
a CLA and decorate the PR appropriately (e.g., status check, comment). Simply follow the instructions
provided by the bot. You will only need to do this once across all repos using our CLA.

This project has adopted the [Microsoft Open Source Code of Conduct](https://opensource.microsoft.com/codeofconduct/).
For more information see the [Code of Conduct FAQ](https://opensource.microsoft.com/codeofconduct/faq/) or
contact [opencode@microsoft.com](mailto:opencode@microsoft.com) with any additional questions or comments.

## Guidelines for this repository

- Keep the Bicep and Terraform implementations functionally equivalent: same resources, same
  parameters (camelCase in Bicep, snake_case in Terraform), same defaults.
- Use the latest stable (non-preview) API versions and the current `azurerm` major version.
  Document any exception in the code and in the README.
- Never commit secrets, certificates (`*.pfx`, `*.pem`), state files, `*.tfvars` files, tenant or
  subscription identifiers.
- Before opening a pull request, run locally:

  ```bash
  az bicep build --file infra/bicep/main.bicep
  az bicep lint --file infra/bicep/main.bicep
  terraform -chdir=infra/terraform fmt -check -recursive
  terraform -chdir=infra/terraform init -backend=false
  terraform -chdir=infra/terraform validate
  ```
