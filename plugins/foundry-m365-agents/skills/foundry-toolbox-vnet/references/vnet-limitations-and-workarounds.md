# Limites VNet / Foundry privé et contournements éprouvés

Cette référence fait la séparation stricte entre ce qui **fonctionne**, ce qui **ne fonctionne pas** et les **contournements éprouvés en production/E2E** lorsqu'un projet Microsoft Foundry est isolé (`publicNetworkAccess: Disabled` + injection VNet).

## 1. Matrice : ce qui marche vs ce qui ne marche PAS en VNet

| Capacité / Outil | Statut en Foundry privé (VNet) | Flux réseau / condition | Source & certitude |
| --- | --- | --- | --- |
| **Appel à la toolbox Foundry depuis un agent** | **Fonctionne** | Via le Private Endpoint du projet Foundry | `[DOCUMENTÉ]` [Network isolation for a toolbox](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/toolbox-network-isolation) (nov. 2026) |
| **Outil MCP, OpenAPI, A2A dans une toolbox** | **Fonctionne (sous condition)** | Sort via le sous-réseau délégué (`snet-agent`). **Exige un capability host au niveau du projet Foundry** (un capability host au niveau du compte ne suffit pas ; sans lui, échec `name or host unknown`). | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) |
| **Foundry IQ (AI Search) et File Search dans une toolbox** | **Fonctionne** | Via Private Endpoint. Les vector stores créés avant activation VNet (hors BYO) doivent être recréés. | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) |
| **Web Search / Code Interpreter** | **Fonctionne** | Endpoints publics gérés Microsoft / backbone Microsoft | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) |
| **Fabric IQ dans une toolbox** | **Partiel** | Via intégration MCP ; dépend de l'item Fabric et de sa config réseau | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) |
| **Work IQ dans une toolbox Foundry** | **NE MARCHE PAS** | Explicitement non supporté dans les projets isolés réseau | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) + `[PROUVÉ]` ADR-005 / déploiement entreprise |
| **Browser Automation dans une toolbox** | **NE MARCHE PAS** | Non supporté en projet isolé | `[DOCUMENTÉ]` `toolbox-network-isolation` (nov. 2026) |
| **Appels HTTP/MCP depuis le code d'un agent hébergé** | **Fonctionne (sans capability host projet)** | En Basic Agent Setup, les requêtes HTTP du conteneur sortent directement de `snet-agent` vers les Private Endpoints, ACA interne et le pare-feu hub | `[PROUVÉ]` tests E2E réseau entreprise (33/33 contrôles OK) |
| **Activation VNet après création du compte Foundry** | **NE MARCHE PAS** | `networkInjections` est figé à la création : il faut supprimer et purger le compte avant de réutiliser le sous-réseau | `[PROUVÉ]` ADR-005 & `infra/README.md` |
| **`azd deploy` (`remoteBuild`) ou `az acr build` sur ACR privé** | **NE MARCHE PAS** | Échec `client with IP ... is not allowed access` même avec `networkRuleBypassAllowedForTasks: true` ; ajouter une règle IP sur ACR Premium sans export échoue avec `DisableExport_PublicNetworkAccessMustBeDisabled` | `[PROUVÉ]` déploiement E2E sur ACR privé |
| **Publication M365/Teams via le portail Foundry** | **NE MARCHE PAS** | Non supportée sur un projet privé ; utiliser l'API REST depuis le VNet (ou fenêtre IP tracée) | `[DOCUMENTÉ]` [Publish agents to M365 and Teams](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/publish-copilot-virtual-network) (déc. 2026) + `[PROUVÉ]` |
| **Pull d'image depuis ACR privé par Foundry** | **Fonctionne** | Via Private Endpoint ACR + rôle `AcrPull` (ou `Container Registry Repository Reader` en mode ABAC) sur l'identité managée du **projet** (pas l'identité de l'agent). Projets créés après juin 2026. | `[DOCUMENTÉ]` [Deploy hosted agent with private ACR](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/deploy-hosted-agent-private-azure-container-registry) (déc. 2026) + `[PROUVÉ]` |
| **Création d'un environnement ACA interne sans sortie fonctionnelle** | **NE MARCHE PAS** | Les sondes de santé du Load Balancer interne échouent et l'environnement reste définitivement injoignable ; recréation obligatoire | `[PROUVÉ]` déploiement E2E réseau |

## 2. Contournement n° 1 — Work IQ en mode direct PKCE (sans toolbox)

Puisque l'outil Work IQ en toolbox Foundry est indisponible en projet isolé (`[DOCUMENTÉ]`) et que `UserEntraToken` échoue derrière Teams (`[PROUVÉ]`), la parade validée consiste à passer l'agent en **mode direct** (`WORKIQ_MODE=direct`) (`[PROUVÉ]`).

### Mécanisme validé (`[PROUVÉ]`)

1. **Appels MCP directs depuis le code de l'agent** : le conteneur dans `snet-agent` appelle directement `https://workiq.svc.cloud.microsoft/mcp` (et les serveurs MCP Agent 365 si requis) en Streamable HTTP JSON-RPC, en passant par le pare-feu hub (FQDN autorisés en sortie HTTPS 443, sans inspection TLS).
2. **Acquisition du jeton utilisateur délégué (OAuth2 PKCE S256)** :
   - La passerelle MCP sur ACA expose deux routes légères : `/workiq/login` (démarre le flux PKCE) et `/workiq/callback` (échange le code contre les jetons Entra).
   - L'agent génère un lien signé contenant un `state` HMAC lié à l'`oid` et au `tid` vérifiés de l'activité Teams (TTL 10 min, nonce à usage unique anti-rejeu).
   - Le `refresh_token` obtenu est chiffré en **AES-GCM** (avec AAD = `oid` utilisateur) et stocké/relayé vers le stockage d'état de l'agent ; le secret client Entra reste dans Key Vault (jamais dans le code ni les logs).
3. **Contrainte réseau d'accessibilité du login** : si la passerelle ACA est en mode interne (sans exposition publique), `/workiq/login` et `/workiq/callback` ne sont joignables que depuis le réseau d'entreprise (VPN/poste interne) ou via l'ingress HTTPS d'entreprise (ex. APIM / Application Gateway) (`[PROUVÉ]` / `[DÉDUIT]`).

## 3. Contournement n° 2 — Passerelle MCP métier sur ACA dans le VNet

Pour les outils métier (ITSM, ERP, CRM), au lieu de déclarer un outil MCP dans une toolbox Foundry :

- Déployer une **passerelle MCP dédiée sur Azure Container Apps** dans `snet-aca` (environnement ACA interne, `ingress.external: true` pour être joignable depuis le reste du VNet — voir piège ci-dessous) (`[PROUVÉ]`).
- L'agent hébergé appelle la passerelle directement en HTTP/JSON-RPC depuis `snet-agent` à travers le VNet (résolution DNS privée sur le domaine par défaut ACA → `staticIp` du Load Balancer interne) (`[PROUVÉ]`).
- Avantages cumulés (`[PROUVÉ]` ADR-006) :
  - **Aucun capability host projet requis** en Basic Agent Setup.
  - **Double preuve d'identité** (jeton Entra de l'identité d'agent + en-tête utilisateur signé HMAC dérivé de l'activité Teams vérifiée), là où une toolbox ne transmet pas l'identité Teams.
  - **Contrôle de rôle et filtrage métier côté serveur**, hors de portée du LLM.

> **Piège ACA interne (`[PROUVÉ]`)** : dans Bicep sur un environnement ACA avec `vnetConfiguration.internal: true`, la Container App doit déclarer `ingress.external: true`. La valeur `external: false` restreint le trafic aux applications du **même** environnement ACA et bloque les appels en provenance de `snet-agent` !

## 4. Contournement n° 3 — Build et déploiement avec ACR privé

Comme `azd deploy` (`remoteBuild`) et `az acr build` (quick run) échouent sur un ACR avec `publicNetworkAccess: Disabled` (`[PROUVÉ]`) :

1. **ACR Task persistante avec identité managée** (`[PROUVÉ]`) :
   - Créer une tâche ACR (`az acr task create`) dotée d'une identité managée système (`--assign-identity`) à laquelle on attribue `AcrPush` sur le registre.
   - Associer les identifiants de la tâche au registre : `az acr task credential add --use-identity '[system]'`.
   - Décrire le build dans un fichier YAML de tâche (`acr-build-task.yaml`) et lancer `az acr task run` avec le contexte local ou dépôt.
2. **Alternative CI/CD** : exécuter le build Docker (`docker build && docker push` ou `azd up` / `azd deploy`) depuis un **runner auto-hébergé** (GitHub Actions / Azure DevOps) ou un poste de rebond placé dans le VNet (`[DOCUMENTÉ]` déc. 2026).
3. **Déploiement de la version d'agent par API REST** (`[PROUVÉ]`) :
   - Appeler `POST {project_endpoint}/agents/<nom>/versions?api-version=v1` avec l'image fraîchement poussée dans l'ACR privé, puis `PATCH {project_endpoint}/agents/<nom>?api-version=v1` pour activer la version.
   - **Ne pas oublier le RBAC** : contrairement à `azd deploy`, l'API REST n'attribue pas automatiquement `Foundry User` (`Azure AI User`) à l'identité d'agent nouvellement créée. Récupérer son `principalId`, le renseigner dans l'environnement (`AGENT_IDENTITY_PRINCIPAL_ID`) et relancer le provisionnement RBAC (`[PROUVÉ]`).

## 5. Accès au plan de données privé pendant l'exploitation

Avec `publicNetworkAccess: Disabled` sur le compte Foundry, toute opération de gestion, d'invocation (`pilot_status`) ou de publication échoue depuis un poste externe (`[PROUVÉ]` / `[DOCUMENTÉ]`). Deux options :

- **Nominal (recommandé en production)** : exécuter `azd`, les scripts de déploiement et les sondes depuis un runner CI/CD privé, un poste VPN connecté au hub ou un Bastion/jumpbox ayant accès au DNS privé du spoke (`[DOCUMENTÉ]` / `[PROUVÉ]`).
- **Exception transitoire tracée (installation / dépannage)** : ouvrir une fenêtre IP unitaire **uniquement sur le compte Foundry** (`publicNetworkAccess: Enabled`, `networkAcls.defaultAction: Deny`, `ipRules: [<ip-opérateur>]`), déployer/publier, puis refermer immédiatement (`publicNetworkAccess: Disabled`) (`[PROUVÉ]`). Ne jamais laisser cette ouverture permanente.
