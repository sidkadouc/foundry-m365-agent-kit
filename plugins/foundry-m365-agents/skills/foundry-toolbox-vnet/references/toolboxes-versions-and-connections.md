# Toolboxes Foundry : versions, `allowed_tools` et connexions

## 1. Modèle de données et piège de la version par défaut

Une toolbox Foundry est un conteneur logique qui expose un ou plusieurs outils via un endpoint MCP unifié (`[DOCUMENTÉ]` [Create and manage a toolbox](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/toolbox), déc. 2026).

- **Versions immuables** : chaque appel `POST {project_endpoint}/toolboxes/<nom>/versions?api-version=v1` crée un instantané immuable (`ToolboxVersionObject`) (`[DOCUMENTÉ]`).
- **Endpoint consommateur sans version** : `{project_endpoint}/toolboxes/<nom>/mcp?api-version=v1` sert toujours la version désignée par `default_version` (`[DOCUMENTÉ]` / `[PROUVÉ]`).
- **Endpoint épinglé** : `{project_endpoint}/toolboxes/<nom>/versions/<version>/mcp?api-version=v1` sert une version précise pour les tests avant promotion (`[DOCUMENTÉ]`).
- **Jeton d'appel** : la toolbox attend un jeton Bearer pour l'audience `https://ai.azure.com/.default` (`[DOCUMENTÉ]` / `[PROUVÉ]`). Les noms d'outils exposés sont préfixés par `{server_label}___` (`[PROUVÉ]`).

### Piège critique : la promotion de `default_version` n'est PAS automatique

Seule la **première** version créée devient automatiquement `default_version`. Créer la version 2, 3, etc. **ne met pas à jour** `default_version` : sans promotion explicite, l'endpoint sans version continue de servir l'ancienne liste d'outils (`[DOCUMENTÉ]` / `[PROUVÉ]` sur le script de configuration Work IQ du pilote).

Séquence obligatoire en automatisation (`[PROUVÉ]` / `[DOCUMENTÉ]`) :

```http
# 1. Créer la nouvelle version immuable
POST {project_endpoint}/toolboxes/<nom>/versions?api-version=v1
Authorization: Bearer <token-ai.azure.com>
Content-Type: application/json

{
  "description": "Outils restreints au moindre privilège",
  "tools": [
    {
      "type": "mcp",
      "server_label": "workiq",
      "server_url": "https://workiq.svc.cloud.microsoft/mcp",
      "require_approval": "never",
      "project_connection_id": "<nom-connexion>",
      "allowed_tools": ["fetch", "ask"]
    }
  ]
}

# 2. Promouvoir explicitement la version retournée
PATCH {project_endpoint}/toolboxes/<nom>?api-version=v1
Authorization: Bearer <token-ai.azure.com>
Content-Type: application/json

{
  "default_version": "<version>"
}
```

> **Astuce de gouvernance** : en `PATCH`, vérifier la réponse et valider `tools/list` sur l'endpoint consommateur. En outre, une toolbox n'accepte au plus **un seul outil sans champ `name`** parmi les outils intégrés (Web Search, Foundry IQ, Code Interpreter, File Search) ; au-delà, renseigner un `name` unique sous peine d'erreur `invalid_payload` (`[DOCUMENTÉ]`).

## 2. Moindre privilège avec `allowed_tools`

Le champ `allowed_tools` sur un outil `type: "mcp"` filtre côté Foundry les outils exposés par un serveur MCP distant (`[PROUVÉ]` / `[DOCUMENTÉ]`). C'est le premier garde-fou pour éviter d'exposer des écritures ou suppressions non désirées au modèle ou à l'agent :

| Serveur MCP | `allowed_tools` recommandés (exemple) | Portée associée vérifiée | Statut |
| --- | --- | --- | --- |
| Work IQ (`https://workiq.svc.cloud.microsoft/mcp`) | `["fetch", "ask"]` | `WorkIQAgent.Ask` uniquement (`WorkIQ.Read` seul refuse `ask`, `WorkIQ.Act` ouvre les écritures) | `[PROUVÉ]` |
| Calendrier Agent 365 | `["FindMeetingTimes", "CreateEvent", "CancelEvent"]` | Scopes calendrier dédiés (`McpServers.Calendar.All` + `offline_access`) | `[PROUVÉ]` |
| Messagerie Agent 365 | `["SendEmailWithAttachments", "CreateDraftMessage"]` | Scopes messagerie dédiés (`McpServers.Mail.All` + `offline_access`) | `[PROUVÉ]` |

## 3. Modes d'authentification des connexions distantes (`RemoteTool`)

Une connexion Foundry de catégorie `RemoteTool` se crée via ARM (`PUT .../projects/<projet>/connections/<nom>?api-version=2025-06-01`) ou `azd ai connection create <nom> --kind remote-tool` (`[PROUVÉ]` / `[DOCUMENTÉ]`).

| `authType` | Mécanisme | Quand l'utiliser | Limites et erreurs réelles observées |
| --- | --- | --- | --- |
| `OAuth2` (passthrough OAuth) | Flux OAuth par utilisateur dans la conversation (client ID + secret Entra, URLs `authorize`/`token`/`refresh`, scopes + `offline_access`) | Serveurs MCP personnalisés sur ACA, Work IQ / Agent 365 lorsque l'utilisateur doit consentir explicitement (`[PROUVÉ]` / `[DOCUMENTÉ]`) | Nécessite d'ajouter `properties.redirectUrl` de la connexion (`https://global.consent.azure-apim.net/redirect/<hash>` ou `*.consent.azure-apihub.net`) aux **Web redirect URIs** de l'app Entra (`[PROUVÉ]`). Non supporté pour les outils OpenAPI (`[DOCUMENTÉ]`). |
| `UserEntraToken` | Délégation Entra conditionnelle (Foundry ou identité d'agent selon l'audience entrante) (`[DOCUMENTÉ]` [Configure user delegation](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/configure-user-delegation), déc. 2026) | Uniquement les endpoints Microsoft pris en charge (toolboxes Foundry, Fabric, Work IQ/Agent 365 côté appels Entra directs) (`[DOCUMENTÉ]` / `[PROUVÉ]`) | **Refusé sur un serveur MCP custom** (`[PROUVÉ]` / `[DOCUMENTÉ]`). **Échoue derrière Teams / Bot Service** sur un agent hébergé avec `Connection resolution failed ... getuseraccesstoken` / `Bad request: Service invocat...` (`[PROUVÉ]`). L'utilisateur final doit posséder le rôle `Foundry User` sur le projet qui héberge la toolbox sous peine de `tool_user_error` (`[DOCUMENTÉ]`). |
| `AgentOnBehalfOfUser` (preview) | L'identité d'agent agit OBO pour l'utilisateur (`[DOCUMENTÉ]`) | Serveurs MCP custom protégés par Entra lorsque le endpoint d'agent utilise le schéma `AgentBlueprint` (`[DOCUMENTÉ]`) | Indisponible avec les schémas `AzureRbac`/`Entra` ; non utilisable sur un agent hébergé Activity Teams sans jeton utilisateur ciblant le blueprint (`[DOCUMENTÉ]` / `[PROUVÉ]`). |

### Pièges pratiques sur `OAuth2` (`[PROUVÉ]`)

1. **URL de consentement sans marqueur `CONSENT_REQUIRED`** : la toolbox peut renvoyer l'URL de consentement (`https://...consent.azure-apim.net/...` ou `...consent.azure-apihub.net/...`) comme simple message d'erreur brut, sans le mot-clé `CONSENT_REQUIRED`. Extraire l'URL de consentement par regex sur toute chaîne d'erreur plutôt que de filtrer sur le mot-clé (`[PROUVÉ]`).
2. **Ordre de repli dans une liste d'endpoints** : si le code accepte plusieurs URL de toolboxes séparées par virgule, placer la toolbox `OAuth2` **en premier** devant tout endpoint `UserEntraToken`, et mettre en cache d'exclusion temporaire (ex. 1 h) un endpoint qui échoue sur `getuseraccesstoken` pour ne pas pénaliser chaque tour (`[PROUVÉ]`).
3. **Mise à jour CLI des redirect URIs** : `az ad app update --web-redirect-uris` échoue si la liste passée contient une chaîne vide ; filtrer les valeurs vides avant l'appel (`[PROUVÉ]`).
4. **RBAC renommé** : les rôles Foundry ont été renommés (`Azure AI User` → **`Foundry User`**, `Azure AI Owner` → **`Foundry Owner`**, etc.), sans changement d'identifiant GUID (`[DOCUMENTÉ]` déc. 2026). Dans Azure CLI, `--role "Azure AI User"` peut échouer selon la version/rollout ; résoudre le GUID via `az role definition list` ou utiliser le GUID directement (`[PROUVÉ]`).

## 4. Différences entre agent prompt et agent hébergé

| Aspect | Agent prompt (`kind: prompt`) | Agent hébergé (`kind: hosted`, protocole Activity) |
| --- | --- | --- |
| **Exécution des appels MCP** | Orchestrée nativement par Foundry : émet `mcp_list_tools`, `mcp_call`, `mcp_approval_request`, `oauth_consent_request` (`consent_link`) (`[PROUVÉ]`) | Orchestrée par le code applicatif (client HTTP/MCP ou framework d'agent) (`[PROUVÉ]`) |
| **Approbation fine** | `require_approval` accepte `"never"`, `"always"` ou `{ "never": { "tool_names": [...] }, "always": { "tool_names": [...] } }` (`[PROUVÉ]`) | Gérée dans le code de l'agent (cartes adaptatives de confirmation avant écriture) (`[PROUVÉ]`) |
| **Timeout d'un appel outil MCP** | Plafonné à ~100 s côté plateforme (`[PROUVÉ]`) | Maîtrisé par le client HTTP applicatif (timeouts + retries bornés) (`[PROUVÉ]`) |
| **Identité utilisateur Teams** | Hors contexte Activity Teams publié | Un agent hébergé publié dans Teams **ne transmet pas** l'identité utilisateur Teams aux outils d'une toolbox Foundry (`[PROUVÉ]` ADR-006) ; passer par une passerelle MCP signée ou un flux OAuth PKCE direct |
| **RBAC projet requis** | L'identité de l'agent doit avoir `Foundry User` sur le projet (`[DOCUMENTÉ]`) | L'identité de l'agent a besoin de `Foundry User` pour appeler le modèle / la toolbox ; l'identité managée du **projet** a besoin de `AcrPull` sur l'ACR (`[DOCUMENTÉ]` / `[PROUVÉ]`) |
