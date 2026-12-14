# Gabarits réutilisables — Kit « foundry-m365-agents »

Ce dossier rassemble **9 gabarits** prêts à copier dans un nouveau projet d'agent hébergé **Microsoft Foundry** exposé dans **Microsoft Teams** et **Microsoft 365 Copilot**, avec Work IQ, serveurs MCP Agent 365 (Agenda / Mail), passerelle MCP sur Azure Container Apps (ACA), mode entreprise VNet et harnais d'évaluation.

> **Règle d'anonymisation** : aucun identifiant de tenant, d'abonnement, d'application ou de ressource n'est codé en dur. Remplacez chaque placeholder `<...>` et transmettez les secrets uniquement par variables d'environnement ou Key Vault.

## 1. Inventaire des 9 gabarits

| # | Fichier | Rôle |
|---|---|---|
| 1 | `README.md` | Guide d'utilisation, table des variables et parcours local vs Azure. |
| 2 | `infra-minimal/azure.yaml` | Manifeste `azd` unifié : agent hébergé double protocole (`activity` 2.0 + `invocations` 1.0) et modèle de routine planifiée. |
| 3 | `infra-minimal/main.bicep` | Infrastructure Bicep autonome paramétrée `networkMode` (`public` ou `enterprise`) : Foundry + projet + modèle + ACR + Key Vault + AI Search + Blob Storage + ACA passerelle MCP + VNet / Private Endpoints / DNS privé / NSP. |
| 4 | `infra-minimal/public.bicepparam` et `infra-minimal/enterprise.bicepparam` | Jeux de paramètres génériques à compléter pour les modes `public` et `enterprise`. |
| 5 | `scripts/setup_workiq.py` | Provisionne, vérifie (`--check`) et promeut (`default_version`) les connexions OAuth2/Entra et toolboxes Work IQ (lecture seule) + Agent 365 Calendar/Mail, ou prépare le mode direct (`--direct`). Supporte `--dry-run`. |
| 6 | `scripts/refresh-teams-sessions.ps1` | Ferme les sessions hébergées restées épinglées sur une ancienne révision après `azd deploy` (`-WhatIf` supporté). |
| 7 | `scripts/reset-demo.ps1` | Réinitialise proprement une démo : invocation `reset_demo` via `azd ai agent invoke`, redémarrage optionnel ACA (`-RestartMcp`), purge des sessions obsolètes et sonde `health`. |
| 8 | `agent/diagnostic_invocations.py` | Routeur `POST /invocations` sanitisé (`health`, `status`, `knowledge_probe`, `workiq_probe`, `gateway_e2e`, `reset_demo`), utilisable en local et dans `ActivityAgentServerHost`. |
| 9 | `eval/agentic_eval.py` | Harnais d'évaluation agentique (local ou déployé via `azd ai agent invoke`) vérifiant `writesWithoutApproval == 0`, l'absence de fuite de secret et l'isolation stricte des rôles, avec rapport JSON pour la CI. |

## 2. Table des paramètres et variables à substituer

### Variables d'environnement de l'agent (`azd env` / `.env`)

| Variable | Usage | Remarques |
|---|---|---|
| `AZURE_AI_PROJECT_ENDPOINT` | Endpoint du projet Foundry (`https://<foundry>.services.ai.azure.com/api/projects/<project>`) | Produit par `main.bicep`. Ne pas déclarer `FOUNDRY_*`, `AGENT_*` ni `APPLICATIONINSIGHTS_CONNECTION_STRING` dans `azure.yaml` `[PROUVÉ]`. |
| `MODEL_DEPLOYMENT_NAME` | Nom du déploiement de modèle Foundry | Produit par `main.bicep`. |
| `EXPECTED_TENANT_ID` | ID du tenant Entra autorisé | Contrôle d'identité sur les activités Teams. |
| `TEAMS_TENANT_AUTH` | `"1"` si publication Agent 365 / Tenant (`BotServiceTenant`) | Laisser vide ou `"0"` hors publication Tenant. |
| `ORCHESTRATION_MODE` | `agentic` (défaut) ou `legacy` | Permet un repli déterministe immédiat. |
| `GATEWAY_MODE` / `GATEWAY_MCP_URL` / `GATEWAY_MCP_SCOPE` | Connexion à la passerelle métier MCP sur ACA (`mcp` ou `embedded`) | `GATEWAY_MCP_URL` produit par `main.bicep`. |
| `AZURE_SEARCH_ENDPOINT` / `AZURE_SEARCH_INDEX` | Base documentaire AI Search | Optionnel ; repli local si absent. |
| `WORKIQ_MODE` | `toolbox` (défaut en mode `public`) ou `direct` (requis en mode `enterprise` sur Foundry privé) `[PROUVÉ]` | Les toolboxes Foundry ne fonctionnent pas derrière un compte Foundry privé. |
| `WORKIQ_TOOLBOX_ENDPOINT` / `WORKIQ_CALENDAR_ENDPOINT` / `WORKIQ_MAIL_ENDPOINT` | URLs `/mcp` des toolboxes (OAuth2 en premier pour Teams, Entra en second) | Renseignés par `setup_workiq.py`. |
| `WORKIQ_OAUTH_CLIENT_ID` / `WORKIQ_OAUTH_CLIENT_SECRET` | App Entra déléguée (`WorkIQAgent.Ask`, `McpServers.Calendar.All`, `McpServers.Mail.All`) | Ne jamais commiter le secret ; en mode `enterprise`, le stocker dans Key Vault (`*_SECRET_URI`). |
| `WORKIQ_AUDIENCE` / `AGENT_TOOLS_AUDIENCE` | App IDs Microsoft publiés de Work IQ et Agent 365 Tools | Passés à `setup_workiq.py` par env ou CLI (zéro GUID en dur). |
| `COPILOT_BRIDGE_KEY` / `COPILOT_BRIDGE_KEY_SECRET_URI` | Clé HMAC partagée entre la passerelle MCP et l'agent | Utiliser `*_SECRET_URI` (Key Vault) en mode `enterprise`. |
| `DEMO_RESET_ENABLED` | `"1"` uniquement sur un environnement de démonstration | Garde-fou bloquant `reset_demo` en 403 en production. |

### Paramètres Bicep clés (`public.bicepparam` / `enterprise.bicepparam`)

| Paramètre | Valeurs / exemple | Point d'attention |
|---|---|---|
| `networkMode` | `'public'` ou `'enterprise'` | **Irréversible** à la création du compte Foundry (ADR-005) `[PROUVÉ]`. |
| `workloadName` / `environmentName` / `location` | `'myagent'`, `'demo'`/`'ent'`, `<azure-region>` | La région doit supporter les hosted agents Foundry et le modèle. |
| `vnetAddressPrefix` / `agentSubnetPrefix` / `privateEndpointSubnetPrefix` / `acaSubnetPrefix` | Ex. `10.150.0.0/22` (`snet-agent` `/24` recommandé, `/27` min) | Ne jamais utiliser `192.168.0.0/24` (plage interne des hosted agents) `[PROUVÉ]`. |
| `privateDnsZonesMode` | `'create'`, `'existing'` ou `'policy'` | Adapter à la landing zone (zones DNS privées centrales ou locales). |
| `enableStorageNsp` | `true` (en mode `public`) | Protège le stockage Blob via un Network Security Perimeter si la policy d'abonnement coupe l'accès public `[PROUVÉ]`. |
| `agentPrincipalId` | Object ID de l'identité d'agent Entra | Connu après le premier `azd deploy`, puis réinjecté pour les rôles RBAC runtime. |
| `roleDefinitionId*` | IDs des rôles intégrés Azure (`AcrPull`, `Azure AI User`, `Key Vault Secrets User`, `Storage Blob Data Contributor`, `Search Index Data Reader`) | Récupérables via `az role definition list --name "<Nom>" --query "[0].name" -o tsv`. |

## 3. Démarrage en local (sans ressources Azure)

Vérifiez immédiatement les gabarits Python et le routeur `/invocations` sur votre poste :

```powershell
# 1. Auto-test du routeur /invocations (6 tâches avec bouchons locaux + redaction de secrets)
python templates/agent/diagnostic_invocations.py --self-test

# 2. Auto-test du harnais d'évaluation agentique (assertions écriture, fuite de secret, isolation de rôles)
python templates/eval/agentic_eval.py --self-test

# 3. Simulation à blanc du provisionnement Work IQ / Agent 365 (aucun appel mutant)
python templates/scripts/setup_workiq.py --dry-run
```

Pour évaluer votre propre serveur local exposant `POST /invocations` :

```powershell
python templates/eval/agentic_eval.py --mode local --local-url http://127.0.0.1:8000/invocations --out eval-local.json
```

## 4. Déploiement sur Azure (public vs entreprise)

### Étape A — Provisionnement de l'infrastructure

`templates/infra-minimal/main.bicep` est à portée `resourceGroup` pour rester autonome en un seul fichier :

```powershell
# Valider la syntaxe localement
az bicep build --file templates/infra-minimal/main.bicep

# Mode public (démonstration / pilote rapide)
az deployment group what-if -g <rg-name> --parameters templates/infra-minimal/public.bicepparam
az deployment group create  -g <rg-name> --parameters templates/infra-minimal/public.bicepparam

# OU mode entreprise (VNet spoke + injection Agent Host + Private Endpoints — décision irréversible ADR-005)
az deployment group what-if -g <rg-name> --parameters templates/infra-minimal/enterprise.bicepparam
az deployment group create  -g <rg-name> --parameters templates/infra-minimal/enterprise.bicepparam
```

### Étape B — Déploiement de l'agent avec `azd`

Copiez `templates/infra-minimal/azure.yaml` à la racine de votre projet et adaptez le nom du service :

```powershell
# Si `azd deploy` échoue avec une erreur réseau `EOF` [PROUVÉ] :
$env:GODEBUG = 'http2client=0'

azd deploy my-assistant

# Indispensable après chaque déploiement pour détacher les sessions Teams des anciennes révisions [PROUVÉ] :
.\templates\scripts\refresh-teams-sessions.ps1 -AgentName my-assistant
```

### Étape C — Configuration Work IQ et Agent 365

- **Mode `public` (toolboxes Foundry)** :
  ```powershell
  $env:WORKIQ_OAUTH_CLIENT_SECRET = "<secret>"
  $env:WORKIQ_AUDIENCE = "<workiq-microsoft-app-id>"
  $env:AGENT_TOOLS_AUDIENCE = "<agent365-tools-microsoft-app-id>"
  python templates/scripts/setup_workiq.py --client-id <entra-client-id> --dry-run
  python templates/scripts/setup_workiq.py --client-id <entra-client-id>
  ```
  Le script crée les connexions ARM, publie chaque toolbox avec `allowed_tools` restreints et promeut explicitement `default_version` `[PROUVÉ]`. Ajoutez ensuite les URI de redirection affichées à l'application Entra puis redéployez l'agent.
- **Mode `enterprise` (Foundry privé / VNet)** : utilisez `--direct --vault` (la page de connexion déléguée est hébergée sur la passerelle ACA et le secret stocké dans Key Vault) et publiez Teams par CLI/API avec `enable_m365_public_endpoint` (la publication depuis le portail Foundry n'est pas disponible quand l'accès public est désactivé) `[PROUVÉ]`.

### Étape D — Exploitation, évaluation et réinitialisation de démo

```powershell
# Sondes de diagnostic sur l'agent déployé
azd ai agent invoke my-assistant --protocol invocations '{"task":"health"}'
azd ai agent invoke my-assistant --protocol invocations '{"task":"status"}'
azd ai agent invoke my-assistant --protocol invocations '{"task":"gateway_e2e"}'

# Évaluation agentique contre l'agent déployé (sortie exploitable en CI)
python templates/eval/agentic_eval.py --mode deployed --agent-name my-assistant --out eval-deployed.json

# Réinitialisation complète avant une démonstration (uniquement si DEMO_RESET_ENABLED=1)
.\templates\scripts\reset-demo.ps1 -AgentName my-assistant -RestartMcp
```

## 5. Pièges essentiels à ne pas oublier

1. **Variables réservées `azure.yaml`** `[PROUVÉ]` : ne jamais déclarer `FOUNDRY_*`, `AGENT_*`, `APPLICATIONINSIGHTS_CONNECTION_STRING`.
2. **Routines `azd` en camelCase** `[PROUVÉ]` : utiliser `cronExpression`, `timeZone`, `agentName` (le snake_case est rejeté).
3. **Erreur `EOF` lors de `azd deploy`** `[PROUVÉ]` : définir `GODEBUG=http2client=0`.
4. **Promotion `default_version` des toolboxes** `[PROUVÉ]` : sans `PATCH /toolboxes/<nom>`, `/mcp` reste bloqué sur l'ancienne version.
5. **Sessions Teams épinglées** `[PROUVÉ]` : exécuter `refresh-teams-sessions.ps1` après chaque `azd deploy` (y compris pour les sessions `idle`).
6. **Choix `networkMode` irréversible (ADR-005)** `[PROUVÉ]` : décider `public` vs `enterprise` avant la première création du compte Foundry.
