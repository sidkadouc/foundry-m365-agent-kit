---
name: foundry-toolbox-vnet
description: Concevoir, configurer et déployer des Microsoft Foundry toolboxes et des agents hébergés en mode entreprise isolé (VNet, Foundry privé, private endpoint, zones DNS privées, pare-feu hub, Network Security Perimeter NSP, enable_m365_public_endpoint, Azure Bot Service, connexions OAuth2 et UserEntraToken, allowed_tools, version par défaut, contournements ACA et mode direct PKCE).
---

# Foundry Toolboxes & Réseau Entreprise (VNet / Privé)

Cette compétence couvre les décisions d'architecture, pièges réels et contournements vérifiés pour associer **Microsoft Foundry** (toolboxes, connexions distantes, agents prompt et hébergés) à une **isolation réseau d'entreprise** (VNet, Private Endpoints, DNS privé, pare-feu hub, NSP, exposition Teams / Microsoft 365).

Pour le cycle standard hors contraintes VNet (création de projet public, `azd deploy` classique, déploiement de modèles, évaluation), déléguer au skill `microsoft-foundry`.

## Légende de certitude

Chaque affirmation critique porte une étiquette explicite :
- **`[PROUVÉ]`** : comportement observé et validé en déploiement réel ou test E2E.
- **`[DOCUMENTÉ]`** : documentation officielle Microsoft Learn (vérifiée en décembre 2026).
- **`[DÉDUIT]`** : conséquence architecturale raisonnée lorsque le point n'a pas été directement mesuré.

## Arbre de décision rapide

1. **Quel type d'agent consomme les outils ?**
   - **Agent prompt (`kind: prompt`)** : Foundry gère la boucle d'appel MCP, l'approbation (`require_approval`) et le flux de consentement `oauth_consent_request` (`[PROUVÉ]`).
   - **Agent hébergé (`kind: hosted`, protocole Activity Teams/M365)** : le code applicatif appelle directement la toolbox ou le serveur cible ; Foundry ne propage pas l'identité utilisateur Teams vers une toolbox MCP d'un agent publié (`[PROUVÉ]`).
2. **Le projet Foundry est-il isolé réseau (`publicNetworkAccess: Disabled` + injection VNet) ?**
   - **Non (mode public / démo)** : toolboxes Work IQ / MCP possibles via connexion `OAuth2`, stockage protégé par **Network Security Perimeter (NSP)** si une stratégie Azure bloque l'accès public au stockage (`[PROUVÉ]`).
   - **Oui (mode entreprise VNet)** :
     - **Décision irréversible** : l'injection VNet Agent Host (`networkInjections`) doit être activée **dès la création** du compte Foundry ; elle ne peut pas être ajoutée après coup (`[PROUVÉ]`).
     - **Work IQ dans une toolbox Foundry n'est PAS supporté** dans un projet isolé (`[DOCUMENTÉ]` / `[PROUVÉ]`). Contourner par le **mode direct PKCE** depuis le code de l'agent (`[PROUVÉ]`).
     - **Outils métier / ITSM** : passer par une **passerelle MCP sur Azure Container Apps (ACA)** dans le VNet (voir le skill `mcp-business-gateway`) plutôt qu'une toolbox Foundry si l'identité utilisateur Teams ou un filtrage serveur strict est requis (`[PROUVÉ]`).
     - **Build d'image sur ACR privé** : `azd deploy` et `az acr build` échouent ; utiliser une **ACR Task avec identité managée** (ou un runner dans le VNet) puis l'API REST Foundry (`[PROUVÉ]` / `[DOCUMENTÉ]`).
3. **Comment Microsoft 365 / Teams atteint-il un agent hébergé dans un Foundry privé ?**
   - M365 ne supporte pas Private Link pour les agents (`[DOCUMENTÉ]`).
   - Voie directe recommandée : **`enable_m365_public_endpoint: true`** sur la route Activity uniquement (filtrage IP géré par Foundry + authentification Bot Service/Entra), tout en gardant le plan de contrôle et les autres protocoles privés (`[DOCUMENTÉ]` / `[PROUVÉ]`).
   - Alternative si toute exception publique sur Foundry est refusée par la sécurité : **API Management (APIM)** en frontal dans un sous-réseau dédié (`[DÉDUIT]` / `[PROUVÉ]` en Bicep).

## Workflow opérationnel recommandé (mode entreprise)

Suivre strictement ces 5 phases pour éviter les impasses irréversibles (`[PROUVÉ]`) :

### Phase 1 — Figer le plan d'adressage et le mode DNS (avant le 1er provisionnement)
- Réserver dans le spoke (plage RFC 1918 `10.x.x.x`, **jamais `192.168.0.0/24`**) :
  - `snet-agent` (`/24` recommandé, `/27` min, délégué `Microsoft.App/environments`, 1 compte Foundry max) ;
  - `snet-pe` (`/26`, Private Endpoints + NSG actif, `defaultOutboundAccess: false`) ;
  - `snet-aca` (`/27`, délégué `Microsoft.App/environments`, passerelle MCP + job de sonde) ;
  - `snet-apim` (`/27`, optionnel phase 2, table UDR dédiée).
- Choisir le mode de zones DNS privées : `create` (autonome), `existing` (hub DNS central) ou `policy` (Azure Policy).
- Vérifier que le pare-feu hub autorise les FQDNs requis en HTTPS 443 **sans inspection TLS** avant de créer l'environnement ACA.

### Phase 2 — Provisionner Foundry privé, PE et passerelle ACA
- Créer le compte Foundry avec `publicNetworkAccess: Disabled` et `networkInjections` (`scenario: 'agent'`, `useMicrosoftManagedNetwork: false`).
- Vérifier le rôle **`AcrPull`** (ou `Container Registry Repository Reader` en mode ABAC) sur l'**identité managée du projet Foundry** (et non l'identité de l'agent).
- Créer la Container App passerelle dans l'environnement ACA interne avec **`ingress.external: true`** et la zone DNS privée du domaine ACA pointant vers `staticIp`.

### Phase 3 — Construire les images et publier la version d'agent
- Sur ACR privé, exécuter le build via **ACR Task avec identité managée (`AcrPush`)** ou depuis un runner CI/CD dans le VNet (`[PROUVÉ]` / `[DOCUMENTÉ]`).
- Publier la version via `POST {project_endpoint}/agents/<nom>/versions?api-version=v1`, puis `PATCH` pour activer la version et `enable_m365_public_endpoint: true`.
- Attribuer le rôle **`Foundry User`** (ex-`Azure AI User`, par GUID) à l'identité d'agent créée si `azd deploy` n'a pas été utilisé (`[PROUVÉ]`).

### Phase 4 — Configurer les toolboxes (si hors mode isolé ou outils compatibles VNet)
- Créer les connexions `RemoteTool` en **`OAuth2`** (éviter `UserEntraToken` pour les serveurs custom et derrière Teams/Bot Service).
- Restreindre chaque outil MCP au moindre privilège via `allowed_tools`.
- Promouvoir explicitement **`default_version`** par `PATCH {project_endpoint}/toolboxes/<nom>?api-version=v1` après chaque création de version (`[PROUVÉ]` / `[DOCUMENTÉ]`).

### Phase 5 — Valider le réseau AVANT d'accuser le code de l'agent
- Lancer une sonde (`job-netprobe`) dans `snet-aca` : résolution DNS → IP privées, `/healthz` passerelle MCP, connectivité système métier via hub, FQDNs autorisés vs bloqués (`example.com`, `pypi.org`).
- Inspecter `AZFWApplicationRule` / `AZFWNetworkRule` et Application Insights avant d'ouvrir une investigation applicative (`[PROUVÉ]`).

## Pièges critiques à retenir avant d'agir

| Piège | Impact réel | Parade |
| --- | --- | --- |
| Oublier `PATCH .../toolboxes/<nom>` avec `default_version` | L'endpoint sans version continue de servir l'ancienne liste d'outils (`[PROUVÉ]` / `[DOCUMENTÉ]`) | Promouvoir explicitement `default_version` après chaque `POST .../versions` |
| Utiliser `UserEntraToken` pour un serveur MCP custom ou derrière Bot Service | Refusé sur un serveur custom (allowlist Microsoft) et échoue derrière Teams (`getuseraccesstoken`) (`[PROUVÉ]`) | Préférer `OAuth2` (ou `AgentOnBehalfOfUser` en preview avec `AgentBlueprint`) ; sur agent hébergé, préférer l'appel direct |
| Ajouter le VNet après création du compte Foundry | Impossible en place : il faut recréer et purger le compte (`[PROUVÉ]`) | Décider public vs isolé **avant** le premier `azd provision` |
| Appeler des outils externes depuis une toolbox en VNet sans capability host projet | Échec réseau (`name or host unknown`) (`[DOCUMENTÉ]`) | Provisionner un capability host au niveau **projet**, ou appeler les API/MCP depuis le code de l'agent hébergé |
| Sous-réseau Private Endpoints en `192.168.0.0/24` | Collision avec la plage interne des agents hébergés (`[PROUVÉ]`) | Allouer le spoke en `10.x.x.x` (RFC 1918) |
| Créer un environnement ACA interne sans route sortante fonctionnelle | Environnement définitivement injoignable (sondes LB KO) (`[PROUVÉ]`) | Vérifier le routage hub/pare-feu et la table UDR avant provisionnement ACA |
| Contourner `azd deploy` via l'API REST sans attribuer le rôle RBAC agent | L'identité d'agent n'a pas le rôle `Foundry User` (`Azure AI User`) → 401 sur le modèle (`[PROUVÉ]`) | Renseigner l'identifiant principal de l'identité d'agent et relancer le provisionnement RBAC |
| Laisser ouverte la fenêtre IP temporaire sur Foundry | Exposition durable du plan de données privé (`[PROUVÉ]`) | Refermer `publicNetworkAccess: Disabled` dès la fin du déploiement/publication REST |

## Vérifications rapides avant validation (`[PROUVÉ]`)

Avant de déclarer un environnement isolé prêt pour Teams / M365, confirmer ces 6 points :
- **DNS privé** : depuis `snet-aca`, Foundry, ACR, Key Vault, Blob et la passerelle MCP résolvent vers des IP `10.x.x.x` (zéro résolution publique).
- **Pare-feu hub** : les FQDNs autorisés (Entra, Bot Framework, App Insights, Work IQ direct, métriques ACA) passent en TCP 443 sans inspection TLS ; `example.com` et `pypi.org` apparaissent en `Deny` dans `AZFWApplicationRule`.
- **RBAC complet** : `AcrPull` sur l'identité managée du **projet** Foundry ; `Foundry User` (GUID) sur l'identité de l'**agent** ; `Storage Blob Data Contributor` (grain conteneur) + `Key Vault Secrets User` sur l'identité managée de la passerelle ACA.
- **Route Activity Teams** : `enable_m365_public_endpoint: true` appliqué par `PATCH` REST et manifeste publié par API REST, tandis que le compte Foundry reste à `publicNetworkAccess: Disabled`.
- **Fenêtre IP refermée** : aucune règle IP temporaire résiduelle sur le compte Foundry.
- **Toolboxes (hors mode isolé)** : `default_version` promue et `allowed_tools` vérifié par `tools/list`.

## Cartographie des guides détaillés

Charger uniquement le fichier de référence correspondant à la phase en cours :

| Besoin | Guide à charger |
| --- | --- |
| Créer/versionner une toolbox, `default_version`, `allowed_tools`, choisir `OAuth2` vs `UserEntraToken` vs `AgentOnBehalfOfUser`, prompt vs hosted | [Toolboxes, versions et connexions](references/toolboxes-versions-and-connections.md) |
| Savoir exactement ce qui marche ou échoue en Foundry privé, contourner Work IQ (mode direct PKCE), passerelle ACA, build ACR privé | [Limites VNet et contournements éprouvés](references/vnet-limitations-and-workarounds.md) |
| Dimensionner les sous-réseaux, zones DNS privées (`create`/`existing`/`policy`), allowlist pare-feu hub validée et sonde `job-netprobe` | [Topologie réseau privée, DNS et pare-feu hub](references/private-network-dns-and-hub.md) |
| Protéger Blob/Key Vault via NSP (`SecuredByPerimeter`, `Enforced`), publier Teams via `enable_m365_public_endpoint`, arbitrer APIM phase 2 | [NSP, exposition M365/Teams et arbitrage APIM](references/nsp-and-m365-ingress.md) |
| Suivre la séquence complète de déploiement entreprise et le tableau de diagnostic symptôme → cause réseau | [Checklist de déploiement entreprise](references/enterprise-deployment-checklist.md) |

## Compétences associées

- **`mcp-business-gateway`** : implémentation complète de la passerelle MCP sur ACA (double preuve d'identité, stockage Blob + NSP, idempotence, migration bouchon → API réelle).
- **`microsoft-foundry`** : création de projets Foundry standard, déploiement de modèles, `azd`, routines et évaluation.
