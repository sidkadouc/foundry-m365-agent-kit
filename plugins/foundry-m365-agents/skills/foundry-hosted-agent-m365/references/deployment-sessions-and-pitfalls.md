# Déploiement, sessions hébergées et pièges terrain

Ce guide rassemble la séquence de déploiement éprouvée (`azd`) et les **pièges concrets rencontrés en exploitation** sur un hosted agent Foundry relié à Teams et Microsoft 365 Copilot. Pour les prérequis génériques Foundry (quotas, modèles, création de projet), voir la skill **`microsoft-foundry`**.

## Séquence de déploiement standard

```powershell
# 1. Aligner l'authentification azd sur Azure CLI (évite les écarts de tenant/abonnement)
azd config set auth.useAzCliAuth true
az account set --subscription <subscription-id>

# 2. Provisionner et déployer (avec contournement HTTP/2 Go)
$env:GODEBUG = 'http2client=0'
azd provision
azd deploy mon-agent --no-prompt

# 3. Rafraîchir les sessions Teams épinglées sur d'anciennes versions (OBLIGATOIRE)
#    (voir procédure dédiée ci-dessous)

# 4. Vérifier la santé via /invocations
azd ai agent invoke mon-agent --protocol invocations '{"task":"status"}'
```

## Catalogue des pièges vécus et remèdes exacts

### 1. Erreur `EOF` sur `azd deploy` et `azd ai agent invoke`

- **Symptôme** `[PROUVÉ]` : `create_agent: HTTP request failed: Get ".../agents/<nom>?api-version=v1": EOF` alors qu'un appel `curl` vers la même URL répond `200`.
- **Cause** `[PROUVÉ]` : bug d'interopérabilité du client HTTP/2 Go intégré à `azd` face au plan de données Foundry.
- **Remède** `[PROUVÉ]` : exporter `$env:GODEBUG='http2client=0'` (PowerShell) ou `GODEBUG=http2client=0` (Bash) avant chaque commande `azd deploy` ou `azd ai agent invoke`.

### 2. HTTP `403` en appel REST brut sur `/invocations` vs `azd ai agent invoke`

- **Symptôme** `[PROUVÉ]` : un appel REST brut (`curl` / `Invoke-RestMethod` avec jeton `https://ai.azure.com`) sur `POST .../endpoint/protocols/invocations?api-version=v1` peut échouer en HTTP `403` selon la session/autorisation du point de terminaison, ou à l'inverse `azd ai agent invoke` peut renvoyer `EOF` sans `GODEBUG=http2client=0`.
- **Remède** `[PROUVÉ]` :
  - privilégier `azd ai agent invoke <agent> --protocol invocations '<json>'` (avec `GODEBUG=http2client=0`), car `azd` négocie correctement le jeton et la session hébergée ;
  - noter que `azd ai agent invoke` **ne supporte pas** le protocole `activity` (réservé aux canaux M365 ou au Playground en local) ;
  - en test Direct Line, un `403` est **attendu** sous `BotServiceRbac` (aucune identité Entra utilisateur dans l'enveloppe Direct Line).

### 3. Sessions Teams épinglées sur une ancienne version après `azd deploy`

- **Symptôme** `[PROUVÉ]` : après un `azd deploy` réussi (version `vN` active), les utilisateurs Teams qui avaient déjà parlé au bot continuent d'exécuter l'ancien code (`vN-1`), même si leur session est en état `idle`.
- **Cause** `[PROUVÉ]` `[DOCUMENTÉ]` : chaque session hébergée reste épinglée à la version qui l'a créée tant qu'elle est active, et en pratique des sessions Teams `idle` récentes peuvent conserver leur ancienne version tant qu'elles ne sont pas expirées ou supprimées (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/manage-hosted-agent, vérifié 2026-12).
- **Remède systématique après chaque déploiement** `[PROUVÉ]` :
  1. Lire `versions.latest.version` via `GET {projectEndpoint}/agents/{agent}?api-version=v1`.
  2. Paginer `GET {projectEndpoint}/agents/{agent}/endpoint/sessions?api-version=v1&limit=100` (suivre `has_more` et `last_id`).
  3. Pour toute session récente dont `version_indicator.agent_version != latest` (et dont le statut n'est pas déjà terminé), appeler `DELETE {projectEndpoint}/agents/{agent}/endpoint/sessions/{sessionId}?api-version=v1`.
  4. **Aucune perte de données** : les conversations et marqueurs applicatifs vivent dans `FoundryStorage`, pas dans la session conteneur. La prochaine interaction Teams recrée une session propre sur la dernière version.

### 4. Cold start, scale-to-zero et délai d'inactivité

- **Constat** `[PROUVÉ]` `[DOCUMENTÉ]` : Foundry provisionne un bac à sable conteneur par session et le détruit après le délai d'inactivité configuré (`2` à `240` minutes, défaut `15` minutes). Un démarrage à froid observé sur un conteneur Python complet (`agent-framework` + M365 SDK) prend **~4,5 à 6 secondes** ; en cas de cold start combiné à un tour multi-outils, Teams reste fluide grâce au streaming/typing, tandis que Microsoft 365 Copilot peut afficher *« may still be processing »* passé ~15 s.
- **Pistes d'atténuation** :
  - envoyer immédiatement un indicateur `typing` ou `queue_informative_update(...)` au tout début du handler `[PROUVÉ]` ;
  - alléger l'image et les imports au démarrage `[DÉDUIT]` ;
  - évaluer les **memory snapshots** (`enable_memory_snapshot: true`, preview) qui figent les imports et données immuables dans une image de base restaurée à chaque session — attention, ce n'est pas un checkpoint d'état en cours `[DOCUMENTÉ]` (https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/use-hosted-agent-memory-snapshots, vérifié 2026-12).

### 5. Variables réservées, RBAC et délai de propagation

- **Variables réservées** `[PROUVÉ]` : `APPLICATIONINSIGHTS_CONNECTION_STRING`, `FOUNDRY_*` et `AGENT_*` dans `azure.yaml` provoquent `400 invalid_payload`.
- **Identité d'instance vs blueprint** `[PROUVÉ]` : lire `latest.instance_identity.principal_id` et lui attribuer `Foundry User` (nouveau nom d'*Azure AI User*) ; ne jamais cibler le principal blueprint (`PrincipalTypeNotSupported`).
- **Propagation RBAC** `[PROUVÉ]` : après un premier `azd provision`, le premier appel modèle d'une nouvelle session peut retourner `401 Principal does not have access` et un script d'indexation peut renvoyer `403` pendant 1–3 minutes ; relancer après propagation.
- **Suppression bloquée (`409 Conflict`)** `[DOCUMENTÉ]` : supprimer une version/agent ayant encore des sessions actives ou `idle` renvoie HTTP `409` ; utiliser `--force` (`azd ai agent delete --force`) ou `force=true` en REST.

### 6. Routines Foundry : pièges de syntaxe et d'immutabilité

- **CamelCase obligatoire dans `azure.yaml`** `[PROUVÉ]` : l'extension `azure.ai.routines` exige `cronExpression`, `timeZone` et `agentName` en **camelCase** (rejette le `snake_case`). Cadence minimale : **5 minutes**.
- **Déclencheur immuable** `[PROUVÉ]` : modifier le `cronExpression` d'une routine existante renvoie HTTP `400` (*Routine trigger cannot be changed after creation*). Il faut supprimer et recréer la routine.
- **Faux négatif à la création et à la liste** `[PROUVÉ]` : une erreur de désérialisation JSON sur `created_at` peut masquer une création réussie (vérifier par `azd ai routine show`), et la liste d'exécutions peut renvoyer `value: null` alors que la routine tourne bien (vérifier les logs `invocation task=...` dans App Insights).
- **Ne pas confondre** `[PROUVÉ]` : une **Foundry Routine** (déclencheur planifié/événementiel appelant `/invocations`) n'est pas **Foundry Autopilot** (coéquipier Agent 365 doté d'un compte utilisateur et d'une licence dédiée).

### 7. Déploiement avec ACR privé (mode entreprise / VNet)

- **Constat** `[PROUVÉ]` : lorsque `publicNetworkAccess=Disabled` sur l'ACR Premium, `azd deploy` (remote build) et `az acr build` échouent. Un ACR Premium à export interdit refuse également toute fenêtre IP (`DisableExport_PublicNetworkAccessMustBeDisabled`).
- **Remède** `[PROUVÉ]` : créer une tâche ACR persistante avec identité managée système (`az acr task create --assign-identity '[system]'`, rôle `AcrPush`, contournement `networkRuleBypassAllowedForTasks`), construire via `az acr task run`, puis créer la version d'agent via `POST .../agents/{agent}/versions?api-version=v1` et mettre à jour l'endpoint par `PATCH`.

### 8. Diagnostics et journaux fiables

- `azd ai agent monitor --session-id <id> --tail 300` (plafond `--tail <= 300`, flux continu) ne conserve pas fiablement l'historique après redémarrage ou rotation de session `[PROUVÉ]`.
- Pour le diagnostic de production, interroger **Application Insights** (`traces`, `requests`, `dependencies`, `exceptions`) en KQL (via le portail ou l'API REST `https://api.applicationinsights.io/v1/apps/<app-id>/query` ; éviter `last`/`first` comme alias KQL, mots réservés) `[PROUVÉ]`.

## Sources

- *Manage hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/manage-hosted-agent (vérifié 2026-12)
- *Enable memory snapshots for hosted agents* : https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/use-hosted-agent-memory-snapshots (vérifié 2026-12)
