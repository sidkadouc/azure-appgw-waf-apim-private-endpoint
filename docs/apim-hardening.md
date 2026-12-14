# API Management hardening checklist

Placing Application Gateway WAF_v2 in front of API Management through a private endpoint protects
the **gateway data plane**. The recommendations below cover what this sample does not change on the
API Management instance itself. Validate each item in a non-production instance first.

## Network exposure

| Recommendation | Why |
|---|---|
| After the DNS cutover, disable public network access (`az apim update --public-network-access false`). Roll back with `--public-network-access true`. | Removes the direct public path that bypasses the WAF. Possible only once a private endpoint exists, and only on an existing instance (CLI or REST API for classic tiers). |
| Before disabling public access, look for residual direct calls (gateway logs where the caller IP is not inside the Application Gateway subnet), or apply [`policies/restrict-to-private-endpoint.xml`](../policies/restrict-to-private-endpoint.xml). | Identifies clients that still call `<apim>.azure-api.net` or the custom domain directly. |
| Revisit `ip-filter` policies. Behind Application Gateway, the source IP seen by API Management is an Application Gateway instance address; the original client IP is in `X-Forwarded-For`. | Existing allow lists based on `context.Request.IpAddress` stop matching. Enforce client IP restrictions in the WAF policy (custom rules) or evaluate `X-Forwarded-For` explicitly. |
| Keep in mind that the private endpoint is **inbound only** and covers the **Gateway** endpoint only. | Outbound calls from a classic instance keep using its public outbound IP; developer portal and management endpoints are not exposed through the private endpoint. |
| The Azure Resource Manager control plane (portal, CLI, Bicep, Terraform) stays reachable over the internet; protect it with Microsoft Entra ID, Conditional Access, least-privilege RBAC and Privileged Identity Management. | Network isolation of the gateway does not isolate management operations. |

## Identity, secrets and keys

| Recommendation | Why |
|---|---|
| Store named values and certificates in Key Vault and reference them through the API Management managed identity. | Central rotation and auditing; no secret material stored in API Management. |
| Rotate subscription keys regularly and prefer OAuth 2.0 / Microsoft Entra ID (`validate-jwt` or `validate-azure-ad-token`) for authentication. | Subscription keys are shared secrets and identify a subscription, not a caller. |
| Disable the legacy direct management API if it is still enabled. | Reduces the management surface. |

## TLS

| Recommendation | Why |
|---|---|
| In **Protocols + ciphers**, disable TLS 1.0/1.1, SSL 3.0 and weak ciphers (for example 3DES and CBC suites) on both client and backend sides. | Application Gateway already enforces TLS 1.2+ on the client side; backend side settings still apply to API Management. |
| Use the same publicly trusted (or internally trusted) certificate for the custom domain on API Management and on the Application Gateway listener, or provide the private root certificate to the gateway (`backendTrustedRootCertificateData`). | Application Gateway validates the backend certificate chain and SNI. |

## Monitoring and threat protection

| Recommendation | Why |
|---|---|
| Send API Management resource logs (gateway logs) to the same Log Analytics workspace, in resource-specific mode. | Correlate WAF decisions (`AGWFirewallLogs`) with gateway responses. |
| Consider Microsoft Defender for APIs. | Complements the WAF (signature and rate based blocking) with API-aware detection; it does not block traffic. |
| Alert on Application Gateway `UnhealthyHostCount` and on Key Vault certificate access errors (Azure Advisor / Resource Health). | A failed probe or an unreadable certificate takes the listener or the backend down. |

## Tier considerations

- The Developer tier supports private endpoints and is fine for test environments, but it has no SLA
  and must not be used for production.
- Classic instances injected in a virtual network (internal or external mode) do not support inbound
  private endpoints; use the Application Gateway + internal VNet pattern instead.
- Migrating to the v2 tiers is a separate decision; this sample does not require a SKU change.
