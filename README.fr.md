# Azure Application Gateway WAF devant une instance API Management existante via un point de terminaison privé

[English version](README.md)

Infrastructure as code (Bicep **et** Terraform, fonctionnellement équivalents) qui place une
**Azure Application Gateway WAF_v2** devant une **instance Azure API Management existante de niveau
classique** (Developer, Basic, Standard ou Premium, non injectée dans un réseau virtuel). La
passerelle joint API Management via un **point de terminaison privé entrant** (sous-ressource
`Gateway`) : **aucune migration de SKU** et aucune modification de l'instance API Management pendant
le déploiement.

La désactivation de l'accès réseau public sur API Management est une **étape de bascule distincte et
réversible**, à exécuter une fois le trafic redirigé vers l'Application Gateway.

> [!IMPORTANT]
> Ce dépôt est un **exemple** fourni à titre d'illustration. Ce n'est pas un produit Microsoft
> officiel et il n'est couvert par aucun programme ou service de support standard Microsoft.
> Relisez-le, testez-le et adaptez-le à vos propres exigences de sécurité, de réseau et
> d'exploitation avant toute utilisation en production.

## Sommaire

- [Architecture](#architecture)
- [Ressources déployées](#ressources-déployées)
- [Choix de conception](#choix-de-conception)
- [Prérequis](#prérequis)
- [Préparer le certificat TLS](#préparer-le-certificat-tls)
- [Déployer avec Bicep](#déployer-avec-bicep)
- [Déployer avec Terraform](#déployer-avec-terraform)
- [Valider](#valider)
- [Procédure de bascule](#procédure-de-bascule)
- [Réglage du WAF](#réglage-du-waf)
- [Dépannage](#dépannage)
- [Coûts](#coûts)
- [Limites](#limites)
- [Structure du dépôt](#structure-du-dépôt)

## Architecture

```mermaid
flowchart LR
    client([Clients API]) -->|"HTTPS api.contoso.com"| pip["IP publique<br/>Standard, zones 1-2-3<br/>DDoS IP Protection en option"]

    subgraph rg["Groupe de ressources (ce déploiement)"]
        pip --> agw["Application Gateway WAF_v2<br/>autoscale, HTTP/2, TLS 1.2+<br/>Stratégie WAF : DRS + Bot Manager"]
        subgraph vnet["Réseau virtuel"]
            subgraph snetagw["snet-appgw (/24, NSG)"]
                agw
            end
            subgraph snetpe["snet-pe (NSG : uniquement snet-appgw vers 443)"]
                pe["Point de terminaison privé<br/>groupe : Gateway"]
            end
        end
        dns["Zone DNS privée<br/>privatelink.azure-api.net"]
        uami["Identité managée affectée par l'utilisateur"]
        waf["Stratégie WAF"]
    end

    agw -->|"HTTPS 443, Host/SNI = nom d'hôte de l'API<br/>sonde /status-0123456789abcdef"| pe
    pe -->|"Private Link"| apim["API Management existant<br/>(niveau classique, non injecté dans un VNet)"]
    agw -.->|"résout apim.azure-api.net"| dns
    uami -.->|"Key Vault Secrets User"| kv[("Key Vault existant<br/>certificat de l'écouteur")]
    agw -.->|"utilise"| uami
    waf -.->|"associée"| agw
    agw -.->|"allLogs + AllMetrics"| law[("Log Analytics existant")]
    apim -->|"sortant inchangé<br/>(IP sortante publique)"| backends([Backends])
```

Chemin d'une requête :

```text
Client --HTTPS--> IP publique --> App Gateway WAF_v2 (terminaison TLS, WAF, re-chiffrement)
       --HTTPS 443 (Host/SNI = nom d'hôte de l'API)--> Point de terminaison privé (snet-pe) --Private Link--> API Management
```

À l'intérieur du réseau virtuel, `<apim>.azure-api.net` se résout vers l'IP du point de terminaison
privé grâce à la zone DNS privée `privatelink.azure-api.net`. À l'extérieur du réseau virtuel, les
clients publics continuent de résoudre l'adresse publique tant que vous n'avez pas modifié vos
enregistrements DNS et, éventuellement, désactivé l'accès réseau public sur API Management.

## Ressources déployées

| Ressource | Rôle | Paramètres clés |
|---|---|---|
| Réseau virtuel | Héberge la passerelle et le point de terminaison privé | Deux sous-réseaux privés (`defaultOutboundAccess = false`) |
| `snet-appgw` + NSG | Sous-réseau dédié à l'Application Gateway | `/24` recommandé ; entrant `GatewayManager` TCP 65200-65535, `AzureLoadBalancer`, trafic client vers 443 (et 80 uniquement si la redirection est activée) |
| `snet-pe` + NSG | Sous-réseau du point de terminaison privé | `privateEndpointNetworkPolicies = Enabled` pour que le NSG s'applique ; uniquement `snet-appgw` vers TCP 443, tout le reste refusé |
| Zone DNS privée + lien VNet | Résolution privée de `<apim>.azure-api.net` | Créée sauf si vous fournissez l'ID d'une zone existante (hub) |
| Point de terminaison privé + groupe de zones DNS | Connexion privée entrante vers API Management | Sous-ressource `Gateway`, approuvée automatiquement si l'identité de déploiement a les droits nécessaires |
| IP publique | Frontend de la passerelle | Standard, statique, zones 1-2-3, DDoS IP Protection en option |
| Identité managée affectée par l'utilisateur | Lit le certificat de l'écouteur | `Key Vault Secrets User` sur le Key Vault existant (optionnel) |
| Stratégie WAF | Associée au niveau de la passerelle (`firewallPolicy`) | Prevention, inspection du corps des requêtes, `Microsoft_DefaultRuleSet` 2.2, `Microsoft_BotManagerRuleSet` 1.1, règle personnalisée de limitation de débit, exemple d'exclusion |
| Application Gateway WAF_v2 | Reverse proxy et WAF | Autoscale, zones 1-2-3, HTTP/2, `AppGwSslPolicy20220101S`, écouteur HTTPS avec certificat Key Vault, redirection HTTP vers HTTPS en option, backend HTTPS avec remplacement du nom d'hôte, sonde d'intégrité personnalisée |
| Paramètre de diagnostic | Observabilité | `allLogs` + `AllMetrics` vers un espace de travail Log Analytics existant, tables spécifiques aux ressources (`AGWAccessLogs`, `AGWFirewallLogs`) |

Ressources existantes **lues mais jamais modifiées** : API Management, Key Vault, espace de travail
Log Analytics, groupe(s) de ressources.

## Choix de conception

- **Pas de migration de SKU.** Les niveaux classiques prennent en charge les points de terminaison
  privés entrants tant que l'instance n'est pas injectée dans un réseau virtuel. Le comportement
  sortant d'API Management ne change pas.
- **Un seul déploiement par outil**, sans découpage en plusieurs étapes. La désactivation de l'accès
  public à API Management est volontairement laissée hors de l'IaC : pour les niveaux classiques,
  c'est une décision de bascule prise une fois le point de terminaison privé en place, réalisée avec
  Azure CLI ou l'API REST sur l'instance existante. Gérer toute la ressource API Management depuis ce
  dépôt mettrait l'ensemble de sa configuration en risque.
- **Backend = nom d'hôte par défaut de la passerelle.** Le pool de backends cible
  `<apim>.azure-api.net`, qui se résout vers l'IP du point de terminaison privé dans le VNet. Le
  paramètre de backend remplace l'en-tête Host et le SNI par `apimBackendHostName` (par exemple le
  domaine personnalisé déjà lié à API Management) afin que les URL, les stratégies et les certificats
  d'API Management continuent de fonctionner.
- **Sonde d'intégrité personnalisée** sur `/status-0123456789abcdef` (HTTPS, nom d'hôte repris du
  paramètre de backend, 200-399, intervalle 30 s, délai d'expiration 30 s, seuil d'échec 3). API
  Management renvoie 404 sur `/` : la sonde par défaut marquerait le backend comme non sain et les
  clients recevraient des 502.
- **Stratégie WAF au niveau de la passerelle** avec `forceFirewallPolicyAssociation` ; l'ancien bloc
  `webApplicationFirewallConfiguration` n'est pas utilisé.
- **Derniers ensembles de règles GA** : Microsoft Learn recommande DRS 2.2 pour les nouvelles
  stratégies ; Bot Manager 1.1 est l'ensemble de règles Bot Manager actuel. Les deux versions sont
  paramétrables (2.1 et 1.0 restent disponibles).
- **Exemple de limitation de débit** : bloque une IP cliente au-delà de N requêtes par minute (1000 par
  défaut) selon le modèle documenté « correspondre à tout le trafic ». Ajustez-la ou désactivez-la
  selon le profil de trafic de vos API.
- **TLS** : stratégie prédéfinie `AppGwSslPolicy20220101S` (TLS 1.2 minimum, TLS 1.3 activé,
  chiffrements forts uniquement). Le certificat est référencé par un identifiant de secret Key Vault
  **sans version** afin que les renouvellements soient pris en compte automatiquement (l'Application
  Gateway interroge Key Vault toutes les quatre heures).
- **Moindre privilège** : l'identité de la passerelle reçoit uniquement `Key Vault Secrets User` sur
  le coffre. Positionnez `assignKeyVaultRole` / `assign_key_vault_role` à `false` si votre équipe
  sécurité attribue ce rôle elle-même.
- **Sous-réseaux privés** : les deux sous-réseaux désactivent l'accès sortant par défaut.
  L'Application Gateway utilise son propre frontend public pour la connectivité sortante (plan de
  contrôle, Key Vault).
- **Aucun secret dans les paramètres ou les sorties** ; les règles du linter Bicep relatives aux
  secrets sont configurées en `error`.

## Prérequis

### Outils

- Une version récente d'Azure CLI avec Bicep CLI (`az bicep install`), **ou**
- Terraform 1.9 ou ultérieur (la configuration utilise la validation croisée entre variables) et le
  provider `azurerm` 5.x (résolu par `terraform init`).

### Ressources existantes

| Ressource | Exigence |
|---|---|
| API Management | Niveau classique (Developer, Basic, Standard, Premium), **non** injecté dans un VNet, même abonnement que le déploiement. Developer n'a pas de SLA : environnements de test uniquement. |
| Key Vault | Modèle d'autorisation Azure RBAC, suppression réversible et protection contre la purge activées, contenant le certificat de l'écouteur (PFX avec clé privée exportable). Même abonnement. |
| Espace de travail Log Analytics | N'importe quel abonnement du même tenant. |
| Groupe de ressources | Cible du déploiement. |

### Autorisations de l'identité de déploiement

- **Contributor** (ou Network Contributor + Managed Identity Contributor) sur le groupe de ressources
  cible.
- Sur API Management : droit d'approuver la connexion du point de terminaison privé
  (`Microsoft.ApiManagement/service/privateEndpointConnectionsApproval/action`, inclus dans
  *API Management Service Contributor*). Sans ce droit, la connexion reste **Pending** jusqu'à
  l'approbation par un propriétaire.
- Sur Key Vault : *Role Based Access Control Administrator* (ou *User Access Administrator*) pour
  créer l'attribution de rôle, sauf si vous positionnez `assignKeyVaultRole = false`.
- Droit de créer des paramètres de diagnostic ciblant l'espace de travail Log Analytics (par exemple
  *Monitoring Contributor* sur la passerelle et *Log Analytics Contributor* sur l'espace de travail).

### Fournisseurs de ressources

À enregistrer une fois par abonnement (azurerm 5.x ne les enregistre plus automatiquement) :

```bash
for rp in Microsoft.Network Microsoft.ManagedIdentity Microsoft.Insights Microsoft.KeyVault Microsoft.ApiManagement; do
  az provider register --namespace "$rp"
done
```

### Réseau

- Choisissez des plages d'adresses qui ne se chevauchent pas si le VNet doit être appairé avec un hub
  ou d'autres spokes.
- Si le VNet utilise des **serveurs DNS personnalisés**, ils doivent résoudre les noms publics et
  transférer `privatelink.azure-api.net` vers Azure DNS (168.63.129.16), sinon le backend se résout
  vers l'adresse publique. Redémarrez (stop/start) la passerelle après toute modification des
  paramètres DNS du VNet.
- Si vous fournissez `existingPrivateDnsZoneId`, liez vous-même cette zone au nouveau VNet.
- Si l'accès réseau public de Key Vault est désactivé, activez l'exception *services Microsoft
  approuvés*, ou créez un point de terminaison privé Key Vault et liez `privatelink.vaultcore.azure.net`
  à ce VNet.

## Préparer le certificat TLS

L'écouteur HTTPS présente un certificat pour `frontendHostName` (par exemple `api.contoso.com`).
Importez le PFX dans Key Vault en tant qu'objet **certificat** (c'est son secret que lit la
passerelle) :

```bash
az keyvault certificate import \
  --vault-name kv-contoso-prod \
  --name api-contoso-com \
  --file ./api-contoso-com.pfx \
  --password "$PFX_PASSWORD"
```

Pour un environnement de test uniquement, vous pouvez créer un certificat auto-signé avec une
stratégie dont le sujet et le SAN correspondent au nom d'hôte :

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

En production, utilisez un certificat émis par une autorité publique (ou votre PKI d'entreprise). Ne
commitez pas de fichiers PFX : `*.pfx`, `*.pem` et fichiers similaires sont ignorés par `.gitignore`.

Si API Management présente sur `apimBackendHostName` un certificat émis par une autorité **privée**,
fournissez le certificat racine DER encodé en Base64 dans `backendTrustedRootCertificateData` /
`backend_trusted_root_certificate_data`.

## Déployer avec Bicep

1. Copiez et modifiez un fichier de paramètres dans [`infra/bicep/parameters`](infra/bicep/parameters).
2. Prévisualisez, puis déployez :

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

Azure RBAC est cohérent à terme. Si le premier déploiement échoue parce que la passerelle ne peut pas
lire le certificat dans Key Vault, attendez quelques minutes et relancez la même commande.

## Déployer avec Terraform

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars   # modifiez les valeurs ; *.tfvars est ignoré par git
export ARM_SUBSCRIPTION_ID="<subscription-id>"
az login

terraform init        # configurez le bloc backend azurerm dans versions.tf pour un état partagé
terraform plan -out tfplan
terraform apply tfplan
terraform output
```

`.terraform.lock.hcl` est ignoré par git dans cet exemple, car celui-ci a été écrit sans exécuter
`terraform init`. Dans votre propre fork, exécutez `terraform init` une fois, relisez le fichier de
verrouillage et commitez-le pour que tous les pipelines utilisent la même version du provider.

## Valider

1. **Point de terminaison privé** : dans l'instance API Management, *Network* > *Inbound private
   endpoint connections* affiche la connexion à l'état **Approved**. Approuvez-la si elle est
   **Pending**.
2. **Intégrité du backend** :

   ```bash
   az network application-gateway show-backend-health \
     --resource-group rg-contoso-api-prod --name agw-contoso-api-prod \
     --query "backendAddressPools[].backendHttpSettingsCollection[].servers[]"
   ```

   Le serveur doit être `Healthy`. Son adresse est l'IP du point de terminaison privé.
3. **Test de bout en bout avant tout changement DNS** (remplacez l'IP par la sortie
   `appGatewayPublicIpAddress`) :

   ```bash
   curl -sS -o /dev/null -w "%{http_code}\n" \
     --resolve api.contoso.com:443:<appgw-public-ip> \
     https://api.contoso.com/status-0123456789abcdef

   curl -sS --resolve api.contoso.com:443:<appgw-public-ip> \
     -H "Ocp-Apim-Subscription-Key: $APIM_KEY" \
     https://api.contoso.com/<api-path>
   ```

4. **WAF** : une requête comme `https://api.contoso.com/?id=1%27%20OR%20%271%27=%271` doit renvoyer
   403 en mode Prevention et apparaître dans `AGWFirewallLogs`.

## Procédure de bascule

Le point de terminaison privé et le point de terminaison public d'API Management **coexistent** :
déployer cet exemple n'interrompt pas les clients existants.

1. **Réduisez le TTL** de l'enregistrement DNS public du nom d'hôte de l'API (par exemple à
   300 secondes) au moins une durée de TTL précédente avant la bascule.
2. **Testez via la passerelle** avec `curl --resolve` (voir [Valider](#valider)) chaque API
   critique, y compris les charges volumineuses et les téléversements, en surveillant les journaux du
   WAF.
3. **Basculez le DNS public** : faites pointer le nom d'hôte de l'API vers la passerelle
   (enregistrement A vers la sortie `appGatewayPublicIpAddress`, ou CNAME vers un label DNS ou un nom
   Traffic Manager qui vous appartient). Les deux chemins restent fonctionnels pendant la propagation.
4. **Surveillez le trafic direct résiduel** : les journaux de la passerelle API Management dont l'IP
   appelante n'appartient pas au sous-réseau de l'Application Gateway correspondent à des clients qui
   contournent encore le WAF. Vous pouvez appliquer
   [`policies/restrict-to-private-endpoint.xml`](policies/restrict-to-private-endpoint.xml) pour les
   rejeter explicitement.
5. **Désactivez éventuellement l'accès réseau public** sur API Management (étape finale et
   réversible) :

   ```bash
   # Désactiver : seules les requêtes passant par des points de terminaison privés sont acceptées (les autres reçoivent HTTP 403)
   az apim update --name apim-contoso-prod --resource-group rg-contoso-apim-prod \
     --public-network-access false

   # Revenir en arrière si nécessaire
   az apim update --name apim-contoso-prod --resource-group rg-contoso-apim-prod \
     --public-network-access true
   ```

   Cette opération n'est possible que sur une instance existante disposant déjà d'un point de
   terminaison privé. Elle ne modifie pas l'adresse IP sortante d'une instance classique.
6. **Rétablissez le TTL** à sa valeur habituelle une fois le trafic stabilisé.

## Réglage du WAF

- Commencez avec `wafMode = Detection` hors production (comme dans l'exemple `dev`) et conservez
  `Prevention` en production une fois les faux positifs traités.
- Les charges JSON volumineuses, les téléversements de fichiers, le contenu Base64 et les jetons sont
  les sources habituelles de faux positifs pour les API. Privilégiez les **exclusions ciblées** (un
  en-tête, un cookie ou un argument pour une règle donnée) ou les remplacements de règles plutôt que
  la désactivation de groupes de règles entiers. Un exemple d'exclusion commenté est fourni dans les
  deux implémentations.
- Bot Manager classe les clients HTTP génériques et les SDK comme *unknown bots* avec l'action par
  défaut *Log*, ce qui convient aux consommateurs d'API. Consultez `AGWFirewallLogs` avant de modifier
  les actions.
- Exemples de requêtes (tables spécifiques aux ressources) :

  ```kusto
  AGWFirewallLogs
  | where TimeGenerated > ago(24h)
  | summarize hits = count() by RuleId, Action
  | order by hits desc

  AGWAccessLogs
  | where TimeGenerated > ago(1h)
  | summarize requests = count() by HttpStatus
  ```

- Lors d'un changement de version des ensembles de règles, réappliquez les remplacements de règles et
  les exclusions sur la nouvelle version et validez d'abord dans un environnement de test.

## Dépannage

| Symptôme | Cause probable et correction |
|---|---|
| **502 Bad Gateway**, backend `Unhealthy` | La sonde échoue. Vérifiez que le chemin de la sonde est `/status-0123456789abcdef`, le protocole HTTPS, l'option *pick host name from backend settings* activée, et que `apimBackendHostName` est un nom d'hôte lié à la passerelle API Management. Utilisez *Backend health* pour voir l'erreur exacte. |
| L'intégrité du backend affiche une **IP publique** | DNS : le VNet ne résout pas `<apim>.azure-api.net` vers le point de terminaison privé. Vérifiez le lien de la zone DNS privée, le groupe de zones DNS du point de terminaison privé et les éventuels serveurs DNS personnalisés. |
| Backend `Unhealthy` avec une **erreur de certificat** | Le certificat présenté par API Management ne correspond pas au SNI ou est émis par une autorité privée : corrigez le domaine personnalisé sur API Management ou fournissez `backendTrustedRootCertificateData`. |
| Backend `Unhealthy`, **délai d'expiration** | Le NSG de `snet-pe` doit autoriser `snet-appgw` vers TCP 443 ; la connexion du point de terminaison privé doit être **Approved**. |
| Écouteur désactivé, erreur Key Vault dans Resource Health ou Advisor | L'identité n'a pas `Key Vault Secrets User`, le nom du secret est incorrect, le certificat est désactivé ou le pare-feu du coffre bloque la passerelle. La propagation RBAC peut prendre quelques minutes. |
| Le déploiement échoue sur le NSG de `snet-appgw` | Les règles requises `GatewayManager` (65200-65535) et `AzureLoadBalancer` sont absentes ou masquées par une règle de refus. |
| Les clients reçoivent **403** d'API Management après la désactivation de l'accès public | Ils appellent encore API Management directement : migrez-les vers le nom d'hôte de la passerelle ou revenez en arrière avec `--public-network-access true`. |
| Appels légitimes bloqués en **403** par le WAF | Identifiez le `RuleId` dans `AGWFirewallLogs`, puis ajoutez une exclusion ciblée ou passez la stratégie en Detection pendant le réglage. |

## Coûts

Aucun prix n'est indiqué ici car ils varient selon la région, le contrat et dans le temps ; utilisez la
[calculatrice de prix Azure](https://azure.microsoft.com/pricing/calculator/). Principaux postes de
coût :

- **Application Gateway WAF_v2** : un coût horaire fixe plus des unités de capacité. `minCapacity`
  définit la base toujours active ; les règles WAF managées et personnalisées sont incluses dans le
  prix WAF_v2.
- **DDoS IP Protection** (optionnel) : un coût mensuel par IP publique protégée. DDoS Network
  Protection est une alternative lorsque de nombreuses IP publiques doivent être protégées.
- **Point de terminaison privé** : coût horaire plus données entrantes et sortantes traitées.
- **Log Analytics** : ingestion et rétention des journaux d'accès et de pare-feu, qui augmentent avec
  le trafic. Envisagez les transformations d'espace de travail, les plans de table et les paramètres
  de rétention.
- **IP publique** et **zone DNS privée** : faibles coûts fixes.

## Limites

- **Le trafic sortant d'API Management est inchangé.** Le point de terminaison privé est **entrant
  uniquement** ; une instance classique conserve son adresse IP sortante publique, donc les listes
  d'autorisation des backends basées sur celle-ci restent valides.
- **Seul le point de terminaison Gateway** est joignable via le point de terminaison privé. Le portail
  des développeurs et les points de terminaison de gestion ne sont pas couverts.
- **Le plan de contrôle Azure Resource Manager reste public** (portail, CLI, Bicep, Terraform).
  Protégez-le avec Microsoft Entra ID, l'accès conditionnel et un RBAC au moindre privilège.
- Les instances classiques **injectées dans un VNet** ne prennent pas en charge les points de
  terminaison privés entrants. Les passerelles auto-hébergées et les passerelles de workspace ne sont
  pas prises en charge non plus.
- L'accès réseau public ne peut être désactivé **qu'après** la création d'un point de terminaison
  privé, sur une instance existante ; ce n'est volontairement pas automatisé ici.
- API Management voit l'**IP de l'instance Application Gateway** comme IP cliente ; l'IP cliente
  d'origine est transmise dans `X-Forwarded-For`. Revoyez les stratégies basées sur l'IP.
- Un seul écouteur / un seul nom d'hôte. Ajoutez des écouteurs (multi-site) et des stratégies WAF par
  écouteur pour servir plusieurs noms d'hôte ou environnements ; gardez la production et la
  hors-production sur des passerelles distinctes pour limiter le rayon d'impact.
- API Management, Key Vault et le déploiement doivent être dans le **même abonnement** (l'espace de
  travail Log Analytics peut se trouver ailleurs dans le tenant).
- Le modèle Bicep n'attend pas la propagation RBAC (Terraform attend 60 secondes) ; relancez le
  déploiement si la première tentative échoue sur l'accès à Key Vault.
- Le code a été écrit à partir des schémas et de la documentation publiés ; exécutez le
  [workflow de validation](.github/workflows/validate.yml) et un déploiement de test dans votre propre
  abonnement avant toute utilisation en production.

## Structure du dépôt

```text
.
├── .github/workflows/validate.yml   # bicep build/lint, terraform fmt/validate, Checkov
├── docs/apim-hardening.md           # recommandations côté API Management
├── infra/
│   ├── bicep/
│   │   ├── bicepconfig.json         # règles du linter (règles de sécurité en erreur)
│   │   ├── main.bicep
│   │   ├── modules/key-vault-role-assignment.bicep
│   │   └── parameters/{dev,prod}.bicepparam
│   └── terraform/
│       ├── versions.tf  variables.tf  main.tf  network.tf  private-endpoint.tf
│       ├── identity.tf  waf-policy.tf  app-gateway.tf  monitoring.tf  outputs.tf
│       └── terraform.tfvars.example
├── policies/restrict-to-private-endpoint.xml   # stratégie API Management optionnelle
├── CODE_OF_CONDUCT.md  CONTRIBUTING.md  LICENSE  SECURITY.md  SUPPORT.md
├── README.md                        # version anglaise
└── README.fr.md                     # version française
```

Les noms de paramètres correspondent entre les implémentations (`camelCase` en Bicep, `snake_case` en
Terraform), par exemple `apimBackendHostName` / `apim_backend_host_name`.

## Références

- [Se connecter de façon privée à API Management avec un point de terminaison privé entrant](https://learn.microsoft.com/azure/api-management/private-endpoint)
- [Configuration de l'infrastructure Application Gateway (sous-réseau, NSG)](https://learn.microsoft.com/azure/application-gateway/configuration-infrastructure)
- [Terminaison TLS avec des certificats Key Vault](https://learn.microsoft.com/azure/application-gateway/key-vault-certs)
- [Vue d'ensemble des stratégies TLS d'Application Gateway](https://learn.microsoft.com/azure/application-gateway/application-gateway-ssl-policy-overview)
- [Groupes de règles et règles WAF DRS et CRS](https://learn.microsoft.com/azure/web-application-firewall/ag/application-gateway-crs-rulegroups-rules)
- [Règles personnalisées de limitation de débit pour Application Gateway WAF v2](https://learn.microsoft.com/azure/web-application-firewall/ag/rate-limiting-configure)
- [Journaux de diagnostic d'Application Gateway](https://learn.microsoft.com/azure/application-gateway/application-gateway-diagnostics)
- [Azure-Samples/Apim-Samples](https://github.com/Azure-Samples/Apim-Samples) (modèles Application Gateway + API Management associés)

## Contribuer

Ce projet accueille volontiers les contributions et suggestions. La plupart des contributions exigent
que vous acceptiez un Contributor License Agreement (CLA) déclarant que vous avez le droit de nous
accorder, et que vous nous accordez effectivement, les droits d'utiliser votre contribution. Pour plus
de détails, consultez https://cla.opensource.microsoft.com.

Lorsque vous soumettez une pull request, un bot CLA détermine automatiquement si vous devez fournir un
CLA et annote la PR en conséquence (vérification de statut, commentaire). Suivez simplement les
instructions du bot. Vous n'aurez à le faire qu'une seule fois pour l'ensemble des dépôts utilisant
notre CLA.

Ce projet a adopté le [Code de conduite Open Source de Microsoft](https://opensource.microsoft.com/codeofconduct/).
Pour plus d'informations, consultez la [FAQ du Code de conduite](https://opensource.microsoft.com/codeofconduct/faq/)
ou contactez [opencode@microsoft.com](mailto:opencode@microsoft.com) pour toute question ou remarque.

## Marques

Ce projet peut contenir des marques ou logos de projets, produits ou services. L'utilisation autorisée
des marques ou logos Microsoft est soumise aux
[Microsoft's Trademark & Brand Guidelines](https://www.microsoft.com/legal/intellectualproperty/trademarks/usage/general)
et doit les respecter. L'utilisation des marques ou logos Microsoft dans des versions modifiées de ce
projet ne doit pas prêter à confusion ni laisser entendre un parrainage de Microsoft. Toute
utilisation de marques ou logos de tiers est soumise aux politiques de ces tiers.
