# Checklist de qualification client (avant POC et avant pilote)

Utiliser cette checklist en atelier de cadrage avec les équipes **Azure / Réseau**, **Entra / Sécurité**, **M365 Admin**, **FinOps**, **Équipe Métier / ITSM** et **Équipe Dev**. Elle distingue ce qui doit être tranché **avant le POC** et ce qui conditionne le **passage en pilote / production**.

> **Légende** : `[PROUVÉ]` = validé sur déploiement réel / labo ; `[DOCUMENTÉ]` = Microsoft Learn (vérifié 2026-12) ; `[DÉDUIT]` = à confirmer sur l'environnement cible.

---

## 1. Réseau et VNet (`foundry-toolbox-vnet`)

**Avant POC**
- [ ] **Mode réseau tranché dès le jour 1** : mode public (avec NSP si Azure Policy bloque PNA Storage) ou mode entreprise VNet isolé ? *Rappel : `networkInjections` ne peut pas être activé après création du compte Foundry — recréation + purge obligatoires* `[PROUVÉ]`.
- [ ] **Stratégie Azure Policy sur le stockage** : une policy interdit-elle `publicNetworkAccess: Enabled` sur les Storage Accounts ? Si oui en mode public, valider l'usage d'un **Network Security Perimeter (NSP)** (`SecuredByPerimeter` + `Enforced`) `[PROUVÉ]` `[DOCUMENTÉ]`.

**Avant pilote (mode entreprise VNet)**
- [ ] **Plan d'adressage RFC 1918** (`10.x.x.x`, **jamais `192.168.0.0/24`** — collision avec la plage interne des agents hébergés `[PROUVÉ]`) : réserver `snet-agent` (`/24` recommandé, `/27` min, 1 compte Foundry max), `snet-pe` (`/26`, `defaultOutboundAccess: false`), `snet-aca` (`/27`), et `snet-apim` (`/27` si phase 2).
- [ ] **Zones DNS privées** : choisir `create` (autonome), `existing` (hub DNS central) ou `policy` (Azure Policy), y compris la zone privée du domaine ACA pointant vers `staticIp` `[PROUVÉ]`.
- [ ] **Pare-feu hub sans inspection TLS** : autoriser HTTPS 443 sortant vers Entra, Bot Framework (`login.botframework.com`, `api.botframework.com`, `smba.trafficmanager.net`), App Insights, `workiq.svc.cloud.microsoft`, `agent365.svc.cloud.microsoft` et métriques ACA **avant** la création de l'environnement ACA interne `[PROUVÉ]` `[DOCUMENTÉ]`.
- [ ] **Exposition Teams / M365** : valider `enable_m365_public_endpoint: true` (route Activity seule + filtrage IP Bot Service) ou décider d'un frontal APIM si toute exception publique sur Foundry est refusée `[DOCUMENTÉ]` `[PROUVÉ]`.
- [ ] **Build sur ACR privé** : provisionner une **ACR Task avec identité managée (`AcrPush`)** ou un runner CI/CD dans le VNet (`azd deploy` et `az acr build` échouent sur ACR privé) `[PROUVÉ]`.

---

## 2. Identité et Microsoft Entra ID (`foundry-hosted-agent-m365`, `workiq-integration`, `foundry-toolbox-vnet`)

**Avant POC**
- [ ] **Rôles d'administration disponibles** : un *Global Admin* (via PIM) peut-il provisionner le principal de service Work IQ (`az ad sp create --id <workiq-app-id>`) et accorder le consentement administrateur sur les scopes délégués `[DOCUMENTÉ]` ?
- [ ] **Topologie tenant** : mono-tenant ou organisation parent/filiale multi-tenant (`AzureADMultipleOrgs` + connexion sur le tenant d'origine de l'utilisateur) `[DOCUMENTÉ]` ?
- [ ] **RBAC Foundry compris** :
  - `AcrPull` (ou `Container Registry Repository Reader` en ABAC) attribué à l'**identité managée du projet** Foundry `[DOCUMENTÉ]` `[PROUVÉ]` ;
  - `Foundry User` (ex-`Azure AI User`) attribué à l'**identité d'instance** de l'agent, **jamais** au blueprint (`PrincipalTypeNotSupported`) `[PROUVÉ]`.

**Avant pilote**
- [ ] **Gestion des secrets** : Key Vault avec Managed Identity (`Key Vault Secrets User`) pour le secret client OAuth (mode direct PKCE) et la clé HMAC de la passerelle ACA ; zéro secret en clair dans Bicep ou les variables d'environnement `[PROUVÉ]`.
- [ ] **Vérification d'identité Teams** : valider que l'identification repose sur `(tenantId, aadObjectId)` de l'enveloppe Activity vérifiée (aucun passthrough `UserEntraToken` derrière Bot Service) `[PROUVÉ]`.

---

## 3. Work IQ et gouvernance des écritures (`workiq-integration`)

**Avant POC**
- [ ] **Permissions déléguées minimales** : accorder **`WorkIQAgent.Ask` seul** sur `api://workiq.svc.cloud.microsoft` (refuser `WorkIQAgent.Ask.Selected` obsolète et éviter `WorkIQ.Read`/`WorkIQ.Act` encore instables sur certains tenants) `[PROUVÉ]`.
- [ ] **Politique tenant Work IQ** : confirmer dans **M365 Admin Center → Agents → Tools → Work IQ MCP → Policy** que **Allow write actions = Disabled** (lecture seule) `[PROUVÉ]`.
- [ ] **Arbitrage écritures Outlook** : si invitations agenda ou e-mails réels sont attendus, valider la séparation via **Agent 365 MCP** (`McpServers.Calendar.All`, `McpServers.Mail.All` + approbation humaine `always_require`), ou s'en tenir aux liens/brouillons Outlook `[PROUVÉ]`.

**Avant pilote**
- [ ] **Mode de transport aligné sur le réseau** : toolbox `OAuth2` (en 1er) en projet public, ou **mode direct PKCE (`WORKIQ_MODE=direct`)** en projet VNet isolé ; vérifier l'accessibilité réseau de `/workiq/login` et `/workiq/callback` depuis les postes utilisateurs `[PROUVÉ]` `[DÉDUIT]`.
- [ ] **Résidence et conformité** : valider le flux entre la région Azure du projet Foundry et le tenant Microsoft 365 / Work IQ `[DOCUMENTÉ]`.
- [ ] **Parcours de consentement utilisateur** : anticiper la carte **Autoriser** dans Teams (1 consentement par connexion OAuth en mode toolbox, ou 1 flux PKCE unique en mode direct) `[PROUVÉ]`.

---

## 4. Facturation Copilot Credits et FinOps (`m365-copilot-billing`)

**Avant POC**
- [ ] **Usage-based billing activé** dans **M365 Admin Center → Copilot → Cost Management** (crédits prépayés P3 / capacity packs et/ou abonnement Azure PAYG) avec le service `workIQ` couvert `[DOCUMENTÉ]`.
- [ ] **Politique globale vérifiée** : vérifier s'il existe une `allUsersSpendingPolicy` couvrant `workIQ` sans plafond (*la politique la plus permissive gagne toujours*) `[PROUVÉ]` `[DOCUMENTÉ]`.
- [ ] **Deux factures identifiées** : (1) Copilot Credits M365 (`0,1` crédit fixe en Tool API `fetch`, variable en `ask`/`retrieve`) et (2) socle Azure (~40–60 $/mois en POC public heures ouvrées ; +~68 $/mois en 24/7 ; +~80–120 $/mois en VNet hors APIM et pare-feu dédié) `[PROUVÉ]` `[DOCUMENTÉ]`.

**Avant pilote**
- [ ] **Isolation par groupe Entra** : créer un groupe de sécurité Entra pilote + `selectedGroupsSpendingPolicy` ciblant uniquement `workIQ` (pas de plafonnement par agent Foundry ni par app registration `[PROUVÉ]`) avec **`Auto-apply new services = Off`** `[DOCUMENTÉ]`.
- [ ] **Plafonds en crédits et marge de latence** : convertir le budget €/$ en `periodLimit` et `perUserLimit` (crédits), configurer les alertes (50 % / 80 %) et accepter la latence de remontée de consommation (~4 jours observés en labo) `[PROUVÉ]`.
- [ ] **Revue FinOps de mi-pilote (S+2 à S+4)** : désigner le responsable des exports Graph `/beta/copilot/costManagement/usageReports` et Azure Cost Management `[DOCUMENTÉ]` `[DÉDUIT]`.

---

## 5. Système métier / ITSM (`mcp-business-gateway`, `agent-framework-harness-orchestration`)

**Avant POC**
- [ ] **Contrat d'opérations fermé** : lister les opérations de lecture/écriture autorisées, les rôles métier (`ROLE_OPS`) et les champs confidentiels à filtrer côté serveur (`sanitize`) `[PROUVÉ]`.
- [ ] **Stratégie phase 1** : valider l'usage d'un simulateur in-process (`MockAdapter`) derrière la passerelle MCP ACA pour valider l'UX sans délai d'intégration backend `[PROUVÉ]`.

**Avant pilote**
- [ ] **Raccordement API réelle (`TargetApiAdapter`)** : authentification backend (Managed Identity ou mTLS, jamais clé statique en clair ; exemption CSRF documentée si backend web/IIS), règle pare-feu `snet-aca` → système métier `[PROUVÉ]`.
- [ ] **Idempotence et concurrence** : support de `Idempotency-Key` sur les créations, gestion de version optimiste (`expectedVersion` / ETag) et maintien de `maxReplicas: 1` tant que le cache anti-rejeu des nonces HMAC est en mémoire (ou passage sur Redis partagé avant scale-out) `[PROUVÉ]` `[DÉDUIT]`.
- [ ] **Gouvernance des écritures et secrets éphémères** : lister toute action exigeant une carte d'approbation `always_require` exécutée **hors modèle** et confirmer qu'aucun secret temporaire n'est persisté en historique, carte ou journal `[PROUVÉ]`.

---

## 6. Canal Microsoft Teams et Microsoft 365 Copilot (`foundry-hosted-agent-m365`)

**Avant POC**
- [ ] **Portée de publication** : `Shared` (`BotServiceRbac`, zéro approbation admin M365 ; rôles `Foundry User` projet + `Foundry Agent Consumer` sur l'agent) pour les testeurs initiaux `[PROUVÉ]` `[DOCUMENTÉ]`.
- [ ] **Paquet personnel 1:1** : confirmer si l'agent doit être restreint à `scopes: ["personal"]` (paquet dérivé de `appPackage.zip` sans modifier les identifiants générés par Foundry) `[PROUVÉ]`.
- [ ] **Comptes de test multi-profils** : disposer d'un compte par rôle métier dans le tenant pour valider le cloisonnement réel dans Teams et Copilot `[PROUVÉ]`.

**Avant pilote**
- [ ] **Passage `Tenant` (`BotServiceTenant`)** : planifier le `PATCH` explicite de `authorization_schemes` (non écrasé par `publish` `[DOCUMENTÉ]` `[PROUVÉ]`), l'approbation dans **M365 Admin Center → Agents → Requests** et une stratégie pilote Teams Admin Center ciblée (sans toucher la stratégie globale).
- [ ] **Canal `msteams:COPILOT` et latence** : confirmer l'acceptation de `channelId == "msteams:COPILOT"` (`conversationType == "groupChat"`), l'absence de proactif/accueil sur Copilot, et un budget de latence cible < 15 s (heartbeat `typing`, `minReplicas: 1` ACA, snapshots mémoire à qualifier) `[PROUVÉ]`.

---

## 7. Développement local, CI/CD et hygiène (`foundry-hosted-agent-m365`, `agent-eval-and-demo`)

**Avant POC**
- [ ] **Outillage poste de développement** : Python 3.11+, Node.js (pour Microsoft 365 Agents Playground), Azure CLI (`az`), Azure Developer CLI (`azd` + extension `azure.ai.agents`), Docker si build local `[DOCUMENTÉ]` `[PROUVÉ]`.
- [ ] **Validation locale sans Azure** : vérifier que la pyramide locale (`pytest` en mode `scripted` + `localhost:8088` en `expectReplies` + Playground / `azd ai agent run`) est exécutable par l'équipe avant tout `azd deploy` `[PROUVÉ]`.
- [ ] **Hygiène d'anonymisation** : activer le hook pré-commit (`git config core.hooksPath .githooks`) et ajouter les noms internes du client dans un fichier local non suivi (`tools/anonymization_extra.txt`) `[PROUVÉ]`.

**Avant pilote**
- [ ] **Exploitation et purge des sessions** : automatiser l'exécution de `refresh-teams-sessions.ps1` après chaque déploiement et la batterie de sondes `/invocations` (`pilot_status`, `model_probe`, `workiq_probe`, `calendar_probe`, `itsm_e2e`) `[PROUVÉ]`.
- [ ] **Campagne `agentic_eval` et plan B** : valider `writesWithoutApproval == 0` et zéro fuite de secret sur chaque rôle, `reset-demo.ps1` (`arrivalsLeft: []`) et la bascule `ORCHESTRATION_MODE=legacy` `[PROUVÉ]`.

---

## 8. Tableau synthétique des responsables Go / No-Go

| Axe | Propriétaire principal côté client | Critère minimal de feu vert |
| --- | --- | --- |
| Réseau / VNet | Cloud Architect & Équipe Réseau | Mode public/VNet acté ; en VNet, sous-réseaux `10.x.x.x`, DNS privé et pare-feu hub validés par `job-netprobe` `[PROUVÉ]` |
| Identité / Entra | Entra Admin & Sécurité | Global Admin PIM disponible ; rôles `AcrPull` (projet) et `Foundry User` (identité agent) vérifiés `[PROUVÉ]` |
| Work IQ & Écriture | M365 Admin & RSSI | `WorkIQAgent.Ask` consenti, `Allow write actions = Disabled`, arbitrage Agent 365 MCP validé `[PROUVÉ]` |
| Copilot Credits / FinOps | FinOps & AI Admin | `selectedGroupsSpendingPolicy` sur `workIQ` seul, aucune `allUsersSpendingPolicy` illimitée, alertes actives `[PROUVÉ]` |
| Système métier | Owner ITSM / Architecture SI | Matrice `ROLE_OPS` et `sanitize` validée ; contrat API cible ou phase `MockAdapter` acté `[PROUVÉ]` |
| Teams / Copilot | Teams Admin & Sponsor | Portée `Shared`/`Tenant` et groupe pilote configurés ; comptes de test par rôle prêts `[PROUVÉ]` |
| Dev local / QA | Lead Tech | Pyramide locale + `agentic_eval` + `anonymization_guard.py --all` verts `[PROUVÉ]` |
