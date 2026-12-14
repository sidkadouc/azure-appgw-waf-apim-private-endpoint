# Azure Application Gateway WAF in front of an existing API Management through a private endpoint

[Version française](README.fr.md)

Infrastructure as code (Bicep **and** Terraform, functionally equivalent) that puts an
**Azure Application Gateway WAF_v2** in front of an **existing Azure API Management instance in a
classic tier** (Developer, Basic, Standard or Premium, not injected in a virtual network). The
gateway reaches API Management through an **inbound private endpoint** (`Gateway` sub-resource), so
there is **no SKU migration** and no change to the API Management instance during deployment.

Disabling public network access on API Management is a **separate, reversible cutover step** that you
run after the traffic has been moved to the Application Gateway.

> [!IMPORTANT]
> This repository is a **sample** provided for illustration purposes. It is not an official Microsoft
> product and is not supported under any Microsoft standard support program or service. Review,
> test and adapt it to your own security, networking and operational requirements before using it
> in production.

## Contents

- [Architecture](#architecture)
- [What gets deployed](#what-gets-deployed)
- [Design choices](#design-choices)
- [Prerequisites](#prerequisites)
- [Prepare the TLS certificate](#prepare-the-tls-certificate)
- [Deploy with Bicep](#deploy-with-bicep)
- [Deploy with Terraform](#deploy-with-terraform)
- [Validate](#validate)
- [Cutover runbook](#cutover-runbook)
- [WAF tuning](#waf-tuning)
- [Troubleshooting](#troubleshooting)
- [Cost considerations](#cost-considerations)
- [Limitations](#limitations)
- [Repository structure](#repository-structure)

## Architecture

```mermaid
flowchart LR
    client([API clients]) -->|"HTTPS api.contoso.com"| pip["Public IP<br/>Standard, zones 1-2-3<br/>optional DDoS IP Protection"]

    subgraph rg["Resource group (this deployment)"]
        pip --> agw["Application Gateway WAF_v2<br/>autoscale, HTTP/2, TLS 1.2+<br/>WAF policy: DRS + Bot Manager"]
        subgraph vnet["Virtual network"]
            subgraph snetagw["snet-appgw (/24, NSG)"]
                agw
            end
            subgraph snetpe["snet-pe (NSG: only snet-appgw to 443)"]
                pe["Private endpoint<br/>group: Gateway"]
            end
        end
        dns["Private DNS zone<br/>privatelink.azure-api.net"]
        uami["User-assigned identity"]
        waf["WAF policy"]
    end

    agw -->|"HTTPS 443, Host/SNI = API host name<br/>probe /status-0123456789abcdef"| pe
    pe -->|Private Link| apim["Existing API Management<br/>(classic tier, not VNet-injected)"]
    agw -.->|"resolves apim.azure-api.net"| dns
    uami -.->|"Key Vault Secrets User"| kv[("Existing Key Vault<br/>listener certificate")]
    agw -.->|"uses"| uami
    waf -.->|"associated"| agw
    agw -.->|"allLogs + AllMetrics"| law[("Existing Log Analytics")]
    apim -->|"outbound unchanged<br/>(public outbound IP)"| backends([Backends])
```

Request path:

```text
Client --HTTPS--> Public IP --> App Gateway WAF_v2 (TLS termination, WAF, re-encryption)
       --HTTPS 443 (Host/SNI = API host name)--> Private endpoint (snet-pe) --Private Link--> API Management
```

Inside the virtual network, `<apim>.azure-api.net` resolves to the private endpoint IP through the
`privatelink.azure-api.net` private DNS zone. Outside the virtual network, public clients keep
resolving the public address until you change your DNS records and, optionally, disable public network
access on API Management.

## What gets deployed

| Resource | Purpose | Key settings |
|---|---|---|
| Virtual network | Hosts the gateway and the private endpoint | Two subnets, private subnets (`defaultOutboundAccess = false`) |
| `snet-appgw` + NSG | Dedicated Application Gateway subnet | `/24` recommended; inbound `GatewayManager` TCP 65200-65535, `AzureLoadBalancer`, client traffic to 443 (and 80 only when the redirect is enabled) |
| `snet-pe` + NSG | Private endpoint subnet | `privateEndpointNetworkPolicies = Enabled` so the NSG applies; only `snet-appgw` to TCP 443, everything else denied |
| Private DNS zone + VNet link | Private name resolution for `<apim>.azure-api.net` | Created unless you pass an existing (hub) zone ID |
| Private endpoint + DNS zone group | Inbound private connection to API Management | Sub-resource `Gateway`, auto-approved when the deployer has the required rights |
| Public IP | Gateway frontend | Standard, static, zones 1-2-3, optional DDoS IP Protection |
| User-assigned managed identity | Reads the listener certificate | `Key Vault Secrets User` on the existing Key Vault (optional) |
| WAF policy | Associated at gateway level (`firewallPolicy`) | Prevention, request body inspection, `Microsoft_DefaultRuleSet` 2.2, `Microsoft_BotManagerRuleSet` 1.1, rate-limit custom rule, exclusion placeholder |
| Application Gateway WAF_v2 | Reverse proxy and WAF | Autoscale, zones 1-2-3, HTTP/2, `AppGwSslPolicy20220101S`, HTTPS listener with Key Vault certificate, optional HTTP to HTTPS redirect, HTTPS backend with host name override, custom health probe |
| Diagnostic setting | Observability | `allLogs` + `AllMetrics` to an existing Log Analytics workspace, resource-specific tables (`AGWAccessLogs`, `AGWFirewallLogs`) |

Existing resources that are **read but never modified**: API Management, Key Vault, Log Analytics
workspace, resource group(s).

## Design choices

- **No SKU migration.** Classic tiers support inbound private endpoints as long as the instance is not
  injected in a virtual network. Outbound behavior of API Management does not change.
- **One deployment per tool**, no multi-stage split. Disabling API Management public access is kept
  out of the IaC on purpose: for classic tiers it is a cutover decision made after the private
  endpoint exists, done with the Azure CLI or REST API on the existing instance, and managing the full
  API Management resource from this repository would put its whole configuration at risk.
- **Backend = default gateway host name.** The backend pool targets `<apim>.azure-api.net`, which
  resolves to the private endpoint IP inside the VNet. The backend setting overrides the Host header
  and SNI with `apimBackendHostName` (for example the custom domain already bound to API Management)
  so URLs, policies and certificates on API Management keep working.
- **Custom health probe** on `/status-0123456789abcdef` (HTTPS, host name taken from the backend
  setting, 200-399, interval 30 s, timeout 30 s, unhealthy threshold 3). API Management returns 404
  on `/`, so the default probe would mark the backend unhealthy and clients would get 502.
- **WAF policy at gateway level** with `forceFirewallPolicyAssociation`; the legacy
  `webApplicationFirewallConfiguration` block is not used.
- **Latest GA rule sets**: Microsoft Learn recommends DRS 2.2 for new policies; Bot Manager 1.1 is the
  current Bot Manager rule set. Both versions are parameters (2.1 and 1.0 remain selectable).
- **Rate limit example**: blocks a client IP above N requests per minute (default 1000) using the
  documented "match all traffic" pattern. Tune or disable it to match your API traffic profile.
- **TLS**: predefined `AppGwSslPolicy20220101S` (TLS 1.2 minimum, TLS 1.3 enabled, strong ciphers only).
  The certificate is referenced through a **versionless** Key Vault secret identifier so renewals
  are picked up automatically (Application Gateway polls Key Vault every four hours).
- **Least privilege**: the gateway identity only gets `Key Vault Secrets User` on the vault. Set
  `assignKeyVaultRole` / `assign_key_vault_role` to `false` if your security team grants it.
- **Private subnets**: both subnets disable default outbound access. Application Gateway uses its own
  public frontend for outbound connectivity (control plane, Key Vault).
- **No secrets in parameters or outputs**; Bicep linter rules for secrets are set to `error`.

## Prerequisites

### Tools

- A recent Azure CLI with the Bicep CLI (`az bicep install`), **or**
- Terraform 1.9 or later (the configuration uses cross-variable validation) and the `azurerm` provider
  5.x (resolved by `terraform init`).

### Existing resources

| Resource | Requirement |
|---|---|
| API Management | Classic tier (Developer, Basic, Standard, Premium), **not** injected in a VNet, same subscription as the deployment. Developer has no SLA: test environments only. |
| Key Vault | Azure RBAC permission model, soft delete and purge protection enabled, containing the listener certificate (PFX with exportable private key). Same subscription. |
| Log Analytics workspace | Any subscription in the same tenant. |
| Resource group | Target of the deployment. |

### Permissions for the deployment identity

- **Contributor** (or Network Contributor + Managed Identity Contributor) on the target resource group.
- On API Management: rights to approve the private endpoint connection
  (`Microsoft.ApiManagement/service/privateEndpointConnectionsApproval/action`, included in
  *API Management Service Contributor*). Without it the connection stays **Pending** until an owner
  approves it.
- On Key Vault: *Role Based Access Control Administrator* (or *User Access Administrator*) to create
  the role assignment, unless you set `assignKeyVaultRole = false`.
- Permission to create diagnostic settings that target the Log Analytics workspace (for example
  *Monitoring Contributor* on the gateway and *Log Analytics Contributor* on the workspace).

### Resource providers

Register once per subscription (azurerm 5.x no longer registers providers automatically):

```bash
for rp in Microsoft.Network Microsoft.ManagedIdentity Microsoft.Insights Microsoft.KeyVault Microsoft.ApiManagement; do
  az provider register --namespace "$rp"
done
```

### Networking

- Choose non-overlapping address ranges if the VNet will be peered with a hub or other spokes.
- If the VNet uses **custom DNS servers**, they must resolve public names and forward
  `privatelink.azure-api.net` to Azure DNS (168.63.129.16), otherwise the backend resolves to the
  public address. Restart (stop/start) the gateway after changing VNet DNS settings.
- If you pass `existingPrivateDnsZoneId`, link that zone to the new VNet yourself.
- If Key Vault public network access is disabled, either enable the *trusted Microsoft services*
  bypass, or create a Key Vault private endpoint and link `privatelink.vaultcore.azure.net` to this VNet.

## Prepare the TLS certificate

The HTTPS listener presents a certificate for `frontendHostName` (for example `api.contoso.com`).
Import the PFX into Key Vault as a **certificate** object (its secret is what the gateway reads):

```bash
az keyvault certificate import \
  --vault-name kv-contoso-prod \
  --name api-contoso-com \
  --file ./api-contoso-com.pfx \
  --password "$PFX_PASSWORD"
```

For a test environment only, you can create a self-signed certificate with a policy whose subject and
SAN match the host name:

```bash
cat > policy.json <<'JSON'
{
  "issuerParameters": { "name": "Self" },
  "keyProperties": { "exportable": true, "keyType": "RSA", "keySize": 2048, "reuseKey": false },
  "secretProperties": { "contentType": "application/x-pkcs12" },
  "x509CertificateProperties": {
    "subject": "CN=api-dev.contoso.com",
    "subjectAlternativeNames": { "dnsNames": [ "api-dev.contoso.com" ] },
    "validityInMonths": 12
  }
}
JSON
az keyvault certificate create --vault-name kv-contoso-dev --name api-dev-contoso-com --policy @policy.json
```

Use a certificate from a public CA (or your enterprise PKI) in production. Do not commit PFX files:
`*.pfx`, `*.pem` and similar files are ignored by `.gitignore`.

If API Management presents a certificate issued by a **private** CA on `apimBackendHostName`, pass
the Base64 DER root certificate in `backendTrustedRootCertificateData` /
`backend_trusted_root_certificate_data`.

## Deploy with Bicep

1. Copy and edit a parameter file in [`infra/bicep/parameters`](infra/bicep/parameters).
2. Preview, then deploy:

```bash
cd infra/bicep
az login
az account set --subscription "<subscription-id>"

az deployment group what-if \
  --resource-group rg-contoso-api-prod \
  --parameters parameters/prod.bicepparam

az deployment group create \
  --resource-group rg-contoso-api-prod \
  --name appgw-waf-apim \
  --parameters parameters/prod.bicepparam

az deployment group show \
  --resource-group rg-contoso-api-prod \
  --name appgw-waf-apim \
  --query properties.outputs
```

Azure RBAC is eventually consistent. If the first deployment fails because the gateway cannot read
the certificate from Key Vault, wait a few minutes and run the same command again.

## Deploy with Terraform

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars   # edit values; *.tfvars is git-ignored
export ARM_SUBSCRIPTION_ID="<subscription-id>"
az login

terraform init        # configure the azurerm backend block in versions.tf for shared state
terraform plan -out tfplan
terraform apply tfplan
terraform output
```

`.terraform.lock.hcl` is git-ignored in this sample because it was authored without running
`terraform init`. In your own fork, run `terraform init` once, review the lock file and commit it so
every pipeline uses the same provider build.

## Validate

1. **Private endpoint**: in the API Management instance, *Network* > *Inbound private endpoint
   connections* shows the connection as **Approved**. Approve it if it is **Pending**.
2. **Backend health**:

   ```bash
   az network application-gateway show-backend-health \
     --resource-group rg-contoso-api-prod --name agw-contoso-api-prod \
     --query "backendAddressPools[].backendHttpSettingsCollection[].servers[]"
   ```

   The server must be `Healthy`. Its address is the private endpoint IP.
3. **End-to-end test before any DNS change** (replace the IP with the `appGatewayPublicIpAddress`
   output):

   ```bash
   curl -sS -o /dev/null -w "%{http_code}\n" \
     --resolve api.contoso.com:443:<appgw-public-ip> \
     https://api.contoso.com/status-0123456789abcdef

   curl -sS --resolve api.contoso.com:443:<appgw-public-ip> \
     -H "Ocp-Apim-Subscription-Key: $APIM_KEY" \
     https://api.contoso.com/<api-path>
   ```

4. **WAF**: a request such as `https://api.contoso.com/?id=1%27%20OR%20%271%27=%271` must return 403
   in Prevention mode and appear in `AGWFirewallLogs`.

## Cutover runbook

The private endpoint and the public endpoint of API Management **coexist**: deploying this sample
does not interrupt existing clients.

1. **Lower the TTL** of the public DNS record of the API host name (for example to 300 seconds) at
   least one previous TTL before the cutover.
2. **Test through the gateway** with `curl --resolve` (see [Validate](#validate)) for every critical API,
   including large payloads and uploads, while the WAF logs are monitored.
3. **Switch public DNS**: point the API host name to the gateway (A record to the
   `appGatewayPublicIpAddress` output, or a CNAME to a DNS label/Traffic Manager name you own).
   Both paths keep working during propagation.
4. **Watch residual direct traffic**: API Management gateway logs whose caller IP is not inside the
   Application Gateway subnet are clients still bypassing the WAF. Optionally apply
   [`policies/restrict-to-private-endpoint.xml`](policies/restrict-to-private-endpoint.xml) to reject
   them explicitly.
5. **Optionally disable public network access** on API Management (final, reversible step):

   ```bash
   # Disable: only requests through private endpoints are accepted (others get HTTP 403)
   az apim update --name apim-contoso-prod --resource-group rg-contoso-apim-prod \
     --public-network-access false

   # Roll back if needed
   az apim update --name apim-contoso-prod --resource-group rg-contoso-apim-prod \
     --public-network-access true
   ```

   This is possible only on an existing instance that already has a private endpoint. It does not
   change the outbound IP address of a classic instance.
6. **Raise the TTL** back to its usual value once traffic is stable.

## WAF tuning

- Start with `wafMode = Detection` in non-production (the `dev` example does) and keep
  `Prevention` in production once false positives are handled.
- Large JSON payloads, file uploads, Base64 content and tokens are the usual sources of false
  positives for APIs. Prefer **targeted exclusions** (a header, cookie or argument for a specific rule)
  or rule overrides over disabling whole rule groups. A commented exclusion example is provided in both
  implementations.
- Bot Manager classifies general-purpose HTTP clients and SDKs as *unknown bots* with a default
  action of *Log*, which suits API consumers. Review `AGWFirewallLogs` before changing actions.
- Example queries (resource-specific tables):

  ```kusto
  AGWFirewallLogs
  | where TimeGenerated > ago(24h)
  | summarize hits = count() by RuleId, Action
  | order by hits desc

  AGWAccessLogs
  | where TimeGenerated > ago(1h)
  | summarize requests = count() by HttpStatus
  ```

- When changing rule set versions, re-apply rule overrides and exclusions to the new version and
  validate in a test environment first.

## Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| **502 Bad Gateway**, backend `Unhealthy` | Probe failing. Check that the probe path is `/status-0123456789abcdef`, protocol HTTPS, *pick host name from backend settings*, and that `apimBackendHostName` is a host name bound to the API Management gateway. Use *Backend health* to see the exact error. |
| Backend health shows a **public IP** | DNS: the VNet does not resolve `<apim>.azure-api.net` to the private endpoint. Check the private DNS zone link, the DNS zone group on the private endpoint and any custom DNS servers. |
| Backend `Unhealthy` with a **certificate error** | The certificate presented by API Management does not match the SNI or is issued by a private CA: fix the custom domain on API Management or provide `backendTrustedRootCertificateData`. |
| Backend `Unhealthy`, **timeout** | NSG on `snet-pe` must allow `snet-appgw` to TCP 443; private endpoint connection must be **Approved**. |
| Listener disabled, Key Vault error in Resource Health or Advisor | The identity lacks `Key Vault Secrets User`, the secret name is wrong, the certificate is disabled, or the vault firewall blocks the gateway. RBAC propagation can take a few minutes. |
| Deployment fails on the NSG of `snet-appgw` | The required `GatewayManager` (65200-65535) and `AzureLoadBalancer` rules are missing or overridden by a deny rule. |
| Clients get **403** from API Management after disabling public access | They still call API Management directly; move them to the gateway host name or roll back with `--public-network-access true`. |
| Legitimate calls blocked with **403** by the WAF | Find the `RuleId` in `AGWFirewallLogs`, then add a targeted exclusion or switch the policy to Detection while tuning. |

## Cost considerations

No prices are listed here because they vary by region, agreement and over time; use the
[Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/). Main cost drivers:

- **Application Gateway WAF_v2**: a fixed hourly charge plus capacity units. `minCapacity` sets the
  always-on baseline; WAF managed and custom rules are included in the WAF_v2 price.
- **DDoS IP Protection** (optional): a monthly charge per protected public IP. DDoS Network
  Protection is an alternative when many public IPs need protection.
- **Private endpoint**: hourly charge plus inbound and outbound data processed.
- **Log Analytics**: ingestion and retention of access and firewall logs, which grow with traffic.
  Consider workspace transformations, table plans and retention settings.
- **Public IP** and **private DNS zone**: small fixed charges.

## Limitations

- **API Management outbound traffic is unchanged.** The private endpoint is **inbound only**; a
  classic instance keeps its public outbound IP address, so backend allow lists based on it stay valid.
- **Only the Gateway endpoint** is reachable through the private endpoint. The developer portal and
  management endpoints are not covered.
- **The Azure Resource Manager control plane stays public** (portal, CLI, Bicep, Terraform). Protect it
  with Microsoft Entra ID, Conditional Access and least-privilege RBAC.
- Classic instances **injected in a VNet** do not support inbound private endpoints. Self-hosted and
  workspace gateways are not supported either.
- Public network access can only be disabled **after** a private endpoint exists, on an existing
  instance; it is intentionally not automated here.
- API Management sees the **Application Gateway instance IP** as client IP; the original client IP is
  forwarded in `X-Forwarded-For`. Review IP-based policies.
- Single listener / single host name. Add listeners (multi-site) and per-listener WAF policies to
  serve several host names or environments; keep production and non-production on separate gateways
  to limit blast radius.
- API Management, Key Vault and the deployment must be in the **same subscription** (the Log
  Analytics workspace can be elsewhere in the tenant).
- The Bicep template has no built-in wait for RBAC propagation (Terraform waits 60 seconds); re-run
  the deployment if the first attempt fails on Key Vault access.
- The code was authored against published schemas and documentation; run the
  [validation workflow](.github/workflows/validate.yml) and a test deployment in your own
  subscription before production use.

## Repository structure

```text
.
├── .github/workflows/validate.yml   # bicep build/lint, terraform fmt/validate, Checkov
├── docs/apim-hardening.md           # API Management side recommendations
├── infra/
│   ├── bicep/
│   │   ├── bicepconfig.json         # linter rules (security rules as errors)
│   │   ├── main.bicep
│   │   ├── modules/key-vault-role-assignment.bicep
│   │   └── parameters/{dev,prod}.bicepparam
│   └── terraform/
│       ├── versions.tf  variables.tf  main.tf  network.tf  private-endpoint.tf
│       ├── identity.tf  waf-policy.tf  app-gateway.tf  monitoring.tf  outputs.tf
│       └── terraform.tfvars.example
├── policies/restrict-to-private-endpoint.xml   # optional API Management policy
├── CODE_OF_CONDUCT.md  CONTRIBUTING.md  LICENSE  SECURITY.md  SUPPORT.md
├── README.md
└── README.fr.md                     # French version
```

Parameter names match between implementations (`camelCase` in Bicep, `snake_case` in Terraform),
for example `apimBackendHostName` / `apim_backend_host_name`.

## References

- [Connect privately to API Management using an inbound private endpoint](https://learn.microsoft.com/azure/api-management/private-endpoint)
- [Application Gateway infrastructure configuration (subnet, NSG)](https://learn.microsoft.com/azure/application-gateway/configuration-infrastructure)
- [TLS termination with Key Vault certificates](https://learn.microsoft.com/azure/application-gateway/key-vault-certs)
- [Application Gateway TLS policy overview](https://learn.microsoft.com/azure/application-gateway/application-gateway-ssl-policy-overview)
- [WAF DRS and CRS rule groups and rules](https://learn.microsoft.com/azure/web-application-firewall/ag/application-gateway-crs-rulegroups-rules)
- [Rate limiting custom rules for Application Gateway WAF v2](https://learn.microsoft.com/azure/web-application-firewall/ag/rate-limiting-configure)
- [Application Gateway diagnostic logs](https://learn.microsoft.com/azure/application-gateway/application-gateway-diagnostics)
- [Azure-Samples/Apim-Samples](https://github.com/Azure-Samples/Apim-Samples) (related Application Gateway + API Management patterns)

## Contributing

This project welcomes contributions and suggestions. Most contributions require you to agree to a
Contributor License Agreement (CLA) declaring that you have the right to, and actually do, grant us
the rights to use your contribution. For details, visit https://cla.opensource.microsoft.com.

When you submit a pull request, a CLA bot will automatically determine whether you need to provide
a CLA and decorate the PR appropriately (e.g., status check, comment). Simply follow the instructions
provided by the bot. You will only need to do this once across all repos using our CLA.

This project has adopted the [Microsoft Open Source Code of Conduct](https://opensource.microsoft.com/codeofconduct/).
For more information see the [Code of Conduct FAQ](https://opensource.microsoft.com/codeofconduct/faq/) or
contact [opencode@microsoft.com](mailto:opencode@microsoft.com) with any additional questions or comments.

## Trademarks

This project may contain trademarks or logos for projects, products, or services. Authorized use of Microsoft
trademarks or logos is subject to and must follow
[Microsoft's Trademark & Brand Guidelines](https://www.microsoft.com/legal/intellectualproperty/trademarks/usage/general).
Use of Microsoft trademarks or logos in modified versions of this project must not cause confusion or imply Microsoft sponsorship.
Any use of third-party trademarks or logos are subject to those third-party's policies.
