# Topologie réseau privée, DNS privé et pare-feu hub

Cette référence synthétise la topologie spoke/hub, le plan d'adressage, la résolution DNS privée et l'allowlist de pare-feu **validés de bout en bout** sur un déploiement isolé (`[PROUVÉ]`).

## 1. Découpage du VNet spoke (exemple `10.150.0.0/22`)

| Sous-réseau | Taille min / reco | Délégation | Règles & particularités | Statut |
| --- | --- | --- | --- | --- |
| `snet-agent` | `/27` min, **`/24` reco** | `Microsoft.App/environments` | Injection Agent Host Foundry (`networkInjections`, `scenario: 'agent'`, `useMicrosoftManagedNetwork: false`). **1 seul compte Foundry par sous-réseau.** Plage RFC 1918 ou RFC 6598. | `[DOCUMENTÉ]` / `[PROUVÉ]` |
| `snet-pe` | `/26` | Aucune | Private Endpoints (Foundry, ACR, Key Vault, Blob, AI Search). `privateEndpointNetworkPolicies: NetworkSecurityGroupEnabled`, `defaultOutboundAccess: false`. **Ne jamais utiliser `192.168.0.0/24`** (plage interne réservée aux agents hébergés). | `[PROUVÉ]` |
| `snet-aca` | `/27` | `Microsoft.App/environments` | Environnement Azure Container Apps interne hébergeant la passerelle MCP métier et les jobs de sonde réseau (`defaultOutboundAccess: false`). | `[PROUVÉ]` |
| `snet-apim` *(optionnel)* | `/27` | Aucune | API Management en mode interne/externe si la phase 2 est activée. Nécessite sa **propre table UDR** conservant le plan de contrôle `ApiManagement` en sortie directe vers `Internet`. | `[DOCUMENTÉ]` / `[PROUVÉ]` |

### Routage sortant (`UDR`) et absence d'hairpin

- Sur `snet-agent` et `snet-aca` : une route par défaut `0.0.0.0/0` vers l'IP privée du pare-feu hub (`nextHopType: VirtualAppliance`), avec `disableBgpRoutePropagation: true` et `defaultOutboundAccess: false` (`[PROUVÉ]`).
- Les routes système du VNet et du peering restent plus spécifiques que `0.0.0.0/0` : le trafic vers les Private Endpoints dans `snet-pe` et vers le Load Balancer interne ACA dans `snet-aca` reste intra-spoke sans repasser par le pare-feu hub (`[PROUVÉ]`).
- **SNAT côté Azure Firewall** : configurer `privateRanges: ['255.255.255.255/32']` (ou la politique SNAT équivalente du pare-feu d'entreprise) lorsque des flux inter-VNet traversent le pare-feu vers un Load Balancer interne ACA, afin d'éviter l'asymétrie de route de retour (`[PROUVÉ]` sur le lab hub).

## 2. Zones DNS privées (modes `create` / `existing` / `policy`)

Les noms de zones Azure suivent la forme `privatelink.<suffixe>`. Prévoir trois modes de gestion dans l'IaC Bicep/Terraform pour s'intégrer à n'importe quelle landing zone (`[PROUVÉ]`) :
- **`create`** : le spoke crée ses propres zones DNS privées et leurs liens VNet (lab / environnement autonome).
- **`existing`** : le spoke référence les zones centralisées existantes (hub DNS d'entreprise) et y enregistre ses enregistrements A.
- **`policy`** : aucune création de zone ni d'enregistrement par le spoke ; une Azure Policy centralisée enregistre automatiquement les Private Endpoints.

| Service cible | Préfixe de zone DNS privée | Suffixe de domaine (former `privatelink.<suffixe>`) | Remarque |
| --- | --- | --- | --- |
| Microsoft Foundry (AI Services) | `privatelink` | `cognitiveservices.azure.com`, `openai.azure.com`, `services.ai.azure.com` | Les 3 zones sont requises pour les endpoints Account, OpenAI et Project (`[DOCUMENTÉ]` / `[PROUVÉ]`) |
| Azure Container Registry (ACR) | `privatelink` | `azurecr.io` | Pull privé des images par le runtime Foundry (`[PROUVÉ]`) |
| Azure Key Vault | `privatelink` | `vaultcore.azure.net` | Secrets passerelle MCP / PKCE (`[PROUVÉ]`) |
| Azure Storage (Blob) | `privatelink` | `blob.core.windows.net` | État de la passerelle MCP en mode isolé (`[PROUVÉ]`) |
| Azure AI Search *(si utilisé)* | `privatelink` | `search.windows.net` | Foundry IQ privé (`[DOCUMENTÉ]` / `[PROUVÉ]`) |
| ACA interne (passerelle MCP) | *(domaine ACA)* | `<defaultDomain>` de l'environnement ACA | Zone privée dédiée avec enregistrements A `@` et `*` pointant vers `staticIp` de l'environnement ACA (`[PROUVÉ]`) |
| APIM interne *(phase 2)* | *(hôte APIM)* | `<my-apim>.azure-api.net` | Enregistrement A vers l'IP privée APIM (`[DÉDUIT]` / `[PROUVÉ]` en Bicep) |

## 3. Allowlist pare-feu hub validée (HTTPS TCP 443, sans inspection TLS)

En mode entreprise zéro-sortie Internet directe, **aucune inspection TLS** ne doit être appliquée sur les flux d'identité Entra, Foundry ou Bot Framework (épinglage / erreurs de certificat) (`[PROUVÉ]` / `[DOCUMENTÉ]`).

Les règles applicatives suivantes ont été vérifiées dans les logs `AZFWApplicationRule` lors d'un déploiement E2E complet (`[PROUVÉ]`) :

| Groupe fonctionnel | FQDNs à autoriser (TCP 443) | Justification |
| --- | --- | --- |
| **Entra ID / Identité** | `login.microsoftonline.com`, `*.login.microsoftonline.com`, `login.microsoft.com`, `*.login.microsoft.com`, `*.identity.azure.net` | Validation JWKS, émission de jetons Managed Identity / Agent Identity, PKCE |
| **Azure Monitor / App Insights** | `*.in.applicationinsights.azure.com`, `*.livediagnostics.monitor.core.windows.net`, `settings.sdk.monitor.azure.com`, `dc.services.visualstudio.com` | Télémétrie et traces applicatives (attention : `*.livediagnostics.monitor.azure.com` selon région) |
| **Bot Framework / Teams** | `login.botframework.com`, `api.botframework.com`, `smba.trafficmanager.net` | Validation et réponses d'activités Teams / notifications proactives |
| **Work IQ / Agent 365** *(si mode direct)* | `workiq.svc.cloud.microsoft`, `agent365.svc.cloud.microsoft`, `graph.microsoft.com` | Appels MCP directs et résolution d'identité utilisateur |
| **Plateforme ACA sous UDR** | `mcr.microsoft.com`, `*.data.mcr.microsoft.com`, `packages.aks.azure.com`, `acs-mirror.azureedge.net` | Démarrage et gestion des nœuds/conteneurs de l'environnement ACA interne |
| **Métriques/logs nœuds ACA** *(piège vécu !)* | `*.prod.warm.ingest.monitor.core.windows.net`, `gcs.prod.monitoring.core.windows.net`, `*.prod.microsoftmetrics.com` | Initialement bloqués par le pare-feu ; à ajouter pour que les logs/métriques système ACA remontent proprement (`[PROUVÉ]`) |

### Flux observés bloqués SANS impact fonctionnel (à garder refusés) (`[PROUVÉ]`)

Lors des tests E2E, les appels suivants ont été vus en `Deny` dans `AZFWApplicationRule` sans dégrader ni l'agent ni la passerelle :
- `management.azure.com`, `<region>.ext.azurecontainerapps.dev`, `*.blob.core.windows.net` (car accès via PE privé), `*.azureedge.net`.

### Règle réseau vers le système métier sur site

- Ajouter une **règle réseau** (`AZFWNetworkRule`) autorisant uniquement `snet-aca` (et non `snet-agent` directement) vers l'IP/CIDR du système métier (ITSM sur site via VPN/ExpressRoute) sur **TCP 443** (`[PROUVÉ]` / `[DÉDUIT]`).

## 4. Laboratoire hub et protocole de sonde réseau (`job-netprobe`)

Avant tout déploiement en landing zone de production, valider la topologie dans un **hub de test jetable** (VNet hub + Azure Firewall Standard + peering bidirectionnel + simulateur de système métier privé) (`[PROUVÉ]`).

Déployer un **Container Apps Job** éphémère (`job-netprobe`) dans `snet-aca` exécutant les contrôles suivants avant de tester le code métier (`[PROUVÉ]`) :

1. **Résolution DNS privée** : vérifier que Foundry, ACR, Key Vault, Blob et la passerelle MCP résolvent vers des IP privées RFC 1918 (`10.x.x.x`) dans `snet-pe` / `snet-aca` — jamais vers une IP publique.
2. **Connectivité interne** : `GET https://<mcp-interne>/healthz` → HTTP 200.
3. **Connectivité vers le système métier via le hub** : sonde TLS 443 vers le backend simulé/site → HTTP 200.
4. **Filtrage sortant positif et négatif** :
   - FQDNs autorisés (`login.microsoftonline.com`, `workiq.svc.cloud.microsoft`) → handshake TLS OK.
   - FQDNs Internet non autorisés (`example.com`, `pypi.org`, `github.com`) → **refusés** par le pare-feu hub (`Deny` vérifié dans `AZFWApplicationRule`).
5. **Invocations agent via Private Endpoint** : sondes applicatives (`pilot_status`, modèle, base de connaissance, Work IQ, `itsm_e2e`) → toutes vertes.
6. **Observabilité** : vérifier l'arrivée des traces dans Application Insights et l'absence de `Deny` bloquant dans les logs Firewall.
