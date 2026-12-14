# Checklist de déploiement entreprise (Foundry privé + VNet)

Cette checklist décrit la séquence exacte validée en déploiement E2E pour livrer un agent hébergé Foundry et sa passerelle MCP dans un VNet isolé, puis diagnostiquer les incidents réseau sans perdre de temps à accuser le code de l'agent (`[PROUVÉ]`).

## 1. Pré-requis irréversibles (avant le premier provisionnement)

- [ ] **Choisir la topologie dès le jour 0** : l'injection VNet Agent Host (`networkInjections`) ne peut pas être ajoutée après création du compte Foundry (`[PROUVÉ]`).
- [ ] **Vérifier le plan d'adressage** :
  - `snet-agent` en `/24` recommandé (`/27` min), délégué `Microsoft.App/environments`, **dédié à ce seul compte Foundry** (`[DOCUMENTÉ]` / `[PROUVÉ]`).
  - `snet-pe` hors `192.168.0.0/24` (`[PROUVÉ]`).
  - `snet-aca` en `/27`, délégué `Microsoft.App/environments` (`[PROUVÉ]`).
- [ ] **Valider la sortie pare-feu hub AVANT de créer l'environnement ACA** : un environnement ACA interne créé sans route sortante fonctionnelle devient définitivement injoignable et doit être recréé (`[PROUVÉ]`).
- [ ] **Décider le mode DNS privé** : `create` (lab autonome), `existing` (zones hub existantes) ou `policy` (Azure Policy centrale) (`[PROUVÉ]`).
- [ ] **Désactiver les toolboxes Work IQ** en mode isolé et prévoir `WORKIQ_MODE=direct` si Work IQ est au périmètre (`[DOCUMENTÉ]` / `[PROUVÉ]`).

## 2. Séquence de provisionnement et déploiement (`[PROUVÉ]`)

### Étape A — Provisionnement infrastructure (`azd provision` / Bicep)

1. Provisionner le spoke (VNet, sous-réseaux, NSG, UDR vers le pare-feu hub, peering hub).
2. Provisionner les zones DNS privées (si mode `create`) et les ressources PaaS avec `publicNetworkAccess: Disabled` (Foundry, ACR Premium, Key Vault, Blob Storage, AI Search si applicable) + leurs Private Endpoints dans `snet-pe`.
3. Provisionner l'environnement ACA interne (`vnetConfiguration.internal: true`), sa zone DNS privée (`@` et `*` → `staticIp`) et la passerelle MCP (`ingress.external: true`).
4. Vérifier les rôles RBAC de base :
   - **Identité managée du projet Foundry** → `AcrPull` (ou `Container Registry Repository Reader` en mode ABAC) sur l'ACR privé (`[DOCUMENTÉ]` / `[PROUVÉ]`).
   - **Identité managée de la passerelle ACA** → `Storage Blob Data Contributor` sur le conteneur d'état et `Key Vault Secrets User` sur Key Vault (`[PROUVÉ]`).

### Étape B — Build d'image sur ACR privé (sans `azd deploy`)

Ne pas lancer `azd deploy` ni `az acr build` si l'ACR a `publicNetworkAccess: Disabled` (`[PROUVÉ]`) :

1. Créer/mettre à jour la tâche ACR persistante (`acr-build-task.yaml`) avec identité managée système (`AcrPush`) et `az acr task credential add --use-identity '[system]'` (`[PROUVÉ]`), **ou** lancer le build depuis un runner CI/CD privé dans le VNet (`[DOCUMENTÉ]`).
2. Construire et pousser successivement :
   - l'image de la passerelle MCP (`mcp-gateway:<tag>`), puis mettre à jour la révision ACA ;
   - l'image de l'agent hébergé (`hosted-agent:<tag>`).

### Étape C — Déploiement de l'agent via API REST et rattrapage RBAC

Depuis le VNet (runner/VPN) ou pendant la fenêtre IP temporaire tracée sur le compte Foundry uniquement (`[PROUVÉ]`) :

1. Créer la version d'agent via `POST {project_endpoint}/agents/<nom>/versions?api-version=v1` pointant vers l'image privée dans l'ACR.
2. Activer la version et configurer `enable_m365_public_endpoint: true` (si canal Teams/M365) via `PATCH {project_endpoint}/agents/<nom>?api-version=v1`.
3. **Contrôle RBAC indispensable** : relever le `principalId` de l'identité d'agent créée, vérifier que le rôle **`Foundry User`** (anciennement `Azure AI User`) lui est attribué sur le projet Foundry (le rôle n'est **pas** attribué automatiquement hors `azd deploy`) (`[PROUVÉ]`). En cas de nouvel ajout, tolérer quelques dizaines de secondes de propagation (un premier appel modèle peut renvoyer `401 Principal does not have access` de façon transitoire) (`[PROUVÉ]`).
4. Si une fenêtre IP temporaire (`DEPLOYMENT_ALLOWED_IP`) a été ouverte sur le compte Foundry, la **refermer immédiatement** (`publicNetworkAccess: Disabled`) (`[PROUVÉ]`).

## 3. Protocole de diagnostic : vérifier le réseau AVANT le code agent

En cas d'erreur d'invocation, de timeout ou de 401/403 après déploiement isolé, suivre cet ordre strict (`[PROUVÉ]`) :

| # | Symptôme | Vérification prioritaire | Cause fréquente vérifiée |
| --- | --- | --- | --- |
| 1 | `Name or service not known` / timeout vers Foundry, ACR, Key Vault ou MCP | Lancer la sonde `job-netprobe` dans `snet-aca` : `nslookup` / résolution IP | Zone DNS privée manquante ou non liée au VNet ; enregistrement A `*` manquant pour ACA interne ; ou appel toolbox sans capability host projet (`[PROUVÉ]` / `[DOCUMENTÉ]`) |
| 2 | Pull d'image en échec au démarrage de l'agent | Vérifier l'attribution `AcrPull` sur l'**identité managée du projet** (pas celle de l'agent) + PE ACR (`privatelink.` + `azurecr.io`) | Connexion ACR préexistante non dotée de `AcrPull`, ou image poussée sous un mauvais tag (`[DOCUMENTÉ]` / `[PROUVÉ]`) |
| 3 | Agent injoignable vers la passerelle MCP ACA (`Connection refused` / timeout) | Vérifier `ingress.external: true` sur la Container App et la zone DNS privée du `defaultDomain` ACA | `ingress.external: false` bloque le trafic venant de `snet-agent` (`[PROUVÉ]`) |
| 4 | Timeout ou échec TLS vers Entra / Bot Framework / Work IQ / App Insights | Consulter `AZFWApplicationRule` (actions `Deny`) dans Log Analytics du hub | FQDN manquant dans l'allowlist (notamment métriques ACA ou `*.livediagnostics...`) ou inspection TLS activée par erreur (`[PROUVÉ]`) |
| 5 | `401 Principal does not have access` sur le modèle | Vérifier le rôle `Foundry User` (via GUID) sur le `principalId` de l'identité d'agent | Déploiement REST sans relance du module RBAC, ou propagation RBAC encore en cours (`[PROUVÉ]`) |
| 6 | Erreur `client with IP ... is not allowed access` au build | Vérifier la méthode de build ACR | `azd deploy` ou `az acr build` utilisé au lieu d'une ACR Task managée ou d'un runner dans le VNet (`[PROUVÉ]`) |
| 7 | `Connection resolution failed ... getuseraccesstoken` | Vérifier `authType` de la connexion toolbox et le mode Work IQ | `UserEntraToken` utilisé derrière Teams / Bot Service ou toolbox Work IQ tentée en mode privé (`[PROUVÉ]`) |
| 8 | Teams ne reçoit rien alors que `/invocations` en privé fonctionne | Vérifier `enable_m365_public_endpoint: true` sur la route Activity et le manifeste publié via API REST | Oubli du `PATCH` Activity ou publication portail incomplète sur projet privé (`[DOCUMENTÉ]` / `[PROUVÉ]`) |
